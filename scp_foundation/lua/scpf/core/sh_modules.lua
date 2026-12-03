--[[----------------------------------------------------------------------------
    SCPF | core.modules -- dependency-aware module loader
    ----------------------------------------------------------------------------
    Why a loader instead of a pile of include() calls:

      * Load order is declared once, in lua/scpf/manifest.lua, and is derived
        from `depends` rather than from the order somebody happened to type the
        includes.
      * Cycles and unknown dependencies are reported at boot with the offending
        module ids, instead of showing up later as nil-index errors.
      * One broken module disables only itself and its dependants. The rest of
        the framework keeps running, which is the difference between "SCPs are
        broken" and "the whole server is broken".
      * A dev-only global leak detector catches accidental globals the moment
        they are introduced.

    The loader is deliberately dependency-free: it uses `print` rather than
    SCPF.Log because it runs before the log module exists.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Modules then return end

_G.SCPF = _G.SCPF or {}
SCPF.Root = SCPF.Root or "scpf"
-- Fallback for a standalone load: keep in sync with lua/autorun/scpf.lua.
SCPF.Version = SCPF.Version or "1.0.1"
SCPF.Loaded = SCPF.Loaded or {}
SCPF.Failures = SCPF.Failures or {}
SCPF.Dev = SCPF.Dev or {}

-- Warn (never fail) when a module creates a global. Boot-time only, so the cost
-- is a single sweep of _G per file. Disable if a third-party shim needs it.
if SCPF.Dev.StrictGlobals == nil then SCPF.Dev.StrictGlobals = true end

local Modules = {}
SCPF.Modules = Modules

Modules.State = {}          -- module id -> "loaded" | "failed" | "skipped" | "inactive" | "disabled"
Modules.Order = {}          -- module ids in the order they were attempted
Modules.ErrorDetail = {}    -- module id -> reason

local VALID_REALMS = { shared = true, server = true, client = true }
local ALLOWED_GLOBALS = { SCPF = true }
local MAX_FILES_PER_MODULE = 64

local function bootPrint(fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)
	print("[SCPF][boot] " .. (ok and text or tostring(fmt)))
end

-- The module loader records itself so a manifest that lists core.modules is a
-- no-op instead of a double include.
SCPF.Loaded["core/sh_modules.lua"] = true
Modules.State["core.modules"] = "loaded"
Modules.Order[#Modules.Order + 1] = "core.modules"

--------------------------------------------------------------------------
-- Validation
--------------------------------------------------------------------------

local function validateModule(mod, index, seen)
	if type(mod) ~= "table" then
		return nil, ("module #%d is not a table"):format(index)
	end
	if type(mod.id) ~= "string" or mod.id == "" then
		return nil, ("module #%d has no id"):format(index)
	end
	if seen[mod.id] then
		return nil, ("duplicate module id %q"):format(mod.id)
	end
	if not VALID_REALMS[mod.realm] then
		return nil, ("module %q has invalid realm %q (expected shared/server/client)")
			:format(mod.id, tostring(mod.realm))
	end
	if mod.enabled ~= nil and type(mod.enabled) ~= "boolean" then
		return nil, ("module %q has non-boolean enabled flag"):format(mod.id)
	end
	if mod.depends ~= nil and type(mod.depends) ~= "table" then
		return nil, ("module %q has non-table depends"):format(mod.id)
	end
	if mod.files ~= nil then
		if type(mod.files) ~= "table" then
			return nil, ("module %q has non-table files"):format(mod.id)
		end
		if #mod.files > MAX_FILES_PER_MODULE then
			return nil, ("module %q lists more than %d files"):format(mod.id, MAX_FILES_PER_MODULE)
		end
		for i = 1, #mod.files do
			local file = mod.files[i]
			if type(file) ~= "string" or not file:match("^[%w_%-/%.]+%.lua$") then
				return nil, ("module %q has an invalid file path at #%d"):format(mod.id, i)
			end
			if file:find("%.%.") then
				return nil, ("module %q has a path traversal in %q"):format(mod.id, file)
			end
		end
	end
	return true
end

--------------------------------------------------------------------------
-- Ordering (stable Kahn topological sort)
--------------------------------------------------------------------------

--- Validates a manifest and returns the modules sorted so that every module
--- appears after its dependencies.
--- @param manifest table
--- @return table|nil sorted, string|nil err
function Modules.Prepare(manifest)
	if type(manifest) ~= "table" then return nil, "manifest must be a table" end
	if type(manifest.modules) ~= "table" then return nil, "manifest.modules must be a table" end

	local list = manifest.modules
	local byId, seen = {}, {}

	for i = 1, #list do
		local ok, err = validateModule(list[i], i, seen)
		if not ok then return nil, err end
		seen[list[i].id] = true
		byId[list[i].id] = list[i]
	end

	-- Dependency existence, self-reference and realm sanity are checked here so
	-- a typo fails at boot with the module named, not at 3am with a nil call.
	for i = 1, #list do
		local mod = list[i]
		for _, depId in ipairs(mod.depends or {}) do
			if depId == mod.id then
				return nil, ("module %q depends on itself"):format(mod.id)
			end
			local dep = byId[depId]
			if not dep then
				return nil, ("module %q depends on unknown module %q"):format(mod.id, depId)
			end
			if dep.realm == "client" and mod.realm ~= "client" then
				return nil, ("%s module %q depends on client-only module %q")
					:format(mod.realm, mod.id, depId)
			end
		end
	end

	local resolved, sorted = {}, {}
	local remaining = #list

	while remaining > 0 do
		local progressed = false
		for i = 1, #list do
			local mod = list[i]
			if not resolved[mod.id] then
				local ready = true
				for _, depId in ipairs(mod.depends or {}) do
					if not resolved[depId] then ready = false break end
				end
				if ready then
					resolved[mod.id] = true
					sorted[#sorted + 1] = mod
					remaining = remaining - 1
					progressed = true
				end
			end
		end
		if not progressed then
			local blocked = {}
			for i = 1, #list do
				if not resolved[list[i].id] then blocked[#blocked + 1] = list[i].id end
			end
			return nil, "dependency cycle among: " .. table.concat(blocked, ", ")
		end
	end

	return sorted
end

--------------------------------------------------------------------------
-- Loading
--------------------------------------------------------------------------

local function realmActive(realm)
	if realm == "shared" then return true end
	if realm == "server" then return SERVER == true end
	if realm == "client" then return CLIENT == true end
	return false
end

--- Loads one file relative to SCPF.Root. Returns false plus the error instead
--- of throwing, so a broken file disables its module rather than the addon.
--- @param rel string
--- @return boolean ok, string|nil err
function Modules.LoadFile(rel)
	if SCPF.Loaded[rel] then return true end

	local path = SCPF.Root .. "/" .. rel
	local strict = SCPF.Dev.StrictGlobals
	local before

	if strict then
		before = {}
		for key in pairs(_G) do before[key] = true end
	end

	local ok, err = pcall(include, path)

	if not ok then
		SCPF.Failures[rel] = tostring(err)
		return false, tostring(err)
	end

	SCPF.Loaded[rel] = true

	if strict then
		local leaked = {}
		for key in pairs(_G) do
			if not before[key] and not ALLOWED_GLOBALS[key] then
				leaked[#leaked + 1] = tostring(key)
			end
		end
		if #leaked > 0 then
			bootPrint("%s leaked global(s): %s -- keep module state inside SCPF",
				rel, table.concat(leaked, ", "))
		end
	end

	return true
end

local function failModule(mod, reason)
	Modules.State[mod.id] = "failed"
	Modules.ErrorDetail[mod.id] = reason
	bootPrint("module %s FAILED: %s", mod.id, reason)
end

--- Boots every module in the manifest. Safe to call once; a second call is a
--- no-op that returns the existing summary.
--- @param manifest table|nil
--- @return table summary
function Modules.Boot(manifest)
	if Modules.Booted then return Modules.Summary end
	manifest = manifest or SCPF.Manifest

	local sorted, err = Modules.Prepare(manifest)
	if not sorted then
		bootPrint("manifest is invalid: %s", tostring(err))
		Modules.Booted = true
		Modules.Summary = { ok = false, error = err, loaded = 0, failed = 0 }
		return Modules.Summary
	end

	Modules.Sorted = sorted

	for _, mod in ipairs(sorted) do
		if Modules.State[mod.id] == nil then
			Modules.Order[#Modules.Order + 1] = mod.id

			if mod.enabled == false then
				Modules.State[mod.id] = "disabled"
			elseif not realmActive(mod.realm) then
				-- The other realm loads its own copy of this module.
				Modules.State[mod.id] = "inactive"
			else
				local blockedBy
				for _, depId in ipairs(mod.depends or {}) do
					local state = Modules.State[depId]
					if state == "failed" or state == "skipped" then
						blockedBy = depId
						break
					end
				end

				if blockedBy then
					Modules.State[mod.id] = "skipped"
					Modules.ErrorDetail[mod.id] = "dependency " .. blockedBy .. " did not load"
					bootPrint("module %s skipped (dependency %s failed)", mod.id, blockedBy)
				else
					-- AddCSLuaFile is server-only and must happen for shared and
					-- client files, whether or not this realm includes them.
					if SERVER then
						for _, file in ipairs(mod.files or {}) do
							if mod.realm ~= "server" then
								AddCSLuaFile(SCPF.Root .. "/" .. file)
							end
						end
					end

					local moduleOk, moduleErr = true, nil
					for _, file in ipairs(mod.files or {}) do
						local ok, fileErr = Modules.LoadFile(file)
						if not ok then
							moduleOk = false
							moduleErr = file .. ": " .. tostring(fileErr)
							break
						end
					end

					if moduleOk then
						Modules.State[mod.id] = "loaded"
					else
						failModule(mod, moduleErr)
					end
				end
			end
		end
	end

	local summary = { ok = true, loaded = 0, failed = 0, skipped = 0, inactive = 0, disabled = 0, failures = {} }
	for _, mod in ipairs(sorted) do
		local state = Modules.State[mod.id]
		if state == "loaded" then
			summary.loaded = summary.loaded + 1
		elseif state == "failed" then
			summary.failed = summary.failed + 1
			summary.failures[#summary.failures + 1] = mod.id .. ": " .. tostring(Modules.ErrorDetail[mod.id])
		elseif state == "skipped" then
			summary.skipped = summary.skipped + 1
			summary.failures[#summary.failures + 1] = mod.id .. ": " .. tostring(Modules.ErrorDetail[mod.id])
		elseif state == "inactive" then
			summary.inactive = summary.inactive + 1
		elseif state == "disabled" then
			summary.disabled = summary.disabled + 1
		end
	end

	Modules.Booted = true
	Modules.Summary = summary

	bootPrint("%s %s: %d loaded, %d failed, %d skipped, %d other-realm",
		CLIENT and "client" or "server", SCPF.Version,
		summary.loaded, summary.failed, summary.skipped, summary.inactive)

	if summary.failed > 0 then
		bootPrint("framework is running DEGRADED -- see SCPF.Modules.GetReport()")
	end

	hook.Add("InitPostEntity", "SCPF.Modules.BootReport", function()
		hook.Remove("InitPostEntity", "SCPF.Modules.BootReport")
		if summary.failed > 0 then
			bootPrint("degraded modules: %s", table.concat(summary.failures, " | "))
		end
	end)

	hook.Run("SCPF.Loaded", summary)
	return summary
end

--------------------------------------------------------------------------
-- Public queries (used by other modules, the status command and the tests)
--------------------------------------------------------------------------

--- @param moduleId string
--- @return boolean
function Modules.IsLoaded(moduleId)
	return Modules.State[moduleId] == "loaded"
end

--- @param moduleId string
--- @return string
function Modules.StateOf(moduleId)
	return Modules.State[moduleId] or "unknown"
end

--- @return table copy of { moduleId = state }
function Modules.GetStates()
	local out = {}
	for id, state in pairs(Modules.State) do out[id] = state end
	return out
end

--- @return table array of "id: reason" strings
function Modules.GetFailures()
	local out = {}
	for id, reason in pairs(Modules.ErrorDetail) do
		out[#out + 1] = id .. ": " .. tostring(reason)
	end
	table.sort(out)
	return out
end

--- Human-readable one-shot report for `scpf_status` and bug reports.
--- @return string
function Modules.GetReport()
	local lines = {
		("SCPF Framework %s (%s realm)"):format(SCPF.Version, CLIENT and "client" or "server"),
		("modules loaded: %d, failed: %d, skipped: %d"):format(
			Modules.Summary and Modules.Summary.loaded or 0,
			Modules.Summary and Modules.Summary.failed or 0,
			Modules.Summary and Modules.Summary.skipped or 0),
	}
	for _, entry in ipairs(Modules.GetFailures()) do
		lines[#lines + 1] = "  ! " .. entry
	end
	return table.concat(lines, "\n")
end
