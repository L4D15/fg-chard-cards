--
-- ChatCards: effect card, for the applied notice and the lifecycle notices
-- (expired, disabled, ...). The sentence names the source, the effect and the
-- target in bold, so it is drawn as text widgets rather than set on a string
-- control (see ChatCardsManager.setRichText).
--

-- The sentence's words in the table's language (ChatCardsManager.text).
local function T(s)
	return ChatCardsManager.text(s);
end

-- Themed fonts, resolved at the top of every getSentenceSegments (the card
-- theme can change between renders).
local FONT_TEXT, FONT_BOLD;
local LINE_HEIGHT = 18;
-- The sentence control's left/right anchors, used to derive its width from the
-- card's when the control cannot report its own yet.
local INSET = 17;
-- Only reached if neither the control nor the card knows its width yet (i.e.
-- before the first layout): enough for the sentence to wrap sensibly on the
-- default chat panel, and corrected by the first onFirstLayout/resize.
local FALLBACK_WIDTH = 300;

local _tData = nil;
local _nRenderedWidth = nil;

-- No weak tables in FG's sandbox: the manager's link state is released by
-- hand when the card closes.
function onClose()
	ChatCardsManager.releaseControlState(sentence);
end

function setData(t)
	_tData = t;

	_nRenderedWidth = nil;
	renderSentence();
end

-- Card theme changed (ChatCardsManager.reapplyTheme): the sentence's words
-- are widgets in the old fonts, so drop the width memo and draw again.
function applyTheme()
	_nRenderedWidth = nil;
	renderSentence();
end

-- Draw (or redraw) the sentence at the card's current width. Re-entrant by
-- design: the sentence control calls this from its layout events, and the
-- width check keeps the height change made here from bouncing back as another
-- render.
function renderSentence()
	if not _tData then
		return;
	end
	local nWidth = getSentenceWidth();
	if nWidth == _nRenderedWidth then
		return;
	end
	_nRenderedWidth = nWidth;

	local nHeight = ChatCardsManager.setRichText(sentence, getCardSegments(), nWidth, LINE_HEIGHT);
	sentence.setAnchoredHeight(nHeight);
end

function getSentenceWidth()
	local nWidth = sentence.getSize();
	if (nWidth or 0) > 0 then
		return nWidth;
	end
	-- This is a windowclass script, so the window's own methods are globals
	-- here ("window" only exists in control scripts).
	local nCardWidth = getSize();
	if (nCardWidth or 0) > (2 * INSET) then
		return nCardWidth - (2 * INSET);
	end
	return FALLBACK_WIDTH;
end

-- "**Wololo** applies the effect **LIGHT** to **Elara Brightwood**.", or when
-- the effect has no separate source (none at all, or the target did it to
-- themselves): "**Elara Brightwood** gains the effect **LIGHT**."
-- The full stop rides on the last bold segment so it can never wrap onto a
-- line of its own.
-- The names came out of the notice text, so their sheets are looked up by
-- display name (CT first) — where that resolves, the name links to the
-- sheet; link handling lives in the manager.
local function actorSegment(sName, sSuffix)
	return ChatCardsManager.applyActorLink(
		{ sText = sName .. (sSuffix or ""), sFont = FONT_BOLD },
		ChatCardsManager.getActorNodeByName(sName));
end

-- The sentence, then the effect's rules text (sLogic) on lines of its own
-- in the effect-logic font. One rich-text control for both: a separate
-- string control under the sentence, left empty, kept the card from
-- growing when the sentence wrapped.
function getCardSegments()
	local tSegments = getSentenceSegments();
	local sFontLogic = ChatCardsTheme.font("cc_effectlogic");
	for sLine in ((_tData and _tData.sLogic) or ""):gmatch("[^\n]+") do
		table.insert(tSegments, { sText = sLine, sFont = sFontLogic, bNewLine = true });
	end
	return tSegments;
end

function getSentenceSegments()
	FONT_TEXT = ChatCardsTheme.font("cc_body");
	FONT_BOLD = ChatCardsTheme.font("cc_bodybold");
	local sName = _tData.sName or "";
	-- Next-roll modifier variant ("**Bodyguard** experience will apply
	-- **+1** to next roll of **Romualda**."): sBonus is the signed amount,
	-- coloured like the roll cards' modifier values; sKind is the system's
	-- word for the source ("experience"); sFailed marks a DC-gated
	-- application that missed (nothing reached the modifier stack). The
	-- actor node travels on the payload, so the name links directly.
	local sBonus = _tData.sBonus or "";
	if sBonus ~= "" then
		local sApply = (_tData.sFailed == "1") and "failed to apply" or "will apply";
		if (_tData.sKind or "") ~= "" then
			sApply = _tData.sKind .. " " .. sApply;
		end
		return {
			{ sText = sName, sFont = FONT_BOLD },
			{ sText = sApply, sFont = FONT_TEXT },
			{
				sText = sBonus, sFont = FONT_BOLD,
				sColor = ChatCardsTheme.color(sBonus:match("^%-") and "negative" or "positive"),
			},
			{ sText = "to next roll of", sFont = FONT_TEXT },
			ChatCardsManager.applyActorLink(
				{ sText = (_tData.sActorName or "") .. ".", sFont = FONT_BOLD },
				_tData.sActorNode or ""),
		};
	end

	local sSource = _tData.sSource or "";
	local sTarget = _tData.sTarget or "";
	-- Status notice, phrased by the parser: "The effect **Bless** on
	-- **Elara Brightwood** expired.", or with bStatusFirst "Effect **Prone**
	-- already exists on **Acolyte**." (the "on ..." only when the actor is
	-- known). The full stop rides on the last segment either way.
	local sStatus = _tData.sStatus or "";
	if sStatus ~= "" then
		if _tData.bStatusFirst then
			local tSegments = {
				{ sText = T("Effect"), sFont = FONT_TEXT },
				{ sText = sName, sFont = FONT_BOLD },
			};
			if sTarget ~= "" then
				table.insert(tSegments, { sText = T(sStatus) .. " " .. T("on"), sFont = FONT_TEXT });
				table.insert(tSegments, actorSegment(sTarget, "."));
			else
				table.insert(tSegments, { sText = T(sStatus) .. ".", sFont = FONT_TEXT });
			end
			return tSegments;
		end
		local tSegments = {
			{ sText = T("The effect"), sFont = FONT_TEXT },
			{ sText = sName, sFont = FONT_BOLD },
		};
		if sTarget ~= "" then
			table.insert(tSegments, { sText = T("on"), sFont = FONT_TEXT });
			table.insert(tSegments, actorSegment(sTarget));
		end
		table.insert(tSegments, { sText = T(sStatus) .. ".", sFont = FONT_TEXT });
		return tSegments;
	end
	if (sSource ~= "") and (sSource ~= sTarget) then
		return {
			actorSegment(sSource),
			{ sText = T("applies the effect"), sFont = FONT_TEXT },
			{ sText = sName, sFont = FONT_BOLD },
			{ sText = T("to"), sFont = FONT_TEXT },
			actorSegment(sTarget, "."),
		};
	end
	return {
		actorSegment(sTarget),
		{ sText = T("gains the effect"), sFont = FONT_TEXT },
		{ sText = sName .. ".", sFont = FONT_BOLD },
	};
end
