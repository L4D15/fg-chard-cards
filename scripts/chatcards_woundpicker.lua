--
-- ChatCards (Mothership): wound type picker. Opened by the applied card's
-- Roll Wound button when the hit carried no wound type; a pick rolls the
-- wounds on that table (ChatCardsMothership.rollWoundAs) and closes. The
-- types are named in the table's language (Spanish alongside Mothership en
-- español), which is also how their tables are found.
--

local _tContext = nil;
local _tTypes = {};

function onInit()
	local L = ChatCardsMothership.L;
	if title and title.setValue then
		title.setValue(L("Wound Type"));
	end
	_tTypes = ChatCardsMothership.getWoundTypeNames();
	for i, sType in ipairs(_tTypes) do
		local cButton = self["type" .. i];
		if cButton then
			cButton.setText(sType);
		end
	end
end

-- t: the applied card's data plus nCount (wounds to roll).
function setContext(t)
	_tContext = t;
	local L = ChatCardsMothership.L;
	local sTarget = (t and t.sTarget) or "";
	local nCount = (t and t.nCount) or 1;
	prompt.setValue(sTarget .. ": " .. ((nCount > 1) and L("%s wounds", nCount) or L("1 wound")));
	-- The ruleset's utility window is dark and its text fonts are black.
	prompt.setColor("FFFFFFFF");
end

function pickType(n)
	local sType = _tTypes[n];
	if _tContext and sType then
		ChatCardsMothership.rollWoundAs(_tContext, sType);
	end
	close();
end
