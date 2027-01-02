--
-- ChatCards: applied damage / healing card. "**Ripley** takes **16
-- damage**." with the target linked to their sheet, the adapter's notes
-- ("Wound: Serious - Broken arm", "Status: Wounded") on lines of their own
-- under it, and the outcomes worth spotting at a glance as chips below
-- (Mothership's armour: blocked, reduced, destroyed). Built locally on each
-- client from the parsed chat message (see the adapter's message
-- formatter), so the data never travels as an OOB payload.
--
-- t: { sTarget, sVerb ("takes"), sAmount ("16 damage", may be empty),
--      sNotes (lines joined by "\n"), sTags (ChatCardsManager.encodeTags),
--      sOf ("out of 27": what was attempted, when less landed),
--      sAction (a card action an adapter registered, optional), shown as
--      a button on its own row, flush right, then as a note once done }
--

local LINE_HEIGHT = 18;
-- The sentence control's left/right anchors, for its width before the
-- first layout (see chatcard_effect.lua).
local INSET = 17;

local _tData = nil;
local _nRenderedWidth = nil;
local _tChipControls = nil;

function onClose()
	ChatCardsManager.releaseControlState(sentence);
	ChatCardsManager.unregisterCard((_tData or {}).sCardId);
end

function setData(t)
	_tData = t;
	_nRenderedWidth = nil;
	setTags(t.sTags or "");
	renderSentence();
end

-- The actions (specs "id" or "id:arg"): sActions lists rows separated by
-- ";", the parts of one row joined by "+" ("wound;deathsave+reveal": the
-- wound button, then the death save's note with its reveal button beside
-- it); a lone sAction is one row. Each part is a button where its
-- registered action says it applies (who is looking, the state of what it
-- would change), and a plain note once taken — the outcome it reported
-- (here or, by the card's sCardId, from whoever pressed it elsewhere), or
-- the action's own done label. Parts with nothing to show for this client
-- drop out, and so do empty rows. Up to three rows of two parts, under
-- the chips and left-aligned like a power card's rows (a leading "!" on a
-- row, which used to keep it off the chips' row, is still accepted).
local _tActionState = {};
local _tSlotSpecs = {};
local MAX_ROWS = 3;

local function getActionRows()
	local tRows = {};
	local sList = (_tData and (_tData.sActions or _tData.sAction)) or "";
	for sRow in sList:gmatch("[^;]+") do
		local tRow = {};
		if sRow:sub(1, 1) == "!" then
			tRow.bOwnRow = true;
			sRow = sRow:sub(2);
		end
		for sSpec in sRow:gmatch("[^+]+") do
			table.insert(tRow, sSpec);
		end
		table.insert(tRows, tRow);
	end
	return tRows;
end

local function getActionSpecs()
	local tSpecs = {};
	for _, tRow in ipairs(getActionRows()) do
		for _, sSpec in ipairs(tRow) do
			table.insert(tSpecs, sSpec);
		end
	end
	return tSpecs;
end

local function getActionState(sSpec)
	local tState = _tActionState[sSpec] or {};
	if (tState.sDone or "") ~= "" then
		return "done", tState.sDone, tState.sStyle;
	end
	if tState.bPending then
		return "done", ChatCardsManager.getCardActionPendingLabel(sSpec), "pending";
	end
	if tState.bDone or ChatCardsManager.isCardActionDone(sSpec, _tData) then
		return "done", ChatCardsManager.getCardActionDoneLabel(sSpec);
	end
	if ChatCardsManager.isCardActionAvailable(sSpec, _tData) then
		return "button", ChatCardsManager.getCardActionLabel(sSpec, _tData);
	end
	return nil;
end

local _nChips = 0;
function hasChips()
	return _nChips > 0;
end

-- Draws the shown rows; returns each physical row's height (0: empty).
local function renderActions()
	local tShownRows = {};
	for _, tRow in ipairs(getActionRows()) do
		local tShown = {};
		for _, sSpec in ipairs(tRow) do
			local sState, sText, sColor = getActionState(sSpec);
			if sState and ((sText or "") ~= "") then
				table.insert(tShown, { sSpec = sSpec, sState = sState, sText = sText, sColor = sColor });
			end
		end
		if #tShown > 0 then
			table.insert(tShownRows, tShown);
		end
	end
	_tSlotSpecs = {};
	local tHeights = {};
	for r = 1, MAX_ROWS do
		local tShown = tShownRows[r] or {};
		while #tShown > 2 do
			table.remove(tShown, 1);
		end
		local nMax = 0;
		for i = 1, 2 do
			local cSlot = self["actionbutton" .. r .. "_" .. i];
			local tAction = tShown[i];
			local nHeight = 0;
			if tAction then
				_tSlotSpecs[cSlot.getName()] = tAction.sSpec;
				local sIcon = ChatCardsManager.getCardActionIcon(tAction.sSpec, _tData);
				if tAction.sState == "button" then
					nHeight = cSlot.setLabel(tAction.sText, false, nil, sIcon);
				else
					nHeight = cSlot.setLabel(tAction.sText, true, tAction.sColor, sIcon);
				end
			else
				cSlot.setLabel("");
			end
			nMax = math.max(nMax, nHeight or 0);
		end
		tHeights[r] = nMax;
	end
	return tHeights;
end

function onActionClicked(sName)
	local sSpec = _tSlotSpecs[sName];
	if not sSpec or (getActionState(sSpec) ~= "button") then
		return;
	end
	-- Once per card. An action that knows its outcome returns it; one
	-- resolved elsewhere (a roll, the host) stays pending until updateCard;
	-- false: nothing happened yet (it asked for something first).
	local sDone, sStyle = ChatCardsManager.runCardAction(sSpec, _tData);
	if sDone == false then
		return;
	end
	if (sDone or "") ~= "" then
		_tActionState[sSpec] = { sDone = sDone, sStyle = sStyle };
	elseif ChatCardsManager.getCardActionPendingLabel(sSpec) ~= ChatCardsManager.getCardActionDoneLabel(sSpec) then
		_tActionState[sSpec] = { bPending = true };
	else
		_tActionState[sSpec] = { bDone = true };
	end
	setTags(_tData.sTags or "");
end

-- An action started from elsewhere (a picker it opened): pending until its
-- outcome arrives. sSpec may be just the action id.
function setActionPending(sSpec)
	for _, sCardSpec in ipairs(getActionSpecs()) do
		if (sSpec == nil) or (sCardSpec == sSpec) or (sCardSpec:match("^[^:]*") == sSpec) then
			local tState = _tActionState[sCardSpec] or {};
			if (tState.sDone or "") == "" then
				_tActionState[sCardSpec] = { bPending = true };
			end
		end
	end
	setTags(_tData.sTags or "");
end

-- An action's outcome, addressed to this card by its sCardId
-- (ChatCardsManager.sendCardActionDone), on every client that shows it.
-- The key is the action's spec, or just its id. A reveal (sReveal "1")
-- replaces the amount and notes instead.
function updateCard(msg)
	if not _tData then
		return;
	end
	-- Text held back from this client (Mothership's hidden death save),
	-- now shown in clear.
	if msg.sReveal == "1" then
		_tData.sAmount = msg.sRevealAmount or _tData.sAmount;
		_tData.sNotes = msg.sRevealNotes or _tData.sNotes;
		_nRenderedWidth = nil;
		renderSentence();
		return;
	end
	if (msg.sActionDone or "") == "" then
		return;
	end
	local sKey = msg.sActionKey or "";
	for _, sSpec in ipairs(getActionSpecs()) do
		if (sKey == "") or (sSpec == sKey) or (sSpec:match("^[^:]*") == sKey) then
			_tActionState[sSpec] = { sDone = msg.sActionDone, sStyle = msg.sActionStyle or "" };
			if sKey == "" then
				break;
			end
		end
	end
	setTags(_tData.sTags or "");
end

-- Card theme changed: words, chips and the button are widgets in the old
-- fonts/frames.
function applyTheme()
	if not _tData then
		return;
	end
	setTags(_tData.sTags or "");
	_nRenderedWidth = nil;
	renderSentence();
end

-- The row under the sentence: 4px below it, as tall as its tallest part
-- (the button, or a 14px chip); chips centred on the button.
local ROW_GAP = 4;
local CHIP_HEIGHT = 14;

function setTags(sTags)
	_tChipControls = _tChipControls or { chip1, chip2, chip3, chip4 };
	local tTags = ChatCardsManager.decodeTags(sTags);
	_nChips = #tTags;
	for i, cChip in ipairs(_tChipControls) do
		local tTag = tTags[i];
		if tTag then
			cChip.setText(tTag.sText, tTag.sStyle);
		else
			cChip.setText("", nil);
		end
	end
	-- The chips' row, then up to three action rows under it, each left-
	-- aligned like a power card's rows.
	local tHeights = renderActions();
	if #tTags > 0 then
		chippad.setAnchoredHeight(ROW_GAP);
		rowend.setAnchoredHeight(ROW_GAP + CHIP_HEIGHT);
	else
		chippad.setAnchoredHeight(0);
		rowend.setAnchoredHeight(0);
	end
	rowend2.setAnchoredHeight((tHeights[1] > 0) and (ROW_GAP + tHeights[1]) or 0);
	rowend3.setAnchoredHeight((tHeights[2] > 0) and (ROW_GAP + tHeights[2]) or 0);
	rowend4.setAnchoredHeight((tHeights[3] > 0) and (ROW_GAP + tHeights[3]) or 0);
end

function renderSentence()
	if not _tData then
		return;
	end
	local nWidth = getSentenceWidth();
	if nWidth == _nRenderedWidth then
		return;
	end
	_nRenderedWidth = nWidth;
	local nHeight = ChatCardsManager.setRichText(sentence, getSentenceSegments(), nWidth, LINE_HEIGHT);
	sentence.setAnchoredHeight(nHeight);
end

function getSentenceWidth()
	return ChatCardsManager.getCardTextWidth(self, sentence, INSET);
end

-- The full stop rides on the last segment, so it never wraps alone.
function getSentenceSegments()
	local sFontText = ChatCardsTheme.font("cc_body");
	local sFontBold = ChatCardsTheme.font("cc_bodybold");
	local sTarget = _tData.sTarget or "";
	local sAmount = _tData.sAmount or "";
	local sVerb = _tData.sVerb or "";
	-- The adapter says what the amount is for its target: "negative"
	-- (damage) or "positive" (healing); plain when neither (no damage).
	local sTone = _tData.sTone or "";
	local sAmountColor = (sTone ~= "") and ChatCardsTheme.color(sTone) or nil;

	local tSegments = {};
	local tTarget = ChatCardsManager.applyActorLink(
		{ sText = sTarget, sFont = sFontBold },
		ChatCardsManager.getActorNodeByName(sTarget));
	table.insert(tSegments, tTarget);
	local sOf = _tData.sOf or "";
	if (sAmount ~= "") and (sOf ~= "") then
		-- "takes **14 damage** out of 27.": what landed after armour,
		-- against what was rolled.
		table.insert(tSegments, { sText = sVerb, sFont = sFontText });
		table.insert(tSegments, { sText = sAmount, sFont = sFontBold, sColor = sAmountColor });
		table.insert(tSegments, { sText = sOf .. ".", sFont = sFontText });
	elseif sAmount ~= "" then
		table.insert(tSegments, { sText = sVerb, sFont = sFontText });
		table.insert(tSegments, { sText = sAmount .. ".", sFont = sFontBold, sColor = sAmountColor });
	else
		table.insert(tSegments, { sText = sVerb .. ".", sFont = sFontText });
	end
	for sLine in (_tData.sNotes or ""):gmatch("[^\n]+") do
		table.insert(tSegments, { sText = sLine, sFont = sFontText, bNewLine = true });
	end
	return tSegments;
end
