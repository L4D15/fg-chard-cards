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
local FALLBACK_WIDTH = 300;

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
-- drop out, and so do empty rows. Up to three rows of two parts; the
-- first row shares the chips' row, unless it starts with "!" (a row of
-- its own: its buttons are too wide to sit beside the chips).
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
		return "done", ChatCardsManager.getCardActionPendingLabel(sSpec);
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
			-- Kept off the chips' row: an empty first row under them.
			if tRow.bOwnRow and (#tShownRows == 0) and hasChips() then
				table.insert(tShownRows, {});
			end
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
		for i = 2, 1, -1 do
			local cSlot = self["actionbutton" .. r .. "_" .. i];
			local tAction = tShown[#tShown - (2 - i)];
			local nHeight = 0;
			if tAction then
				_tSlotSpecs[cSlot.getName()] = tAction.sSpec;
				if tAction.sState == "button" then
					nHeight = cSlot.setLabel(tAction.sText);
				else
					nHeight = cSlot.setLabel(tAction.sText, true, tAction.sColor);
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
	local tHeights = renderActions();
	local nChips = (#tTags > 0) and CHIP_HEIGHT or 0;
	local nRow = math.max(tHeights[1], nChips);
	if nRow > 0 then
		chippad.setAnchoredHeight(ROW_GAP + math.floor((nRow - nChips) / 2));
		rowend.setAnchoredHeight(ROW_GAP + nRow);
	else
		chippad.setAnchoredHeight(0);
		rowend.setAnchoredHeight(0);
	end
	rowend2.setAnchoredHeight((tHeights[2] > 0) and (ROW_GAP + tHeights[2]) or 0);
	rowend3.setAnchoredHeight((tHeights[3] > 0) and (ROW_GAP + tHeights[3]) or 0);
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
	local nWidth = sentence.getSize();
	if (nWidth or 0) > 0 then
		return nWidth;
	end
	local nCardWidth = getSize();
	if (nCardWidth or 0) > (2 * INSET) then
		return nCardWidth - (2 * INSET);
	end
	return FALLBACK_WIDTH;
end

-- The full stop rides on the last segment, so it never wraps alone.
function getSentenceSegments()
	local sFontText = ChatCardsTheme.font("cc_body");
	local sFontBold = ChatCardsTheme.font("cc_bodybold");
	local sTarget = _tData.sTarget or "";
	local sAmount = _tData.sAmount or "";
	local sVerb = _tData.sVerb or "";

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
		table.insert(tSegments, { sText = sAmount, sFont = sFontBold });
		table.insert(tSegments, { sText = sOf .. ".", sFont = sFontText });
	elseif sAmount ~= "" then
		table.insert(tSegments, { sText = sVerb, sFont = sFontText });
		table.insert(tSegments, { sText = sAmount .. ".", sFont = sFontBold });
	else
		table.insert(tSegments, { sText = sVerb .. ".", sFont = sFontText });
	end
	for sLine in (_tData.sNotes or ""):gmatch("[^\n]+") do
		table.insert(tSegments, { sText = sLine, sFont = sFontText, bNewLine = true });
	end
	return tSegments;
end
