--[[----------------------------------------------------------------------------
    SCPF | persistence.bootstrap -- driver selection and graceful degradation
    ----------------------------------------------------------------------------
    A dead database must not be a dead server. If the configured driver cannot
    start, the framework switches to the memory driver, marks itself `degraded`
    and tells the operator exactly what happened and what it means (characters
    will not survive a restart). Staff can see this in `scpf_storage`.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Persistence and SCPF.Persistence.Booted then return end

_G.SCPF = _G.SCPF or {}
local Persistence = SCPF.Persistence
if not Persistence then return end

local log = SCPF.Log.Child("persistence")

local function cfg(id, fallback)
	return SCPF.Config.GetOr(id, fallback)
end

local function boot()
	local wanted = tostring(cfg("scpf.persistence.driver", "sqlite") or "sqlite")

	local ok, err = Persistence.Use(wanted)
	if ok then
		log.Info("persistence ready (driver %s)", wanted)
		Persistence.Booted = true
		return
	end

	log.Error("persistence driver %q unavailable: %s", wanted, tostring(err))
	log.Warn("falling back to the memory driver -- characters will NOT survive a restart")

	local fallbackOk, fallbackErr = Persistence.Use("memory")
	if fallbackOk then
		Persistence.Status = "degraded"
		Persistence.DegradedReason = ("%s unavailable (%s); using memory"):format(wanted, tostring(err))
	else
		Persistence.Status = "unavailable"
		Persistence.DegradedReason = tostring(fallbackErr)
		log.Error("memory driver also failed: %s", tostring(fallbackErr))
	end

	Persistence.Booted = true
end

boot()

--------------------------------------------------------------------------
-- Shutdown: flush and close cleanly so SQLite is not left mid-write.
--------------------------------------------------------------------------

hook.Add("ShutDown", "SCPF.Persistence.Shutdown", function()
	local driver = Persistence.Driver
	if driver and type(driver.Shutdown) == "function" then
		pcall(driver.Shutdown, driver)
	end
	Persistence.Status = "uninitialised"
	log.Info("persistence shut down")
end)

--------------------------------------------------------------------------
-- Staff command: report the real state instead of guessing.
--------------------------------------------------------------------------

if SCPF.Commands then
	SCPF.Commands.Register("scpf_storage", {
		permission = "scpf.staff.storage",
		minArgs = 0, maxArgs = 0,
		usage = "scpf_storage",
		description = "Show the persistence driver and its health.",
		run = function(actor, args, reply)
			reply(Persistence.GetReport())
			if Persistence.DegradedReason then
				reply("DEGRADED: " .. Persistence.DegradedReason)
			end
			return true
		end,
	})
end
