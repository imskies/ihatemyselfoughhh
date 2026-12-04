--[[----------------------------------------------------------------------------
    SCPF | character.shared -- character data shape and validation
    ----------------------------------------------------------------------------
    A character is gameplay data owned by a Steam account. The account is the
    immutable identity (`steamid64`); the character carries the name, role, XP
    and any future inventory. The client never sends its own SteamID64 -- the
    server reads it from the player object, which is why a stolen character id
    cannot be used to load someone else's character.

    Retained from the reference: characters are separate from the Steam account
    and survive a job change (`atlas_character`). Redesigned: validation happens
    before persistence, and the data blob is versioned JSON rather than a table
    that happens to serialise.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Character then return end

_G.SCPF = _G.SCPF or {}

local Character = {}
SCPF.Character = Character

Character.DataVersion = 2
Character.MaxPayloadBytes = 8192
Character.MaxSlot = 8
Character.MaxDescription = 240
Character.MaxBodygroups = 16
Character.MaxBodygroupValue = 31
Character.MinHeight = 0.9
Character.MaxHeight = 1.1

--[[ Appearance options offered by the advanced character creator. The server
     validates against this same list, so a client cannot ask to become a
     prop, an NPC or a model that is not installed on every client. An empty
     model means "use the role's model". ]]
Character.Models = {
	{ id = "", label = "Department uniform" },
	{ id = "models/player/group01/male_01.mdl", label = "Citizen male 01" },
	{ id = "models/player/group01/male_02.mdl", label = "Citizen male 02" },
	{ id = "models/player/group01/male_03.mdl", label = "Citizen male 03" },
	{ id = "models/player/group01/male_04.mdl", label = "Citizen male 04" },
	{ id = "models/player/group01/male_05.mdl", label = "Citizen male 05" },
	{ id = "models/player/group01/male_06.mdl", label = "Citizen male 06" },
	{ id = "models/player/group01/male_07.mdl", label = "Citizen male 07" },
	{ id = "models/player/group01/female_01.mdl", label = "Citizen female 01" },
	{ id = "models/player/group01/female_02.mdl", label = "Citizen female 02" },
	{ id = "models/player/group01/female_03.mdl", label = "Citizen female 03" },
	{ id = "models/player/group01/female_04.mdl", label = "Citizen female 04" },
	{ id = "models/player/group01/female_05.mdl", label = "Citizen female 05" },
	{ id = "models/player/group01/female_06.mdl", label = "Citizen female 06" },
	{ id = "models/player/group01/female_07.mdl", label = "Citizen female 07" },
	{ id = "models/player/police.mdl", label = "Police officer" },
	{ id = "models/player/police_female.mdl", label = "Police officer (female)" },
	{ id = "models/player/barney.mdl", label = "Barney" },
	{ id = "models/player/alyx.mdl", label = "Alyx" },
	{ id = "models/player/mossman.mdl", label = "Dr. Mossman" },
	{ id = "models/player/breen.mdl", label = "Dr. Breen" },
	{ id = "models/player/eli.mdl", label = "Dr. Vance" },
	{ id = "models/player/kleiner.mdl", label = "Dr. Kleiner" },
	{ id = "models/player/combine_soldier.mdl", label = "Combine soldier" },
	{ id = "models/player/combine_elite.mdl", label = "Combine elite" },
}

local MODEL_SET = {}
for i = 1, #Character.Models do
	MODEL_SET[Character.Models[i].id] = true
end
Character.ModelSet = MODEL_SET
Character.MaxSkin = 32

-- This module is listed before `core.config` in the manifest (it has no
-- dependency on it), so `GetOr` must be looked up at call time, not bound here.
local function cfg(id, fallback)
	if SCPF.Config and SCPF.Config.GetOr then
		return SCPF.Config.GetOr(id, fallback)
	end
	return fallback
end

--------------------------------------------------------------------------
-- Names
--------------------------------------------------------------------------

--- @param name any
--- @return boolean ok, string|nil clean, string|nil err
function Character.ValidateName(name)
	if type(name) ~= "string" then return false, nil, "name must be text" end

	local minLen = cfg("scpf.character.name_min", 2)
	local maxLen = cfg("scpf.character.name_max", 32)

	-- Normalise with a generous cap first, then enforce the real maximum. Doing
	-- it the other way round silently accepts a 200-character name because the
	-- sanitiser has already truncated it to something legal.
	local normalised = SCPF.Util.SanitizeString(name, maxLen * 4 + 16)
	if #normalised > maxLen then
		return false, nil, ("name must be at most %d characters"):format(maxLen)
	end

	return SCPF.Util.ValidateDisplayName(normalised, minLen, maxLen)
end

--- First + last name split for display in chat and the HUD.
--- @param name string
--- @return string
function Character.GetDisplayName(name)
	local clean = SCPF.Util.SanitizeString(name, 64)
	if clean == "" then return "Unknown" end
	return clean
end

--------------------------------------------------------------------------
-- Appearance
--------------------------------------------------------------------------

--- Normalises an appearance table. Returns nil plus a reason when the request
--- is not one the server would allow; an absent table is a valid default so a
--- pre-1.1 character still loads.
--- @param appearance any
--- @return table|nil clean, string|nil err
function Character.ValidateAppearance(appearance)
	if appearance == nil then
		return { model = "", skin = 0, description = "", bodygroups = {}, height = 1 }, nil
	end
	if type(appearance) ~= "table" then
		return nil, "appearance must be a table"
	end

	local model = appearance.model
	if model == nil then model = "" end
	if type(model) ~= "string" or #model > 96 then
		return nil, "appearance model is invalid"
	end
	if model ~= "" and not Character.ModelSet[model] then
		return nil, "that model is not available"
	end

	local skin = tonumber(appearance.skin) or 0
	if skin % 1 ~= 0 or skin < 0 or skin > Character.MaxSkin then
		return nil, "appearance skin is out of range"
	end

	local bodygroups = {}
	if appearance.bodygroups ~= nil then
		if type(appearance.bodygroups) ~= "table" then
			return nil, "appearance bodygroups must be a table"
		end
		local count = 0
		for group, value in pairs(appearance.bodygroups) do
			local groupIndex = tonumber(group)
			local groupValue = tonumber(value)
			if not groupIndex or groupIndex % 1 ~= 0 or groupIndex < 0 or groupIndex >= Character.MaxBodygroups then
				return nil, "bodygroup index is out of range"
			end
			if not groupValue or groupValue % 1 ~= 0 or groupValue < 0 or groupValue > Character.MaxBodygroupValue then
				return nil, "bodygroup value is out of range"
			end
			count = count + 1
			if count > Character.MaxBodygroups then return nil, "too many bodygroups" end
			bodygroups[tostring(groupIndex)] = groupValue
		end
	end

	local height = tonumber(appearance.height) or 1
	if height < Character.MinHeight or height > Character.MaxHeight then
		return nil, ("height must be %.2f..%.2f"):format(Character.MinHeight, Character.MaxHeight)
	end
	height = math.floor(height * 100 + 0.5) / 100

	local description = appearance.description
	if description == nil then description = "" end
	if type(description) ~= "string" then
		return nil, "appearance description must be text"
	end
	if description:find("[<>]") then
		return nil, "description cannot contain markup"
	end
	local cleanDescription = SCPF.Util.SanitizeString(description, Character.MaxDescription * 2 + 16)
	cleanDescription = cleanDescription:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	if #cleanDescription > Character.MaxDescription then
		return nil, ("description must be at most %d characters"):format(Character.MaxDescription)
	end

	return {
		model = model,
		skin = skin,
		description = cleanDescription,
		bodygroups = bodygroups,
		height = height,
	}, nil
end

--- Display model for a character: its own model, else the role's model.
--- @param appearance table|nil
--- @param role table|nil
--- @return string
function Character.ResolveModel(appearance, role)
	local model = appearance and appearance.model or ""
	if model ~= "" then return model end
	return role and role.model or ""
end

--- "0:1,3:2" -> { ["0"] = 1, ["3"] = 2 }. Used by the UI and the net field.
--- @param text any
--- @return table
function Character.ParseBodygroups(text)
	local out = {}
	for group, value in tostring(text or ""):gmatch("(%d+)%s*:%s*(%d+)") do
		local index = tonumber(group)
		local choice = tonumber(value)
		if index and choice and index >= 0 and index < Character.MaxBodygroups
			and choice >= 0 and choice <= Character.MaxBodygroupValue then
			out[tostring(index)] = choice
		end
	end
	return out
end

--- @param bodygroups table|nil
--- @return string
function Character.FormatBodygroups(bodygroups)
	if type(bodygroups) ~= "table" then return "" end
	local parts = {}
	for group, value in pairs(bodygroups) do
		parts[#parts + 1] = tostring(group) .. ":" .. tostring(value)
	end
	table.sort(parts)
	return table.concat(parts, ",")
end

--------------------------------------------------------------------------
-- Data shape
--------------------------------------------------------------------------

--- @param roleId string
--- @param appearance table|nil
--- @return table
function Character.NewData(roleId, appearance)
	local cleanAppearance = Character.ValidateAppearance(appearance)
	if not cleanAppearance then
		cleanAppearance = { model = "", skin = 0, description = "", bodygroups = {}, height = 1 }
	end
	return {
		v = Character.DataVersion,
		job = tostring(roleId or "dclass"),
		xp = 0,
		currency = 0,
		flags = {},
		inventory = {},
		appearance = cleanAppearance,
		created = SCPF.Util.UnixTime(),
	}
end

--- Validates a deserialised blob and returns a clean copy. Unknown keys are
--- dropped so a hand-edited JSON file cannot inject engine state.
--- @param data any
--- @return boolean ok, table|nil clean, string|nil err
function Character.ValidateData(data)
	if type(data) ~= "table" then return false, nil, "character data must be a table" end

	local job = data.job
	if type(job) ~= "string" or not SCPF.Roles.Exists(job) then
		return false, nil, "character data has an unknown job"
	end

	local xp = tonumber(data.xp) or 0
	if xp < 0 or xp > 1e12 or xp % 1 ~= 0 then
		return false, nil, "character xp is out of range"
	end

	local currency = tonumber(data.currency) or 0
	if currency < 0 or currency > 1e12 then
		return false, nil, "character currency is out of range"
	end

	local flags = data.flags
	if flags == nil then flags = {} end
	if type(flags) ~= "table" then return false, nil, "character flags must be a table" end
	local cleanFlags = {}
	for key, value in pairs(flags) do
		if type(key) == "string" and #key <= 40 and type(value) == "boolean" then
			cleanFlags[key] = value
		end
	end

	local inventory = data.inventory
	if inventory == nil then inventory = {} end
	if type(inventory) ~= "table" then return false, nil, "character inventory must be a table" end
	local cleanInventory = {}
	for i = 1, math.min(#inventory, 64) do
		local entry = inventory[i]
		if type(entry) == "string" and #entry <= 64 and entry:match("^[%w_%-%.]+$") then
			cleanInventory[#cleanInventory + 1] = entry
		end
	end

	local appearance, appearanceErr = Character.ValidateAppearance(data.appearance)
	if not appearance then return false, nil, appearanceErr end

	return true, {
		v = Character.DataVersion,
		job = job,
		xp = math.floor(xp),
		currency = currency,
		flags = cleanFlags,
		inventory = cleanInventory,
		appearance = appearance,
		created = tonumber(data.created) or SCPF.Util.UnixTime(),
	}, nil
end

--------------------------------------------------------------------------
-- Serialisation
--------------------------------------------------------------------------

--- @param data table
--- @return string|nil json, string|nil err
function Character.Serialize(data)
	local ok, clean, err = Character.ValidateData(data)
	if not ok then return nil, err end

	if type(util) ~= "table" or type(util.TableToJSON) ~= "function" then
		return nil, "JSON library unavailable"
	end

	local encoded = util.TableToJSON(clean, false)
	if type(encoded) ~= "string" then return nil, "serialisation failed" end
	if #encoded > Character.MaxPayloadBytes then return nil, "character data too large" end

	return encoded, nil
end

--- @param json any
--- @return table|nil data, string|nil err
function Character.Deserialize(json)
	if type(json) ~= "string" or json == "" then return nil, "empty character data" end
	if #json > Character.MaxPayloadBytes then return nil, "character data too large" end
	if type(util) ~= "table" or type(util.JSONToTable) ~= "function" then
		return nil, "JSON library unavailable"
	end

	local decoded = util.JSONToTable(json)
	if type(decoded) ~= "table" then return nil, "character data is not valid JSON" end

	local ok, clean, err = Character.ValidateData(decoded)
	if not ok then return nil, err end
	return clean, nil
end

--------------------------------------------------------------------------
-- Session accessors (server fills Sessions; client uses its own cache)
--------------------------------------------------------------------------

Character.Sessions = Character.Sessions or {}   -- server: ply -> session

--- @param ply Player
--- @return table|nil active character
function Character.GetActive(ply)
	local session = Character.Sessions[ply]
	if session and session.active then return session.active end
	return nil
end

--- @param ply Player
--- @return string|nil
function Character.GetActiveRole(ply)
	local active = Character.GetActive(ply)
	if active then return active.job end
	if SCPF.Roles and SCPF.Roles.GetPlayerRole then
		return SCPF.Roles.GetPlayerRole(ply)
	end
	return nil
end
