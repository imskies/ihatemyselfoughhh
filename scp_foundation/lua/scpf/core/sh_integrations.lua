--[[----------------------------------------------------------------------------
    SCPF | core.integrations -- optional dependencies, behind adapters
    ----------------------------------------------------------------------------
    The framework must run on a bare Sandbox server and degrade gracefully when
    DarkRP, ULX, ServerGuard, FAdmin or SAM are absent. Nothing outside this file
    should test for a third-party global directly: ask this registry instead.

    Detection is cached. `Require` logs a warning exactly once per id so a missing
    optional addon does not fill the console every map change.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Integrations then return end

_G.SCPF = _G.SCPF or {}

local log = SCPF.Log.Child("integrations")

local Integrations = {}
SCPF.Integrations = Integrations

Integrations.Adapters = {}
Integrations.Cache = {}
Integrations.Warned = {}

-- Detection probes for the addons this framework actually looks for. Kept as
-- functions so a probe never errors on a realm where the global is absent.
local BUILTIN_PROBES = {
	darkrp = function() return DarkRP ~= nil and DarkRP.createJob ~= nil end,
	ulx = function() return ulx ~= nil end,
	serverguard = function() return ServerGuard ~= nil end,
	fadmin = function() return FAdmin ~= nil end,
	sam = function() return SAM ~= nil or sam ~= nil end,
	mysqloo = function() return mysqloo ~= nil end,
}

--- @param id string
--- @param adapter table { detect = function() -> boolean, ... }
--- @return boolean ok, string|nil err
function Integrations.Register(id, adapter)
	if type(id) ~= "string" or id == "" or #id > 32 then
		return false, "integration id must be a short string"
	end
	if type(adapter) ~= "table" then return false, "adapter must be a table" end
	if adapter.detect ~= nil and type(adapter.detect) ~= "function" then
		return false, "adapter.detect must be a function"
	end
	if Integrations.Adapters[id] then
		return false, ("integration %q registered twice"):format(id)
	end
	Integrations.Adapters[id] = adapter
	Integrations.Cache[id] = nil
	return true, nil
end

--- @param id string
--- @return boolean detected
function Integrations.Detect(id)
	local cached = Integrations.Cache[id]
	if cached ~= nil then return cached end

	local detected = false
	local adapter = Integrations.Adapters[id]
	local probe = adapter and adapter.detect or BUILTIN_PROBES[id]

	if probe then
		local ok, result = pcall(probe)
		detected = ok and result == true
	end

	Integrations.Cache[id] = detected
	return detected
end

--- @param id string
--- @return boolean
function Integrations.Has(id)
	return Integrations.Detect(id)
end

--- @param id string
--- @return table|nil adapter
function Integrations.Get(id)
	if not Integrations.Detect(id) then return nil end
	return Integrations.Adapters[id]
end

--- Like Get, but logs a single warning when the dependency is missing. Use this
--- where the feature genuinely needs the dependency; use Has() for optional
--- enrichment.
--- @param id string
--- @param feature string|nil what is being disabled
--- @return table|nil adapter
function Integrations.Require(id, feature)
	local adapter = Integrations.Get(id)
	if adapter then return adapter end

	if not Integrations.Warned[id] then
		Integrations.Warned[id] = true
		log.Warn("%s not detected; %s will use the built-in fallback",
			id, feature or "the dependent feature")
	end
	return nil
end

--- Calls a method on a detected adapter if it exists. This is the only safe way
--- to touch a third-party API from gameplay code: absence is a no-op, and an
--- error inside the adapter cannot propagate into the framework.
--- @param id string
--- @param method string
--- @param ... any
--- @return boolean called, any result
function Integrations.Call(id, method, ...)
	local adapter = Integrations.Get(id)
	if not adapter then return false, nil end
	local fn = adapter[method]
	if type(fn) ~= "function" then return false, nil end

	local ok, result = pcall(fn, ...)
	if not ok then
		log.Error("%s.%s failed: %s", id, method, tostring(result))
		return false, nil
	end
	return true, result
end

--- @return table array of detected integration ids, sorted
function Integrations.GetDetected()
	local out = {}
	for id in pairs(Integrations.Adapters) do
		if Integrations.Detect(id) then out[#out + 1] = id end
	end
	for id in pairs(BUILTIN_PROBES) do
		if Integrations.Detect(id) then out[#out + 1] = id end
	end
	table.sort(out)
	return out
end

--- Clears the detection cache. Used by tests and by a map-change reload.
function Integrations.Rescan()
	Integrations.Cache = {}
end
