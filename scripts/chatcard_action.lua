--
-- ChatCards: action card window (attack / damage / generic roll).
-- All values arrive as strings (OOB payloads are stringified in transit).
--

local GLYPH = 22;    -- die glyph size
local GAP = 2;       -- spacing between glyphs
local MAX_BESIDE = 4;   -- most dice shown beside the total, in one row
local MIN_BESIDE = 2;   -- ... and fewest, when the title needs the room
local INSET = 5;     -- the card art's shadow border; all content sits inside

-- Result-list rendering (table rolls): body-line height plus a gap above the
-- first line, in the fonts the body lines use.
local RESULT_LINE_HEIGHT = 16;
local RESULT_TOP_PAD = 4;
-- The body's left/right inset (see the windowclass anchors).
local BODY_INSET = 17;
local BODY_LINE_HEIGHT = 16;
local BODY_LINE_STEP = 18;   -- between the lines of one wrapped body line

-- Header geometry: the name block (16 + 15 + 15) next to the portrait, and
-- the result in the corner, inside that height.
local HEADER_HEIGHT = 46;
local NAME_LEFT = 59;
local TOTAL_HEIGHT = 30;
local OUTCOME_HEIGHT = 12;   -- what the outcome adds under the total
local OUTCOME_PILL_PAD = 8;  -- a critical's pill, past its text
local OUTCOME_SLACK = 6;     -- what a string control keeps beside its text

-- The die art is white so it can be tinted (the card theme's "die" colours;
-- dropped dice are dimmed the way native chat dims them).

-- Widget name prefixes, so a re-render (applyTheme) can drop the previous
-- pass: body/modifier lines and die glyphs.
local LINE_WIDGET = "ccline";
local DIE_WIDGET = "ccdie";
local VALUE_WIDGET = "ccvalue";
local CHIP_GAP = 6;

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
local _nLine1Width = 0;
local _tChipControls = nil;
-- Nothing under the header; whether it has an outcome.
local _bBare = false;
local _bOutcome = false;
local _bChips = false;
-- All the dice shown, in rows under the header (per client; see onMoreDice).
local _bDiceOpen = false;
local _nBeside = MAX_BESIDE;
local _nBodyWidth = nil;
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
	ChatCardsManager.setActorNameLink(name, t.sActorNode);
	ChatCardsManager.setCardPortrait(porticon, tokenview, portraitframe, t);
	total.setValue(t.sTotal or "");
	local sOutcome = t.sOutcome or "";
	outcome.setValue(sOutcome);
	outcome.setAnchoredHeight((sOutcome ~= "") and 16 or 0);

	-- What was rolled ("2d12+2 vs 15"), on the dice and the result.
	for _, cControl in ipairs({ resultbox, diceresults, total, outcome }) do
		cControl.setTooltipText(t.sFormula or "");
	end

	_tResults = decodeResults(t);
	layoutCard();
	refreshMenu();
end

-- Everything whose place depends on the card's width or fonts. Runs on new
-- data, on a theme change, and when the card's real width turns out to be
-- another one (renderSentence).
function layoutCard()
	local t = _tData;
	_nBodyWidth = getBodyWidth();
	-- The name and the roll type end where the result starts; where they
	-- would be cut, the dice give way.
	local nName = measureText(t.sName or "", "cc_name");
	local nTitle = measureText(t.sTitle or "", "cc_headertitle");
	local nNeeded = math.max(nName, nTitle);
	local nPush, nBoxWidth, nNameWidth;
	_nBeside = MAX_BESIDE + 1;
	repeat
		_nBeside = _nBeside - 1;
		nPush, nBoxWidth = layoutResultBox(t);
		nNameWidth = _nBodyWidth + BODY_INSET - NAME_LEFT - nBoxWidth - 8;
	until (nNameWidth >= nNeeded) or (_nBeside <= MIN_BESIDE);
	setFittedValue(name, t.sName or "", "cc_name", nNameWidth, ChatCardsManager.getUserNote(t, "Rolled by %s"));
	local sLifted = drawTitle(t, nNameWidth);

	-- Left column above the results: the header (its slot ends under the
	-- 44px avatar), then line1 and line2. What is empty takes no room, so a
	-- plain roll is just its header.
	local nLine1, nLine2, nChips = renderBody(t, sLifted);
	_bChips = (nChips > 0);
	local bLines = (nLine1 > 0) or (nLine2 > 0) or (#_tResults > 0);
	local nTop = bLines and 4 or (_bChips and 2 or 0);
	local nBetween = ((nLine1 > 0) and (nLine2 > 0)) and 2 or 0;
	local nChipTop = (bLines and _bChips) and 2 or 0;
	line1.setAnchor("top", "headerend", "bottom", "absolute", nPush + nTop);
	line2.setAnchor("top", "line1", "bottom", "absolute", nBetween);
	_nLeftBase = INSET + HEADER_HEIGHT + nPush + nTop + nLine1 + nBetween + nLine2 + nChipTop;
	-- A short first line with nothing under it shares its row with the chips.
	local bBeside = _bChips and (nLine1 == BODY_LINE_HEIGHT) and (nLine2 == 0) and (#_tResults == 0)
		and ((_nLine1Width + CHIP_GAP + 4 + nChips) <= _nBodyWidth);
	for i, cChip in ipairs(_tChipControls) do
		if bBeside then
			cChip.setAnchor("top", "line1", "top", "absolute", 1);
		else
			cChip.setAnchor("top", "results", "bottom", "absolute", nChipTop);
		end
		if i == 1 then
			cChip.setAnchor("left", "line1", "left", "absolute", bBeside and (_nLine1Width + CHIP_GAP + 4) or 0);
		end
	end
	if bBeside then
		_bChips = false;
	end
	_bBare = not bLines and not _bChips and (nPush == 0);
	_bOutcome = ((t.sOutcome or "") ~= "");

	renderAction();
	_nResultsHeight = 0;
	_nRenderedWidth = nil;
	renderSentence();
end

-- The body's width: from the card, not a control, since the name block and
-- the result are laid out with it.
function getBodyWidth()
	return ChatCardsManager.getCardTextWidth(self, nil, BODY_INSET);
end

function measureText(sText, sFont, nMax)
	return ChatCardsManager.measureText(resultbox, sText, sFont, nMax);
end

-- A text cut to fit has the whole of it in the tooltip, before sNote.
function setFittedValue(cControl, sText, sFont, nMax, sNote)
	local _, sShown = measureText(sText, sFont, math.max(nMax, 40));
	cControl.setValue(sShown);
	local tTooltip = {};
	if sShown ~= sText then
		table.insert(tTooltip, sText);
	end
	if (sNote or "") ~= "" then
		table.insert(tTooltip, sNote);
	end
	cControl.setTooltipText(table.concat(tTooltip, "\n"));
end

-- The roll's title takes its one modifier or its formula in, so those need
-- no line of their own: "Fortitude Save +5", and a weapon or a power by its
-- name ("Greatsword +9", "Bolt Beacon d8+2") where the card's outcome or dice
-- already say it is an attack, damage or healing. A list of modifiers, or a
-- text too long for the header, stays in the body. Returns the field it took.
local _tPlainTitles = { ["Damage"] = true, ["Damage Roll"] = true, ["Healing"] = true,
	-- PF2's carries a "Critical" pill.
	["Critical Damage"] = true };
local function isPlainTitle(sTitle)
	return _tPlainTitles[sTitle] or (sTitle == ChatCardsManager.text("Damage"));
end
function drawTitle(t, nMax)
	ChatCardsManager.clearNamedWidgets(title, VALUE_WIDGET);
	local sTitle = t.sTitle or "";
	local sName, sValue, sField = getTitleDetail(t);
	if sName then
		local sShown = sTitle;
		if (sName ~= "") and (sName ~= ChatCardsManager.text("Modifier")) and (sName ~= "Base")
				and not sTitle:lower():find(sName:lower(), 1, true) then
			if (t.sCardType == "attack") or isPlainTitle(sTitle) then
				sShown = sName;
			else
				sShown = sTitle .. ": " .. sName;
			end
		end
		local nShown = measureText(sShown, "cc_headertitle");
		local nValue = measureText(sValue, "cc_body");
		if (nShown + 4 + nValue) <= nMax then
			title.setValue(sShown);
			title.setTooltipText((sShown ~= sTitle) and sTitle or "");
			if sValue ~= "" then
				title.addTextWidget({
					name = VALUE_WIDGET .. "1", font = ChatCardsTheme.font("cc_body"), text = sValue,
					position = "topleft", x = nShown + 4 + math.floor(nValue / 2),
					-- The terminal theme's title font sits lower on its line.
					y = (ChatCardsTheme.getThemeId() == "terminal") and 11 or 9,
				});
			end
			return sField;
		end
		-- No room for the formula: it is in the total's tooltip, while the
		-- weapon's or spell's name is nowhere else.
		if (sField == "sLine2") and (sShown ~= sTitle) then
			setFittedValue(title, isPlainTitle(sTitle) and sName or sShown, "cc_headertitle", nMax);
			return sField;
		end
	end
	setFittedValue(title, sTitle, "cc_headertitle", nMax);
	return nil;
end

-- What could go in the title: a name, its value ("+9", "d8+2", or "") and the
-- field both come from; nil when the card has no such single detail.
function getTitleDetail(t)
	local sLine2, sFormula = t.sLine2 or "", t.sFormula or "";
	-- Mothership's damage comes as a plain roll card.
	local bDamage = (t.sCardType == "damage") or (t.sCardType == "heal")
		or ((t.sTitle or "") == ChatCardsManager.text("Damage"));
	if bDamage and (sFormula ~= "")
			and (sLine2:sub(-#sFormula) == sFormula) then
		return StringManager.trim(sLine2:sub(1, -#sFormula - 1)), sFormula, "sLine2";
	end
	local tMods = ChatCardsManager.decodeTags(t.sMods or "");
	local sText, sField;
	if #tMods == 1 then
		-- A coloured one is a bonus or penalty, not the roll's own.
		if (tMods[1].sStyle or "") ~= "" then
			return nil;
		end
		sText, sField = tMods[1].sText, "sMods";
	elseif (#tMods == 0) and (sLine2 == "") then
		sText, sField = t.sLine1 or "", "sLine1";
	else
		return nil;
	end
	local sName, sValue = sText:match("^(.-)%s*([%+%-][%dd]%w*)$");
	if sName and not sName:find(":", 1, true) then
		return sName, sValue, sField;
	end
	if (sField == "sMods") and (t.sCardType == "attack") then
		return sText, "", sField;
	end
	return nil;
end

-- What an outcome says: "positive", "negative" or "" (Damage, DC), and
-- whether it is a critical. Matched by its text, so system flavours
-- ("Critical!") and Spanish ones (Mothership en español: "Fallo crítico",
-- "¡Pánico!", "Superada") count; failures first, so "Critical Failure" and
-- PF2's "Critical Miss" read as one.
function readOutcome(sOutcome)
	local bCritical = (sOutcome:match("^Critical") or sOutcome:match("^Fumble") or sOutcome:match("crítico$")) ~= nil;
	if sOutcome:match("Failure") or sOutcome:match("^Fumble") or sOutcome:match("^Panic")
			or sOutcome:match("Miss$")
			or sOutcome:match("^Fallo") or sOutcome:match("Pánico") then
		return "negative", bCritical;
	elseif bCritical or sOutcome:match("^Success") or sOutcome:match("^Passed")
			or sOutcome:match("^Hit")
			or sOutcome:match("^Éxito") or sOutcome:match("^Superada") then
		return "positive", bCritical;
	end
	return "", false;
end

-- The outcome in its colour; a critical goes on a pill, with the total in
-- that colour too. Returns the width it takes.
local _bOutcomePill = false;
function drawOutcome(sOutcome)
	local sStyle, bCritical = readOutcome(sOutcome);
	local nPad = bCritical and OUTCOME_PILL_PAD or 0;
	local nWidth = (sOutcome ~= "") and (measureText(sOutcome, "cc_outcome") + OUTCOME_SLACK) or 0;
	outcome.setFont(ChatCardsTheme.font("cc_outcome"));
	if bCritical then
		-- The control is a few pixels wider than its right-aligned text.
		outcome.setFrame(ChatCardsTheme.frame("cc_tag_" .. sStyle), nPad - OUTCOME_SLACK, 0, nPad, 0);
		outcome.setColor(ChatCardsTheme.color("chip_" .. sStyle));
		total.setColor(ChatCardsTheme.color(sStyle));
	else
		if _bOutcomePill then
			outcome.setFrame("");
		end
		outcome.setColor(ChatCardsTheme.color((sStyle ~= "") and sStyle or "title"));
		total.setColor(ChatCardsTheme.color("total"));
	end
	_bOutcomePill = bCritical;
	outcome.setAnchor("top", "total", "bottom", "absolute", bCritical and -3 or -4);
	outcome.setAnchor("left", "resultbox", "right", "absolute", -nWidth - nPad);
	outcome.setAnchor("right", "resultbox", "right", "absolute", -nPad);
	return nWidth + (bCritical and (2 * nPad - OUTCOME_SLACK) or 0);
end

-- Dice, total and outcome in the header's corner. A roll with more dice than
-- fit in one row shows the first ones and a "+"; pressing
-- that puts them all in rows under the header. Returns how far those push
-- the body down, and the corner's width.
function layoutResultBox(t)
	local nDiceWidth, nDiceHeight, bBeside, nMoreWidth = setDiceResults(t.sDice or "");
	local bOutcome = ((t.sOutcome or "") ~= "");
	-- The string controls keep a few pixels to themselves.
	local nTotalWidth = measureText(t.sTotal or "", "cc_total") + 6;
	local nOutcomeWidth = drawOutcome(t.sOutcome or "");
	local nRowWidth = nTotalWidth + nMoreWidth;
	if bBeside and (nDiceWidth > 0) then
		nRowWidth = nRowWidth + 4 + nDiceWidth;
	end
	local nBoxWidth = math.max(nRowWidth, nOutcomeWidth);

	local nTotalTop = math.floor((HEADER_HEIGHT - TOTAL_HEIGHT - (bOutcome and OUTCOME_HEIGHT or 0)) / 2);
	local nDiceTop = HEADER_HEIGHT + 4;
	if bBeside then
		-- Level with the number.
		nDiceTop = nTotalTop + math.floor((TOTAL_HEIGHT - nDiceHeight) / 2);
	end

	resultbox.setAnchoredWidth(nBoxWidth);
	resultbox.setAnchoredHeight(HEADER_HEIGHT);
	total.setAnchoredWidth(nTotalWidth);
	total.setAnchor("top", "resultbox", "top", "absolute", nTotalTop);
	diceresults.setAnchor("top", "resultbox", "top", "absolute", nDiceTop);
	moredice.setAnchor("top", "resultbox", "top", "absolute", nTotalTop + math.floor((TOTAL_HEIGHT - GLYPH) / 2));
	if bBeside then
		diceresults.setAnchor("right", "total", "left", "absolute", -4 - nMoreWidth);
	else
		diceresults.setAnchor("right", "resultbox", "right", "absolute", 0);
	end
	return bBeside and 0 or (nDiceHeight + 4), nBoxWidth;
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
-- A button's icon and the gap to its label, the space between two buttons,
-- and a row's height when they are stacked (its own 24 plus a gap).
local ACTION_ICON_W = 32;
local ACTION_SPACING = 16;
local ACTION_ROW_H = 28;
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
		return "pending", ChatCardsManager.getCardActionPendingLabel(sSpec, _tData), "pending";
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
	-- Two that do not fit side by side go one under the other.
	local nTogether = ACTION_SPACING;
	for _, tAction in ipairs(tShown) do
		local nLabel = measureText(tAction.sText or "", "cc_bodybold");
		nTogether = nTogether + ACTION_ICON_W + nLabel;
	end
	local bStacked = (#tShown == 2) and ((_nBodyWidth or 0) > 0) and (nTogether > _nBodyWidth);
	actionbutton2.setAnchor("top", "actionanchor", "top", "absolute", bStacked and ACTION_ROW_H or 0);
	if bStacked then
		actionbutton2.setAnchor("left", "actionanchor", "left", "absolute", 0);
	else
		actionbutton2.setAnchor("left", "actionanchor", "right", "relative", ACTION_SPACING);
	end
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
	if bStacked then
		nMax = nMax + ACTION_ROW_H;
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

-- Whether this is the damage (or healing) roll against that target, asked
-- once per applied message (see ChatCardsManager.isAppliedByShownRoll).
-- tWords: how an adapter words its card (Mothership), when not as below.
local _bAppliedClaimed = false;
function claimApplied(sTarget, bDamage, tWords)
	local sTargetLine = tWords and tWords.sLine1 or ("Target: " .. sTarget);
	if _bAppliedClaimed or not _tData or (_tData.sLine1 ~= sTargetLine) then
		return false;
	end
	local sOutcome = _tData.sOutcome or "";
	local bKind;
	if tWords then
		bKind = (sOutcome == tWords.sOutcome);
	elseif bDamage then
		bKind = (sOutcome == "Damage");
	else
		bKind = (sOutcome == "Healing") or (sOutcome == "Temp HP");
	end
	_bAppliedClaimed = bKind;
	return bKind;
end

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
-- actually taller) and chips. Re-runnable: each part
-- drops its previous widgets first, and the same data gives the same sizes.
-- sLifted: the field the title already shows. Returns the lines' heights and
-- the chip row's width.
function renderBody(t, sLifted)
	local function get(sField)
		return (sField ~= sLifted) and t[sField] or "";
	end
	local nLine1, nWidth = setBodyLine(line1, get("sLine1"));
	_nLine1Width = nWidth;
	local nLine2 = setModifierLine(line2, get("sMods"));
	if nLine2 == 0 then
		nLine2 = setBodyLine(line2, get("sLine2"));
	end

	return nLine1, nLine2, setTags(t.sTags or "");
end

-- Card theme changed (ChatCardsManager.reapplyTheme): lay it all out again,
-- since the themes' fonts differ in width.
function applyTheme()
	if _tData then
		layoutCard();
	end
end

-- Re-run whenever the results re-render: their height depends on the card's
-- width.
function updateCardHeight()
	-- Only a header: the avatar down to the card's edge (an outcome, on its
	-- pill, needs the slot's last pixels).
	if _bBare and (_nActionHeight == 0) then
		local nBottom = _bOutcome and 6 or 3;
		sizer.setAnchoredHeight(nBottom);
		cardheight.setAnchoredHeight(HEADER_HEIGHT + nBottom - INSET);
		return;
	end
	sizer.setAnchoredHeight(9);
	-- ... + results, + chips, + action row, + bottom pad.
	local nNeeds = _nLeftBase + _nResultsHeight
		+ (_bChips and 14 or 0) + _nActionHeight
		+ ((_nActionHeight > 0) and ACTION_BOTTOM_PAD or 4) + INSET;
	-- The sum above assumes the header's nominal heights; a theme with
	-- taller fonts (Terminal) pushes the rows lower. Once laid out, the
	-- action row's real bottom is what the card must clear, with a margin
	-- off the card's bottom edge.
	local nActionBottom = measureActionBottom();
	if nActionBottom then
		nNeeds = math.max(nNeeds, nActionBottom + ACTION_BOTTOM_PAD + INSET);
	end
	cardheight.setAnchoredHeight(nNeeds - (2 * INSET));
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
	-- The card's real width, known from the first layout.
	if _tData and (getBodyWidth() ~= _nBodyWidth) then
		layoutCard();
		return;
	end
	local nWidth = _nBodyWidth;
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

-- Fill a body line ("Target: Elara (AC 13)"): the "Label:" part in bold and
-- the value after it in the regular body font, wrapped to the card's width.
-- Returns the height used and the last line's width. Widgets are positioned
-- by their centre, so each is measured first.
function setBodyLine(cLine, sText)
	ChatCardsManager.clearNamedWidgets(cLine, LINE_WIDGET);
	if sText == "" then
		cLine.setAnchoredHeight(0);
		return 0, 0;
	end

	-- Lines without a "Label:" prefix render entirely in the body font
	local sLabel, sValue = sText:match("^([^:]+:)%s*(.*)$");
	if not sLabel then
		sLabel = "";
		sValue = sText;
	end

	local nX, nY, nWidgets = 0, 0, 0;
	local function add(sPiece, sFont, nWidth)
		nWidgets = nWidgets + 1;
		cLine.addTextWidget({
			name = LINE_WIDGET .. nWidgets, font = ChatCardsTheme.font(sFont), text = sPiece,
			position = "topleft", x = nX + math.floor(nWidth / 2), y = nY + (BODY_LINE_HEIGHT / 2),
		});
	end
	if sLabel ~= "" then
		local nWidth = measureText(sLabel, "cc_bodybold");
		add(sLabel, "cc_bodybold", nWidth);
		nX = nWidth + 4;
	end
	-- As many words per line as fit, each line one widget.
	local sLine, nLine = "", 0;
	for sWord in sValue:gmatch("%S+") do
		local sTry = (sLine == "") and sWord or (sLine .. " " .. sWord);
		local nTry = measureText(sTry, "cc_body");
		if (sLine ~= "") and ((nX + nTry) > _nBodyWidth) then
			add(sLine, "cc_body", nLine);
			nX = 0;
			nY = nY + BODY_LINE_STEP;
			sTry = sWord;
			nTry = measureText(sWord, "cc_body");
		end
		sLine, nLine = sTry, nTry;
	end
	if sLine ~= "" then
		add(sLine, "cc_body", nLine);
		nX = nX + nLine;
	end
	cLine.setAnchoredHeight(nY + BODY_LINE_HEIGHT);
	return nY + BODY_LINE_HEIGHT, nX;
end

-- Fill the pill controls from the card's encoded tag list. Slots are filled
-- in order (empty ones collapse, and the row is a single line), so a
-- provider should return its most important tags first; anything past the
-- last slot is dropped. Returns the width of the row, 0 without tags.

function setTags(sTags)
	_tChipControls = _tChipControls or { chip1, chip2, chip3, chip4, chip5, chip6 };
	local tTags = ChatCardsManager.decodeTags(sTags);
	local nWidth = 0;
	for i, cChip in ipairs(_tChipControls) do
		local tTag = tTags[i];
		if tTag then
			nWidth = nWidth + ((i > 1) and CHIP_GAP or 0) + (cChip.setText(tTag.sText, tTag.sStyle) or 0);
		else
			cChip.setText("", nil);
		end
	end
	return nWidth;
end

-- Modifier row: segments encoded by the ruleset ("Crossbow, Light +3;Bless
-- +1d4:positive"), joined here with a middot. Only each segment's *value* is
-- coloured — the trailing +/- token — and only when the segment carries a
-- style, so the roll's own bonus stays plain. A list too long for the line
-- goes on in the next one, whole segments at a time. Returns the height used.
function setModifierLine(cLine, sMods)
	ChatCardsManager.clearNamedWidgets(cLine, LINE_WIDGET);
	local tSegments = ChatCardsManager.decodeTags(sMods);
	if #tSegments == 0 then
		cLine.setAnchoredHeight(0);
		return 0;
	end

	local tSegmentColors = {
		positive = ChatCardsTheme.color("positive"),
		negative = ChatCardsTheme.color("negative"),
	};
	local SEPARATOR = " \194\183 ";

	-- Widgets are positioned by their centre, so each piece is measured and
	-- the pen advances by its width.
	local nX, nY, nPieces = 0, 0, 0;
	local function addPiece(sText, sColor)
		if (sText or "") == "" then
			return;
		end
		nPieces = nPieces + 1;
		local nWidth = measureText(sText, "cc_body");
		local wPiece = cLine.addTextWidget({
			name = LINE_WIDGET .. nPieces, font = ChatCardsTheme.font("cc_body"), text = sText,
			position = "topleft", x = nX + math.floor(nWidth / 2), y = nY + (BODY_LINE_HEIGHT / 2),
		});
		if wPiece and sColor then
			wPiece.setColor(sColor);
		end
		nX = nX + nWidth;
	end

	for i, tSegment in ipairs(tSegments) do
		if i > 1 then
			if (nX + measureText(SEPARATOR .. tSegment.sText, "cc_body")) > _nBodyWidth then
				nX = 0;
				nY = nY + BODY_LINE_STEP;
			else
				addPiece(SEPARATOR, nil);
			end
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
	cLine.setAnchoredHeight(nY + BODY_LINE_HEIGHT);
	return nY + BODY_LINE_HEIGHT;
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
-- same way native chat dims them. Up to _nBeside sit beside the total; of
-- more, the first ones, with a "+" in the last one's place, or all of them
-- in rows under the header once that is pressed. Returns the width and
-- height used, whether the dice go beside the total, and the "+"'s width.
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
	local bMany = (nCount > _nBeside);
	local nMoreWidth = setMoreDice(bMany and nCount or 0);
	if nCount == 0 then
		diceresults.setAnchoredWidth(0);
		diceresults.setAnchoredHeight(0);
		return 0, 0, true, 0;
	end

	local bBeside = not (bMany and _bDiceOpen);
	local nPerRow;
	if bBeside then
		while bMany and (#tItems >= _nBeside) do
			table.remove(tItems);
		end
		nPerRow = #tItems;
	else
		nPerRow = math.min(nCount, math.max(1, math.floor((_nBodyWidth + GAP) / (GLYPH + GAP))));
	end
	local nRows = math.ceil(#tItems / nPerRow);
	local nWidth = bBeside and ((nPerRow * (GLYPH + GAP)) - GAP) or _nBodyWidth;
	local nHeight = (nRows * (GLYPH + GAP)) - GAP;
	diceresults.setAnchoredWidth(nWidth);
	diceresults.setAnchoredHeight(nHeight);

	for i, tItem in ipairs(tItems) do
		local nRow = math.floor((i - 1) / nPerRow);
		local nCol = (i - 1) % nPerRow;
		local x = (nCol * (GLYPH + GAP)) + (GLYPH / 2);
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
	return nWidth, nHeight, bBeside, nMoreWidth;
end

-- The "+" beside the total of a roll with more dice than fit (nCount, 0 when
-- they do): a die-sized square, a minus sign while they all show. No number
-- on it, since "+2" beside dice reads as a modifier: that is in the tooltip.
-- Returns the width it takes.
local MORE_WIDGET = "ccmore";
function setMoreDice(nCount)
	ChatCardsManager.clearNamedWidgets(moredice, MORE_WIDGET);
	moredice.setVisible(nCount > 0);
	moredice.setAnchoredWidth((nCount > 0) and GLYPH or 0);
	if nCount == 0 then
		return 0;
	end
	local wTile = moredice.addBitmapWidget({
		name = MORE_WIDGET .. "1", icon = "cc_die_d6", position = "topleft",
		x = GLYPH / 2, y = GLYPH / 2, w = GLYPH, h = GLYPH,
	});
	if wTile then
		wTile.setColor(ChatCardsTheme.color("die_dropped"));
	end
	moredice.addTextWidget({
		name = MORE_WIDGET .. "2", font = ChatCardsTheme.font("cc_outcome"),
		text = _bDiceOpen and "\226\136\146" or "+", position = "topleft",
		x = GLYPH / 2, y = GLYPH / 2,
	});
	moredice.setTooltipText(_bDiceOpen and ChatCardsManager.text("Show fewer dice")
		or string.format(ChatCardsManager.text("Show all %d dice"), nCount));
	onMoreDiceHover(false);
	return GLYPH + GAP;
end

function onMoreDiceHover(bOver)
	local w = moredice.findWidget(MORE_WIDGET .. "2");
	if w then
		w.setColor(ChatCardsTheme.color(bOver and "title" or "name"));
	end
end

function onMoreDice()
	_bDiceOpen = not _bDiceOpen;
	layoutCard();
	if _bDiceOpen then
		ChatCardsManager.revealCard(self);
	end
end
