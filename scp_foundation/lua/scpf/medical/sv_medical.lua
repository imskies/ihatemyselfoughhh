--[[----------------------------------------------------------------------------
    SCPF | medical.server -- injury, bleeding, downed and revive
    ----------------------------------------------------------------------------
    Rules:
      * The server owns every state. The client only reads the NWInt for the HUD.
      * A treatable player is injured; a downed player needs a revive, never a
        bandage. That split is why the two permissions exist.
      * Bleeding is a timer, not a per-frame scan. Downed is a second timer that
        kills when the window expires.
      * Medics are permission-gated (`scpf.medical.treat` / `.revive`, granted by
        the nurse and doctor roles) and every successful action is audited.

    Semi-serious on purpose: there is no bone model, surgery minigame or item
    dependency. The first slice is state + bandage/medkit + revive window.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF and SCPF.Medical and SCPF.Medical.Booted then return end

_G.SCPF = _G.SCPF or {}
local Medical = SCPF.Medical
if not Medical or not Medical.Transition then return end

local log = SCPF.Log.Child("medical")

local function cfg(id, fallback)
	if SCPF.Config and SCPF.Config.GetOr then
		return SCPF.Config.GetOr(id, fallback)
	end
	return fallback
end

local function number(id, fallback)
	local value = tonumber(cfg(id, fallback))
	if not value or value ~= value then return fallback end
	return value
end

local ENABLED = function() return cfg("scpf.medical.enabled", true) == true end

Medical.Booted = true
Medical.PlayerState = Medical.PlayerState or {}
Medical.LastRevive = Medical.LastRevive or {}

--------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------

local function timerId(kind, ply)
	local index = (ply.EntIndex and ply:EntIndex()) or 0
	return ("SCPF.Medical.%s.%d"):format(kind, index)
end

local function stopTimer(kind, ply)
	local name = timerId(kind, ply)
	if timer and timer.Exists and timer.Exists(name) then timer.Remove(name) end
end

local function stopAll(ply)
	stopTimer("Bleed", ply)
	stopTimer("Downed", ply)
end

local function notice(ply, text)
	if not IsValid(ply) then return end
	if SCPF.Net and SCPF.Net.Send and SCPF.Net.Messages and SCPF.Net.Messages["scpf.chat.notice"] then
		SCPF.Net.Send("scpf.chat.notice", ply, { text = tostring(text) })
	else
		ply:PrintMessage(HUD_PRINTCENTER, tostring(text))
	end
end

local function audit(actor, action, target, detail)
	if SCPF.Audit and SCPF.Audit.Write then
		SCPF.Audit.Write(actor, action, target, detail)
	end
end

local function can(ply, permission)
	if not IsValid(ply) then return true end
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local ok, allowed = pcall(SCPF.Permissions.Has, ply, permission)
	return ok and allowed == true
end

local function record(ply)
	local existing = Medical.PlayerState[ply]
	if existing then return existing end
	local created = { state = "healthy", downedAt = 0 }
	Medical.PlayerState[ply] = created
	return created
end

local function publish(ply, state)
	if IsValid(ply) and ply.SetNWInt then
		ply:SetNWInt("SCPF.MedicalState", Medical.StateToInt(state))
	end
end

--------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------

--- @param ply Player
--- @return string
function Medical.GetState(ply)
	local current = Medical.PlayerState[ply]
	return current and current.state or "healthy"
end

--- @param ply Player
--- @return boolean
function Medical.IsDowned(ply)
	return Medical.GetState(ply) == "downed"
end

--- Seconds left before a downed player dies. Zero when not downed.
--- The pure helper is `Medical.ReviveTime(downedAt, now, window)` in the shared
--- file; this player-shaped accessor has its own name so the two cannot shadow
--- each other and recurse.
--- @param ply Player
--- @return number
function Medical.GetReviveTime(ply)
	local current = Medical.PlayerState[ply]
	if not current or current.state ~= "downed" then return 0 end
	local window = number("scpf.medical.bleedout_seconds", 120)
	return Medical.ReviveTime(current.downedAt, CurTime(), window)
end

--- Player-shaped alias for HUD/UI callers. The pure function keeps its
--- (downedAt, now, window) signature in the shared file.
function Medical.ReviveTimeLeft(ply)
	return Medical.GetReviveTime(ply)
end

local function setState(ply, state, reason)
	local current = record(ply)
	local previous = current.state
	if previous == state then return false, reason end
	current.state = state
	if state ~= "downed" then current.downedAt = 0 end
	publish(ply, state)
	hook.Run("SCPF.Medical.StateChanged", ply, state, previous, reason)
	return true, reason
end

--------------------------------------------------------------------------
-- Bleeding
--------------------------------------------------------------------------

local function stopBleeding(ply)
	stopTimer("Bleed", ply)
end

local function startBleeding(ply)
	stopBleeding(ply)
	if not ENABLED() then return end

	local interval = math.max(0.25, number("scpf.medical.interval", 1))
	local perTick = math.max(0, number("scpf.medical.damage_per_tick", 2))

	timer.Create(timerId("Bleed", ply), interval, 0, function()
		if not IsValid(ply) or not ply:Alive() then stopBleeding(ply) return end
		if Medical.GetState(ply) ~= "injured" then stopBleeding(ply) return end

		local health = ply:Health() - perTick
		if health <= 0 then
			stopBleeding(ply)
			ply:SetHealth(0)
			ply:Kill()
			-- Set the state explicitly: a test shim or a custom death path may not
			-- run PlayerDeath, and a bleed-out must never leave a corpse "injured".
			setState(ply, "dead", "bled out")
			return
		end
		ply:SetHealth(health)
	end)
end

--------------------------------------------------------------------------
-- Downed / revive
--------------------------------------------------------------------------

local function clearDowned(ply)
	stopTimer("Downed", ply)
	if IsValid(ply) and ply.Freeze then ply:Freeze(false) end
end

--- Puts a standing player on the floor. Idempotent; a dead player is refused.
--- @param ply Player
--- @param cause string|nil
--- @return boolean ok, string|nil reason
function Medical.Down(ply, cause)
	if not IsValid(ply) or not ply:IsPlayer() then return false, "invalid player" end
	if not ENABLED() then return false, "medical disabled" end

	local state = Medical.GetState(ply)
	if state == "dead" or state == "downed" then return false, "cannot go down" end

	stopBleeding(ply)
	local current = record(ply)
	current.downedAt = CurTime()
	setState(ply, "downed", cause or "trauma")

	if ply.Freeze then ply:Freeze(true) end
	if ply:Health() <= 0 then ply:SetHealth(1) end

	local window = math.max(1, number("scpf.medical.bleedout_seconds", 120))
	timer.Create(timerId("Downed", ply), window, 1, function()
		if not IsValid(ply) then return end
		if Medical.GetState(ply) ~= "downed" then return end
		clearDowned(ply)
		notice(ply, "You bled out.")
		audit(ply, "medical.death", ply, "bled out")
		if ply:Alive() then ply:Kill() end
		setState(ply, "dead", "bled out")
	end)

	notice(ply, "You are down. A medic can revive you.")
	audit(ply, "medical.down", ply, tostring(cause or ""))
	hook.Run("SCPF.Medical.Downed", ply, cause)
	return true, nil
end

--- Revives a downed player. Medics need `scpf.medical.revive`.
--- @param medic Player|nil nil = console
--- @param target Player
--- @return boolean ok, string|nil reason
function Medical.Revive(medic, target)
	if not IsValid(target) or not target:IsPlayer() then return false, "invalid target" end
	if not ENABLED() then return false, "medical disabled" end
	if not can(medic, "scpf.medical.revive") then return false, "not a medic" end
	if Medical.GetState(target) ~= "downed" then return false, "target is not downed" end

	if IsValid(medic) then
		local cooldown = math.max(0, number("scpf.medical.revive_seconds", 15))
		local last = Medical.LastRevive[medic]
		if last and (CurTime() - last) < cooldown then
			return false, ("wait %ds before reviving again"):format(math.ceil(cooldown - (CurTime() - last)))
		end
		Medical.LastRevive[medic] = CurTime()
	end

	clearDowned(target)
	setState(target, "injured", "revived")
	local floor = math.max(1, number("scpf.medical.revive_health", 35))
	if target:Health() < floor then target:SetHealth(floor) end

	notice(target, "You were revived. You are injured; get treatment.")
	if IsValid(medic) then
		notice(medic, "Revived " .. target:Nick() .. ".")
	end
	audit(medic or target, "medical.revive", target, "")
	hook.Run("SCPF.Medical.Revived", target, medic)
	return true, nil
end

--------------------------------------------------------------------------
-- Treat
--------------------------------------------------------------------------

--- Bandage/medkit treatment. Only an injured standing player can be treated.
--- @param actor Player|nil nil = console
--- @param target Player
--- @return boolean ok, string|nil reason
function Medical.Treat(actor, target)
	if not IsValid(target) or not target:IsPlayer() then return false, "invalid target" end
	if not ENABLED() then return false, "medical disabled" end
	if not can(actor, "scpf.medical.treat") then return false, "not a medic" end

	local state = Medical.GetState(target)
	if state == "downed" then return false, "revive the player first" end
	if state == "dead" then return false, "the player is dead" end
	if state ~= "injured" then return false, "the player is not injured" end

	local amount = math.max(1, number("scpf.medical.heal_amount", 40))
	local maxHealth = 100
	if target.GetMaxHealth then
		local ok, value = pcall(target.GetMaxHealth, target)
		if ok and tonumber(value) then maxHealth = tonumber(value) end
	end
	local healed = math.min(maxHealth, target:Health() + amount)
	target:SetHealth(healed)

	stopBleeding(target)
	setState(target, "healthy", "treated")
	notice(target, "You were treated.")
	if IsValid(actor) then notice(actor, "Treated " .. target:Nick() .. ".") end
	audit(actor or target, "medical.treat", target, ("+%d health"):format(healed))
	hook.Run("SCPF.Medical.Treated", target, actor)
	return true, nil
end

--- Drops every timer and state for a player. Called on disconnect/shutdown.
--- @param ply Player
function Medical.Clear(ply)
	stopAll(ply)
	Medical.PlayerState[ply] = nil
	Medical.LastRevive[ply] = nil
end

--------------------------------------------------------------------------
-- Engine hooks
--------------------------------------------------------------------------

hook.Add("PlayerHurt", "SCPF.Medical.Hurt", function(ply, _, health)
	if not ENABLED() then return end
	if not IsValid(ply) then return end

	local state = Medical.GetState(ply)
	if state == "dead" or state == "downed" then return end

	-- `health` is the health AFTER the hit. Let the engine's own death path win
	-- when the hit was lethal; otherwise decide between injured and downed.
	if health <= 0 then
		clearDowned(ply)
		stopBleeding(ply)
		setState(ply, "dead", "damage")
		return
	end

	local threshold = math.max(0, number("scpf.medical.down_threshold", 20))
	if threshold > 0 and health <= threshold then
		Medical.Down(ply, "damage")
		return
	end

	setState(ply, "injured", "damage")
	startBleeding(ply)
end)

hook.Add("PlayerDeath", "SCPF.Medical.Death", function(ply)
	if not IsValid(ply) then return end
	stopAll(ply)
	if ply.Freeze then ply:Freeze(false) end
	setState(ply, "dead", "death")
end)

hook.Add("PlayerSpawn", "SCPF.Medical.Spawn", function(ply)
	if not IsValid(ply) then return end
	stopAll(ply)
	if ply.Freeze then ply:Freeze(false) end
	local current = record(ply)
	current.downedAt = 0
	current.state = "healthy"
	publish(ply, "healthy")
end)

hook.Add("PlayerDisconnected", "SCPF.Medical.Cleanup", function(ply)
	Medical.Clear(ply)
end)

hook.Add("ShutDown", "SCPF.Medical.Shutdown", function()
	for ply in pairs(Medical.PlayerState) do
		stopAll(ply)
	end
	Medical.PlayerState = {}
	Medical.LastRevive = {}
end)

--------------------------------------------------------------------------
-- Console helpers for staff
--------------------------------------------------------------------------

if SCPF.Commands and SCPF.Commands.Register then
	SCPF.Commands.Register("scpf_medical", {
		permission = "scpf.staff.revive",
		minArgs = 1, maxArgs = 2,
		usage = "scpf_medical <player> [down|treat|heal]",
		description = "Inspect or set a player's medical state (staff).",
		run = function(actor, args, reply)
			local target = SCPF.Commands.ParsePlayer and SCPF.Commands.ParsePlayer(args[1])
			if not target then
				reply("no such player: " .. tostring(args[1]))
				return false
			end
			local action = tostring(args[2] or ""):lower()
			if action == "down" then
				local ok, err = Medical.Down(target, "staff")
				reply(ok and "downed" or ("refused: " .. tostring(err)))
				return ok
			end
			if action == "treat" or action == "heal" then
				local ok, err = Medical.Treat(actor, target)
				reply(ok and "treated" or ("refused: " .. tostring(err)))
				return ok
			end
			reply(("%s: %s"):format(target:Nick(), Medical.GetState(target)))
			return true
		end,
	})
end

log.Info("medical ready")
