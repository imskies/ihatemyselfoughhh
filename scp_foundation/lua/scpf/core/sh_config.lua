--[[----------------------------------------------------------------------------
    SCPF | core.config -- schema-first configuration
    ----------------------------------------------------------------------------
    Every tunable is declared with a type and, where relevant, a range. The
    default is validated at definition time, so a bad default fails at boot
    instead of becoming a mysterious runtime value.

    Values loaded from the override file (or set by an admin) are validated by
    the same code path. Anything that does not validate is rejected and the
    previous value is kept -- a typo in config.json can never produce a negative
    timer or a string where a number belongs.

    Client-visible values are display-only. The server never reads authority
    from a client value, and the client only receives ids marked
    `clientVisible = true`.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Config then return end

_G.SCPF = _G.SCPF or {}

local Util = SCPF.Util
local Log = SCPF.Log
local log = Log.Child("config")

local Config = {}
SCPF.Config = Config

Config.Defs = {}        -- id -> definition record
Config.Values = {}      -- id -> validated value
Config.Overrides = {}   -- id -> value that differed from the default (server)
Config.Order = {}       -- ids in definition order
Config.Warned = {}      -- ids already warned about, so Get() cannot spam

local VALID_TYPES = {
	boolean = true, number = true, string = true, enum = true,
	color = true, vector = true, list = true, flags = true,
}

local MAX_STRING_LEN = 4096
local MAX_LIST_ITEMS = 256

--------------------------------------------------------------------------
-- Type coercion. Pure: no side effects, safe to unit test directly.
--------------------------------------------------------------------------

--- @param value any
--- @param def table
--- @return boolean ok, any coerced, string|nil err
local function coerceBoolean(value, def)
	if type(value) ~= "boolean" then return false, nil, "expected a boolean" end
	return true, value, nil
end

--- @param value any
--- @param def table
--- @return boolean ok, any coerced, string|nil err
local function coerceNumber(value, def)
	if not Util.IsFiniteNumber(value) then return false, nil, "expected a finite number" end
	if def.int and value % 1 ~= 0 then return false, nil, "expected a whole number" end
	if def.min and value < def.min then
		return false, nil, ("must be >= %s"):format(tostring(def.min))
	end
	if def.max and value > def.max then
		return false, nil, ("must be <= %s"):format(tostring(def.max))
	end
	return true, value, nil
end

--- @param value any
--- @param def table
--- @return boolean ok, any coerced, string|nil err
local function coerceString(value, def)
	if type(value) ~= "string" then return false, nil, "expected a string" end

	local maxLen = math.min(def.maxLen or MAX_STRING_LEN, MAX_STRING_LEN)
	if #value > maxLen then
		return false, nil, ("must be at most %d characters"):format(maxLen)
	end
	if value:find("%z") then
		return false, nil, "must not contain NUL bytes"
	end
	if def.allowEmpty ~= true and def.minLen and #value < def.minLen then
		return false, nil, ("must be at least %d characters"):format(def.minLen)
	end
	if def.pattern and not value:match(def.pattern) then
		return false, nil, "does not match the required pattern"
	end
	return true, value, nil
end

--- @param value any
--- @param def table
--- @return boolean ok, any coerced, string|nil err
local function coerceEnum(value, def)
	local values = def.values
	if type(values) == "function" then values = values() end
	if type(values) ~= "table" then return false, nil, "enum has no values table" end

	if type(value) == "string" or type(value) == "number" then
		for i = 1, #values do
			if values[i] == value then return true, value, nil end
		end
	end
	return false, nil, ("expected one of: %s"):format(table.concat(values, ", "))
end

--- @param value any
--- @return boolean ok, table|nil colour, string|nil err
local function coerceColor(value)
	if type(value) ~= "table" then return false, nil, "expected {r,g,b[,a]}" end
	for i = 1, 4 do
		if i <= 3 or value.a ~= nil then
			local channel = (i == 1 and value.r) or (i == 2 and value.g) or (i == 3 and value.b) or value.a
			if i == 4 and value.a == nil then break end
			if not Util.IsInteger(channel) or channel < 0 or channel > 255 then
				return false, nil, "colour channels must be integers 0..255"
			end
		end
	end
	return true, { r = value.r, g = value.g, b = value.b, a = value.a or 255 }, nil
end

--- @param value any
--- @return boolean ok, table|nil vector, string|nil err
local function coerceVector(value)
	if type(value) ~= "table" then return false, nil, "expected {x,y,z}" end
	if not (Util.IsFiniteNumber(value.x) and Util.IsFiniteNumber(value.y) and Util.IsFiniteNumber(value.z)) then
		return false, nil, "vector components must be finite numbers"
	end
	return true, { x = value.x, y = value.y, z = value.z }, nil
end

--- @param value any
--- @param def table
--- @return boolean ok, table|nil list, string|nil err
local function coerceList(value, def)
	if type(value) ~= "table" or not Util.IsArray(value) then
		return false, nil, "expected an array"
	end
	local maxItems = math.min(def.maxItems or MAX_LIST_ITEMS, MAX_LIST_ITEMS)
	if #value > maxItems then
		return false, nil, ("must have at most %d items"):format(maxItems)
	end
	local itemType = def.item or "string"
	local out = {}
	for i = 1, #value do
		local item = value[i]
		if itemType == "string" then
			local ok, clean, err = coerceString(item, { maxLen = def.itemMaxLen or 64 })
			if not ok then return false, nil, ("item %d: %s"):format(i, err) end
			out[i] = clean
		elseif itemType == "number" then
			local ok, clean, err = coerceNumber(item, { int = def.itemInt })
			if not ok then return false, nil, ("item %d: %s"):format(i, err) end
			out[i] = clean
		else
			return false, nil, ("unsupported list item type %q"):format(tostring(itemType))
		end
	end
	return true, out, nil
end

--- @param value any
--- @param def table
--- @return boolean ok, table|nil flags, string|nil err
local function coerceFlags(value, def)
	if type(value) ~= "table" then return false, nil, "expected a table of flag = boolean" end
	local allowed
	if def.keys then
		allowed = {}
		for i = 1, #def.keys do allowed[def.keys[i]] = true end
	end
	local out, count = {}, 0
	for key, enabled in pairs(value) do
		if type(key) ~= "string" or #key > 64 then
			return false, nil, "flag names must be short strings"
		end
		if allowed and not allowed[key] then
			return false, nil, ("unknown flag %q"):format(key)
		end
		if type(enabled) ~= "boolean" then
			return false, nil, ("flag %q must be a boolean"):format(key)
		end
		out[key] = enabled
		count = count + 1
		if count > 128 then return false, nil, "too many flags" end
	end
	return true, out, nil
end

local COERCERS = {
	boolean = coerceBoolean,
	number = coerceNumber,
	string = coerceString,
	enum = coerceEnum,
	color = coerceColor,
	vector = coerceVector,
	list = coerceList,
	flags = coerceFlags,
}

--- Validates and coerces a value for a definition. Public because the tests and
--- the override loader both need the exact same rules.
--- @param valueType string
--- @param value any
--- @param def table
--- @return boolean ok, any coerced, string|nil err
function Config.Validate(valueType, value, def)
	local coercer = COERCERS[valueType]
	if not coercer then return false, nil, ("unknown config type %q"):format(tostring(valueType)) end
	return coercer(value, def or {})
end

--------------------------------------------------------------------------
-- Definition
--------------------------------------------------------------------------

--- Declares a configuration value. Returns false plus a reason on any mistake
--- so a bad config declaration is a loud boot error, not a silent default.
--- @param def table
--- @return boolean ok, string|nil err
function Config.Define(def)
	if type(def) ~= "table" then return false, "config definition must be a table" end

	local id = def.id
	if not Util.IsIdentifier(id) or id:sub(1, 5) ~= "scpf." then
		return false, ("config id %q must be a scpf.* identifier"):format(tostring(id))
	end
	if Config.Defs[id] then
		return false, ("duplicate config id %q"):format(id)
	end
	if not VALID_TYPES[def.type] then
		return false, ("config %q has unknown type %q"):format(id, tostring(def.type))
	end
	if type(def.description) ~= "string" or def.description == "" then
		return false, ("config %q needs a description"):format(id)
	end

	local ok, coerced, err = Config.Validate(def.type, def.default, def)
	if not ok then
		return false, ("config %q has an invalid default: %s"):format(id, tostring(err))
	end

	if def.type == "enum" then
		local values = def.values
		if type(values) == "function" then values = values() end
		if type(values) ~= "table" or #values == 0 then
			return false, ("config %q is an enum without values"):format(id)
		end
	end

	Config.Defs[id] = {
		id = id,
		type = def.type,
		default = coerced,
		description = def.description,
		category = def.category or "General",
		clientVisible = def.clientVisible == true,
		persist = def.persist ~= false,
		hidden = def.hidden == true,
		requiresRestart = def.requiresRestart == true,
		min = def.min, max = def.max, int = def.int,
		maxLen = def.maxLen, minLen = def.minLen, pattern = def.pattern,
		allowEmpty = def.allowEmpty, values = def.values,
		item = def.item, itemMaxLen = def.itemMaxLen, itemInt = def.itemInt,
		maxItems = def.maxItems, keys = def.keys,
		-- Everything the coercers need is copied, so mutating the caller's
		-- table after Define() cannot change validation behaviour.
	}
	Config.Values[id] = coerced
	Config.Order[#Config.Order + 1] = id
	return true
end

--- @param defs table array of definition tables
--- @return number defined, table errors
function Config.DefineAll(defs)
	local defined, errors = 0, {}
	for i = 1, #defs do
		local ok, err = Config.Define(defs[i])
		if ok then
			defined = defined + 1
		else
			errors[#errors + 1] = err
			log.Error("%s", tostring(err))
		end
	end
	return defined, errors
end

--------------------------------------------------------------------------
-- Access
--------------------------------------------------------------------------

--- @param id string
--- @return any value (nil if unknown; warns once)
function Config.Get(id)
	local value = Config.Values[id]
	if value ~= nil then return value end
	if not Config.Warned[id] then
		Config.Warned[id] = true
		log.Warn("read of unknown config %q", tostring(id))
	end
	return nil
end

--- Reads a config value, or returns `fallback` when it is undefined.
--- Every module used to carry its own copy of this three-line helper; this is
--- the one owner. Use it when a missing value is expected (optional features),
--- and `Config.Get` when a missing value is a bug worth logging.
--- @param id string
--- @param fallback any
--- @return any
function Config.GetOr(id, fallback)
	local value = Config.Values[id]
	if value ~= nil then return value end
	return fallback
end

--- Deep copy for callers that intend to mutate (HUD palettes, loadout lists).
--- @param id string
--- @return any
function Config.GetCopy(id)
	local value = Config.Get(id)
	if type(value) == "table" then return Util.Copy(value) end
	return value
end

--- @param id string
--- @return boolean
function Config.Exists(id)
	return Config.Defs[id] ~= nil
end

--- @param id string
--- @return table|nil definition
function Config.GetDefinition(id)
	return Config.Defs[id]
end

--- @return table array of ids in definition order
function Config.GetIds()
	local out = {}
	for i = 1, #Config.Order do out[i] = Config.Order[i] end
	return out
end

--- Ids in a category, in definition order.
--- @param category string|nil
--- @return table
function Config.Keys(category)
	local out = {}
	for i = 1, #Config.Order do
		local def = Config.Defs[Config.Order[i]]
		if def and (category == nil or def.category == category) then
			out[#out + 1] = def.id
		end
	end
	return out
end

--- @return table array of category names, sorted
function Config.Categories()
	local seen, out = {}, {}
	for i = 1, #Config.Order do
		local def = Config.Defs[Config.Order[i]]
		if def and not seen[def.category] then
			seen[def.category] = true
			out[#out + 1] = def.category
		end
	end
	table.sort(out)
	return out
end

--- Validates and applies a value. On failure the old value is kept.
--- @param id string
--- @param value any
--- @param opts table|nil { persist = boolean, silent = boolean }
--- @return boolean ok, string|nil err
function Config.Set(id, value, opts)
	local def = Config.Defs[id]
	if not def then return false, ("unknown config %q"):format(tostring(id)) end

	local ok, coerced, err = Config.Validate(def.type, value, def)
	if not ok then
		return false, ("%s: %s"):format(id, tostring(err))
	end

	local previous = Config.Values[id]
	Config.Values[id] = coerced

	if opts and opts.persist and def.persist then
		Config.Overrides[id] = coerced
	end

	if not (opts and opts.silent) then
		log.Info("config %s = %s", id, tostring(coerced))
	end

	if hook and hook.Run then
		hook.Run("SCPF.ConfigChanged", id, coerced, previous, def)
	end
	return true, nil
end

--- Restores a value to its default.
--- @param id string
--- @return boolean ok, string|nil err
function Config.Reset(id)
	local def = Config.Defs[id]
	if not def then return false, "unknown config" end
	Config.Values[id] = def.default
	Config.Overrides[id] = nil
	return true
end

--- Applies a table of overrides, rejecting unknown ids and values that fail
--- validation. Never throws, so one bad line in config.json cannot brick boot.
--- @param overrides table
--- @param source string|nil
--- @return table result { applied = number, rejected = number, messages = {} }
function Config.ApplyOverrides(overrides, source)
	local result = { applied = 0, rejected = 0, messages = {} }
	if type(overrides) ~= "table" then
		result.rejected = 1
		result.messages[1] = "override file did not contain a table"
		return result
	end

	local ids = Util.SortedKeys(overrides)
	for i = 1, #ids do
		local id = ids[i]
		local def = Config.Defs[id]
		if not def then
			result.rejected = result.rejected + 1
			result.messages[#result.messages + 1] = ("unknown setting %q ignored"):format(tostring(id))
		elseif not def.persist then
			result.rejected = result.rejected + 1
			result.messages[#result.messages + 1] = ("%q is not persistable and was ignored"):format(id)
		else
			local ok, err = Config.Set(id, overrides[id], { persist = true, silent = true })
			if ok then
				result.applied = result.applied + 1
			else
				result.rejected = result.rejected + 1
				result.messages[#result.messages + 1] = tostring(err)
			end
		end
	end

	for i = 1, #result.messages do
		log.Warn("%s: %s", source or "overrides", result.messages[i])
	end
	return result
end

--- Values the client is allowed to see. Display only: never authority.
--- @return table
function Config.GetClientVisible()
	local out = {}
	for i = 1, #Config.Order do
		local id = Config.Order[i]
		local def = Config.Defs[id]
		if def and def.clientVisible then
			out[id] = Config.Values[id]
		end
	end
	return out
end

--- Overrides that differ from the default, for writing back to disk.
--- @return table
function Config.GetOverrides()
	local out = {}
	for i = 1, #Config.Order do
		local id = Config.Order[i]
		if Config.Overrides[id] ~= nil then out[id] = Config.Overrides[id] end
	end
	return out
end

--- Applies a client-sync payload. Anything not marked client-visible, unknown,
--- or invalid is dropped: the server is the only source of truth for these.
--- @param values table
--- @return number applied
function Config.ApplyClientValues(values)
	if type(values) ~= "table" then return 0 end
	local applied = 0
	for id, value in pairs(values) do
		local def = Config.Defs[id]
		if def and def.clientVisible then
			local ok, coerced = Config.Validate(def.type, value, def)
			if ok then
				Config.Values[id] = coerced
				applied = applied + 1
			end
		end
	end
	return applied
end

--- Human-readable dump for `scpf_config` / docs generation.
--- @param category string|nil
--- @return table array of { id, value, default, description }
function Config.Dump(category)
	local out = {}
	for i = 1, #Config.Order do
		local def = Config.Defs[Config.Order[i]]
		if def and (category == nil or def.category == category) then
			out[#out + 1] = {
				id = def.id,
				type = def.type,
				value = Config.Values[def.id],
				default = def.default,
				description = def.description,
				category = def.category,
			}
		end
	end
	return out
end
