--
-- ChatCards: core card manager.
-- Turns incoming chat messages into card windows, and receives structured
-- card payloads (broadcast as OOB messages by the ruleset hooks) that carry
-- data the flattened chat text no longer has.
--

OOB_MSGTYPE_CHATCARD = "chatcards_card";
OOB_MSGTYPE_CARDRESULT = "chatcards_result";
OOB_MSGTYPE_CARDUPDATE = "chatcards_update";

local MAX_CARDS = 150;
local _cList = nil;
local _tPending = {};

-- ===== Slash-command help =====
-- The engine answers /help by writing straight into the native chat control
-- — never through Comm's receive event — so with that control hidden the
-- reply is invisible. The same information is rebuilt here from three
-- sources, and processHelp answers /help (and /commands) with a card:
--  1. A wrap of Comm.registerSlashHandler, installed at the top of onInit,
--     captures registrations with the usage text /help would have shown.
--     It CANNOT run earlier: engine globals like Comm do not exist until
--     the onInit phase (indexing Comm at script load time is a nil error
--     that kills the whole script). By our onInit the ruleset's own
--     registrations already happened — ruleset onInits run first — and so
--     have extensions with a lower loadorder, hence the static lists below;
--     what the wrap really catches is this extension's commands and any
--     extension loading after us.
--  2. A static list of CoreRPG's registrations (shared by every ruleset we
--     load on, curated from its manager scripts, 2026-08).
--  3. A static list of the engine's own commands, which never pass through
--     registerSlashHandler at all (curated from the client docs, 2026-08).
-- Live capture wins the dedupe, so a re-registered command shows its
-- current usage text. Adapters or plugins can add entries for anything the
-- static lists miss via registerSlashHelp.
local _tRegisteredCommands = {};
local _fRegisterSlashHandler = nil;

function registerSlashHelp(sCommand, sHelp)
	if tostring(sCommand or "") ~= "" then
		_tRegisteredCommands[tostring(sCommand)] = tostring(sHelp or "");
	end
end

function onRegisterSlashHandler(sCommand, fHandler, sHelp, ...)
	registerSlashHelp(sCommand, sHelp);
	return _fRegisterSlashHandler(sCommand, fHandler, sHelp, ...);
end

-- CoreRPG's registrations (manager_chat.lua and friends). bGM marks the
-- host-gated ones; a wrong flag here only hides or shows a listing line.
local _tCoreCommands = {
	{ sUsage = "/w [charactername] [message]" },
	{ sUsage = "/r [message]" },
	{ sUsage = "/mod [number] <message>" },
	{ sUsage = "/option [option_name] <option_value>" },
	{ sUsage = "/rollon [table name] <-c [column name]> <-d dice> <-hide>" },
	{ sUsage = "/afk" },
	{ sUsage = "/exportchar" },
	{ sUsage = "/export", bGM = true },
	{ sUsage = "/exportnpc", bGM = true },
	{ sUsage = "/importchar", bGM = true },
	{ sUsage = "/importnpc", bGM = true },
	{ sUsage = "/flushdb", bGM = true },
	{ sUsage = "/gmid [name]", bGM = true },
	{ sUsage = "/id [name]", bGM = true },
};

-- The engine's own commands (chat modes, dice, client functions).
local _tEngineCommands = {
	{ sUsage = "/act [message]" },
	{ sUsage = "/clear", bGM = true },
	{ sUsage = "/console" },
	{ sUsage = "/day", bGM = true },
	{ sUsage = "/die [NdN+N] [description]" },
	{ sUsage = "/emote [message]" },
	{ sUsage = "/help" },
	{ sUsage = "/mood [mood] [message]" },
	{ sUsage = "/night", bGM = true },
	{ sUsage = "/ooc [message]" },
	{ sUsage = "/reload", bGM = true },
	{ sUsage = "/save", bGM = true },
	{ sUsage = "/scaleui [50-200]" },
	{ sUsage = "/story [message]", bGM = true },
	{ sUsage = "/vote [description]" },
};

-- One system card listing every command: the live registrations first (they
-- carry usage text and win the dedupe), then the static lists, GM-only
-- entries filtered out for players. Local-only, like the native /help reply.
function processHelp()
	local tLines = {};
	local tSeen = {};
	local function addLine(sLine)
		local sKey = sLine:match("^(/%S+)") or sLine;
		if not tSeen[sKey] then
			tSeen[sKey] = true;
			table.insert(tLines, sLine);
		end
	end
	for sCommand, sHelp in pairs(_tRegisteredCommands) do
		addLine(StringManager.trim("/" .. sCommand .. " " .. sHelp));
	end
	for _, tList in ipairs({ _tCoreCommands, _tEngineCommands }) do
		for _, tCmd in ipairs(tList) do
			if Session.IsHost or not tCmd.bGM then
				addLine(tCmd.sUsage);
			end
		end
	end
	table.sort(tLines);
	table.insert(tLines, 1, "Available chat commands:");
	addSystemCard(table.concat(tLines, "\r"));
end

-- Cards addressable after creation (action-row results): card window by the
-- sCardId its payload carried. Entries are released from the card's onClose
-- (the card cap, /clear, list teardown), like the control-link state below.
local _tCardsById = {};
local _fPerformAction = nil;
local _fPerformMultiAction = nil;
local _fActionDirect = nil;
local _tPendingMark = nil;
local _nNextCardId = 0;
local _nNextVolley = 0;

function onInit()
	-- Slash-help capture first, so this extension's own registrations below
	-- (and every extension initializing after this one) are recorded.
	_fRegisterSlashHandler = Comm.registerSlashHandler;
	Comm.registerSlashHandler = onRegisterSlashHandler;

	OOBManager.registerOOBMsgHandler(OOB_MSGTYPE_CHATCARD, handleCardOOB);
	OOBManager.registerOOBMsgHandler(OOB_MSGTYPE_CARDRESULT, handleCardResultOOB);
	OOBManager.registerOOBMsgHandler(OOB_MSGTYPE_CARDUPDATE, handleCardUpdateOOB);
	-- Every roll a card's action row triggers passes through one of these
	-- (see performMarkedAction), so they are where the row marker is stamped
	-- on: PowerManager.performAction funnels its rolls through
	-- performMultiAction, single rolls (a target's save-vs) go through
	-- performAction. Rulesets with CoreRPG's action queue (5E since the
	-- 2026-12 power rework: ActionsPerformManager.performActionQueue) roll
	-- through actionDirect instead; the queue's first entry is rolled
	-- synchronously, which is all a row's solo action needs.
	_fPerformAction = ActionsManager.performAction;
	ActionsManager.performAction = onMarkedPerformAction;
	_fPerformMultiAction = ActionsManager.performMultiAction;
	ActionsManager.performMultiAction = onMarkedPerformMultiAction;
	if ActionsManager.actionDirect then
		_fActionDirect = ActionsManager.actionDirect;
		ActionsManager.actionDirect = onMarkedActionDirect;
	end
	-- The receive event fires for every message: delivered ones AND local
	-- injects via Comm.addChatMessage (SystemMessage, the GM copies of
	-- turn/effect notices), secret or not — verified in-app on FGU v5.1.13.
	ChatManager.registerReceiveMessageCallback(onReceiveMessage);
	-- What it does NOT fire for: lines the engine writes straight into the
	-- native chat control, like player connects/disconnects. Those are
	-- reproduced from the user events, which fire on every client.
	User.addEventHandler("onLogin", onUserLogin);
	-- Same story for the load-time announcements (ruleset version lines and
	-- extension <announcement> tags): engine-drawn, read back from the chat
	-- log. Queued via _tPending until the chat window exists, like any early
	-- message.
	announceLoadedContent();
	-- /clear is handled inside the engine, which clears the (hidden) chat
	-- control it owns and knows nothing about the card list beside it. A
	-- handler of our own covers the card list; the card list's radial menu
	-- offers the same thing, in case the engine consumes the command first.
	Comm.registerSlashHandler("clear", processClear);
	-- /help has the same problem in reverse: the engine's reply is drawn
	-- into the hidden native control (see the slash-command help section).
	-- /commands is the fallback name, in case the engine consumes /help
	-- before registered handlers get a look.
	Comm.registerSlashHandler("help", processHelp);
	Comm.registerSlashHandler("commands", processHelp, "- list chat commands");
end

-- ===== Ruleset adapters =====
-- This manager and ChatCardsCore stay ruleset-agnostic. A system's adapter
-- script (chatcards_5e.lua) gates itself on isRuleset, hooks its own action
-- managers, and registers the system's vocabulary here: extra roll tags,
-- apply labels (registerRollTags and friends, next to the tables they
-- extend) and tag providers (registerTagProvider).

function isRuleset(sName)
	local sCurrent = (Session and Session.RulesetName)
		or (User and User.getRulesetName and User.getRulesetName()) or "";
	return sCurrent:lower() == tostring(sName or ""):lower();
end

-- The cards' own words ("Dice Roll", "Modifier", "Result:") in the
-- table's language: an adapter whose game plays in another language sets
-- a translator (fn(sText) -> sText or nil to keep it).
local _fTranslator = nil;

function setTextTranslator(f)
	_fTranslator = f;
end

function text(s)
	if _fTranslator then
		local bOk, sOut = pcall(_fTranslator, s);
		if bOk and (type(sOut) == "string") and (sOut ~= "") then
			return sOut;
		end
	end
	return s;
end

-- Length of the chat log when the campaign loaded: this load's lines are
-- after it, those of earlier sessions before. nil once there is nothing
-- (left) to wait for.
local _nLogStart = nil;
-- The messages received while waiting. They have their own cards, so their
-- lines in the log are not announcements.
local _tReceivedWhileLoading = {};

function processClear()
	clearCards();
end

function clearCards()
	_tPending = {};
	-- The announcements are part of what was cleared.
	_nLogStart = nil;
	_tReceivedWhileLoading = {};
	if _cList then
		-- closeAll releases the id registry card by card (onClose).
		_cList.closeAll();
	end
	_tCardsById = {};
end

-- The chat window's content insets. CoreRPG places the content 28px in
-- from each side and 32px from the top, clearing the thickest stock frame;
-- a ruleset whose chat frame has a thinner border (Mothership: 12-14px)
-- can give the cards that room back. t: { nLeft, nRight, nTop } from the
-- window's edges, and nListRight, the gap the card list leaves for the
-- scrollbar (20 by default). Any field left out keeps the stock value.
local _tChatInsets = nil;

function setChatInsets(t)
	_tChatInsets = t;
	applyChatInsets();
end

function applyChatInsets()
	local w = _cList and _cList.window;
	local t = _tChatInsets;
	if not (w and t and w.contentanchor) then
		return;
	end
	if t.nLeft then
		w.contentanchor.setAnchor("left", nil, "left", "absolute", t.nLeft);
	end
	if t.nRight then
		w.contentanchor.setAnchor("right", nil, "right", "absolute", -t.nRight);
	end
	if t.nTop then
		w.contentanchor.setAnchor("top", nil, "top", "absolute", t.nTop);
	end
	if t.nListRight then
		_cList.setAnchor("right", "contentanchor", "right", "absolute", -t.nListRight);
	end
end

function setCardList(cList)
	_cList = cList;
	applyChatInsets();
	if _cList then
		local tQueued = _tPending;
		_tPending = {};
		for _, tEntry in ipairs(tQueued) do
			addCard(tEntry.sClass, tEntry.tData);
		end
	end
end

-- ===== Card creation =====

function addCard(sClass, tData)
	-- Messages delivered before the chat window exists (e.g. ruleset
	-- announcements at load) are queued and flushed by setCardList.
	if not _cList then
		table.insert(_tPending, { sClass = sClass, tData = tData });
		return;
	end
	-- The native chat may not have changed its layout since the load: put
	-- the announcements in place before the first card that is not one.
	if _nLogStart and (sClass ~= "chatcard_announcement") then
		onNativeChatGrown();
	end

	-- Adjacent same-kind merging: the list's LAST card gets first refusal
	-- of the payload (a card class opts in by defining absorbCard) — so
	-- "gained 1 fear" twice becomes "gained 2 fear", while any other card
	-- in between breaks the run by construction.
	local tExisting = _cList.getWindows();
	local wLast = tExisting[#tExisting];
	if wLast and wLast.absorbCard and wLast.absorbCard(sClass, tData) then
		_cList.scrollToWindow(wLast, nil, true);
		return wLast;
	end

	local w = _cList.createWindowWithClass(sClass);
	if not w then
		return;
	end
	-- Theme before data: setData draws its widgets in the current theme.
	ChatCardsTheme.applyWindow(w);
	w.setData(tData);
	-- Cards carrying an id stay addressable for later result updates
	-- (applyActionResult) or in-place re-points (updateCard). The card MUST
	-- release itself via unregisterCard from onClose.
	if ((tData.sCardId or "") ~= "") and (w.applyActionResult or w.updateCard) then
		_tCardsById[tData.sCardId] = w;
		-- Updates that outran the card (see handleCardUpdateOOB).
		for _, msgUpdate in ipairs(takePendingUpdates(tData.sCardId)) do
			if w.updateCard then
				w.updateCard(msgUpdate);
			end
		end
	end

	local tWindows = _cList.getWindows();
	if #tWindows > MAX_CARDS then
		tWindows[1].close();
	end
	_cList.scrollToWindow(w, nil, true);
	return w;
end

-- A card that just grew: the chat's last one would grow out of sight.
function revealCard(w)
	local tWindows = _cList and _cList.getWindows() or {};
	if tWindows[#tWindows] == w then
		_cList.scrollToWindow(w, nil, true);
	end
end

-- The GM switched the card theme (the option callback fires on every
-- client): re-skin the cards already in the list. applyWindow covers what the
-- windowclass XML sets; each card's applyTheme redraws its own widgets.
-- Control-link colours are restored last, since a hover tint set with
-- setColor may outlive the font change.
function reapplyTheme()
	if not _cList then
		return;
	end
	for _, w in ipairs(_cList.getWindows()) do
		ChatCardsTheme.applyWindow(w);
		if w.applyTheme then
			w.applyTheme();
		end
	end
	refreshControlLinkColors();
end

function addSystemCard(sText)
	return addCard("chatcard_system", { sText = sText });
end

-- Frameless notice with an optional leading icon: system messages,
-- announcements, and the rest of the engine's chatter.
function addNoticeCard(sText, sIcon)
	return addCard("chatcard_notice", { sText = sText, sIcon = sIcon or "" });
end

function addStoryCard(sText)
	return addCard("chatcard_story", { sText = sText });
end

-- The load-time lines the engine draws into the native chat: FG's version,
-- the rulesets' and the extensions' <announcement> texts. Scripts get neither
-- the texts nor an event for them, and the engine writes them after every
-- load hook has run. But it logs them to the campaign's chatlog.html, and the
-- native chat control re-lays out right after. So: stand-in notices (name and
-- version) at load, swapped for the real texts once they are in the log.
-- Where the log can't be read the stand-ins stay.

local LOAD_BLOCK_START = ">Fantasy Grounds - v";

function readChatLog()
	if not (File and File.openTextFile and File.getCampaignFolder) then
		return nil;
	end
	local bOK, sLog = pcall(function()
		return File.openTextFile(File.getCampaignFolder() .. "chatlog.html");
	end);
	return bOK and sLog or nil;
end

function announceLoadedContent()
	-- Only the host keeps a campaign folder. A new campaign has no log yet.
	if Session.IsHost then
		_nLogStart = #(readChatLog() or "");
	end
	addLoadStandIns();
end

-- The info-table field names are read defensively — they are engine API
-- surface, not ruleset code.
function addLoadStandIns()
	local function add(sTitle, sText)
		addCard("chatcard_announcement", { sTitle = sTitle, sText = sText, bLoadLine = true });
	end
	local sRuleset = (Session and Session.RulesetName)
		or (User and User.getRulesetName and User.getRulesetName()) or "";
	if sRuleset ~= "" then
		add(sRuleset, "Ruleset loaded");
	end

	if not (Extension and Extension.getExtensions) then
		return;
	end
	for _, sName in ipairs(Extension.getExtensions() or {}) do
		local tInfo = Extension.getExtensionInfo and Extension.getExtensionInfo(sName);
		local sLabel = sName;
		local sVersion = "";
		if type(tInfo) == "table" then
			sLabel = tInfo.sDisplayName or tInfo.sName or tInfo.name or sName;
			sVersion = tostring(tInfo.sVersion or tInfo.version or "");
		end
		if sVersion ~= "" then
			sLabel = string.format("%s (v%s)", sLabel, sVersion);
		end
		add(sLabel, "Extension loaded");
	end
end

-- The hidden native chat control changed its layout (desktop_chatcards.xml).
-- It does so a few times while loading, and for every line after that.
function onNativeChatGrown()
	if not _nLogStart or not _cList then
		return;
	end
	local sLog = readChatLog();
	if not sLog or (#sLog < _nLogStart) then
		_nLogStart = nil;
		return;
	end
	local tLines = parseLoadAnnouncements(sLog, _nLogStart + 1);
	if #tLines == 0 then
		return;
	end
	_nLogStart = nil;
	_tReceivedWhileLoading = {};
	for _, w in ipairs(_cList.getWindows()) do
		if w.bLoadLine then
			w.close();
		end
	end
	for _, tCard in ipairs(buildAnnouncementCards(tLines)) do
		addCard("chatcard_announcement", tCard);
	end
end

-- The announcements as cards. They are free text, so the name is a guess:
-- the first line, or its first sentence when the line is a long one. Long
-- text with neither (a licence notice) goes without a name.
local MAX_TITLE = 60;
function buildAnnouncementCards(tLines)
	local tCards = {};
	for _, tLine in ipairs(tLines) do
		local sText, sURL = tLine.sText, tLine.sURL or "";
		local sSite = sURL:gsub("^%a+://", ""):gsub("^www%.", ""):gsub("[/?#].*$", "");
		if sSite ~= "" then
			-- "(LINK)" up front, or after just a name, links the whole text:
			-- the site goes on a line of its own. Inside a sentence the site
			-- takes its place.
			local sRest, nLead = sText:gsub("^%(LINK%)%s*", "");
			if (nLead == 0) and (#sText <= MAX_TITLE) and not sText:find("\n", 1, true) then
				sRest, nLead = sText:gsub("%s*%(LINK%)$", "");
			end
			sText = sRest;
			if (nLead == 0) and sText:find("(LINK)", 1, true) then
				sText = sText:gsub("%(LINK%)", function() return sSite; end);
				sSite = "";
			end
		end
		local sRuled = sText:match("^%-%-%-+%s*(.*)$");
		if sRuled and (#tCards > 0) then
			-- Text under a ruled line goes on from the announcement before.
			local tLast = tCards[#tCards];
			tLast.sText = StringManager.trim(tLast.sText .. "\n" .. sRuled);
			if tLast.sURL == "" then
				tLast.sURL, tLast.sSite = sURL, sSite;
			end
		elseif (sText ~= "") or (sURL ~= "") then
			local sTitle, sBody = sText:match("^([^\n]*)\n?(.*)$");
			if #sTitle > MAX_TITLE then
				local sFirst, sMore = sTitle:match("^(.-%.)%s+(%u.*)$");
				if sFirst and (#sFirst <= MAX_TITLE) then
					sTitle = sFirst;
					sBody = sMore .. ((sBody ~= "") and ("\n" .. sBody) or "");
				elseif #sTitle > MAX_TITLE * 2 then
					sTitle, sBody = "", sText;
				end
			end
			table.insert(tCards, {
				sTitle = (StringManager.trim(sTitle):gsub("[:.]$", "")),
				sText = StringManager.trim(sBody), sURL = sURL, sSite = sSite,
			});
		end
	end
	return tCards;
end

-- The announcements logged from nStart on, as { sText, sURL }. One is a line
--   <font color="#880000">ChatCards v1.1.0 loaded</font><br />
-- and one that is a link reads "(LINK)" in its text, with the address in a
-- line of its own after it: <a href="https://...">(LINK)</a><br />
function parseLoadAnnouncements(sLog, nStart)
	local tLines = {};
	local bSkipped = false;
	local nBlock = sLog:find(LOAD_BLOCK_START, nStart, true);
	if not nBlock then
		return tLines;
	end
	-- The search starts inside the line's <font ...> tag: put it back.
	local sBlock = "<font" .. sLog:sub(nBlock);
	for sLine in sBlock:gmatch("[^\r\n]+") do
		local sText = sLine:match("^<font[^>]*>(.*)</font><br />$");
		local sURL = sLine:match('^<a href="([^"]*)">.*</a><br />$');
		if sText then
			sText = decodeLogText(sText);
			bSkipped = isReceivedLine(sText);
			if not bSkipped then
				table.insert(tLines, { sText = sText, sURL = "" });
			end
		elseif sURL and (#tLines > 0) then
			if not bSkipped then
				tLines[#tLines].sURL = decodeLogText(sURL);
			end
		else
			break;
		end
	end
	return tLines;
end

-- Whether a log line is a message that got its own card. The log puts the
-- speaker in front ("GM: text") and words line breaks its own way, so the
-- spaces don't count.
function isReceivedLine(sLine)
	local sPlain = sLine:gsub("%s", "");
	for _, sText in ipairs(_tReceivedWhileLoading) do
		if (sPlain == sText) or (sPlain:sub(-(#sText + 1)) == ":" .. sText) then
			return true;
		end
	end
	return false;
end

-- FG's strings are UTF-8, and its Lua has no utf8 library.
function encodeUTF8(nCode)
	if nCode < 0x80 then
		return string.char(nCode);
	end
	local nLead, sTail = 0xC0, "";
	local nLimit = 0x20;
	while true do
		sTail = string.char(0x80 + nCode % 0x40) .. sTail;
		nCode = math.floor(nCode / 0x40);
		if nCode < nLimit then
			break;
		end
		nLead = nLead + nLimit;
		nLimit = nLimit / 2;
	end
	return string.char(nLead + nCode) .. sTail;
end

-- Log text back to plain text: HTML entities, and the line breaks, which
-- announcements carry as characters or spelled out ("\r", "\n").
function decodeLogText(sText)
	local s = sText:gsub("&#(%d+);", function(sCode)
		return encodeUTF8(tonumber(sCode));
	end);
	s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&amp;", "&");
	s = s:gsub("\\r\\n", "\n"):gsub("\\[rn]", "\n"):gsub("\r\n?", "\n");
	return StringManager.trim(s);
end

-- Player connect/disconnect, from the engine's user login event (wired in
-- onInit): a frameless notice, like the native chat's own line. A joining
-- client skips its own event: it would otherwise greet itself on every
-- login. The host does not — a second client may join under the GM's own
-- account.
function onUserLogin(sUser, bActivated)
	if ((sUser or "") == "") or (not Session.IsHost and (sUser == Session.UserName)) then
		return;
	end
	addNoticeCard(string.format("'%s' %s", sUser, bActivated and "connected" or "disconnected"));
end

-- ===== Structured cards via OOB =====

-- Rolls hidden from players: flagged secret by the engine (a CT-hidden
-- actor, or the dice tower) or the GM running with "reveal rolls" off.
-- Mirrors what ActionsManager.createActionMessage does to rMessage.secret.
function isRollSecret(rRoll)
	if rRoll and rRoll.bSecret then
		return true;
	end
	return Session.IsHost and OptionsManager.isOption("REVL", "off");
end

-- Secret cards go to the GM only (target ""); everything else is broadcast
-- to every client, the sender included (no target).
-- tUsers (optional): only these users get it (a list of usernames).
function sendCardOOB(tFields, bSecret, tUsers)
	local msgOOB = { type = OOB_MSGTYPE_CHATCARD };
	for k, v in pairs(tFields) do
		msgOOB[k] = tostring(v);
	end
	if type(tUsers) == "table" then
		if #tUsers > 0 then
			Comm.deliverOOBMessage(msgOOB, tUsers);
		end
	elseif bSecret then
		Comm.deliverOOBMessage(msgOOB, "");
	else
		Comm.deliverOOBMessage(msgOOB);
	end
end

-- Card classes by OOB card type; rolls of every kind share the action card.
-- Next-roll modifiers (Daggerheart's experiences) ride the effect card,
-- which renders their sentence variant (see chatcard_effect.lua). Adapters
-- add their own types (registerCardClass — Daggerheart's hope/fear cards).
local _tCardClasses = {
	power = "chatcard_power",
	link = "chatcard_link",
	nextrollmod = "chatcard_effect",
};

function registerCardClass(sCardType, sClass)
	if ((sCardType or "") ~= "") and ((sClass or "") ~= "") then
		_tCardClasses[sCardType] = sClass;
	end
end

function handleCardOOB(msgOOB)
	supersedeNotices(msgOOB);
	addCard(_tCardClasses[msgOOB.sCardType or ""] or "chatcard_action", msgOOB);
end

-- ===== Superseded messages =====
-- A roll card can name the chat messages its roll sent (sSupersede1..N,
-- see ChatCardsCore.onResolveAction) when nothing in their text marks them
-- as roll output: a tray roll with the modifier stack applied is just
-- "+25". The message and the card travel separately and either may land
-- first, so a card closes the matching notice already shown, and the texts
-- it did not find wait in a short list for the message to arrive.
local SUPERSEDE_LOOKBACK = 8;
local MAX_PENDING_SUPERSEDES = 20;
local _tPendingSupersedes = {};

function supersedeNotices(msgOOB)
	local i = 1;
	while msgOOB["sSupersede" .. i] do
		local sText = msgOOB["sSupersede" .. i];
		-- Texts the receive path drops anyway never become notices, so
		-- they must not wait in the pending list either.
		local bDropped = isRollTagged(sText) or matchesSkipPattern(sText);
		if (sText ~= "") and not bDropped and not closeRecentNotice(sText) then
			table.insert(_tPendingSupersedes, sText);
			if #_tPendingSupersedes > MAX_PENDING_SUPERSEDES then
				table.remove(_tPendingSupersedes, 1);
			end
		end
		i = i + 1;
	end
end

-- Line breaks compared loosely: the message's "\r" reads back from the
-- notice's string control as "\n".
local function sameNoticeText(a, b)
	return (a or ""):gsub("\r\n?", "\n") == (b or ""):gsub("\r\n?", "\n");
end

function closeRecentNotice(sText)
	if not _cList then
		return false;
	end
	local tWindows = _cList.getWindows();
	for j = #tWindows, math.max(1, #tWindows - SUPERSEDE_LOOKBACK + 1), -1 do
		local w = tWindows[j];
		if (w.getClass() == "chatcard_notice") and w.text and sameNoticeText(w.text.getValue(), sText) then
			w.close();
			return true;
		end
	end
	return false;
end

-- A message whose card arrived first: consumed, so a later identical
-- message (the same roll made again) is shown until its own card says so.
function takePendingSupersede(sText)
	for i, s in ipairs(_tPendingSupersedes) do
		if sameNoticeText(s, sText) then
			table.remove(_tPendingSupersedes, i);
			return true;
		end
	end
	return false;
end

-- In-place update of an addressable card (a prompt turning into its
-- resolved notice): every client holding a copy under the id re-points it
-- through the card's updateCard. Same secret routing as the cards; clients
-- that never saw the card simply have no window filed under the id.
-- tUsers (optional): exactly these users (e.g. the players only).
function sendCardUpdateOOB(tFields, bSecret, tUsers)
	local msgOOB = { type = OOB_MSGTYPE_CARDUPDATE };
	for k, v in pairs(tFields) do
		msgOOB[k] = tostring(v);
	end
	if type(tUsers) == "table" then
		if #tUsers > 0 then
			Comm.deliverOOBMessage(msgOOB, tUsers);
		end
	elseif bSecret then
		Comm.deliverOOBMessage(msgOOB, "");
	else
		Comm.deliverOOBMessage(msgOOB);
	end
end

-- An update can outrun its card: the card is sent by the rolling client,
-- the update by the host once it resolved the roll against a DC only it
-- knows (PF2's saves and skill actions), and the two travel separately.
-- Updates for ids no card holds yet wait in a short list that addCard
-- drains; clients that never get the card just age them out.
local MAX_PENDING_UPDATES = 20;
local _tPendingUpdates = {};

function handleCardUpdateOOB(msgOOB)
	local w = _tCardsById[msgOOB.sCardId or ""];
	if w and w.updateCard then
		w.updateCard(msgOOB);
	elseif (msgOOB.sCardId or "") ~= "" then
		table.insert(_tPendingUpdates, msgOOB);
		if #_tPendingUpdates > MAX_PENDING_UPDATES then
			table.remove(_tPendingUpdates, 1);
		end
	end
end

function takePendingUpdates(sCardId)
	local tTaken = {};
	for i = #_tPendingUpdates, 1, -1 do
		if _tPendingUpdates[i].sCardId == sCardId then
			table.insert(tTaken, 1, table.remove(_tPendingUpdates, i));
		end
	end
	return tTaken;
end

-- Fields of an already-sent roll card, rewritten in every copy (the action
-- card's updateCard): sOutcome, sLine1, sLine2, sMods and sFormula replace
-- the card's own, sAddTags (encodeTags) is appended to its chips. For
-- results only another client can work out — PF2's host resolving a save
-- against a DC the roller never sees.
function sendCardFieldsUpdate(sCardId, tFields, bSecret, tUsers)
	if (sCardId or "") == "" then
		return;
	end
	local tUpdate = { sCardId = sCardId, sFields = "1" };
	for k, v in pairs(tFields or {}) do
		tUpdate[k] = v;
	end
	sendCardUpdateOOB(tUpdate, bSecret, tUsers);
end

-- ===== Link cards =====
-- A record link dropped onto the card list: broadcast to everyone as a link
-- card (the class link icon plus the record's name, both opening it), like
-- dropping the link into the native chat window. A host drop shares the way
-- the native drop does — the campaign record is made public. Module records
-- are gated by module access and charsheets by their owners, so both are
-- left alone.
function onLinkDrop(draginfo)
	local sClass, sRecord = draginfo.getShortcutData();
	if ((sClass or "") == "") or ((sRecord or "") == "") then
		return false;
	end

	-- The dragged link's own label (how link_record.lua fills the drag);
	-- links dragged by other means fall back to the record's name field.
	local sName = StringManager.trim(draginfo.getDescription() or "");
	local nodeRecord = DB.findNode(sRecord);
	if (sName == "") and nodeRecord then
		sName = StringManager.trim(DB.getValue(nodeRecord, "name", ""));
	end
	if sName == "" then
		sName = sClass;
	end

	if Session.IsHost and nodeRecord and not sRecord:find("@", 1, true)
			and not sRecord:match("^charsheet%.") then
		DB.setPublic(nodeRecord, true);
	end

	sendCardOOB({
		sCardType = "link",
		sClass = sClass,
		sRecord = sRecord,
		sName = sName,
	});
	return true;
end

-- ===== Action-row results =====
-- A power card's action rows report back into the card that spawned them:
-- the click stamps a marker (card id, row key, volley) onto every roll it
-- triggers, the resolve hooks read it back and broadcast a result entry,
-- and each client's copy of the card repaints that row.
--
-- A "volley" is one button press. Every roll of the press (one attack per
-- target, one save per target) carries the same volley id, and the card
-- aggregates entries of the current volley while a new volley replaces them
-- — that is what makes repeated rolls override the previous result.

-- The desc-embedded form of the marker, for rolls that cross clients: a
-- save-vs travels through a fixed-field OOB where only the desc text
-- survives (it comes back as rRoll.sSaveDesc on each target's save roll).
local MARK_TAG = "CCMARK";

-- Local identity slug for ids minted on this client; makes card and volley
-- ids distinct across clients without any coordination. The name alone does
-- not: a second client may share the GM's account, and a player who rejoins
-- counts from 1 again while the others still show their earlier cards. So it
-- also carries the role and the moment this session first needed it.
local _sUserSlug = nil;
local function getUserSlug()
	if not _sUserSlug then
		_sUserSlug = string.format("%s-%s%d", (Session.UserName or ""):gsub("[^%w_%-]", ""),
			Session.IsHost and "gm" or "user", os.time());
	end
	return _sUserSlug;
end

-- Card ids are minted by the sending client (sendPowerCard) and travel in
-- the card payload, so every client files its copy under the same id.
function nextCardId()
	_nNextCardId = _nNextCardId + 1;
	return getUserSlug() .. "-" .. _nNextCardId;
end

-- Volley ids only need to differ between presses, including presses of the
-- same row on different clients (the GM and the caster both see the rows).
function nextVolleyId()
	_nNextVolley = _nNextVolley + 1;
	return getUserSlug() .. "-" .. _nNextVolley;
end

-- An action started outside the card (Mothership's wound type picker):
-- the card shows the action as pending until its outcome arrives.
function setCardActionPending(sCardId, sSpec)
	local w = _tCardsById[sCardId or ""];
	if w and w.setActionPending then
		w.setActionPending(sSpec);
	end
end

function unregisterCard(sCardId)
	if (sCardId or "") ~= "" then
		_tCardsById[sCardId] = nil;
	end
end

local function encodeMark(tMark)
	return table.concat({
		tMark.sCardId, tMark.sRow, tMark.sVolley, tMark.bSecret and "1" or "0",
	}, "|");
end

-- Marker of a resolved roll: the stamped field where the roll stayed on the
-- rolling client, the desc tag where it crossed to a target's save.
function getRollMark(rRoll)
	if not rRoll then
		return nil;
	end
	local s = rRoll.sCCMark
		or (rRoll.sSaveDesc or ""):match("%[" .. MARK_TAG .. " ([^%]]+)%]")
		or (rRoll.sDesc or ""):match("%[" .. MARK_TAG .. " ([^%]]+)%]");
	if not s then
		return nil;
	end
	local sCardId, sRow, sVolley, sSecret = s:match("^([^|]+)|([^|]+)|([^|]+)|([01])$");
	if not sCardId then
		return nil;
	end
	return { sCardId = sCardId, sRow = sRow, sVolley = sVolley, bSecret = (sSecret == "1") };
end

-- Run fn (which performs the row's action) with the marker pending, so
-- onMarkedPerformAction stamps every roll the action creates. The rolls are
-- created synchronously inside the perform call; only the dice come later.
function performMarkedAction(sCardId, sRow, sVolley, bSecret, fn)
	_tPendingMark = {
		sCardId = sCardId, sRow = sRow, sVolley = sVolley,
		bSecret = bSecret and true or false,
	};
	local bOK, vError = pcall(fn);
	_tPendingMark = nil;
	if not bOK then
		Debug.console("ChatCardsManager.performMarkedAction: ", vError);
	end
end

-- Roll types whose save-vs hops to the target's client through an OOB that
-- only carries the desc (5E's ActionPower; adapters add their own, PFRPG2's
-- castsave/spellsave).
local _tDescMarkTypes = { powersave = true };

function registerDescMarkTypes(tTypes)
	for _, sType in ipairs(tTypes or {}) do
		_tDescMarkTypes[sType] = true;
	end
end

local function stampMarkedRoll(rRoll)
	if not _tPendingMark or (type(rRoll) ~= "table") then
		return;
	end
	rRoll.sCCMark = encodeMark(_tPendingMark);
	-- Save-vs hops to the target's client through ActionPower's OOB,
	-- which only carries the desc; ride along as a bracketed tag (the
	-- card texts strip bracketed tags, and the native chat is hidden).
	-- Once: a roll may pass through more than one of the wrapped entry
	-- points (performAction, then the multi-action path).
	if _tDescMarkTypes[rRoll.sType or ""] and not (rRoll.sDesc or ""):find("[" .. MARK_TAG .. " ", 1, true) then
		rRoll.sDesc = (rRoll.sDesc or "") .. " [" .. MARK_TAG .. " " .. rRoll.sCCMark .. "]";
	end
end

function onMarkedPerformAction(draginfo, rActor, rRoll)
	stampMarkedRoll(rRoll);
	return _fPerformAction(draginfo, rActor, rRoll);
end

function onMarkedPerformMultiAction(draginfo, rActor, sType, rRolls)
	if _tPendingMark then
		for _, rRoll in ipairs(rRolls or {}) do
			stampMarkedRoll(rRoll);
		end
	end
	return _fPerformMultiAction(draginfo, rActor, sType, rRolls);
end

function onMarkedActionDirect(rActor, sDragType, rRolls, ...)
	if _tPendingMark then
		for _, rRoll in ipairs(rRolls or {}) do
			stampMarkedRoll(rRoll);
		end
	end
	return _fActionDirect(rActor, sDragType, rRolls, ...);
end

-- Broadcast one result entry for a marked roll; a no-op for unmarked rolls,
-- so resolve hooks can call it unconditionally. sMode "add" appends to the
-- row's current volley (per-target rolls), "set" replaces it (one shared
-- total resolving once per target would otherwise repeat itself).
-- tOutcome (optional) = { sCategory, sWho }: the result category this roll
-- landed in for one target (a PF2 degree), which picks the card's row
-- groups (ChatCardsCore.setPowerRowGroups); sWho names the target, empty
-- for a roll against a fixed DC. It travels with the entry, so it is as
-- secret as the entry is.
function sendActionResult(rRoll, sMode, sText, sStyle, tOutcome)
	local tMark = getRollMark(rRoll);
	if not tMark then
		return;
	end
	sendActionResultDirect(tMark, tMark.bSecret or isRollSecret(rRoll), sMode, sText, sStyle, tOutcome);
end

-- Direct form, for row actions that resolve without a roll (apply effect).
function sendActionResultDirect(tMark, bSecret, sMode, sText, sStyle, tOutcome)
	local msgOOB = {
		type = OOB_MSGTYPE_CARDRESULT,
		sCardId = tMark.sCardId,
		sRow = tMark.sRow,
		sVolley = tMark.sVolley,
		sMode = sMode or "add",
		sText = tostring(sText or ""),
		sStyle = sStyle or "",
		sCategory = (tOutcome and tOutcome.sCategory) or "",
		sWho = (tOutcome and tOutcome.sWho) or "",
	};
	-- Same routing as the cards: secret results reach the GM only, whose
	-- copy of a secret card is the only one that exists anyway.
	if bSecret then
		Comm.deliverOOBMessage(msgOOB, "");
	else
		Comm.deliverOOBMessage(msgOOB);
	end
end

-- Clients that never saw the card (joined later, card past the cap, secret
-- card elsewhere) simply have no window filed under the id.
function handleCardResultOOB(msgOOB)
	local w = _tCardsById[msgOOB.sCardId or ""];
	if w and w.applyActionResult then
		w.applyActionResult(msgOOB.sRow or "", msgOOB.sVolley or "",
			msgOOB.sMode or "add", msgOOB.sText or "", msgOOB.sStyle or "",
			msgOOB.sCategory or "", msgOOB.sWho or "");
	end
end

-- ===== Tags (the pills on action cards) =====
-- Which tags exist is a ruleset concern: each supported system registers
-- providers per card type and this manager stays ignorant of their content.
-- A provider receives the card context and returns a list of
-- { sText = "Advantage", sStyle = "positive" }; sStyle names a pill style
-- defined in the cc_chip template (positive, negative, neutral) — named for
-- meaning, not colour — and defaults to neutral when omitted or unknown.
local _tTagProviders = {};

function registerTagProvider(sCardType, fn)
	if (sCardType or "") == "" or type(fn) ~= "function" then
		return;
	end
	_tTagProviders[sCardType] = _tTagProviders[sCardType] or {};
	table.insert(_tTagProviders[sCardType], fn);
end

-- Runs every provider registered for the card type, in registration order,
-- and returns the encoded string for the card payload.
function buildTags(sCardType, tContext)
	local tTags = {};
	for _, fn in ipairs(_tTagProviders[sCardType or ""] or {}) do
		for _, tTag in ipairs(fn(tContext) or {}) do
			if (type(tTag) == "table") and ((tTag.sText or "") ~= "") then
				table.insert(tTags, tTag);
			end
		end
	end
	return encodeTags(tTags);
end

-- "Attack:red;Advantage:green;Finesse" — the suffix is the style name, and
-- no suffix means neutral. ';' and ':' are separators, so they are stripped
-- from labels.
-- Pills never wrap: a row wider than the card stretches it past the chat.
-- Lists are most important first, so trailing pills are dropped until the
-- row fits. Budget measured in FG (card at the default chat width): each
-- pill costs its text plus about 3 characters of padding; 51 fits, 56 does
-- not.
local TAG_ROW_BUDGET = 52;
function fitTagsToRow(tTags)
	if type(tTags) ~= "table" then
		return tTags;
	end
	local nUsed = 0;
	for i, tTag in ipairs(tTags) do
		nUsed = nUsed + #(tTag.sText or "") + 3;
		if nUsed > TAG_ROW_BUDGET then
			for j = #tTags, i, -1 do
				table.remove(tTags, j);
			end
			break;
		end
	end
	return tTags;
end

function encodeTags(tTags)
	local t = {};
	for _, tTag in ipairs(tTags or {}) do
		local sText = tostring(tTag.sText or ""):gsub("[;:]", " ");
		if sText ~= "" then
			local sStyle = tostring(tTag.sStyle or ""):gsub("[^%a]", "");
			if sStyle ~= "" then
				sText = sText .. ":" .. sStyle;
			end
			table.insert(t, sText);
		end
	end
	return table.concat(t, ";");
end

function decodeTags(sTags)
	local tTags = {};
	for sEntry in string.gmatch(sTags or "", "[^;]+") do
		local sText, sStyle = sEntry:match("^([^:]*):?(%a*)$");
		if (sText or "") ~= "" then
			table.insert(tTags, { sText = sText, sStyle = sStyle });
		end
	end
	return tTags;
end

-- ===== Generic roll cards =====

-- Card display name with fallbacks: actor display name, then the
-- sourcelinked record name (CT entries can carry an empty name field),
-- then the rolling user, then the local identity/GM label.
function getActorName(rActor, sUser)
	if rActor then
		local s = ActorManager.getDisplayName(rActor);
		if (s or "") ~= "" then
			return s;
		end
		s = ActorManager.getBaseName(rActor);
		if (s or "") ~= "" then
			return s;
		end
		-- Non-CT NPC records can resolve as "unidentified" (FG's record
		-- ID system returns their empty nonid_name); read the record's
		-- real name directly. NOTE: this reveals true names of
		-- unidentified NPCs on cards — swap the order of these two reads
		-- if a campaign relies on the identification mechanic.
		local nodeActor = ActorManager.getCreatureNode(rActor);
		if nodeActor then
			s = DB.getValue(nodeActor, "name", "");
			if s ~= "" then
				return s;
			end
			s = DB.getValue(nodeActor, "nonid_name", "");
			if s ~= "" then
				return s;
			end
		end
	end
	if (sUser or "") ~= "" then
		return sUser;
	end
	if Session.IsHost then
		return ChatIdentityManager.getGMIdentity();
	end
	local s = User.getIdentityLabel();
	if (s or "") ~= "" then
		return s;
	end
	return User.getUsername();
end

-- Build and broadcast a roll card. tExtra lets a ruleset's dedicated hook add
-- the pieces only it knows about — a target-DC line, an itemized modifier row,
-- a pass/fail outcome, a title of its own — while the common parts (actor,
-- portrait, dice, total, tags, secrecy) stay here.
function sendRollCard(rSource, rRoll, tExtra)
	local rActor = rSource;
	if not rActor and not Session.IsHost then
		rActor = ActorManager.getActiveActor();
	end

	local sName = getActorName(rActor, rRoll.sUser);

	tExtra = tExtra or {};
	local sTitle = tExtra.sTitle or cleanRollText(rRoll.sDesc or "");
	-- A tray roll's desc is just the modifier stack's when it had no label
	-- ("+25"): the modifier line below already says that.
	if (sTitle == "") or sTitle:match("^[%+%-]%d+$") then
		sTitle = text("Dice Roll");
	end

	-- Without an itemized breakdown from the hook, fall back to a single
	-- modifier line named after the roll source ("Dexterity +3") — the dice
	-- row no longer carries the bonus.
	-- bNoModLine: the system folds modifiers elsewhere (Mothership moves
	-- the target number), so a modifier line would mislead.
	local sLine1 = tExtra.sLine1 or "";
	local sMods = tExtra.sMods or "";
	if (sMods == "") and (sLine1 == "") and not tExtra.bNoModLine then
		local sMod = formatMod(rRoll.nMod);
		if sMod ~= "" then
			sLine1 = (sTitle:match(":%s*(.+)$") or text("Modifier")) .. " " .. sMod;
		end
	end

	local tPortrait = getActorPortrait(rActor);
	local tFields = {
		sCardType = "roll",
		sName = sName or "",
		sActorNode = rActor and ActorManager.getCreatureNodeName(rActor) or "",
		sSub = rRoll.sUser or (Session.IsHost and "Gamemaster" or User.getUsername()),
		sTitle = sTitle,
		-- The adapter's own when it adds to it (PF2's "1d20+12 vs 18").
		sFormula = tExtra.sFormula or buildDiceFormula(rRoll.aDice, rRoll.nMod or 0),
		-- The adapter's dice row when the ruleset took dice out of the
		-- roll (Mothership drops the discarded advantage dice outright):
		-- the card still shows them, dimmed.
		sDice = tExtra.sDice or encodeDiceResults(rRoll.aDice),
		sLine1 = sLine1,
		sLine2 = tExtra.sLine2 or "",
		sMods = sMods,
		-- rRoll.nTotal is from before the result handler ran: an adapter whose
		-- ruleset changes the dice there gives its own (Call of Cthulhu's
		-- bonus and penalty dice).
		sTotal = tostring(tExtra.nTotal or rRoll.nTotal or ActionsManager.total(rRoll)),
		sOutcome = tExtra.sOutcome or "",
		sIconAsset = tPortrait.sIconAsset,
		sTokenAsset = tPortrait.sTokenAsset,
		sIsGM = (not rActor and Session.IsHost) and "1" or "",
		sTags = buildTags("roll", { rSource = rSource, rRoll = rRoll, sTitle = sTitle }),
	};
	-- Tags only the hook knows about (read from the roll's own messages),
	-- after the providers'.
	if tExtra.tTags and (#tExtra.tTags > 0) then
		local sExtraTags = encodeTags(tExtra.tTags);
		if tFields.sTags == "" then
			tFields.sTags = sExtraTags;
		elseif sExtraTags ~= "" then
			tFields.sTags = tFields.sTags .. ";" .. sExtraTags;
		end
	end
	-- A draggable result (a damage roll to drop on a token): the roll as
	-- the action card rebuilds it at drag start (see its buildDragRoll).
	if (tExtra.sRollType or "") ~= "" then
		tFields.sRollType = tExtra.sRollType;
		tFields.sRollDesc = tExtra.sRollDesc or "";
		tFields.sRollMod = tostring(tExtra.nRollMod or 0);
		-- The dice the roll kept, when the card shows more than those.
		-- sRollDice from the adapter: "-" drags the result as a fixed
		-- number, without dice.
		if tExtra.sRollDice then
			tFields.sRollDice = tExtra.sRollDice;
		elseif tExtra.sDice then
			tFields.sRollDice = encodeDiceResults(rRoll.aDice);
		end
	elseif (rRoll.sType or "") == "dice" then
		-- Untyped dice (the desktop tray): the total drags off as a plain
		-- number, which any number field takes as its value and a
		-- combatant takes as an adapter decides (see setDiceDropHandler).
		tFields.sDragNumber = "1";
	end
	-- Card actions the adapter offers on this roll, in order (Mothership's
	-- stress and panic check after a critical failure): the card gets an
	-- id, so an action's outcome can be reported back into every copy
	-- (sendCardActionDone).
	local tActions = tExtra.tActions or {};
	if ((tExtra.sAction or "") ~= "") and (#tActions == 0) then
		tActions = { tExtra.sAction };
	end
	if #tActions > 0 then
		tFields.sActions = table.concat(tActions, ";");
		tFields.sCardId = nextCardId();
	end
	-- An id the adapter minted itself, so a later update can find the card
	-- (sendCardFieldsUpdate).
	if (tExtra.sCardId or "") ~= "" then
		tFields.sCardId = tExtra.sCardId;
	end
	-- The chat messages this card replaces (see supersedeNotices).
	for i, sText in ipairs(tExtra.tSupersedes or {}) do
		tFields["sSupersede" .. i] = sText;
	end
	-- What the roll resolved into (a table roll's drawn rows): indexed flat
	-- fields, since OOB payloads carry no nesting. The card reads sResultN
	-- until the first missing index.
	for i, tResult in ipairs(tExtra.tResults or {}) do
		tFields["sResult" .. i] = tResult.sText or "";
		tFields["sResultClass" .. i] = tResult.sClass or "";
		tFields["sResultRecord" .. i] = tResult.sRecord or "";
	end
	sendCardOOB(tFields, isRollSecret(rRoll));
end

-- Player label for a speech card. Chat messages carry no username, so the
-- speaker is resolved from the engine's identity list: the sender label is
-- an identity label, and identities know their owning user (the same
-- mapping ChatManager.searchForIdentity uses for whisper autocomplete).
-- This is what catches a player speaking as an NPC they have been given.
-- Falls back to record ownership (the CT entry first, since control of a
-- combatant is granted there rather than on the creature record), then to
-- "Gamemaster" for the GM's own voices.
function getSpeakerUser(msg)
	local sSender = msg.sender or "";
	if sSender ~= "" then
		for _, sIdentity in ipairs(User.getAllActiveIdentities() or {}) do
			if User.getIdentityLabel(sIdentity) == sSender then
				local sOwner = User.getIdentityOwner(sIdentity);
				if (sOwner or "") ~= "" then
					return sOwner;
				end
				break;
			end
		end
	end

	local rActor = ActorManager.resolveActor(msg.sActorNode);
	if rActor then
		local nodeCT = ActorManager.getCTNode(rActor);
		if nodeCT then
			local sOwner = DB.getOwner(nodeCT);
			if (sOwner or "") ~= "" then
				return sOwner;
			end
		end
		local sOwner = ActorManager.getOwner(rActor);
		if (sOwner or "") ~= "" then
			return sOwner;
		end
	end
	return "Gamemaster";
end

-- A whisper's sender as CoreRPG labels it: "Rashta" when received, or
-- "Rashta -> GM" with the recipient (" -> GM", no name, on the sender's own
-- copy). Returns the speaker and the recipient ("" when it is not told).
function parseWhisperSender(sSender)
	local sFrom, sTo = sSender:match("^(.-)%s*%->%s*(.+)$");
	if not sFrom then
		sFrom, sTo = sSender, "";
	elseif sFrom == "" then
		if Session.IsHost then
			sFrom = ChatIdentityManager.getGMIdentity();
		else
			local sIdentity = User.getCurrentIdentity();
			sFrom = (sIdentity and User.getIdentityLabel(sIdentity)) or "";
		end
	end
	if (sFrom or "") == "" then
		sFrom = "?";
	end
	return sFrom, sTo;
end

-- A character's emote arrives as one sentence with no sender ("Durin
-- Stonefist raises his axe"). Returns the name it starts with and the rest,
-- or nil when it is nobody known here. The longest name wins ("Goblin 12"
-- over "Goblin 1").
function splitEmote(sText)
	local sFound = "";
	local function try(sName)
		sName = sName or "";
		if (#sName > #sFound) and (sText:sub(1, #sName + 1) == (sName .. " ")) then
			sFound = sName;
		end
	end
	for _, nodeCT in pairs(CombatManager.getCombatantNodes()) do
		try(ActorManager.getDisplayName(ActorManager.resolveActor(nodeCT)));
	end
	for _, nodeChar in ipairs(DB.getChildList("charsheet")) do
		try(DB.getValue(nodeChar, "name", ""));
	end
	for _, sIdentity in ipairs(User.getAllActiveIdentities() or {}) do
		try(User.getIdentityLabel(sIdentity));
	end
	if sFound == "" then
		return nil;
	end
	return sFound, StringManager.trim(sText:sub(#sFound + 1));
end

-- ===== Generic messages =====

-- Speech-like modes get a speech card; everything else without dice gets a
-- full-width text card. Story is handled separately: it is narration rather
-- than someone speaking, so it gets no portrait and an italic font.
local _tSpeechModes = { chat = true, emote = true, ooc = true, whisper = true };

-- Uppercase tags that identify roll messages (built by encodeActionText from
-- the action strings, e.g. "[ATTACK (M)] Mace"). All rolls become structured
-- cards via the resolveAction hook, so their text messages are skipped.
-- NOTE: dice data is NOT available on received messages (msg.dice arrives
-- empty), so classification is text-based.
-- These defaults are the tags shared across the d20 family; an adapter
-- registers its system's own on top (registerRollTags).
local _tRollTags = {
	ATTACK = true, DAMAGE = true, HEAL = true, SAVE = true, CHECK = true,
	SKILL = true, INIT = true, TABLE = true,
};

-- Apply-result labels whose outcome a card already reports, so their chat
-- message would only repeat it. Adapters add their system's labels
-- (registerRedundantApplies).
local _tRedundantApplies = {
	Attack = true, Save = true,
};

-- Applies that report a change to an actor instead: what a card shows is the
-- roll, while these carry the amount that actually landed after resistances,
-- caps and the like, so they become a banner in plain words. Adapters add
-- their system's labels (registerApplyBanners); a phrase may carry
-- fFormat(sText, sTarget, nValue) returning the whole sentence, or nil for
-- the plain one.
local _tApplyBanners = {
	Damage = { sVerb = "takes", sUnit = "damage" },
	Heal = { sVerb = "recovers", sUnit = "hit points" },
};

-- Adapter registration for the three tables above. Labels never expire, so
-- registering is enough — there is no unregister.
function registerRollTags(tTags)
	for _, sTag in ipairs(tTags or {}) do
		_tRollTags[sTag] = true;
	end
end

function registerRedundantApplies(tLabels)
	for _, sLabel in ipairs(tLabels or {}) do
		_tRedundantApplies[sLabel] = true;
	end
end

function registerApplyBanners(tBanners)
	for sLabel, tPhrase in pairs(tBanners or {}) do
		_tApplyBanners[sLabel] = tPhrase;
	end
end

-- Lua patterns for system output that carries no bracketed tag to classify
-- by (Daggerheart's "Reaction [12][vs. DC 14] -> ..." result lines); a
-- match drops the message, like a recognized roll tag. Never applied to
-- speech-mode messages, so a player saying "Reaction speed!" is safe.
local _tSkipPatterns = {};

function registerSkipPatterns(tPatterns)
	for _, sPattern in ipairs(tPatterns or {}) do
		table.insert(_tSkipPatterns, sPattern);
	end
end

-- Card actions: a button an adapter offers on a card it builds (the
-- applied card's "Apply Broken Armor", the roll card's "Add 1 Stress" and
-- "Roll Panic Check"). A card names its actions by spec: the id, or
-- "id:arg" when one action takes a parameter (Mothership's stress amount,
-- "mothership_stress:+1"). The registered table, by id:
--   sLabel / fLabel(tData, sArg)   the button's text
--   fAvailable(tData, sArg)        runs on every client that draws the
--                                  card, so it decides who sees the button
--   fRun(tData, sArg)              the press; may return sDone, sStyle when
--                                  the outcome is known at once, or false
--                                  when nothing happened yet (it asked for
--                                  something first: the button stays)
--   sDoneLabel / fDone(tData, sArg) the note shown once the action was
--                                  taken (pressed, or fDone: a later card
--                                  for the same target)
--   sPendingLabel                  shown on the pressing client while an
--                                  outcome that comes later (a roll) is on
--                                  its way; sendCardActionDone brings it
--                                  into every copy of the card.
local _tCardActions = {};

function registerCardAction(sId, tAction)
	if ((sId or "") ~= "") and (type(tAction) == "table") then
		_tCardActions[sId] = tAction;
	end
end

local function resolveCardAction(sSpec)
	local sId, sArg = (sSpec or ""):match("^([^:]*):?(.*)$");
	return _tCardActions[sId or ""], sArg or "";
end

local function callCardAction(fn, tData, sArg)
	if not fn then
		return nil;
	end
	local bOK, vResult, vResult2 = pcall(fn, tData, sArg);
	if not bOK then
		Debug.console("ChatCardsManager card action: ", vResult);
		return nil;
	end
	return vResult, vResult2;
end

function isCardActionAvailable(sSpec, tData)
	local tAction, sArg = resolveCardAction(sSpec);
	return tAction and callCardAction(tAction.fAvailable, tData, sArg) and true or false;
end

function isCardActionDone(sSpec, tData)
	local tAction, sArg = resolveCardAction(sSpec);
	return tAction and callCardAction(tAction.fDone, tData, sArg) and true or false;
end

-- The action's icon, drawn like a power card row's button: sIcon or
-- fIcon(tData, sArg) from its registration, else the card button's default
-- (CoreRPG's button_roll). CoreRPG's row icons (button_action_attack,
-- _damage, _heal, _save, _effect, button_roll) exist in every ruleset.
function getCardActionIcon(sSpec, tData)
	local tAction, sArg = resolveCardAction(sSpec);
	if not tAction then
		return "";
	end
	return callCardAction(tAction.fIcon, tData, sArg) or tAction.sIcon or "";
end

-- The tooltip of a card's name: who sent it (sFormat, "Rolled by %s"), or ""
-- when that says nothing the card does not: the GM on a creature that is
-- not a player character, or a player on their own character. It shows when
-- someone acts for another (the GM rolling for a PC).
function getUserNote(t, sFormat)
	local sSub = (t and t.sSub) or "";
	if (sSub == "") or (sSub == t.sName) then
		return "";
	end
	local sActorNode = t.sActorNode or "";
	local nodeActor = (sActorNode ~= "") and DB.findNode(sActorNode) or nil;
	local bPC = sActorNode:match("^charsheet%.") ~= nil;
	if (sSub == "Gamemaster") and not bPC then
		return "";
	end
	if bPC and nodeActor and (DB.getOwner(nodeActor) == sSub) then
		return "";
	end
	return string.format(text(sFormat), sSub);
end

function getCardActionLabel(sSpec, tData)
	local tAction, sArg = resolveCardAction(sSpec);
	if not tAction then
		return "";
	end
	return callCardAction(tAction.fLabel, tData, sArg) or tAction.sLabel or "";
end

function getCardActionDoneLabel(sSpec)
	local tAction = resolveCardAction(sSpec);
	return (tAction or {}).sDoneLabel or "";
end

function getCardActionPendingLabel(sSpec)
	local tAction = resolveCardAction(sSpec);
	tAction = tAction or {};
	return tAction.sPendingLabel or tAction.sDoneLabel or "";
end

function runCardAction(sSpec, tData)
	local tAction, sArg = resolveCardAction(sSpec);
	if not tAction then
		return nil;
	end
	return callCardAction(tAction.fRun, tData, sArg);
end

-- The outcome of a card's action, into every client's copy of the card
-- (by the sCardId sendRollCard minted): sText as the note for the action
-- sSpec, tinted with the card theme colour sStyle ("positive"/"negative",
-- optional). Secret goes to the GM only, like the card it answers.
function sendCardActionDone(sCardId, sSpec, sText, sStyle, bSecret, tUsers)
	if ((sCardId or "") == "") or ((sText or "") == "") then
		return;
	end
	sendCardUpdateOOB({
		sCardId = sCardId,
		sActionKey = sSpec or "",
		sActionDone = sText,
		sActionStyle = sStyle or "",
	}, bSecret, tUsers);
end

-- Card menu items: an entry in a card's right-click radial menu, for an
-- action too rare to earn a button on every card (PF2's Hero Point
-- reroll). By id:
--   sLabel, sIcon, nPosition       the radial entry (positions 1-8)
--   fAvailable(tData)              per client, when the card is drawn
--   fRun(tData)                    the selection
local _tCardMenuItems = {};

function registerCardMenuItem(sId, tItem)
	if ((sId or "") ~= "") and (type(tItem) == "table") then
		_tCardMenuItems[sId] = tItem;
	end
end

-- The items this client may use on a card, by radial position.
function getCardMenuItems(tData)
	local tItems = {};
	for _, tItem in pairs(_tCardMenuItems) do
		local bOK, bAvailable = pcall(tItem.fAvailable or function() return true; end, tData);
		if bOK and bAvailable and tItem.nPosition and not tItems[tItem.nPosition] then
			tItems[tItem.nPosition] = tItem;
		end
	end
	return tItems;
end

-- System messages an adapter turns into cards itself, when they fit none
-- of the tables above (Mothership's "Damage [16] -> [to X] [ARMOR
-- DESTROYED]" opens with no bracketed label). fn(msg, sText) returns true
-- when it carded (or deliberately dropped) the message. Never consulted for
-- speech-mode messages.
local _tMessageFormatters = {};

function registerMessageFormatter(fn)
	if type(fn) == "function" then
		table.insert(_tMessageFormatters, fn);
	end
end

function isRollTagged(sText)
	local sTag = (sText or ""):match("^%[(%u+)");
	return (sTag and _tRollTags[sTag]) and true or false;
end

function matchesSkipPattern(sText)
	for _, sPattern in ipairs(_tSkipPatterns) do
		if (sText or ""):match(sPattern) then
			return true;
		end
	end
	return false;
end

function onReceiveMessage(msg)
	if not msg then
		return;
	end
	-- NOTE: secret messages are NOT skipped here. The engine only delivers
	-- them to clients allowed to see them (e.g. the GM's apply-result
	-- messages when NPCs are involved arrive with secret=true). Roll
	-- secrecy for cards is enforced at the OOB source via rRoll.bSecret.

	local sText = msg.text or "";
	if _nLogStart then
		local sPlain = decodeLogText(sText):gsub("%s", "");
		if sPlain ~= "" then
			table.insert(_tReceivedWhileLoading, sPlain);
		end
	end

	-- Defensive: if dice ever do arrive, the roll is already carded via OOB.
	if msg.dice and #msg.dice > 0 then
		return;
	end

	if isRollTagged(sText) then
		return;
	end
	if not _tSpeechModes[msg.mode or ""] and matchesSkipPattern(sText) then
		return;
	end

	-- Apply-result messages from ActionCore.applyMessage use mixed-case labels
	-- ("[Attack (M)] Rapier [22] -> [Ireena] [HIT]", "[Save] [16] [vs DC 12]
	-- [SUCCESS]"). Where a card already shows that roll's result, the message
	-- is redundant, so it is dropped; damage applications instead become a
	-- "takes N damage" banner, since no card reports the applied total.
	-- Capture up to the closing bracket, an order "#2" or a "(M)" range, so
	-- two-word labels ("System Shock") are not cut at the space.
	local sApplyLabel = sText:match("^%[(%a[^%]#%(]*)");
	if sApplyLabel then
		sApplyLabel = StringManager.trim(sApplyLabel);
	end
	if sApplyLabel and _tRedundantApplies[sApplyLabel] then
		return;
	end
	if sApplyLabel and _tApplyBanners[sApplyLabel] then
		addApplyBanner(sText, _tApplyBanners[sApplyLabel]);
		return;
	end

	if (msg.mode or "") == "story" then
		if sText ~= "" then
			addStoryCard(sText);
		end
		return;
	end

	local sSender, sWhisperTo = msg.sender or "", "";
	if (msg.mode or "") == "whisper" then
		sSender, sWhisperTo = parseWhisperSender(sSender);
		msg.sender = sSender;
	end
	-- A player's OOC is signed "user (character)", the user often blank: the
	-- card names the character, like the rest of what they say.
	if (msg.mode or "") == "ooc" then
		msg.sender = sSender:match("%(([^()]+)%)%s*$") or sSender;
	end
	if ((msg.mode or "") == "emote") and (sSender == "") then
		local sName, sRest = splitEmote(sText);
		if sName then
			msg.sender = sName;
			sText = sRest;
		end
	end
	if _tSpeechModes[msg.mode or ""] and (msg.sender or "") ~= "" then
		local tPortrait = getMessagePortrait(msg);
		local bGM = tPortrait.bGM or (msg.sender == ChatIdentityManager.getGMIdentity());
		-- For the name link. msg.sActorNode does not survive delivery, so
		-- received messages fall back to the sender-name lookup.
		local rSpeaker = ActorManager.resolveActor(msg.sActorNode)
			or findActorBySenderName(msg.sender);
		addCard("chatcard_speech", {
			sName = msg.sender,
			sSub = getSpeakerUser(msg),
			sText = sText,
			sMode = msg.mode,
			sTo = sWhisperTo,
			sActorNode = rSpeaker and ActorManager.getCreatureNodeName(rSpeaker) or "",
			sIconAsset = tPortrait.sIconAsset,
			sTokenAsset = tPortrait.sTokenAsset,
			sIsGM = bGM and "1" or "",
		});
		return;
	end

	for _, fn in ipairs(_tMessageFormatters) do
		if fn(msg, sText) then
			return;
		end
	end

	-- Turn, round and effect notices are rewritten into plain sentences on a
	-- system card (background, no icon); everything else keeps the raw text.
	local sNoticeClass, tNotice = formatSystemNotice(sText);
	if sNoticeClass then
		addCard(sNoticeClass, tNotice);
		return;
	end

	-- Everything left is engine/ruleset chatter (unrecognized system
	-- messages, module loads, ...): a frameless notice, keeping whatever
	-- icon the message carries.
	if (sText ~= "") and not takePendingSupersede(sText) then
		addNoticeCard(sText, getMessageIcon(msg));
	end
end

-- ===== Recognized system notices =====
-- Engine chatter arrives as bracketed text built for the native chat log
-- ("[TURN] Wololo", "Effect ['LIGHT: 20 light']\r-> [to Elara]"). The ones
-- whose pieces can be pulled apart reliably become sentences on a system
-- card; the rest fall through to a frameless notice unchanged. The bracketed
-- tags themselves are localized (CoreRPG strings), so they are compared
-- against Interface.getString rather than hardcoded in the patterns.

-- Returns the card class to show the notice on plus its card data, or nil
-- when the message is none of the recognized notices.
function formatSystemNotice(sText)
	local sRound = formatRoundNotice(sText);
	if sRound then
		return "chatcard_round", { sText = sRound };
	end
	local sName, sDetail = parseTurnNotice(sText);
	if sName then
		return getTurnCard(sName, sDetail);
	end
	-- The effect card composes its own sentence: it needs the pieces apart to
	-- render the names in bold.
	local tEffect = parseEffectNotice(sText);
	if tEffect then
		return "chatcard_effect", tEffect;
	end
	local tStatus = parseEffectStatusNotice(sText);
	if tStatus then
		return "chatcard_effect", tStatus;
	end
	return nil;
end

-- "[ROUND 3]" -> "Round 3", on the centred card.
function formatRoundNotice(sText)
	local sTag, sNumber = sText:match("^%[(%a[%a%s]-)%s+(%d+)%]%s*$");
	if sTag ~= Interface.getString("combat_tag_round") then
		return nil;
	end
	return StringManager.capitalize(sTag:lower()) .. " " .. sNumber;
end

-- "[TURN] Wololo" -> "Wololo" and, with the "show effects on turn" option
-- (RSHE), the actor's effects, which the engine appends as indented lines.
function parseTurnNotice(sText)
	local sFirstLine, sRest = sText:match("^([^\r\n]*)[\r\n]*(.*)$");
	local sTag, sName = sFirstLine:match("^%[([^%]]+)%]%s*(.-)%s*$");
	if (sTag ~= Interface.getString("combat_tag_turn")) or (sName == "") then
		return nil;
	end
	return sName, sRest;
end

-- The turn card's class and data: a plain system card when there is no
-- portrait to show.
function getTurnCard(sName, sDetail, rActor)
	rActor = rActor or findActorBySenderName(sName);
	local sSentence = string.format(text("It's %s's turn"), sName);
	local t = getActorPortrait(rActor);
	sDetail = StringManager.trim(sDetail or "");
	if (t.sIconAsset == "") and (t.sTokenAsset == "") then
		return "chatcard_system", { sText = sSentence .. ((sDetail ~= "") and ("\n" .. sDetail) or "") };
	end
	t.sText = sSentence;
	t.sDetail = sDetail;
	t.sActorNode = ActorManager.getCreatureNodeName(rActor) or "";
	return "chatcard_turn", t;
end

-- The effect-applied notice, from EffectManager.onEffectAddNotify:
-- "Effect ['LIGHT: 20 light; [D: 1 hour]']\r-> [to Elara Brightwood]\r[by Wololo]"
-- ("[by ...]" only when the effect has a source). The same "Effect ['...']"
-- shape is also used for status notices, which carry a status instead of a
-- "[to ...]" target — the recognized ones get their own effect card (see
-- parseEffectStatusNotice), the rest stay notices.
-- Returns the card's pieces: name, rules logic, source (may be empty) and
-- target. The wording is the card's business, not this one's.
-- How an adapter reads an effect string for the effect cards:
-- fn(sEffect, bNameOnly) returns the card's name and the line under it
-- (nil name: the core's own split). bNameOnly for the status notices
-- (expired, removed...), which show the name alone.
local _fEffectDescriber = nil;
function setEffectDescriber(fn)
	_fEffectDescriber = fn;
end

function describeEffect(sEffect, bNameOnly)
	if not _fEffectDescriber then
		return nil;
	end
	local bOK, sName, sLogic = pcall(_fEffectDescriber, sEffect or "", bNameOnly);
	if bOK and ((sName or "") ~= "") then
		return sName, sLogic or "";
	end
	return nil;
end

-- The power an unnamed effect came from ("[from Mage Armor]" on its
-- applied notice), remembered by target and effect text so its status
-- notices (expired, removed...) can name it too. Session memory only:
-- after a reload the status card falls back to the effect's own words.
local MAX_EFFECT_ORIGINS = 200;
local _tEffectOrigins = {};
local _tEffectOriginOrder = {};

local function effectOriginKey(sTarget, sEffect)
	return StringManager.trim(sTarget or "") .. "|" .. StringManager.trim(sEffect or "");
end

function rememberEffectOrigin(sTarget, sEffect, sPower)
	local sKey = effectOriginKey(sTarget, sEffect);
	if not _tEffectOrigins[sKey] then
		table.insert(_tEffectOriginOrder, sKey);
		if #_tEffectOriginOrder > MAX_EFFECT_ORIGINS then
			_tEffectOrigins[table.remove(_tEffectOriginOrder, 1)] = nil;
		end
	end
	_tEffectOrigins[sKey] = sPower;
end

function getEffectOrigin(sTarget, sEffect)
	return _tEffectOrigins[effectOriginKey(sTarget, sEffect)];
end

function parseEffectNotice(sText)
	local sLabel, sEffect = sText:match("^([^%[]+)%s*%['(.-)'%]");
	if not sLabel or (StringManager.trim(sLabel) ~= Interface.getString("effect_label")) then
		return nil;
	end
	local sTarget = sText:match("%[to ([^%]]+)%]");
	if not sTarget then
		return nil;
	end

	local sName, sLogic = splitEffectName(sEffect);
	-- "[from X]" names the power the effect came from. The 5E hooks add it
	-- (as the notice's last line) exactly when the effect string carries no
	-- name of its own, so it wins the name slot and the whole effect string
	-- is rules text.
	local sPower = sText:match("%[from ([^%]]+)%]%s*$");
	if sPower then
		sName = sPower;
		sLogic = sEffect;
		rememberEffectOrigin(sTarget, sEffect, sPower);
	elseif sName == "" then
		sName = text("Unknown effect");
	end
	local sDescName, sDescLogic = describeEffect(sEffect, false);
	if sDescName then
		-- A power named by "[from X]" keeps the name slot.
		if sPower then
			sLogic = sDescLogic;
		else
			sName, sLogic = sDescName, sDescLogic;
			-- Named by its rules ("+3 AC"): not the same line twice.
			if (sLogic or ""):gsub("%.$", ""):lower() == sName:lower() then
				sLogic = "";
			end
		end
	end
	return {
		sName = sName,
		sLogic = sLogic,
		-- Empty for effects applied without a source actor (the GM typing one
		-- straight onto a combatant, most character-sheet effects).
		sSource = sText:match("%[by ([^%]]+)%]") or "",
		sTarget = sTarget,
	};
end

-- The effect status notices, from EffectManager's expire/disable/duplicate
-- paths: "Effect ['AC: 5'] -> [EXPIRED] [on Elara Brightwood]" ("[on ...]"
-- only when the actor is known). Statuses become the card sentence's verb
-- phrase; bStatusFirst puts the phrase right after the name ("Effect Prone
-- already exists on Acolyte") instead of the lifecycle order ("The effect
-- AC: 5 on Elara Brightwood expired"). Unrecognized statuses (TARGET
-- IMMUNE, ...) and the follow-on rewrite ("Effect [X] -> [Y]") fall through
-- to a notice. The tags are localized CoreRPG strings, so the keys are read
-- through Interface.getString — lazily, since strings load after this script.
local _tEffectStatusPhrases = nil;
function getEffectStatusPhrase(sStatus)
	if not _tEffectStatusPhrases then
		_tEffectStatusPhrases = {
			[Interface.getString("effect_status_expired")] = { sPhrase = "expired" },
			[Interface.getString("effect_status_singleused")] = { sPhrase = "was used up" },
			[Interface.getString("effect_status_disabled")] = { sPhrase = "was disabled" },
			[Interface.getString("effect_status_deactivated")] = { sPhrase = "was deactivated" },
			[Interface.getString("effect_status_exists")] = { sPhrase = "already exists", bStatusFirst = true },
		};
	end
	return _tEffectStatusPhrases[sStatus];
end

-- Returns the card pieces of a status notice (sTarget may be empty; sStatus
-- carries the phrase, bStatusFirst its ordering), or nil for any other
-- message.
function parseEffectStatusNotice(sText)
	local sLabel, sEffect, sRest = sText:match("^([^%[]+)%['(.-)'%]%s*%->%s*(.+)$");
	if not sLabel then
		-- With the "shorten effects" option (EFFSHORT) a multi-clause effect
		-- arrives unquoted, cut to its first clause plus '*': "[Bless*]".
		-- The cut keeps the opening quote of a quoted string:
		-- "['IFT: CUSTOM(Hunt Prey)*]".
		sLabel, sEffect, sRest = sText:match("^([^%[]+)%[([^%]]*)%]%s*%->%s*(.+)$");
		if sEffect then
			sEffect = sEffect:gsub("^'", ""):gsub("'$", "");
		end
	end
	if not sLabel or (StringManager.trim(sLabel) ~= Interface.getString("effect_label")) then
		return nil;
	end
	local tStatus = getEffectStatusPhrase(sRest:match("^%[([^%]]+)%]") or "");
	if not tStatus then
		return nil;
	end

	local sName, sLogic = splitEffectName(sEffect);
	-- Unlike the applied notice there is no "[from ...]" power to name a
	-- bare rules string ("AC: 5"), so it goes in the name slot whole.
	if not hasEffectName(sEffect) then
		sName = StringManager.trim(sEffect);
		sLogic = "";
	end
	local sDescName = describeEffect(sEffect, true);
	if sDescName then
		sName, sLogic = sDescName, "";
	end
	-- The power it came from, when this session saw it applied.
	local sTarget = sRest:match("%[on ([^%]]+)%]") or "";
	local sPower = getEffectOrigin(sTarget, sEffect);
	if sPower then
		sName, sLogic = sPower, "";
	end
	if sName == "" then
		return nil;
	end
	return {
		sName = sName,
		sLogic = sLogic,
		sTarget = sTarget,
		sStatus = tStatus.sPhrase,
		bStatusFirst = tStatus.bStatusFirst or false,
	};
end

-- An effect string is a list of ';'-separated clauses, optionally led by a
-- display name: "LIGHT: 20 light; [D: 1 hour]" -> "LIGHT" + "20 light;
-- [D: 1 hour]", "Celestial Resistance; RESIST: necrotic,radiant" ->
-- "Celestial Resistance" + "RESIST: necrotic,radiant". The name ends at the
-- first ';' or ':' outside brackets — a duration clause ("[D: 1 hour]") or a
-- concentration marker carries separators of its own.
-- NOTE: an effect written as bare rules text ("IMMUNE: poison") has no name
-- to find, so its first tag becomes the name (unless a "[from ...]" marker
-- supplied the originating power, see parseEffectNotice).
-- Also returns the separator the name ended at, for hasEffectName.
function splitEffectName(sEffect)
	local nDepth = 0;
	for i = 1, #sEffect do
		local sChar = sEffect:sub(i, i);
		if (sChar == "[") or (sChar == "(") then
			nDepth = nDepth + 1;
		elseif (sChar == "]") or (sChar == ")") then
			nDepth = math.max(nDepth - 1, 0);
		elseif (nDepth == 0) and ((sChar == ";") or (sChar == ":")) then
			return StringManager.trim(sEffect:sub(1, i - 1)), StringManager.trim(sEffect:sub(i + 1)), sChar;
		end
	end
	return StringManager.trim(sEffect), "", "";
end

-- Whether an effect string leads with a display name of its own: a first
-- clause with no ':' inside it ("Bless; ...", plain "Prone"), as opposed to
-- opening straight with a rules tag ("AC: 3", "LIGHT: 20 light").
function hasEffectName(sEffect)
	local sName, _, sSep = splitEffectName(sEffect or "");
	-- "@ADVATK" is a tag too.
	return (sName ~= "") and (sSep ~= ":") and (sName:sub(1, 1) ~= "@");
end

-- The received copy of a message carries its icon in msg.assets, as
-- { type = "icon", name = "turn_flag", w = 0, h = 0 } — msg.icon does not
-- survive the trip (both verified in-app). msg.icon is still read first for
-- robustness (a string or a list of names depending on the sender). Portrait
-- assets (identity icons on speech-like messages, at their real size rather
-- than 0x0) are not message icons, so they are skipped.
function getMessageIcon(msg)
	local vIcon = msg.icon;
	if type(vIcon) == "table" then
		vIcon = vIcon[1];
	end
	if (type(vIcon) == "string") and (vIcon ~= "") then
		return vIcon;
	end
	local tAsset = msg.assets and msg.assets[1];
	if (type(tAsset) == "table") and (tAsset.type == "icon")
			and ((tAsset.name or "") ~= "") and not tAsset.name:match("^portrait_") then
		return tAsset.name;
	end
	return "";
end

-- With results hidden from players (SHRR) their copy of an applied message
-- says who was damaged or healed but not by how much. Under the card of the
-- roll that did it, that line adds nothing and reads like a fault, so it is
-- dropped; without such a card (the GM applying by hand, a hidden roll) it
-- is the only sign, and stays. A card answers for one message.
local APPLIED_LOOKBACK = 12;
function isAppliedByShownRoll(sTarget, bDamage, tWords)
	if not _cList or ((sTarget or "") == "") then
		return false;
	end
	local tWindows = _cList.getWindows();
	for j = #tWindows, math.max(1, #tWindows - APPLIED_LOOKBACK + 1), -1 do
		local w = tWindows[j];
		if (w.getClass() == "chatcard_action") and w.claimApplied and w.claimApplied(sTarget, bDamage, tWords) then
			return true;
		end
	end
	return false;
end

-- "[Damage (M)] Rapier [7] -> [Ireena Kolyana] [WOUNDED]" ->
-- "Ireena Kolyana takes 7 damage". The GM's copy carries the amount; the
-- players' short form does not, so it is optional.
function addApplyBanner(sText, tPhrase)
	local sTarget = sText:match("%->%s*%[([^%]]+)%]");
	if not sTarget then
		addSystemCard(sText);
		return;
	end
	local nValue = tonumber(sText:match("%[(%-?%d+)%]"));
	if not nValue and sText:match("%->%s*%b[]%s*$")
			and isAppliedByShownRoll(sTarget, tPhrase.sUnit == "damage") then
		return;
	end
	-- An adapter may word the banner itself (Daggerheart: damage becomes
	-- HP marked by threshold) — a sentence for the system card, or a
	-- chatcard_applied table ({ sTarget, sVerb, sAmount, sNotes, sTags });
	-- nil falls back to the plain phrase.
	if type(tPhrase.fFormat) == "function" then
		local bOK, vResult = pcall(tPhrase.fFormat, sText, sTarget, nValue);
		if bOK and (type(vResult) == "table") then
			addCard("chatcard_applied", vResult);
			return;
		elseif bOK and ((vResult or "") ~= "") then
			addSystemCard(vResult);
			return;
		elseif not bOK then
			Debug.console("ChatCardsManager apply banner formatter: ", vResult);
		end
	end
	if nValue then
		addSystemCard(string.format("%s %s %d %s", sTarget, tPhrase.sVerb, nValue, tPhrase.sUnit));
	else
		addSystemCard(string.format("%s %s %s", sTarget, tPhrase.sVerb, tPhrase.sUnit));
	end
end

-- "[SAVE] Dexterity save [EFFECTS +1]" -> "Save: Dexterity save"
function cleanRollText(s)
	local sTag, sRest = s:match("^%[([^%]]+)%]%s*(.*)$");
	if sTag then
		sTag = StringManager.capitalize(sTag:lower():gsub("%s*%(.-%)", ""));
		s = sTag .. ": " .. sRest;
	end
	s = s:gsub("%s*%[[^%]]*%]", "");
	-- Nothing but the tag ("[INIT]"): no colon left hanging.
	s = s:gsub(":%s*$", "");
	if s == "Init" then
		s = "Initiative";
	end
	return s;
end

-- "+4" / "-2" for the trailing modifier slot; empty when zero
function formatMod(nMod)
	if (nMod or 0) == 0 then
		return "";
	end
	return string.format("%+d", nMod);
end

-- Serialize per-die results for OOB transport: "d20:15;gd20:15;d6:3:x"
-- (":x" marks a die dropped by advantage/disadvantage).
function encodeDiceResults(aDice)
	local t = {};
	for _, d in ipairs(aDice or {}) do
		if type(d) == "table" then
			table.insert(t, string.format("%s:%d%s",
				d.type or "d6", d.result or 0, d.dropped and ":x" or ""));
		end
	end
	return table.concat(t, ";");
end

function buildDiceFormula(aDice, nMod)
	local tCount = {};
	local tOrder = {};
	for _, d in ipairs(aDice or {}) do
		local sType = (type(d) == "table") and (d.type or "") or tostring(d);
		local sDie = sType:match("(d%d+)") or sType;
		if sDie ~= "" then
			if not tCount[sDie] then
				table.insert(tOrder, sDie);
			end
			tCount[sDie] = (tCount[sDie] or 0) + 1;
		end
	end
	local tParts = {};
	for _, sDie in ipairs(tOrder) do
		if tCount[sDie] > 1 then
			table.insert(tParts, tCount[sDie] .. sDie);
		else
			table.insert(tParts, sDie);
		end
	end
	local s = table.concat(tParts, "+");
	if (nMod or 0) ~= 0 then
		s = s .. string.format("%+d", nMod);
	end
	return s;
end

-- ===== Rich text (mixed-font sentences) =====
-- A text widget carries a single font, so a sentence with bold parts in it
-- cannot be one string control: it is drawn as one widget per word, measured
-- and positioned by hand. Segments arrive as
-- { sText = "Elara Brightwood", sFont = "cc_bodybold" } and every word of a
-- segment keeps that font; a segment with bNewLine set starts its own line.
-- An sColor (AARRGGBB) tints the segment's words over the font's colour —
-- for values styled like the roll cards' modifiers, and for linked
-- segments on non-default backgrounds: the link hover restores a
-- segment to its sColor when it has one (the theme's "body" otherwise).
-- sFont is drawn as given: callers resolve themed fonts through
-- ChatCardsTheme.font (the hope/fear cards use fixed, unthemed ones).
--
-- The words do NOT reflow by themselves, so the caller has to render again
-- when its width changes (see chatcard_effect.lua's onLayoutSizeChanged).

-- Words of one segment on one line share a widget, so the font spaces them.
-- Between segments the pen advances by a fixed gap: a measured widget reports
-- the width of its glyphs, without trailing spaces.
local RICH_WORD_GAP = 4;
local RICH_WIDGET_NAME = "richword";

-- ===== Links =====
-- A rich-text segment with sLinkClass/sLinkPath (or a whole control given to
-- setControlLink) becomes clickable: hand cursor and a colour shift on hover,
-- Interface.openWindow on click. State is keyed by control; FG's sandbox has
-- no setmetatable (so no weak tables), so every card whose controls register
-- state MUST release it from onClose via releaseControlState, or closed
-- cards (the card cap, /clear) accumulate entries.

-- Colours come from the card theme (ChatCardsTheme.color): the hover tint is
-- "link_hover", and linked rich-text words return to "body" when the pointer
-- leaves — a widget's setColor cannot be reset to "whatever the font had".

local _tRichState = {};
local _tControlLinks = {};

function releaseControlState(...)
	for _, cControl in ipairs({ ... }) do
		_tRichState[cControl] = nil;
		_tControlLinks[cControl] = nil;
	end
end

-- Widgets are named consecutively (sPrefix .. 1, 2, ...) so a re-render can
-- drop the previous pass (there is no "destroy every widget" call).
function clearNamedWidgets(cControl, sPrefix)
	local nIndex = 1;
	while true do
		local wgt = cControl.findWidget(sPrefix .. nIndex);
		if not wgt then
			return;
		end
		wgt.destroy();
		nIndex = nIndex + 1;
	end
end

-- Shrink a text widget's text to nMax pixels with a trailing ellipsis;
-- returns the width actually used and the text shown. Bytes of a partial
-- UTF-8 sequence are dropped together so a cut never splits a character.
function fitTextWidget(wgt, sText, nMax)
	local nW = wgt.getSize() or 0;
	local sShown = sText;
	while (nW > nMax) and (#sText > 1) do
		repeat
			sText = sText:sub(1, -2);
		until (#sText == 0) or (sText:byte(-1) < 0x80) or (sText:byte(-1) >= 0xC0);
		if sText:byte(-1) and (sText:byte(-1) >= 0xC0) then
			sText = sText:sub(1, -2);
		end
		sShown = sText .. "...";
		wgt.setText(sShown);
		nW = wgt.getSize() or 0;
	end
	return nW, sShown;
end

-- The width a card's text control has to fill: its own, or before the first
-- layout the card's, or the width the list will give the card. Starting from
-- the real one matters: a card first made too tall leaves a gap under it.
local FALLBACK_TEXT_WIDTH = 300;
function getCardTextWidth(wCard, cControl, nInset)
	local nWidth = cControl and cControl.getSize() or 0;
	if nWidth > 0 then
		return nWidth;
	end
	nWidth = wCard.getSize() or 0;
	if nWidth <= 0 then
		nWidth = _cList and _cList.getSize() or 0;
	end
	if nWidth > (2 * nInset) then
		return nWidth - (2 * nInset);
	end
	return FALLBACK_TEXT_WIDTH;
end

-- A text's width in a theme font (cControl only lends a place to draw the
-- probe), and the text itself, cut to nMax when given.
local PROBE_WIDGET = "ccprobe";
function measureText(cControl, sText, sFont, nMax)
	if sText == "" then
		return 0, "";
	end
	local wProbe = cControl.addTextWidget({
		name = PROBE_WIDGET, font = ChatCardsTheme.font(sFont), text = sText,
		position = "topleft", x = 0, y = 0,
	});
	if not wProbe then
		return 0, sText;
	end
	local nWidth = wProbe.getSize() or 0;
	if nMax then
		nWidth, sText = fitTextWidget(wProbe, sText, nMax);
	end
	wProbe.destroy();
	return nWidth, sText;
end

function clearRichText(cControl)
	clearNamedWidgets(cControl, RICH_WIDGET_NAME);
end

-- Returns the height used (including the optional nTopPad rendered above
-- the first line), so the caller can size its control. Segments may carry
-- sLinkClass/sLinkPath to make their words clickable — the link events are
-- handled here (see the cc_rich_sentence template), so the caller only
-- marks the segments. nGap on a bNewLine segment leaves that much room above
-- it (paragraphs); bJoin sets a segment right against the one before it
-- (the ";" after a symbol).
function setRichText(cControl, tSegments, nWidth, nLineHeight, nTopPad)
	clearRichText(cControl);

	local tWords = {};
	local nX = 0;
	local nY = nTopPad or 0;
	local nIndex = 0;
	local function newLine()
		nX = 0;
		nY = nY + nLineHeight;
	end
	local function addRun(nSegment, tSegment, sText)
		nIndex = nIndex + 1;
		local wRun = cControl.addTextWidget({
			name = RICH_WIDGET_NAME .. nIndex,
			font = tSegment.sFont or ChatCardsTheme.font("cc_body"),
			text = sText,
			position = "topleft", x = 0, y = 0,
		});
		if wRun and tSegment.sColor then
			wRun.setColor(tSegment.sColor);
		end
		return wRun;
	end
	local function placeRun(nSegment, wRun, nRunWidth)
		-- Widgets are positioned by their centre.
		wRun.setPosition("topleft",
			nX + math.floor(nRunWidth / 2),
			nY + math.floor(nLineHeight / 2));
		table.insert(tWords, {
			nSegment = nSegment,
			sWidget = RICH_WIDGET_NAME .. nIndex,
			x = nX, y = nY,
			w = nRunWidth, h = nLineHeight,
		});
		nX = nX + nRunWidth + RICH_WORD_GAP;
	end

	for nSegment, tSegment in ipairs(tSegments or {}) do
		-- A segment marked bNewLine starts on a line of its own (the action
		-- card's one-result-per-line list).
		if tSegment.bNewLine and (nX > 0) then
			newLine();
			nY = nY + (tSegment.nGap or 0);
		elseif tSegment.bJoin and (nX > 0) then
			nX = nX - RICH_WORD_GAP;
		end
		-- Line breaks inside a segment's text are honoured; segment
		-- boundaries still flow inline.
		local bFirstLine = true;
		for sLine in tostring(tSegment.sText or ""):gmatch("[^\r\n]+") do
			if not bFirstLine and (nX > 0) then
				newLine();
			end
			bFirstLine = false;
			-- The run grows word by word until the next one would overrun.
			local wRun, sRun, nRun = nil, "", 0;
			for sWord in sLine:gmatch("%S+") do
				if not wRun then
					wRun = addRun(nSegment, tSegment, sWord);
					sRun = sWord;
					nRun = wRun and (wRun.getSize() or 0) or 0;
					-- A word wider than the card has nowhere better to go
					-- than the start of a line.
					if (nX > 0) and ((nX + nRun) > nWidth) then
						newLine();
					end
				else
					local sTry = sRun .. " " .. sWord;
					wRun.setText(sTry);
					local nTry = wRun.getSize() or 0;
					if (nX + nTry) > nWidth then
						wRun.setText(sRun);
						placeRun(nSegment, wRun, nRun);
						newLine();
						wRun = addRun(nSegment, tSegment, sWord);
						sRun = sWord;
						nRun = wRun and (wRun.getSize() or 0) or 0;
					else
						sRun, nRun = sTry, nTry;
					end
				end
				if not wRun then
					break;
				end
			end
			if wRun then
				placeRun(nSegment, wRun, nRun);
			end
		end
	end
	-- Kept for the link event handlers (onRichTextClick/Hover); a re-render
	-- replaces it, so any hover tint from the old layout is gone with it.
	_tRichState[cControl] = { tWords = tWords, tSegments = tSegments or {} };
	return nY + nLineHeight, tWords;
end

-- Which segment a control-local point is over, from setRichText's word
-- boxes; nil between words and outside the text.
function getRichTextSegmentAt(tWords, x, y)
	for _, tWord in ipairs(tWords or {}) do
		if (x >= tWord.x) and (x <= (tWord.x + tWord.w))
				and (y >= tWord.y) and (y <= (tWord.y + tWord.h)) then
			return tWord.nSegment;
		end
	end
	return nil;
end

-- The linked segment under a control-local point, or nil.
local function getRichLinkAt(cControl, x, y)
	local tState = _tRichState[cControl];
	if not tState then
		return nil;
	end
	local nSegment = getRichTextSegmentAt(tState.tWords, x, y);
	local tSegment = nSegment and tState.tSegments[nSegment];
	if tSegment and tSegment.sLinkClass and tSegment.sLinkPath then
		return nSegment, tSegment;
	end
	return nil;
end

-- Whether a rich-text control has any linked segment (the template's
-- onClickDown claims the press only then, so linkless sentences stay
-- transparent to clicks).
function hasRichTextLink(cControl)
	local tState = _tRichState[cControl];
	for _, tSegment in ipairs(tState and tState.tSegments or {}) do
		if tSegment.sLinkClass and tSegment.sLinkPath then
			return true;
		end
	end
	return false;
end

-- Event forwarders for controls rendered with setRichText (wired up by the
-- cc_rich_sentence template).
function onRichTextClick(cControl, nButton, x, y)
	if nButton ~= 1 then
		return;
	end
	local _, tSegment = getRichLinkAt(cControl, x, y);
	if not tSegment then
		return;
	end
	Interface.openWindow(tSegment.sLinkClass, tSegment.sLinkPath);
	return true;
end

function onRichTextHover(cControl, x, y)
	local tState = _tRichState[cControl];
	if not tState then
		return;
	end
	local nSegment = getRichLinkAt(cControl, x, y);
	if nSegment == tState.nHoverSegment then
		return;
	end

	local function tintSegment(nTarget, sColor)
		for _, tWord in ipairs(tState.tWords) do
			if tWord.nSegment == nTarget then
				local wWord = cControl.findWidget(tWord.sWidget);
				if wWord then
					wWord.setColor(sColor);
				end
			end
		end
	end
	if tState.nHoverSegment then
		local tPrev = tState.tSegments[tState.nHoverSegment];
		tintSegment(tState.nHoverSegment, (tPrev and tPrev.sColor) or ChatCardsTheme.color("body"));
	end
	if nSegment then
		tintSegment(nSegment, ChatCardsTheme.color("link_hover"));
	end
	tState.nHoverSegment = nSegment;

	if cControl.setHoverCursor then
		cControl.setHoverCursor(nSegment and "hand" or "arrow");
	end
end

-- Whole-control links (the header name on action and speech cards).
-- sNormalToken names the theme colour of the control's font ("name",
-- "title", "body"), restored on hover end and on a theme change.
function setControlLink(cControl, sClass, sPath, sNormalToken)
	if sClass and sPath then
		_tControlLinks[cControl] = { sClass = sClass, sPath = sPath, sNormal = sNormalToken };
	else
		_tControlLinks[cControl] = nil;
	end
end

-- After a theme change: every linked control back to its font's colour
-- (see reapplyTheme). Lives here because _tControlLinks is local to this
-- part of the file.
function refreshControlLinkColors()
	for cControl, tLink in pairs(_tControlLinks) do
		cControl.setColor(ChatCardsTheme.color(tLink.sNormal));
	end
end

function hasControlLink(cControl)
	return _tControlLinks[cControl] ~= nil;
end

function onLinkControlClick(cControl, nButton)
	local tLink = _tControlLinks[cControl];
	if not tLink or (nButton ~= 1) then
		return;
	end
	Interface.openWindow(tLink.sClass, tLink.sPath);
	return true;
end

function onLinkControlHover(cControl, bOver)
	local tLink = _tControlLinks[cControl];
	if not tLink then
		return;
	end
	if cControl.setHoverCursor then
		cControl.setHoverCursor(bOver and "hand" or "arrow");
	end
	-- A title is as gold as the hover colour: it takes the name's.
	local sHover = (tLink.sNormal == "title") and "name" or "link_hover";
	cControl.setColor(ChatCardsTheme.color(bOver and sHover or tLink.sNormal));
end

-- ===== Actor links =====
-- Where a character name can open the sheet behind it. Class comes from the
-- node: charsheet nodes open the character sheet for anyone who can resolve
-- them (the engine only syncs what a client may see); anything else is an
-- NPC record or CT entry, whose stat block stays GM-only.
function resolveActorLink(sActorNode)
	sActorNode = sActorNode or "";
	if (sActorNode == "") or not DB.findNode(sActorNode) then
		return nil;
	end
	if sActorNode:match("^charsheet%.") then
		return "charsheet", sActorNode;
	end
	if Session.IsHost then
		return "npc", sActorNode;
	end
	return nil;
end

-- Attach an actor link to a rich-text segment (in place, returns it back).
function applyActorLink(tSegment, sActorNode)
	tSegment.sLinkClass, tSegment.sLinkPath = resolveActorLink(sActorNode);
	return tSegment;
end

function setActorNameLink(cControl, sActorNode)
	local sClass, sPath = resolveActorLink(sActorNode);
	setControlLink(cControl, sClass, sPath, "name");
end

-- Actor node path for a display name parsed back out of a chat message
-- (the effect card's source and target).
function getActorNodeByName(sName)
	local rActor = findActorBySenderName(sName);
	if not rActor then
		return "";
	end
	return ActorManager.getCreatureNodeName(rActor) or "";
end

-- ===== Portraits =====
-- Cards show, in priority order: character portrait -> token/picture ->
-- GM badge (for the GM) -> "?" fallback.

-- Resolve portrait fields for an actor (used on the rolling client before
-- broadcasting a card OOB; all fields are plain strings).
function getActorPortrait(rActor)
	local t = { sIconAsset = "", sTokenAsset = "" };
	if not rActor then
		return t;
	end
	local nodeActor = ActorManager.getCreatureNode(rActor);
	if not nodeActor then
		return t;
	end
	if ActorManager.isPC(rActor) then
		-- Engine-generated per-identity portrait icons from our own
		-- portrait set (transparent base, full-size mask)
		t.sIconAsset = "portrait_" .. DB.getName(nodeActor) .. "_ccard";
	else
		local sToken = DB.getValue(nodeActor, "picture", "");
		if (sToken or "") == "" then
			sToken = DB.getValue(nodeActor, "token", "");
		end
		if (sToken or "") == "" then
			sToken = DB.getValue(nodeActor, "token3Dflat", "");
		end
		t.sTokenAsset = UtilityManager.resolveDisplayToken(sToken, ActorManager.getDisplayName(rActor)) or "";
	end
	return t;
end

-- Find the actor a chat message came from. msg.sActorNode does not survive
-- network delivery (same as msg.dice), so on the receive side the sender
-- label is matched against the combat tracker first, then the NPC and
-- character records — the strategy ChatIdentityManager.getAssetByName uses.
function findActorBySenderName(sName)
	if (sName or "") == "" then
		return nil;
	end
	for _, nodeCT in pairs(CombatManager.getCombatantNodes()) do
		if DB.getValue(nodeCT, "name", "") == sName then
			return ActorManager.resolveActor(nodeCT);
		end
	end
	for _, sRecordType in ipairs({ "npc", "charsheet" }) do
		local nodeRecord = RecordManager.findRecordByString(sRecordType, "name", sName);
		if nodeRecord then
			return ActorManager.resolveActor(nodeRecord);
		end
	end
	return nil;
end

-- Resolve portrait fields from a received chat message. Resolving from the
-- speaking actor first keeps speech cards on the same priority as roll
-- cards (picture -> token -> "?"); the message's own asset uses the
-- engine's chat order (token first), so it is only a fallback.
function getMessagePortrait(msg)
	local rActor = ActorManager.resolveActor(msg.sActorNode)
		or findActorBySenderName(msg.sender);
	if rActor then
		local tActorPortrait = getActorPortrait(rActor);
		if (tActorPortrait.sIconAsset ~= "") or (tActorPortrait.sTokenAsset ~= "") then
			return tActorPortrait;
		end
	end

	local tAsset = msg.assets and msg.assets[1];
	if type(tAsset) ~= "table" or ((tAsset.name or "") == "") then
		tAsset = ChatIdentityManager.getAssetByName(msg.sender or "");
	end

	local t = { sIconAsset = "", sTokenAsset = "", bGM = false };
	if type(tAsset) == "table" and (tAsset.name or "") ~= "" then
		if tAsset.type == "icon" then
			if tAsset.name == "portrait_gm_token" then
				t.bGM = true;
			else
				-- Identity portrait icons from other sets carry their own
				-- baked-in ring/mask; reroute them to our clean set.
				local sIdentity = tAsset.name:match("^portrait_(.+)_%w+$");
				if sIdentity then
					t.sIconAsset = "portrait_" .. sIdentity .. "_ccard";
				else
					t.sIconAsset = tAsset.name;
				end
			end
		else
			t.sTokenAsset = tAsset.name;
		end
	end
	return t;
end

-- Apply portrait data to a card's icon + token controls (card side; the
-- data table carries stringified OOB fields).
-- Avatar layer size (the frame's square inner area). Portrait icons and
-- badges are authored at 3x this and drawn through a bitmap widget with
-- an explicit size, so FG downsamples a detailed source rather than
-- stretching a 40px one — sharper under UI scaling / high-DPI displays.
local PORTRAIT_SIZE = 40;

function setCardPortrait(cIcon, cToken, cFrame, t)
	local sIcon = t.sIconAsset or "";
	local sToken = t.sTokenAsset or "";

	-- No portrait: the GM badge or the "?" one, themed art over the whole
	-- frame box (44px, flush with the card's top-left corner), shaped by
	-- its own alpha, so it needs no corner cover and a theme can draw it
	-- to share the card's corner. Named by its icon, so a theme change can
	-- swap its art (applyWindow).
	if (sIcon == "") and (sToken == "") and cFrame then
		local sBadge = (t.sIsGM == "1") and "cc_portrait_gm" or "cc_portrait_unknown";
		cToken.setVisible(false);
		cFrame.addBitmapWidget({
			name = sBadge,
			icon = ChatCardsTheme.icon(sBadge),
			position = "topleft",
			x = (PORTRAIT_SIZE + 4) / 2, y = (PORTRAIT_SIZE + 4) / 2,
			w = PORTRAIT_SIZE + 4, h = PORTRAIT_SIZE + 4,
		});
		return;
	end

	-- Corner cover, drawn on the frame control so it sits above both avatar
	-- layers: rounds the avatar's corners for every portrait type (token
	-- controls cannot be masked). The frame is 4px larger than the avatar,
	-- hence the centred placement.
	if cFrame then
		cFrame.addBitmapWidget({
			-- Named so a theme change can swap its art (applyWindow).
			name = ChatCardsTheme.PORTRAIT_COVER_WIDGET,
			icon = ChatCardsTheme.icon("cc_portrait_cover"),
			position = "topleft",
			x = (PORTRAIT_SIZE + 4) / 2, y = (PORTRAIT_SIZE + 4) / 2,
			w = PORTRAIT_SIZE, h = PORTRAIT_SIZE,
		});
	end

	-- Token art is rendered by the engine's token control, which already
	-- scales its (high-resolution) source into the control.
	if sIcon == "" and sToken ~= "" then
		cToken.setPrototype(sToken);
		cToken.setVisible(true);
		return;
	end
	cToken.setVisible(false);

	if sIcon == "" then
		return;
	end
	cIcon.addBitmapWidget({
		icon = sIcon,
		position = "topleft",
		x = PORTRAIT_SIZE / 2, y = PORTRAIT_SIZE / 2,
		w = PORTRAIT_SIZE, h = PORTRAIT_SIZE,
	});
end

--
--	UNTYPED DICE DROPPED ON A COMBATANT
--

-- A tray roll's card drags its total as a "number" (chatcard_action's
-- onResultDrag), tagged with this metadata key so it can be told from any
-- other number drag (the modifier stack's, a sheet field's).
DICE_DRAG_META = "chatcards_dice";

local _fDiceDrop = nil;
local _fPrevNumberDrop = nil;

-- fn(rTarget, nTotal, sLabel): what a tray roll's total means dropped on a
-- CT entry or its token (Mothership: damage). Number fields need no
-- handler: CoreRPG's take a number drop as their value. The adapter owns
-- the meaning, so without one the drop does what it always did.
function setDiceDropHandler(fn)
	if (type(fn) ~= "function") or not CombatDropManager
			or not CombatDropManager.setDragTypeDropCallback then
		return;
	end
	if not _fDiceDrop then
		if CombatDropManager.getDragTypeDropCallback then
			_fPrevNumberDrop = CombatDropManager.getDragTypeDropCallback("number");
		end
		CombatDropManager.setDragTypeDropCallback("number", onCombatantNumberDrop);
	end
	_fDiceDrop = fn;
end

function isDiceDrag(draginfo)
	return draginfo.getMetaData and (draginfo.getMetaData(DICE_DRAG_META) == "1") or false;
end

-- CombatDropManager's per-drag-type seam. Any other number drag goes on
-- to where handleAnyDrop would have sent it without this callback: a
-- previous "number" callback, else the action drop.
function onCombatantNumberDrop(tCustom)
	local draginfo = tCustom.draginfo;
	if _fDiceDrop and isDiceDrag(draginfo) then
		local rTarget = ActorManager.resolveActor(tCustom.sTargetPath);
		if rTarget then
			_fDiceDrop(rTarget, draginfo.getNumberData() or 0, draginfo.getDescription() or "");
			return true;
		end
		return false;
	end
	if _fPrevNumberDrop then
		return _fPrevNumberDrop(tCustom);
	end
	local _, bReturn = CombatDropManager.handleActionDropEvent(draginfo, tCustom.sTargetPath);
	return bReturn;
end

--
--	WHAT PLAYERS MAY SEE
--

-- What a card holds back from the players reaches the GM's copy through a
-- private update, sent ahead of the card (addCard drains it).
function revealToGM(tCard, tGMOnly)
	if next(tGMOnly) == nil then
		return;
	end
	tCard.sCardId = tCard.sCardId or nextCardId();
	sendCardFieldsUpdate(tCard.sCardId, tGMOnly, true);
end

-- Moves the named fields of a card out of the players' reach.
function hideResult(tCard, tGMOnly, ...)
	for _, sField in ipairs({ ... }) do
		if (tCard[sField] or "") ~= "" then
			tGMOnly[sField] = tCard[sField];
			tCard[sField] = "";
		end
	end
end
