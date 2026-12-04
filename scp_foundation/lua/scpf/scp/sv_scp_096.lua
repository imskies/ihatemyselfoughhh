--[[----------------------------------------------------------------------------
    SCPF | scp.096 -- player-controlled SCP-096
    ----------------------------------------------------------------------------
    Rules encoded:
      * Calm while nobody is looking at its face.
      * A player who has line of sight and is aiming within the configured cone
        becomes the target; 096 enters a timed rage.
      * While enraged it moves fast and kills its target on contact (cooldown).
      * Rage ends after a fixed window, then it returns to calm speed.

    Enrage only triggers while 096 is breached, so a contained SCP cannot be
    baited into a rampage from outside its chamber. Tracking, speeds, kills and
    lifecycle are the shared base's job (sv_scp_base.lua).

    Decision helpers (IsSighting, ShouldEnrage, EnrageRemaining) are pure and
    unit tested.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF.SCP096 then return end
if not SCPF.SCPBase then return end

local log = SCPF.Log.Child("scp096")

local SCP = {}
SCPF.SCP096 = SCP

local DEFAULTS = {
	speed = 600,
	killRange = 85,
	sightFov = 45,
	sightRange = 3000,
	enrageSeconds = 60,
	killCooldown = 1.5,
	interval = 0.2,
}

-- See the note in `sv_scp_173.lua`: ids are snake_case, the module reads
-- camelCase, and the mapping is explicit so a typo cannot silently disable a
-- setting.
local CONFIG_IDS = {
	enrageSeconds = "enrage_seconds",
	sightFov = "sight_fov",
	sightRange = "sight_range",
	killRange = "kill_range",
	killCooldown = "kill_cooldown",
}

--------------------------------------------------------------------------
-- Pure decision helpers
--------------------------------------------------------------------------

--- @param dot number
--- @param distance number
--- @param fovDeg number
--- @param range number
--- @return boolean
function SCP.IsSighting(dot, distance, fovDeg, range)
	if type(dot) ~= "number" or type(distance) ~= "number" then return false end
	if dot ~= dot or distance ~= distance then return false end
	if distance > range then return false end
	local halfAngle = math.rad(math.max(1, math.min(180, fovDeg))) * 0.5
	return dot >= math.cos(halfAngle)
end

--- @param enrageUntil number
--- @param currentTime number
--- @return boolean
function SCP.ShouldEnrage(enrageUntil, currentTime)
	if type(enrageUntil) ~= "number" or type(currentTime) ~= "number" then return false end
	return currentTime < enrageUntil
end

--- @param enrageUntil number
--- @param currentTime number
--- @return number seconds remaining
function SCP.EnrageRemaining(enrageUntil, currentTime)
	if type(enrageUntil) ~= "number" or type(currentTime) ~= "number" then return 0 end
	return math.max(0, enrageUntil - currentTime)
end

--------------------------------------------------------------------------
-- Behaviour
--------------------------------------------------------------------------

local function enrage(ply, state, target)
	local speed = tonumber(SCP.Cfg("speed")) or DEFAULTS.speed
	local seconds = tonumber(SCP.Cfg("enrageSeconds")) or DEFAULTS.enrageSeconds

	SCP.SetSpeeds(ply, speed * 0.8, speed)
	SCP.SetFlag(ply, true)

	state.target = target
	state.enrageUntil = CurTime() + seconds

	log.Info("SCP-096 enraged by %s for %ds", SCPF.Util.PlayerName(target), seconds)
	hook.Run("SCPF.SCP096.Enraged", ply, target, seconds)
end

local function calm(ply, state)
	SCP.RestoreSpeeds(ply)
	SCP.SetFlag(ply, false)
	state.target = nil
	state.enrageUntil = 0
end

local function step(ply, state, now, breached)
	if SCP.ShouldEnrage(state.enrageUntil, now) then
		local target = state.target
		if not IsValid(target) or not target:Alive() then
			target = SCP.FindObserver(ply, SCP.Cfg("sightFov"), SCP.Cfg("sightRange"))
			state.target = target
		end
		if IsValid(target) then SCP.TryKill(ply, state, target) end
	else
		calm(ply, state)
		-- A bag over the face blocks the sight trigger. An existing rage is
		-- allowed to finish above; this only prevents a new one.
		local bagged = SCPF.SCPBag and SCPF.SCPBag.IsBagged and SCPF.SCPBag.IsBagged(ply)
		if breached and not bagged then
			local spotter = SCP.FindObserver(ply, SCP.Cfg("sightFov"), SCP.Cfg("sightRange"))
			if IsValid(spotter) then enrage(ply, state, spotter) end
		end
	end
end

SCPF.SCPBase.Attach(SCP, {
	name = "SCP096",
	roleId = "scp096",
	scpId = "096",
	defaults = DEFAULTS,
	configIds = CONFIG_IDS,
	flag = "scpf.scp096.enraged",
	step = step,
})

--- @param ply Player
--- @return boolean
function SCP.IsEnraged(ply)
	local state = SCP.State[ply]
	if not state then return false end
	return SCP.ShouldEnrage(state.enrageUntil, CurTime())
end
