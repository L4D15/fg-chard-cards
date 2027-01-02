--
-- ChatCards: 5E adapter.
-- Captures structured attack/damage/save/check data at resolution time
-- (before it is flattened into chat text) and broadcasts it to every client
-- as a card. Everything here touches 5E's own action managers, so the whole
-- script gates itself on the ruleset; the system-agnostic hooks live in
-- ChatCardsCore, and an adapter for another system would mirror this file.
--

local _fAttackResolve = nil;
local _fSaveResolve = nil;
local _fQueueEntryToAction = nil;
local _fPowerPerformAction = nil;

function onInit()
	-- Adapter gate: without it the hooks below would grab same-named but
	-- incompatible globals on other systems (PFRPG2 and SavageWorlds both
	-- define their own ActionAttack, with different signatures).
	if not ChatCardsManager.isRuleset("5E") then
		return;
	end

	-- Roll types the hooks below card themselves, so the core resolveAction
	-- wrap must not card them again ("table" is claimed by ChatCardsCore's
	-- own capture).
	ChatCardsCore.registerDedicatedRollTypes({
		"attack", "damage", "heal", "save", "check", "skill",
	});
	-- The power card's title links to 5E's power record class.
	ChatCardsCore.setPowerRecordClass("power");
	-- Power-card rows: a cast action is compound (the sheet's full Actions
	-- view splits it the same way), so it contributes an Attack and/or a
	-- Save row rather than a full-cast button — the card itself is the
	-- cast announcement, and rows whose sub-roll the action does not
	-- define are dropped by the card. Other types keep the default row.
	ChatCardsCore.setPowerRowBuilder(function(_, sType)
		if sType == "cast" then
			return {
				{ sSubRoll = "atk", sLabel = "Attack" },
				{ sSubRoll = "save", sLabel = "Save" },
			};
		end
		-- Current 5E data keeps the attack and the save as actions of
		-- their own (the cast only announces).
		if sType == "attack" then
			return { { sLabel = "Attack" } };
		elseif sType == "powersave" then
			return { { sLabel = "Save" } };
		end
	end);

	-- 5E's message vocabulary, for the manager's chat classification: roll
	-- texts to skip beyond the common d20 set, apply labels whose outcome a
	-- card already reports, and apply labels that become banners.
	ChatCardsManager.registerRollTags({
		"DEATH", "CAST", "CONCENTRATION", "RECHARGE", "RECOVERY", "POWERSAVE",
	});
	ChatCardsManager.registerRedundantApplies({ "Concentration", "System Shock" });
	ChatCardsManager.registerApplyBanners({
		Damage = { sVerb = "takes", sUnit = "damage", fFormat = formatApplied },
		Heal = { sVerb = "recovers", sUnit = "hit points", fFormat = formatApplied },
		["Temporary hit points"] = { sVerb = "gains", sUnit = "temporary hit points", fFormat = formatApplied },
		["Fast healing"] = { sVerb = "recovers", sUnit = "hit points", fFormat = formatApplied },
		Regeneration = { sVerb = "recovers", sUnit = "hit points", fFormat = formatApplied },
		Recovery = { sVerb = "recovers", sUnit = "hit points", fFormat = formatApplied },
	});

	if ActionAttack and ActionAttack.onAttackResolve then
		_fAttackResolve = ActionAttack.onAttackResolve;
		ActionAttack.onAttackResolve = onAttackResolve;
	end
	if ActionSave and ActionSave.onSaveResolve then
		_fSaveResolve = ActionSave.onSaveResolve;
		ActionSave.onSaveResolve = onSaveResolve;
	end
	-- Checks and skills share one result handler, re-registered like damage.
	if ActionCheck and ActionCheck.onRoll then
		ActionsManager.registerResultHandler("check", onCheckRoll);
		ActionsManager.registerResultHandler("skill", onCheckRoll);
	end
	if ActionDamageD20 and ActionDamageD20.onRoll then
		-- The original handler reference was captured at ruleset init;
		-- re-registering replaces it with our wrapper.
		ActionsManager.registerResultHandler("damage", onDamageRoll);
		-- Healing shares the damage handler in the ruleset.
		ActionsManager.registerResultHandler("heal", onHealRoll);
	end

	-- Effect origin and cast cards. Every power use (PC, NPC, record sheet)
	-- funnels through PowerManager.performAction, the only point that still
	-- holds the power node an effect action belongs to: the power's name is
	-- stamped onto effect actions there (rAction.sChatCardsPower — carried
	-- to the host by ChatCardsCore's encode/decode chain), and a full cast
	-- announces itself as a power card.
	if PowerManager and PowerManager.performAction then
		_fPowerPerformAction = PowerManager.performAction;
		PowerManager.performAction = onPowerPerformAction;
	end
	-- Since the 2026-12 power rework a power used from the sheet (the use
	-- button, or a row with an auto key) no longer calls performAction: it
	-- builds an action queue (ActionsPerformManager.performActionQueue)
	-- whose entries become actions here, power node still in hand. Called
	-- qualified from PowerManager.onActionGetRoll, so a wrap is seen.
	if PowerManager and PowerManager.onActionGetRollQueueEntryToAction then
		_fQueueEntryToAction = PowerManager.onActionGetRollQueueEntryToAction;
		PowerManager.onActionGetRollQueueEntryToAction = onQueueEntryToAction;
	end

	-- This ruleset's card tags. The manager knows nothing about them; other
	-- systems (or plugin extensions) register their own the same way.
	ChatCardsManager.registerTagProvider("attack", getAttackTags);
	ChatCardsManager.registerTagProvider("damage", getDamageTags);
	ChatCardsManager.registerTagProvider("heal", getHealTags);
	-- Saves, checks and skills roll with advantage too
	ChatCardsManager.registerTagProvider("roll", getAdvantageTags);
	-- Effects in plain words on the effect cards and the power card rows.
	ChatCardsManager.setEffectDescriber(describeEffect);
	ChatCardsCore.setPowerActionHandler({ getText = getRowText });
	ChatCardsCore.setRollCardBuilder(buildRollCard);
end

--
--	POWER USE
--

-- Effect actions carry their power's name to the effect notice.
-- The square brackets would collide with the notice's own [from ...] markers.
local function stampEffectPower(rAction, nodePower)
	if rAction and (rAction.type == "effect") and nodePower then
		local sPowerName = StringManager.trim(DB.getValue(nodePower, "name", "")):gsub("[%[%]]", "");
		if sPowerName ~= "" then
			rAction.sChatCardsPower = sPowerName;
		end
	end
end

-- A full cast (subtype "" — the sub-roll buttons re-run only the attack or
-- save part) announces the power. Its "[CAST] ..." text message is one of
-- the skipped roll tags, so the card is the announcement.
local function isFullCast(rAction)
	return rAction and (rAction.type == "cast") and ((rAction.subtype or "") == "");
end

function onPowerPerformAction(draginfo, rActor, rAction, nodePower)
	stampEffectPower(rAction, nodePower);
	local bResult = _fPowerPerformAction(draginfo, rActor, rAction, nodePower);
	if bResult and isFullCast(rAction) then
		ChatCardsCore.sendPowerCard(rActor, nodePower);
	end
	return bResult;
end

-- The action-queue path (see onInit). The queue asks for each entry's
-- action right before rolling it, so this is the same moment as above.
function onQueueEntryToAction(rActor, tTargets, tActionQueueEntry, ...)
	local rAction = _fQueueEntryToAction(rActor, tTargets, tActionQueueEntry, ...);
	if rAction and tActionQueueEntry and tActionQueueEntry.bPower and tActionQueueEntry.node then
		local nodePower = DB.getChild(tActionQueueEntry.node, "...");
		stampEffectPower(rAction, nodePower);
		if isFullCast(rAction) then
			ChatCardsCore.sendPowerCard(rActor, nodePower);
		end
	end
	return rAction;
end

--
--	APPLIED DAMAGE AND HEALING
--

-- The ruleset's apply message lists why the amount is what it is, one
-- bracket per reason: "[Damage (M)] Rapier [3]\r[Elara]\r-> [Goblin]\r
-- [HALF ON SAVE]\r[STATUS: Wounded]". These become the card's chips (what
-- to spot at a glance) and note lines (the rest, in words).
local _tAppliedChips = {
	["RESISTED"] = { sText = "Resisted", sStyle = "positive" },
	["PARTIALLY RESISTED"] = { sText = "Partly resisted", sStyle = "positive" },
	["VULNERABLE"] = { sText = "Vulnerable", sStyle = "negative" },
	["EVADED"] = { sText = "Evaded", sStyle = "positive" },
	["HALF ON SAVE"] = { sText = "Half (saved)" },
	["HALF ON FAIL"] = { sText = "Half (failed save)" },
	["HALF ON MISS"] = { sText = "Half (missed)" },
	["HALF"] = { sText = "Half" },
	["MAX"] = { sText = "Maximized" },
	["INSTANT DEATH"] = { sText = "Instant death", sStyle = "negative" },
};

local _tStatusStyles = {
	Dying = "negative", Dead = "negative", Unconscious = "negative", Stable = "positive",
};

local _tAppliedNotes = {
	{ "^TEMP ABSORBED: (%d+)$", "%s absorbed by temporary hit points" },
	{ "^REDUCED: (%d+)$", "Reduced by %s" },
	{ "^ABSORBED: (.+)$", "Absorbs %s damage (heals instead)" },
	{ "^DAMAGE EXCEEDS HIT POINTS BY (%d+)$", "%s more than their remaining hit points" },
};

-- "**Goblin Minion** takes **3 damage**." with the reasons under it.
function formatApplied(sText, sTarget, nValue)
	local sHead = sText:match("^%[([^%]]+)%]") or "";
	sHead = StringManager.trim(sHead:gsub("%s*#%d+", ""):gsub("%s*%b()", ""));
	local tPhrase = ({
		Damage = { "takes", "damage" },
		Heal = { "recovers", "hit points" },
		["Temporary hit points"] = { "gains", "temporary hit points" },
	})[sHead] or { "recovers", "hit points" };
	local sVerb, sUnit = tPhrase[1], tPhrase[2];

	local tTags, tLines = {}, {};
	-- Healing past full: the message's amount is what landed; the excess
	-- comes apart, and the card shows it as "out of" the whole roll.
	local nLanded = nValue;
	local nRolled = nValue;
	local sAfter = sText:match("%->%s*%b[](.*)$") or "";
	for sToken in sAfter:gmatch("%[([^%]]+)%]") do
		local sExcess = sToken:match("^HEAL EXCEEDS WOUNDS BY (%d+)$");
		local sStatus = sToken:match("^" .. Interface.getString("combat_tag_status") .. ": (.+)$");
		if sToken == "NOT WOUNDED" then
			nLanded = 0;
			table.insert(tLines, "Already at full hit points.");
		elseif sExcess and nValue then
			nRolled = nValue + tonumber(sExcess);
		elseif sStatus then
			table.insert(tTags, 1, { sText = sStatus, sStyle = _tStatusStyles[sStatus] });
		elseif _tAppliedChips[sToken] then
			table.insert(tTags, _tAppliedChips[sToken]);
		else
			for _, tNote in ipairs(_tAppliedNotes) do
				local sValue = sToken:match(tNote[1]);
				if sValue then
					table.insert(tLines, string.format(tNote[2], sValue:lower()) .. ".");
					break;
				end
			end
		end
	end
	while #tTags > 4 do
		table.insert(tLines, table.remove(tTags).sText .. ".");
	end

	local tCard = { sTarget = sTarget, sVerb = sVerb, sAmount = "", sOf = "" };
	if not nValue then
		-- The players' short copy: no amount.
		tCard.sVerb = sVerb .. " " .. sUnit;
	elseif nLanded == 0 then
		tCard.sAmount = "no " .. sUnit;
	else
		tCard.sAmount = nLanded .. " " .. ((nLanded == 1) and sUnit:gsub("points$", "point") or sUnit);
		tCard.sTone = (sUnit == "damage") and "negative" or "positive";
		if nLanded < nRolled then
			tCard.sOf = "out of " .. nRolled;
		end
	end
	tCard.sNotes = table.concat(tLines, "\n");
	tCard.sTags = ChatCardsManager.encodeTags(tTags);
	return tCard;
end

--
--	EFFECTS IN PLAIN WORDS
--

-- The conditions (DataCommon.conditions), in short.
local _tConditionMeanings = {
	blinded = "can't see; attacks against them have advantage, theirs disadvantage",
	charmed = "can't attack the charmer, who has advantage on social checks against them",
	deafened = "can't hear",
	frightened = "disadvantage on checks and attacks while the source is in sight; can't move closer to it",
	grappled = "speed 0",
	incapacitated = "can't take actions or reactions",
	invisible = "can't be seen; attacks against them have disadvantage, theirs advantage",
	paralyzed = "incapacitated, can't move or speak; fails Strength and Dexterity saves; hits within 5 ft are critical",
	petrified = "turned to stone: incapacitated, resistant to all damage",
	poisoned = "disadvantage on attack rolls and ability checks",
	prone = "can only crawl; attacks within 5 ft have advantage against them, from farther disadvantage",
	restrained = "speed 0; attacks against them have advantage, theirs disadvantage; disadvantage on Dexterity saves",
	stunned = "incapacitated, can't move; fails Strength and Dexterity saves; attacks against them have advantage",
	unconscious = "incapacitated, drops what they hold and falls prone; hits within 5 ft are critical",
};

local _tFlagTags = {
	ADVATK = "advantage on attack rolls",
	DISATK = "disadvantage on attack rolls",
	GRANTADVATK = "attacks against them have advantage",
	GRANTDISATK = "attacks against them have disadvantage",
	ADVCHK = "advantage on ability checks",
	DISCHK = "disadvantage on ability checks",
	ADVSKILL = "advantage on skill checks",
	DISSKILL = "disadvantage on skill checks",
	ADVSAV = "advantage on saving throws",
	DISSAV = "disadvantage on saving throws",
	ADVINIT = "advantage on initiative",
	DISINIT = "disadvantage on initiative",
	ADVDEATH = "advantage on death saves",
	DISDEATH = "disadvantage on death saves",
	AUTOPASS = "automatically succeeds on saving throws",
	AUTOFAIL = "automatically fails saving throws",
};

local _tBonusTags = {
	AC = "AC", ATK = "attack rolls", DMG = "damage", HEAL = "healing",
	SAVE = "saving throws", CHECK = "ability checks", SKILL = "skill checks",
	INIT = "initiative",
};

-- One rules clause in words, or nil when it isn't one we know. Trailing
-- qualifiers (ATK: 2 melee, ADVSAV: wisdom) go in parentheses.
function describeEffectTag(sTag, sRest)
	local function qualified(sText, sQualifiers)
		sQualifiers = StringManager.trim((sQualifiers or ""):gsub(",", ", "));
		if sQualifiers ~= "" then
			return sText .. " (" .. sQualifiers:lower() .. ")";
		end
		return sText;
	end
	-- "@ADVATK": for whoever attacks the one who has it.
	local sAgainst = sTag:match("^@(%u+ATK)$");
	if sAgainst then
		return _tFlagTags[sAgainst] and (_tFlagTags[sAgainst] .. " against the target") or nil;
	end
	if _tFlagTags[sTag] then
		return qualified(_tFlagTags[sTag], sRest);
	end
	if _tBonusTags[sTag] then
		local sAmount, sQualifiers = sRest:match("^([%+%-]?%d*d?%d+)%s*(.*)$");
		if sAmount then
			if sAmount:match("^[%+%-]?%d+$") then
				sAmount = string.format("%+d", tonumber(sAmount));
			elseif not sAmount:match("^[%+%-]") then
				sAmount = "+" .. sAmount;
			end
			return qualified(sAmount .. " " .. _tBonusTags[sTag], sQualifiers);
		end
		return nil;
	end
	if sRest == "" then
		return nil;
	end
	local sTypes = sRest:lower():gsub("%s*,%s*", ", ");
	if sTag == "RESIST" then
		return "resistance to " .. sTypes .. " damage";
	elseif sTag == "IMMUNE" then
		return "immune to " .. sTypes;
	elseif sTag == "VULN" then
		return "vulnerable to " .. sTypes .. " damage";
	elseif sTag == "REGEN" then
		return "regains " .. sRest .. " hit points each round";
	elseif sTag == "NOTE" then
		return sRest:sub(1, 1):lower() .. sRest:sub(2);
	elseif sTag == "ADDSPEED" then
		local nSpeed = tonumber(sRest);
		return nSpeed and string.format("%+d ft. speed", nSpeed) or nil;
	elseif sTag == "LIGHT" then
		local sRadius = sRest:match("^(%d+)");
		return sRadius and ("sheds light (" .. sRadius .. " ft.)") or nil;
	elseif (sTag == "SAVEOE") or (sTag == "SAVEOS") then
		-- "[SDC] wisdom", "15 constitution": a save each turn.
		local sAbility = sRest:match("(%a+)%s*$");
		return sAbility and (sAbility:lower() .. " save at the "
			.. ((sTag == "SAVEOE") and "end" or "start") .. " of each turn") or nil;
	elseif sTag == "DMGO" then
		return "takes " .. sTypes .. " damage each round";
	end
	return nil;
end

-- Splits an effect into its name, conditions and rules words. bUnknown when
-- any clause is neither (conditional IF/IFT clauses, custom tags...).
local function parseEffect(sEffect)
	local t = { tConditions = {}, tWords = {}, bUnknown = false };
	local nClause = 0;
	-- The conditions after a "FAIL:" clause: what failing the repeated
	-- save brings.
	local tOnFail = nil;
	for sClause in (sEffect .. ";"):gmatch("([^;]*);") do
		sClause = StringManager.trim(sClause);
		if sClause ~= "" then
			nClause = nClause + 1;
			local sKey = sClause:lower();
			if sKey == "(c)" then
				-- Concentration, the caster's business: no rule of its own.
				t.bConcentration = true;
			elseif sClause:match("^FAIL:") then
				tOnFail = {};
			elseif tOnFail and _tConditionMeanings[sKey] then
				table.insert(tOnFail, sKey);
			elseif _tConditionMeanings[sKey] then
				table.insert(t.tConditions, StringManager.capitalize(sKey));
			else
				local sTag, sRest = sClause:match("^(%u+)%s*:%s*(.-)%s*$");
				if not sTag then
					sTag, sRest = sClause:match("^(@?%u+)$"), "";
				end
				local sWords = sTag and describeEffectTag(sTag, sRest or "");
				if sWords then
					table.insert(t.tWords, sWords);
				elseif (nClause == 1) and not sClause:find(":", 1, true) then
					t.sName = sClause;
				else
					t.bUnknown = true;
				end
			end
		end
	end
	if tOnFail and (#tOnFail > 0) then
		table.insert(t.tWords, "on a failure: " .. table.concat(tOnFail, ", "));
	end
	return t;
end

local function sentence(s)
	return s:sub(1, 1):upper() .. s:sub(2) .. ".";
end

-- The effect cards' name and rules line: "Bless" / "+1d4 attack rolls,
-- +1d4 saving throws.", "Poisoned" / "Disadvantage on attack rolls and
-- ability checks." An effect with anything we can't read keeps its name
-- (or its full text).
function describeEffect(sEffect, bNameOnly)
	sEffect = StringManager.trim((sEffect or ""):gsub("%*$", ""));
	if sEffect == "" then
		return nil;
	end
	local t = parseEffect(sEffect);
	if t.bUnknown then
		return t.sName or sEffect, "";
	end
	local sName = t.sName;
	if not sName then
		if #t.tConditions > 0 then
			sName = table.concat(t.tConditions, ", ");
		elseif #t.tWords > 0 then
			local sWords = table.concat(t.tWords, "; ");
			sName = sWords:sub(1, 1):upper() .. sWords:sub(2);
		else
			return sEffect, "";
		end
	end
	if bNameOnly then
		return sName, "";
	end
	local tLines = {};
	local bLabels = (#t.tConditions > 1) or (#t.tWords > 0) or (t.sName ~= nil);
	for _, sCondition in ipairs(t.tConditions) do
		local sMeaning = _tConditionMeanings[sCondition:lower()];
		table.insert(tLines, bLabels and (sCondition .. ": " .. sMeaning .. ".") or sentence(sMeaning));
	end
	if #t.tWords > 0 then
		table.insert(tLines, sentence(table.concat(t.tWords, ", ")));
	end
	return sName, table.concat(tLines, "\n");
end

-- One line for a power card row: "Bless: +1d4 attack rolls, +1d4 saving
-- throws", "+3 AC". Unknown clauses: the text as written.
function summarizeEffect(sEffect)
	local t = parseEffect(sEffect or "");
	if t.bUnknown then
		return sEffect;
	end
	local tParts = {};
	for _, s in ipairs(t.tConditions) do
		table.insert(tParts, s);
	end
	for _, s in ipairs(t.tWords) do
		table.insert(tParts, s);
	end
	local sText = table.concat(tParts, ", ");
	if t.sName then
		sText = (sText ~= "") and (t.sName .. ": " .. sText) or t.sName;
	end
	return (sText ~= "") and (sText:sub(1, 1):upper() .. sText:sub(2)) or sEffect;
end

-- Power card row texts: the sheet's, minus its shorthand. Effects in
-- words with their duration ("+3 AC (8 hours)"); heals and damage without
-- the bracket tags ("1d10+1 temporary HP on self").
-- The area the save is for, from the power's cast action: ", 15 ft. cone".
local _tAreas = {
	cone = "cone", cube = "cube", cylinder = "cylinder", emanation = "emanation",
	line = "line", sphere = "sphere",
};
function getAreaText(nodeAction)
	for _, node in ipairs(DB.getChildList(DB.getParent(nodeAction))) do
		if DB.getValue(node, "type", "") == "cast" then
			local sArea = _tAreas[DB.getValue(node, "targeting", ""):lower()];
			local nSize = DB.getValue(node, "targetingval", 0);
			if sArea and (nSize > 0) then
				return string.format(", %d ft. %s", nSize, sArea);
			end
		end
	end
	return "";
end

local _tDurationUnits = { minute = "minute", hour = "hour", day = "day" };

function getRowText(nodeAction, tData)
	local sDefault = PowerActionManagerCore.getActionText(nodeAction, tData) or "";
	local sType = DB.getValue(nodeAction, "type", "");
	if sType == "effect" then
		local sLabel = DB.getValue(nodeAction, "label", "");
		if sLabel == "" then
			return sDefault;
		end
		local sText = summarizeEffect(sLabel);
		local nDuration = DB.getValue(nodeAction, "durmod", 0);
		if nDuration > 0 then
			local sUnit = _tDurationUnits[DB.getValue(nodeAction, "durunit", "")] or "round";
			sText = string.format("%s (%d %s%s)", sText, nDuration, sUnit, (nDuration == 1) and "" or "s");
		end
		if DB.getValue(nodeAction, "targeting", "") == "self" then
			sText = sText .. " on self";
		end
		return sText;
	elseif sType == "cast" then
		-- Older data: the attack and the save inside the cast. In current
		-- data they are actions of their own, and the cast has none.
		local sField = ((tData and tData.sSubRoll) == "save") and "savetype" or "atktype";
		return (DB.getValue(nodeAction, sField, "") ~= "") and sDefault or "";
	elseif (sType == "attack") or (sType == "powersave") then
		local bSave = (sType == "powersave");
		local sText, nHalf = sDefault:gsub("%s*%(H%)", "");
		if nHalf > 0 then
			sText = sText .. (bSave and " for half" or ", half on a miss");
		end
		return sText .. (bSave and getAreaText(nodeAction) or "");
	elseif (sType == "heal") or (sType == "damage") then
		local bSelf = sDefault:find("[SELF]", 1, true) ~= nil;
		local bTemp = sDefault:find("[TEMP]", 1, true) ~= nil;
		local sText = StringManager.trim(sDefault:gsub("%s*%[SELF%]", ""):gsub("%s*%[TEMP%]", ""));
		if bTemp then
			sText = sText .. " temporary HP";
		end
		if bSelf then
			sText = sText .. " on self";
		end
		return sText;
	end
	return sDefault;
end

--
--	TAGS
--

-- tContext: { rSource, rTarget, rRoll, sLabel }
-- No pill repeats what the card already says: the title names the roll
-- (Ranged Attack, Damage) and the outcome a critical.
function getAttackTags(t)
	local tTags = {};
	-- Advantage before the weapon properties: slots fill in order, and a
	-- weapon with many properties would otherwise push it off the row.
	for _, tTag in ipairs(getAdvantageTags(t)) do
		table.insert(tTags, tTag);
	end
	for _, sProp in ipairs(getWeaponProperties(t.rSource, t.sLabel)) do
		table.insert(tTags, { sText = sProp });
	end
	return tTags;
end

function getDamageTags(t)
	local tTags = {};
	local sDesc = (t.rRoll or {}).sDesc or "";
	if sDesc:find("[CRITICAL]", 1, true) then
		table.insert(tTags, { sText = "Critical", sStyle = "negative" });
	end
	-- Each type once: "[TYPE: slashing,magic (1d8+3=9)] [TYPE: fire (...)]".
	local tSeen = {};
	for sDmgType in sDesc:gmatch("%[TYPE: (%a+)") do
		if not tSeen[sDmgType] then
			tSeen[sDmgType] = true;
			table.insert(tTags, { sText = StringManager.capitalize(sDmgType) });
		end
	end
	for _, sProp in ipairs(getWeaponProperties(t.rSource, t.sLabel)) do
		table.insert(tTags, { sText = sProp });
	end
	return tTags;
end

-- The title already says Healing or Temporary HP.
function getHealTags(t)
	return {};
end

-- Advantage / disadvantage. The roll flags survive to resolve time, and the
-- kept die also carries the 'g'/'r' prefix ActionD20.decodeAdvantage puts on
-- it, which covers roll types that do not set the flags. Both together
-- cancel out, as in the rules, and produce no tag.
function getAdvantageTags(t)
	local rRoll = t.rRoll or {};
	local bADV, bDIS = rRoll.bADV, rRoll.bDIS;
	if not bADV and not bDIS then
		for _, vDie in ipairs(rRoll.aDice or {}) do
			local sType = (type(vDie) == "table") and (vDie.type or "") or "";
			if sType:match("^gd%d") then
				bADV = true;
			elseif sType:match("^rd%d") then
				bDIS = true;
			end
		end
	end
	if bADV and not bDIS then
		return { { sText = "Advantage", sStyle = "positive" } };
	elseif bDIS and not bADV then
		return { { sText = "Disadvantage", sStyle = "negative" } };
	end
	return {};
end

-- Weapon properties ("Finesse, Light") live on the weapon entry of the
-- source's sheet; the roll carries only the weapon's label, so match on
-- that. Range parentheses ("Thrown (20/60)") are dropped, and placeholders
-- are skipped: the field holds "-" when a weapon has no properties.
function getWeaponProperties(rSource, sLabel)
	local tProps = {};
	if not rSource or ((sLabel or "") == "") then
		return tProps;
	end
	local nodeActor = ActorManager.getCreatureNode(rSource);
	if not nodeActor then
		return tProps;
	end
	local sLabelLower = sLabel:lower();
	for _, nodeWeapon in ipairs(DB.getChildList(nodeActor, "weaponlist")) do
		if DB.getValue(nodeWeapon, "name", ""):lower() == sLabelLower then
			local sProps = DB.getValue(nodeWeapon, "properties", "");
			for _, sProp in ipairs(StringManager.splitByPattern(sProps, ",", true)) do
				sProp = StringManager.trim(sProp:gsub("%s*%(.*%)", ""));
				if isRealProperty(sProp) then
					table.insert(tProps, StringManager.capitalize(sProp));
				end
			end
			break;
		end
	end
	return tProps;
end

--
--	WHAT PLAYERS MAY SEE
--

-- As on the PF2 and Daggerheart cards, and in the ruleset's own chat: a
-- target's AC only when it is on their side; a save's DC and any outcome
-- only as the "show results" option (SHRR) allows. What is held back
-- reaches the GM's copy through a private update.
function revealToGM(tCard, tGMOnly)
	if next(tGMOnly) == nil then
		return;
	end
	tCard.sCardId = tCard.sCardId or ChatCardsManager.nextCardId();
	ChatCardsManager.sendCardFieldsUpdate(tCard.sCardId, tGMOnly, true);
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

--
--	ATTACKS
--

function onAttackResolve(rSource, rTarget, rRoll, rMessage)
	_fAttackResolve(rSource, rTarget, rRoll, rMessage);

	local bSecret = ChatCardsManager.isRollSecret(rRoll) or rMessage.secret;

	local sRange, sLabel = parseDesc(rRoll.sDesc, "ATTACK");
	local tPortrait = ChatCardsManager.getActorPortrait(rSource);
	local tCard = {
		sCardType = "attack",
		sName = ChatCardsManager.getActorName(rSource, rRoll.sUser),
		sActorNode = rSource and ActorManager.getCreatureNodeName(rSource) or "",
		sSub = rRoll.sUser or "Gamemaster",
		sTitle = rangeWord(sRange) .. "Attack",
		sFormula = ChatCardsManager.buildDiceFormula(rRoll.aDice, rRoll.nMod or 0),
		sDice = ChatCardsManager.encodeDiceResults(rRoll.aDice),
		sTotal = tostring(rRoll.nTotal or 0),
		sOutcome = outcomeText(rRoll.sResult),
		sIconAsset = tPortrait.sIconAsset,
		sTokenAsset = tPortrait.sTokenAsset,
		sIsGM = (not rSource and Session.IsHost) and "1" or "",
		sMods = buildAttackModBreakdown(rSource, rTarget, rRoll, sLabel),
	};
	local tGMOnly = {};
	local bShowResult = not rTarget or ActionsManager.getShowResultToPlayer(rSource, rTarget);
	if rTarget then
		tCard.sLine1 = "Target: " .. ChatCardsManager.getActorName(rTarget);
		if rRoll.nDefenseVal then
			local tDest = ActorManager.isFaction(rTarget, "friend") and tCard or tGMOnly;
			tDest.sLine1 = tCard.sLine1 .. " (AC " .. rRoll.nDefenseVal .. ")";
			tDest.sFormula = tCard.sFormula .. " vs " .. rRoll.nDefenseVal;
		end
		if not bShowResult then
			hideResult(tCard, tGMOnly, "sOutcome");
		end
	end
	revealToGM(tCard, tGMOnly);
	tCard.sTags = ChatCardsManager.buildTags("attack",
		{ rSource = rSource, rTarget = rTarget, rRoll = rRoll, sLabel = sLabel });
	ChatCardsManager.sendCardOOB(tCard, bSecret);

	-- Report into the power card's Attack row when the roll came from one:
	-- one entry per target, coloured by outcome (neutral without a target);
	-- "Crit" on either critical, the colour telling hit from miss (as PF2).
	local sEntry = tostring(rRoll.nTotal or 0);
	if bShowResult and ((rRoll.sResult == "crit") or (rRoll.sResult == "fumble")) then
		sEntry = sEntry .. " Crit";
	end
	ChatCardsManager.sendActionResult(rRoll, "add", sEntry, bShowResult and outcomeStyle(rRoll.sResult) or "");
end

-- Row-entry colour from an attack result string.
function outcomeStyle(sResult)
	if (sResult == "hit") or (sResult == "crit") then
		return "positive";
	elseif (sResult == "miss") or (sResult == "fumble") then
		return "negative";
	end
	return "";
end

--
--	DAMAGE AND HEALING
--

-- The card goes out BEFORE the original resolves: resolution applies the
-- damage when the roll landed on a target, and its "takes N damage" banner
-- must follow the roll that caused it. Everything the card shows (dice
-- results, total, target, type tags in the desc) exists before resolution.
function onDamageRoll(rSource, rTarget, rRoll)
	-- A result dragged off a card resolves through the normal action path
	-- when dropped (that is what applies it) — but it was already carded
	-- when it was rolled, so don't card it again.
	if (rRoll.sType == "damage") and not rRoll.sChatCardsRedrop then
		sendDamageCard(rSource, rTarget, rRoll);
	end
	ActionDamageD20.onRoll(rSource, rTarget, rRoll);
end

function sendDamageCard(rSource, rTarget, rRoll)
	local _, sLabel = parseDesc(rRoll.sDesc, "DAMAGE");
	local tPortrait = ChatCardsManager.getActorPortrait(rSource);
	local tCard = {
		sCardType = "damage",
		sName = ChatCardsManager.getActorName(rSource, rRoll.sUser),
		sActorNode = rSource and ActorManager.getCreatureNodeName(rSource) or "",
		sSub = rRoll.sUser or "Gamemaster",
		sTitle = "Damage Roll",
		sFormula = ChatCardsManager.buildDiceFormula(rRoll.aDice, rRoll.nMod or 0),
		sDice = ChatCardsManager.encodeDiceResults(rRoll.aDice),
		sLine2 = sLabel .. " " .. ChatCardsManager.buildDiceFormula(rRoll.aDice, rRoll.nMod or 0),
		sTotal = tostring(rRoll.nTotal or ActionsManager.total(rRoll)),
		sOutcome = "Damage",
		sIconAsset = tPortrait.sIconAsset,
		sTokenAsset = tPortrait.sTokenAsset,
		sIsGM = (not rSource and Session.IsHost) and "1" or "",
		-- The rolled result stays draggable, like the entry in native chat:
		-- these plus sDice rebuild the roll at drag start (see the action
		-- card's onResultDrag). The desc carries the damage type tags, which
		-- is what ActionDamage reads when the drop applies.
		sRollType = rRoll.sType,
		sRollDesc = rRoll.sDesc or "",
		sRollMod = tostring(rRoll.nMod or 0),
	};
	if rTarget then
		tCard.sLine1 = "Target: " .. ChatCardsManager.getActorName(rTarget);
	end
	tCard.sTags = ChatCardsManager.buildTags("damage",
		{ rSource = rSource, rTarget = rTarget, rRoll = rRoll, sLabel = sLabel });
	ChatCardsManager.sendCardOOB(tCard, ChatCardsManager.isRollSecret(rRoll));

	-- Damage rolls once and resolves per target: "set" keeps the shared
	-- total from repeating in the power card's row.
	ChatCardsManager.sendActionResult(rRoll, "set",
		tostring(rRoll.nTotal or ActionsManager.total(rRoll)), "");
end

-- Healing and temporary hit points. rRoll.healtype distinguishes the two, and
-- the source (a spell, a potion) names the roll the way a weapon does on a
-- damage card. Card before resolution, as on the damage side, so the
-- "recovers N hit points" banner follows the roll.
function onHealRoll(rSource, rTarget, rRoll)
	-- Re-dropped result: apply without re-carding, as on the damage side.
	if (rRoll.sType == "heal") and not rRoll.sChatCardsRedrop then
		sendHealCard(rSource, rTarget, rRoll);
	end
	ActionDamageD20.onRoll(rSource, rTarget, rRoll);
end

function sendHealCard(rSource, rTarget, rRoll)
	local bTemp = ((rRoll.healtype or "") == "temp");
	local sLabel = rRoll.sLabel or "";
	if sLabel == "" then
		sLabel = ActionHealCore.decodeLabelText(rRoll.sDesc or "") or "";
	end
	local sFormula = ChatCardsManager.buildDiceFormula(rRoll.aDice, rRoll.nMod or 0);

	local tPortrait = ChatCardsManager.getActorPortrait(rSource);
	local tCard = {
		sCardType = "heal",
		sName = ChatCardsManager.getActorName(rSource, rRoll.sUser),
		sActorNode = rSource and ActorManager.getCreatureNodeName(rSource) or "",
		sSub = rRoll.sUser or "Gamemaster",
		sTitle = bTemp and "Temporary HP" or "Healing",
		sFormula = sFormula,
		sDice = ChatCardsManager.encodeDiceResults(rRoll.aDice),
		sLine2 = StringManager.trim(sLabel .. " " .. sFormula),
		sTotal = tostring(rRoll.nTotal or ActionsManager.total(rRoll)),
		sOutcome = bTemp and "Temp HP" or "Healing",
		sIconAsset = tPortrait.sIconAsset,
		sTokenAsset = tPortrait.sTokenAsset,
		sIsGM = (not rSource and Session.IsHost) and "1" or "",
		-- Draggable result, as on the damage card. The desc's [HEAL]/[TEMP]
		-- tags tell ActionHeal what to apply on drop.
		sRollType = rRoll.sType,
		sRollDesc = rRoll.sDesc or "",
		sRollMod = tostring(rRoll.nMod or 0),
	};
	if rTarget then
		tCard.sLine1 = "Target: " .. ChatCardsManager.getActorName(rTarget);
	end
	tCard.sTags = ChatCardsManager.buildTags("heal",
		{ rSource = rSource, rTarget = rTarget, rRoll = rRoll, sLabel = sLabel });
	ChatCardsManager.sendCardOOB(tCard, ChatCardsManager.isRollSecret(rRoll));

	-- One shared total, like damage — and styled like it: a heal has no
	-- success or failure, and the row marks/tints are outcome semantics.
	ChatCardsManager.sendActionResult(rRoll, "set",
		tostring(rRoll.nTotal or ActionsManager.total(rRoll)), "");
end

--
--	SAVES, ABILITY CHECKS AND SKILL CHECKS
--

-- Saving throw. rRoll.nTarget carries the DC when the save has one; the ability
-- becomes the base modifier's label, the way a weapon does on an attack card.
-- The ruleset added rTarget to this seam (2026-12: onSaveResolve(rSource,
-- rTarget, rRoll, rMessage); before: (rSource, rRoll, rMessage)), so the
-- arguments are forwarded as received and the roll is found by position.
function onSaveResolve(rSource, ...)
	_fSaveResolve(rSource, ...);

	local rRoll;
	if select("#", ...) >= 3 then
		rRoll = select(2, ...);
	else
		rRoll = select(1, ...);
	end
	if type(rRoll) ~= "table" then
		return;
	end

	local sAbility = rRoll.sSave or rRoll.sAbility or "";
	local tExtra = {
		sTitle = "Saving Throw",
		sLine1 = formatTargetDC(rRoll),
		sMods = buildRollModBreakdown(rSource, rRoll, StringManager.capitalize(sAbility),
			{ { sTag = "SAVE", tFilter = { sAbility } } }),
		sOutcome = outcomeVsDC(rRoll),
	};
	local rOrigin = ((rRoll.sSource or "") ~= "") and ActorManager.resolveActor(rRoll.sSource) or nil;
	local bShowResult = ActionsManager.getShowResultToPlayer(rSource, rOrigin);
	if not bShowResult then
		local tGMOnly = {};
		hideResult(tExtra, tGMOnly, "sLine1", "sOutcome");
		revealToGM(tExtra, tGMOnly);
	end
	ChatCardsManager.sendRollCard(rSource, rRoll, tExtra);

	-- A save-vs from a power card marks each target's save through the
	-- desc (rRoll.sSaveDesc); the save resolves here, on the target's side.
	-- Green = the target saved, red = it failed.
	local sOutcome = outcomeVsDC(rRoll);
	local sStyle = "";
	if not bShowResult then
		sStyle = "";
	elseif sOutcome == "Success" then
		sStyle = "positive";
	elseif sOutcome == "Failure" then
		sStyle = "negative";
	end
	ChatCardsManager.sendActionResult(rRoll, "add",
		tostring(rRoll.nTotal or ActionsManager.total(rRoll)), sStyle);
end

-- The rolls without a hook of their own that have more to tell than their
-- total: concentration (its DC) and death saves (the running count, already
-- on the sheet when the card is built).
local _tDeathResults = {
	success = "Success", failure = "Failure",
	critsuccess = "Critical Success", critfailure = "Critical Failure",
};
function buildRollCard(rSource, _, rRoll)
	if rRoll.sType == "concentration" then
		local tExtra = {
			sTitle = "Concentration",
			sLine1 = formatTargetDC(rRoll),
			sMods = buildRollModBreakdown(rSource, rRoll, "Constitution",
				{ { sTag = "SAVE", tFilter = { "constitution" } } }),
			sOutcome = outcomeVsDC(rRoll),
		};
		if not ActionsManager.getShowResultToPlayer(rSource, nil) then
			local tGMOnly = {};
			hideResult(tExtra, tGMOnly, "sLine1", "sOutcome");
			revealToGM(tExtra, tGMOnly);
		end
		return tExtra;
	elseif (rRoll.sType == "death") or (rRoll.sType == "death_auto") or (rRoll.sSaveType == "death") then
		local sLine1 = "";
		if rSource and ActorManager.isPC(rSource) then
			local nodeActor = ActorManager.getCreatureNode(rSource);
			sLine1 = string.format("Successes %d, failures %d",
				DB.getValue(nodeActor, "hp.deathsavesuccess", 0), DB.getValue(nodeActor, "hp.deathsavefail", 0));
		end
		return {
			sTitle = "Death Save",
			sLine1 = sLine1,
			bNoModLine = true,
			sOutcome = _tDeathResults[rRoll.sResult or ""] or "",
		};
	end
	return nil;
end

-- Ability and skill checks. A skill roll takes both the CHECK effects for its
-- ability and the SKILL effects for the skill itself, which is what the
-- ruleset queries when building the roll.
function onCheckRoll(rSource, rTarget, rRoll)
	ActionCheck.onRoll(rSource, rTarget, rRoll);

	local sAbility = rRoll.sAbility or "";
	local tQueries = { { sTag = "CHECK", tFilter = { sAbility } } };
	local sTitle, sLabel;
	if rRoll.sType == "skill" then
		sTitle = "Skill Check";
		local sSkill = rRoll.sSkill or "";
		-- Display the ruleset's own spelling ("Sleight of Hand"), but query
		-- effects with the roll's value, which is what the filter matched on.
		sLabel = getCanonicalSkillName(sSkill);
		table.insert(tQueries, { sTag = "SKILL", tFilter = { sAbility, sSkill } });
	else
		sTitle = "Ability Check";
		sLabel = StringManager.capitalize(sAbility);
	end

	ChatCardsManager.sendRollCard(rSource, rRoll, {
		sTitle = sTitle,
		sLine1 = formatTargetDC(rRoll),
		sMods = buildRollModBreakdown(rSource, rRoll, sLabel, tQueries),
		sOutcome = outcomeVsDC(rRoll),
	});
end

-- Skill names reach the card in whatever case the roll carried, often all
-- lowercase. DataCommon.skilldata is keyed by the ruleset's own localised
-- spelling ("Animal Handling", "Sleight of Hand"), so match that
-- case-insensitively rather than capitalising words ourselves, which would give
-- "Sleight Of Hand". Falls back to per-word capitalisation for anything custom.
function getCanonicalSkillName(sSkill)
	if (sSkill or "") == "" then
		return "";
	end
	local sLower = sSkill:lower();
	for sName, _ in pairs(DataCommon.skilldata or {}) do
		if sName:lower() == sLower then
			return sName;
		end
	end
	return StringManager.capitalizeAll(sSkill);
end

-- "DC: 15", rendered with the same bold label as an attack's "Target:" line.
function formatTargetDC(rRoll)
	local nDC = tonumber(rRoll.nTarget) or 0;
	if nDC <= 0 then
		return "";
	end
	return "DC: " .. nDC;
end

function outcomeVsDC(rRoll)
	local nDC = tonumber(rRoll.nTarget) or 0;
	if nDC <= 0 then
		return "";
	end
	if (rRoll.sDesc or ""):match("%[AUTOFAIL%]") then
		return "Failure";
	end
	local nTotal = rRoll.nTotal or ActionsManager.total(rRoll);
	return (nTotal >= nDC) and "Success" or "Failure";
end

-- Itemized modifiers for a save or check, in the same shape as the attack row:
-- each effect query contributes its own segments, and the roll's own bonus is
-- whatever remains of rRoll.nMod afterwards.
--
-- The ruleset's effect filters (tSaveFilter, tCheckFilter, tSkillFilter) are
-- tables, so they do not survive the dice throw and cannot be reused here —
-- they are rebuilt by the callers from the string fields that do survive
-- (sSave, sAbility, sSkill).
function buildRollModBreakdown(rSource, rRoll, sSourceLabel, tQueries)
	local tSegments = {};
	local nListed = 0;
	for _, tQuery in ipairs(tQueries or {}) do
		nListed = nListed + addEffectBreakdownItems(tSegments, tQuery.rActor or rSource,
			tQuery.sTag, tQuery.tData or { tFilter = tQuery.tFilter });
	end

	if (sSourceLabel or "") == "" then
		sSourceLabel = "Base";
	end
	table.insert(tSegments, 1, {
		sText = string.format("%s %+d", sSourceLabel, (rRoll.nMod or 0) - nListed),
	});
	return ChatCardsManager.encodeTags(tSegments);
end

-- Attack modifiers: the attacker's ATK effects plus the defender's @ATK
-- effects, with the weapon or spell naming the roll's own bonus. See
-- buildRollModBreakdown for how the base is derived and why.
function buildAttackModBreakdown(rSource, rTarget, rRoll, sSourceLabel)
	local tFilter = ActionCore.buildEffectFilter(rRoll);
	return buildRollModBreakdown(rSource, rRoll, sSourceLabel, {
		{ sTag = "ATK", tData = { rTarget = rTarget, tFilter = tFilter } },
		{ sTag = "@ATK", rActor = rTarget, tData = { rTarget = rSource, tFilter = tFilter } },
	});
end

-- Append "Name +bonus" segments for each active effect with matching
-- components; returns the flat-modifier total that was itemized.
function addEffectBreakdownItems(tParts, rActor, sTag, tData)
	if not rActor then
		return 0;
	end
	local nListedMod = 0;
	for _, tEffectData in ipairs(EffectQueryManager.getEffectsDataByTag(rActor, sTag, tData)) do
		if (tEffectData.nActive or 0) == 1 then
			local sName = StringManager.trim((tEffectData.sLabel or ""):match("^([^;]+)") or "") or "";
			if sName == "" or sName:match(":") then
				-- unnamed effect (label starts with a typed component)
				sName = "Effect";
			end

			local tDice = {};
			local nCompMod = 0;
			for _, tComp in ipairs(EffectManager.parseEffectComps(tEffectData)) do
				if tComp.type == sTag then
					for _, vDie in ipairs(tComp.dice or {}) do
						table.insert(tDice, vDie);
					end
					nCompMod = nCompMod + (tComp.mod or 0);
				end
			end

			if (#tDice > 0) or (nCompMod ~= 0) then
				local sBonus = ChatCardsManager.buildDiceFormula(tDice, nCompMod);
				if not sBonus:match("^[%+%-]") then
					sBonus = "+" .. sBonus;
				end
				table.insert(tParts, {
					sText = sName .. " " .. sBonus,
					sStyle = sBonus:match("^%-") and "negative" or "positive",
				});
				nListedMod = nListedMod + nCompMod;
			end
		end
	end
	return nListedMod;
end

-- Placeholders used for "no properties": a bare dash (any kind), or an
-- explicit none. Anything without a letter or digit is not a property.
local _tPropertyPlaceholders = { ["none"] = true, ["n/a"] = true, ["na"] = true };

function isRealProperty(sProp)
	if (sProp or "") == "" then
		return false;
	end
	if not sProp:match("%w") then
		return false;
	end
	return not _tPropertyPlaceholders[sProp:lower()];
end

-- "[ATTACK (M)] Shortsword [EXTRA TAG]" -> "M", "Shortsword"
function parseDesc(sDesc, sTag)
	sDesc = sDesc or "";
	local sRange = sDesc:match("^%[" .. sTag .. "%s*%(?(%u?)%)?%]") or "";
	local sLabel = sDesc:gsub("^%[[^%]]*%]%s*", "");
	sLabel = sLabel:gsub("%s*%[[^%]]*%]", "");
	return sRange, sLabel;
end

function rangeWord(sRange)
	if sRange == "M" then
		return "Melee ";
	elseif sRange == "R" then
		return "Ranged ";
	end
	return "";
end

-- The attack's outcome in the game's words (the card tints "Hit" and
-- "Critical ..." green, "... Miss" red).
function outcomeText(sResult)
	if sResult == "hit" then
		return "Hit";
	elseif sResult == "miss" then
		return "Miss";
	elseif sResult == "crit" then
		return "Critical Hit";
	elseif sResult == "fumble" then
		return "Critical Miss";
	end
	return "";
end
