--[[----------------------------------------------------------------------------
    SCPF | keycards.shared -- card definitions and the access rule (pure)
    ----------------------------------------------------------------------------
    Five numbered levels plus an Omni card. A keypad has one required level and
    optionally one access group; a card opens it when any of its levels is at
    least the required level, or when it is Omni. Access groups reuse
    `Roles.HasAccess`, so a role can open a door without carrying a card.

    Pure: no players, no entities, no net. The server module and the specs use
    the same `CanUse` decision, which is the point -- a UI hint must never be
    the thing that authorises a door.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Keycards and SCPF.Keycards.CanUse then return end

_G.SCPF = _G.SCPF or {}

local Keycards = SCPF.Keycards or {}
SCPF.Keycards = Keycards

Keycards.MaxLevel = 5
Keycards.Omni = 6
Keycards.MaxRequired = 6

-- Display data only. The classes are the SWEPs in `lua/weapons/`; colours are
-- deliberately distinct enough to tell cards apart in a dark corridor.
Keycards.Cards = {
	{ level = 1, class = "weapon_scpf_keycard_l1", name = "Level 1 Keycard", colour = { 120, 190, 120 } },
	{ level = 2, class = "weapon_scpf_keycard_l2", name = "Level 2 Keycard", colour = { 100, 160, 220 } },
	{ level = 3, class = "weapon_scpf_keycard_l3", name = "Level 3 Keycard", colour = { 220, 190, 90 } },
	{ level = 4, class = "weapon_scpf_keycard_l4", name = "Level 4 Keycard", colour = { 220, 130, 70 } },
	{ level = 5, class = "weapon_scpf_keycard_l5", name = "Level 5 Keycard", colour = { 210, 90, 90 } },
	{ level = 6, class = "weapon_scpf_keycard_omni", name = "Omni Keycard", colour = { 200, 120, 220 } },
}

local CLASS_TO_LEVEL = {}
for i = 1, #Keycards.Cards do
	local card = Keycards.Cards[i]
	CLASS_TO_LEVEL[card.class] = card.level
end
Keycards.ClassToLevel = CLASS_TO_LEVEL

--- @param level number|nil
--- @return string|nil
function Keycards.CardClass(level)
	local value = tonumber(level)
	if not value then return nil end
	for i = 1, #Keycards.Cards do
		if Keycards.Cards[i].level == value then return Keycards.Cards[i].class end
	end
	return nil
end

--- @param weaponClass any
--- @return number|nil
function Keycards.LevelForClass(weaponClass)
	if type(weaponClass) ~= "string" then return nil end
	return CLASS_TO_LEVEL[weaponClass]
end

--- @param level number
--- @return table|nil
function Keycards.CardForLevel(level)
	local value = tonumber(level)
	if not value then return nil end
	for i = 1, #Keycards.Cards do
		if Keycards.Cards[i].level == value then return Keycards.Cards[i] end
	end
	return nil
end

--- Normalises "1, 3,5", { 1, 3, 5 } or 3 into a sorted, de-duplicated level
--- list. Out-of-range values are dropped rather than clamped: a typo must not
--- silently grant the highest card.
--- @param list any
--- @return table levels
function Keycards.ParseLevels(list)
	local values = {}
	if type(list) == "string" then
		for piece in string.gmatch(list, "[^,;%s]+") do values[#values + 1] = tonumber(piece) end
	elseif type(list) == "table" then
		for i = 1, #list do values[#values + 1] = tonumber(list[i]) end
	else
		values[1] = tonumber(list)
	end

	local seen, out = {}, {}
	for i = 1, #values do
		local value = values[i]
		if value and value % 1 == 0 and value >= 1 and value <= Keycards.MaxRequired then
			if not seen[value] then
				seen[value] = true
				out[#out + 1] = value
			end
		end
	end
	table.sort(out)
	return out
end

--- The one access rule. `requiredLevel` 0/nil means the pad is open.
--- @param cardLevels any table|number|string of levels the player carries
--- @param requiredLevel number|nil
--- @return boolean
function Keycards.CanUse(cardLevels, requiredLevel)
	local required = tonumber(requiredLevel) or 0
	if required <= 0 then return true end
	if required > Keycards.MaxRequired then return false end

	local levels = cardLevels
	if type(levels) ~= "table" then levels = Keycards.ParseLevels(levels) end

	for i = 1, #levels do
		local level = tonumber(levels[i])
		if level == Keycards.Omni then return true end
		if level and level >= required then return true end
	end
	return false
end

--- @param level number|nil
--- @return string
function Keycards.RequiredLabel(level)
	local value = tonumber(level) or 0
	if value <= 0 then return "OPEN" end
	if value == Keycards.Omni then return "OMNI" end
	return ("LVL %d"):format(value)
end
