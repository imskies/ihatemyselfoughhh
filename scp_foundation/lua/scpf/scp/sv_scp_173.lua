--[[----------------------------------------------------------------------------
    SCPF | scp.173 -- player-controlled SCP-173
    ----------------------------------------------------------------------------
    Rules encoded:
      * While at least one valid observer has line of sight, 173 cannot move.
      * While unobserved it moves fast, and kills anything it reaches.
      * It only kills while breached; inside containment it simply cannot move
        under observation.

    Server-authoritative: the client sends nothing and decides nothing. The
    shared base (sv_scp_base.lua) owns tracking, the timer, speeds, cooldowns,
    line of sight and lifecycle; this file owns the 173 rule only.

    Decision helper (ShouldFreeze) is pure and unit tested.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF.SCP173 then return end
if not SCPF.SCPBase then return end

local SCP = {}
SCPF.SCP173 = SCP

local DEFAULTS = {
	speed = 420,
	killRange = 90,
	observationFov = 100,
	observationRange = 1500,
	killCooldown = 1.5,
	freezeWhenObserved = true,
	interval = 0.2,
}

-- Config ids are snake_case while this module reads camelCase. The mapping is
-- explicit because an unknown id returns the fallback silently: with a mismatch
-- a server setting looks configurable and does nothing.
local CONFIG_IDS = {
	observationFov = "observation_fov",
	observationRange = "observation_range",
	killRange = "kill_range",
	killCooldown = "kill_cooldown",
	freezeWhenObserved = "freeze_when_observed",
}

--- @param observerCount number
--- @return boolean
function SCP.ShouldFreeze(observerCount)
	return (tonumber(observerCount) or 0) > 0
end

local function step(ply, state, now, breached)
	local observers = SCP.CountObservers(ply,
		SCP.Cfg("observationFov"), SCP.Cfg("observationRange"))

	if SCP.Cfg("freezeWhenObserved") ~= false and SCP.ShouldFreeze(observers) then
		SCP.SetSpeeds(ply, 0, 0)
		SCP.SetFlag(ply, true)
	else
		local speed = tonumber(SCP.Cfg("speed")) or DEFAULTS.speed
		SCP.SetSpeeds(ply, speed * 0.75, speed)
		SCP.SetFlag(ply, false)
		if breached then SCP.KillNearby(ply, state) end
	end
end

SCPF.SCPBase.Attach(SCP, {
	name = "SCP173",
	roleId = "scp173",
	scpId = "173",
	defaults = DEFAULTS,
	configIds = CONFIG_IDS,
	flag = "scpf.scp173.frozen",
	step = step,
})
