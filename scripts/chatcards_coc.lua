--
-- ChatCards: Call of Cthulhu 7E adapter (ruleset by DIE Hard Gaming).
-- The ruleset decides every outcome inside its result handlers and writes
-- it only into the chat message ("[HRD][SKILL] Spot Hidden (30%) [Success]
-- (Spend 5 of your 50 luck to succeed.)"), so nothing structured is there
-- to hook: like Mothership's, this adapter builds its cards from the roll
-- and the messages its handler sent (ChatCardsCore.setRollCardBuilder).
-- The ruleset's words are compared through Interface.getString, so an
-- extension that translates its strings keeps working.
-- See Docs/CallOfCthulhu7E.md.
--

ACTION_LUCK = "coc_luck";

local function str(sRes)
	return Interface.getString(sRes) or "";
end

local function trim(s)
	return StringManager.trim(s or "");
end

function onInit()
	if not ChatCardsManager.isRuleset("CallOfCthulhu7E") then
		return;
	end

	-- The chat frame has a thin border, but a green rule runs across it 47px
	-- from the top: the cards start under it.
	ChatCardsManager.setChatInsets({ nLeft = 18, nRight = 22, nTop = 54 });

	-- The difficulty and bonus/penalty tags come before the roll's own.
	ChatCardsManager.registerRollTags({ "ABILITY", "SPEED", "DRIVE", "HRD", "EXT", "BON", "PEN" });
	ChatCardsCore.setRollCardBuilder(buildRollCard);
	-- Extreme damage without impaling is the maximum, with no dice left.
	ChatCardsCore.registerDicelessRollTypes({ "damage" });
	ChatCardsCore.setLateMessageTest(isLateMessage);
	ChatCardsCore.registerLateOOBTypes({ (ActionDamage and ActionDamage.OOB_MSGTYPE_APPLYDMG) or "applydmg" });
	ChatCardsManager.registerMessageFormatter(formatApplyMessage);
	ChatCardsManager.registerMessageFormatter(formatSanityMessage);
	ChatCardsManager.setDiceDropHandler(applyDiceDrop);
	ChatCardsManager.registerCardAction(ACTION_LUCK, {
		sIcon = "button_roll",
		fLabel = getLuckLabel,
		fAvailable = isLuckAvailable,
		fRun = spendLuck,
	});
end

--
--	ROLL CARDS
--

-- "[BON][HRD][SKILL] Spot Hidden (30%)" -> { "BON", "HRD", "SKILL" },
-- "Spot Hidden (30%)".
local function splitDesc(sDesc)
	local tTags = {};
	local sRest = trim(sDesc);
	while true do
		local sTag, sAfter = sRest:match("^%[([^%]]*)%]%s*(.*)$");
		if not sTag then
			return tTags, sRest;
		end
		table.insert(tTags, sTag);
		sRest = sAfter;
	end
end

-- "Fighting (Brawl) (60%)" -> "Fighting (Brawl)", 60. NPC skills carry their
-- chance without the percent sign, which the ruleset doesn't rate.
local function splitRating(sText)
	local nStart, _, sRating = sText:find("%((%d+)%%%)");
	if not nStart then
		nStart, _, sRating = sText:find("%((%d+)%)%s*$");
		return trim(nStart and sText:sub(1, nStart - 1) or sText), tonumber(sRating), false;
	end
	return trim(sText:sub(1, nStart - 1)), tonumber(sRating), true;
end

-- The message carrying the roll (the damage message has no dice when
-- extreme damage is a fixed number, so the desc finds it).
local function getResultText(rRoll, tMessages)
	local sDesc = rRoll.sDesc or "";
	for _, msg in ipairs(tMessages or {}) do
		local sText = msg.text or "";
		if sText:sub(1, #sDesc) == sDesc then
			return sText:sub(#sDesc + 1);
		end
	end
	return "";
end

local _tOutcomes = {
	"message_critical_success", "message_extreme_success", "message_hard_success",
	"message_regular_success", "message_success", "message_fail", "message_fumble",
};

-- The chase speed roll writes its outcomes in English and another case, so
-- they are matched caseless and worded as the ruleset's strings.
local function readOutcome(sResult)
	local sLower = sResult:lower();
	for _, sRes in ipairs(_tOutcomes) do
		local sWord = str(sRes);
		if (sWord ~= "") and sLower:find("[" .. sWord:lower() .. "]", 1, true) then
			return sWord;
		end
	end
	return "";
end

-- "(Spend 5 of your 50 luck to make it a Hard Success.)" -> 5, and the
-- success it buys: "success", "hard" or "extreme".
local _tLuckOffers = {
	{ sKey = "extreme", sRes = "message_luck_to_make_it_an_Extreme_Success", sOutcomeRes = "message_extreme_success" },
	{ sKey = "hard", sRes = "message_luck_to_make_it_an_Hard_Success", sOutcomeRes = "message_hard_success" },
	{ sKey = "success", sRes = "message_luck_to_succeed", sOutcomeRes = "message_success" },
};

local function readLuckOffer(sResult)
	local sSpend = str("message_spend");
	for _, tOffer in ipairs(_tLuckOffers) do
		local nEnd = sResult:find(str(tOffer.sRes), 1, true);
		local nStart = nEnd and sResult:find("(" .. sSpend .. " ", 1, true);
		if nStart and (nStart < nEnd) then
			local nCost = tonumber(sResult:sub(nStart + #sSpend + 2, nEnd):match("^(%d+)"));
			if nCost and (nCost > 0) then
				return nCost, tOffer.sKey, sResult:sub(nStart + 1):match("^([^%)]*)");
			end
		end
	end
	return nil;
end

-- Chips for the roll's difficulty and its bonus or penalty dice.
local function getModeTags(tDescTags, rRoll)
	local tTags = {};
	local tSet = {};
	for _, sTag in ipairs(tDescTags) do
		tSet[sTag] = true;
	end
	if tSet["EXT"] then
		table.insert(tTags, { sText = "Extreme" });
	elseif tSet["HRD"] then
		table.insert(tTags, { sText = "Hard" });
	end
	if tSet["BON"] or tSet["PEN"] then
		local nDice = 0;
		for _, d in ipairs(rRoll.aDice or {}) do
			if (type(d) == "table") and (d.type == "t100") then
				nDice = nDice + 1;
			end
		end
		local sText = (tSet["BON"] and "Bonus" or "Penalty") .. ((nDice == 1) and " die" or " dice");
		if nDice > 1 then
			sText = nDice .. " " .. sText:lower();
		end
		table.insert(tTags, { sText = sText, sStyle = tSet["BON"] and "positive" or "negative" });
	end
	return tTags, tSet;
end

-- What the roll had to meet. A set difficulty has a single target (the
-- ruleset already halved it); otherwise the three levels of success.
local function getTargetLine(nRating, bRated, tSet)
	if not nRating then
		return "";
	end
	if tSet["EXT"] or tSet["HRD"] or not bRated then
		return string.format("Target %d%%", nRating);
	end
	return string.format("Target %d%% (hard %d, extreme %d)", nRating,
		math.floor(nRating / 2), math.floor(nRating / 5));
end

-- Roll types whose d100 is rated against a chance, and the title when the
-- desc brings none.
local _tChecks = {
	ability = "Check", skill = "Skill Check", attack = "Attack",
	percentile = "Percentile Roll", speed = "Speed Check",
};

function buildRollCard(rSource, rTarget, rRoll, tMessages)
	local sType = rRoll.sType or "";
	if sType == "damage" then
		return buildDamageCard(rTarget, rRoll);
	end
	if not _tChecks[sType] and (sType ~= "dice") then
		return nil;
	end

	local tDescTags, sText = splitDesc(rRoll.sDesc);
	local tTags, tSet = getModeTags(tDescTags, rRoll);
	local tExtra = { tTags = tTags, nTotal = ActionsManager.total(rRoll) };
	if sType == "dice" then
		-- Tray dice: the default card, without the tags in its title.
		tExtra.sTitle = sText;
		return tExtra;
	end

	local sLabel, nRating, bRated = splitRating(sText);
	local sResult = getResultText(rRoll, tMessages);
	tExtra.bNoModLine = true;
	tExtra.sFormula = "d100" .. ChatCardsManager.formatMod(rRoll.nMod);
	tExtra.sTitle = (sLabel ~= "") and sLabel or _tChecks[sType];
	if (sType == "speed") and (sLabel ~= "") then
		-- "[SPEED] Check", "[DRIVE] Check": the tag says which.
		tExtra.sTitle = StringManager.capitalize((tDescTags[#tDescTags] or ""):lower()) .. " " .. sLabel;
	end
	tExtra.sLine1 = getTargetLine(nRating, bRated, tSet);
	if rTarget then
		local sAt = "at " .. ChatCardsManager.getActorName(rTarget);
		tExtra.sLine1 = (tExtra.sLine1 ~= "") and (tExtra.sLine1 .. ", " .. sAt) or StringManager.capitalize(sAt);
	end
	tExtra.sOutcome = readOutcome(sResult);
	-- A volley from the combat tracker numbers its attacks from the second.
	for _, sTag in ipairs(tDescTags) do
		local sOrder = sTag:match("#(%d+)$");
		if sOrder then
			table.insert(tExtra.tTags, { sText = "#" .. sOrder });
		end
	end
	local sMod = ChatCardsManager.formatMod(rRoll.nMod);
	if sMod ~= "" then
		table.insert(tExtra.tTags, { sText = sMod });
	end

	local nCost, sKey, sOffer = readLuckOffer(sResult);
	if nCost then
		if rSource and ActorManager.isPC(rSource) then
			tExtra.tActions = { ACTION_LUCK .. ":" .. nCost .. "," .. sKey };
		else
			tExtra.tResults = { { sText = sOffer } };
		end
	end
	return tExtra;
end

-- "[EXT][DAMAGE] .38 Revolver (1D10|DB|Imp)". The damage bonus dice are in
-- the roll; the clauses only say so.
function buildDamageCard(rTarget, rRoll)
	-- One roll against several targets: a card for the roll, and what each
	-- one takes on the applied cards.
	if rTarget and rTarget.nOrder and (rTarget.nOrder ~= 1) then
		return false;
	end
	local tDescTags, sText = splitDesc(rRoll.sDesc);
	local sWeapon, sClauses = sText:match("^(.-)%s*%(([^%(]*)%)%s*$");
	sWeapon = trim(sWeapon or sText);
	local tTags, tSet = getModeTags(tDescTags, rRoll);
	if tSet["EXT"] then
		tTags[1].sStyle = "positive";
	end
	for _, sClause in ipairs(StringManager.split(sClauses or "", "|", true)) do
		if sClause == "Imp" then
			table.insert(tTags, { sText = "Impales" });
		elseif sClause == "DB" then
			table.insert(tTags, { sText = "Damage bonus" });
		elseif sClause == "half DB" then
			table.insert(tTags, { sText = "Half damage bonus" });
		end
	end

	-- A negative damage bonus is a custom die that always shows -1 or -2
	-- ("d1c", "d2c" once resolved): a modifier, in the formula.
	local aDice = {};
	local nMod = rRoll.nMod or 0;
	for _, d in ipairs(rRoll.aDice or {}) do
		local sMinus = (type(d) == "table") and (d.type or ""):match("^[dm]([12])c?$");
		if sMinus then
			nMod = nMod - tonumber(sMinus);
		else
			table.insert(aDice, d);
		end
	end
	-- Without dice (extreme damage) the total already says it all.
	local sFormula = (#aDice > 0) and ChatCardsManager.buildDiceFormula(aDice, nMod) or "";

	local nTotal = ActionsManager.total(rRoll);
	return {
		sTitle = "Damage",
		bNoModLine = true,
		sLine2 = trim(sWeapon .. " " .. sFormula),
		sFormula = sFormula,
		tTags = tTags,
		nTotal = nTotal,
		sOutcome = "Damage",
		-- Dropped on a token it applies what was rolled: a fixed number, so
		-- the ruleset neither halves the bonus again nor makes it extreme.
		sRollType = "damage",
		sRollDesc = trim(string.format("[%s] %s", str("action_damage_tag"), sWeapon)),
		nRollMod = nTotal,
		sRollDice = "-",
	};
end

--
--	SPENDING LUCK
--

local function getLuckActorNode(tData)
	local rActor = ((tData.sActorNode or "") ~= "") and ActorManager.resolveActor(tData.sActorNode) or nil;
	if not (rActor and ActorManager.isPC(rActor)) then
		return nil;
	end
	return ActorManager.getCreatureNode(rActor);
end

local function readLuckArg(sArg)
	local sCost, sKey = (sArg or ""):match("^(%d+),(%a+)$");
	local sOutcome = "";
	for _, tOffer in ipairs(_tLuckOffers) do
		if tOffer.sKey == sKey then
			sOutcome = str(tOffer.sOutcomeRes);
		end
	end
	return tonumber(sCost) or 0, sOutcome;
end

function getLuckLabel(_, sArg)
	local nCost, sOutcome = readLuckArg(sArg);
	return string.format("Spend %d Luck: %s", nCost, sOutcome);
end

-- The GM and the character's own player, while the Luck is still there.
function isLuckAvailable(tData, sArg)
	local nodeActor = getLuckActorNode(tData);
	if not nodeActor or not (Session.IsHost or DB.isOwner(nodeActor)) then
		return false;
	end
	local nCost = readLuckArg(sArg);
	return (nCost > 0) and (DB.getValue(nodeActor, "abilities.luck", 0) >= nCost);
end

function spendLuck(tData, sArg)
	if not isLuckAvailable(tData, sArg) then
		return false;
	end
	local nodeActor = getLuckActorNode(tData);
	local nCost, sOutcome = readLuckArg(sArg);
	local nLeft = DB.getValue(nodeActor, "abilities.luck", 0) - nCost;
	DB.setValue(nodeActor, "abilities.luck", "number", nLeft);

	local sDone = string.format("%s, %d Luck spent (%d left)", sOutcome, nCost, nLeft);
	ChatCardsManager.sendCardActionDone(tData.sCardId or "", ACTION_LUCK .. ":" .. sArg, sDone, "positive", false);
	return sDone, "positive";
end

--
--	DAMAGE APPLIED
--

-- "[7] -> [to Harvey Walters] [Major Wound] [Armor absorbs 2 damage]": the
-- amount is what got through the armour. The players' copy stops at the
-- target.
local function parseApplyMessage(sText)
	local sAmount, sNotes = (sText or ""):match("^%[(%-?%d+)%]%s*%->%s*(.*)$");
	local sTarget = sNotes and sNotes:match("^%[to ([^%]]+)%]");
	if not sTarget then
		return nil;
	end
	local tTokens = {};
	for sToken in sNotes:sub(#sTarget + 6):gmatch("%[([^%]]*)%]") do
		table.insert(tTokens, trim(sToken));
	end
	return sTarget, tonumber(sAmount) or 0, tTokens;
end

-- What a roll brings about reads after its card (see setLateMessageTest):
-- the damage that landed, and the insanity a passed Realization
-- check gives.
function isLateMessage(msg)
	local sText = (type(msg) == "table") and msg.text or "";
	return (parseApplyMessage(sText) ~= nil) or ((sText ~= "") and (sText == str("message_temporary_insanity")));
end

function formatApplyMessage(_, sText)
	local sTarget, nAmount, tTokens = parseApplyMessage(sText);
	if not sTarget then
		return false;
	end

	local tSevere = {
		[str("message_instant_death")] = true,
		[str("message_major_wound")] = true,
		[str("message_serious_damage")] = true,
		[str("message_dying")] = true,
		[str("message_dead")] = true,
		[str("message_unconscious")] = true,
		[str("message_incapacitated")] = true,
	};
	local sArmorRoll = str("message_armor_value");
	local sStatus = str("combat_tag_status") .. ": ";
	local nAbsorbed = 0;
	local tTags = {};
	local tShown = {};
	local function addTag(sTag, sStyle)
		if (sTag ~= "") and not tShown[sTag] then
			tShown[sTag] = true;
			table.insert(tTags, { sText = sTag, sStyle = sStyle });
		end
	end
	for _, sToken in ipairs(tTokens) do
		if sToken == str("message_regular_damage") then
			-- Nothing to add to the sentence.
		elseif sToken == str("message_armor_abosrbs_all") then
			addTag(sToken, "positive");
		elseif (sArmorRoll ~= "") and (sToken:sub(1, #sArmorRoll) == sArmorRoll) then
			-- "Armor: 1d6=3"
			addTag("Armor roll " .. trim(sToken:sub(#sArmorRoll + 1)):gsub("=", " = "));
		elseif sToken:match("^Armor absorbs (%d+)") or (sToken:find(str("message_armor_abosrbs"), 1, true) == 1) then
			nAbsorbed = tonumber(sToken:match("(%d+)")) or 0;
			addTag("Armor absorbs " .. nAbsorbed, "positive");
		elseif sToken:sub(1, #sStatus) == sStatus then
			local sNew = sToken:sub(#sStatus + 1);
			addTag(sNew, tSevere[sNew] and "negative" or nil);
		else
			addTag(sToken, tSevere[sToken] and "negative" or nil);
		end
	end

	ChatCardsManager.addCard("chatcard_applied", {
		sTarget = sTarget,
		sVerb = "takes",
		sAmount = (nAmount > 0) and (nAmount .. " damage") or "no damage",
		sTone = (nAmount > 0) and "negative" or "",
		sOf = (nAbsorbed > 0) and ("out of " .. (nAmount + nAbsorbed)) or "",
		sNotes = "",
		sTags = ChatCardsManager.encodeTags(tTags),
	});
	return true;
end

-- Tray dice dropped on a token apply as damage, like the damage roll's.
function applyDiceDrop(rTarget, nTotal, sLabel)
	if ActionDamage and ActionDamage.notifyApplyDamage then
		ActionDamage.notifyApplyDamage(nil, rTarget, false, "damage", sLabel or "", math.max(nTotal or 0, 0));
	end
end

--
--	SANITY
--

-- Sanity notices arrive in the character's name with a bare sentence
-- ("Gains an indefinite insanity."): the card joins both.
function formatSanityMessage(msg, sText)
	local sSender = msg.sender or "";
	if sSender == "" then
		return false;
	end
	local bInsanity = (sText == str("message_temporary_insanity")) or (sText == str("message_indefiniate_insanity"));
	if (sText == "") or not (bInsanity or (sText == str("message_reset_sanity"))) then
		return false;
	end
	local tCard = { sTarget = sSender, sVerb = "", sAmount = "", sOf = "", sNotes = "", sTags = "" };
	if bInsanity then
		local sVerb, sWhat = sText:gsub("%.$", ""):match("^(%S+)%s+(.+)$");
		tCard.sVerb = (sVerb or ""):lower();
		tCard.sAmount = sWhat or sText;
		tCard.sTone = "negative";
	else
		tCard.sVerb = "starts a new session: starting Sanity reset";
	end
	ChatCardsManager.addCard("chatcard_applied", tCard);
	return true;
end
