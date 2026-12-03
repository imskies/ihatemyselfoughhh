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

Character.DataVersion = 1
Character.MaxPayloadBytes = 8192
Character.MaxSlot = 8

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
-- Data shape
--------------------------------------------------------------------------

--- @param roleId string
--- @return table
function Character.NewData(roleId)
	return {
		v = Character.DataVersion,
		job = tostring(roleId or "dclass"),
		xp = 0,
		currency = 0,
		flags = {},
		inventory = {},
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

	return true, {
		v = Character.DataVersion,
		job = job,
		xp = math.floor(xp),
		currency = currency,
		flags = cleanFlags,
		inventory = cleanInventory,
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
