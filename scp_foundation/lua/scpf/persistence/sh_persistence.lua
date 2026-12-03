--[[----------------------------------------------------------------------------
    SCPF | persistence -- repository facade over a swappable storage driver
    ----------------------------------------------------------------------------
    Why a repository and not raw SQL scattered through gameplay code:

      * the reference framework put `sql.Query("... " .. value .. " ...")` in
        60 places, including client-reachable handlers (see
        docs/recon/atlas-risk-register.md). One driver means one escape path.
      * a driver can be swapped (SQLite in production, memory in tests) without
        touching a single gameplay module.
      * when the database is unavailable the server keeps running with a clear
        `degraded` status instead of nil-indexing inside a hook.

    Every public method is pcall-guarded and returns a plain value: rows,
    `true`/`false`, or `nil, err`. No callbacks, so callers cannot forget to
    handle "the DB threw".
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Persistence then return end

_G.SCPF = _G.SCPF or {}

local Persistence = {}
SCPF.Persistence = Persistence

local log = SCPF.Log.Child("persistence")

Persistence.Drivers = Persistence.Drivers or {}
Persistence.Driver = nil
Persistence.DriverId = nil
Persistence.Status = "uninitialised"   -- "ok" | "degraded" | "uninitialised"
Persistence.LastError = nil

local MAX_AUDIT_LIMIT = 500

--------------------------------------------------------------------------
-- Registry
--------------------------------------------------------------------------

--- @param id string
--- @param factory function -> driver table
--- @return boolean ok
function Persistence.RegisterDriver(id, factory)
	if type(id) ~= "string" or id == "" then return false end
	if type(factory) ~= "function" then return false end
	Persistence.Drivers[id] = factory
	return true
end

--- @param id string
--- @param factory function
--- @return boolean ok, string|nil err
function Persistence.Use(id)
	if Persistence.DriverId == id and Persistence.Driver then return true end

	local factory = Persistence.Drivers[id]
	if not factory then return false, ("unknown persistence driver %q"):format(tostring(id)) end

	local ok, driver = pcall(factory)
	if not ok or type(driver) ~= "table" then
		return false, ("driver %q failed to construct: %s"):format(id, tostring(driver))
	end

	if type(driver.Init) == "function" then
		local called, initOk, err = pcall(driver.Init, driver)
		if not called then
			return false, ("driver %q failed to initialise: %s"):format(id, tostring(initOk))
		end
		-- `Init` answers false when it could not build its schema. Ignoring that
		-- made a locked or read-only database report "ready" and then serve an
		-- empty character list.
		if initOk == false then
			return false, ("driver %q could not start: %s"):format(id, tostring(err or "unknown error"))
		end
	end

	Persistence.Driver = driver
	Persistence.DriverId = id
	Persistence.Status = "ok"
	return true
end

--- @return string
function Persistence.GetDriverId()
	return Persistence.DriverId or "none"
end

--- True when a driver can serve reads and writes right now. The memory fallback
--- counts: it is a working store for this session, only not a durable one, which
--- is what `Status = "degraded"` says. Treating degraded as "not ready" made
--- audit rows and grants silently skip the working fallback.
--- @return boolean
function Persistence.Ready()
	return Persistence.Driver ~= nil
		and (Persistence.Status == "ok" or Persistence.Status == "degraded")
end

--------------------------------------------------------------------------
-- Internal call helper
--------------------------------------------------------------------------

local function call(method, ...)
	local driver = Persistence.Driver
	if not driver then
		return nil, "persistence unavailable"
	end

	local fn = driver[method]
	if type(fn) ~= "function" then
		return nil, ("driver %q does not implement %s"):format(tostring(Persistence.DriverId), method)
	end

	-- Drivers are plain tables of dot-defined functions: no implicit self. Passing
	-- the driver here would shift every argument by one.
	local ok, a, b = pcall(fn, ...)
	if not ok then
		Persistence.LastError = tostring(a)
		log.Error("%s failed: %s", method, tostring(a))
		return nil, tostring(a)
	end

	return a, b
end

Persistence.Call = call

--------------------------------------------------------------------------
-- Accounts
--------------------------------------------------------------------------

--- @param steam64 string
--- @param now number
--- @return boolean ok
function Persistence.EnsureAccount(steam64, now)
	local ok = call("EnsureAccount", steam64, now or os.time())
	return ok == true
end

--- @param steam64 string
--- @return table|nil
function Persistence.GetAccount(steam64)
	return call("GetAccount", steam64)
end

--- @param steam64 string
--- @param now number
--- @return boolean ok
function Persistence.TouchAccount(steam64, now)
	local ok = call("TouchAccount", steam64, now or os.time())
	return ok == true
end

--------------------------------------------------------------------------
-- Characters
--------------------------------------------------------------------------

--- @param steam64 string
--- @return table|nil rows
function Persistence.ListCharacters(steam64)
	return call("ListCharacters", steam64)
end

--- @param id number
--- @param steam64 string
--- @return table|nil
function Persistence.GetCharacter(id, steam64)
	return call("GetCharacter", id, steam64)
end

--- @return number|nil id, string|nil err
function Persistence.CreateCharacter(steam64, slot, name, job, dataJson, now)
	local id, err = call("CreateCharacter", steam64, slot, name, job, dataJson, now or os.time())
	if type(id) ~= "number" then return nil, err or "insert failed" end
	return id, nil
end

--- @return boolean ok, string|nil err
function Persistence.UpdateCharacter(id, steam64, name, job, dataJson, now)
	local ok, err = call("UpdateCharacter", id, steam64, name, job, dataJson, now or os.time())
	return ok == true, ok and nil or (err or "update failed")
end

--- @return boolean ok, string|nil err
function Persistence.DeleteCharacter(id, steam64)
	local ok, err = call("DeleteCharacter", id, steam64)
	return ok == true, ok and nil or (err or "delete failed")
end

--------------------------------------------------------------------------
-- Grants
--------------------------------------------------------------------------

--- @param steam64 string
--- @return table|nil rows, string|nil err
function Persistence.ListGrants(steam64)
	local rows, err = call("ListGrants", steam64)
	if type(rows) ~= "table" then return nil, err or "grant read failed" end
	return rows
end

--- @return boolean ok
function Persistence.SaveGrant(steam64, perm, expires, grantedBy)
	local ok = call("SaveGrant", steam64, perm, expires or 0, grantedBy or "")
	return ok == true
end

--- @return boolean ok
function Persistence.DeleteGrant(steam64, perm)
	local ok = call("DeleteGrant", steam64, perm)
	return ok == true
end

--------------------------------------------------------------------------
-- Audit
--------------------------------------------------------------------------

--- @param row table { ts, actor, action, target, detail }
--- @return boolean ok
function Persistence.WriteAudit(row)
	local ok = call("WriteAudit", row)
	return ok == true
end

--- @param limit number|nil
--- @return table|nil rows, string|nil err
function Persistence.RecentAudit(limit)
	limit = math.floor(tonumber(limit) or 50)
	if limit < 1 then limit = 1 end
	if limit > MAX_AUDIT_LIMIT then limit = MAX_AUDIT_LIMIT end
	local rows, err = call("RecentAudit", limit)
	if type(rows) ~= "table" then return nil, err or "audit read failed" end
	return rows
end

--------------------------------------------------------------------------
-- Diagnostics
--------------------------------------------------------------------------

--- @return string
function Persistence.GetReport()
	local lines = {
		("driver: %s (%s)"):format(Persistence.GetDriverId(), Persistence.Status),
	}
	if Persistence.LastError then
		lines[#lines + 1] = "last error: " .. Persistence.LastError
	end
	return table.concat(lines, "\n")
end
