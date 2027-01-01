--
-- ChatCards: action card window (attack / damage / generic roll).
-- All values arrive as strings (OOB payloads are stringified in transit).
--

local GLYPH = 22;    -- die glyph size
local GAP = 2;       -- spacing between glyphs
local PER_ROW = 4;   -- glyphs per row inside the 110px result box
local INSET = 5;     -- the card art's shadow border; all content sits inside

-- Result-list rendering (table rolls): body-line height plus a gap above the
-- first line, in the fonts the body lines use.
local RESULT_LINE_HEIGHT = 16;
local RESULT_TOP_PAD = 4;
-- The results control's horizontal surroundings, for deriving its width from
-- the card's before the first layout: 17 left inset + 8 gap + 110 result box
-- + 5 right offset (see the windowclass anchors).
local RESULT_SIDES = 140;
local RESULT_FALLBACK_WIDTH = 160;

-- The die art is white so it can be tinted (the card theme's "die" colours;
-- dropped dice are dimmed the way native chat dims them).

-- Widget name prefixes, so a re-render (applyTheme) can drop the previous
-- pass: body/modifier lines and die glyphs.
local LINE_WIDGET = "ccline";
local DIE_WIDGET = "ccdie";

-- No weak tables in FG's sandbox: the manager's link state is released by
-- hand when the card closes.
function onClose()
	ChatCardsManager.releaseControlState(name, results);
	ChatCardsManager.unregisterCard((_tData or {}).sCardId);
end

-- The rolled result drags back out of the result box, like a rolled entry in
-- native chat: nil when the card carries no roll data (attack and generic
-- roll cards), so those simply don't drag.
local _tDragRoll = nil;
local _sDragActorNode = "";
-- An untyped dice card (tray roll): its total drags as a plain number.
local _nDragNumber = nil;
local _sDragLabel = "";

-- Pieces of the card-height computation (see updateCardHeight): the results
-- render at the card's current width, so their height — and with it the card
-- height — settles on the first layout rather than in setData.
local _tResults = nil;
local _nRenderedWidth = nil;
local _nResultsHeight = 0;
local _nLeftBase = 0;
local _bChips = false;
local _nBoxContent = 0;
local _tData = nil;

function setData(t)
	_tData = t;
	_tDragRoll = buildDragRoll(t);
	_sDragActorNode = t.sActorNode or "";
	_nDragNumber = nil;
	if not _tDragRoll and (t.sDragNumber == "1") then
		_nDragNumber = tonumber(t.sTotal or "");
	end
	_sDragLabel = t.sTitle or "";
	setResultCursor((_tDragRoll or _nDragNumber) and "hand" or "arrow");
	name.setValue(t.sName or "");
	ChatCardsManager.setActorNameLink(name, t.sActorNode);
	subtitle.setValue(ChatCardsManager.getCardSubtitle(t));
	title.setValue(t.sTitle or "");
	ChatCardsManager.setCardPortrait(porticon, tokenview, portraitframe, t);

	total.setValue(t.sTotal or "");

	local sOutcome = t.sOutcome or "";
	outcome.setValue(sOutcome);
	outcome.setAnchoredHeight((sOutcome ~= "") and 16 or 0);

	local bMods, bChips, nDiceHeight = renderBody(t);

	-- Result-area content: dice rows + 30 total + outcome line when there is
	-- one (its row overlaps the total's by 4px).
	_nBoxContent = nDiceHeight + 30;
	if sOutcome ~= "" then
		_nBoxContent = _nBoxContent + 12;
	end

	local nLine1 = ((t.sLine1 or "") ~= "") and 16 or 0;
	local nLine2 = (bMods or ((t.sLine2 or "") ~= "")) and 16 or 0;
	-- Left column above the results, mirroring the windowclass anchors: name
	-- block stacked flush (namebar 16 + subtitle 15 + roll-type 15), then
	-- 4 + line1, + 2 + line2, keeping the body rows at y=55. They cannot
	-- start above y=49 anyway: they sit under the 44px avatar, which is the
	-- floor for this column.
	_nLeftBase = INSET + 16 + 15 + 15 + 4 + nLine1 + 2 + nLine2;
	_bChips = bChips;

	-- Renders the results (if any) and sets the card heights either way; the
	-- first layout re-renders at the card's real width.
	renderAction();

	_tResults = decodeResults(t);
	_nResultsHeight = 0;
	_nRenderedWidth = nil;
	renderSentence();
	refreshMenu();
end

-- Radial menu entries adapters registered (ChatCardsManager.registerCardMenuItem).
local _tMenuItems = {};
function refreshMenu()
	resetMenuItems();
	_tMenuItems = ChatCardsManager.getCardMenuItems(_tData or {});
	for nPosition, tItem in pairs(_tMenuItems) do
		registerMenuItem(ChatCardsManager.text(tItem.sLabel or ""), tItem.sIcon or "", nPosition);
	end
end

function onMenuSelection(nSelection)
	local tItem = _tMenuItems[nSelection];
	if tItem and tItem.fRun then
		local bOK, sError = pcall(tItem.fRun, _tData or {});
		if not bOK then
			Debug.console("ChatCards card menu: ", sError);
		end
		refreshMenu();
	end
end

--
-- CARD ACTIONS (an adapter's helper buttons, ChatCardsManager.registerCardAction)
--

-- Height the action row takes under the chips (6px gap + the tallest
-- button or note), 0 when the card shows none.
local ACTION_GAP = 6;
-- Space kept between the action row and the card's bottom edge (inside
-- the art's 5px inset).
local ACTION_BOTTOM_PAD = 8;
local _nActionHeight = 0;
-- Per action spec ("id" or "id:arg"): { sDone, sStyle } once done (here or
-- reported by updateCard), bPending while its outcome is on the way.
local _tActionState = {};

-- The card's action specs, in order (sActions "a;b"; a lone sAction too).
local function getActionSpecs()
	local tSpecs = {};
	local sList = (_tData and (_tData.sActions or _tData.sAction)) or "";
	for sSpec in sList:gmatch("[^;]+") do
		table.insert(tSpecs, sSpec);
	end
	return tSpecs;
end

-- What one action shows: "button", "pending", "done" (with its text and
-- colour) or nil (not for this client).
local function getActionState(sSpec)
	local tState = _tActionState[sSpec] or {};
	if (tState.sDone or "") ~= "" then
		return "done", tState.sDone, tState.sStyle;
	end
	if tState.bPending then
		return "pending", ChatCardsManager.getCardActionPendingLabel(sSpec, _tData);
	end
	if ChatCardsManager.isCardActionDone(sSpec, _tData) then
		return "done", ChatCardsManager.getCardActionDoneLabel(sSpec, _tData);
	end
	if ChatCardsManager.isCardActionAvailable(sSpec, _tData) then
		return "button", ChatCardsManager.getCardActionLabel(sSpec, _tData);
	end
	return nil;
end

-- Actions run in order (stress before the panic check it feeds): a button
-- waits, unshown, while an earlier action of the card still waits for its
-- press. Shown left-aligned under the chips, like a power card's rows.
local _tSlotSpecs = {};

function renderAction()
	local tShown = {};
	local bWaiting = false;
	for _, sSpec in ipairs(getActionSpecs()) do
		local sState, sText, sColor = getActionState(sSpec);
		if sState and not (bWaiting and (sState == "button")) then
			table.insert(tShown, { sSpec = sSpec, sState = sState, sText = sText, sColor = sColor });
		end
		if (sState == "button") or (sState == "pending") then
			bWaiting = true;
		end
	end
	while #tShown > 2 do
		table.remove(tShown, 1);
	end
	local tSlots = { actionbutton1, actionbutton2 };
	_tSlotSpecs = {};
	local nMax = 0;
	for i = 1, 2 do
		local tAction = tShown[i];
		local nHeight = 0;
		if tAction then
			_tSlotSpecs[i] = tAction.sSpec;
			local sIcon = ChatCardsManager.getCardActionIcon(tAction.sSpec, _tData);
			if tAction.sState == "button" then
				nHeight = tSlots[i].setLabel(tAction.sText, false, nil, sIcon);
			else
				nHeight = tSlots[i].setLabel(tAction.sText, true, tAction.sColor, sIcon);
			end
		else
			tSlots[i].setLabel("");
		end
		nMax = math.max(nMax, nHeight or 0);
	end
	_nActionHeight = (nMax > 0) and (ACTION_GAP + nMax) or 0;
end

-- Bottom of the tallest shown action button, from its laid-out position;
-- nil before layout (positions still 0) or with no actions shown.
function measureActionBottom()
	if _nActionHeight == 0 then
		return nil;
	end
	local nBottom = nil;
	for _, cButton in ipairs({ actionbutton1, actionbutton2 }) do
		local _, nY = cButton.getPosition();
		local _, nH = cButton.getSize();
		if ((nY or 0) > 0) and ((nH or 0) > 0) then
			nBottom = math.max(nBottom or 0, nY + nH);
		end
	end
	return nBottom;
end

-- The buttons' first layout: their real position is known now.
function onActionLayout()
	updateCardHeight();
end

function onActionClicked(sName)
	local sSpec = _tSlotSpecs[tonumber(sName:match("(%d+)$") or "")];
	if not sSpec or (getActionState(sSpec) ~= "button") then
		return;
	end
	-- An action that knows its outcome at once returns it; one that waits
	-- (a roll) stays pending until updateCard brings it, so a second press
	-- cannot run it twice.
	local sDone, sStyle = ChatCardsManager.runCardAction(sSpec, _tData);
	if sDone == false then
		return;
	end
	if (sDone or "") ~= "" then
		_tActionState[sSpec] = { sDone = sDone, sStyle = sStyle };
	else
		_tActionState[sSpec] = { bPending = true };
	end
	renderAction();
	updateCardHeight();
end

-- A partial update addressed to this card by its sCardId
-- (ChatCardsManager.sendCardActionDone): one action's outcome, on every
-- client that shows the card.
local _tUpdatableFields = { "sOutcome", "sLine1", "sLine2", "sMods", "sFormula", "sResult1" };

function updateCard(msg)
	if not _tData then
		return;
	end
	-- Rewritten fields (ChatCardsManager.sendCardFieldsUpdate): the card is
	-- redrawn from its merged data; action state lives apart and survives.
	if msg.sFields == "1" then
		for _, sKey in ipairs(_tUpdatableFields) do
			if msg[sKey] then
				_tData[sKey] = msg[sKey];
			end
		end
		if (msg.sAddTags or "") ~= "" then
			-- The update's pills are outcomes (Double Damage, Evasion): they
			-- go after the card's styled pills and before its plain ones
			-- (traits), which are the first to go when the row overflows.
			local tStyled, tPlain = {}, {};
			for _, tTag in ipairs(ChatCardsManager.decodeTags(_tData.sTags or "")) do
				table.insert(((tTag.sStyle or "") ~= "") and tStyled or tPlain, tTag);
			end
			for _, tTag in ipairs(ChatCardsManager.decodeTags(msg.sAddTags)) do
				table.insert(tStyled, tTag);
			end
			for _, tTag in ipairs(tPlain) do
				table.insert(tStyled, tTag);
			end
			_tData.sTags = ChatCardsManager.encodeTags(ChatCardsManager.fitTagsToRow(tStyled));
		end
		setData(_tData);
	end
	if (msg.sActionDone or "") == "" then
		return;
	end
	local sSpec = msg.sActionKey or "";
	if sSpec == "" then
		sSpec = getActionSpecs()[1] or "";
	end
	_tActionState[sSpec] = { sDone = msg.sActionDone, sStyle = msg.sActionStyle or "" };
	renderAction();
	updateCardHeight();
end

-- Everything drawn in the card theme's fonts and colours beyond what
-- ChatCardsTheme.applyWindow sets: body lines (empty ones collapse so they
-- don't inflate the card height; the card then hugs whichever column is
-- actually taller), outcome font, chips and dice. Re-runnable: each part
-- drops its previous widgets first, and the same data gives the same sizes.
function renderBody(t)
	setBodyLine(line1, t.sLine1 or "");
	local bMods = setModifierLine(line2, t.sMods or "");
	if not bMods then
		setBodyLine(line2, t.sLine2 or "");
	end

	-- Prefix match, so system flavours ("Critical Success!") keep the tint;
	-- failures first, so Mothership's "Critical Failure" reads as one.
	local sOutcome = t.sOutcome or "";
	-- Spanish too (Mothership en español): "Fallo crítico", "¡Pánico!",
	-- "Éxito crítico", "Superada".
	-- PF2's Strikes read "Critical Hit" / "Hit" / "Miss" / "Critical Miss".
	if sOutcome:match("Failure") or sOutcome:match("^Fumble") or sOutcome:match("^Panic")
			or sOutcome:match("Miss$")
			or sOutcome:match("^Fallo") or sOutcome:match("Pánico") then
		outcome.setFont(ChatCardsTheme.font("cc_failure"));
	elseif sOutcome:match("^Success") or sOutcome:match("^Critical") or sOutcome:match("^Passed")
			or sOutcome:match("^Hit")
			or sOutcome:match("^Éxito") or sOutcome:match("^Superada") then
		outcome.setFont(ChatCardsTheme.font("cc_success"));
	else
		outcome.setFont(ChatCardsTheme.font("cc_outcome"));
	end

	local bChips = setTags(t.sTags or "");
	local nDiceHeight = setDiceResults(t.sDice or "");
	return bMods, bChips, nDiceHeight;
end

-- Card theme changed (ChatCardsManager.reapplyTheme): redraw the widget
-- parts and the results list. Heights are unchanged (same data, same font
-- sizes in every theme), so the layout stays as setData left it.
function applyTheme()
	if not _tData then
		return;
	end
	renderBody(_tData);
	renderAction();
	_nRenderedWidth = nil;
	renderSentence();
end

-- Window height each column needs. The result area spans the card's full
-- inner height, so it stretches when the left column is taller and drives
-- the card height otherwise. Re-run whenever the results re-render: their
-- height depends on the card's width.
function updateCardHeight()
	-- Chips reaching under the result box: the box's contents go to its
	-- top, and the chips' row drops below them (the results control,
	-- which the chips hang from, takes the extra height).
	local nPush = 0;
	if _bChips and _bChipsUnderBox then
		local nBoxBottom = INSET + 4 + _nBoxContent;
		local nChipTop = _nLeftBase + _nResultsHeight + 2;
		nPush = math.max(0, nBoxBottom + 2 - nChipTop);
	end
	results.setAnchoredHeight(_nResultsHeight + nPush);
	-- ... + results, + 2 + chips, + action row, + 4 bottom pad.
	local nLeftNeeds = _nLeftBase + _nResultsHeight + nPush + 2
		+ (_bChips and 14 or 0) + _nActionHeight
		+ ((_nActionHeight > 0) and ACTION_BOTTOM_PAD or 4) + INSET;
	-- The sum above assumes the header's nominal heights; a theme with
	-- taller fonts (Terminal) pushes the rows lower. Once laid out, the
	-- action row's real bottom is what the card must clear, with a margin
	-- off the card's bottom edge.
	local nActionBottom = measureActionBottom();
	if nActionBottom then
		nLeftNeeds = math.max(nLeftNeeds, nActionBottom + ACTION_BOTTOM_PAD + INSET);
	end
	-- 4px of padding above and below the contents when the box is at its
	-- minimum size.
	local nBoxNeeds = INSET + 4 + _nBoxContent + 4 + INSET;

	local nCardHeight = math.max(nLeftNeeds, nBoxNeeds);
	local nBoxHeight = nCardHeight - (2 * INSET);
	resultbox.setAnchoredHeight(nBoxHeight);
	-- Split the box's free space evenly above and below the contents (at
	-- the top when the chips run under it).
	if _bChips and _bChipsUnderBox then
		boxpad.setAnchoredHeight(4);
	else
		boxpad.setAnchoredHeight(math.max(4, math.floor((nBoxHeight - _nBoxContent) / 2)));
	end
end

-- Table-roll results ride the payload as indexed flat fields (sResult1,
-- sResultClass1, sResultRecord1, ...) — OOB payloads carry no nesting.
function decodeResults(t)
	local tResults = {};
	local i = 1;
	while ((t["sResult" .. i] or "") ~= "") do
		table.insert(tResults, {
			sText = t["sResult" .. i],
			sClass = t["sResultClass" .. i] or "",
			sRecord = t["sResultRecord" .. i] or "",
		});
		i = i + 1;
	end
	return tResults;
end

-- Draw (or redraw) the result list at the card's current width; the
-- cc_rich_sentence template calls this again from its layout events, since
-- text widgets do not reflow (the effect card's pattern). The width check
-- keeps the height change made here from bouncing back as another render.
function renderSentence()
	if not _tResults then
		return;
	end
	-- Whether the chips reach under the box depends on the card's real
	-- width, known from the first layout.
	if _tData and (getSize() ~= _nChipRoomWidth) then
		setTags(_tData.sTags or "");
	end
	local nWidth = getResultsWidth();
	if nWidth == _nRenderedWidth then
		updateCardHeight();
		return;
	end
	_nRenderedWidth = nWidth;

	_nResultsHeight = 0;
	if #_tResults > 0 then
		_nResultsHeight = ChatCardsManager.setRichText(results,
			getResultSegments(), nWidth, RESULT_LINE_HEIGHT, RESULT_TOP_PAD);
	end
	results.setAnchoredHeight(_nResultsHeight);
	updateCardHeight();
end

function getResultsWidth()
	local nWidth = results.getSize();
	if (nWidth or 0) > 0 then
		return nWidth;
	end
	-- This is a windowclass script, so the window's own methods are globals
	-- here ("window" only exists in control scripts).
	local nCardWidth = getSize();
	if (nCardWidth or 0) > RESULT_SIDES then
		return nCardWidth - RESULT_SIDES;
	end
	return RESULT_FALLBACK_WIDTH;
end

-- One "Result: <text>" line per drawn row — the label in bold, the text
-- linked to the row's record when it carried one (link handling lives in
-- the manager).
function getResultSegments()
	local tSegments = {};
	for _, tResult in ipairs(_tResults) do
		table.insert(tSegments, {
			sText = ChatCardsManager.text("Result:"), sFont = ChatCardsTheme.font("cc_bodybold"), bNewLine = true,
		});
		local tValue = { sText = tResult.sText, sFont = ChatCardsTheme.font("cc_body") };
		if (tResult.sClass ~= "") and (tResult.sRecord ~= "") then
			tValue.sLinkClass = tResult.sClass;
			tValue.sLinkPath = tResult.sRecord;
		end
		table.insert(tSegments, tValue);
	end
	return tSegments;
end

-- Rebuild the roll a draggable card carries. sDice's "type:result" entries
-- become result-carrying dice again, so a drop applies the rolled numbers
-- rather than rerolling (FGU's dice throw keeps preset results — the same
-- mechanism behind dragging a rolled entry out of native chat).
function buildDragRoll(t)
	if (t.sRollType or "") == "" then
		return nil;
	end
	local aDice = {};
	-- sRollDice: the roll's own dice, when the card's row also shows dice
	-- the ruleset took out of it (Mothership's discarded advantage dice).
	for sEntry in string.gmatch(t.sRollDice or t.sDice or "", "[^;]+") do
		local sType, sResult, sDropped = sEntry:match("^([^:]+):(%-?%d+):?(x?)$");
		if sType then
			table.insert(aDice, {
				type = sType,
				result = tonumber(sResult) or 0,
				dropped = (sDropped == "x") or nil,
			});
		end
	end
	local rRoll = {
		sType = t.sRollType,
		sDesc = t.sRollDesc or "",
		aDice = aDice,
		nMod = tonumber(t.sRollMod) or 0,
		-- Rides the drag (metadata) and the drop's re-resolution (throw
		-- metadata): the resolve hooks apply a re-dropped roll but don't
		-- card it again — the roll was carded when it was rolled.
		sChatCardsRedrop = "1",
	};
	-- Encoded clause data, where the sending hook carried it (Daggerheart's
	-- damage/heal types live in the clauses, not the desc): the drop's mod
	-- phase decodes sClauseData exactly as it does for a fresh roll.
	if (t.sRollClauses or "") ~= "" then
		rRoll.sClauseData = t.sRollClauses;
	end
	return rRoll;
end

-- The drag affordance: a hand cursor over the result area when the card's
-- result can be dragged off, like native chat over a damage or heal number.
function setResultCursor(sCursor)
	for _, cControl in ipairs({ resultbox, diceresults, total, outcome }) do
		if cControl.setHoverCursor then
			cControl.setHoverCursor(sCursor);
		end
	end
end

-- Drag from anywhere on the result area (box, dice, total, outcome — each
-- delegates here from the windowclass). Untyped dice drag as a number
-- (see above); a typed result as its roll. The roll is encoded exactly the way
-- the ruleset encodes a fresh action drag, so the drop resolves through the
-- regular ActionsManager.actionDrop path: a token or CT entry applies the
-- damage/healing, like dropping the same roll from native chat.
function onResultDrag(draginfo)
	if _nDragNumber then
		-- A tray roll's total, as a number drag: a number field takes it as
		-- its value, as from the modifier stack; a combatant takes it as
		-- the adapter's dice drop handler says (Mothership: damage). The
		-- metadata tells it from other number drags.
		draginfo.setType("number");
		draginfo.setDescription(_sDragLabel);
		draginfo.setNumberData(_nDragNumber);
		draginfo.setMetaData(ChatCardsManager.DICE_DRAG_META, "1");
		return true;
	end
	if not _tDragRoll then
		return;
	end
	local rActor = nil;
	if _sDragActorNode ~= "" then
		rActor = ActorManager.resolveActor(_sDragActorNode);
	end
	ActionsManager.encodeActionForDrag(draginfo, rActor, _tDragRoll.sType, { _tDragRoll });
	return true;
end

-- Fill a body line ("Target: Elara (AC 13)") with two widgets: the
-- "Label:" part in bold and the value after it in the regular body font.
-- Widgets are positioned by their center, so each is measured first.
function setBodyLine(cLine, sText)
	ChatCardsManager.clearNamedWidgets(cLine, LINE_WIDGET);
	if sText == "" then
		cLine.setAnchoredHeight(0);
		return;
	end
	cLine.setAnchoredHeight(16);

	-- Lines without a "Label:" prefix render entirely in the body font
	local sLabel, sValue = sText:match("^([^:]+:)%s*(.*)$");
	if not sLabel then
		sLabel = "";
		sValue = sText;
	end

	local nLabelWidth = 0;
	if sLabel ~= "" then
		local wLabel = cLine.addTextWidget({
			name = LINE_WIDGET .. "1",
			font = ChatCardsTheme.font("cc_bodybold"), text = sLabel,
			position = "topleft", y = 8,
		});
		if wLabel then
			nLabelWidth = (wLabel.getSize() or 0) + 4;
			wLabel.setPosition("topleft", math.floor((nLabelWidth - 4) / 2), 8);
		end
	end

	if sValue ~= "" then
		local wValue = cLine.addTextWidget({
			-- Consecutive with the label's name when there is one, so
			-- clearNamedWidgets finds both.
			name = LINE_WIDGET .. ((sLabel ~= "") and "2" or "1"),
			font = ChatCardsTheme.font("cc_body"), text = sValue,
			position = "topleft", y = 8,
		});
		if wValue then
			local nValueWidth = wValue.getSize() or 0;
			wValue.setPosition("topleft", nLabelWidth + math.floor(nValueWidth / 2), 8);
		end
	end
end

-- Fill the pill controls from the card's encoded tag list. Slots are filled
-- in order (empty ones collapse, and the row is a single line), so a
-- provider should return its most important tags first; anything past the
-- last slot is dropped. Returns whether any tag was shown.
local _tChipControls = nil;

-- The chips share the left column with the body lines. A row long enough
-- to reach under the result box is kept whole; updateCardHeight then keeps
-- it clear of the box's contents (_bChipsUnderBox). The card's width is
-- known once it is laid out; renderSentence measures again then.
local CHIP_GAP = 6;
-- 17px left inset; the box is 110 wide, 5 from the card's edge, with an
-- 8px gap before it.
local CHIP_ROW_RESERVED = 17 + 110 + 5 + 8;
_nChipRoomWidth = nil;
_bChipsUnderBox = false;

function setTags(sTags)
	_tChipControls = _tChipControls or { chip1, chip2, chip3, chip4, chip5, chip6 };
	local tTags = ChatCardsManager.decodeTags(sTags);
	local nCardWidth = getSize();
	_nChipRoomWidth = nCardWidth;
	local nX = 0;
	for i, cChip in ipairs(_tChipControls) do
		local tTag = tTags[i];
		if tTag then
			nX = nX + (cChip.setText(tTag.sText, tTag.sStyle) or 0) + ((i > 1) and CHIP_GAP or 0);
		else
			cChip.setText("", nil);
		end
	end
	_bChipsUnderBox = ((nCardWidth or 0) > CHIP_ROW_RESERVED) and (nX > (nCardWidth - CHIP_ROW_RESERVED));
	return #tTags > 0;
end

-- Modifier row: segments encoded by the ruleset ("Crossbow, Light +3;Bless
-- +1d4:positive"), joined here with a middot. Only each segment's *value* is
-- coloured — the trailing +/- token — and only when the segment carries a
-- style, so the roll's own bonus stays plain. Returns whether anything was
-- rendered.
function setModifierLine(cLine, sMods)
	ChatCardsManager.clearNamedWidgets(cLine, LINE_WIDGET);
	local tSegments = ChatCardsManager.decodeTags(sMods);
	if #tSegments == 0 then
		cLine.setAnchoredHeight(0);
		return false;
	end
	cLine.setAnchoredHeight(16);

	local tSegmentColors = {
		positive = ChatCardsTheme.color("positive"),
		negative = ChatCardsTheme.color("negative"),
	};
	local sFont = ChatCardsTheme.font("cc_body");

	-- Widgets are positioned by their centre, so each piece is measured and
	-- the pen advances by its width.
	local nX = 0;
	local nPieces = 0;
	local function addPiece(sText, sColor)
		if (sText or "") == "" then
			return;
		end
		nPieces = nPieces + 1;
		local wPiece = cLine.addTextWidget({
			name = LINE_WIDGET .. nPieces,
			font = sFont, text = sText, position = "topleft", y = 8,
		});
		if not wPiece then
			return;
		end
		local nPieceWidth = wPiece.getSize() or 0;
		wPiece.setPosition("topleft", nX + math.floor(nPieceWidth / 2), 8);
		if sColor then
			wPiece.setColor(sColor);
		end
		nX = nX + nPieceWidth;
	end

	for i, tSegment in ipairs(tSegments) do
		if i > 1 then
			addPiece(" \194\183 ", nil);
		end
		-- The value is a signed number or dice expression, so require a digit
		-- or "d" after the sign: a hyphenated name would otherwise split.
		local sName, sValue = tSegment.sText:match("^(.-)%s*([%+%-][%dd]%w*)$");
		if sName then
			addPiece(sName .. " ", nil);
			addPiece(sValue, tSegmentColors[tSegment.sStyle or ""]);
		else
			addPiece(tSegment.sText, nil);
		end
	end
	return true;
end

-- A die type is a leading letter plus its number of sides: "d20" normally,
-- and on an advantage or disadvantage roll ActionD20.decodeAdvantage *replaces*
-- that letter on the kept die — "g20" for advantage, "r20" for disadvantage
-- (not "gd20"; it swaps the character rather than prefixing). So both the
-- shape and the tint key off the number, and the letter only picks the colour.
function getDieSides(sType)
	return tonumber((sType or ""):match("%d+"));
end

-- Tint for a die: the kept die of an advantage/disadvantage roll carries the
-- same colour as its tag pill. Adapter-registered accents win first
-- (Daggerheart's hope/fear dice, prefixed "h"/"f"). Dropped dice stay dimmed.
function getDieColor(sType, bDropped)
	if bDropped then
		return ChatCardsTheme.color("die_dropped");
	end
	local sPrefix = (sType or ""):sub(1, 1);
	local sStyle = ChatCardsCore.getDieStyle(sPrefix);
	if sStyle then
		return sStyle;
	end
	if sPrefix == "g" then
		return ChatCardsTheme.color("positive");
	elseif sPrefix == "r" then
		return ChatCardsTheme.color("negative");
	end
	return ChatCardsTheme.color("die");
end

-- Known die shapes by side count; anything else (custom dice) falls back to
-- the square, and percentile dice reuse the d10 shape.
local _tDieIcons = {
	[4] = "cc_die_d4", [6] = "cc_die_d6", [8] = "cc_die_d8",
	[10] = "cc_die_d10", [12] = "cc_die_d12", [20] = "cc_die_d20",
	[100] = "cc_die_d10",
};

function getDieIcon(sType)
	return _tDieIcons[getDieSides(sType)] or "cc_die_d6";
end

-- Render individual die results ("d20:15;gd20:15;d6:3:x", ':x' = dropped)
-- as rows of black die silhouettes (native chat style) with the rolled
-- number on top. The roll modifier is not shown here — the card's
-- modifier list itemizes it in more detail. Dropped dice are dimmed the
-- same way native chat dims them. Returns the height used, wrapping into
-- as many rows as needed.
function setDiceResults(sDice)
	ChatCardsManager.clearNamedWidgets(diceresults, DIE_WIDGET);
	local tItems = {};
	for sEntry in string.gmatch(sDice, "[^;]+") do
		local sType, sResult, sDropped = sEntry:match("^([^:]+):(%-?%d+):?(x?)$");
		if sType then
			table.insert(tItems, {
				sType = sType,
				sResult = sResult,
				bDropped = (sDropped == "x"),
			});
		end
	end

	local nCount = #tItems;
	if nCount == 0 then
		diceresults.setAnchoredHeight(0);
		return 0;
	end

	local nRows = math.ceil(nCount / PER_ROW);
	local nHeight = nRows * (GLYPH + GAP);
	diceresults.setAnchoredHeight(nHeight);

	local nAreaWidth = 110 - 8;
	for i, tItem in ipairs(tItems) do
		local nRow = math.floor((i - 1) / PER_ROW);
		local nCol = (i - 1) % PER_ROW;
		local nInRow = math.min(nCount - (nRow * PER_ROW), PER_ROW);
		local nRowWidth = (nInRow * GLYPH) + ((nInRow - 1) * GAP);
		local x = math.floor((nAreaWidth - nRowWidth) / 2) + (nCol * (GLYPH + GAP)) + (GLYPH / 2);
		local y = (nRow * (GLYPH + GAP)) + (GLYPH / 2);

		local wBitmap = diceresults.addBitmapWidget({
			name = DIE_WIDGET .. ((2 * i) - 1),
			icon = getDieIcon(tItem.sType),
			position = "topleft", x = x, y = y,
			w = GLYPH, h = GLYPH,
		});
		if wBitmap then
			wBitmap.setColor(getDieColor(tItem.sType, tItem.bDropped));
		end
		local wText = diceresults.addTextWidget({
			name = DIE_WIDGET .. (2 * i),
			font = ChatCardsTheme.font("cc_die"), text = tItem.sResult,
			position = "topleft", x = x, y = y,
		});
		if wText and tItem.bDropped then
			wText.setColor(ChatCardsTheme.color("die_label_dropped"));
		end
	end
	return nHeight;
end
