--[[----------------------------------------------------------------------------
    SCPF | config.store (server) -- overrides on disk
    ----------------------------------------------------------------------------
    Defaults live in code; operator changes live in `data/scpf/config.json`.
    That file is JSON, not Lua, so loading it can never execute code.

    Load order: at file scope, after `config.defaults` and before every consumer
    that resolves a boot-time setting (persistence driver/prefix, role backend,
    team base). Loading it on `InitPostEntity` was too late: those modules have
    already read their config by then, so a file override silently did nothing.

    A failed read, bad JSON or one invalid value never blocks boot -- the error is
    logged, the bad key keeps its default and the server starts.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Config.Store then return end

local Config = SCPF.Config
local log = SCPF.Log.Child("config.store")

local Store = {}
Config.Store = Store

Store.Path = "data/scpf/config.json"
Store.Loaded = false
Store.LastResult = nil

local function ensureDirectory()
	if file and file.CreateDir then
		pcall(file.CreateDir, "scpf")
	end
end

--- @return table|nil overrides
function Store.Read()
	if not file or not file.Exists then return nil end

	local ok, exists = pcall(file.Exists, Store.Path)
	if not ok or not exists then return nil end

	local readOk, contents = pcall(file.Read, Store.Path, "DATA")
	if not readOk or type(contents) ~= "string" or contents == "" then
		log.Warn("could not read %s", Store.Path)
		return nil
	end

	local decodeOk, decoded = pcall(util.JSONToTable, contents)
	if not decodeOk or type(decoded) ~= "table" then
		log.Error("%s is not valid JSON; keeping defaults", Store.Path)
		return nil
	end
	return decoded
end

--- Applies disk overrides. Safe to call repeatedly (reload command).
--- @return table result
function Store.Load()
	local overrides = Store.Read()
	if not overrides then
		Store.Loaded = true
		Store.LastResult = { applied = 0, rejected = 0, messages = {} }
		return Store.LastResult
	end

	local result = Config.ApplyOverrides(overrides, Store.Path)
	Store.Loaded = true
	Store.LastResult = result

	-- Log level is applied last so the rest of the load is visible.
	local level = Config.Get("scpf.core.log_level")
	if level then SCPF.Log.SetLevel(level) end

	log.Info("loaded %d override(s) from %s (%d rejected)",
		result.applied, Store.Path, result.rejected)
	return result
end

--- Writes the current non-default values back to disk.
--- @return boolean ok, string|nil err
function Store.Save()
	if not file or not file.Write then return false, "file API unavailable" end

	ensureDirectory()

	local overrides = Config.GetOverrides()
	local ok, encoded = pcall(util.TableToJSON, overrides, true)
	if not ok or type(encoded) ~= "string" then
		return false, "could not encode config"
	end

	local writeOk, err = pcall(file.Write, Store.Path, encoded)
	if not writeOk then
		log.Error("could not write %s: %s", Store.Path, tostring(err))
		return false, tostring(err)
	end

	log.Info("wrote %d override(s) to %s", SCPF.Util.Count(overrides), Store.Path)
	return true, nil
end

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------

SCPF.Permissions.Register("scpf.staff.config", {
	description = "Read, change and persist framework configuration.",
})

--- Converts a console string to the type the definition expects. Config.Set
--- still performs the authoritative validation.
--- @param def table
--- @param raw string
--- @return any value
local function coerceArgument(def, raw)
	if def.type == "number" then
		return tonumber(raw)
	elseif def.type == "boolean" then
		if raw == "true" or raw == "1" or raw == "yes" then return true end
		if raw == "false" or raw == "0" or raw == "no" then return false end
		return nil
	elseif def.type == "list" then
		local out = {}
		for part in tostring(raw):gmatch("[^,]+") do
			out[#out + 1] = SCPF.Util.SanitizeString(part, 64)
		end
		return out
	elseif def.type == "color" then
		local r, g, b, a = tostring(raw):match("^(%d+),(%d+),(%d+),?(%d*)$")
		if not r then return nil end
		return { r = tonumber(r), g = tonumber(g), b = tonumber(b), a = tonumber(a) ~= nil and tonumber(a) or 255 }
	elseif def.type == "vector" then
		local x, y, z = tostring(raw):match("^([%-%d%.]+),([%-%d%.]+),([%-%.%d]+)$")
		if not x then return nil end
		return { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
	end
	return raw
end

SCPF.Commands.Register("scpf_config_reload", {
	permission = "scpf.staff.config",
	usage = "scpf_config_reload",
	description = "Re-read data/scpf/config.json",
	run = function(_, _, reply)
		local result = Store.Load()
		reply(("Reloaded: %d applied, %d rejected."):format(result.applied, result.rejected))
		for i = 1, math.min(#result.messages, 8) do
			reply("  " .. result.messages[i])
		end
		return true
	end,
})

SCPF.Commands.Register("scpf_config_get", {
	permission = "scpf.staff.config",
	usage = "scpf_config_get <id|category>",
	minArgs = 1, maxArgs = 1,
	run = function(_, args, reply)
		local key = args[1]
		if Config.Exists(key) then
			local def = Config.GetDefinition(key)
			reply(("%s = %s  (%s, default %s)"):format(
				key, tostring(Config.Get(key)), def.type, tostring(def.default)))
			reply("  " .. def.description)
			return true
		end

		local ids = Config.Keys(key)
		if #ids == 0 then
			reply("No setting or category named '" .. key .. "'.")
			return true
		end
		reply(("%s (%d settings)"):format(key, #ids))
		for i = 1, #ids do
			reply(("  %s = %s"):format(ids[i], tostring(Config.Get(ids[i]))))
		end
		return true
	end,
})

SCPF.Commands.Register("scpf_config_set", {
	permission = "scpf.staff.config",
	usage = "scpf_config_set <id> <value>",
	minArgs = 2, maxArgs = 2,
	run = function(_, args, reply)
		local def = Config.GetDefinition(args[1])
		if not def then
			reply("Unknown setting '" .. args[1] .. "'.")
			return true
		end

		local value = coerceArgument(def, table.concat(args, " ", 2))
		if value == nil then
			reply("Could not parse a " .. def.type .. " from that value.")
			return true
		end

		local ok, err = Config.Set(def.id, value, { persist = true })
		if not ok then
			reply("Rejected: " .. tostring(err))
			return true
		end
		reply(("%s = %s (saved in memory; run scpf_config_save to persist)")
			:format(def.id, tostring(Config.Get(def.id))))
		return true
	end,
})

SCPF.Commands.Register("scpf_config_save", {
	permission = "scpf.staff.config",
	usage = "scpf_config_save",
	run = function(_, _, reply)
		local ok, err = Store.Save()
		reply(ok and "Configuration written." or ("Write failed: " .. tostring(err)))
		return ok
	end,
})

-- `scpf_status` is owned by staff/sv_staff.lua (it reports modules, storage and
-- containment together). Registering it here as well silently replaced that
-- command; duplicates are rejected by SCPF.Commands and logged at boot.

Store.Load()

hook.Add("ShutDown", "SCPF.Config.Store.Save", function()
	if Store.Loaded then Store.Save() end
end)
