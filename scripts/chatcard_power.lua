--
-- ChatCards: power-use / spell-cast card. The header mirrors the roll cards
-- (portrait, actor name, player name) with the power's name in the title
-- slot, linking to its record; the action rows follow, and the description
-- folds at the bottom.
--

-- The description sets its own, tighter leading (the body font is 14px).
local DESC_LINE_HEIGHT = 16;
local PARAGRAPH_GAP = 5;
-- The description control's left/right anchors (width derivation; see
-- ChatCardsManager.getCardTextWidth).
local INSET = 17;

-- Action-row geometry: button on the left, the row's description next to
-- it, the results inline after it behind a middot (bold, tinted by outcome,
-- with a success/failure mark where the roll has one).
local BUTTON_SIZE = 22;
local ROW_H = 24;
-- Row-group lines (see layoutLines): a section header and the fold line.
local HEADER_H = 22;
local FOLD_H = 20;
local GAP_H = 9;
local ROW_TEXT_X = BUTTON_SIZE + 8;
-- A row whose text or results don't fit goes on in lines under the first.
-- The tooltip has the whole text past the last one.
local ROW_LINE_STEP = 17;
local MAX_TEXT_LINES = 4;
local ICON_GAP = 3;
local ROW_WIDGET = "actrow";

local _tData = nil;
local _nRenderedWidth = nil;
local _tRows = {};
-- The laid-out lines: { sKind = "row" | "header" | "fold", nY, nH, ... }.
local _tLines = {};
local _nHoverLine = nil;
local _wFold = nil;
-- The fold of the sections that did not happen, opened locally.
local _bShowOthers = false;
local _tResults = {};
local _sDesc = "";
local _bExpanded = false;

-- No weak tables in FG's sandbox: the manager's link state is released by
-- hand when the card closes (the desc renders through setRichText, and the
-- name/title carry control links), and so is the card-id registry entry
-- that routes result updates here.
function onClose()
	ChatCardsManager.releaseControlState(desc, name, title);
	ChatCardsManager.unregisterCard((_tData or {}).sCardId);
end

function setData(t)
	_tData = t;

	name.setValue(t.sName or "");
	ChatCardsManager.setActorNameLink(name, t.sActorNode);
	name.setTooltipText(ChatCardsManager.getUserNote(t, "Used by %s"));
	title.setValue(t.sPower or "");
	-- The power's name opens its record where the node resolves (the
	-- caster's client, the GM, loaded library records). The record class
	-- rides the payload when the sender knew it (Daggerheart's sheet rows),
	-- else it is the system adapter's ("power" on 5E — a 5E class, not a
	-- CoreRPG one); without either the title stays plain text.
	local sPowerNode = t.sPowerNode or "";
	local sPowerClass = t.sPowerClass or "";
	if sPowerClass == "" then
		sPowerClass = ChatCardsCore.getPowerRecordClass();
	end
	if (sPowerNode ~= "") and (sPowerClass ~= "") and DB.findNode(sPowerNode) then
		-- Restores to the theme colour of cc_headertitle, the title's font.
		ChatCardsManager.setControlLink(title, sPowerClass, sPowerNode, "title");
	end
	ChatCardsManager.setCardPortrait(porticon, tokenview, portraitframe, t);

	_sDesc = t.sDesc or "";
	if _sDesc == "" then
		desctoggle.setAnchoredHeight(0);
	end
	updateDescription();

	buildActionRows(t.sPowerNode or "");
end

-- Card theme changed (ChatCardsManager.reapplyTheme; the header controls'
-- fonts were already swapped by ChatCardsTheme.applyWindow): redraw the
-- widget-built parts, and put the fold toggle back in its font's colour,
-- which a hover tint may have overridden.
function applyTheme()
	desctoggle.setColor(ChatCardsTheme.color("headertitle"));
	relayoutActionRows();
	_nRenderedWidth = nil;
	renderSentence();
end

-- ===== Foldable description =====
-- Collapsed by default: spell texts run long, and the card announces the
-- use — the details are one click away. The body is rich text on a generic
-- control (one plain segment; setRichText honours its line breaks), so both
-- states set an exact height — string-control autosizing kept a one-line
-- height for the empty folded value.

function hasDescription()
	return _sDesc ~= "";
end

function toggleDescription()
	if _sDesc == "" then
		return;
	end
	_bExpanded = not _bExpanded;
	updateDescription();
	if _bExpanded then
		ChatCardsManager.revealCard(self);
	end
end

function updateDescription()
	if _sDesc == "" then
		desctoggle.setValue("");
		return;
	end
	-- A chevron marks the line as a fold toggle, not text.
	desctoggle.setValue(_bExpanded and "\226\136\146 Hide description" or "+ Show description");
	renderDescription();
end

function renderDescription()
	if not _bExpanded or (_sDesc == "") then
		ChatCardsManager.clearRichText(desc);
		desc.setAnchoredHeight(0);
		return;
	end
	-- 4px top pad, and as much under the last line: breathing room under the toggle line, rendered into the
	-- control so the folded state stays exactly 0.
	local nHeight = ChatCardsManager.setRichText(desc,
		getDescriptionSegments(), getSentenceWidth(), DESC_LINE_HEIGHT, 4);
	desc.setAnchoredHeight(nHeight + 4);
end

-- The description's paragraphs, with its **bold** parts
-- (ChatCardsCore.flattenFormattedText) in the bold font.
function getDescriptionSegments()
	local tSegments = {};
	local sFontText = ChatCardsTheme.font("cc_body");
	local sFontBold = ChatCardsTheme.font("cc_bodybold");
	for sLine in _sDesc:gmatch("[^\r\n]+") do
		local bFirst = true;
		local bSpace = true;
		local function add(sText, sFont)
			if sText:match("%S") then
				table.insert(tSegments, {
					sText = sText, sFont = sFont,
					bNewLine = bFirst, nGap = PARAGRAPH_GAP,
					bJoin = not bSpace and not sText:match("^%s"),
				});
				bFirst = false;
				bSpace = (sText:match("%s$") ~= nil);
			elseif sText ~= "" then
				bSpace = true;
			end
		end
		local nFrom = 1;
		while true do
			local nStart, nEnd, sBold = sLine:find("%*%*(.-)%*%*", nFrom);
			if not nStart then
				break;
			end
			add(sLine:sub(nFrom, nStart - 1), sFontText);
			add(sBold, sFontBold);
			nFrom = nEnd + 1;
		end
		add(sLine:sub(nFrom), sFontText);
	end
	return tSegments;
end

-- One row per rollable piece of the power, through the same handlers the
-- sheet uses (ChatCardsCore.getPowerAction*: PowerActionManagerCore unless
-- the adapter registered its system's own). How an action node splits
-- into rows is the system adapter's call (ChatCardsCore.getPowerActionRows:
-- 5E splits a compound cast into Attack and Save rows, Daggerheart reads
-- the node's own subroll/resource fields; the default is one row per
-- action, labelled by its type). The rows only appear where the power
-- node is readable and the local user may act for it: the caster's own
-- client and the GM. Other clients get the path but cannot resolve (or
-- don't own) the node, and the list collapses.
function buildActionRows(sPowerNode)
	_tRows = {};
	local nodePower = (sPowerNode ~= "") and DB.findNode(sPowerNode) or nil;
	if nodePower and (Session.IsHost or DB.isOwner(nodePower)) then
		for _, nodeAction in ipairs(getSortedActions(nodePower)) do
			local sType = DB.getValue(nodeAction, "type", "");
			for _, tSpec in ipairs(ChatCardsCore.getPowerActionRows(nodeAction, sType)) do
				addActionRow(nodeAction, tSpec);
			end
		end
	end
	relayoutActionRows();
end

-- Lay the rows out (layoutLines) and size the bar to them, then draw.
function relayoutActionRows()
	local nHeight = layoutLines();
	actionbar.setAnchoredHeight((nHeight > 0) and (nHeight + 2) or 0);
	renderActionRows();
end

-- The power's actions in the sheet's order: by their "order" field, then
-- by node name (getNodeSortedChildren alone sorts by name, which puts an
-- action added later after the damage it precedes on the sheet).
function getSortedActions(nodePower)
	local tActions = UtilityManager.getNodeSortedChildren(nodePower, "actions");
	local tIndex = {};
	for i, nodeAction in ipairs(tActions) do
		tIndex[nodeAction] = i;
	end
	table.sort(tActions, function(a, b)
		local nA, nB = DB.getValue(a, "order", 0), DB.getValue(b, "order", 0);
		if nA ~= nB then
			return nA < nB;
		end
		return tIndex[a] < tIndex[b];
	end);
	return tActions;
end

-- A cast sub-roll the action does not define has no text (a save-only spell
-- has no attack half, and vice versa) and gets no row.
function addActionRow(nodeAction, tSpec)
	local sSubRoll = tSpec.sSubRoll;
	local tData = sSubRoll and { sSubRoll = sSubRoll } or nil;
	local sIcon = ChatCardsCore.getPowerActionIcon(nodeAction, tData);
	if (sIcon or "") == "" then
		return;
	end
	local sDetail = ChatCardsCore.getPowerActionText(nodeAction, tData) or "";
	if sSubRoll and (sDetail == "") then
		return;
	end
	-- A group the adapter did not register is no group.
	local sGroup = tSpec.sGroup;
	if sGroup and not ChatCardsCore.getPowerRowGroup(sGroup) then
		sGroup = nil;
	end
	table.insert(_tRows, {
		nodeAction = nodeAction,
		sSubRoll = sSubRoll,
		-- Row key for result routing: every client derives the same key
		-- from the same action node, so results address rows by it.
		sKey = DB.getName(nodeAction) .. (sSubRoll and ("." .. sSubRoll) or ""),
		sIcon = sIcon,
		sLabel = tSpec.sLabel,
		sDetail = sDetail,
		sTooltip = ChatCardsCore.getPowerActionTooltip(nodeAction, tData),
		sGroup = sGroup,
		bFooter = tSpec.bFooter and true or false,
	});
end

-- ===== Row groups =====
-- Rows that only apply on some result of a roll on the card (PF2's degrees
-- of success) sit in sections under a header, in the adapter's order
-- (ChatCardsCore.setPowerRowGroups); ungrouped rows stay on top, footer
-- rows (Apply All Actions) at the bottom. Before the roll every section
-- shows, so the stakes are visible. Once a roll reports which category
-- each target got, the sections that happened stay open with the targets'
-- names on their header, and the rest fold into one "+ N other results"
-- line that expands locally. The layout is a list of lines (rows, headers,
-- the fold) with their own heights, which hit-testing walks.

-- The last roll that reported categories: { sVolley, tEntries = { { sWho,
-- sCategory } } }, one entry per target (a re-report for the same target
-- replaces its category). A new volley starts it over.
local _tOutcome = nil;

function layoutLines()
	_tLines = {};
	local nY = 0;
	local function add(tLine, nH)
		tLine.nY = nY;
		tLine.nH = nH;
		table.insert(_tLines, tLine);
		nY = nY + nH;
	end

	local nWidth = getRowsWidth();
	local function addRow(tRow)
		tRow.tItems, tRow.nLines = flowRow(tRow, nWidth);
		add({ sKind = "row", tRow = tRow }, ROW_H + ((tRow.nLines - 1) * ROW_LINE_STEP));
	end

	local tTop, tFoot, tGroups, tGroupList = {}, {}, {}, {};
	for _, tRow in ipairs(_tRows) do
		if tRow.sGroup then
			local tGroup = tGroups[tRow.sGroup];
			if not tGroup then
				tGroup = {
					sKey = tRow.sGroup,
					tDef = ChatCardsCore.getPowerRowGroup(tRow.sGroup),
					tRows = {},
					nFirst = #tGroupList + 1,
				};
				tGroups[tRow.sGroup] = tGroup;
				table.insert(tGroupList, tGroup);
			end
			table.insert(tGroup.tRows, tRow);
		elseif tRow.bFooter then
			table.insert(tFoot, tRow);
		else
			table.insert(tTop, tRow);
		end
	end
	table.sort(tGroupList, function(a, b)
		local nA, nB = a.tDef.nOrder or 99, b.tDef.nOrder or 99;
		if nA ~= nB then
			return nA < nB;
		end
		return a.nFirst < b.nFirst;
	end);

	for _, tRow in ipairs(tTop) do
		addRow(tRow);
	end

	local tShown, tOther = {}, {};
	for _, tGroup in ipairs(tGroupList) do
		tGroup.bHit = false;
		tGroup.tNames = {};
		if _tOutcome then
			local tMatch = tGroup.tDef.tMatch or {};
			for _, tEntry in ipairs(_tOutcome.tEntries) do
				if tMatch[tEntry.sCategory] then
					tGroup.bHit = true;
					if tEntry.sWho ~= "" then
						table.insert(tGroup.tNames, tEntry.sWho);
					end
				end
			end
		end
		if tGroup.bHit or not _tOutcome then
			table.insert(tShown, tGroup);
		else
			table.insert(tOther, tGroup);
		end
	end
	local function addGroup(tGroup)
		add({ sKind = "header", tGroup = tGroup }, HEADER_H);
		for _, tRow in ipairs(tGroup.tRows) do
			addRow(tRow);
		end
	end
	for _, tGroup in ipairs(tShown) do
		addGroup(tGroup);
	end
	if #tOther > 0 then
		add({ sKind = "fold", nCount = #tOther, bNoneHit = (#tShown == 0) }, FOLD_H);
		if _bShowOthers then
			for _, tGroup in ipairs(tOther) do
				addGroup(tGroup);
			end
		end
	end

	if (#tGroupList > 0) and (#tFoot > 0) then
		add({ sKind = "gap" }, GAP_H);
	end
	for _, tRow in ipairs(tFoot) do
		addRow(tRow);
	end
	return nY;
end

-- ===== Row rendering =====
-- The rows are widgets on one control (cards are not database-bound windows,
-- so the sheet's action list cannot be reused here) and are rebuilt
-- wholesale whenever a result arrives.

local _tResultColors = nil;

-- Outcome marks by entry style, drawn after the entry's text (or alone for
-- textless entries — a performed-only action like applying an effect reports
-- just the check). Sizes keep each PNG's aspect at the rows' 13px mark height.
local _tResultIcons = {
	positive = { sIcon = "cc_icon_success", nW = 16, nH = 13 },
	negative = { sIcon = "cc_icon_failure", nW = 13, nH = 13 },
};

-- Flow a row's contents into lines nWidth wide: the bold label, the action's
-- own text and the results, each behind a middot, bold in their outcome's
-- colour with its mark after them (a textless entry, "Applied", is just the
-- mark). Returns the placed items ({ nX, nLine, nW, sText | sIcon, ... })
-- and the number of lines.
function flowRow(tRow, nWidth)
	local SEPARATOR = "\194\183";
	local nSepGap = 4;
	local tItems = {};
	local nX, nLine = ROW_TEXT_X, 0;
	local function place(tItem)
		tItem.nX = nX;
		tItem.nLine = nLine;
		table.insert(tItems, tItem);
		nX = nX + tItem.nW;
	end
	local function newLine()
		nX = ROW_TEXT_X;
		nLine = nLine + 1;
	end
	local function measure(sText, bBold, nMax)
		return ChatCardsManager.measureText(actionbar, sText, bBold and "cc_bodybold" or "cc_body", nMax);
	end

	local nLabel, sLabel = measure(tRow.sLabel or "", true, nWidth - nX);
	place({ sText = sLabel, nW = nLabel, bBold = true, bLabel = true });
	nX = nX + 4;

	local sRun, nRun = "", 0;
	local tWords = {};
	for sWord in (tRow.sDetail or ""):gmatch("%S+") do
		table.insert(tWords, sWord);
	end
	for i, sWord in ipairs(tWords) do
		local sTry = (sRun == "") and sWord or (sRun .. " " .. sWord);
		local nTry = measure(sTry);
		if ((nX + nTry) > nWidth) and (nLine + 1 >= MAX_TEXT_LINES) then
			-- Out of lines: the rest is an ellipsis.
			nRun, sRun = measure(sRun .. " " .. table.concat(tWords, " ", i, math.min(#tWords, i + 25)), false, nWidth - nX);
			break;
		elseif ((nX + nTry) > nWidth) and ((sRun ~= "") or (nX > ROW_TEXT_X)) then
			if sRun ~= "" then
				place({ sText = sRun, nW = nRun });
			end
			newLine();
			sTry = sWord;
			nTry = measure(sWord);
		end
		sRun, nRun = sTry, nTry;
	end
	if sRun ~= "" then
		place({ sText = sRun, nW = nRun });
	end

	local nSep = measure(SEPARATOR);
	for _, tEntry in ipairs((_tResults[tRow.sKey] or {}).tEntries or {}) do
		local tIcon = _tResultIcons[tEntry.sStyle or ""];
		local nIcon = tIcon and tIcon.nW or 0;
		local nText, sText = measure(tEntry.sText or "", true, nWidth - ROW_TEXT_X - nIcon - ICON_GAP);
		if (sText ~= "") and tIcon then
			nText = nText + ICON_GAP;
		end
		-- An entry stays whole: the next line when it doesn't fit here.
		if (nX + (2 * nSepGap) + nSep + nText + nIcon) > nWidth then
			newLine();
		else
			nX = nX + nSepGap;
			place({ sText = SEPARATOR, nW = nSep });
			nX = nX + nSepGap;
		end
		if sText ~= "" then
			local nGlyphs = nText - (tIcon and ICON_GAP or 0);
			place({ sText = sText, nW = nGlyphs, bBold = true, sStyle = tEntry.sStyle });
			nX = nX + nText - nGlyphs;
		end
		if tIcon then
			place({ sIcon = tIcon.sIcon, nW = tIcon.nW, nH = tIcon.nH });
		end
	end
	return tItems, nLine + 1;
end

-- A header's colour: its style's (green / red), or the muted header text
-- for neutral groups and for sections that did not happen (shown only when
-- the fold is open).
local function getHeaderColor(tGroup)
	if _tOutcome and not tGroup.bHit then
		return ChatCardsTheme.color("headertitle");
	end
	local sStyle = tGroup.tDef.sStyle or "";
	if (sStyle == "positive") or (sStyle == "negative") then
		return ChatCardsTheme.color(sStyle);
	end
	return ChatCardsTheme.color("headertitle");
end

function renderActionRows()
	-- Drop the previous pass; widgets are named consecutively (there is no
	-- "destroy every widget" call).
	local nOld = 1;
	while actionbar.findWidget(ROW_WIDGET .. nOld) do
		actionbar.findWidget(ROW_WIDGET .. nOld).destroy();
		nOld = nOld + 1;
	end
	for _, tRow in ipairs(_tRows) do
		tRow.wLabel = nil;
	end
	_wFold = nil;
	if #_tLines == 0 then
		return;
	end

	-- Rebuilt per render: the card theme may have changed since the last.
	_tResultColors = {
		positive = ChatCardsTheme.color("positive"),
		negative = ChatCardsTheme.color("negative"),
	};
	local sFontText = ChatCardsTheme.font("cc_body");
	local sFontBold = ChatCardsTheme.font("cc_bodybold");

	local nWidth = getRowsWidth();
	local nWidgets = 0;
	local function nextName()
		nWidgets = nWidgets + 1;
		return ROW_WIDGET .. nWidgets;
	end

	local function drawRow(tRow, nY, bHover)
		actionbar.addBitmapWidget({
			name = nextName(),
			icon = tRow.sIcon,
			position = "topleft",
			x = BUTTON_SIZE / 2, y = nY + (ROW_H / 2),
			w = BUTTON_SIZE, h = BUTTON_SIZE,
		});
		for _, tItem in ipairs(tRow.tItems) do
			local nX = tItem.nX + math.floor(tItem.nW / 2);
			local yMid = nY + (ROW_H / 2) + (tItem.nLine * ROW_LINE_STEP);
			if tItem.sIcon then
				actionbar.addBitmapWidget({
					name = nextName(), icon = tItem.sIcon,
					position = "topleft", x = nX, y = yMid,
					w = tItem.nW, h = tItem.nH,
				});
			else
				local wText = actionbar.addTextWidget({
					name = nextName(), font = tItem.bBold and sFontBold or sFontText,
					text = tItem.sText, position = "topleft", x = nX, y = yMid,
				});
				if wText and _tResultColors[tItem.sStyle or ""] then
					wText.setColor(_tResultColors[tItem.sStyle]);
				end
				if tItem.bLabel then
					tRow.wLabel = wText;
					if wText and bHover then
						wText.setColor(ChatCardsTheme.color("link_hover"));
					end
				end
			end
		end
	end

	-- Section header: the group's name in its colour, the targets that
	-- landed in it after a middot, and a hairline rule out to the edge.
	-- Sits low in its line, closer to the rows it heads.
	local function drawHeader(tGroup, yMid)
		local sColor = getHeaderColor(tGroup);
		local nX = 0;
		local wLabel = actionbar.addTextWidget({
			name = nextName(), font = sFontBold,
			text = tGroup.tDef.sLabel or "", position = "topleft", x = 0, y = yMid,
		});
		if wLabel then
			wLabel.setColor(sColor);
			local nW = ChatCardsManager.fitTextWidget(wLabel, tGroup.tDef.sLabel or "", nWidth);
			wLabel.setPosition("topleft", nX + math.floor(nW / 2), yMid);
			nX = nX + nW;
		end
		if (#tGroup.tNames > 0) and ((nWidth - nX) > 24) then
			local sNames = " \194\183 " .. table.concat(tGroup.tNames, ", ");
			local wNames = actionbar.addTextWidget({
				name = nextName(), font = sFontText,
				text = sNames, position = "topleft", x = 0, y = yMid,
			});
			if wNames then
				local nW = ChatCardsManager.fitTextWidget(wNames, sNames, nWidth - nX);
				wNames.setPosition("topleft", nX + math.floor(nW / 2), yMid);
				nX = nX + nW;
			end
		end
		local nRuleX = nX + 6;
		local nRuleW = nWidth - nRuleX;
		if nRuleW > 12 then
			local wRule = actionbar.addBitmapWidget({
				name = nextName(), icon = "cc_rule",
				position = "topleft", x = nRuleX + math.floor(nRuleW / 2), y = yMid + 1,
				w = nRuleW, h = 1,
			});
			if wRule then
				-- The bitmap keeps its own size unless told otherwise.
				wRule.setSize(nRuleW, 1);
				-- The header's colour at ~40%, so the rule stays a hairline.
				wRule.setColor("66" .. sColor:sub(3));
			end
		end
	end

	-- The break before the footer rows: a full-width muted hairline, so
	-- the footer doesn't read as part of the last section.
	local function drawGap(yMid)
		local wRule = actionbar.addBitmapWidget({
			name = nextName(), icon = "cc_rule",
			position = "topleft", x = math.floor(nWidth / 2), y = yMid,
			w = nWidth, h = 1,
		});
		if wRule then
			wRule.setSize(nWidth, 1);
			wRule.setColor("66" .. ChatCardsTheme.color("headertitle"):sub(3));
		end
	end

	-- The fold line: a toggle in the description fold's style.
	local function drawFold(nCount, bNoneHit, yMid, bHover)
		local sText;
		if _bShowOthers then
			sText = bNoneHit and "\226\136\146 Hide results" or "\226\136\146 Hide other results";
		elseif bNoneHit then
			-- The roll landed in no section: nothing on the card applies.
			sText = "+ " .. nCount .. ((nCount == 1) and " result" or " results") .. " (none apply)";
		else
			sText = "+ " .. nCount .. ((nCount == 1) and " other result" or " other results");
		end
		local wFold = actionbar.addTextWidget({
			name = nextName(), font = sFontText,
			text = sText, position = "topleft", x = 0, y = yMid,
		});
		if wFold then
			wFold.setColor(ChatCardsTheme.color(bHover and "link_hover" or "headertitle"));
			local nW = wFold.getSize() or 0;
			wFold.setPosition("topleft", math.floor(nW / 2), yMid);
		end
		_wFold = wFold;
	end

	for nLine, tLine in ipairs(_tLines) do
		local yMid = tLine.nY + (tLine.nH / 2);
		if tLine.sKind == "row" then
			drawRow(tLine.tRow, tLine.nY, nLine == _nHoverLine);
		elseif tLine.sKind == "header" then
			drawHeader(tLine.tGroup, yMid + 2);
		elseif tLine.sKind == "fold" then
			drawFold(tLine.nCount, tLine.bNoneHit, yMid, nLine == _nHoverLine);
		elseif tLine.sKind == "gap" then
			drawGap(yMid);
		end
	end
end

function getRowsWidth()
	local nWidth = actionbar.getSize();
	if (nWidth or 0) > 0 then
		return nWidth;
	end
	return getSentenceWidth();
end

-- ===== Row actions and results =====

-- Which line a control-local point lands on, or nil: the whole row is the
-- button (icon, label, text and results), as the card buttons are, and so
-- is the fold line. Headers are inert.
function getLineAt(x, y)
	if (x < 0) or (x > getRowsWidth()) then
		return nil;
	end
	for nLine, tLine in ipairs(_tLines) do
		if (y >= tLine.nY) and (y < tLine.nY + tLine.nH) then
			if (tLine.sKind == "header") or (tLine.sKind == "gap") then
				return nil;
			end
			return nLine;
		end
	end
	return nil;
end

-- Perform a row's action, marked so its rolls report back into this card.
-- draginfo is nil for a click; on a drag the (already stamped) rolls are
-- encoded into it at drag start and resolve wherever the drop lands, so a
-- cancelled drag simply never reports.
function performRowAction(tRow, draginfo)
	local tActionData = tRow.sSubRoll and { sSubRoll = tRow.sSubRoll } or nil;

	local sCardId = (_tData or {}).sCardId or "";
	if sCardId == "" then
		-- Cards from before result support (or without an id) still roll.
		ChatCardsCore.performPowerAction(draginfo, tRow.nodeAction, tActionData);
		return;
	end

	-- One press = one volley: every roll it triggers reports back under
	-- this id, and the next press starts the row over.
	local sVolley = ChatCardsManager.nextVolleyId();
	local bSecret = ((_tData or {}).sSecret == "1");
	ChatCardsManager.performMarkedAction(sCardId, tRow.sKey, sVolley, bSecret, function()
		ChatCardsCore.performPowerAction(draginfo, tRow.nodeAction, tActionData);
	end);
end

function onActionClick(nButton, x, y)
	if nButton ~= 1 then
		return;
	end
	local nLine = getLineAt(x, y);
	if not nLine then
		return;
	end
	local tLine = _tLines[nLine];
	if tLine.sKind == "fold" then
		-- Local only: each client opens the other results for itself.
		_bShowOthers = not _bShowOthers;
		_nHoverLine = nil;
		relayoutActionRows();
		return true;
	end
	performRowAction(tLine.tRow, nil);
	return true;
end

-- Same action as the click, carried by a drag: like the sheet's buttons,
-- the drop decides the targets (a token to attack, the chat to roll plain).
function onActionDrag(nButton, x, y, draginfo)
	local nLine = getLineAt(x, y);
	if not nLine or (_tLines[nLine].sKind ~= "row") then
		return;
	end
	performRowAction(_tLines[nLine].tRow, draginfo);
	return true;
end

-- The line under the pointer: hand cursor, its label in the hover colour
-- (the card buttons' feedback), a row's tooltip on the bar.
local function setLineHover(tLine, bHover)
	if not tLine then
		return;
	end
	local sColor = ChatCardsTheme.color(bHover and "link_hover" or ((tLine.sKind == "fold") and "headertitle" or "body"));
	if (tLine.sKind == "row") and tLine.tRow.wLabel then
		tLine.tRow.wLabel.setColor(sColor);
	elseif (tLine.sKind == "fold") and _wFold then
		_wFold.setColor(sColor);
	end
end

function setHoverLine(nLine)
	if nLine == _nHoverLine then
		return;
	end
	setLineHover(_nHoverLine and _tLines[_nHoverLine], false);
	_nHoverLine = nLine;
	local tNew = nLine and _tLines[nLine];
	setLineHover(tNew, true);
	actionbar.setHoverCursor(nLine and "hand" or "arrow");
	actionbar.setTooltipText((tNew and tNew.tRow and tNew.tRow.sTooltip) or "");
end

function onActionHover(x, y)
	setHoverLine(getLineAt(x, y));
end

function onActionHoverEnd()
	setHoverLine(nil);
end

-- A result entry from the manager (an OOB sent by whichever client resolved
-- the roll — target saves resolve on the target's side). Entries of the
-- current volley aggregate; a new volley replaces them. An entry with a
-- category (sCategory, for target sWho) also picks the row groups.
function applyActionResult(sKey, sVolley, sMode, sText, sStyle, sCategory, sWho)
	local tRowResults = _tResults[sKey];
	if (not tRowResults) or (tRowResults.sVolley ~= sVolley) then
		tRowResults = { sVolley = sVolley, tEntries = {} };
		_tResults[sKey] = tRowResults;
	end
	local tEntry = { sText = sText or "", sStyle = sStyle or "" };
	if sMode == "set" then
		tRowResults.tEntries = { tEntry };
	else
		table.insert(tRowResults.tEntries, tEntry);
	end

	if (sCategory or "") ~= "" then
		if (not _tOutcome) or (_tOutcome.sVolley ~= sVolley) then
			_tOutcome = { sVolley = sVolley, tEntries = {} };
			_bShowOthers = false;
		end
		local bFound = false;
		for _, tOut in ipairs(_tOutcome.tEntries) do
			if tOut.sWho == (sWho or "") then
				tOut.sCategory = sCategory;
				bFound = true;
			end
		end
		if not bFound then
			table.insert(_tOutcome.tEntries, { sWho = sWho or "", sCategory = sCategory });
		end
		_nHoverLine = nil;
	end
	relayoutActionRows();
end

-- Layout-event entry point (the desc control is a cc_rich_sentence, whose
-- onFirstLayout/onLayoutSizeChanged call this): with the header on plain
-- controls, the only thing that reflows with the card's width is the
-- description. The width memo keeps the height change made by a render from
-- bouncing back as another one; the toggle path re-renders directly.
function renderSentence()
	if not _tData then
		return;
	end
	local nWidth = getSentenceWidth();
	if nWidth == _nRenderedWidth then
		return;
	end
	_nRenderedWidth = nWidth;
	renderDescription();
	-- The rows were first laid out before the card knew its width: fit
	-- their texts to the real one.
	relayoutActionRows();
end

function getSentenceWidth()
	return ChatCardsManager.getCardTextWidth(self, desc, INSET);
end
