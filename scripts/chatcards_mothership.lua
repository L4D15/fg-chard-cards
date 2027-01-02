--
-- ChatCards: Mothership adapter.
-- Mothership's rolls already reach the generic roll card (ChatCardsCore's
-- resolveAction wrap): there are no structured results to hook, since the
-- ruleset decides success, stress and panic inside its result handlers and
-- writes them only into the chat message ("[CHECK vs 37] Strength [CRITICAL
-- FAILURE]\n[+1 STRESS]\n[PANIC CHECK]"). So this adapter registers a roll
-- card builder that reads those messages (recorded by the core while the
-- roll resolves) and moves what they say onto the card: the outcome, the
-- target number, stress changes and panic as tags, panic effects as result
-- lines. The messages themselves are then dropped from chat.
--
-- Mothership notes (ruleset 2024-06-11):
--  - check/save/attack/mother rolls are d100 roll-under: "vs N" in the
--    desc is the final target (the modifier stack is folded into it), and
--    MothershipRoller.onRoll appends the result tag to rRoll.sDesc.
--  - "rest" rolls reuse the save desc ("[SAVE vs N] Rest").
--  - Panic checks are type "stress": d20 that must beat current stress.
--  - Damage rolls are "msdamage"/"msdamage10" (sheet) and "motherdmg"
--    (slash command); their application messages are left as they are,
--    since they carry what landed (wounds, destroyed armour).
--  - The "Mothership en español" extension writes its own panic and damage
--    messages in Spanish, and re-adds a translated copy of every bracketed
--    message ("[TIRADA vs 37] Fuerza [FALLO CRÍTICO]"); both vocabularies
--    are understood here, and the translated copies are skipped.
--

--
--	LANGUAGE
--

-- The cards speak the table's language: Spanish alongside Mothership en
-- español (whose messages this adapter already reads), English otherwise.
-- Keys are the English texts, as string.format patterns where they carry
-- values; the generic cards' own words go through ChatCardsManager.text.
local _tSpanish = {
	-- Card buttons and their notes.
	["Roll Panic Check"] = "Tirar pánico",
	["Rolling Panic Check..."] = "Tirando pánico...",
	["Rolling on the wound table..."] = "Tirando en la tabla de heridas...",
	["Roll Death Save"] = "Tirar salvación de muerte",
	["Rolling death save..."] = "Tirando salvación de muerte...",
	["Reveal to Owner"] = "Revelar al dueño",
	["Reveal to All"] = "Revelar a todos",
	["Revealed to owner"] = "Revelada al dueño",
	["Revealed to everyone"] = "Revelada a todos",
	["Record Wound"] = "Anotar herida",
	["Recorded in conditions"] = "Anotada en condiciones",
	["Apply Broken Armor"] = "Aplicar Armadura rota",
	["Broken Armor applied"] = "Armadura rota aplicada",
	["Roll %s Wounds"] = "Tirar %s heridas",
	["Roll Wound"] = "Tirar herida",
	["Add %s Stress"] = "Añadir %s de estrés",
	["Remove %s Stress"] = "Quitar %s de estrés",
	["Stress %s"] = "Estrés %s",
	["%s Stress applied (now %s)"] = "%s de estrés aplicado (ahora %s)",
	["Panic Check: %s (%s)"] = "Tirada de pánico: %s (%s)",
	["Death save: ?"] = "Salvación de muerte: ?",
	["Death save: %s"] = "Salvación de muerte: %s",
	["Wound: %s"] = "Herida: %s",
	["Wound rolled"] = "Herida tirada",

	-- Stats and saves: the desc names them in English (the ruleset reads
	-- it); Mothership en español translates them only in the chat text.
	["Strength"] = "Fuerza",
	["Speed"] = "Velocidad",
	["Intellect"] = "Intelecto",
	["Combat"] = "Combate",
	["Instinct"] = "Instinto",
	["Sanity"] = "Cordura",
	["Fear"] = "Miedo",
	["Body"] = "Cuerpo",
	["Loyalty"] = "Lealtad",

	-- Roll card titles, outcomes and lines.
	["%s Check"] = "Tirada de %s",
	["Check"] = "Tirada",
	["%s Save"] = "Salvación de %s",
	["Save"] = "Salvación",
	["Rest Save"] = "Salvación de descanso",
	["Roll"] = "Tirada",
	["Attack"] = "Ataque",
	["Panic Check"] = "Tirada de pánico",
	["Damage"] = "Daño",
	["Critical Success"] = "Éxito crítico",
	["Success"] = "Éxito",
	["Critical Failure"] = "Fallo crítico",
	["Failure"] = "Fallo",
	["Panic!"] = "¡Pánico!",
	["Passed"] = "Superada",
	["Roll under %s"] = "Tira por debajo de %s",
	["at %s"] = "contra %s",
	["Roll over stress %s"] = "Tira por encima del estrés %s",

	-- Tags.
	["Advantage"] = "Ventaja",
	["Disadvantage"] = "Desventaja",
	["Safe"] = "Segura",
	["+%s Min Stress"] = "+%s estrés mín.",
	["+%s Stress"] = "+%s estrés",
	["-%s Stress"] = "-%s estrés",
	["Max Stress"] = "Estrés máx.",
	["-1 Max Wounds"] = "-1 heridas máx.",
	["New Condition"] = "Nueva condición",
	["Wound"] = "Herida",
	["Wounds"] = "Heridas",
	["Anti-Armor"] = "Antiarmadura",
	["Bleed"] = "Sangrado",
	["Crit %s"] = "Crít. %s",
	["Armor reduced %s"] = "Armadura reduce %s",
	["Armor blocked %s"] = "Armadura bloquea %s",
	["Armor destroyed"] = "Armadura destruida",

	-- Applied, wound, stress and death save cards.
	["Roll on the wound table"] = "Tira en la tabla de heridas",
	["Roll a death save"] = "Tira una salvación de muerte",
	["Fatal wound"] = "Herida mortal",
	["Not wounded"] = "Sin heridas",
	["Status: %s"] = "Estado: %s",
	["takes"] = "recibe",
	["gains"] = "gana",
	["recovers"] = "recupera",
	["loses"] = "pierde",
	["suffers"] = "sufre",
	["takes damage"] = "recibe daño",
	["gains temporary health"] = "gana salud temporal",
	["recovers health"] = "recupera salud",
	["%s damage"] = "%s de daño",
	["no damage"] = "ningún daño",
	["%s temporary health"] = "%s de salud temporal",
	["%s health"] = "%s de salud",
	["out of %s"] = "de %s",
	["wound"] = "herida",
	["wounds"] = "heridas",
	["a wound"] = "una herida",
	["%s wounds"] = "%s heridas",
	["No wound table for %s"] = "No hay tabla de heridas para %s",
	["%s stress"] = "%s de estrés",
	["Stress now %s (min %s, max %s)"] = "Estrés actual %s (mín. %s, máx. %s)",
	["Max stress exceeded by %s: convert it into a stat or save loss"] =
		"Estrés máximo superado en %s: conviértelo en pérdida de característica o salvación",
	["is already at max stress"] = "ya está al máximo de estrés",
	["is already at minimum stress"] = "ya está al mínimo de estrés",
	["death save:"] = "hace su salvación de muerte:",

	-- The generic cards' words (ChatCardsManager.text).
	["Dice Roll"] = "Tirada de dados",
	["Modifier"] = "Modificador",
	["Result:"] = "Resultado:",
	["Effect"] = "El efecto",
	["The effect"] = "El efecto",
	["on"] = "en",
	["to"] = "a",
	["applies the effect"] = "aplica el efecto",
	["gains the effect"] = "gana el efecto",
	["expired"] = "ha expirado",
	["was used up"] = "se ha agotado",
	["was disabled"] = "se ha desactivado",
	["was deactivated"] = "se ha desactivado",
	["already exists"] = "ya existe",
	["Unknown effect"] = "Efecto desconocido",
	["It's %s's turn"] = "Le toca a %s",
	["Rolled by %s"] = "Tirada de %s",
	["Show all %d dice"] = "Ver los %d dados",
	["Show fewer dice"] = "Ver menos dados",
	["Used by %s"] = "Usado por %s",
	["Sent by %s"] = "Enviado por %s",
	["Whisper"] = "Susurro",
	["Whisper to %s"] = "Susurro a %s",
	["Out of character"] = "Fuera de personaje",

	-- The wound type picker.
	["Wound Type"] = "Tipo de herida",
	["1 wound"] = "1 herida",
};

-- The wound picker's types: label and the name its table is found by.
local _tWoundTypeNames = {
	{ "Blunt Force", "Contundente" },
	{ "Bleeding", "Sangrado" },
	{ "Gunshot", "Disparo" },
	{ "Fire/Explosives", "Fuego y explosivos" },
	{ "Gore", "Gore" },
};

local _bSpanish = nil;
local function isSpanish()
	if _bSpanish == nil then
		_bSpanish = isSpanishLoaded();
	end
	return _bSpanish;
end

-- L("Roll under %s", 37): the text in the table's language.
function L(sText, ...)
	local sPattern = (isSpanish() and _tSpanish[sText]) or sText;
	if select("#", ...) > 0 then
		return string.format(sPattern, ...);
	end
	return sPattern;
end

function translateText(sText)
	return isSpanish() and _tSpanish[sText] or nil;
end

-- The wound picker's five types, in the table's language.
function getWoundTypeNames()
	local tNames = {};
	for _, t in ipairs(_tWoundTypeNames) do
		table.insert(tNames, isSpanish() and t[2] or t[1]);
	end
	return tNames;
end

function onInit()
	if not ChatCardsManager.isRuleset("Mothership") then
		return;
	end

	ChatCardsManager.setTextTranslator(translateText);
	-- Mothership's chat frame (chatbox_ms) has a 12-14px border, not the
	-- stock frame's 21-27px: the cards and the scrollbar get that room.
	ChatCardsManager.setChatInsets({ nLeft = 13, nRight = 15, nTop = 18, nListRight = 16 });

	ChatCardsCore.setRollCardBuilder(buildRollCard);
	-- Advantage rolls lose their discarded dice before the card is built;
	-- the wrap keeps them for the card's dice row.
	if ActionsManager2 and ActionsManager2.decodeAdvantage then
		_fDecodeAdvantage = ActionsManager2.decodeAdvantage;
		ActionsManager2.decodeAdvantage = onDecodeAdvantage;
	end
	ChatCardsManager.registerMessageFormatter(formatApplyMessage);
	ChatCardsCore.setLateMessageTest(isApplyMessage);
	ChatCardsCore.registerLateOOBTypes({ (ActionDamage and ActionDamage.OOB_MSGTYPE_APPLYDMG) or "applydmg" });

	ChatCardsManager.setDiceDropHandler(applyDiceDrop);
	ChatCardsManager.registerCardClass(CARD_STRESS, "chatcard_applied");
	ChatCardsManager.registerCardAction(ACTION_STRESS, {
		sIcon = "button_action_effect",
		fLabel = getStressLabel,
		fAvailable = isOwnerAction,
		fRun = applyStress,
	});
	ChatCardsManager.registerCardAction(ACTION_PANIC, {
		sIcon = "button_roll",
		sLabel = L("Roll Panic Check"),
		sPendingLabel = L("Rolling Panic Check..."),
		fAvailable = isOwnerAction,
		fRun = rollPanic,
	});
	ChatCardsManager.registerCardClass(CARD_WOUND, "chatcard_applied");
	ChatCardsManager.registerCardAction(ACTION_WOUND, {
		sIcon = "button_roll",
		fLabel = getWoundLabel,
		sPendingLabel = L("Rolling on the wound table..."),
		fAvailable = isWoundAvailable,
		fRun = requestWoundRoll,
	});
	OOBManager.registerOOBMsgHandler(OOB_MSGTYPE_WOUND, handleWoundOOB);
	ChatCardsManager.registerCardClass(CARD_DEATH_SAVE, "chatcard_applied");
	ChatCardsManager.registerCardAction(ACTION_DEATH_SAVE, {
		sIcon = "button_action_save",
		sLabel = L("Roll Death Save"),
		sPendingLabel = L("Rolling death save..."),
		fAvailable = isDeathSaveAvailable,
		fRun = rollDeathSave,
	});
	ChatCardsManager.registerCardAction(ACTION_REVEAL_DEATH_OWNER, {
		sIcon = "cc_action_reveal",
		sLabel = L("Reveal to Owner"),
		fAvailable = isRevealDeathOwnerAvailable,
		fRun = revealDeathSaveOwner,
	});
	ChatCardsManager.registerCardAction(ACTION_REVEAL_DEATH_ALL, {
		sIcon = "cc_action_reveal",
		sLabel = L("Reveal to All"),
		fAvailable = isRevealDeathAllAvailable,
		fRun = revealDeathSaveAll,
	});
	OOBManager.registerOOBMsgHandler(OOB_MSGTYPE_DEATHSAVE, handleDeathSaveOOB);
	ActionsManager.registerResultHandler(DEATH_SAVE_ROLL_TYPE, onDeathSaveRoll);
	ChatCardsCore.registerDedicatedRollTypes({ DEATH_SAVE_ROLL_TYPE });
	ChatCardsManager.registerCardAction(ACTION_RECORD_WOUND, {
		sIcon = "button_action_effect",
		sLabel = L("Record Wound"),
		sDoneLabel = L("Recorded in conditions"),
		fAvailable = isRecordWoundAvailable,
		fDone = isWoundRecorded,
		fRun = recordWound,
	});
	-- The wound roll's dice: its own card (the wound card), no generic one.
	ActionsManager.registerResultHandler(WOUND_ROLL_TYPE, onWoundRoll);
	ChatCardsCore.registerDedicatedRollTypes({ WOUND_ROLL_TYPE });
	-- The wound type rides the apply message (see the hooks); the host
	-- writes it.
	if Session.IsHost then
		installApplyHooks();
	end
	ChatCardsManager.registerCardAction(ACTION_BROKEN_ARMOR, {
		sIcon = "button_action_effect",
		sLabel = L("Apply Broken Armor"),
		fAvailable = isBrokenArmorAvailable,
		fRun = applyBrokenArmor,
		sDoneLabel = L("Broken Armor applied"),
		fDone = isBrokenArmorApplied,
	});
	-- Removing the effect gives the armour back. Effects are deleted
	-- outright from the CT (not always through EffectManager's expiry), so
	-- the hook is the effect node's own deletion, while its fields are
	-- still readable. Host only: it writes the actor's record.
	if Session.IsHost then
		DB.addHandler(getCTListPath() .. ".*.effects.*", "onDelete", onEffectDeleted);
	end

	-- CHECK, SAVE, ATTACK and DAMAGE are already in the common set.
	ChatCardsManager.registerRollTags({ "ROLL", "PANIC" });
	ChatCardsManager.registerSkipPatterns({
		-- Translated copies of roll messages (Mothership en español).
		"^%[TIRADA", "^%[ATAQUE", "^%[SALVACIÓN", "^%[DAÑO",
		-- Attack results applied to a target: the attack card already
		-- shows the outcome and names the target.
		"^Attack %[%-?%d+%] %->", "^Attack %->",
		"^Ataque %[%-?%d+%] %->", "^Ataque %->",
	});
end

--
--	ADVANTAGE DICE
--

-- The ruleset rolls advantage/disadvantage as the dice twice over, then
-- its decodeAdvantage takes the losing set out of aDice and notes only
-- its total ("[DROPPED 73]"). The card shows both sets, as 5E's does: the
-- whole throw, in roll order, is kept on the roll (encoded, so it is plain
-- data like the rest of rRoll) with the dice taken out marked dropped.
_fDecodeAdvantage = nil;

function onDecodeAdvantage(rRoll, ...)
	local aBefore = {};
	for _, d in ipairs((rRoll and rRoll.aDice) or {}) do
		table.insert(aBefore, d);
	end
	_fDecodeAdvantage(rRoll, ...);
	if (#aBefore == 0) or (#(rRoll.aDice or {}) >= #aBefore) then
		return;
	end
	local tKept = {};
	for _, d in ipairs(rRoll.aDice) do
		tKept[d] = true;
	end
	local aAll = {};
	for _, d in ipairs(aBefore) do
		if type(d) == "table" then
			table.insert(aAll, { type = d.type, result = d.result, dropped = not tKept[d] });
		end
	end
	rRoll.sChatCardsDice = ChatCardsManager.encodeDiceResults(aAll);
end

--
--	ROLL KINDS
--

-- Per roll type: the card title (from the desc's label) and whether the
-- roll is d100 roll-under (shows its target number).
local _tKinds = {
	check = { fTitle = function(s) return (s ~= "") and L("%s Check", L(s)) or L("Check"); end, bUnder = true },
	save = { fTitle = function(s) return (s ~= "") and L("%s Save", L(s)) or L("Save"); end, bUnder = true },
	rest = { fTitle = function() return L("Rest Save"); end, bUnder = true },
	mother = { fTitle = function(s) return (s ~= "") and s or L("Roll"); end, bUnder = true },
	attack = { fTitle = function() return L("Attack"); end, bUnder = true, bLabelLine = true },
	stress = { fTitle = function() return L("Panic Check"); end, bPanic = true },
	-- Damage results drag onto a token to apply, as from native chat.
	msdamage = { fTitle = function() return L("Damage"); end, bLabelLine = true, bDraggable = true },
	msdamage10 = { fTitle = function() return L("Damage"); end, bLabelLine = true, bDraggable = true },
	motherdmg = { fTitle = function() return L("Damage"); end, bLabelLine = true, bDraggable = true },
	-- Tray dice: the default card, plus the advantage tags.
	dice = {},
};

-- Outcome tags (English from the ruleset, Spanish from Mothership en
-- español) and the card's outcome line for each.
local _tOutcomes = {
	["CRITICAL SUCCESS"] = "Critical Success",
	["ÉXITO CRÍTICO"] = "Critical Success",
	["SUCCESS"] = "Success",
	["ÉXITO"] = "Success",
	["CRITICAL FAILURE"] = "Critical Failure",
	["FALLO CRÍTICO"] = "Critical Failure",
	["FAILURE"] = "Failure",
	["FALLO"] = "Failure",
	-- Panic checks: the ruleset's result is "success"/"panic".
	["PANIC"] = "Panic!",
	["PÁNICO"] = "Panic!",
	["SUPERADA"] = "Passed",
};

--
--	CARD BUILDER
--

-- The message the roll's result handler sent: the one carrying the dice.
local function findRollMessage(rRoll, tMessages)
	for _, msg in ipairs(tMessages or {}) do
		if #(msg.dice or {}) > 0 then
			return msg;
		end
	end
	return (tMessages or {})[1];
end

-- "[CHECK vs 37] Strength [ADV] [SUCCESS]" -> "Strength"; "[ROLL vs 45]Door"
-- -> "Door"; "[PANIC CHECK] Stress (5)" -> "Stress (5)".
local function getDescLabel(sDesc)
	local sLabel = (sDesc or ""):match("^%[[^%]]*%]%s*([^%[]*)") or "";
	return StringManager.trim(sLabel);
end

-- Every bracketed token of the text, in order, and the plain text left
-- between them. Damage descs nest one level ("[CRIT: Blunt [+]]"), so the
-- inner brackets are folded into their token.
local function splitTokens(sText)
	local tTokens = {};
	local tPlain = {};
	local nDepth = 0;
	local sToken = "";
	local sPlain = "";
	for i = 1, #sText do
		local c = sText:sub(i, i);
		if c == "[" then
			if nDepth > 0 then
				sToken = sToken .. c;
			end
			nDepth = nDepth + 1;
		elseif (c == "]") and (nDepth > 0) then
			nDepth = nDepth - 1;
			if nDepth == 0 then
				table.insert(tTokens, StringManager.trim(sToken));
				sToken = "";
			else
				sToken = sToken .. c;
			end
		elseif nDepth > 0 then
			sToken = sToken .. c;
		else
			sPlain = sPlain .. c;
		end
	end
	for sLine in (sPlain .. "\n"):gmatch("([^\r\n]*)[\r\n]") do
		sLine = StringManager.trim(sLine);
		if sLine ~= "" then
			table.insert(tPlain, sLine);
		end
	end
	return tTokens, tPlain;
end

-- "MAX STRESS EXCEEDED BY 1, CONVERT TO STAT/SAVE LOSS" -> "Max stress
-- exceeded by 1, convert to stat/save loss". Lua's lower() only knows
-- ASCII, so the Spanish capitals are lowered by hand (UTF-8 pairs).
local _tLowerUTF8 = {
	["Á"] = "á", ["É"] = "é", ["Í"] = "í", ["Ó"] = "ó", ["Ú"] = "ú", ["Ñ"] = "ñ", ["Ü"] = "ü",
};
local function sentenceCase(s)
	s = s:lower();
	for sUpper, sLower in pairs(_tLowerUTF8) do
		s = s:gsub(sUpper, sLower);
	end
	return s:sub(1, 1):upper() .. s:sub(2);
end

-- One note token -> a tag, a result line, both or neither.
-- Returns tTag, sLine.
local function readNote(sToken)
	if (sToken == "ADV") or (sToken == "VENTAJA") then
		return { sText = L("Advantage"), sStyle = "positive" };
	elseif (sToken == "DIS") or (sToken == "DESVENTAJA") then
		return { sText = L("Disadvantage"), sStyle = "negative" };
	elseif (sToken == "SAFE") or (sToken == "SEGURA") then
		return { sText = L("Safe") };
	end

	local sDropped = sToken:match("^DROPPED (%-?%d+)$") or sToken:match("^DESCARTADO (%-?%d+)$");
	-- The discarded dice show dimmed in the dice row (see
	-- onDecodeAdvantage): no tag.
	if sDropped then
		return nil;
	end
	-- Desktop modifier buttons ("[+5]", "[-10]").
	if sToken:match("^[%+%-]%d+$") then
		return { sText = sToken };
	end

	local sMinStress = sToken:match("^%+(%d+) MIN STRESS$") or sToken:match("^%+(%d+) ESTRÉS MÍN%.?$");
	if sMinStress then
		return { sText = L("+%s Min Stress", sMinStress), sStyle = "negative" };
	end
	local sGain = sToken:match("^%+(%d+) STRESS$") or sToken:match("^%+(%d+) ESTRÉS$");
	if sGain then
		return { sText = L("+%s Stress", sGain), sStyle = "negative", nStress = tonumber(sGain) };
	end
	local sLoss = sToken:match("^%-(%d+) STRESS$") or sToken:match("^%-(%d+) ESTRÉS$");
	if sLoss then
		return { sText = L("-%s Stress", sLoss), sStyle = "positive", nStress = -tonumber(sLoss) };
	end
	-- Stress past the cap: the long forms tell the player what to do with
	-- the excess, which belongs on the card in full.
	if sToken:match("^MAX STRESS EXCEEDED") or sToken:match("^ESTRÉS MÁXIMO SUPERADO") then
		local sLine = nil;
		if (sToken ~= "MAX STRESS EXCEEDED") and (sToken ~= "ESTRÉS MÁXIMO SUPERADO") then
			sLine = sentenceCase(sToken);
		end
		return { sText = L("Max Stress"), sStyle = "negative" }, sLine;
	end

	if (sToken == "PANIC CHECK") or (sToken == "TIRADA DE PÁNICO") then
		return { sText = L("Panic!"), sStyle = "negative", bPanicCheck = true };
	end
	if (sToken == "-1 MAX WOUNDS") or (sToken == "-1 HERIDAS MÁX.") then
		return { sText = L("-1 Max Wounds"), sStyle = "negative" };
	end
	if sToken:match("^CONDITION") or sToken:match("^CONDICIÓN") then
		return { sText = L("New Condition"), sStyle = "negative" };
	end

	-- Damage descs.
	if (sToken == "WOUNDS") or (sToken == "HERIDAS") then
		return { sText = L("Wounds"), sStyle = "negative" };
	elseif sToken == "AA" then
		return { sText = L("Anti-Armor") };
	elseif (sToken == "BLEED") or (sToken == "SANGRADO") then
		return { sText = L("Bleed"), sStyle = "negative" };
	end
	local sMult = sToken:match("^x(%d+)$");
	if sMult then
		return { sText = "x" .. sMult };
	end
	local sCrit = sToken:match("^CRIT:%s*(.*)$") or sToken:match("^HERIDA:%s*(.*)$");
	if sCrit then
		-- "Gunshot [+]": the wound roll's advantage marker.
		sCrit = StringManager.trim((sCrit:gsub("%[([%+%-])%]", "(%1)"):gsub("[%[%]]", "")));
		if sCrit ~= "" then
			return { sText = L("Crit %s", sCrit) };
		end
		return nil;
	end

	-- Anything else the ruleset (or another extension) adds: shown as is,
	-- rather than lost with the message.
	if #sToken <= 32 then
		return { sText = sToken };
	end
	return nil, sToken;
end

--
--	APPLIED DAMAGE AND HEALING
--

-- The ruleset's applyDamage reports what landed as "Damage [16] -> [to X]
-- [ARMOR BLOCKED 3 DAMAGE] [STATUS: Wounded]" (GM copy) or "Damage -> [to
-- X]" (the players' short copy); Mothership en español writes "Daño [16]
-- -> [a X] [ARMADURA DESTRUIDA] [ESTADO: Dañado]", and "2W" / "2 Her." for
-- wound damage. They become the banner other systems get ("X takes 16
-- damage"), with the notes under it.
local _tApplyKinds = {
	["Damage"] = "damage", ["Daño"] = "damage",
	["Heal"] = "heal", ["Curación"] = "heal",
	["Recovery"] = "heal", ["Recuperación"] = "heal",
	["Temporary hit points"] = "temp", ["Puntos temporales"] = "temp",
};

-- Known notes, worded for the card. Returns sLine, tTag: the armour's
-- outcome is what the table looks for after a hit, so it is a chip (green
-- for what it stopped, red when it broke); everything else is a line.
local function readApplyNote(sToken)
	-- The wound marker the host adds (see installApplyHooks): data, not
	-- a note.
	if sToken:match("^" .. WOUND_MARK .. " ") then
		return nil;
	end
	local n = sToken:match("^ARMOR REDUCED DAMAGE BY (%d+)$") or sToken:match("^LA ARMADURA REDUCE EL DAÑO EN (%d+)$");
	if n then
		return nil, { sText = L("Armor reduced %s", n), sStyle = "positive" };
	end
	n = sToken:match("^ARMOR BLOCKED (%d+) DAMAGE$") or sToken:match("^LA ARMADURA BLOQUEA (%d+) DE DAÑO$");
	if n then
		return nil, { sText = L("Armor blocked %s", n), sStyle = "positive" };
	end
	if (sToken == "ARMOR DESTROYED") or (sToken == "ARMADURA DESTRUIDA") then
		return nil, { sText = L("Armor destroyed"), sStyle = "negative" };
	end
	-- A bare wound (NPCs) is only counted: the wound chip says it.
	if (sToken == "WOUND") or (sToken == "HERIDA") then
		return nil;
	end
	local sWound = sToken:match("^WOUND: (.+)$") or sToken:match("^HERIDA: (.+)$");
	if sWound then
		return L("Wound: %s", sWound);
	end
	if (sToken == "ROLL WOUND") or (sToken == "TIRA EN LA TABLA DE HERIDAS") then
		return L("Roll on the wound table");
	end
	if (sToken == "ROLL DEATH SAVE") or (sToken == "TIRA SALVACIÓN DE MUERTE") then
		return L("Roll a death save");
	end
	if sToken == "SALVACIÓN DE MUERTE" then
		return L("Fatal wound");
	end
	if (sToken == "NOT WOUNDED") or (sToken == "SIN DAÑO") then
		return L("Not wounded");
	end
	local sStatus = sToken:match("^STATUS: (.+)$") or sToken:match("^ESTADO: (.+)$");
	if sStatus then
		return L("Status: %s", sStatus);
	end
	-- Wound effects worded like the roll cards' tags ("+1 Stress").
	local tTag = readNote(sToken);
	if tTag and (tTag.sText ~= sToken) then
		return tTag.sText;
	end
	-- Anything else: the label sentence-cased, any value after a colon
	-- kept as written.
	local sHead, sValue = sToken:match("^([^:]+):%s*(.+)$");
	if sHead then
		return sentenceCase(sHead) .. ": " .. sValue;
	end
	return sentenceCase(sToken);
end

--
--	WOUND ROLLS FROM THE APPLIED CARD
--

-- With the ruleset's automatic wound rolls off (HRWND, its default), a PC
-- that takes a wound gets "[ROLL WOUND]" in the apply message and nothing
-- else: the wound type (the weapon's crit, "Gunshot [+]") is in the damage
-- roll, not in that message. The host, which applies the damage, adds it
-- as a marker "[CCWOUND <id>|<type>]" to the message, with an id every
-- client's copy of the card shares, so a roll made from one copy reports
-- into all of them. The card reads the marker and offers "Roll Wound".

ACTION_WOUND = "mothership_wound";
CARD_WOUND = "mothership_wound";
OOB_MSGTYPE_WOUND = "chatcards_mswound";
WOUND_MARK = "CCWOUND";

local _sApplyCrit = nil;
local _fOutputResult = nil;

-- "[CRIT: Gunshot [+]]" in the damage desc (the ruleset's own reading).
function getCritType(sDamage)
	local sCrit = (sDamage or ""):gsub("%[([%+%-])%]", "{%1}"):match("%[CRIT: ([^%]]-)%]");
	if not sCrit then
		return nil;
	end
	sCrit = StringManager.trim(sCrit:gsub("{([%+%-])}", "[%1]"));
	return (sCrit ~= "") and sCrit or nil;
end

-- Damage is applied on the host, from the apply OOB (ActionDamage's
-- OOB_MSGTYPE_APPLYDMG, whose sDamage is the damage roll's text). The hook
-- is that OOB's handler: wrapping applyDamage itself would not do, since
-- FG scripts call their own functions unqualified, past any replacement
-- (which is why Mothership en español re-registers the handler rather than
-- only replacing ActionDamage's functions). The wrapper notes the hit's
-- wound type ("" when it has none) and hands over to the current handler,
-- ActionDamage.handleApplyDamage — the Spanish extension's when loaded
-- (it loads first and sets it).
function onApplyDamageOOB(msgOOB)
	local sPrevious = _sApplyCrit;
	_sApplyCrit = getCritType(msgOOB and msgOOB.sDamage) or "";
	local bOK, vError = pcall(ActionDamage.handleApplyDamage, msgOOB);
	_sApplyCrit = sPrevious;
	if not bOK then
		error(vError, 0);
	end
end

function installApplyHooks()
	if ActionDamage and ActionDamage.handleApplyDamage and ActionDamage.OOB_MSGTYPE_APPLYDMG then
		OOBManager.registerOOBMsgHandler(ActionDamage.OOB_MSGTYPE_APPLYDMG, onApplyDamageOOB);
	end
	if not _fOutputResult and ActionsManager.outputResult then
		_fOutputResult = ActionsManager.outputResult;
		ActionsManager.outputResult = onOutputResult;
	end
end

-- A wound to roll or a death save to make: the card gets buttons, so the
-- message gets the marker (its id is the card's).
local function hasWoundToRoll(sText)
	return sText:match("%[ROLL WOUND%]") or sText:match("%[TIRA EN LA TABLA DE HERIDAS%]")
		or sText:match("%[ROLL DEATH SAVE%]") or sText:match("%[TIRA SALVACIÓN DE MUERTE%]");
end

-- The apply message, while a hit with a wound type is being applied: the
-- marker goes on the GM's (full) copy, which players also get when the
-- results are shown to them; the short player copy has no notes.
function onOutputResult(bTower, rSource, rTarget, rMessageGM, rMessagePlayer, ...)
	if _sApplyCrit and rMessageGM and hasWoundToRoll(rMessageGM.text or "") then
		rMessageGM.text = rMessageGM.text .. " [" .. WOUND_MARK .. " "
			.. ChatCardsManager.nextCardId() .. "|" .. _sApplyCrit .. "]";
	end
	return _fOutputResult(bTower, rSource, rTarget, rMessageGM, rMessagePlayer, ...);
end

-- The marker ("" type when the hit had none), the wounds left to roll and
-- whether a death save is called for, from the apply message's notes.
function readWoundMark(tTokens)
	local sId, sCrit = nil, nil;
	local nToRoll = 0;
	local bDeathSave = false;
	for _, sToken in ipairs(tTokens) do
		local sMarkId, sMarkCrit = sToken:match("^" .. WOUND_MARK .. " ([^|]+)|(.*)$");
		if sMarkId then
			sId, sCrit = sMarkId, sMarkCrit;
		elseif (sToken == "ROLL WOUND") or (sToken == "TIRA EN LA TABLA DE HERIDAS") then
			nToRoll = nToRoll + 1;
		elseif (sToken == "ROLL DEATH SAVE") or (sToken == "TIRA SALVACIÓN DE MUERTE") then
			bDeathSave = true;
		end
	end
	return sId, sCrit, nToRoll, bDeathSave;
end

local function getWoundTarget(tData)
	local sNode = ChatCardsManager.getActorNodeByName(tData.sTarget or "");
	local rActor = (sNode ~= "") and ActorManager.resolveActor(sNode) or nil;
	if not (rActor and ActorManager.isPC(rActor)) then
		return nil;
	end
	return rActor;
end

function getWoundLabel(_, sArg)
	local n = tonumber(sArg) or 1;
	return (n > 1) and L("Roll %s Wounds", n) or L("Roll Wound");
end

-- The GM, and the player who owns the wounded character.
function isWoundAvailable(tData)
	local rActor = getWoundTarget(tData);
	if not rActor then
		return false;
	end
	if Session.IsHost then
		return true;
	end
	local nodeActor = ActorManager.getCreatureNode(rActor);
	return nodeActor and DB.isOwner(nodeActor) or false;
end

-- The roll runs on the host: the wound tables may not be shared with the
-- players, and the wound effects write the sheet and the CT. A hit with no
-- wound type asks for one first (a small picker window); until a pick the
-- button stays (false: nothing happened yet).
function requestWoundRoll(tData, sArg)
	local rActor = getWoundTarget(tData);
	if not rActor then
		return nil;
	end
	local nCount = tonumber(sArg) or 1;
	if (tData.sCrit or "") == "" then
		local w = Interface.openWindow("chatcards_woundpicker", "");
		if w and w.setContext then
			w.setContext({
				sTarget = tData.sTarget or "",
				sCardId = tData.sCardId or "",
				nCount = nCount,
			});
		end
		return false;
	end
	sendWoundRequest(rActor, tData.sCardId or "", tData.sCrit, nCount);
	return nil;
end

-- The picker's choice: the card goes pending, as from a direct press.
function rollWoundAs(tContext, sType)
	local rActor = getWoundTarget(tContext);
	if not rActor then
		return;
	end
	ChatCardsManager.setCardActionPending(tContext.sCardId or "", ACTION_WOUND);
	sendWoundRequest(rActor, tContext.sCardId or "", sType, tContext.nCount or 1);
end

-- The wound roll is a real dice throw, like a roll on a table from the
-- tables list: one d10 per wound and table (read 0-9, a 10 is 0, as the
-- ruleset's tables are numbered), two for a type with [+] or [-] (the
-- higher or lower kept). The presser's client throws it; the host, which
-- has the tables, reads them (handleWoundOOB).
WOUND_ROLL_TYPE = "ccmswound";

-- "Gunshot [+]", "Bleeding and Gore", "Bleeding [+] or Gore [+]" (and the
-- Spanish "y"/"o"): the tables to roll, each with its advantage. An "or"
-- picks one at random, as the ruleset does.
function parseWoundParts(sCrit)
	local sSplit = " " .. (sCrit or "") .. " ";
	local bOr = sSplit:lower():match(" or ") or sSplit:lower():match(" o ");
	for _, sSep in ipairs({ " and ", " And ", " y ", " Y ", " or ", " Or ", " o ", " O ", "," }) do
		sSplit = sSplit:gsub(sSep:gsub("%p", "%%%0"), "|");
	end
	local tParts = {};
	for sPart in sSplit:gmatch("[^|]+") do
		local nAdv = sPart:match("%[%+%]") and 1 or (sPart:match("%[%-%]") and -1 or 0);
		local sType = StringManager.trim((sPart:gsub("%[[%+%-]%]", "")));
		if sType ~= "" then
			table.insert(tParts, { sType = sType, nAdv = nAdv });
		end
	end
	if bOr and (#tParts > 1) then
		tParts = { tParts[math.random(#tParts)] };
	end
	return tParts;
end

function sendWoundRequest(rActor, sCardId, sCrit, nCount)
	local tPlan = {};
	local aDice = {};
	for _ = 1, math.max(nCount or 1, 1) do
		for _, tPart in ipairs(parseWoundParts(sCrit)) do
			table.insert(tPlan, tPart.sType .. "~" .. tPart.nAdv);
			table.insert(aDice, "d10");
			if tPart.nAdv ~= 0 then
				table.insert(aDice, "d10");
			end
		end
	end
	if #tPlan == 0 then
		return;
	end
	local rRoll = {
		sType = WOUND_ROLL_TYPE,
		sDesc = "[WOUND] " .. (sCrit or ""),
		aDice = aDice,
		nMod = 0,
		sCCWoundPlan = table.concat(tPlan, ";"),
		sCCWoundCard = sCardId or "",
		sCCWoundCrit = sCrit or "",
		sCCWoundCount = tostring(nCount or 1),
	};
	ActionsManager.performAction(nil, rActor, rRoll);
end

-- The dice landed (on the client that threw them): the values to the host.
function onWoundRoll(rSource, _, rRoll)
	local tValues = {};
	for _, tDie in ipairs(rRoll.aDice or {}) do
		local n = tonumber(tDie.result) or 0;
		table.insert(tValues, tostring((n >= 10) and 0 or n));
	end
	local msgOOB = {
		type = OOB_MSGTYPE_WOUND,
		sCardId = rRoll.sCCWoundCard or "",
		sActorNode = ActorManager.getCreatureNodeName(rSource),
		sCrit = rRoll.sCCWoundCrit or "",
		nCount = rRoll.sCCWoundCount or "1",
		sPlan = rRoll.sCCWoundPlan or "",
		sValues = table.concat(tValues, ","),
	};
	if Session.IsHost then
		handleWoundOOB(msgOOB);
	else
		Comm.deliverOOBMessage(msgOOB, "");
	end
end

--
-- DEATH SAVE: the Warden's secret d10 (Mothership 1e: rolled under a cup
-- and revealed when someone checks the character's vitals). The apply card
-- offers it to the GM and the character's owner; either way the GM's
-- client throws it, in secret (players see no dice). The result is a card
-- for everyone: the GM's copy reads it, the players' copies show "???" for
-- the outcome and its effect (not even the text's length gives it away)
-- until the GM reveals it from the card's own buttons, to the character's
-- owner or to everyone. The apply card's note follows: the
-- outcome for the GM, "?" for each player until it is revealed to them.
--
ACTION_DEATH_SAVE = "mothership_deathsave";
ACTION_REVEAL_DEATH_OWNER = "mothership_revealdeathowner";
ACTION_REVEAL_DEATH_ALL = "mothership_revealdeathall";
-- The host's death save outcomes, by result card id.
local _tDeathSaves = {};
CARD_DEATH_SAVE = "mothership_deathsave";
DEATH_SAVE_ROLL_TYPE = "ccmsdeathsave";

-- The 1e death save table, d10 read 0-9: { from, to, outcome, effect }.
local _tDeathSave = {
	en = {
		{ 0, 0, "Unconscious", "Wake up in 2d10 minutes. Reduce max Health by 1d5." },
		{ 1, 2, "Unconscious and dying", "Die in 1d5 rounds unless someone intervenes." },
		{ 3, 4, "Comatose", "Only extraordinary measures can bring you back." },
		{ 5, 9, "Dead", "Roll up a new character." },
	},
	es = {
		{ 0, 0, "Inconsciente", "Despiertas en 2d10 minutos. Reduce tu Salud máxima en 1d5." },
		{ 1, 2, "Inconsciente y muriéndote", "Mueres en 1d5 rondas si nadie interviene." },
		{ 3, 4, "En coma", "Solo medidas extraordinarias pueden devolverte al mundo de los vivos." },
		{ 5, 9, "Muerto", "Crea un personaje nuevo." },
	},
};

-- The GM, and the player who owns the character (as the wound button).
function isDeathSaveAvailable(tData)
	return isWoundAvailable(tData);
end

-- The roll is the GM's secret throw whoever presses: a player's press asks
-- the host to throw it (and shows "Rolling death save..." until the
-- outcome's "?" arrives). Once per apply card: a second press (the GM and
-- the player at once) is ignored.
OOB_MSGTYPE_DEATHSAVE = "chatcards_msdeathsave";
local _tDeathSaveRolled = {};

function rollDeathSave(tData)
	if not getWoundTarget(tData) then
		return false;
	end
	if not Session.IsHost then
		Comm.deliverOOBMessage({
			type = OOB_MSGTYPE_DEATHSAVE,
			sCardId = tData.sCardId or "",
			sTarget = tData.sTarget or "",
		}, "");
		return nil;
	end
	throwDeathSave(tData);
	return nil;
end

function handleDeathSaveOOB(msgOOB)
	if Session.IsHost then
		throwDeathSave({ sCardId = msgOOB.sCardId, sTarget = msgOOB.sTarget });
	end
end

function throwDeathSave(tData)
	local rActor = getWoundTarget(tData);
	local sCardId = tData.sCardId or "";
	if not rActor or ((sCardId ~= "") and _tDeathSaveRolled[sCardId]) then
		return;
	end
	if sCardId ~= "" then
		_tDeathSaveRolled[sCardId] = true;
	end
	local rRoll = {
		sType = DEATH_SAVE_ROLL_TYPE,
		sDesc = "[DEATH SAVE]",
		aDice = { "d10" },
		nMod = 0,
		bSecret = true,
		sCCDeathCard = sCardId,
	};
	ActionsManager.performAction(nil, rActor, rRoll);
end

-- The players' copy of the result: no text at all, not even its length.
local HIDDEN_TEXT = "???";

-- The players other than the GM: the result card's hidden copy.
local function getPlayerUsers()
	local tUsers = {};
	for _, sUser in ipairs(User.getActiveUsers() or {}) do
		if sUser ~= User.getUsername() then
			table.insert(tUsers, sUser);
		end
	end
	return tUsers;
end

local function getActorOwner(rActor)
	local nodeActor = rActor and ActorManager.getCreatureNode(rActor);
	return nodeActor and (DB.getOwner(nodeActor) or "") or "";
end

local function getDeathSaveText(tResult)
	return tResult.sOutcome .. " (" .. tResult.nRoll .. ")";
end

-- On the host (the GM threw it): read the table, keep the outcome, and
-- send the result card (in clear to the GM, hidden from the players).
function onDeathSaveRoll(rSource, _, rRoll)
	if not Session.IsHost then
		return;
	end
	local n = tonumber(((rRoll.aDice or {})[1] or {}).result) or 0;
	if n >= 10 then
		n = 0;
	end
	local tTable = isSpanishLoaded() and _tDeathSave.es or _tDeathSave.en;
	local tRow = tTable[#tTable];
	for _, t in ipairs(tTable) do
		if (n >= t[1]) and (n <= t[2]) then
			tRow = t;
			break;
		end
	end
	local sResultId = ChatCardsManager.nextCardId();
	local tResult = {
		sTarget = rSource and ActorManager.getDisplayName(rSource) or "",
		sOwner = getActorOwner(rSource),
		sOutcome = tRow[3],
		sEffect = tRow[4],
		nRoll = n,
		sStyle = (n == 0) and "positive" or "negative",
		sApplyCardId = rRoll.sCCDeathCard or "",
	};
	_tDeathSaves[sResultId] = tResult;

	local tCard = {
		sCardType = CARD_DEATH_SAVE,
		sCardId = sResultId,
		sTarget = tResult.sTarget,
		sVerb = L("death save:"),
		sAmount = getDeathSaveText(tResult),
		sNotes = tResult.sEffect,
		sTags = "",
		sActions = ACTION_REVEAL_DEATH_OWNER .. "+" .. ACTION_REVEAL_DEATH_ALL,
	};
	ChatCardsManager.sendCardOOB(tCard, true);
	tCard.sAmount = HIDDEN_TEXT;
	tCard.sNotes = HIDDEN_TEXT;
	ChatCardsManager.sendCardOOB(tCard, false, getPlayerUsers());

	local sApplyId = tResult.sApplyCardId;
	ChatCardsManager.sendCardActionDone(sApplyId, ACTION_DEATH_SAVE, L("Death save: ?"), "",
		false, getPlayerUsers());
	ChatCardsManager.sendCardActionDone(sApplyId, ACTION_DEATH_SAVE,
		L("Death save: %s", getDeathSaveText(tResult)), tResult.sStyle, true);
end

function isRevealDeathOwnerAvailable(tData)
	local tResult = Session.IsHost and _tDeathSaves[tData.sCardId or ""];
	return tResult and (tResult.sOwner ~= "") and not tResult.bRevealedOwner
		and not tResult.bRevealedAll or false;
end

function isRevealDeathAllAvailable(tData)
	local tResult = Session.IsHost and _tDeathSaves[tData.sCardId or ""];
	return tResult and not tResult.bRevealedAll or false;
end

-- The clear text into the result card's copies of tUsers, and the apply
-- card's note for them.
local function revealDeathSaveTo(sResultId, tResult, tUsers)
	if #tUsers == 0 then
		return;
	end
	ChatCardsManager.sendCardUpdateOOB({
		sCardId = sResultId,
		sReveal = "1",
		sRevealAmount = getDeathSaveText(tResult),
		sRevealNotes = tResult.sEffect,
	}, false, tUsers);
	ChatCardsManager.sendCardActionDone(tResult.sApplyCardId, ACTION_DEATH_SAVE,
		L("Death save: %s", getDeathSaveText(tResult)), tResult.sStyle, false, tUsers);
end

function revealDeathSaveOwner(tData)
	local sResultId = tData.sCardId or "";
	local tResult = _tDeathSaves[sResultId];
	if not tResult or (tResult.sOwner == "") then
		return false;
	end
	tResult.bRevealedOwner = true;
	revealDeathSaveTo(sResultId, tResult, { tResult.sOwner });
	return L("Revealed to owner"), "";
end

function revealDeathSaveAll(tData)
	local sResultId = tData.sCardId or "";
	local tResult = _tDeathSaves[sResultId];
	if not tResult then
		return false;
	end
	tResult.bRevealedAll = true;
	revealDeathSaveTo(sResultId, tResult, getPlayerUsers());
	return L("Revealed to everyone"), "";
end

--
-- Recording a wound: the ruleset keeps only the count (wounds / max
-- wounds / injury); the table's result is chat text. The wound card offers
-- to write each wound into the sheet's conditions list ("conditionlist",
-- where the ruleset puts a panic effect's new condition), so the wound
-- stays on the character. The GM or the sheet's owner presses it, on their
-- own client (the owner may write their sheet).
--
ACTION_RECORD_WOUND = "mothership_recordwound";

local function getWoundCardActor(tData)
	local sNode = tData.sActorNode or "";
	local rActor = (sNode ~= "") and ActorManager.resolveActor(sNode) or nil;
	if not (rActor and ActorManager.isPC(rActor)) then
		return nil;
	end
	return rActor, ActorManager.getCreatureNode(rActor);
end

local function getCardWounds(tData)
	local tWounds = {};
	for sWound in (tData.sWounds or ""):gmatch("[^\n]+") do
		table.insert(tWounds, sWound);
	end
	return tWounds;
end

local function hasCondition(nodeActor, sText)
	for _, nodeCondition in ipairs(DB.getChildList(nodeActor, "conditionlist")) do
		if DB.getValue(nodeCondition, "condition", "") == sText then
			return true;
		end
	end
	return false;
end

function isRecordWoundAvailable(tData)
	local _, nodeActor = getWoundCardActor(tData);
	if not nodeActor then
		return false;
	end
	return Session.IsHost or DB.isOwner(nodeActor);
end

-- Already in the conditions list (pressed elsewhere, or written by hand).
function isWoundRecorded(tData)
	local _, nodeActor = getWoundCardActor(tData);
	local tWounds = getCardWounds(tData);
	if not nodeActor or (#tWounds == 0) then
		return false;
	end
	for _, sWound in ipairs(tWounds) do
		if not hasCondition(nodeActor, sWound) then
			return false;
		end
	end
	return true;
end

function recordWound(tData)
	local _, nodeActor = getWoundCardActor(tData);
	if not nodeActor then
		return nil;
	end
	for _, sWound in ipairs(getCardWounds(tData)) do
		if not hasCondition(nodeActor, sWound) then
			local nodeCondition = DB.createChild(DB.createChild(nodeActor, "conditionlist"));
			if nodeCondition then
				DB.setValue(nodeCondition, "condition", "string", sWound);
			end
		end
	end
	local sDone = L("Recorded in conditions");
	ChatCardsManager.sendCardActionDone(tData.sCardId or "", ACTION_RECORD_WOUND, sDone, "", false);
	return sDone, "";
end

local function isFatalSeverity(sSeverity)
	local s = (sSeverity or ""):lower();
	return s:match("fatal") or s:match("mortal");
end

-- A wound type to its table: Mothership en español's names when loaded
-- (its own type list, English names included), else the ruleset's.
function getWoundTableName(sType)
	if MothershipES and MothershipES.tWoundTypes then
		local fNorm = MothershipES.norm or function(x) return StringManager.trim(x:lower()); end;
		local sTable = MothershipES.tWoundTypes[fNorm(sType)];
		if sTable then
			return sTable;
		end
	end
	local tTables = (DataCommon and DataCommon.crit_woundtable) or {};
	if tTables[sType] then
		return tTables[sType];
	end
	for sKey, sTable in pairs(tTables) do
		if sKey:lower() == sType:lower() then
			return sTable;
		end
	end
	return nil;
end

-- On the host: each planned table read at its die (the kept one of two
-- with advantage), as the ruleset reads them with its automatic wound
-- rolls on; the wound's effects applied with the ruleset's wound effects
-- option (HREFF); a fatal injury fills the wound track. Then a card for
-- everyone, and the outcome into every copy of the applied card.
function handleWoundOOB(msgOOB)
	if not Session.IsHost then
		return;
	end
	local rActor = ActorManager.resolveActor(msgOOB.sActorNode);
	local nodeActor = rActor and ActorManager.getCreatureNode(rActor);
	if not nodeActor then
		return;
	end
	local tValues = {};
	for sValue in (msgOOB.sValues or ""):gmatch("[^,]+") do
		table.insert(tValues, tonumber(sValue) or 0);
	end
	local nCount = math.max(tonumber(msgOOB.nCount) or 1, 1);
	local tLines = {};
	local tSeverities = {};
	local tWounds = {};
	local bFatal = false;
	local iDie = 1;
	for sEntry in (msgOOB.sPlan or ""):gmatch("[^;]+") do
		local sType, sAdv = sEntry:match("^(.*)~(%-?%d+)$");
		local nAdv = tonumber(sAdv) or 0;
		local nTotal = tValues[iDie] or 0;
		iDie = iDie + 1;
		if nAdv ~= 0 then
			local nOther = tValues[iDie] or nTotal;
			iDie = iDie + 1;
			nTotal = (nAdv > 0) and math.max(nTotal, nOther) or math.min(nTotal, nOther);
		end
		local sTable = sType and getWoundTableName(sType);
		local nodeTable = sTable and TableManager.findTable(sTable);
		if not nodeTable then
			table.insert(tLines, L("No wound table for %s", sType or "?"));
		else
			local aResults = TableManager.getResults(nodeTable, nTotal, 0) or {};
			local sSeverity = (aResults[1] or {}).sText or "";
			local sEffect = (aResults[2] or {}).sText or "";
			table.insert(tSeverities, sSeverity);
			table.insert(tWounds, StringManager.trim(sSeverity .. ": " .. sEffect));
			table.insert(tLines, StringManager.trim(sSeverity .. ": " .. sEffect) .. " (" .. nTotal .. ")");
			if (OptionsManager.getOption("HREFF") == "on") and ActionDamage.applyWoundEffects then
				local sEffects = ActionDamage.applyWoundEffects(nodeActor, sEffect) or "";
				for _, sToken in ipairs(splitTokens(sEffects)) do
					local sLine = readApplyNote(sToken);
					if sLine then
						table.insert(tLines, sLine);
					end
				end
			end
			if isFatalSeverity(sSeverity) then
				bFatal = true;
			end
		end
	end
	if #tLines == 0 then
		return;
	end
	if bFatal then
		DB.setValue(nodeActor, "wounds", "number", DB.getValue(nodeActor, "maxwounds", 0));
	end

	ChatCardsManager.sendCardOOB({
		sCardType = CARD_WOUND,
		sTarget = ActorManager.getDisplayName(rActor),
		sVerb = L("suffers"),
		sAmount = (nCount > 1) and L("%s wounds", nCount) or L("a wound"),
		sTone = "negative",
		sOf = "(" .. (msgOOB.sCrit or "") .. ")",
		sNotes = table.concat(tLines, "\n"),
		sTags = "",
		-- "Record Wound": the wounds as conditions on the sheet.
		sAction = (#tWounds > 0) and ACTION_RECORD_WOUND or "",
		sCardId = ChatCardsManager.nextCardId(),
		sActorNode = msgOOB.sActorNode or "",
		sWounds = table.concat(tWounds, "\n"),
	});
	local sDone = (#tSeverities > 0) and L("Wound: %s", table.concat(tSeverities, ", ")) or L("Wound rolled");
	ChatCardsManager.sendCardActionDone(msgOOB.sCardId or "", ACTION_WOUND .. ":" .. nCount,
		sDone, "negative", false);
end

--
--	BROKEN ARMOR
--

-- "[ARMOR DESTROYED]" only changes a sheet whose armour is an inventory
-- item: the ruleset's destroyArmor unequips the worn armour (PCs), and
-- contractors (Health 0) get their AP zeroed. An NPC with Health keeps its
-- armour as plain numbers on its record (armorpoints / damagereduction —
-- the CT's Arm and DR), which destroyArmor never touches, so the hit is
-- announced and nothing changes. The applied card offers the GM a button
-- for those: an effect "Broken Armor" that zeroes Arm and DR while it is
-- on, holding the values it took (as fields of the effect node, so
-- players never see the NPC's stats in its name) to give them back when
-- it is removed. The ruleset itself never reads effects for armour; the
-- effect is the marker and the undo.

ACTION_BROKEN_ARMOR = "mothership_brokenarmor";
local FIELD_MARK = "chatcards_brokenarmor";
local FIELD_AP = "chatcards_brokenarmor_ap";
local FIELD_DR = "chatcards_brokenarmor_dr";

function getCTListPath()
	return (CombatManager and CombatManager.CT_LIST) or "combattracker.list";
end

-- Named in the table's language: "Armadura rota" alongside Mothership en
-- español (whose own text this adapter already reads), "Broken Armor"
-- otherwise.
function isSpanishLoaded()
	if Extension and Extension.getExtensions then
		for _, sName in ipairs(Extension.getExtensions() or {}) do
			local tInfo = Extension.getExtensionInfo and Extension.getExtensionInfo(sName);
			local sLabel = (type(tInfo) == "table") and (tInfo.sDisplayName or tInfo.sName or tInfo.name) or "";
			if (sName == "MothershipES") or (sLabel == "Mothership en español") then
				return true;
			end
		end
	end
	return false;
end

function getBrokenArmorName()
	return isSpanishLoaded() and "Armadura rota" or "Broken Armor";
end

-- The target's CT entry, when it is an NPC (PCs lose their armour through
-- their inventory already).
local function getBrokenArmorTarget(tData)
	local sNode = ChatCardsManager.getActorNodeByName(tData.sTarget or "");
	local rActor = (sNode ~= "") and ActorManager.resolveActor(sNode) or nil;
	if not rActor or ActorManager.isPC(rActor) then
		return nil;
	end
	local nodeCT = ActorManager.getCTNode(rActor);
	local nodeActor = ActorManager.getCreatureNode(rActor);
	if not (nodeCT and nodeActor) then
		return nil;
	end
	return rActor, nodeCT, nodeActor;
end

local function findBrokenArmorEffect(nodeCT)
	for _, nodeEffect in ipairs(DB.getChildList(nodeCT, "effects")) do
		if DB.getValue(nodeEffect, FIELD_MARK, 0) == 1 then
			return nodeEffect;
		end
	end
	return nil;
end

-- GM only, an NPC still holding armour, and not already broken.
function isBrokenArmorAvailable(tData)
	if not Session.IsHost then
		return false;
	end
	local _, nodeCT, nodeActor = getBrokenArmorTarget(tData);
	if not nodeCT then
		return false;
	end
	local nAP = DB.getValue(nodeActor, "armorpoints", 0);
	local nDR = DB.getValue(nodeActor, "damagereduction", 0);
	return ((nAP > 0) or (nDR > 0)) and (findBrokenArmorEffect(nodeCT) == nil);
end

-- A tray roll's total dropped on a CT entry or its token: plain damage,
-- through the same OOB request a dropped damage roll makes, so armour,
-- wounds and the apply card follow as for any hit. No source actor: the
-- tray roll has none. Through ActionDamage at call time, since Mothership
-- en español replaces its functions.
function applyDiceDrop(rTarget, nTotal, sLabel)
	if not (ActionDamage and ActionDamage.notifyApplyDamage) then
		return;
	end
	local sDesc = StringManager.trim("[DAMAGE] " .. (sLabel or ""));
	ActionDamage.notifyApplyDamage(nil, rTarget, false, sDesc, math.max(nTotal or 0, 0));
end

-- GM only, like the button: the target already carries the effect.
function isBrokenArmorApplied(tData)
	if not Session.IsHost then
		return false;
	end
	local _, nodeCT = getBrokenArmorTarget(tData);
	return nodeCT and (findBrokenArmorEffect(nodeCT) ~= nil) or false;
end

function applyBrokenArmor(tData)
	if not isBrokenArmorAvailable(tData) then
		return;
	end
	local rActor, _, nodeActor = getBrokenArmorTarget(tData);
	local nAP = DB.getValue(nodeActor, "armorpoints", 0);
	local nDR = DB.getValue(nodeActor, "damagereduction", 0);
	local nodeEffect = EffectManager.addEffect("", "", rActor,
		{ sName = getBrokenArmorName(), nDuration = 0, nGMOnly = 0 }, true);
	if not nodeEffect then
		return;
	end
	DB.setValue(nodeEffect, FIELD_MARK, "number", 1);
	DB.setValue(nodeEffect, FIELD_AP, "number", nAP);
	DB.setValue(nodeEffect, FIELD_DR, "number", nDR);
	DB.setValue(nodeActor, "armorpoints", "number", 0);
	DB.setValue(nodeActor, "damagereduction", "number", 0);
end

-- The effect is going: give the armour back. Only to a field still at 0,
-- so a value the GM set by hand meanwhile (a new armour) is kept. The
-- effect's CT entry is its creature node for an NPC.
function onEffectDeleted(nodeEffect)
	if DB.getValue(nodeEffect, FIELD_MARK, 0) ~= 1 then
		return;
	end
	local nodeCT = DB.getChild(nodeEffect, "...");
	local rActor = nodeCT and ActorManager.resolveActor(nodeCT);
	local nodeActor = rActor and ActorManager.getCreatureNode(rActor);
	if not nodeActor then
		return;
	end
	if DB.getValue(nodeActor, "armorpoints", 0) == 0 then
		DB.setValue(nodeActor, "armorpoints", "number", DB.getValue(nodeEffect, FIELD_AP, 0));
	end
	if DB.getValue(nodeActor, "damagereduction", 0) == 0 then
		DB.setValue(nodeActor, "damagereduction", "number", DB.getValue(nodeEffect, FIELD_DR, 0));
	end
end

-- What the notes say happened to the amount: armour taken off it, and
-- the wounds marked (one note per wound: "[WOUND]" on NPCs, the wound
-- table's result or "[ROLL WOUND]" on PCs).
local function readApplyOutcome(tTokens)
	local nReduced, nBlocked, nWounds = 0, 0, 0;
	for _, sToken in ipairs(tTokens) do
		local n = sToken:match("^ARMOR REDUCED DAMAGE BY (%d+)$") or sToken:match("^LA ARMADURA REDUCE EL DAÑO EN (%d+)$");
		if n then
			nReduced = nReduced + tonumber(n);
		end
		n = sToken:match("^ARMOR BLOCKED (%d+) DAMAGE$") or sToken:match("^LA ARMADURA BLOQUEA (%d+) DE DAÑO$");
		if n then
			nBlocked = nBlocked + tonumber(n);
		end
		if (sToken == "WOUND") or (sToken == "HERIDA")
				or sToken:match("^WOUND: ") or sToken:match("^HERIDA: ")
				or (sToken == "ROLL WOUND") or (sToken == "TIRA EN LA TABLA DE HERIDAS") then
			nWounds = nWounds + 1;
		end
	end
	return nReduced, nBlocked, nWounds;
end

local function plural(n, sOne, sMany)
	return n .. " " .. L((n == 1) and sOne or sMany);
end

-- "Damage [16] -> ..." (GM) or "Damage -> ..." (players): the kind and the
-- amount; nil for any other message.
local function readApplyKind(sText)
	local sKindWord, sAmount = sText:match("^(.-)%s*%[([^%]]+)%]%s*%->");
	if not sKindWord then
		sKindWord = sText:match("^(.-)%s*%->");
	end
	return sKindWord and _tApplyKinds[StringManager.trim(sKindWord)], sAmount;
end

-- What landed reads after the roll that did it (see setLateMessageTest).
function isApplyMessage(msg)
	return readApplyKind((type(msg) == "table") and msg.text or "") ~= nil;
end

function formatApplyMessage(msg, sText)
	local sKind, sAmount = readApplyKind(sText);
	if not sKind then
		return false;
	end
	local sTarget, sNotes = sText:match("%->%s*%[([^%]]+)%]%s*(.*)$");
	if not sTarget then
		return false;
	end
	sTarget = sTarget:gsub("^to ", ""):gsub("^a ", "");

	local nWounds = sAmount and tonumber(sAmount:match("^(%d+)%s*W$") or sAmount:match("^(%d+)%s*Her%.?$"));
	local nAmount = sAmount and tonumber(sAmount);
	local sVerb, sWhat;
	if sKind == "damage" then
		sVerb, sWhat = "takes", "damage";
		if nWounds then
			nAmount, sWhat = nWounds, (nWounds == 1) and "wound" or "wounds";
		end
	elseif sKind == "temp" then
		sVerb, sWhat = "gains", "temporary health";
	else
		sVerb, sWhat = "recovers", "health";
	end
	local tTokens = splitTokens(sNotes or "");
	local nReduced, nBlocked, nWoundsMarked = readApplyOutcome(tTokens);

	local tCard = { sTarget = sTarget, sVerb = L(sVerb), sAmount = "", sOf = "" };
	if not nAmount then
		-- The players' short copy carries no amount: under the card of the
		-- damage roll itself it adds nothing (see isAppliedByShownRoll).
		if (sKind == "damage") and (#tTokens == 0) and ChatCardsManager.isAppliedByShownRoll(sTarget, true,
				{ sLine1 = StringManager.capitalize(L("at %s", sTarget)), sOutcome = L("Damage") }) then
			return true;
		end
		tCard.sVerb = L(sVerb .. " " .. sWhat);
	elseif (sKind == "damage") and nWounds then
		-- Wound damage: the amount is wounds, and each one marked leaves a
		-- note, so what landed is the count (armour's DR may have saved
		-- some; a fatal wound or the last box stops the rest).
		local nLanded = math.min(nWoundsMarked, nWounds);
		tCard.sAmount = plural(nLanded, "wound", "wounds");
		tCard.sTone = (nLanded > 0) and "negative" or "";
		if nLanded < nWounds then
			tCard.sOf = L("out of %s", nWounds);
		end
	elseif sKind == "damage" then
		-- What the roll tried against what got through the armour (bleed
		-- ignores armour, and its message carries no armour notes).
		local nLanded = math.max(nAmount - nReduced - nBlocked, 0);
		tCard.sAmount = (nLanded > 0) and L("%s damage", nLanded) or L("no damage");
		tCard.sTone = (nLanded > 0) and "negative" or "";
		if nLanded < nAmount then
			tCard.sOf = L("out of %s", nAmount);
		end
	else
		tCard.sAmount = L("%s " .. sWhat, nAmount);
		tCard.sTone = "positive";
	end

	local tLines = {};
	local tTags = {};
	-- Wounds first: what the player most needs to see. Wound damage says
	-- it in the sentence already.
	if (nWoundsMarked > 0) and not nWounds then
		table.insert(tTags, { sText = "+" .. plural(nWoundsMarked, "Wound", "Wounds"), sStyle = "negative" });
	end
	for _, sToken in ipairs(tTokens) do
		local sLine, tTag = readApplyNote(sToken);
		if sLine then
			table.insert(tLines, sLine);
		end
		if tTag then
			table.insert(tTags, tTag);
		end
	end
	-- In play order, a row each: the wound, then the death save, then the
	-- armour. Wounds left to roll on the table (the ruleset's automatic
	-- wound rolls off) carry the hit's wound type the host marked.
	local tActions = {};
	local sWoundId, sCrit, nToRoll, bDeathSave = readWoundMark(tTokens);
	if sWoundId then
		if sCrit ~= "" then
			for i, sLine in ipairs(tLines) do
				if sLine == L("Roll on the wound table") then
					tLines[i] = sLine .. " (" .. sCrit .. ")";
				end
			end
		end
		if nToRoll > 0 then
			table.insert(tActions, ACTION_WOUND .. ":" .. nToRoll);
		end
		if bDeathSave then
			-- Its button, then its note (the reveal buttons ride the
			-- result card).
			table.insert(tActions, ACTION_DEATH_SAVE);
		end
		if #tActions > 0 then
			tCard.sCardId = sWoundId;
			tCard.sCrit = sCrit;
		end
	end
	for _, tTag in ipairs(tTags) do
		if tTag.sText == L("Armor destroyed") then
			-- "!": a row of its own, never beside the chips (a destroyed
			-- armour comes with three of them, which its long label
			-- would overlap).
			table.insert(tActions, "!" .. ACTION_BROKEN_ARMOR);
			break;
		end
	end
	tCard.sActions = table.concat(tActions, ";");
	tCard.sNotes = table.concat(tLines, "\n");
	tCard.sTags = ChatCardsManager.encodeTags(tTags);
	ChatCardsManager.addCard("chatcard_applied", tCard);
	return true;
end

function buildRollCard(rSource, rTarget, rRoll, tMessages)
	local tKind = _tKinds[rRoll.sType or ""];
	if not tKind then
		return nil;
	end

	local sDesc = rRoll.sDesc or "";
	local msg = findRollMessage(rRoll, tMessages);
	local sText = (msg and msg.text) or sDesc;
	-- The whole message is read, the desc included: the result tag rides
	-- the desc on roll-under rolls but only the message on panic checks.
	local tTokens = splitTokens(sText);
	-- Plain text is read past the desc, so its label ("Stress (6)") is not
	-- taken for something the roll produced.
	local sAfterDesc = sText;
	if (sDesc ~= "") and (sText:sub(1, #sDesc) == sDesc) then
		sAfterDesc = sText:sub(#sDesc + 1);
	end
	local _, tPlain = splitTokens(sAfterDesc);
	local sLabel = getDescLabel(sDesc);

	local tExtra = { tTags = {}, tResults = {} };
	-- The discarded advantage dice, back in the row (see onDecodeAdvantage).
	if (rRoll.sChatCardsDice or "") ~= "" then
		tExtra.sDice = rRoll.sChatCardsDice;
	end
	-- Result lines: what the roll produced first, then the notes' own.
	local tLines = {};
	local tNoteLines = {};
	-- The leading token is the roll's own tag ("CHECK vs 37", "PANIC CHECK").
	local nFirst = (sText:sub(1, 1) == "[") and 2 or 1;
	for i = nFirst, #tTokens do
		local sToken = tTokens[i];
		if _tOutcomes[sToken] then
			tExtra.sOutcome = L(_tOutcomes[sToken]);
		else
			local tTag, sLine = readNote(sToken);
			if tTag then
				table.insert(tExtra.tTags, tTag);
			end
			if sLine then
				table.insert(tNoteLines, sLine);
			end
		end
	end
	-- On a panic check, plain text past the desc is what the roll
	-- produced: the panic table's effect, one line per effect rolled.
	if tKind.bPanic then
		for _, sLine in ipairs(tPlain) do
			table.insert(tLines, sLine);
		end
	end
	for _, sLine in ipairs(tNoteLines) do
		table.insert(tLines, sLine);
	end
	for _, sLine in ipairs(tLines) do
		table.insert(tExtra.tResults, { sText = sLine });
	end

	if not tKind.fTitle then
		return tExtra;
	end
	tExtra.sTitle = tKind.fTitle(sLabel);
	tExtra.bNoModLine = true;
	if tKind.bDraggable then
		-- The desc as resolved: its tags (WOUNDS, AA, BLEED, CRIT) are what
		-- the ruleset's applyDamage reads. The drop runs the mod handler
		-- again (CoreRPG's actionDrop -> applyModifiers), and Mothership's
		-- re-encodes "[ADV]"/"[DIS]" by doubling the dice — which the
		-- already-present "[DROPPED n]" then never halves. The dice are
		-- already the kept ones, so the advantage tags go.
		tExtra.sRollType = rRoll.sType;
		tExtra.sRollDesc = sDesc:gsub(" %[ADV%]", ""):gsub(" %[DIS%]", "");
		tExtra.nRollMod = rRoll.nMod or 0;
		tExtra.sOutcome = L("Damage");
	end

	local nUnder = tonumber(sDesc:match("vs (%d+)%]"));
	local sUnder = (tKind.bUnder and nUnder) and L("Roll under %s", nUnder) or "";
	if tKind.bLabelLine then
		tExtra.sLine1 = sUnder;
		if rTarget then
			local sAt = L("at %s", ChatCardsManager.getActorName(rTarget));
			tExtra.sLine1 = (sUnder ~= "") and (sUnder .. ", " .. sAt) or StringManager.capitalize(sAt);
		end
		-- The weapon is the title; damage carries its dice ("Shotgun 4d10"),
		-- which the card's header draws next to the name.
		local sFormula = ChatCardsManager.buildDiceFormula(rRoll.aDice, rRoll.nMod or 0);
		if not tKind.bDraggable then
			tExtra.sTitle = (sLabel ~= "") and sLabel or tExtra.sTitle;
		elseif sFormula ~= "" then
			local sWeapon = sLabel:match("^(.-)%s*%d*d%d+%S*$") or sLabel;
			tExtra.sLine2 = StringManager.trim(sWeapon .. " " .. sFormula);
			tExtra.sFormula = sFormula;
		else
			tExtra.sLine2 = sLabel;
		end
	elseif tKind.bPanic then
		local sStress = sDesc:match("%((%d+)%)");
		tExtra.sLine1 = sStress and L("Roll over stress %s", sStress) or "";
	else
		tExtra.sLine1 = sUnder;
	end

	if tKind.bPanic then
		reportPanicResult(rRoll, tExtra.sOutcome or "");
	end
	tExtra.tActions = getRollActions(rSource, tExtra.tTags, tKind);
	-- With the ruleset applying stress itself (HRSTR on) there is no
	-- button, but the change still gets its stress card, after the roll's.
	if (OptionsManager.getOption("HRSTR") == "on") and rSource and ActorManager.isPC(rSource) then
		local tDeltas = getStressDeltas(tExtra.tTags);
		if #tDeltas > 0 then
			local bSecret = ChatCardsManager.isRollSecret(rRoll);
			tExtra.fAfterCard = function()
				for _, nDelta in ipairs(tDeltas) do
					reportAppliedStress(rSource, nDelta, bSecret);
				end
			end;
		end
	end
	return tExtra;
end

-- The stress changes a roll's tags report ("+1 Stress", "-2 Stress"): read
-- from the tag's own number, as its text may be translated.
function getStressDeltas(tTags)
	local tDeltas = {};
	for _, tTag in ipairs(tTags or {}) do
		if tTag.nStress then
			table.insert(tDeltas, tTag.nStress);
		end
	end
	return tDeltas;
end

-- The buttons a roll card offers, in the order they are played: the
-- stress the roll gives or takes first, then the panic check a critical
-- failure calls for (rolled against the stress just gained).
--  - Stress: only with the ruleset's "apply stress changes" option off
--    (HRSTR): on, the ruleset has already changed the sheet, and the tag
--    reports it. Off, the tag is what the rules say should happen, and
--    the button lets the player do it.
--  - Panic: only with the automatic panic option off (HRPAN): on, the
--    ruleset is already rolling it.
function getRollActions(rSource, tTags, tKind)
	local tActions = {};
	if not (rSource and ActorManager.isPC(rSource)) then
		return tActions;
	end
	if OptionsManager.getOption("HRSTR") ~= "on" then
		for _, nDelta in ipairs(getStressDeltas(tTags)) do
			table.insert(tActions, ACTION_STRESS .. ":" .. ((nDelta > 0) and "+" or "") .. nDelta);
		end
	end
	if not tKind.bPanic and hasPanicCheckTag(tTags) and (OptionsManager.getOption("HRPAN") ~= "on") then
		table.insert(tActions, ACTION_PANIC);
	end
	return tActions;
end

--
-- PANIC CHECK FROM A CRITICAL FAILURE'S CARD
--

ACTION_PANIC = "mothership_panic";
-- The roll-card id the panic roll answers to: a custom string field,
-- which survives the throw like sChatCardsRedrop.
local PANIC_CARD_FIELD = "sChatCardsPanicCard";

function hasPanicCheckTag(tTags)
	for _, tTag in ipairs(tTags or {}) do
		if tTag.bPanicCheck then
			return true;
		end
	end
	return false;
end

local function getCardActor(tData)
	local sNode = tData.sActorNode or "";
	if sNode == "" then
		return nil;
	end
	local rActor = ActorManager.resolveActor(sNode);
	if not (rActor and ActorManager.isPC(rActor)) then
		return nil;
	end
	return rActor;
end

-- The GM, and the player who owns the character that rolled.
function isOwnerAction(tData)
	local rActor = getCardActor(tData);
	if not rActor then
		return false;
	end
	if Session.IsHost then
		return true;
	end
	local nodeActor = ActorManager.getCreatureNode(rActor);
	return nodeActor and DB.isOwner(nodeActor) or false;
end

-- The ruleset's own panic roll (ActionPanic.getRoll, which Mothership en
-- español replaces with its Spanish one), stamped with the card's id.
function rollPanic(tData)
	local rActor = getCardActor(tData);
	if not (rActor and ActionPanic and ActionPanic.getRoll) then
		return;
	end
	local rRoll = ActionPanic.getRoll(rActor);
	rRoll[PANIC_CARD_FIELD] = tData.sCardId or "";
	ActionsManager.performAction(nil, rActor, rRoll);
end

-- A stamped panic roll resolved (on the rolling client): its outcome into
-- every copy of the card that offered it.
function reportPanicResult(rRoll, sOutcome)
	local sCardId = rRoll[PANIC_CARD_FIELD] or "";
	if (sCardId == "") or (sOutcome == "") then
		return;
	end
	local nTotal = rRoll.nTotal or ActionsManager.total(rRoll);
	local bPanic = (sOutcome == L("Panic!"));
	-- An English pass reads "Success" on its own card; the note says
	-- what it means here.
	local sText = L("Panic Check: %s (%s)", L(bPanic and "Panic!" or "Passed"), tostring(nTotal));
	ChatCardsManager.sendCardActionDone(sCardId, ACTION_PANIC, sText,
		bPanic and "negative" or "positive", ChatCardsManager.isRollSecret(rRoll));
end

--
-- STRESS FROM A ROLL'S CARD
--

ACTION_STRESS = "mothership_stress";
CARD_STRESS = "mothership_stress";

function getStressLabel(_, sArg)
	local n = tonumber(sArg) or 0;
	if n < 0 then
		return L("Remove %s Stress", -n);
	end
	return L("Add %s Stress", n);
end

-- Applied by whoever presses (the GM, or the player who owns the sheet,
-- which a player client may write): stress within its floor (the
-- character's minimum stress) and the ruleset's cap. What does not fit
-- over the cap is, by the rules, a stat or save loss the player picks,
-- so the card says how much rather than choosing one. Everyone gets a
-- card with the change and the stress now; every copy of the roll card
-- gets the note.
-- The stress card, for everyone: "**Ripley** gains **1 stress**." with
-- the stress now and, past the cap, how much to convert into a stat or
-- save loss (the rules leave the choice to the player).
function sendStressCard(rActor, nDelta, nChange, nNow, nMin, nMax, nExcess, bSecret)
	local tNotes = { L("Stress now %s (min %s, max %s)", nNow, nMin, nMax) };
	if nExcess > 0 then
		table.insert(tNotes, L("Max stress exceeded by %s: convert it into a stat or save loss", nExcess));
	end
	local sVerb = L((nDelta > 0) and "gains" or "loses");
	local sAmount = L("%s stress", nChange);
	if nChange == 0 then
		sVerb = L((nDelta > 0) and "is already at max stress" or "is already at minimum stress");
		sAmount = "";
	end
	ChatCardsManager.sendCardOOB({
		sCardType = CARD_STRESS,
		sTarget = ActorManager.getDisplayName(rActor),
		sVerb = sVerb,
		sAmount = sAmount,
		sTone = (nDelta > 0) and "negative" or "positive",
		sNotes = table.concat(tNotes, "\n"),
		sTags = "",
	}, bSecret);
end

-- A change the ruleset already made (HRSTR on): the card reads the sheet
-- as the ruleset left it. Its message only reports a gain it made in full
-- (at the cap it reports "Max Stress" instead), so the amount is the tag's.
function reportAppliedStress(rActor, nDelta, bSecret)
	local nodeActor = ActorManager.getCreatureNode(rActor);
	if not nodeActor then
		return;
	end
	local nMax = (DataCommon and DataCommon.maxstress) or 20;
	local nMin = DB.getValue(nodeActor, "minstress", 0);
	local nNow = DB.getValue(nodeActor, "stress", 0);
	sendStressCard(rActor, nDelta, math.abs(nDelta), nNow, nMin, nMax, 0, bSecret);
end

function applyStress(tData, sArg)
	local rActor = getCardActor(tData);
	local nDelta = tonumber(sArg) or 0;
	if not rActor or (nDelta == 0) then
		return nil;
	end
	local nodeActor = ActorManager.getCreatureNode(rActor);
	local nMax = (DataCommon and DataCommon.maxstress) or 20;
	local nMin = DB.getValue(nodeActor, "minstress", 0);
	local nOld = DB.getValue(nodeActor, "stress", 0);
	local nNew = math.max(math.min(nOld + nDelta, nMax), nMin);
	local nExcess = math.max(nOld + nDelta - nMax, 0);
	DB.setValue(nodeActor, "stress", "number", nNew);

	local nChange = math.abs(nNew - nOld);
	sendStressCard(rActor, nDelta, nChange, nNew, nMin, nMax, nExcess, false);

	local sSigned = ((nDelta > 0) and "+" or "-") .. nChange;
	local sDone = (nChange == 0) and L("Stress %s", nNew) or L("%s Stress applied (now %s)", sSigned, nNew);
	local sStyle = (nDelta > 0) and "negative" or "positive";
	local sSpec = ACTION_STRESS .. ":" .. sArg;
	ChatCardsManager.sendCardActionDone(tData.sCardId or "", sSpec, sDone, sStyle, false);
	return sDone, sStyle;
end
