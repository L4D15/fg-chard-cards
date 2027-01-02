--
-- ChatCards: CoreRPG-level hooks, active on every ruleset the extension
-- loads on. Cards for everything CoreRPG itself resolves — generic rolls,
-- table rolls, the default power use — plus the effect-origin plumbing whose
-- hook points live in CoreRPG's EffectManager. A system's adapter script
-- (chatcards_5e.lua) layers its own resolve hooks on top and claims the roll
-- types it cards itself via registerDedicatedRollTypes.
--

local _fResolveAction = nil;
local _fDefaultPowerUse = nil;
local _fEffectRollEncode = nil;
local _fEffectRollDecode = nil;
local _fEffectAddNotify = nil;

-- Roll types the active system adapter cards through a dedicated hook, so
-- the resolveAction wrap must not card them again. "table" is claimed here:
-- the capture below cards table rolls with their drawn results. Types that
-- roll no dice produce no generic card either way.
local _tDedicatedTypes = { table = true };

function registerDedicatedRollTypes(tTypes)
	for _, sType in ipairs(tTypes or {}) do
		_tDedicatedTypes[sType] = true;
	end
end

-- Rolls without dice get no card, but a system can resolve one into a fixed
-- result worth showing (Call of Cthulhu's extreme damage is the weapon's
-- maximum): the types whose diceless rolls are carded too.
local _tDicelessTypes = {};

function registerDicelessRollTypes(tTypes)
	for _, sType in ipairs(tTypes or {}) do
		_tDicelessTypes[sType] = true;
	end
end

-- Die glyph accents beyond the engine's advantage/disadvantage prefixes,
-- keyed by a one-letter type prefix in a card's encoded dice string and
-- holding the glyph tint in AARRGGBB (Daggerheart marks its hope/fear dice
-- "hd12"/"fd12"). Consulted by the action card's getDieColor.
local _tDieStyles = {};

function registerDieStyles(tStyles)
	for sPrefix, sColor in pairs(tStyles or {}) do
		_tDieStyles[sPrefix] = sColor;
	end
end

function getDieStyle(sPrefix)
	return _tDieStyles[sPrefix];
end

-- Windowclass the power card's title link opens — the system's power record
-- class ("power" on 5E), which CoreRPG does not define. Empty (no adapter
-- set one) leaves the title as plain text.
local _sPowerRecordClass = "";

function setPowerRecordClass(sClass)
	_sPowerRecordClass = sClass or "";
end

function getPowerRecordClass()
	return _sPowerRecordClass;
end

-- Power-card action rows: how one action node splits into the card's rows.
-- The default is one row per action, labelled by its type; a system whose
-- sheet buttons carry more information registers a builder (5E splits a
-- compound cast into Attack and Save rows; Daggerheart reads the action
-- node's own subroll/resource fields). A builder returns a list of
-- { sSubRoll, sLabel } — sSubRoll rides into the PowerActionManagerCore
-- handlers — or nil to fall back to the default. A row may also carry
-- sGroup (a key of the registered row groups, below) and bFooter (kept
-- after the groups, like PF2's Apply All Actions).
local _fPowerRowBuilder = nil;

-- Power-card row groups: rows that only apply on some result of a roll on
-- the same card (PF2's degrees of success). The adapter registers its
-- categories as tGroups[sKey] = { sLabel, sStyle, nOrder, tMatch }: sStyle
-- tints the header (positive / negative / neutral), nOrder sorts the
-- sections, and tMatch is the set of outcome categories the group applies
-- on (a single degree matches itself; a range like "Success or better"
-- lists several). Roll builders report the category each target got with
-- their result entry (ChatCardsManager.sendActionResult's tOutcome); the
-- card then marks the matching sections and folds the rest.
local _tPowerRowGroups = {};

function setPowerRowGroups(tGroups)
	_tPowerRowGroups = tGroups or {};
end

function getPowerRowGroup(sGroup)
	return _tPowerRowGroups[sGroup or ""];
end

function setPowerRowBuilder(fn)
	_fPowerRowBuilder = fn;
end

function getPowerActionRows(nodeAction, sType)
	if _fPowerRowBuilder then
		local tRows = _fPowerRowBuilder(nodeAction, sType);
		if tRows then
			return tRows;
		end
	end
	if sType ~= "" then
		return { { sLabel = StringManager.capitalize(sType) } };
	end
	return {};
end

-- Power-card row mechanics: the icon, text and tooltip a row shows and the
-- roll its button makes. CoreRPG's PowerActionManagerCore by default (5E,
-- Daggerheart); a system with its own action plumbing (PFRPG2's
-- SpellManager) registers a table of the same four functions, each taking
-- (nodeAction, tData) — perform takes (draginfo, nodeAction, tData). A
-- missing function falls back to the default.
local _tPowerActionHandler = nil;

function setPowerActionHandler(t)
	_tPowerActionHandler = t;
end

local function getHandler(sName)
	if _tPowerActionHandler and _tPowerActionHandler[sName] then
		return _tPowerActionHandler[sName];
	end
	return nil;
end

function getPowerActionIcon(nodeAction, tData)
	local fn = getHandler("getIcon");
	if fn then
		return fn(nodeAction, tData);
	end
	return PowerActionManagerCore.getActionButtonIcons(nodeAction, tData);
end

function getPowerActionText(nodeAction, tData)
	local fn = getHandler("getText");
	if fn then
		return fn(nodeAction, tData);
	end
	return PowerActionManagerCore.getActionText(nodeAction, tData);
end

function getPowerActionTooltip(nodeAction, tData)
	local fn = getHandler("getTooltip");
	if fn then
		return fn(nodeAction, tData);
	end
	return PowerActionManagerCore.getActionTooltip(nodeAction, tData);
end

function performPowerAction(draginfo, nodeAction, tData)
	local fn = getHandler("perform");
	if fn then
		return fn(draginfo, nodeAction, tData);
	end
	return PowerActionManagerCore.performAction(draginfo, nodeAction, tData);
end

function onInit()
	-- Single hook point for every roll type without a dedicated card hook
	-- (basic tray dice, init, and everything an adapter did not claim):
	-- runs on the rolling client only.
	_fResolveAction = ActionsManager.resolveAction;
	ActionsManager.resolveAction = onResolveAction;

	-- Table rolls: the drawn rows the ruleset prints as follow-up chat
	-- lines move into the roll card instead (see onTableRoll).
	if TableManager and TableManager.onTableRoll then
		ActionsManager.registerResultHandler("table", onTableRoll);
	end

	-- Power-use card. The "use" button funnels through
	-- PowerManagerCore.usePower(node), which runs the ruleset's registered
	-- fnUsePower handler when there is one — real mechanics that must keep
	-- running — and falls back to performDefaultPowerUse: the power name as
	-- a text message. Only that default output is replaced by the card
	-- (see onDefaultPowerUse), so rulesets with their own use handler are
	-- untouched unless they call into the default themselves.
	if PowerManagerCore and PowerManagerCore.performDefaultPowerUse then
		_fDefaultPowerUse = PowerManagerCore.performDefaultPowerUse;
		PowerManagerCore.performDefaultPowerUse = onDefaultPowerUse;
	end

	-- Effect origin. The roll <-> effect copies use CoreRPG's official hook
	-- points, chained in case another extension registered them first. The
	-- stamp itself (rAction.sChatCardsPower, set where the power node is
	-- still in hand) is the system adapter's job — without an adapter these
	-- carry nil and the notice path stays stock.
	if EffectManager and EffectManager.setCustomOnEffectRollEncode
			and GameManager and GameManager.getFunction then
		_fEffectRollEncode = GameManager.getFunction("onEffectRollEncode");
		EffectManager.setCustomOnEffectRollEncode(onEffectRollEncode);
		_fEffectRollDecode = GameManager.getFunction("onEffectRollDecode");
		EffectManager.setCustomOnEffectRollDecode(onEffectRollDecode);

		_fEffectAddNotify = EffectManager.onEffectAddNotify;
		EffectManager.onEffectAddNotify = onEffectAddNotify;
	end
end

-- Generic roll cards: what the card says beyond the dice. A system adapter
-- that cards its rolls through this generic path (rather than dedicated
-- hooks) registers a builder that reads the roll AND the chat messages its
-- result handler sent — systems that print the outcome only into the
-- message text (Mothership's "[CHECK vs 37] Strength [FAILURE]\n[+1
-- STRESS]") have nowhere else to read it from. fn(rSource, rTarget, rRoll,
-- tMessages) returns sendRollCard's tExtra, nil for the default card, or
-- false for no card.
local _fRollCardBuilder = nil;

function setRollCardBuilder(fn)
	_fRollCardBuilder = fn;
end

-- Messages sent while a roll resolves, recorded (not consumed) so the card
-- can read them and supersede them in chat. A stack: a handler may resolve
-- another roll synchronously (table cascades do).
local _tResolveFrames = {};
local _fResolveDeliver = nil;
local _fResolveAdd = nil;

local function recordResolveMessage(msg)
	local tFrame = _tResolveFrames[#_tResolveFrames];
	if tFrame and (type(msg) == "table") then
		table.insert(tFrame, msg);
	end
end

-- A frame marked bSwallow records its messages without sending them: the
-- card already says what they would (see onResolveAction).
local function isSwallowing()
	local tFrame = _tResolveFrames[#_tResolveFrames];
	return tFrame and tFrame.bSwallow;
end

-- A ruleset that applies damage while it resolves the roll (Mothership, when
-- the host rolls) says what landed before the roll has its card. The
-- messages fn picks wait, and go out after the card.
local _fLateMessageTest = nil;
function setLateMessageTest(fn)
	_fLateMessageTest = fn;
end

local function holdLateMessage(sFunction, msg, ...)
	local tFrame = _tResolveFrames[#_tResolveFrames];
	if not tFrame or not _fLateMessageTest or not _fLateMessageTest(msg) then
		return false;
	end
	tFrame.tLate = tFrame.tLate or {};
	table.insert(tFrame.tLate, { sFunction = sFunction, nArgs = select("#", ...), msg = msg, ... });
	return true;
end

-- The same for a player's roll, where the host does the applying: the OOB
-- request the ruleset sends while resolving would reach it before the roll's
-- card, and its report would come back first. Requests of these types wait
-- for the card too.
local _tLateOOBTypes = {};
function registerLateOOBTypes(tTypes)
	for _, sType in ipairs(tTypes or {}) do
		_tLateOOBTypes[sType] = true;
	end
end

local _fResolveOOB = nil;
function onResolveOOB(msg, ...)
	local tFrame = _tResolveFrames[#_tResolveFrames];
	if tFrame and (type(msg) == "table") and _tLateOOBTypes[msg.type or ""] then
		tFrame.tLate = tFrame.tLate or {};
		table.insert(tFrame.tLate, { sFunction = "deliverOOBMessage", nArgs = select("#", ...), msg = msg, ... });
		return true;
	end
	return _fResolveOOB(msg, ...);
end

local function releaseLateMessages(tFrame)
	for _, t in ipairs(tFrame.tLate or {}) do
		Comm[t.sFunction](t.msg, unpack(t, 1, t.nArgs));
	end
	tFrame.tLate = nil;
end

function onResolveDeliver(msg, ...)
	if holdLateMessage("deliverChatMessage", msg, ...) then
		return;
	end
	recordResolveMessage(msg);
	if isSwallowing() then
		return;
	end
	return _fResolveDeliver(msg, ...);
end

function onResolveAdd(msg, ...)
	if holdLateMessage("addChatMessage", msg, ...) then
		return;
	end
	recordResolveMessage(msg);
	if isSwallowing() then
		return;
	end
	return _fResolveAdd(msg, ...);
end

-- Runs the original resolve with the recorder in place and returns what it
-- recorded. The table capture (onTableRoll) installs its own interceptors
-- INSIDE this one and restores them to the recorder, so the two nest.
local function resolveRecording(rSource, rTarget, rRoll, bSwallow)
	local tFrame = { bSwallow = bSwallow };
	table.insert(_tResolveFrames, tFrame);
	if #_tResolveFrames == 1 then
		_fResolveDeliver = Comm.deliverChatMessage;
		Comm.deliverChatMessage = onResolveDeliver;
		_fResolveAdd = Comm.addChatMessage;
		Comm.addChatMessage = onResolveAdd;
		_fResolveOOB = Comm.deliverOOBMessage;
		Comm.deliverOOBMessage = onResolveOOB;
	end
	local bOK, vError = pcall(_fResolveAction, rSource, rTarget, rRoll);
	table.remove(_tResolveFrames);
	if #_tResolveFrames == 0 then
		Comm.deliverChatMessage = _fResolveDeliver;
		Comm.addChatMessage = _fResolveAdd;
		Comm.deliverOOBMessage = _fResolveOOB;
	end
	-- The ruleset's own errors surface as they would without the wrap,
	-- once the Comm functions are restored.
	if not bOK then
		releaseLateMessages(tFrame);
		error(vError, 0);
	end
	return tFrame;
end

function onResolveAction(rSource, rTarget, rRoll)
	-- Effects apply through a diceless roll. Without a target nothing is
	-- applied: the ruleset posts the effect for dragging onto a token
	-- ("[EFFECT] AC: 3 [UNITS HR]"). From a power card row that raw line
	-- is dropped (the row itself drags the same effect) and the row says
	-- it went nowhere.
	local bEffect = (rRoll.sType == "effect");
	local bUntargetedRow = bEffect and not rTarget and (ChatCardsManager.getRollMark(rRoll) ~= nil);
	-- Read before resolving: 5E turns a death save into a "save" on the way,
	-- a type whose own hook it never went through.
	local sRollType = rRoll.sType or "";
	local tMessages = resolveRecording(rSource, rTarget, rRoll, bUntargetedRow);

	-- A power card's Effect row reports from the resolution, which covers
	-- the click (resolves immediately) and a drag (resolves on drop — or
	-- never, if cancelled). "set": applying to several targets resolves
	-- once per target. Textless: an applied effect shows just the mark.
	if bUntargetedRow then
		ChatCardsManager.sendActionResult(rRoll, "set", "No target", "negative");
	elseif bEffect then
		ChatCardsManager.sendActionResult(rRoll, "set", "", "positive");
	end

	sendResolvedCard(rSource, rTarget, rRoll, sRollType, tMessages);
	releaseLateMessages(tMessages);
end

function sendResolvedCard(rSource, rTarget, rRoll, sRollType, tMessages)
	if _tDedicatedTypes[sRollType] then
		return;
	end
	if (#(rRoll.aDice or {}) == 0) and not _tDicelessTypes[sRollType] then
		return;
	end
	-- A result dragged off a card and dropped on a token resolves again
	-- (that is what applies it), but it was carded when it was rolled.
	if rRoll.sChatCardsRedrop then
		return;
	end
	local tExtra = nil;
	if _fRollCardBuilder then
		local bOK, vResult = pcall(_fRollCardBuilder, rSource, rTarget, rRoll, tMessages);
		if bOK then
			-- false: this resolution has no card of its own (one roll
			-- against several targets resolves once per target).
			if vResult == false then
				return;
			end
			tExtra = vResult;
		else
			Debug.console("ChatCardsCore roll card builder: ", vResult);
		end
	end
	tExtra = tExtra or {};
	-- The roll's own messages carry no tag receivers could drop them by
	-- when the roll has no bracketed description (a tray roll with the
	-- modifier stack applied reads just "+25"): the card names them, and
	-- receivers drop them as it arrives (see supersedeNotices).
	tExtra.tSupersedes = {};
	for _, msg in ipairs(tMessages) do
		table.insert(tExtra.tSupersedes, msg.text or "");
	end
	ChatCardsManager.sendRollCard(rSource, rRoll, tExtra);
	-- Cards the builder wants after the roll's own (Mothership's stress
	-- card for a change the ruleset already made), so they read in order.
	if type(tExtra.fAfterCard) == "function" then
		local bOK, vError = pcall(tExtra.fAfterCard);
		if not bOK then
			Debug.console("ChatCardsCore roll card follow-up: ", vError);
		end
	end
end

--
--	POWER-USE CARDS
--

-- The default power use is just the power name as a text message; the card
-- replaces it. It carries no tag a receiving client could suppress the
-- message by, so when a card is sent the original is skipped — its message
-- would show as a duplicate notice. If the card cannot be built the
-- original runs unchanged.
function onDefaultPowerUse(node)
	local rActor = ActorManager.resolveActor(PowerManagerCore.getPowerActorNode(node));
	-- Mirror the default output's reach: NPC power use stays GM-only.
	local bSecret = not (rActor and ActorManager.isPC(rActor));
	if sendPowerCard(rActor, node, bSecret) then
		return;
	end
	_fDefaultPowerUse(node);
end

-- Broadcast a power card: who (actor + player, as on the roll cards), the
-- power's name and its description text. Also the seam a system adapter
-- cards its own power announcements through (5E's full casts, Daggerheart's
-- sheet button). sPowerClass names the windowclass the card's title link
-- opens when the sender knows a better one than the adapter default
-- (Daggerheart's sheet rows open a different class per node kind).
-- How a system shows a power's stored name on the card (PFRPG2's NPC spells
-- are stored in lower case).
local _fPowerNameFormatter = nil;
function setPowerNameFormatter(fn)
	_fPowerNameFormatter = fn;
end

function sendPowerCard(rActor, nodePower, bSecret, sPowerClass, sTitleSuffix, sUser)
	if not nodePower then
		return false;
	end
	local sPowerName = StringManager.trim(DB.getValue(nodePower, "name", ""));
	if sPowerName == "" then
		return false;
	end
	if _fPowerNameFormatter then
		sPowerName = _fPowerNameFormatter(sPowerName, nodePower) or sPowerName;
	end
	-- What the use cost, when the system says (PFRPG2's "1 Focus Point").
	if (sTitleSuffix or "") ~= "" then
		sPowerName = sPowerName .. " (" .. sTitleSuffix .. ")";
	end

	local tPortrait = ChatCardsManager.getActorPortrait(rActor);
	ChatCardsManager.sendCardOOB({
		sCardType = "power",
		-- Filed under this id on every client, so the action rows' results
		-- can address the card after the fact.
		sCardId = ChatCardsManager.nextCardId(),
		-- The rows' own rolls must keep the card's reach: a GM-only card's
		-- results stay GM-only.
		sSecret = bSecret and "1" or "",
		sName = ChatCardsManager.getActorName(rActor, nil),
		sActorNode = rActor and ActorManager.getCreatureNodeName(rActor) or "",
		-- The header's player line, as on the roll cards: the card is sent
		-- by the acting client.
		-- sUser names the player when the host sends the card for them.
		sSub = sUser or (Session.IsHost and "Gamemaster" or (Session.UserName or "")),
		sPower = sPowerName,
		sDesc = getPowerDescription(nodePower),
		-- For the card's action rows. A path, not data: each receiving
		-- client resolves it itself, so the rows only appear where the
		-- node is readable AND owned (the caster's client, the GM).
		sPowerNode = DB.getPath(nodePower),
		sPowerClass = sPowerClass or "",
		sIconAsset = tPortrait.sIconAsset,
		sTokenAsset = tPortrait.sTokenAsset,
		sIsGM = (not rActor and Session.IsHost) and "1" or "",
	}, bSecret or false);
	return true;
end

-- Description text for the card. PC powers and library spells carry a
-- formattedtext "description" (an XML string when read through getValue);
-- NPC spells a plain "desc"; Daggerheart features a formattedtext "text".
-- Formatting is flattened: paragraph breaks become line breaks and the
-- remaining markup is stripped.
local _fPowerDescriptionBuilder = nil;

-- A system whose power records keep their text elsewhere (PFRPG2 spells:
-- "effects", "heightened" and stat fields) composes it itself; the result
-- goes through the same flattening.
function setPowerDescriptionBuilder(fn)
	_fPowerDescriptionBuilder = fn;
end

-- Bold survives as **bold**, which the power card draws
-- (chatcard_power.lua getDescriptionSegments).
function flattenFormattedText(s)
	s = (s or ""):gsub("</[ph]>", "\r"):gsub("<br%s*/?>", "\r"):gsub("</?li>", "\r");
	s = s:gsub("<b>(%s*)([^<]-)(%s*)</b>", function(sBefore, sText, sAfter)
		return sBefore .. ((sText ~= "") and ("**" .. sText .. "**") or "") .. sAfter;
	end);
	s = s:gsub("<[^>]->", "");
	s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", "\"");
	s = s:gsub("&#(%d+);", function(sCode)
		return ChatCardsManager.encodeUTF8(tonumber(sCode));
	end);
	s = s:gsub("&amp;", "&");
	s = s:gsub("\r%s*\r+", "\r");
	return StringManager.trim(s);
end

function getPowerDescription(nodePower)
	if _fPowerDescriptionBuilder then
		local sBuilt = _fPowerDescriptionBuilder(nodePower);
		if sBuilt then
			return flattenFormattedText(sBuilt);
		end
	end
	local s = DB.getValue(nodePower, "description", "");
	if s == "" then
		s = DB.getValue(nodePower, "desc", "");
	end
	if s == "" then
		s = DB.getValue(nodePower, "text", "");
	end
	return flattenFormattedText(s);
end

--
--	EFFECT ORIGIN
--

function onEffectRollEncode(rRoll, rAction)
	if _fEffectRollEncode then
		_fEffectRollEncode(rRoll, rAction);
	end
	rRoll.sChatCardsPower = rAction.sChatCardsPower;
end

function onEffectRollDecode(rRoll, rEffect)
	if _fEffectRollDecode then
		_fEffectRollDecode(rRoll, rEffect);
	end
	rEffect.sChatCardsPower = rRoll.sChatCardsPower;
end

-- Runs on the host for every applied effect. When the effect opens straight
-- with a rules tag ("AC: 3") and its originating power is known, the notice
-- gets a "[from Mage Armor]" line, which the card parser prefers as the
-- effect's name. Named effects and effects from outside a power (typed or
-- dragged onto the CT) keep the stock notice, built by the original.
--
-- The tagged branch reproduces CoreRPG's message construction and delivery
-- (manager_effect.lua onEffectAddNotify, checked against CoreRPG 2025-06):
-- there is no seam to add a line to the message the original builds, since it
-- delivers the message itself.
function onEffectAddNotify(rActor, nodeEffect, rEffect)
	local sPower = StringManager.trim(rEffect.sChatCardsPower or "");
	if (sPower == "") or ChatCardsManager.hasEffectName(rEffect.sName or "") then
		return _fEffectAddNotify(rActor, nodeEffect, rEffect);
	end
	if rEffect.bSkipAnnounce then
		return;
	end

	local msg = { font = "msgfont", icon = "action_effect" };
	msg.text = string.format("%s ['%s']\r-> [to %s]",
		Interface.getString("effect_label"), rEffect.sName, ActorManager.getDisplayName(rActor));
	if (rEffect.sSource or "") ~= "" then
		msg.text = msg.text .. string.format("\r[by %s]", ActorManager.getDisplayName(DB.findNode(rEffect.sSource)));
	end
	msg.text = msg.text .. string.format("\r[from %s]", sPower);

	if (rEffect.nGMOnly or 0) == 1 then
		msg.secret = true;
		Comm.addChatMessage(msg);
	elseif CombatManager.isCTHidden(ActorManager.getCTNode(rActor)) then
		if (rEffect.sUser or "") == "" then
			msg.secret = true;
			Comm.addChatMessage(msg);
		else
			Comm.addChatMessage(msg);
			Comm.deliverChatMessage(msg, rEffect.sUser);
		end
	else
		Comm.deliverChatMessage(msg);
	end
end

--
--	TABLE ROLLS
--

-- A table roll's card should carry what the roll actually produced.
-- CoreRPG's TableManager.onTableRoll both computes the drawn rows AND
-- outputs them itself — as follow-up chat messages (chat output) or as a
-- record link on the roll message (story/parcel/encounter outputs) — with no
-- seam between the two. So the Comm delivery calls are intercepted for the
-- duration of the original handler: the follow-up result lines are captured
-- into the card and dropped from chat, while the roll message passes through
-- (receiving clients already skip its "[TABLE]" text) after donating any
-- record link it carries.
--
-- Cascading table links resolve synchronously inside the parent's handler
-- (CoreRPG disables dice rolling around them), so rolls nest: each roll
-- captures into its own frame on the stack, and a parent's card is flushed
-- right before its first sub-roll so cards keep the rolling order.

local MAX_TABLE_RESULTS = 10;
local _tTableFrames = {};
local _fCommDeliver = nil;
local _fCommAdd = nil;

function onTableRoll(rSource, rTarget, rRoll)
	for _, tParent in ipairs(_tTableFrames) do
		flushTableCard(tParent);
	end

	local tFrame = { rRoll = rRoll, rSource = rSource, tResults = {} };
	table.insert(_tTableFrames, tFrame);
	if #_tTableFrames == 1 then
		_fCommDeliver = Comm.deliverChatMessage;
		Comm.deliverChatMessage = onTableMessageDeliver;
		_fCommAdd = Comm.addChatMessage;
		Comm.addChatMessage = onTableMessageAdd;
	end

	local bOK, vError = pcall(TableManager.onTableRoll, rSource, rTarget, rRoll);

	table.remove(_tTableFrames);
	if #_tTableFrames == 0 then
		Comm.deliverChatMessage = _fCommDeliver;
		Comm.addChatMessage = _fCommAdd;
	end
	if not bOK then
		Debug.console("ChatCardsCore.onTableRoll: ", vError);
	end
	flushTableCard(tFrame);
end

-- Comm stand-ins while a table roll resolves; anything not recognized as
-- table output passes through untouched.
function onTableMessageDeliver(msg, ...)
	if not captureTableMessage(msg) then
		return _fCommDeliver(msg, ...);
	end
end

function onTableMessageAdd(msg, ...)
	if not captureTableMessage(msg) then
		return _fCommAdd(msg, ...);
	end
end

-- Sort one delivery into the current roll's frame. The roll message itself
-- is recognized by its dice (or its text, which opens with the roll desc on
-- the error paths): it stays in chat, but its shortcuts — the record a
-- story/parcel/encounter output created — become the card's result. The
-- follow-up systemfont result lines become results too, and are consumed.
-- Returns true when the message should not reach chat.
function captureTableMessage(msg)
	local tFrame = _tTableFrames[#_tTableFrames];
	if not tFrame or (type(msg) ~= "table") then
		return false;
	end
	if (#(msg.dice or {}) > 0)
			or StringManager.startsWith(msg.text or "", tFrame.rRoll.sDesc or "") then
		for _, tShortcut in ipairs(msg.shortcuts or {}) do
			-- "[RESULT] Camp Events" -> "Camp Events"
			local sText = tShortcut.description or "";
			local sTag = "[" .. Interface.getString("table_result_tag") .. "] ";
			if StringManager.startsWith(sText, sTag) then
				sText = sText:sub(#sTag + 1);
			end
			addTableResult(tFrame, sText, tShortcut);
		end
		return false;
	end
	addTableResult(tFrame, msg.text or "", (msg.shortcuts or {})[1]);
	return true;
end

function addTableResult(tFrame, sText, tShortcut)
	sText = StringManager.trim(sText or "");
	if (sText == "") and tShortcut then
		sText = StringManager.trim(tShortcut.description or "");
	end
	if (sText == "") or (#tFrame.tResults >= MAX_TABLE_RESULTS) then
		return;
	end
	table.insert(tFrame.tResults, {
		sText = sText,
		sClass = tShortcut and tShortcut.class or "",
		sRecord = tShortcut and tShortcut.recordname or "",
	});
end

-- Send the frame's card, once: a roll card whose extras carry the drawn
-- results. Called after the original resolves — or, for a parent table,
-- right before its first sub-roll's own card (its output is complete by
-- then: results go out before the cascade starts).
function flushTableCard(tFrame)
	if tFrame.bFlushed then
		return;
	end
	tFrame.bFlushed = true;
	ChatCardsManager.sendRollCard(tFrame.rSource, tFrame.rRoll,
		{ tResults = tFrame.tResults });
end
