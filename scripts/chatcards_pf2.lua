--
-- ChatCards: Pathfinder 2E (PFRPG2) adapter.
-- PF2 resolves almost every d20 roll into one of four degrees of success
-- (GameSystem.getd20CheckResult: +-10 from the DC, a natural 20/1 one step
-- up/down) and prints the degree either into the roll's own message
-- (checks, flat checks, recovery checks) or into a separate result line the
-- host sends (attacks, saves, skill actions vs DC). This adapter keeps its
-- d20 rolls on the core's generic path and fills their cards from the
-- resolved roll and its messages (ChatCardsCore.setRollCardBuilder); where
-- only the host knows the DC (a save against a spell, a skill action against
-- a target's defense), the roller's card carries an id and the host rewrites
-- its outcome once resolved (ChatCardsManager.sendCardFieldsUpdate).
-- Damage and healing card from their result handlers, before the apply.
-- Details: Docs/Pathfinder2.md.
--

-- The id a host-resolved roll's card is filed under rides the desc to the
-- host as a bracketed tag (the OOBs carry the desc, not custom fields).
local CARD_TAG = "CCCARD";

local _fGetDefenseValue = nil;
local _fNotifyApplySave = nil;
local _fApplySave = nil;
local _fNotifyApplyVsDC = nil;
local _fApplyVsDC = nil;
local _fChatMessage = nil;
local _fActionRoll = nil;
local _fHandleResolution = nil;
local _tCastsCarded = nil;
local _fApplyModifiers = nil;

-- The last attack defense ActorManager2.getDefenseValue worked out, keyed by
-- the roll it was for: the ruleset keeps the AC in a local of onAttack.
local _tLastDefense = nil;

local _tDegrees = {
	["CRITICAL SUCCESS"] = "Critical Success",
	["SUCCESS"] = "Success",
	["FAILURE"] = "Failure",
	["CRITICAL FAILURE"] = "Critical Failure",
};
local _tStrikeOutcomes = {
	crit = "Critical Hit",
	hit = "Hit",
	miss = "Miss",
	fumble = "Critical Miss",
};
-- Pills that fit one row of a card.
local MAX_CHECK_TAGS = 5;
local _tProficiencies = {
	Untrained = true, Trained = true, Expert = true, Master = true, Legendary = true,
};
-- Situational tags modAttack writes into the attack desc, as pills.
local _tAttackSituations = {
	{ sPattern = "%[OG%]", sText = "Off-guard", sStyle = "positive" },
	{ sPattern = "%[LCOVER%]", sText = "Lesser Cover", sStyle = "negative" },
	{ sPattern = "%[GCOVER%]", sText = "Greater Cover", sStyle = "negative" },
	{ sPattern = "%[COVER%]", sText = "Cover", sStyle = "negative" },
	{ sPattern = "%[CONCEAL%]", sText = "Concealed", sStyle = "negative" },
	{ sPattern = "%[HIDDEN%]", sText = "Hidden", sStyle = "negative" },
	{ sPattern = "%[BLINDED%]", sText = "Blinded", sStyle = "negative" },
	{ sPattern = "%[DAZZLED%]", sText = "Dazzled", sStyle = "negative" },
	{ sPattern = "%[AGILE%]", sText = "Agile" },
	{ sPattern = "%[KEEN%]", sText = "Keen" },
	{ sPattern = "%[VOLLEY", sText = "Volley", sStyle = "negative" },
	{ sPattern = "%[BEYOND MAX RANGE", sText = "Beyond Range", sStyle = "negative" },
};

-- Weapon traits worth a tag on a Strike: the ones that change the roll or
-- what a hit/crit does. The rest (finesse, thrown, versatile...) are sheet
-- detail and only crowd the card.
local _tStrikeTraits = {
	["agile"] = true, ["backstabber"] = true, ["deadly"] = true, ["fatal"] = true,
	["forceful"] = true, ["sweep"] = true, ["volley"] = true, ["nonlethal"] = true,
	["propulsive"] = true, ["backswing"] = true, ["razing"] = true, ["concussive"] = true,
};

function onInit()
	-- Adapter gate: the action-manager globals below share names with other
	-- d20 rulesets (5E's ActionAttack, ActionSave...) but not signatures.
	if not ChatCardsManager.isRuleset("PFRPG2") then
		return;
	end

	-- Damage and healing card from their result handlers (before the
	-- apply, once per roll); every other roll rides the core's generic
	-- card, filled in by buildRollCard.
	ChatCardsCore.registerDedicatedRollTypes({ "damage", "heal" });
	ChatCardsCore.setRollCardBuilder(buildRollCard);
	ActionsManager.registerResultHandler("damage", onDamageRoll);
	-- Strike cards offer the weapon's damage roll (phase 3): the attack
	-- roll learns its weapon where the sheet builds it, and a damage roll
	-- started from a card reports back into that card.
	if CharManager and CharManager.getWeaponAttackRollStructures then
		_fWeaponAttackStructures = CharManager.getWeaponAttackRollStructures;
		CharManager.getWeaponAttackRollStructures = onWeaponAttackStructures;
	end
	_fAttackGetRoll = ActionAttack.getRoll;
	ActionAttack.getRoll = onAttackGetRoll;
	_fDamageGetRoll = ActionDamage.getRoll;
	ActionDamage.getRoll = onDamageGetRoll;
	-- Players roll their own saves (PCRL): the target's PCROLL effect
	-- becomes a prompt card with the save button.
	ChatCardsManager.registerCardClass(CARD_PCROLL, "chatcard_applied");
	ChatCardsManager.registerCardAction(ACTION_PCROLL, {
		sIcon = "button_action_save",
		fLabel = function(tData, sArg)
			local sSave = (sArg or ""):match("^(%a+)") or "";
			return "Roll " .. (_tSaveLabels[sSave] or StringManager.capitalize(sSave)) .. " Save";
		end,
		sDoneLabel = "Save rolled",
		fAvailable = isPCRollAvailable,
		fDone = isPCRollDone,
		fRun = rollPCRollSave,
	});
	if EffectManagerPFRPG2 and EffectManagerPFRPG2.setPCRollData then
		_fSetPCRollData = EffectManagerPFRPG2.setPCRollData;
		EffectManagerPFRPG2.setPCRollData = onSetPCRollData;
	end
	ChatCardsManager.registerCardMenuItem("pf2_heroreroll", {
		sLabel = "Reroll with a Hero Point",
		sIcon = "heropoints",
		nPosition = 3,
		fAvailable = isHeroRerollAvailable,
		fRun = heroReroll,
	});
	ChatCardsManager.registerCardAction(ACTION_APPLY_DYING, {
		sIcon = "button_action_effect",
		fLabel = getApplyDyingLabel,
		fAvailable = isApplyDyingAvailable,
		fRun = applyDying,
		sDoneLabel = "Dying applied",
		fDone = isDyingApplied,
	});
	ChatCardsManager.registerCardAction(ACTION_RECOVERY, {
		sIcon = "button_roll",
		sLabel = "Roll Recovery Check",
		fAvailable = isRecoveryAvailable,
		fRun = rollRecovery,
	});
	ChatCardsManager.registerCardAction(ACTION_STRIKE_DAMAGE, {
		sIcon = "button_action_damage",
		fLabel = function(tData)
			return ((tData.sOutcome or "") == "Critical Hit") and "Roll Critical Damage" or "Roll Damage";
		end,
		sPendingLabel = "Rolling damage...",
		fAvailable = isStrikeDamageAvailable,
		fRun = rollStrikeDamage,
	});
	ActionsManager.registerResultHandler("heal", onHealRoll);
	_fApplyModifiers = ActionsManager.applyModifiers;
	ActionsManager.applyModifiers = onApplyModifiers;
	_fActionRoll = ActionsManager.actionRoll;
	ActionsManager.actionRoll = onActionRoll;
	_fHandleResolution = ActionsManager.handleResolution;
	ActionsManager.handleResolution = onHandleResolution;

	-- Vocabulary. Roll messages are superseded by their cards anyway; the
	-- tags cover copies that arrive on their own (a combat maneuver's "[CM]").
	ChatCardsManager.registerRollTags({ "CM", "RECOVERY", "FLAT", "ABILITY" });
	-- Result lines with no bracketed label in front: the attack's
	-- ("Attack (M) (Longsword) [25] -> [at Goblin] [HIT]", the players'
	-- short copy without the total), the save's ("[Valeros] Save [18] ->
	-- [vs Mage] [SUCCESS]") and a skill action's ("Demoralize [Intimidation
	-- vs. will] [SKILL] ... [21] -> [at Goblin] SUCCESS", "[VsDC]" once the
	-- host rewrote it against a defense). Their cards carry the outcome.
	ChatCardsManager.registerSkipPatterns({
		"^Attack.-%->%s*%[at ",
		"^%[[^%]]+%] Save[%s%[%]%d]*%->",
		"%[SKILL%].*%[%-?%d+%]",
		"%[VsDC%].*%[%-?%d+%]",
	});
	ChatCardsManager.registerMessageFormatter(formatApplyMessage);
	ChatCardsManager.registerMessageFormatter(formatTurnMessage);
	ChatCardsManager.registerMessageFormatter(formatHeroPointMessage);
	ChatCardsManager.registerMessageFormatter(formatEffectMessage);
	ChatCardsManager.registerMessageFormatter(formatPCRollNotice);
	ChatCardsManager.setEffectDescriber(describeEffect);
	ChatCardsManager.registerMessageFormatter(formatActivityMessage);
	ChatCardsManager.registerMessageFormatter(formatSharedActivity);
	ChatCardsManager.registerMessageFormatter(formatActivityResult);

	-- The attack's defense value, for the card's "vs AC" (called qualified
	-- from ActionAttack.onAttack).
	if ActorManager2 and ActorManager2.getDefenseValue then
		_fGetDefenseValue = ActorManager2.getDefenseValue;
		ActorManager2.getDefenseValue = onGetDefenseValue;
	end
	-- Host-resolved rolls. Both notify functions are called unqualified from
	-- their own script, which resolves through the package table, so the
	-- wraps are seen; so are the apply functions the OOB handlers call.
	if ActionSave and ActionSave.notifyApplySave and ActionSave.applySave then
		_fNotifyApplySave = ActionSave.notifyApplySave;
		ActionSave.notifyApplySave = onNotifyApplySave;
		_fApplySave = ActionSave.applySave;
		ActionSave.applySave = onApplySave;
	end
	if ActionVsDC and ActionVsDC.notifyApplyVsDC and ActionVsDC.applyVsDC then
		_fNotifyApplyVsDC = ActionVsDC.notifyApplyVsDC;
		ActionVsDC.notifyApplyVsDC = onNotifyApplyVsDC;
		_fApplyVsDC = ActionVsDC.applyVsDC;
		ActionVsDC.applyVsDC = onApplyVsDC;
	end

	-- Spell cards. PF2 spells don't go through CoreRPG's power plumbing:
	-- each action button calls SpellManager.onSpellAction, and a full cast
	-- starts with a diceless "cast" roll whose message announces the spell.
	-- That announcement becomes the power card; its rows roll through the
	-- same SpellManager entry point as the sheet.
	if SpellManager and SpellManager.onSpellAction then
		ChatCardsCore.setPowerRecordClass("spelldesc");
		ChatCardsCore.setPowerDescriptionBuilder(buildPowerDescription);
		-- NPC stat blocks store spell names in lower case ("breathe fire").
		ChatCardsCore.setPowerNameFormatter(function(sName)
			if sName == sName:lower() then
				return StringManager.capitalizeAll(sName);
			end
			return sName;
		end);
		ChatCardsCore.setPowerRowBuilder(getSpellActionRows);
		ChatCardsCore.setPowerRowGroups(_tRowGroups);
		ChatCardsCore.setPowerActionHandler({
			getIcon = getSpellActionIcon,
			getText = getSpellActionText,
			getTooltip = getSpellActionTooltip,
			perform = performSpellAction,
		});
		-- The spell's save-vs reaches each target's client through an OOB
		-- that only carries the desc; the row marker rides in it.
		ChatCardsManager.registerDescMarkTypes({ "castsave", "spellsave", "vsdc" });
		ActionsManager.registerResultHandler("cast", onSpellCastRoll);
		-- A save-vs with no target only announces the DC, in a message the
		-- d20 SAVE tag drops: it becomes a DC card instead.
		ActionsManager.registerResultHandler("spellsave", onSpellSaveRoll);
		-- The sheet's spell-name button ("use") only prints the name, through
		-- ChatManager.Message (called qualified, so the wrap is seen): the
		-- card for spells without a cast action (Bless, Heal, Tailwind).
		_fChatMessage = ChatManager.Message;
		ChatManager.Message = onChatMessage;
	end
end

--
--	ROLL CARDS (the core's generic path)
--

local _tBuilders = {};

-- Called by ChatCardsCore after the roll resolved, with the messages its
-- handler sent; returns the card's extra fields.
local _tCheckRowTypes = { skill = true, vsdc = true };

function buildRollCard(rSource, rTarget, rRoll, tMessages)
	local fBuild = _tBuilders[rRoll.sType or ""];
	if not fBuild then
		return {};
	end
	local tExtra = fBuild(rSource, rTarget, rRoll, tMessages) or {};
	if (rRoll.sDesc or ""):match("%[HERO POINT%]") then
		tExtra.tTags = tExtra.tTags or {};
		table.insert(tExtra.tTags, 1, { sText = "Hero Point", sStyle = "positive" });
	end
	ChatCardsManager.fitTagsToRow(tExtra.tTags);
	stashForReroll(rSource, rTarget, rRoll, tExtra);
	-- A power card's Check row: the total, tinted by its degree when the
	-- roll card already has one (a skill check with a DC). A check against
	-- a DC the host works out (vsdc) is written by the host alone, with its
	-- degree (onApplyVsDC): two writers would race.
	if _tCheckRowTypes[rRoll.sType or ""] and (rRoll.sType ~= "vsdc") then
		local tMark = ChatCardsManager.getRollMark(rRoll);
		if tMark then
			ChatCardsManager.sendActionResultDirect(tMark, tMark.bSecret or ChatCardsManager.isRollSecret(rRoll),
				"add", getCheckRowEntry(rRoll, tExtra.sOutcome), degreeStyle(tExtra.sOutcome or ""));
		end
	end
	return tExtra;
end


-- A Check row entry: the total, "Crit" on either critical.
function getCheckRowEntry(rRoll, sDegree)
	local sEntry = tostring(rRoll.nTotal or ActionsManager.total(rRoll));
	if (sDegree or ""):match("^Critical") then
		sEntry = sEntry .. " Crit";
	end
	return sEntry;
end

-- The text of the roll's own message (the first one its handler sent).
local function getRollMessageText(rRoll, tMessages)
	for _, msg in ipairs(tMessages or {}) do
		if (msg.text or "") ~= "" then
			return msg.text;
		end
	end
	return rRoll.sDesc or "";
end

-- "[CRITICAL SUCCESS]" (or the vsdc line's bare "CRITICAL SUCCESS") -> the
-- card's outcome words.
function readDegree(sText)
	sText = sText or "";
	for _, sDegree in ipairs({ "CRITICAL SUCCESS", "CRITICAL FAILURE", "SUCCESS", "FAILURE" }) do
		if sText:find(sDegree, 1, true) then
			return _tDegrees[sDegree];
		end
	end
	return "";
end

-- Row-group categories (ChatCardsCore.setPowerRowGroups): the action
-- nodes' resultstate values. A degree or a strike outcome names one; the
-- ranges match several.
local _tDegreeCategories = {
	["Critical Success"] = "critsuccess", ["Success"] = "success",
	["Failure"] = "failure", ["Critical Failure"] = "critfailure",
	["Critical Hit"] = "critsuccess", ["Hit"] = "success",
	["Miss"] = "failure", ["Critical Miss"] = "critfailure",
};

-- The tOutcome a row result carries (see ChatCardsManager.sendActionResult),
-- or nil when the degree is unknown or hidden.
function getDegreeOutcome(sDegree, rWho)
	local sCategory = _tDegreeCategories[sDegree or ""];
	if not sCategory then
		return nil;
	end
	local sWho = "";
	if type(rWho) == "table" then
		sWho = ChatCardsManager.getActorName(rWho) or "";
	end
	return { sCategory = sCategory, sWho = sWho };
end

_tRowGroups = {
	critsuccess = { sLabel = "Critical Success", sStyle = "positive", nOrder = 1,
		tMatch = { critsuccess = true } },
	successplus = { sLabel = "Success or better", sStyle = "positive", nOrder = 2,
		tMatch = { critsuccess = true, success = true } },
	success = { sLabel = "Success", sStyle = "positive", nOrder = 3,
		tMatch = { success = true } },
	successminus = { sLabel = "Success or worse", sStyle = "neutral", nOrder = 4,
		tMatch = { success = true, failure = true, critfailure = true } },
	failureplus = { sLabel = "Failure or better", sStyle = "neutral", nOrder = 5,
		tMatch = { critsuccess = true, success = true, failure = true } },
	failure = { sLabel = "Failure", sStyle = "negative", nOrder = 6,
		tMatch = { failure = true } },
	failureminus = { sLabel = "Failure or worse", sStyle = "negative", nOrder = 7,
		tMatch = { failure = true, critfailure = true } },
	critfailure = { sLabel = "Critical Failure", sStyle = "negative", nOrder = 8,
		tMatch = { critfailure = true } },
};

function degreeStyle(sOutcome)
	if (sOutcome or ""):match("Failure$") or (sOutcome or ""):match("Miss$") then
		return "negative";
	elseif (sOutcome or "") ~= "" then
		return "positive";
	end
	return "";
end

-- Natural 20 / natural 1 on the kept d20: they shift the degree, so they
-- earn a pill of their own.
function getNatTag(rRoll)
	for _, vDie in ipairs(rRoll.aDice or {}) do
		if (type(vDie) == "table") and not vDie.dropped and tostring(vDie.type or ""):match("d20$") then
			if vDie.result == 20 then
				return { sText = "Nat 20", sStyle = "positive" };
			elseif vDie.result == 1 then
				return { sText = "Nat 1", sStyle = "negative" };
			end
			return nil;
		end
	end
	return nil;
end

-- "[Trained]" and friends, as written by the skill/save/init roll builders.
function getProficiency(sDesc)
	for sProf in (sDesc or ""):gmatch("%[(%a+)%]") do
		sProf = sProf:sub(1, 1):upper() .. sProf:sub(2):lower();
		if _tProficiencies[sProf] then
			return sProf;
		end
	end
	return nil;
end

-- "[TRAITS attack, auditory]" -> { "Attack", "Auditory" }.
function getTraits(sDesc)
	local tTraits = {};
	local sTraits = (sDesc or ""):match("%[TRAITS ([^%]]*)%]");
	for _, sTrait in ipairs(StringManager.splitByPattern(sTraits or "", ",", true)) do
		sTrait = StringManager.trim(sTrait);
		-- Imported records have them in capitals.
		if not sTrait:find("%l") then
			sTrait = sTrait:lower();
		end
		if sTrait ~= "" then
			-- Capitalize words, not units: "Thrown 10 ft.", "Deadly d10".
			table.insert(tTraits, (sTrait:gsub("(%a)([%w]*)", function(sFirst, sRest)
				local sWord = sFirst .. sRest;
				if sWord:match("^d%d") or (sWord == "ft") then
					return sWord;
				end
				return sFirst:upper() .. sRest;
			end)));
		end
	end
	return tTraits;
end

-- "[DC 5]" style degree changers from SKILLRESULT/SAVERESULT effects.
function getDegreeEffectTag(sText)
	local sChange = (sText or ""):match("%[%s*([%+%-]?%d+) DEGREE OF SUCCESS EFFECT");
	if sChange then
		local nChange = tonumber(sChange) or 0;
		return { sText = string.format("Degree %+d", nChange), sStyle = (nChange > 0) and "positive" or "negative" };
	end
	return nil;
end

-- The roll's modifier itemized: the source's own bonus, then the bracketed
-- adjustments the ruleset wrote into the desc ([EFFECTS +2], MAP, range).
-- Dice effects ("[EFFECTS 1d4+2]") are listed but not subtracted: their
-- dice are separate from nMod.
function buildModBreakdown(rRoll, sSourceLabel, sExtraText)
	local sText = (rRoll.sDesc or "") .. " " .. (sExtraText or "");
	local tSegments = {};
	local nListed = 0;
	local function add(sLabel, sValue)
		local nValue = tonumber(sValue);
		local sShown = sValue;
		if nValue then
			nListed = nListed + nValue;
			sShown = string.format("%+d", nValue);
		end
		table.insert(tSegments, {
			sText = sLabel .. " " .. sShown,
			sStyle = sShown:match("^%-") and "negative" or "positive",
		});
	end
	for sValue in sText:gmatch("%[EFFECTS ([^%]]+)%]") do
		add("Effects", StringManager.trim(sValue));
	end
	local sMAP = sText:match("%[MULTI ATK #%d: ([%+%-]?%d+)%]");
	if not sMAP then
		-- PC sheet Attack 2/3 store the total with MAP baked in and only
		-- say "[ATTACK #2 (M)]": derive the standard penalty.
		local nOrder = tonumber(sText:match("^%[ATTACK #(%d)") or sText:match("^%[CM #(%d)") or "");
		if nOrder and (nOrder > 1) then
			local nStep = sText:match("%[AGILE%]") and 4 or 5;
			sMAP = tostring(-nStep * math.min(nOrder - 1, 2));
		end
	end
	if sMAP then
		add("MAP", sMAP);
	end
	local sRange = sText:match("%[RANGE ([%+%-]?%d+)%]");
	if sRange then
		add("Range", sRange);
	end
	local sVolley = sText:match("%[VOLLEY ([%+%-]?%d+)%]");
	if sVolley then
		add("Volley", sVolley);
	end
	-- The modifier box's entries (CoreRPG appends "[Flanking +2, Test -1]",
	-- a bare "+2" for the free adjustment). Only brackets where every part
	-- is "label ±n" with a lowercase letter in the label: the ruleset's own
	-- tags are upper case ("[RANGE -2]").
	for sBracket in sText:gmatch("%[([^%[%]]+)%]") do
		local tParts = {};
		local bStack = true;
		for sPart in (sBracket .. ","):gmatch("([^,]*),") do
			sPart = StringManager.trim(sPart);
			local sLabel, sValue = sPart:match("^(.-)%s*([%+%-]%d+)$");
			if not sLabel or ((sLabel ~= "") and not sLabel:match("%l")) then
				bStack = false;
				break;
			end
			table.insert(tParts, { sLabel = (sLabel ~= "") and sLabel or "Modifier", sValue = sValue });
		end
		if bStack and (#tParts > 0) then
			for _, tPart in ipairs(tParts) do
				add(tPart.sLabel, tPart.sValue);
			end
		end
	end
	if ((sSourceLabel or "") == "") then
		sSourceLabel = "Base";
	end
	table.insert(tSegments, 1, { sText = string.format("%s %+d", sSourceLabel, (rRoll.nMod or 0) - nListed) });
	return ChatCardsManager.encodeTags(tSegments);
end

-- The label after a roll's leading tags: "[SKILL] Athletics [Trained]" ->
-- "Athletics", "[ATTACK #2 (M)] Longsword[Spell]" -> "Longsword".
function getRollLabel(sDesc)
	local s = (sDesc or ""):match("^([^\r\n]*)") or "";
	s = s:gsub("^%[[^%]]*%]%s*", "");
	s = s:gsub("%[[^%]]*%]", "");
	return StringManager.trim(s);
end

-- A defense value players may read on a card: their own side's. NPC AC and
-- DCs stay with the GM, as in the ruleset's own chat.
function isDefensePublic(rTarget)
	return (type(rTarget) == "table") and ActorManager.isFaction(rTarget, "friend");
end

-- Fields only the GM may see go out as a private update to the card the
-- builder is about to send (the update waits if it outruns the card).
function revealToGM(tExtra, tGMOnly)
	if next(tGMOnly) == nil then
		return;
	end
	tExtra.sCardId = tExtra.sCardId or ChatCardsManager.nextCardId();
	ChatCardsManager.sendCardFieldsUpdate(tExtra.sCardId, tGMOnly, true);
end

-- Card id for a roll the host finishes (see onNotifyApplySave).
local function takeCardMark(sDesc)
	local sId = (sDesc or ""):match("%[" .. CARD_TAG .. " ([^%]]+)%]");
	if not sId then
		return nil, sDesc;
	end
	return sId, ((sDesc or ""):gsub("%s*%[" .. CARD_TAG .. " [^%]]+%]", ""));
end

-- Attack and combat maneuver: the degree is rRoll.sResult (only against a
-- target; untargeted attacks have no outcome in PF2 either).
_tBuilders.attack = function(rSource, rTarget, rRoll)
	local sDesc = rRoll.sDesc or "";
	local sLabel = getRollLabel(sDesc);
	local sTitle;
	if sDesc:match("^%[CM") then
		sTitle = "Combat Maneuver";
	elseif rRoll.bSpell or sDesc:match("%[Spell%]") then
		sTitle = "Spell Attack";
	else
		local sRange = sDesc:match("^%[ATTACK[^%]]-%((%u)%)%]");
		sTitle = (sRange == "R") and "Ranged Strike" or ((sRange == "M") and "Melee Strike" or "Strike");
	end

	local nDefense = nil;
	if _tLastDefense and (_tLastDefense.rRoll == rRoll) then
		nDefense = _tLastDefense.nDefense;
	end
	local tExtra = {
		sTitle = sTitle,
		sOutcome = _tStrikeOutcomes[rRoll.sResult or ""] or "",
		sMods = buildModBreakdown(rRoll, sLabel, table.concat(rRoll.aMessages or {}, " ")),
		tTags = {},
	};
	-- What players may see follows the ruleset: the target's AC only when
	-- it is on their side, the outcome only as SHRR allows. The GM's copy
	-- gets the rest through a private update (see revealToGM).
	local tGMOnly = {};
	if rTarget then
		local sName = "Target: " .. ChatCardsManager.getActorName(rTarget);
		tExtra.sLine1 = sName;
		if nDefense then
			local sAC = sName .. " (AC " .. nDefense .. ")";
			local sFormula = ChatCardsManager.buildDiceFormula(rRoll.aDice, rRoll.nMod or 0) .. " vs " .. nDefense;
			if isDefensePublic(rTarget) then
				tExtra.sLine1 = sAC;
				tExtra.sFormula = sFormula;
			else
				tGMOnly.sLine1 = sAC;
				tGMOnly.sFormula = sFormula;
			end
		end
		if (tExtra.sOutcome ~= "") and not ActionsManager.getShowResultToPlayer(rSource, rTarget) then
			tGMOnly.sOutcome = tExtra.sOutcome;
			tExtra.sOutcome = "";
		end
	end
	revealToGM(tExtra, tGMOnly);

	local tNat = getNatTag(rRoll);
	if tNat then
		table.insert(tExtra.tTags, tNat);
	end
	for _, tSituation in ipairs(_tAttackSituations) do
		if sDesc:match(tSituation.sPattern) then
			table.insert(tExtra.tTags, { sText = tSituation.sText, sStyle = tSituation.sStyle });
		end
	end
	local sMissChance = table.concat(rRoll.aMessages or {}, " "):match("%[MISS CHANCE DC (%d+)%]");
	if sMissChance then
		table.insert(tExtra.tTags, { sText = "Flat Check DC " .. sMissChance, sStyle = "negative" });
	end
	local tSeen = {};
	for _, tTag in ipairs(tExtra.tTags) do
		tSeen[tTag.sText:lower()] = true;
	end
	for _, sTrait in ipairs(getTraits(sDesc)) do
		local sKey = sTrait:lower();
		if _tStrikeTraits[sKey:match("^(%a+)")] and not tSeen[sKey] then
			tSeen[sKey] = true;
			table.insert(tExtra.tTags, { sText = sTrait });
		end
	end

	if (rRoll.sCCWeapon or "") ~= "" then
		tExtra.tActions = { ACTION_STRIKE_DAMAGE .. ":" .. rRoll.sCCWeapon };
	end

	-- A power card's Attack row (phase 2's spell cards): total + degree.
	local sEntry = tostring(rRoll.nTotal or 0);
	if rRoll.sResult == "crit" then
		sEntry = sEntry .. " Crit";
	end
	ChatCardsManager.sendActionResult(rRoll, "add", sEntry, degreeStyle(tExtra.sOutcome),
		getDegreeOutcome(tExtra.sOutcome, rTarget));
	return tExtra;
end
_tBuilders.grapple = _tBuilders.attack;
_tBuilders.critconfirm = _tBuilders.attack;

-- The concealed/hidden flat check a hit triggers: it decides whether the
-- hit stands.
_tBuilders.misschance = function(rSource, rTarget, rRoll, tMessages)
	local sText = getRollMessageText(rRoll, tMessages);
	local sDC = sText:match("%[MISS CHANCE DC (%d+)%]") or "";
	local sWhy = (sDC == "5") and "Concealed" or ((sDC == "11") and "Hidden" or "");
	local sOutcome = "";
	if sText:match("%[MISS%]%s*$") then
		sOutcome = "Miss";
	elseif sText:match("%[CRITICAL%]%s*$") then
		sOutcome = "Critical Hit";
	elseif sText:match("%[HIT%]%s*$") then
		sOutcome = "Hit";
	end
	return {
		sTitle = "Flat Check",
		sLine1 = StringManager.trim("DC: " .. sDC .. ((sWhy ~= "") and (" (" .. sWhy .. ")") or "")),
		sLine2 = getRollLabel(rRoll.sDesc),
		sOutcome = sOutcome,
		bNoModLine = true,
	};
end

-- Skill and Perception checks; the DC (GM's action DC or the party sheet's)
-- is rRoll.nTarget, the degree is in the message.
_tBuilders.skill = function(rSource, rTarget, rRoll, tMessages)
	local sText = getRollMessageText(rRoll, tMessages);
	local sSkill = getRollLabel(rRoll.sDesc);
	local tExtra = {
		sTitle = ((sSkill ~= "") and sSkill or "Skill") .. " Check",
		sMods = buildModBreakdown(rRoll, sSkill),
		tTags = {},
	};
	if tonumber(rRoll.nTarget) then
		tExtra.sLine1 = "DC: " .. rRoll.nTarget;
		tExtra.sOutcome = readDegree(sText);
	end
	addCheckTags(tExtra.tTags, rRoll, sText);
	return tExtra;
end

function addCheckTags(tTags, rRoll, sText)
	local tNat = getNatTag(rRoll);
	if tNat then
		table.insert(tTags, tNat);
	end
	local sProf = getProficiency(rRoll.sDesc);
	if sProf then
		table.insert(tTags, { sText = sProf });
	end
	if (rRoll.sDesc or ""):match("%[ASSURANCE%]") then
		table.insert(tTags, { sText = "Assurance" });
	end
	if (rRoll.sDesc or ""):match("%[ASSIST%]") then
		table.insert(tTags, { sText = "Assist" });
	end
	local tDegree = getDegreeEffectTag(sText);
	if tDegree then
		table.insert(tTags, tDegree);
	end
end

-- Initiative: rolled with a skill (Perception by default).
_tBuilders.init = function(rSource, rTarget, rRoll)
	local sSkill = (rRoll.sDesc or ""):match("%[SKILL:([^%]]+)%]") or "Perception";
	local tExtra = {
		sTitle = "Initiative",
		sMods = buildModBreakdown(rRoll, sSkill),
		tTags = {},
	};
	addCheckTags(tExtra.tTags, rRoll, "");
	return tExtra;
end

-- Ability checks (party sheet): the DC is shown by the ruleset too.
_tBuilders.ability = function(rSource, rTarget, rRoll, tMessages)
	local sText = getRollMessageText(rRoll, tMessages);
	local sAbility = getRollLabel(rRoll.sDesc);
	local tExtra = {
		sTitle = ((sAbility ~= "") and sAbility or "Ability") .. " Check",
		sMods = buildModBreakdown(rRoll, sAbility),
		tTags = {},
	};
	if tonumber(rRoll.nTarget) then
		tExtra.sLine1 = "DC: " .. rRoll.nTarget;
		tExtra.sOutcome = readDegree(sText);
	end
	addCheckTags(tExtra.tTags, rRoll, sText);
	return tExtra;
end

-- Saving throws. The roller knows the DC when the save was rolled against
-- one it was handed (a spell's save-vs); with "players roll PC saves" (PCRL)
-- only the host has it. Either way the host has the last word (Evasion,
-- SAVERESULT effects, the basic save's damage), so a targeted save's card
-- is filed under the id onNotifyApplySave minted and finished by
-- onApplySave.
_tBuilders.save = function(rSource, rTarget, rRoll, tMessages)
	local sText = getRollMessageText(rRoll, tMessages);
	local sSave = getRollLabel(rRoll.sDesc);
	local tExtra = {
		sTitle = ((sSave ~= "") and sSave or "Saving") .. " Save",
		sMods = buildModBreakdown(rRoll, sSave),
		sCardId = rRoll.sCCCardId,
		tTags = {},
	};
	local nDC = tonumber(rRoll.nTarget);
	local sVs = "";
	local rCaster = ActorManager.resolveActor(rRoll.sSource);
	if rCaster then
		sVs = "vs " .. ChatCardsManager.getActorName(rCaster);
	end
	if nDC then
		-- The ruleset never prints a save's DC: players read their own
		-- side's, an NPC's stays with the GM even when the degree is public
		-- (as on skill actions).
		local sDC = StringManager.trim("DC: " .. nDC .. " " .. sVs);
		if not rCaster or isDefensePublic(rCaster) then
			tExtra.sLine1 = sDC;
		else
			tExtra.sLine1 = sVs;
			revealToGM(tExtra, { sLine1 = sDC });
		end
		-- With results hidden from players (SHRR) the degree waits for the
		-- host's update, which then reaches the GM only.
		if ActionsManager.getShowResultToPlayer(rSource, rCaster) then
			tExtra.sOutcome = _tDegrees[rRoll.sSaveResult or ""] or "";
		end
	elseif sVs ~= "" then
		tExtra.sLine1 = sVs;
	end
	local sSaveDesc = rRoll.sSaveDesc or "";
	local tNat = getNatTag(rRoll);
	if tNat then
		table.insert(tExtra.tTags, tNat);
	end
	if sSaveDesc:match("%[BASIC%]") or sSaveDesc:match("%[HALF ON SAVE%]") then
		table.insert(tExtra.tTags, { sText = "Basic" });
	end
	local sProf = getProficiency(rRoll.sDesc);
	if sProf then
		table.insert(tExtra.tTags, { sText = sProf });
	end
	for _, sTrait in ipairs(getTraits(sSaveDesc)) do
		table.insert(tExtra.tTags, { sText = sTrait });
	end

	-- A power card's Save row: each target's total, tinted by its degree
	-- (green = saved), "Crit" on either critical. Kept from players when
	-- the ruleset would hide the result.
	local tMark = ChatCardsManager.getRollMark(rRoll);
	if tMark then
		local sDegree = _tDegrees[rRoll.sSaveResult or ""] or tExtra.sOutcome or "";
		local sEntry = tostring(rRoll.nTotal or ActionsManager.total(rRoll));
		if sDegree:match("^Critical") then
			sEntry = sEntry .. " Crit";
		end
		local bSecret = tMark.bSecret or ChatCardsManager.isRollSecret(rRoll)
			or not ActionsManager.getShowResultToPlayer(rSource, rCaster);
		ChatCardsManager.sendActionResultDirect(tMark, bSecret, "add", sEntry, degreeStyle(sDegree),
			getDegreeOutcome(sDegree, rSource));
	end
	return tExtra;
end

-- Skill actions against a DC (Demoralize, Trip, Recall Knowledge...): the
-- host works out the DC from the target's defense, so the outcome comes in
-- its update (onApplyVsDC).
_tBuilders.vsdc = function(rSource, rTarget, rRoll)
	local sDesc = rRoll.sDesc or "";
	local sTitle = rRoll.sAbilityTitle or "";
	if sTitle == "" then
		sTitle = StringManager.trim(sDesc:match("^([^%[]*)") or "");
	end
	local sVs = sDesc:match("%[([^%]]- vs%. [^%]]+)%]");
	local sSkill = rRoll.sSourceAction or (sDesc:match("%[SKILL%]%s*([^%[]+)") or "");
	sSkill = StringManager.capitalizeAll(StringManager.trim(sSkill));
	local tExtra = {
		sTitle = (sTitle ~= "") and StringManager.capitalizeAll(sTitle) or "Skill Action",
		sMods = buildModBreakdown(rRoll, sSkill),
		sCardId = rRoll.sCCCardId,
		tTags = {},
	};
	if (type(rTarget) == "table") then
		tExtra.sLine1 = "Target: " .. ChatCardsManager.getActorName(rTarget);
	elseif sVs and sVs:lower():match("vs%.%s*fixed$") then
		-- A fixed DC (Treat Wounds): the host's update writes "DC: 15".
		tExtra.sLine1 = "";
	elseif sVs then
		tExtra.sLine1 = StringManager.capitalize(sVs):gsub(" vs%. (%l)", function(c) return " vs. " .. c:upper(); end);
	end
	addCheckTags(tExtra.tTags, rRoll, "");
	if sDesc:match("%[MULTI ATK") then
		table.insert(tExtra.tTags, { sText = "MAP", sStyle = "negative" });
	end
	-- Traits fill what is left of one row of pills.
	for _, sTrait in ipairs(getTraits(sDesc)) do
		if #tExtra.tTags >= MAX_CHECK_TAGS then
			break;
		end
		table.insert(tExtra.tTags, { sText = sTrait });
	end
	return tExtra;
end

-- Flat checks: persistent damage's recovery (DC 15, or the effect's) and
-- NPC automation lines.
_tBuilders.flatcheck = function(rSource, rTarget, rRoll, tMessages)
	local sText = getRollMessageText(rRoll, tMessages);
	local sDesc = rRoll.sDesc or "";
	local sDC = sDesc:match("%[DC:(%d+)%]") or "";
	-- What the check is for: the bracket that names it, skipping the
	-- check's own markers.
	local sFor = "";
	for sBracket in sDesc:gmatch("%[([^%]]+)%]") do
		if not sBracket:match("^on ") and (sBracket ~= "FLAT CHECK") and not sBracket:match("^DC:") then
			sFor = sBracket;
			break;
		end
	end
	if sDesc:match("^Persistent") then
		sFor = sFor:gsub("^PERS:%s*", "");
		sFor = "Persistent damage" .. ((sFor ~= "") and (": " .. sFor) or "");
	end
	local sOutcome = readDegree(sText:match("vs%. %[%d+%](.*)$") or sText);
	local tExtra = {
		sTitle = "Flat Check",
		sLine1 = (sDC ~= "") and ("DC: " .. sDC) or "",
		sLine2 = sFor,
		sOutcome = sOutcome,
		bNoModLine = true,
		tTags = {},
	};
	if (rRoll.sEffectNode or "") ~= "" and (degreeStyle(sOutcome) == "positive") then
		table.insert(tExtra.tTags, { sText = "Ends", sStyle = "positive" });
	end
	return tExtra;
end

-- "1 → 0" in pills (the ruleset writes "1->0").
ARROW = " \226\134\146 ";

-- Recovery checks (dying PCs): DC 10 + dying, the dying value moves by the
-- degree, and reaching 0 stabilizes with one more wounded.
_tBuilders.recovery = function(rSource, rTarget, rRoll, tMessages)
	local sText = getRollMessageText(rRoll, tMessages);
	local tExtra = {
		sTitle = "Recovery Check",
		sLine1 = sText:match("vs%. DC:(%d+)") and ("DC: " .. sText:match("vs%. DC:(%d+)")) or "",
		sOutcome = readDegree(sText:match("RESULT = (.*)$") or ""),
		bNoModLine = true,
		tTags = {},
	};
	local sFrom, sTo = sText:match("%[DYING: (%d+)%->(%d+)%]");
	if sFrom then
		local bBetter = (tonumber(sTo) or 0) < (tonumber(sFrom) or 0);
		table.insert(tExtra.tTags, { sText = "Dying " .. sFrom .. ARROW .. sTo, sStyle = bBetter and "positive" or "negative" });
	end
	if sText:match("%[STABLE%]") then
		table.insert(tExtra.tTags, { sText = "Stable", sStyle = "positive" });
	end
	local sWFrom, sWTo = sText:match("%[WOUNDED (%d+)%->(%d+)%]");
	if sWFrom then
		table.insert(tExtra.tTags, { sText = "Wounded " .. sWFrom .. ARROW .. sWTo, sStyle = "negative" });
	end
	if sText:match("%[DEAD!%]") then
		table.insert(tExtra.tTags, { sText = "Dead!", sStyle = "negative" });
	end
	return tExtra;
end

--
--	ATTACK DEFENSE
--

function onGetDefenseValue(rAttacker, rDefender, rRoll, ...)
	local nDefense, nAtkEffects, nDefEffects, nMissChance, bFlatCheckSecret = _fGetDefenseValue(rAttacker, rDefender, rRoll, ...);
	if nDefense and (type(rRoll) == "table") then
		-- onAttack adds the defender's DEF effects on top before comparing.
		_tLastDefense = { rRoll = rRoll, nDefense = nDefense + (nDefEffects or 0) };
	end
	return nDefense, nAtkEffects, nDefEffects, nMissChance, bFlatCheckSecret;
end

--
--	HOST-RESOLVED ROLLS (saves, skill actions vs DC)
--

-- The roller's side: mint the card's id and let it ride the desc the
-- notify OOB carries to the host. onSave calls this before our card goes
-- out (the builder runs after the resolve), so the id is on the roll by
-- then.
function onNotifyApplySave(rSource, rRoll, ...)
	if type(rRoll) ~= "table" then
		return _fNotifyApplySave(rSource, rRoll, ...);
	end
	rRoll.sCCCardId = ChatCardsManager.nextCardId();
	local sDesc = rRoll.sDesc;
	rRoll.sDesc = (sDesc or "") .. " [" .. CARD_TAG .. " " .. rRoll.sCCCardId .. "]";
	local bOK, vError = pcall(_fNotifyApplySave, rSource, rRoll, ...);
	rRoll.sDesc = sDesc;
	if not bOK then
		error(vError, 0);
	end
end

-- Run fApply with the result lines it outputs captured (not consumed).
local function captureResultLines(fApply, ...)
	local tLines = {};
	local fOutput = ActionsManager.outputResult;
	ActionsManager.outputResult = function(bTower, rSource, rTarget, msgGM, msgPlayer, ...)
		table.insert(tLines, { sText = (msgGM or {}).text or "", bTower = bTower, rSource = rSource, rTarget = rTarget });
		return fOutput(bTower, rSource, rTarget, msgGM, msgPlayer, ...);
	end;
	local bOK, vError = pcall(fApply, ...);
	ActionsManager.outputResult = fOutput;
	if not bOK then
		error(vError, 0);
	end
	return tLines;
end

-- The update reaches whoever the ruleset shows the result line to: the GM
-- for dice-tower rolls or when results are hidden from players (SHRR).
local function isResultSecret(tLine)
	if tLine.bTower then
		return true;
	end
	return not ActionsManager.getShowResultToPlayer(tLine.rSource, tLine.rTarget);
end

-- What an activity's degree means, as the ruleset prints it after the check
-- when the action is set to show its result text: the activity's text for
-- the degree, a critical one falling back to its plain degree.
local _tResultFields = {
	["CRITICAL SUCCESS"] = { "critsuccess", "success" },
	["SUCCESS"] = { "success" },
	["FAILURE"] = { "failure" },
	["CRITICAL FAILURE"] = { "critfailure", "failure" },
};
function getActivityResultText(sActionNodeName, sDegree)
	local nodeAction = ((sActionNodeName or "") ~= "") and DB.findNode(sActionNodeName);
	local tFields = _tResultFields[StringManager.trim(sDegree or "")];
	if not nodeAction or not tFields or (DB.getValue(nodeAction, "showresulttext", 0) ~= 1) then
		return nil;
	end
	for _, sField in ipairs(tFields) do
		local sText = DB.getValue(nodeAction, "..." .. sField, "");
		if sText ~= "" then
			return StringManager.trim(convertActionText(ChatCardsCore.flattenFormattedText(sText)));
		end
	end
	return nil;
end

-- The host's side of a save: run the ruleset's resolution, then rewrite the
-- roller's card with the final degree and what it means for damage.
function onApplySave(rSource, rOrigin, rAction, ...)
	local sCardId;
	if type(rAction) == "table" then
		sCardId, rAction.sDesc = takeCardMark(rAction.sDesc);
	end
	if not sCardId then
		return _fApplySave(rSource, rOrigin, rAction, ...);
	end
	local tLines = captureResultLines(_fApplySave, rSource, rOrigin, rAction, ...);
	local tLine = tLines[1];
	if not tLine then
		return;
	end
	local sText = tLine.sText;
	local tTags = {};
	if sText:match("%[IMPROVED EVASION%]") then
		table.insert(tTags, { sText = "Improved Evasion", sStyle = "positive" });
	elseif sText:match("%[EVASION%]") then
		table.insert(tTags, { sText = "Evasion", sStyle = "positive" });
	end
	local tDegree = getDegreeEffectTag(sText);
	if tDegree then
		table.insert(tTags, tDegree);
	end
	if sText:match("%[NO DAMAGE%]") then
		table.insert(tTags, { sText = "No Damage", sStyle = "positive" });
	elseif sText:match("%[HALF DAMAGE%]") then
		table.insert(tTags, { sText = "Half Damage", sStyle = "positive" });
	elseif sText:match("%[DOUBLE DAMAGE%]") then
		table.insert(tTags, { sText = "Double Damage", sStyle = "negative" });
	end
	local tFields = {
		sOutcome = _tDegrees[rAction.sSaveResult or ""] or readDegree(sText),
		sAddTags = ChatCardsManager.encodeTags(tTags),
		sResult1 = getActivityResultText(rAction.sActionNodeName, rAction.sSaveResult),
	};
	ChatCardsManager.sendCardFieldsUpdate(sCardId, tFields, isResultSecret(tLine));
end

function onNotifyApplyVsDC(rSource, rTarget, rRoll, bSecret, sAttackType, sDesc, ...)
	if type(rRoll) ~= "table" then
		return _fNotifyApplyVsDC(rSource, rTarget, rRoll, bSecret, sAttackType, sDesc, ...);
	end
	rRoll.sCCCardId = ChatCardsManager.nextCardId();
	return _fNotifyApplyVsDC(rSource, rTarget, rRoll, bSecret, sAttackType,
		(sDesc or "") .. " [" .. CARD_TAG .. " " .. rRoll.sCCCardId .. "]", ...);
end

function onApplyVsDC(rSource, rTarget, rRoll, bSecret, sAttackType, sDesc, ...)
	local sCardId;
	sCardId, sDesc = takeCardMark(sDesc);
	if type(rRoll) == "table" then
		local _, sRollDesc = takeCardMark(rRoll.sDesc);
		rRoll.sDesc = sRollDesc;
	end
	if not sCardId then
		return _fApplyVsDC(rSource, rTarget, rRoll, bSecret, sAttackType, sDesc, ...);
	end
	-- applyVsDC keeps the DC it works out in a local: catch it on its way
	-- into getd20CheckResult.
	local nDC = nil;
	local fCheckResult = GameSystem.getd20CheckResult;
	GameSystem.getd20CheckResult = function(nFirstDie, nTotal, nDefense, ...)
		nDC = tonumber(nDefense);
		return fCheckResult(nFirstDie, nTotal, nDefense, ...);
	end
	local bOk, tLines = pcall(captureResultLines, _fApplyVsDC, rSource, rTarget, rRoll, bSecret, sAttackType, sDesc, ...);
	GameSystem.getd20CheckResult = fCheckResult;
	if not bOk then
		error(tLines, 0);
	end
	local tLine = tLines[1];
	if not tLine then
		return;
	end
	-- The degree closes the line, unbracketed.
	local sDegree = tLine.sText:match("%]%s*([%u%s]+)$") or "";
	local tFields = { sOutcome = readDegree(sDegree) };
	if type(rRoll) == "table" then
		tFields.sResult1 = getActivityResultText(rRoll.sActionNodeName, sDegree);
	end
	local bSecretResult = bSecret or isResultSecret(tLine);
	-- The power card's Check row: the total again, now in its degree's
	-- colour (replacing the plain entry the roller's client sent).
	local tMark = (type(rRoll) == "table") and ChatCardsManager.getRollMark(rRoll) or nil;
	if tMark then
		-- The total as the host's line states it: ActionVsDC writes it
		-- right after the desc, before any degree-effect note or target
		-- ("... [25] -> [at Arabus] CRITICAL SUCCESS"), so it is the first
		-- bare number in brackets. The host's copy of the roll may not add
		-- up the same.
		local sTotal = tLine.sText:match("%[(%-?%d+)%]");
		local sEntry = sTotal and getCheckRowEntry({ nTotal = tonumber(sTotal) }, tFields.sOutcome)
			or getCheckRowEntry(rRoll, tFields.sOutcome);
		ChatCardsManager.sendActionResultDirect(tMark, tMark.bSecret or bSecretResult,
			"set", sEntry, degreeStyle(tFields.sOutcome), getDegreeOutcome(tFields.sOutcome, rTarget));
	end
	if nDC and (type(rTarget) ~= "table") then
		-- A fixed DC, the activity's own: public.
		tFields.sLine1 = "DC: " .. nDC;
	elseif nDC and (type(rTarget) == "table") then
		local sDefense = (type(rRoll) == "table") and (rRoll.sTargetDefense or "") or "";
		sDefense = (sDefense ~= "") and (StringManager.capitalize(sDefense) .. " ") or "";
		local sLine1 = "Target: " .. ChatCardsManager.getActorName(rTarget) .. " (" .. sDefense .. "DC " .. nDC .. ")";
		-- An NPC's DC is the GM's even when the degree is public.
		if bSecretResult or isDefensePublic(rTarget) then
			tFields.sLine1 = sLine1;
		else
			ChatCardsManager.sendCardFieldsUpdate(sCardId, { sLine1 = sLine1 }, true);
		end
	end
	local tDegree = getDegreeEffectTag(tLine.sText);
	if tDegree then
		tFields.sAddTags = ChatCardsManager.encodeTags({ tDegree });
	end
	ChatCardsManager.sendCardFieldsUpdate(sCardId, tFields, bSecretResult);
end

--
--	DAMAGE AND HEALING
--

-- "[TYPE: slashing,critical (1d8+4=6)]" -> { sTypes = "slashing,critical", nTotal = 6 }.
function getDamageInstances(sDesc)
	local tInstances = {};
	for sTypes, sTotal in (sDesc or ""):gmatch("%[TYPE: ([^%(%]]-)%s*%([^%)]*=(%-?%d+)%)%]") do
		table.insert(tInstances, { sTypes = StringManager.trim(sTypes), nTotal = tonumber(sTotal) or 0 });
	end
	return tInstances;
end

-- "slashing,critical" -> "Slashing (critical)"; "fire,spell" -> "Fire".
local _tHiddenTypes = { spell = true, magic = true, magical = true, nonmagical = true };
function formatDamageTypes(sTypes)
	local tParts = {};
	for _, sType in ipairs(StringManager.splitByPattern(sTypes or "", ",", true)) do
		sType = StringManager.trim(sType);
		if (sType ~= "") and not _tHiddenTypes[sType] then
			table.insert(tParts, sType);
		end
	end
	if #tParts == 0 then
		return "Untyped";
	end
	local sMain = StringManager.capitalizeAll(table.remove(tParts, 1));
	if #tParts > 0 then
		sMain = sMain .. " (" .. table.concat(tParts, ", ") .. ")";
	end
	return sMain;
end

-- The card goes out BEFORE the original resolves (that applies the damage
-- on the host), once per roll: the ruleset resolves a multi-target roll
-- once per target, printing it for the first only.
--
--	CARD BUTTONS
--

-- Roll Damage on a Strike card: the weapon's own damage roll, as its sheet
-- button builds it. The ruleset keeps a critical hit's state for the
-- target, so the roll comes out critical by itself.
ACTION_STRIKE_DAMAGE = "pf2_strikedamage";
_fWeaponAttackStructures = nil;
_fAttackGetRoll = nil;
_fDamageGetRoll = nil;
local _tDamageFromCard = nil;

function onWeaponAttackStructures(nodeWeapon, ...)
	local rActor, rAttack = _fWeaponAttackStructures(nodeWeapon, ...);
	if (type(rAttack) == "table") and nodeWeapon then
		rAttack.sCCWeapon = DB.getPath(nodeWeapon);
	end
	return rActor, rAttack;
end

function onAttackGetRoll(rActor, rAction, ...)
	local rRoll = _fAttackGetRoll(rActor, rAction, ...);
	if (type(rRoll) == "table") and (type(rAction) == "table") and rAction.sCCWeapon then
		rRoll.sCCWeapon = rAction.sCCWeapon;
	end
	return rRoll;
end

function onDamageGetRoll(rActor, rAction, ...)
	local rRoll = _fDamageGetRoll(rActor, rAction, ...);
	if (type(rRoll) == "table") and _tDamageFromCard then
		rRoll.sCCFromCard = _tDamageFromCard.sCardId;
		rRoll.sCCFromSpec = _tDamageFromCard.sSpec;
	end
	_tDamageFromCard = nil;
	return rRoll;
end

local function getCardActor(tData)
	local sNode = tData and tData.sActorNode or "";
	return (sNode ~= "") and ActorManager.resolveActor(sNode) or nil;
end

-- The attacker's owner (or the GM), on a hit, or when the outcome is kept
-- from this client (it cannot tell, and the button must not tell it).
function isStrikeDamageAvailable(tData, sPath)
	if ((sPath or "") == "") or not DB.findNode(sPath) then
		return false;
	end
	local rActor = getCardActor(tData);
	if not rActor then
		return false;
	end
	if not Session.IsHost then
		local nodeActor = ActorManager.getCreatureNode(rActor);
		if not (nodeActor and DB.isOwner(nodeActor)) then
			return false;
		end
	end
	local sOutcome = tData.sOutcome or "";
	return (sOutcome == "") or (sOutcome == "Hit") or (sOutcome == "Critical Hit");
end

function rollStrikeDamage(tData, sPath)
	local nodeWeapon = DB.findNode(sPath or "");
	if not nodeWeapon then
		return false;
	end
	local rActor, rDamage = CharManager.getWeaponDamageRollStructures(nodeWeapon);
	if not rDamage then
		return false;
	end
	-- The ruleset marks a critical hit per target and clears the marks at
	-- the attacker's next attack roll: the card's own outcome decides, so
	-- the order the buttons are pressed in does not. A hidden outcome
	-- leaves the ruleset's marks alone.
	local sOutcome = tData.sOutcome or "";
	if (sOutcome ~= "") and ActionAttackCore then
		ActionAttackCore.clearCritState(rActor);
		if sOutcome == "Critical Hit" then
			for _, rTarget in ipairs(TargetingManager.getFullTargets(rActor) or {}) do
				ActionAttackCore.setCritState(rActor, rTarget);
			end
		end
	end
	_tDamageFromCard = { sCardId = tData.sCardId or "", sSpec = ACTION_STRIKE_DAMAGE .. ":" .. sPath };
	ActionDamage.performRoll(nil, rActor, rDamage);
	_tDamageFromCard = nil;
end

-- A result dragged off a card was modified when it was rolled: modDamage and
-- modHeal would add the source's effects (Rage's +3) a second time on the
-- drop, and the modifier stack on top. The result handlers rebuild the
-- damage clauses from the desc's [TYPE: ...] tags, so nothing else is lost.
function onApplyModifiers(rSource, rTarget, rRoll, ...)
	if rRoll and rRoll.sChatCardsRedrop then
		return false;
	end
	return _fApplyModifiers(rSource, rTarget, rRoll, ...);
end

-- One roll, several targets: its handler runs once per target and only
-- knows that one. The names travel with the roll, for its single card.
-- Combatants hidden in the tracker are left out: players read the card.
function onHandleResolution(rRoll, rSource, aTargets, ...)
	if rRoll and aTargets and (#aTargets > 1) then
		local tNames = {};
		for _, rTarget in ipairs(aTargets) do
			if not CombatManager.isCTHidden(ActorManager.getCTNode(rTarget)) then
				table.insert(tNames, ChatCardsManager.getActorName(rTarget));
			end
		end
		rRoll.sCCTargets = table.concat(tNames, ", ");
	end
	return _fHandleResolution(rRoll, rSource, aTargets, ...);
end

function onDamageRoll(rSource, rTarget, rRoll)
	if (rRoll.sType == "damage") and not rRoll.sChatCardsRedrop
			and (not rTarget or ((rTarget.nOrder or 1) == 1)) then
		sendDamageCard(rSource, rTarget, rRoll, false);
		if (rRoll.sCCFromCard or "") ~= "" then
			local bCrit = (rRoll.sDesc or ""):match("%[CRITICAL%]");
			ChatCardsManager.sendCardActionDone(rRoll.sCCFromCard, rRoll.sCCFromSpec,
				(bCrit and "Critical damage " or "Damage ") .. tostring(rRoll.nTotal or ActionsManager.total(rRoll)),
				"", ChatCardsManager.isRollSecret(rRoll));
		end
	end
	ActionDamage.onDamage(rSource, rTarget, rRoll);
end

function onHealRoll(rSource, rTarget, rRoll)
	if (rRoll.sType == "heal") and not rRoll.sChatCardsRedrop
			and (not rTarget or ((rTarget.nOrder or 1) == 1)) then
		sendDamageCard(rSource, rTarget, rRoll, true);
	end
	ActionHeal.onHeal(rSource, rTarget, rRoll);
end

function sendDamageCard(rSource, rTarget, rRoll, bHeal)
	-- What the ruleset prints: the modifier/multiplier bookkeeping tags out.
	local sDesc = (rRoll.sDesc or ""):gsub(" %[MOD:[^%]]*%]", ""):gsub(" %[MULT:[^%]]*%]", "");
	local sLabel = getRollLabel(sDesc);
	local sFormula = ChatCardsManager.buildDiceFormula(rRoll.aDice, rRoll.nMod or 0);
	local sTotal = tostring(rRoll.nTotal or ActionsManager.total(rRoll));
	local bCritical = sDesc:match("%[CRITICAL%]") and true or false;

	local sTitle, sOutcome;
	local tTags = {};
	if bHeal then
		local sHealType = rRoll.healtype or "";
		if sHealType == "temp" or sDesc:match("%[TEMP%]") then
			sTitle, sOutcome = "Temporary HP", "Temp HP";
		elseif sHealType == "shield" or sDesc:match("%[SHIELD%]") then
			sTitle, sOutcome = "Shield Repair", "Repair";
		else
			sTitle, sOutcome = "Healing", "Healing";
		end
		table.insert(tTags, { sText = sOutcome, sStyle = "positive" });
	else
		sTitle = bCritical and "Critical Damage" or "Damage";
		sOutcome = "Damage";
		if bCritical then
			table.insert(tTags, { sText = "Critical", sStyle = "negative" });
		end
		local sDeadly = sDesc:match("%[DEADLY ([^%]]+)%]");
		if sDeadly then
			table.insert(tTags, { sText = "Deadly " .. sDeadly });
		end
		local sFatal = sDesc:match("%[FATAL ([^%]]+)%]");
		if sFatal then
			table.insert(tTags, { sText = "Fatal " .. sFatal });
		end
		if sDesc:match("%[HALF%]") then
			table.insert(tTags, { sText = "Half", sStyle = "positive" });
		end
		if sDesc:match("%[NORMAL%]") then
			table.insert(tTags, { sText = "Not Critical" });
		end
		-- Persistent damage is taken out of the roll and applied to the
		-- target as an effect when the damage lands.
		for sPers in ("|" .. (rRoll.sPERSEffects or "")):gmatch("|%s*PERS:%s*([^|]+)") do
			table.insert(tTags, { sText = "Persistent " .. StringManager.trim(sPers), sStyle = "negative" });
		end
	end

	-- Per-type totals ride the modifier line ("Slashing 9 · Slashing
	-- (critical) 6"), like an itemized attack bonus.
	local tSegments = {};
	for _, tInstance in ipairs(getDamageInstances(sDesc)) do
		table.insert(tSegments, { sText = formatDamageTypes(tInstance.sTypes) .. " " .. tInstance.nTotal,
			sType = formatDamageTypes(tInstance.sTypes), sTotal = tostring(tInstance.nTotal) });
	end
	-- A single type adds up to the card's total: just its name, as a pill.
	if (#tSegments == 1) and (tSegments[1].sTotal == sTotal) then
		table.insert(tTags, { sText = tSegments[1].sType });
		tSegments = {};
	end

	local tPortrait = ChatCardsManager.getActorPortrait(rSource);
	local tCard = {
		sCardType = bHeal and "heal" or "damage",
		sName = ChatCardsManager.getActorName(rSource, rRoll.sUser),
		sActorNode = rSource and ActorManager.getCreatureNodeName(rSource) or "",
		sSub = rRoll.sUser or "Gamemaster",
		sTitle = sTitle,
		sFormula = sFormula,
		sDice = ChatCardsManager.encodeDiceResults(rRoll.aDice),
		sLine2 = StringManager.trim(sLabel .. " " .. sFormula),
		sMods = (#tSegments > 0) and ChatCardsManager.encodeTags(tSegments) or "",
		sTotal = sTotal,
		sOutcome = sOutcome,
		sIconAsset = tPortrait.sIconAsset,
		sTokenAsset = tPortrait.sTokenAsset,
		sIsGM = (not rSource and Session.IsHost) and "1" or "",
		sTags = ChatCardsManager.encodeTags(tTags),
		-- Draggable result, like the native chat entry: the desc carries
		-- the [TYPE: ...] instances and [CRITICAL]/[HALF] the drop's apply
		-- reads.
		sRollType = rRoll.sType,
		sRollDesc = sDesc,
		sRollMod = tostring(rRoll.nMod or 0),
		sRollClauses = rRoll.sClauseData or "",
	};
	local sTargets = rRoll.sCCTargets or "";
	if sTargets:find(", ", 1, true) then
		tCard.sLine1 = "Targets: " .. sTargets;
	elseif sTargets ~= "" then
		tCard.sLine1 = "Target: " .. sTargets;
	elseif rTarget and not rRoll.sCCTargets then
		tCard.sLine1 = "Target: " .. ChatCardsManager.getActorName(rTarget);
	end
	ChatCardsManager.sendCardOOB(tCard, ChatCardsManager.isRollSecret(rRoll));
	ChatCardsManager.sendActionResult(rRoll, "set", sTotal, "");
end

--
--	APPLIED DAMAGE / HEALING
--

local _tApplyKinds = {
	["Damage"] = { sVerb = "takes", sUnit = "damage" },
	["Shared Damage"] = { sVerb = "takes", sUnit = "shared damage" },
	["Heal"] = { sVerb = "recovers", sUnit = "HP" },
	["Temporary hit points"] = { sVerb = "gains", sUnit = "temporary HP" },
	["Fast healing"] = { sVerb = "recovers", sUnit = "HP", sNote = "Fast healing" },
	["Regeneration"] = { sVerb = "recovers", sUnit = "HP", sNote = "Regeneration" },
};

-- Notifications of the apply message, as chips (in this order of
-- importance; the card shows four) or note lines.
local _tApplyChips = {
	{ sToken = "SHIELD DESTROYED", sText = "Shield Destroyed", sStyle = "negative" },
	{ sToken = "SHIELD BROKEN", sText = "Shield Broken", sStyle = "negative" },
	{ sToken = "IMMUNITY", sText = "Immune", sStyle = "positive" },
	{ sToken = "RESISTED", sText = "Resisted", sStyle = "positive" },
	{ sToken = "PARTIALLY RESISTED", sText = "Resisted", sStyle = "positive" },
	{ sToken = "WEAKNESS", sText = "Weakness", sStyle = "negative" },
	{ sToken = "NO DAMAGE", sText = "No Damage", sStyle = "positive" },
	{ sToken = "HALF", sText = "Half (save)", sStyle = "positive" },
	{ sToken = "DOUBLE", sText = "Double (save)", sStyle = "negative" },
	{ sToken = "SHIELDBLOCK", sText = "Shield Block", sStyle = "positive" },
	{ sToken = "SHIELD ABSORBED", sText = "Shield absorbed", sStyle = "positive" },
	{ sToken = "SHIELD PARTIALLY ABSORBED", sText = "Shield absorbed", sStyle = "positive" },
	{ sToken = "TEMP HP ABSORBED", sText = "Temp HP absorbed", sStyle = "positive" },
	{ sToken = "TEMP HP PARTIALLY ABSORBED", sText = "Temp HP absorbed", sStyle = "positive" },
	{ sToken = "NOT WOUNDED", sText = "Not wounded" },
	{ sToken = "NOT APPLIED", sText = "Not applied" },
};
local _tStatusStyles = {
	Dying = "negative", Dead = "negative", Destroyed = "negative", Critical = "negative", Heavy = "negative",
	Healthy = "positive",
};

function formatApplyMessage(msg, sText)
	-- "Damage [12] ->\r[to Goblin]\r[RESISTED]..." (GM) or "Damage ->\r[to
	-- Goblin]" (players' short copy).
	local sKind, sAmount = sText:match("^([%a ]-)%s*%[([^%]]+)%]%s*%->");
	if not sKind then
		sKind = sText:match("^([%a ]-)%s*%->");
	end
	local tKind = sKind and _tApplyKinds[StringManager.trim(sKind)];
	if not tKind then
		return false;
	end
	local sTarget, sRest = sText:match("%->%s*%[to ([^%]]+)%]%s*(.*)$");
	if not sTarget then
		return false;
	end

	local tTokens = {};
	for sToken in (sRest or ""):gmatch("%[([^%]]+)%]") do
		table.insert(tTokens, sToken);
	end
	local tSeen = {};
	local tTags = {};
	local tLines = {};
	if tKind.sNote then
		table.insert(tLines, tKind.sNote);
	end
	for _, tChip in ipairs(_tApplyChips) do
		for _, sToken in ipairs(tTokens) do
			if (sToken == tChip.sToken) and not tSeen[tChip.sText] then
				tSeen[tChip.sText] = true;
				table.insert(tTags, { sText = tChip.sText, sStyle = tChip.sStyle });
			end
		end
	end
	for _, sToken in ipairs(tTokens) do
		local sStatus = sToken:match("^STATUS: (.+)$");
		local sShieldHP = sToken:match("^SHIELD HP: (.+)$");
		local sExcess = sToken:match("^EXCESS %(Ignored%): (%d+)$");
		local sEffects = sToken:match("^EFFECTS (.+)$");
		local sAlly = sToken:match("^SHIELDBLOCKALLY %- (.+)$");
		if sStatus then
			-- The status leads the chips: it is what the table reacts to.
			table.insert(tTags, 1, { sText = sStatus, sStyle = _tStatusStyles[sStatus:match("^(%a+)") or ""] });
		elseif sShieldHP then
			table.insert(tLines, "Shield HP: " .. sShieldHP);
		elseif sExcess then
			table.insert(tLines, sExcess .. " excess damage");
		elseif sEffects then
			table.insert(tLines, "Effects " .. sEffects);
		elseif sAlly then
			table.insert(tLines, "Shield Block by " .. sAlly);
		end
	end
	-- Chips beyond the row's four become note lines rather than vanish.
	while #tTags > 4 do
		table.insert(tLines, table.remove(tTags).sText);
	end

	local tCard = { sTarget = sTarget, sVerb = tKind.sVerb, sAmount = "", sOf = "" };
	local nAmount = sAmount and tonumber(sAmount:match("^(%d+)"));
	if not nAmount then
		tCard.sVerb = tKind.sVerb .. " " .. tKind.sUnit;
	elseif (nAmount == 0) and (tKind.sUnit == "damage") then
		tCard.sAmount = "no damage";
	else
		tCard.sAmount = sAmount .. " " .. tKind.sUnit;
		tCard.sTone = (tKind.sVerb == "takes") and "negative" or "positive";
	end
	tCard.sNotes = table.concat(tLines, "\n");
	tCard.sTags = ChatCardsManager.encodeTags(tTags);
	-- A PC brought to 0 HP: the ruleset leaves the Dying value to the table,
	-- so the card offers it (1, 2 from a critical hit, plus Wounded).
	if tKind.sUnit == "damage" then
		local nodeCT = findCTByName(sTarget);
		local rTarget = nodeCT and ActorManager.resolveActor(nodeCT);
		if rTarget and ActorManager.isPC(rTarget) and isAtZeroHP(rTarget) then
			local bCritical = (sRest or ""):match("CRITICAL") ~= nil;
			local nDying = bCritical and 2 or 1;
			tCard.sActorNode = ActorManager.getCreatureNodeName(rTarget);
			tCard.sAction = ACTION_APPLY_DYING .. ":" .. nDying;
			-- What happened, first: why the card offers Dying, and its value.
			local nodeChar = ActorManager.getCreatureNode(rTarget);
			local nWounded = nodeChar and DB.getValue(nodeChar, "hp.wounded", 0) or 0;
			-- Non-breaking spaces keep "Dying 1." from splitting at a wrap.
			local NB = "\194\160";
			local sWhy = "Down to 0" .. NB .. "HP and unconscious: Dying" .. NB .. nDying
				.. (bCritical and (" (critical" .. NB .. "hit)") or "");
			if nWounded > 0 then
				sWhy = sWhy .. " + Wounded" .. NB .. nWounded .. " = Dying" .. NB .. (nDying + nWounded);
			end
			tCard.sNotes = sWhy .. "." .. ((tCard.sNotes ~= "") and ("\n" .. tCard.sNotes) or "");
		end
	end
	-- The players' copy without amount, under the roll's own card: nothing
	-- new to say, unless it brings a button.
	if not nAmount and (#tTokens == 0) and not tCard.sAction
			and ChatCardsManager.isAppliedByShownRoll(sTarget, tKind.sVerb == "takes") then
		return true;
	end
	ChatCardsManager.addCard("chatcard_applied", tCard);
	return true;
end

-- The combatant a message names (the CT numbers duplicate names).
function findCTByName(sName)
	sName = StringManager.trim(sName or "");
	for _, nodeCT in pairs(CombatManager.getCombatantNodes and CombatManager.getCombatantNodes() or {}) do
		if DB.getValue(nodeCT, "name", "") == sName then
			return nodeCT;
		end
	end
	return nil;
end

function isAtZeroHP(rActor)
	local nodeCT = ActorManager.getCTNode(rActor);
	if not nodeCT then
		return false;
	end
	local nTotal = DB.getValue(nodeCT, "hptotal", 0);
	if nTotal == 0 then
		nTotal = DB.getValue(nodeCT, "hp", 0);
	end
	return (nTotal > 0) and (DB.getValue(nodeCT, "wounds", 0) >= nTotal);
end

--
--	HERO POINT REROLL (the card's radial menu)
--

-- A PC's check, kept on the client that rolled it (by its card id) so the
-- card can throw it again: the roll as resolved, with its modifiers and
-- target, which ActionsManager.roll throws without running the modifier
-- handlers a second time.
local _tRerollTypes = { attack = true, skill = true, save = true, vsdc = true, ability = true, init = true };
local _tRerollStash = {};
local _tRerollOrder = {};
local MAX_REROLL_STASH = 50;

function stashForReroll(rSource, rTarget, rRoll, tExtra)
	if not (_tRerollTypes[rRoll.sType or ""] and rSource and ActorManager.isPC(rSource)) then
		return;
	end
	if (tExtra.sCardId or "") == "" then
		tExtra.sCardId = ChatCardsManager.nextCardId();
	end
	_tRerollStash[tExtra.sCardId] = {
		rSource = rSource, rTarget = rTarget, rRoll = UtilityManager.copyDeep(rRoll),
	};
	table.insert(_tRerollOrder, tExtra.sCardId);
	if #_tRerollOrder > MAX_REROLL_STASH then
		_tRerollStash[table.remove(_tRerollOrder, 1)] = nil;
	end
end

local function getHeroPoints(rActor)
	local nodeChar = rActor and ActorManager.getCreatureNode(rActor);
	return nodeChar and DB.getValue(nodeChar, "hero", 0) or 0, nodeChar;
end

function isHeroRerollAvailable(tData)
	local tStash = _tRerollStash[tData.sCardId or ""];
	if not tStash or tStash.bUsed then
		return false;
	end
	-- Offered whatever the PC's Hero Points: the menu is built when the
	-- card is drawn, and points change afterwards. The selection checks.
	local _, nodeChar = getHeroPoints(tStash.rSource);
	return nodeChar and (Session.IsHost or DB.isOwner(nodeChar)) or false;
end

-- Spends the point as the sheet does (its message, one point less) and
-- throws the check again, fresh dice, same everything else.
function heroReroll(tData)
	local tStash = _tRerollStash[tData.sCardId or ""];
	if not tStash or tStash.bUsed then
		return;
	end
	local nHero, nodeChar = getHeroPoints(tStash.rSource);
	if nHero <= 0 then
		ChatCardsManager.addCard("chatcard_system", {
			sText = ActorManager.getDisplayName(nodeChar) .. " has no Hero Points.",
		});
		return;
	end
	tStash.bUsed = true;
	DB.setValue(nodeChar, "hero", "number", nHero - 1);
	Comm.deliverChatMessage({
		font = "msgfont", icon = "heropoints",
		text = string.format("%s %s Hero Point", ActorManager.getDisplayName(nodeChar),
			Interface.getString("char_text_using_heropoints")),
	});

	local rRoll = UtilityManager.copyDeep(tStash.rRoll);
	local aDice = {};
	for _, vDie in ipairs(rRoll.aDice or {}) do
		local sType = (type(vDie) == "table") and vDie.type or vDie;
		if sType and not ((type(vDie) == "table") and vDie.dropped) then
			table.insert(aDice, sType);
		end
	end
	rRoll.aDice = aDice;
	rRoll.nTotal = nil;
	rRoll.sResult = nil;
	rRoll.sSaveResult = nil;
	rRoll.nTarget = nil;
	rRoll.sCCCardId = nil;
	rRoll.sCCMark = nil;
	rRoll.sDesc = (rRoll.sDesc or ""):gsub("%s*%[CCCARD [^%]]*%]", ""):gsub("%s*%[CCMARK [^%]]*%]", "")
		.. " [HERO POINT]";
	ActionsManager.roll(tStash.rSource, tStash.rTarget, rRoll);
end

--
--	EFFECTS IN PLAIN WORDS
--

-- The effect cards show what an effect means at the table; its code stays
-- in the combat tracker. Conditions (Player Core), by name without
-- hyphens; "N" stands for the condition's value.
local _tConditionMeanings = {
	blinded = "can't see: everything is hidden to them, -4 status penalty to Perception checks",
	broken = "the item can't be used for its normal function",
	clumsy = "-N status penalty to Dexterity-based checks and DCs, including AC, Reflex saves and ranged attacks",
	concealed = "anything targeting them needs a DC 5 flat check",
	confused = "off-guard, attacks or moves at random and can't use reactions",
	controlled = "another creature decides their actions",
	dazzled = "everything is concealed to them",
	dead = "dead",
	deafened = "can't hear: -2 status penalty to Perception checks, DC 5 flat check for auditory actions",
	doomed = "dies at Dying 4 minus N",
	drained = "-N status penalty to Constitution-based checks, loses N HP per level",
	dying = "unconscious and near death; dies at Dying 4",
	encumbered = "clumsy 1 and a -10-foot penalty to all Speeds",
	enfeebled = "-N status penalty to Strength-based rolls and DCs, including melee attacks and damage",
	fascinated = "-2 status penalty to Perception and skill checks; can't use concentrate actions unrelated to the fascination",
	fatigued = "-1 status penalty to AC and saves; can't use exploration activities",
	fleeing = "must spend their actions getting away from the source",
	frightened = "-N status penalty to all checks and DCs; drops by 1 at the end of each turn",
	grabbed = "off-guard and immobilized; manipulate actions need a DC 5 flat check",
	hidden = "their position is known but they can't be seen (DC 11 flat check to target them)",
	immobilized = "can't use actions with the move trait",
	invisible = "can't be seen by those without see invisibility",
	observed = "in plain view",
	offguard = "-2 circumstance penalty to AC",
	flatfooted = "-2 circumstance penalty to AC",
	paralyzed = "off-guard and can't act, except Recall Knowledge and purely mental actions",
	petrified = "turned to stone: can't act or sense anything",
	prone = "off-guard and -2 circumstance penalty to attack rolls; can only Crawl or Stand",
	quickened = "gains 1 extra action at the start of each turn",
	restrained = "off-guard and immobilized; can only try to Escape or Force Open",
	sickened = "-N status penalty to all checks and DCs; can't willingly ingest anything",
	slowed = "loses N actions at the start of each turn",
	stunned = "loses N actions",
	stupefied = "-N status penalty to Intelligence-, Wisdom- and Charisma-based checks and DCs; DC 5 + N flat check to cast spells",
	unconscious = "can't act; blinded, off-guard and -4 status penalty to AC, Perception and Reflex saves",
	undetected = "their location is unknown",
	unnoticed = "nobody is aware of them",
	wounded = "Dying goes up by N more when knocked out",
	friendly = "attitude: friendly",
	helpful = "attitude: helpful",
	hostile = "attitude: hostile",
	indifferent = "attitude: indifferent",
	unfriendly = "attitude: unfriendly",
};
local _tConditionLabels = { offguard = "Off-Guard", flatfooted = "Flat-Footed" };

-- Bonus tags: what they modify.
local _tBonusTargets = {
	ATK = "attack rolls", AC = "AC", SAVE = "saving throws", FORT = "Fortitude saves",
	REF = "Reflex saves", WILL = "Will saves", SKILL = "skill checks", INIT = "initiative",
	DMG = "damage", HEAL = "healing", ABIL = "ability checks",
	STR = "Strength checks", DEX = "Dexterity checks", CON = "Constitution checks",
	INT = "Intelligence checks", WIS = "Wisdom checks", CHA = "Charisma checks",
};
local _tBonusTypes = { circumstance = true, item = true, proficiency = true, status = true };
local _tCovers = {
	COVER = "standard cover: +2 circumstance bonus to AC, Reflex saves and Stealth",
	LCOVER = "lesser cover: +1 circumstance bonus to AC",
	GCOVER = "greater cover: +4 circumstance bonus to AC, Reflex saves and Stealth",
};

local function signedWords(nValue, sType, sTarget)
	local sKind = (nValue < 0) and "penalty" or "bonus";
	local sAmount = ((nValue < 0) and "-" or "+") .. math.abs(nValue);
	return sAmount .. ((sType ~= "") and (" " .. sType) or "") .. " " .. sKind .. " to " .. sTarget;
end

-- "ATK: 1 status", "SKILL: -2 circumstance, stealth", "DMG: 1d6 fire",
-- "RESIST: 5 fire", "IMMUNE: poison" -> words, or nil when unknown.
local function describeTag(sTag, sRest)
	local tWords = {};
	for sWord in sRest:gmatch("[^%s,]+") do
		table.insert(tWords, sWord);
	end
	if _tCovers[sTag] and (sRest == "") then
		return _tCovers[sTag];
	end
	if sTag == "CONC" and (sRest == "") then
		return "concealed: " .. _tConditionMeanings.concealed;
	end
	if (sTag == "RESIST") or (sTag == "WEAK") or (sTag == "VULN") then
		local sN = tWords[1] and tWords[1]:match("^%d+$");
		local sWhat = table.concat(tWords, " ", sN and 2 or 1);
		local sKind = (sTag == "RESIST") and "resistance" or "weakness";
		if sWhat == "" then
			return nil;
		end
		return sKind .. (sN and (" " .. sN) or "") .. " to " .. sWhat;
	end
	if sTag == "IMMUNE" then
		return (sRest ~= "") and ("immune to " .. sRest) or nil;
	end
	if sTag == "PCROLL" then
		-- "PCROLL: reflex {BASIC}{TRAITS:...}{ID:1}": a save the player owes.
		local sSave = (sRest:match("^(%a+)") or ""):lower();
		if not _tSaveLabels[sSave] then
			return nil;
		end
		-- Once rolled, the ruleset keeps it with the result, for the damage.
		local sResult = sRest:match("RES:%s*([%a ]+)");
		if sResult then
			-- The roll may have been a secret one.
			if not Session.IsHost then
				return _tSaveLabels[sSave] .. " save rolled";
			end
			return _tSaveLabels[sSave] .. " save: " .. sResult:lower();
		end
		return "must roll a " .. _tSaveLabels[sSave] .. " save";
	end
	if (sTag == "FHEAL") or (sTag == "REGEN") then
		local sN = sRest:match("^(%d+)$");
		return sN and (((sTag == "FHEAL") and "fast healing " or "regeneration ") .. sN) or nil;
	end
	local sTarget = _tBonusTargets[sTag];
	if not sTarget or not tWords[1] then
		return nil;
	end
	local sValue = table.remove(tWords, 1);
	local sType, tFilters = "", {};
	for _, sWord in ipairs(tWords) do
		if _tBonusTypes[sWord:lower()] and (sType == "") then
			sType = sWord:lower();
		else
			table.insert(tFilters, sWord);
		end
	end
	local sFilters = table.concat(tFilters, " ");
	if sValue:match("^[+-]?%d*d%d+") then
		-- Dice: extra damage or healing ("+1d6 fire damage").
		if (sTag ~= "DMG") and (sTag ~= "HEAL") then
			return nil;
		end
		local sDice = sValue:gsub("^%+", "");
		return "+" .. sDice .. ((sType ~= "") and (" " .. sType) or "")
			.. ((sFilters ~= "") and (" " .. sFilters) or "") .. " " .. sTarget;
	end
	local nValue = tonumber(sValue);
	if not nValue then
		return nil;
	end
	if (sTag == "SKILL") and (sFilters ~= "") then
		return signedWords(nValue, sType, StringManager.capitalizeAll(sFilters) .. " checks");
	end
	local s = signedWords(nValue, sType, sTarget);
	if sFilters ~= "" then
		s = s .. " (" .. sFilters .. ")";
	end
	return s;
end

-- "Frightened: 1", "Prone", "PERS: 1d6 fire" -> label, meaning (or nil).
local function describeCondition(sClause)
	local sBase, sValue = sClause:match("^([%a%-]+)%s*:%s*(.-)%s*$");
	if not sBase then
		sBase, sValue = sClause:match("^([%a%-]+)%s*(%d*)$");
	end
	if not sBase then
		return nil;
	end
	if sBase:upper() == "PERS" then
		return "Persistent Damage", (sValue ~= "") and (sValue .. " persistent damage at the end of each turn; DC 15 flat check to end it") or nil;
	end
	local sKey = sBase:lower():gsub("%-", "");
	local sMeaning = _tConditionMeanings[sKey];
	if not sMeaning then
		return nil;
	end
	if (sValue ~= "") and not sValue:match("^%d+$") then
		return nil;
	end
	local nValue = tonumber(sValue);
	if sMeaning:find("N", 1, true) then
		sMeaning = sMeaning:gsub("%-N ", "-" .. (nValue or 1) .. " "):gsub("N more", (nValue or 1) .. " more")
			:gsub("loses N actions", "loses " .. (nValue or 1) .. ((nValue or 1) == 1 and " action" or " actions"))
			:gsub("4 minus N", tostring(4 - (nValue or 1))):gsub("5 %+ N", tostring(5 + (nValue or 1)))
			:gsub("N HP", (nValue or 1) .. " HP");
	end
	local sLabel = _tConditionLabels[sKey] or StringManager.capitalize(sBase:lower());
	if nValue then
		sLabel = sLabel .. " " .. nValue;
	end
	return sLabel, sMeaning;
end

-- The describer (ChatCardsManager.setEffectDescriber): the effect's name
-- and what it does. A clause it doesn't understand (custom tags) leaves
-- only the name, or the whole string when the effect has no name.
--   "Bless; ATK: 1 status"  -> "Bless", "+1 status bonus to attack rolls."
--   "Frightened: 2"         -> "Frightened 2", "-2 status penalty to ..."
--   "Prone; Grabbed"        -> "Prone, Grabbed", "Prone: ...; Grabbed: ..."
--   "ATK: 1 status"         -> "+1 status bonus to attack rolls"
function describeEffect(sEffect, bNameOnly)
	sEffect = StringManager.trim((sEffect or ""):gsub("%*$", ""));
	if sEffect == "" then
		return nil;
	end
	local sName = nil;
	local tConditions, tMeanings = {}, {};
	local bUnknown = false;
	local nClause = 0;
	for sClause in (sEffect .. ";"):gmatch("([^;]*);") do
		sClause = StringManager.trim(sClause);
		if sClause ~= "" then
			nClause = nClause + 1;
			local sLabel, sMeaning = describeCondition(sClause);
			if sLabel and sMeaning then
				table.insert(tConditions, sLabel);
				table.insert(tMeanings, { sLabel = sLabel, sText = sMeaning });
			else
				local sTag, sRest = sClause:match("^(%u+)%s*:%s*(.-)%s*$");
				if not sTag then
					sTag, sRest = sClause:match("^(%u+)$"), "";
				end
				local sWords = sTag and describeTag(sTag, sRest);
				if sWords then
					table.insert(tMeanings, { sText = sWords });
				elseif (nClause == 1) and not sClause:find(":", 1, true) then
					sName = sClause;
				else
					bUnknown = true;
				end
			end
		end
	end
	if bUnknown then
		return sName or sEffect, "";
	end
	if not sName then
		if #tConditions == 0 then
			-- Rules tags only: their words are the name.
			local tWords = {};
			for _, t in ipairs(tMeanings) do
				table.insert(tWords, t.sText);
			end
			local sWords = table.concat(tWords, "; ");
			return sWords:sub(1, 1):upper() .. sWords:sub(2), "";
		end
		sName = table.concat(tConditions, ", ");
	end
	if bNameOnly then
		return sName, "";
	end
	-- A lone condition that is the name needs no label before its meaning.
	local bLabels = (#tMeanings > 1) or (sName ~= (tMeanings[1] and tMeanings[1].sLabel));
	-- One line per condition; plain modifiers share a line.
	local tLines, tPlain = {}, {};
	for _, t in ipairs(tMeanings) do
		if bLabels and t.sLabel then
			table.insert(tLines, t.sLabel .. ": " .. t.sText .. ".");
		else
			table.insert(tPlain, t.sText);
		end
	end
	if #tPlain > 0 then
		local sPlain = table.concat(tPlain, "; ");
		table.insert(tLines, 1, sPlain:sub(1, 1):upper() .. sPlain:sub(2) .. ".");
	end
	return sName, table.concat(tLines, "\n");
end

--
--	PLAYERS ROLL THEIR OWN SAVES (PCRL)
--

-- With PCRL on, a save the GM calls for is not rolled for the target: it
-- gets a "PCROLL: reflex {BASIC}{TRAITS:...}{ID:n}" effect, which the
-- player's own save roll picks up and the host resolves against the DC it
-- keeps. The effect's notice becomes a prompt card: who must roll what,
-- against which power, with the save button for the PC's owner (and GM).
CARD_PCROLL = "pf2_pcroll";
ACTION_PCROLL = "pf2_pcrollsave";
_fSetPCRollData = nil;
local _tPCRollNames = {};
_tSaveLabels = { fortitude = "Fortitude", reflex = "Reflex", will = "Will" };

-- The ruleset keeps the power's name in a table of its own: caught here
-- (host) by the id it hands out.
function onSetPCRollData(sName, ...)
	local sId = _fSetPCRollData(sName, ...);
	if sId then
		_tPCRollNames[tostring(sId)] = sName;
	end
	return sId;
end

function formatPCRollNotice(msg, sText)
	local sEffect = sText:match("%['(PCROLL:[^']*)'%]");
	if not sEffect then
		return false;
	end
	if not Session.IsHost then
		return true;
	end
	local sSave = (sEffect:match("^PCROLL:%s*(%a+)") or ""):lower();
	local sId = sEffect:match("{ID:([^}]*)}") or "";
	local sTarget = sText:match("%[to ([^%]]+)%]") or "";
	local nodeCT = findCTByName(sTarget);
	if (sSave == "") or not nodeCT then
		return false;
	end
	local rTarget = ActorManager.resolveActor(nodeCT);
	-- The button shares the pills' row: only Basic, which changes what the
	-- save does (the save card shows the traits).
	local tTags = {};
	if sEffect:match("{BASIC}") then
		table.insert(tTags, { sText = "Basic" });
	end
	local sPower = _tPCRollNames[sId];
	ChatCardsManager.sendCardOOB({
		sCardType = CARD_PCROLL,
		sCardId = ChatCardsManager.nextCardId(),
		sTarget = sTarget,
		sVerb = "must roll a",
		sAmount = (_tSaveLabels[sSave] or StringManager.capitalize(sSave)) .. " save",
		sOf = sPower and (" against " .. StringManager.capitalizeAll(sPower)) or "",
		sNotes = "",
		sTags = ChatCardsManager.encodeTags(tTags),
		sActorNode = rTarget and ActorManager.getCreatureNodeName(rTarget) or "",
		sAction = ACTION_PCROLL .. ":" .. sSave .. ":" .. sId,
	}, false);
	return true;
end

local function getPCRollTarget(tData)
	local sNode = tData and tData.sActorNode or "";
	return (sNode ~= "") and ActorManager.resolveActor(sNode) or nil;
end

-- Still pending while the target's effect with this id has no result: the
-- ruleset keeps the effect after the save, with "[RES:SUCCESS]" added for
-- the damage that follows.
local function hasPCRollEffect(rActor, sId)
	for _, tComp in ipairs(EffectManager.getCompsDataByTag(rActor, "PCROLL") or {}) do
		local sRemainder = tComp.sRemainder or "";
		if sRemainder:find("{ID:" .. sId .. "}", 1, true) and not sRemainder:find("[RES:", 1, true) then
			return true;
		end
	end
	return false;
end

function isPCRollAvailable(tData, sArg)
	local rActor = getPCRollTarget(tData);
	local sId = (sArg or ""):match(":(.*)$") or "";
	if not rActor or not hasPCRollEffect(rActor, sId) then
		return false;
	end
	local nodeActor = ActorManager.getCreatureNode(rActor);
	return Session.IsHost or (nodeActor and DB.isOwner(nodeActor)) or false;
end

function isPCRollDone(tData, sArg)
	local rActor = getPCRollTarget(tData);
	local sId = (sArg or ""):match(":(.*)$") or "";
	return rActor and not hasPCRollEffect(rActor, sId) or false;
end

-- The ruleset's own save roll, which finds the PCROLL effect by save type.
function rollPCRollSave(tData, sArg)
	local rActor = getPCRollTarget(tData);
	local sSave = (sArg or ""):match("^(%a+)");
	if not (rActor and sSave) then
		return false;
	end
	ActionSave.performRoll(nil, rActor, sSave);
	return "Save rolled";
end

--
--	DYING AND RECOVERY BUTTONS
--

ACTION_APPLY_DYING = "pf2_applydying";
ACTION_RECOVERY = "pf2_recovery";

local function getCardPC(tData)
	local sNode = tData and tData.sActorNode or "";
	local rActor = (sNode ~= "") and ActorManager.resolveActor(sNode) or nil;
	if not (rActor and ActorManager.isPC(rActor)) then
		return nil;
	end
	return rActor, ActorManager.getCreatureNode(rActor);
end

local function canActFor(nodeChar)
	return Session.IsHost or (nodeChar and DB.isOwner(nodeChar)) or false;
end

-- Dying n from the card plus the PC's Wounded value.
local function getDyingValue(nodeChar, sArg)
	return (tonumber(sArg) or 1) + DB.getValue(nodeChar, "hp.wounded", 0);
end

function getApplyDyingLabel(tData, sArg)
	local _, nodeChar = getCardPC(tData);
	return "Apply Dying " .. (nodeChar and getDyingValue(nodeChar, sArg) or (tonumber(sArg) or 1));
end

function isApplyDyingAvailable(tData)
	local _, nodeChar = getCardPC(tData);
	return nodeChar and canActFor(nodeChar) and (DB.getValue(nodeChar, "hp.dying", 0) == 0) or false;
end

function isDyingApplied(tData)
	local _, nodeChar = getCardPC(tData);
	return nodeChar and (DB.getValue(nodeChar, "hp.dying", 0) > 0) or false;
end

-- The Dying value onto the sheet, and Unconscious, which comes with it.
function applyDying(tData, sArg)
	local rActor, nodeChar = getCardPC(tData);
	if not nodeChar then
		return false;
	end
	local nDying = getDyingValue(nodeChar, sArg);
	DB.setValue(nodeChar, "hp.dying", "number", nDying);
	if not EffectManager.hasEffect(rActor, "Unconscious") then
		EffectManager.addEffect("", "", ActorManager.getCTNode(rActor), { sName = "Unconscious", nDuration = 0 }, true);
	end
	return "Dying " .. nDying .. " applied", "negative";
end

-- On a dying PC's turn: the recovery check, the ruleset's own roll.
function isRecoveryAvailable(tData)
	local _, nodeChar = getCardPC(tData);
	return nodeChar and canActFor(nodeChar) and (DB.getValue(nodeChar, "hp.dying", 0) > 0) or false;
end

function rollRecovery(tData)
	local rActor, nodeChar = getCardPC(tData);
	if not nodeChar then
		return false;
	end
	ActionRecovery.performRoll(nil, rActor, nodeChar);
	return "Recovery check rolled";
end

--
--	SYSTEM NOTICES
--

-- "[TURN] Valeros - SPEED: 25 [SPEED EFFECTS -10]" (+ the RSHE effect
-- lines): the core's turn sentence, with the speed after it.
function formatTurnMessage(msg, sText)
	local sFirstLine, sRest = sText:match("^([^\r\n]*)(.*)$");
	local sTag, sName, sSpeed = (sFirstLine or ""):match("^%[([^%]]+)%]%s*(.-)%s+%-%s+SPEED: (%d+)");
	if not sTag or (sTag ~= Interface.getString("combat_tag_turn")) then
		return false;
	end
	local nodeCT = findCTByName(sName);
	local sDetail = "Speed " .. sSpeed .. " ft.";
	-- The actor's effects (the "show effects on turn" option appends one
	-- per line, in their code) by the names players know them by.
	local tNames = {};
	local tUsed = {};
	for sLine in (sRest or ""):gmatch("[^\r\n]+") do
		local sEffect = StringManager.trim(sLine);
		if sEffect ~= "" then
			table.insert(tNames, getTurnEffectName(nodeCT, sEffect, tUsed));
		end
	end
	if #tNames > 0 then
		sDetail = sDetail .. "\nEffects: " .. table.concat(tNames, ", ");
	end
	local rActor = nodeCT and ActorManager.resolveActor(nodeCT);
	ChatCardsManager.addCard(ChatCardsManager.getTurnCard(sName, sDetail, rActor));
	-- A dying PC's turn: a card with the recovery check.
	local nodeChar = rActor and ActorManager.isPC(rActor) and ActorManager.getCreatureNode(rActor);
	local nDying = nodeChar and DB.getValue(nodeChar, "hp.dying", 0) or 0;
	if nDying > 0 then
		ChatCardsManager.addCard("chatcard_applied", {
			sTarget = sName, sVerb = "is", sAmount = "Dying " .. nDying, sOf = "", sTone = "negative",
			sNotes = "Recovery check: flat DC " .. (10 + nDying),
			sTags = "",
			sActorNode = ActorManager.getCreatureNodeName(rActor),
			sAction = ACTION_RECOVERY,
		});
	end
	return true;
end

local MAX_TURN_EFFECT = 50;
-- An effect line of the turn notice ("IFT: CUSTOM(Hunt Prey Arabus)*":
-- with the "shorten effects" option only the first clause, marked '*') by
-- its display name: the character-sheet ability it comes from ("Hunt
-- Prey"), else the describer's name for it, else the line as it is.
-- Shortened lines can read alike (two effects opening with the same
-- clause): each takes the first matching effect not taken yet (tUsed).
function getTurnEffectName(nodeCT, sLine, tUsed)
	-- "(Slowed: 1)" is an effect only the GM sees, "IMMUNE: bleed*" a cut
	-- one, "Bless* [10]" one with that much time left (rounds, or its unit).
	local sCode, sTime = sLine:match("^%((.*)%)$") or sLine, "";
	local sLeft, sUnit = sCode:match("%s*%[(%d+)%s*(%a*)%]$");
	if sLeft then
		sCode = sCode:gsub("%s*%[%d+%s*%a*%]$", "");
		if sUnit == "" then
			sUnit = (sLeft == "1") and "round" or "rounds";
		end
		sTime = " (" .. sLeft .. " " .. sUnit .. ")";
	end
	sCode = sCode:gsub("%*$", "");
	for _, nodeEffect in ipairs(nodeCT and UtilityManager.getNodeSortedChildren(nodeCT, "effects") or {}) do
		local sLabel = DB.getValue(nodeEffect, "label", "");
		local sPath = DB.getPath(nodeEffect);
		if not tUsed[sPath] and (sLabel ~= "") and ((sLabel == sCode) or (sLabel:sub(1, #sCode) == sCode)) then
			tUsed[sPath] = true;
			local sCharEffect = DB.getValue(nodeEffect, "chareffectlinknode", "");
			local sName = (sCharEffect ~= "") and DB.getValue(DB.findNode(sCharEffect), "name", "") or "";
			if sName ~= "" then
				return sName .. sTime;
			end
			sCode = sLabel;
			break;
		end
	end
	local sName = describeEffect(sCode, true) or sCode;
	-- A creature's immunities and weaknesses come as one long effect: its
	-- first piece, cut as the ruleset's own notice cuts it.
	if #sName > MAX_TURN_EFFECT then
		sName = (sName:match("^([^;]+);") or sName) .. "\226\128\166";
	end
	return sName .. sTime;
end

-- Hero point awards (party sheet) and spending (double-click on the sheet).
function formatHeroPointMessage(msg, sText)
	local sGain = Interface.getString("distributed_heropoints_1");
	local sZero = Interface.getString("distributed_heropoints_0");
	local sNames;
	if (sGain ~= "") and (sText:sub(1, #sGain) == sGain) then
		sNames = StringManager.trim(sText:sub(#sGain + 1)):gsub("!$", "");
		local sVerb = sNames:find(",", 1, true) and " gain" or " gains";
		ChatCardsManager.addCard("chatcard_system", { sText = sNames .. sVerb .. " a Hero Point." });
		return true;
	end
	if (sZero ~= "") and (sText:sub(1, #sZero) == sZero) then
		sNames = StringManager.trim(sText:sub(#sZero + 1)):gsub("!$", "");
		local sVerb = sNames:find(",", 1, true) and " now have" or " now has";
		ChatCardsManager.addCard("chatcard_system", { sText = sNames .. sVerb .. " no Hero Points." });
		return true;
	end
	local sUsing = Interface.getString("char_text_using_heropoints");
	sNames = sText:match("^(.-) " .. sUsing:gsub("%p", "%%%0") .. " Hero Point$");
	if sNames then
		ChatCardsManager.addCard("chatcard_system", { sText = sNames .. " spends a Hero Point." });
		return true;
	end
	return false;
end

-- PF2's own effect notices, on the effect card: a flat check or the end of
-- a turn ending an effect ("Effect ['Frightened: 1'] -> [ENDS] [on X]"),
-- Frightened counting down ("Effect ['Frightened: 2'] [VALUE REDUCED] ->
-- ['Frightened: 1'] [on X]") and a weaker persistent damage turned away
-- ("... -> [HIGHER VALUE EXISTS]").
function formatEffectMessage(msg, sText)
	local sLabel, sEffect, sRest = sText:match("^([^%[]+)%['(.-)'%]%s*(.*)$");
	if not sLabel or (StringManager.trim(sLabel) ~= Interface.getString("effect_label")) then
		return false;
	end
	local sTarget = sRest:match("%[on ([^%]]+)%]%s*$") or "";
	local sStatus;
	local sNewValue = sRest:match("^%[VALUE REDUCED%]%s*%->%s*%['(.-)'%]");
	if sNewValue then
		sStatus = "was reduced to " .. (describeEffect(sNewValue, true) or sNewValue);
	elseif sRest:match("^%->%s*%[ENDS%]") then
		sStatus = "ended";
	elseif sRest:match("^%->%s*%[HIGHER VALUE EXISTS%]") then
		sStatus = "was not applied: a higher value exists";
	end
	if not sStatus then
		return false;
	end
	ChatCardsManager.addCard("chatcard_effect", {
		sName = describeEffect(sEffect, true) or StringManager.trim(sEffect),
		sLogic = "",
		sTarget = sTarget,
		sStatus = sStatus,
	});
	return true;
end

--
--	SPELL CARDS
--

-- How a spell action becomes card rows: a cast splits into its Attack and
-- Save halves (the sheet's cast button does both, plus the announcement;
-- each row does one); the other types are one row each.
APPLY_ALL_SUBROLL = "applyall";

function getSpellActionRows(nodeAction, sType)
	local tRows = {};
	if sType == "cast" then
		if DB.getValue(nodeAction, "atktype", "") ~= "" then
			table.insert(tRows, { sSubRoll = "atk", sLabel = "Attack" });
		end
		if DB.getValue(nodeAction, "savetype", "") ~= "" then
			table.insert(tRows, { sSubRoll = "save", sLabel = "Save" });
		end
	else
		local tLabels = { damage = "Damage", heal = "Heal", effect = "Effect", skill = "Check" };
		if tLabels[sType] then
			-- An action that applies on one degree (or range) of the
			-- power's check or save goes in that degree's section.
			local sState = DB.getValue(nodeAction, "resultstate", "");
			table.insert(tRows, { sLabel = tLabels[sType], sGroup = _tRowGroups[sState] and sState or nil });
		end
	end
	-- The sheet's Apply All Actions, after the last action: each target gets
	-- the rows meant for the degree it rolled (the ruleset keeps it per
	-- target from the last check or save of this power).
	local nodePower = DB.getChild(nodeAction, "...");
	if nodePower and (DB.getValue(nodePower, "showapplyallactions", 0) == 1) then
		local tActions = UtilityManager.getNodeSortedChildren(nodePower, "actions");
		if tActions[#tActions] == nodeAction then
			table.insert(tRows, { sSubRoll = APPLY_ALL_SUBROLL, sLabel = "Apply", bFooter = true });
		end
	end
	return tRows;
end

-- A power with Apply All Actions: an activity applies from its own node, a
-- spell from its cast action.
local function applyAllActions(draginfo, nodeAction)
	local nodePower = DB.getChild(nodeAction, "...");
	if not nodePower then
		return;
	end
	if DB.getValue(nodePower, "effectsbenefits", "") ~= "" or not DB.getChild(nodePower, "effects") then
		SpellManager.onSpellAction(draginfo, nodePower, "applyallactions");
		return;
	end
	for _, nodeCast in ipairs(UtilityManager.getNodeSortedChildren(nodePower, "actions")) do
		if DB.getValue(nodeCast, "type", "") == "cast" then
			SpellManager.onSpellAction(draginfo, nodeCast, "alleffects");
			return;
		end
	end
end

local _tSpellActionIcons = {
	atk = "button_action_attack", save = "button_action_save",
	damage = "button_action_damage", heal = "button_action_heal",
	effect = "button_action_effect", skill = "button_roll",
	applyall = "button_action_effect",
};

local function getSpellRowKind(nodeAction, tData)
	if tData and (tData.sSubRoll == APPLY_ALL_SUBROLL) then
		return APPLY_ALL_SUBROLL;
	end
	local sType = DB.getValue(nodeAction, "type", "");
	if sType == "cast" then
		return (tData and tData.sSubRoll) or "";
	end
	return sType;
end

function getSpellActionIcon(nodeAction, tData)
	return _tSpellActionIcons[getSpellRowKind(nodeAction, tData)] or "";
end

-- The row's detail, from the same helpers the sheet's action lines use:
-- "Ranged Spell", "Reflex DC 18 (B)", "2d4 electricity", "Frightened (1 round)".
local _tResultStateLabels = {
	critsuccess = "Critical Success", success = "Success",
	failure = "Failure", critfailure = "Critical Failure",
	successplus = "Success or better", failureminus = "Failure or worse",
	successminus = "Success or worse", failureplus = "Failure or better",
};

function getSpellActionText(nodeAction, tData, bWithState)
	local sKind = getSpellRowKind(nodeAction, tData);
	if sKind == APPLY_ALL_SUBROLL then
		return "By each target's result";
	end
	local bOK, sText = pcall(function()
		if sKind == "atk" then
			-- The sheet's own text is an abbreviation ("R Spell"); the
			-- action the button would roll has the real bonus.
			local rActor = ActorManager.resolveActor(DB.getChild(nodeAction, "........."));
			local rAction = rActor and SpellManager.getSpellAction(rActor, nodeAction, "atk");
			if rAction and rAction.modifier then
				local sKind = (rAction.range == "M") and "Melee" or "Ranged";
				if rAction.bSpell then
					sKind = sKind .. " Spell";
				end
				return string.format("%s %+d", sKind, rAction.modifier);
			end
			return SpellManager.getActionAttackText(nodeAction);
		elseif sKind == "save" then
			return SpellManager.getActionSaveText(nodeAction);
		elseif sKind == "damage" then
			return SpellManager.getActionDamageText(nodeAction);
		elseif sKind == "heal" then
			return SpellManager.getActionHealText(nodeAction);
		elseif sKind == "skill" then
			return SpellManager.getActionSkillText(nodeAction);
		elseif sKind == "effect" then
			-- In plain words, like the effect cards: "Bless (1 min): +1
			-- status bonus to attack rolls" (the code is on the sheet).
			local sLabel = DB.getValue(nodeAction, "label", "");
			local sName, sLogic = describeEffect(sLabel, false);
			sName = sName or sLabel;
			local sDuration = SpellManager.getActionEffectDurationText(nodeAction);
			if (sDuration or "") ~= "" then
				sName = sName .. " (" .. sDuration .. ")";
			end
			sLogic = (sLogic or ""):gsub("\n", " "):gsub("%.$", "");
			if sLogic ~= "" then
				return sName .. ": " .. sLogic;
			end
			return sName;
		end
		return "";
	end);
	if not bOK then
		return "";
	end
	-- The sheet's lines end in who they hit: "2d4 electricity -> [targets]".
	sText = (sText or ""):gsub("%s*%->%s*%[[^%]]*%]%s*$", "");
	-- Checks: "Medicine vs. [targets]  Fixed DC = 15" -> "Medicine DC 15".
	sText = sText:gsub("%s*vs%.?%s*%[targets%]", ""):gsub("%s*Fixed DC = (%d+)", " DC %1");
	sText = StringManager.trim(sText);
	-- An activity's rolls that apply on one degree of its check (Treat
	-- Wounds: 4d8 on a critical success, 1d8 damage on a critical failure):
	-- on the card the degree is the row's section header, so only the
	-- tooltip spells it out.
	if not bWithState then
		return sText;
	end
	local sState = _tResultStateLabels[DB.getValue(nodeAction, "resultstate", "")];
	if sState and sText ~= "" then
		sText = sText .. " (" .. sState .. ")";
	end
	return sText;
end

function getSpellActionTooltip(nodeAction, tData)
	return replaceActionGlyphs(getSpellActionText(nodeAction, tData, true));
end

function performSpellAction(draginfo, nodeAction, tData)
	if tData and (tData.sSubRoll == APPLY_ALL_SUBROLL) then
		applyAllActions(draginfo, nodeAction);
		return;
	end
	SpellManager.onSpellAction(draginfo, nodeAction, tData and tData.sSubRoll or nil);
end

-- PF2's action icons are characters of its icon fonts, U+0081/8D/8F/90/9D;
-- the cards' fonts have them too (Design/gen_action_glyphs.py). FG's tooltips
-- don't, so there they become words.
local _tActionGlyphs = {
	["\141"] = "(1 action)", ["\143"] = "(2 actions)", ["\144"] = "(3 actions)",
	["\157"] = "(reaction)", ["\129"] = "(free action)",
};
function replaceActionGlyphs(s)
	return ((s or ""):gsub("\194([\129\141\143\144\157])", _tActionGlyphs));
end

-- The spelled-out forms ("[two-actions]", "[[AA]]") as the symbols, with the
-- ruleset's own table: it only converts the records it unlocks.
function convertActionText(s)
	if GameSystem and GameSystem.actionTextToSymbols then
		local _, sConverted = GameSystem.actionTextToSymbols(s);
		return sConverted or s;
	end
	return s;
end

-- The card's folded text: the stat block's key lines, the effect, and how
-- it heightens. Spells keep the effect in "effects"; activities and NPC
-- abilities fall back to the core's fields (nil).
function buildSpellDescription(nodeSpell)
	local sEffects = DB.getValue(nodeSpell, "effects", "");
	if sEffects == "" then
		return nil;
	end
	local tStats = {};
	local sCasting = StringManager.trim(DB.getValue(nodeSpell, "casting", ""));
	if sCasting ~= "" then
		table.insert(tStats, "<b>Cast</b> " .. sCasting);
	end
	for _, t in ipairs({ { "range", "Range" }, { "area", "Area" }, { "targets", "Targets" },
			{ "savingthrow", "Defense" }, { "duration", "Duration" } }) do
		local sValue = StringManager.trim(DB.getValue(nodeSpell, t[1], ""));
		if sValue ~= "" then
			table.insert(tStats, "<b>" .. t[2] .. "</b> " .. sValue);
		end
	end
	local s = "";
	if #tStats > 0 then
		s = "<p>" .. table.concat(tStats, "; ") .. "</p>";
	end
	s = s .. sEffects;
	local sHeightened = DB.getValue(nodeSpell, "heightened", "");
	if sHeightened ~= "" then
		-- "(3rd) ..." reads "Heightened (3rd) ...", as in the books.
		local sNamed, nNamed = sHeightened:gsub("<b>%s*%(", "<b>Heightened (");
		s = s .. ((nNamed > 0) and sNamed or ("<p><b>Heightened</b></p>" .. sHeightened));
	end
	return convertActionText(s);
end

local _tSaveNames = { FORT = "Fortitude", REF = "Reflex", WILL = "Will" };

-- "[SAVE VS] Electric Arc [REF DC 17] [BASIC] [TRAITS ...]" with nobody
-- targeted: the DC players need to roll against, as a card from the caster.
function onSpellSaveRoll(rSource, rTarget, rRoll)
	if rTarget then
		return ActionSpell.onSpellSave(rSource, rTarget, rRoll);
	end
	local sDesc = rRoll.sDesc or "";
	local sSave, sDC = sDesc:match("%[(%u+) DC (%d+)%]");
	if not sSave then
		return ActionSpell.onSpellSave(rSource, rTarget, rRoll);
	end
	ChatCardsManager.sendActionResult(rRoll, "set", "DC " .. sDC, "");

	local tTags = {};
	if sDesc:match("%[BASIC%]") then
		table.insert(tTags, { sText = "Basic" });
	end
	if sDesc:match("%[DC EFFECTS") then
		table.insert(tTags, { sText = "DC Effects", sStyle = "positive" });
	end
	for _, sTrait in ipairs(getTraits(sDesc)) do
		if sTrait:lower() ~= "basic" then
			table.insert(tTags, { sText = sTrait });
		end
	end
	ChatCardsManager.fitTagsToRow(tTags);
	local tPortrait = ChatCardsManager.getActorPortrait(rSource);
	ChatCardsManager.sendCardOOB({
		sCardType = "roll",
		sName = ChatCardsManager.getActorName(rSource, rRoll.sUser),
		sActorNode = rSource and ActorManager.getCreatureNodeName(rSource) or "",
		sSub = rRoll.sUser or "Gamemaster",
		sTitle = (_tSaveNames[sSave] or sSave) .. " Save",
		sLine1 = getRollLabel(sDesc),
		sTotal = sDC,
		sOutcome = "DC",
		sIconAsset = tPortrait.sIconAsset,
		sTokenAsset = tPortrait.sTokenAsset,
		sIsGM = (not rSource and Session.IsHost) and "1" or "",
		sTags = ChatCardsManager.encodeTags(tTags),
	}, ChatCardsManager.isRollSecret(rRoll));
end

-- Activity records: the action cost the sheet shows as an icon, the stat
-- lines, the text and the four degrees.
local _tActivityCosts = {
	action = "\194\141", ["2actions"] = "\194\143", ["3actions"] = "\194\144",
	reaction = "\194\157", freeaction = "\194\129",
	["1to2actions"] = "\194\141 to \194\143", ["2to3actions"] = "\194\143 to \194\144",
	["1to3actions"] = "\194\141 to \194\144",
	exploration = "Exploration", downtime = "Downtime",
};
function buildActivityDescription(node)
	local sText = DB.getValue(node, "effectsbenefits", "");
	if sText == "" then
		return nil;
	end
	local tStats = {};
	local sActivity = DB.getValue(node, "activity", ""):lower();
	local sCost = _tActivityCosts[sActivity] or "";
	if sActivity == "activation" then
		-- An item's: "<icon> (manipulate)", as typed.
		sCost = StringManager.trim(DB.getValue(node, "activation", ""));
	end
	if sCost ~= "" then
		table.insert(tStats, "<b>Activity</b> " .. sCost);
	end
	local sTraits = StringManager.trim(DB.getValue(node, "traits", ""));
	if sTraits ~= "" then
		table.insert(tStats, "<b>Traits</b> " .. sTraits);
	end
	local s = "";
	if #tStats > 0 then
		s = "<p>" .. table.concat(tStats, "; ") .. "</p>";
	end
	for _, t in ipairs({ { "trigger", "Trigger" }, { "requirements", "Requirements" } }) do
		local sValue = StringManager.trim(DB.getValue(node, t[1], ""));
		if sValue ~= "" then
			s = s .. "<p><b>" .. t[2] .. "</b> " .. sValue .. "</p>";
		end
	end
	s = s .. sText;
	for _, t in ipairs({ { "critsuccess", "Critical Success" }, { "success", "Success" },
			{ "failure", "Failure" }, { "critfailure", "Critical Failure" } }) do
		local sValue = StringManager.trim(DB.getValue(node, t[1], ""));
		if sValue ~= "" then
			s = s .. "<p><b>" .. t[2] .. "</b> " .. sValue .. "</p>";
		end
	end
	return convertActionText(s);
end

function buildPowerDescription(node)
	return buildSpellDescription(node) or buildActivityDescription(node);
end

-- A shared activity record lists its cost as stored ("Activity: 2actions"),
-- where the ruleset's other records show the icon.
function formatSharedActivity(msg, sText)
	if (msg.mode or "") ~= "record_share" then
		return false;
	end
	local sLabel = Interface.getString("activity_label_activity") .. ": ";
	local nStart, nEnd = sText:find("\n" .. sLabel, 1, true);
	if not nStart then
		return false;
	end
	local sKey = sText:match("^%w+", nEnd + 1) or "";
	local sCost = _tActivityCosts[sKey:lower()];
	if not sCost then
		return false;
	end
	ChatCardsManager.addNoticeCard(sText:sub(1, nEnd) .. sCost .. sText:sub(nEnd + 1 + #sKey), "");
	return true;
end

-- "Activity used = <icon> Treat Wounds" from an activity's use button, with
-- a shortcut to the activity: the activity's power card instead. Every
-- client receives the message; the host sends the one card (it reads every
-- record), and the rows appear where the activity is owned.
function formatActivityMessage(msg, sText)
	if not sText:match("^Activity used = ") then
		return false;
	end
	local tShortcut = msg.shortcuts and msg.shortcuts[1];
	local sPath = tShortcut and tShortcut.recordname or "";
	if sPath == "" then
		return false;
	end
	if Session.IsHost then
		local node = DB.findNode(sPath);
		if not node then
			return false;
		end
		local nodeCreature = DB.getChild(node, ".......");
		local rActor = ActorManager.resolveActor(nodeCreature);
		local sOwner = nodeCreature and DB.getOwner(nodeCreature) or "";
		if not ChatCardsCore.sendPowerCard(rActor, node, false, "reference_activity", nil,
				(sOwner ~= "") and sOwner or nil) then
			return false;
		end
	end
	return true;
end

-- "'Treat Wounds' activity result [17] = SUCCESS\n<the degree's text>",
-- printed when an activity's check is set to show its result text. The
-- host already put that text on the roll's card (getActivityResultText),
-- which also shows the degree, so the message goes.
function formatActivityResult(msg, sText)
	local sMode = msg.mode or "";
	if (sMode ~= "chatresult_success") and (sMode ~= "chatresult_failure") then
		return false;
	end
	return sText:match("^'.-' activity result") and true or false;
end

-- A creature's spell by name, across its spell classes and levels.
local function findActorSpell(rActor, sName)
	local nodeCreature = rActor and ActorManager.getCreatureNode(rActor);
	if not nodeCreature then
		return nil;
	end
	local sLower = sName:lower();
	for _, nodeClass in ipairs(DB.getChildList(nodeCreature, "spellset")) do
		for _, nodeLevel in ipairs(DB.getChildList(nodeClass, "levels")) do
			for _, nodeSpell in ipairs(DB.getChildList(nodeLevel, "spells")) do
				if StringManager.trim(DB.getValue(nodeSpell, "name", "")):lower() == sLower then
					return nodeSpell;
				end
			end
		end
	end
	return nil;
end

-- "Bless" or "Elemental Toss [1 FOCUS POINT]" from the spell's use button.
-- Not enough focus points keeps the native warning.
function onChatMessage(s, bBroadcast, rActor, ...)
	if rActor and (type(s) == "string") and not s:match("INSUFFICIENT") then
		local sName, sRest = s:match("^([^%[]*)(.*)$");
		sName = StringManager.trim(sName or "");
		local sCost = nil;
		if sRest ~= "" then
			local nPoints = tonumber(sRest:match("^%[(%d+) FOCUS POINTS?%]$") or "");
			sCost = nPoints and (nPoints .. ((nPoints == 1) and " Focus Point" or " Focus Points")) or nil;
		end
		if (sName or "") ~= "" and ((sRest == "") or sCost) then
			local nodeSpell = findActorSpell(rActor, sName);
			if nodeSpell and ChatCardsCore.sendPowerCard(rActor, nodeSpell, not bBroadcast, nil, sCost) then
				return;
			end
		end
	end
	return _fChatMessage(s, bBroadcast, rActor, ...);
end

-- The spell (or activity, feat, item ability) an action node belongs to.
local function getSpellNode(nodeAction)
	return nodeAction and DB.getChild(nodeAction, "...") or nil;
end

-- The cast announcement ("[CAST] Electric Arc [at Goblin]", once per
-- target) becomes one power card per cast. A cast has no dice, so all its
-- targets resolve inside one actionRoll: what was carded during it is not
-- carded again. A cast made from a card's own rows is already on that card.
function onActionRoll(...)
	local tOuter = _tCastsCarded;
	_tCastsCarded = {};
	local bOK, vError = pcall(_fActionRoll, ...);
	_tCastsCarded = tOuter;
	if not bOK then
		error(vError, 0);
	end
end

function onSpellCastRoll(rSource, rTarget, rRoll)
	if ChatCardsManager.getRollMark(rRoll) then
		return;
	end
	local sAction = rRoll.sActionNodeName or "";
	if _tCastsCarded and _tCastsCarded[sAction] then
		return;
	end
	local nodeAction = DB.findNode(sAction);
	local nodeSpell = getSpellNode(nodeAction);
	-- NPC casts stay GM-only, like the ruleset's own cast message.
	local bSecret = rRoll.bSecret or not (rSource and ActorManager.isPC(rSource));
	if nodeSpell and ChatCardsCore.sendPowerCard(rSource, nodeSpell, bSecret) then
		if _tCastsCarded then
			_tCastsCarded[sAction] = true;
		end
		return;
	end
	ActionSpell.onSpellCast(rSource, rTarget, rRoll);
end

