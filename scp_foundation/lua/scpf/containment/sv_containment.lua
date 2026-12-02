--[[----------------------------------------------------------------------------
    SCPF | containment.server -- authoritative breach state machine
    ----------------------------------------------------------------------------
    Guards, in order:
      1. SCP must be registered (data).
      2. Transition must be legal for its current state.
      3. Breaches respect a population floor and a cooldown, because the single
         most-complained-about failure in the referenced server design was
         breaches at low population lasting until everyone left
         (docs/recon/atlas-risk-register.md, research notes).
      4. The alert is escalated to the configured level, never downgraded by a
         breach.
      5. Public event line for everyone; actor/reason only to staff; audit to the
         persistent log.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF.Containment.Server then return end

local Containment = SCPF.Containment
local Facility = SCPF.Facility
local log = SCPF.Log.Child("containment")

Containment.Server = {
	lastBreachAt = 0,
	autoTimers = {},
	syncedOnce = false,
}

local function cfg(id, default)
	return SCPF.Config.GetOr(id, default)
end

local function now()
	return SCPF.Util.UnixTime()
end

local function actorLabel(actor)
	if IsValid(actor) and actor:IsPlayer() then
		return SCPF.Util.PlayerName(actor), SCPF.Util.SteamID64(actor) or ""
	end
	if type(actor) == "string" then return actor, "" end
	return "console", ""
end

local function audit(action, actor, target, detail)
	local A = SCPF.Audit
	if not A then return end
	if A.Record then
		pcall(A.Record, action, actor, target, detail)
	elseif A.Write then
		pcall(A.Write, { action = action, actor = actor, target = target, detail = detail })
	end
end

--- Online human players, excluding spectators. Used by the population policy.
--- @return number
local function activePlayerCount()
	local count = 0
	for _, ply in ipairs(player.GetAll()) do
		if IsValid(ply) and ply:IsPlayer() and not ply:IsBot() and ply:Team() ~= TEAM_SPECTATOR then
			count = count + 1
		end
	end
	return count
end

--- Staff recipients for the privileged detail message.
--- @return table players
local function staffRecipients()
	local out = {}
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return out end
	for _, ply in ipairs(player.GetAll()) do
		if IsValid(ply) and SCPF.Permissions.Has(ply, "scpf.staff.containment") then
			out[#out + 1] = ply
		end
	end
	return out
end

local function publish(scpId, state, name, steamid, reason)
	local def = Containment.Get(scpId)
	local at = now()
	if SCPF.Net and SCPF.Net.Send then
		-- Public schema: scp/name/state/at only.
		SCPF.Net.Send("scpf.containment.public", nil, {
			scp = scpId,
			name = def and def.name or scpId,
			state = state,
			at = at,
		})

		-- Staff schema: adds actor and reason. Separate table on purpose: an
		-- unknown key would (correctly) be rejected by the net validator.
		local staff = staffRecipients()
		if #staff > 0 then
			SCPF.Net.Send("scpf.containment.state", staff, {
				scp = scpId,
				state = state,
				by = name,
				reason = reason or "",
				at = at,
			})
		end
	end
end

local function cancelAutoRecontain(scpId)
	local timerName = "SCPF.Containment.Auto." .. scpId
	local existing = Containment.Server.autoTimers[scpId]
	if existing then
		if timer.Exists(timerName) then timer.Remove(timerName) end
		Containment.Server.autoTimers[scpId] = nil
	end
end

local function scheduleAutoRecontain(scpId)
	local seconds = tonumber(cfg("scpf.containment.auto_recontain_seconds", 0)) or 0
	if seconds <= 0 then return end
	local timerName = "SCPF.Containment.Auto." .. scpId
	cancelAutoRecontain(scpId)
	Containment.Server.autoTimers[scpId] = true
	timer.Create(timerName, seconds, 1, function()
		Containment.Server.autoTimers[scpId] = nil
		if Containment.GetState(scpId) == "breached" then
			Containment.Recontain(scpId, "automatic", "auto-recontain timer expired")
		end
	end)
end

--- Breaches a contained SCP.
--- @param scpId string
--- @param actor Player|string|nil
--- @param reason string|nil
--- @return boolean ok, string|nil err
function Containment.Breach(scpId, actor, reason)
	local def = Containment.Get(scpId)
	if not def then
		return false, "unknown SCP '" .. tostring(scpId) .. "'"
	end

	local allowed, gateErr = Containment.CanTransition(scpId, "breached")
	if not allowed then return false, gateErr end

	local minimum = tonumber(cfg("scpf.containment.min_players", 0)) or 0
	local online = activePlayerCount()
	if online < minimum then
		return false, ("breach blocked: %d players online, minimum is %d"):format(online, minimum)
	end

	local cooldown = tonumber(cfg("scpf.containment.breach_cooldown", 0)) or 0
	local elapsed = now() - (Containment.Server.lastBreachAt or 0)
	if cooldown > 0 and elapsed < cooldown then
		return false, ("breach blocked: cooldown %ds remaining"):format(math.ceil(cooldown - elapsed))
	end

	reason = SCPF.Util.SanitizeString(reason or "", 160)
	local name, steamid = actorLabel(actor)

	Containment.SetState(scpId, "breached", { by = name, reason = reason, at = now() })
	Containment.Server.lastBreachAt = now()

	local alertLevel = def.breachAlert or cfg("scpf.containment.breach_alert", "red")
	if Facility and Facility.SetAlert then
		local target = Facility.Higher(alertLevel, Facility.GetAlert())
		Facility.SetAlert(target, actor, ("containment breach: %s"):format(def.name))
	end

	publish(scpId, "breached", name, steamid, reason)
	scheduleAutoRecontain(scpId)

	log.Warn("%s breached by %s (%s)", def.name, name, reason ~= "" and reason or "no reason")
	audit("containment.breach", steamid ~= "" and steamid or name, scpId,
		("%s breached: %s"):format(def.name, reason))
	hook.Run("SCPF.Containment.Breached", scpId, actor, reason)
	return true
end

--- Returns a breached SCP to containment.
--- @param scpId string
--- @param actor Player|string|nil
--- @param reason string|nil
--- @return boolean ok, string|nil err
function Containment.Recontain(scpId, actor, reason)
	local def = Containment.Get(scpId)
	if not def then
		return false, "unknown SCP '" .. tostring(scpId) .. "'"
	end

	local allowed, gateErr = Containment.CanTransition(scpId, "contained")
	if not allowed then return false, gateErr end

	reason = SCPF.Util.SanitizeString(reason or "", 160)
	local name, steamid = actorLabel(actor)

	Containment.SetState(scpId, "contained", { by = name, reason = reason, at = now() })
	cancelAutoRecontain(scpId)
	publish(scpId, "contained", name, steamid, reason)

	if Facility and Facility.SetAlert and not Containment.AnyBreached() then
		Facility.ResetAlert(actor, "all SCPs contained")
	end

	log.Info("%s recontained by %s", def.name, name)
	audit("containment.recontain", steamid ~= "" and steamid or name, scpId,
		("%s recontained: %s"):format(def.name, reason))
	hook.Run("SCPF.Containment.Recontained", scpId, actor, reason)
	return true
end

--- Sends every SCP state to one player, so a late joiner is not blind.
--- @param ply Player
function Containment.SyncTo(ply)
	if not IsValid(ply) then return end
	if not (SCPF.Net and SCPF.Net.Send) then return end
	for _, id in ipairs(Containment.Order) do
		local def = Containment.Get(id)
		SCPF.Net.Send("scpf.containment.public", ply, {
			scp = id,
			name = def and def.name or id,
			state = Containment.GetState(id) or "contained",
			at = now(),
		})
	end
end

--- Convenience used by staff tooling and by the SCP modules.
--- @param scpId string
--- @return boolean
function Containment.IsBreached(scpId)
	return Containment.GetState(scpId) == "breached"
end

--------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------

hook.Add("InitPostEntity", "SCPF.Containment.Init", function()
	Containment.Server.lastBreachAt = 0
	for _, id in ipairs(Containment.Order) do
		Containment.SetState(id, "contained", { at = now(), reason = "round start" })
	end
	log.Info("%d SCP definitions registered", #Containment.Order)
end)

hook.Add("PlayerInitialSpawn", "SCPF.Containment.Sync", function(ply)
	timer.Simple(2, function()
		if IsValid(ply) and SCPF.Net and SCPF.Net.Send then
			Containment.SyncTo(ply)
			if Facility and Facility.SyncTo then Facility.SyncTo(ply) end
		end
	end)
end)

hook.Add("ShutDown", "SCPF.Containment.Shutdown", function()
	for scpId in pairs(Containment.Server.autoTimers) do
		local timerName = "SCPF.Containment.Auto." .. scpId
		if timer.Exists(timerName) then timer.Remove(timerName) end
	end
	Containment.Server.autoTimers = {}
end)

--------------------------------------------------------------------------
-- Commands (prefixed scpf_scp_* so they cannot collide with staff aliases)
--------------------------------------------------------------------------

local function registerCommand(name, permission, minArgs, maxArgs, usage, run)
	if SCPF.Commands and SCPF.Commands.Register then
		SCPF.Commands.Register(name, {
			permission = permission, minArgs = minArgs, maxArgs = maxArgs,
			usage = usage, run = run,
		})
		return
	end

	concommand.Add(name, function(ply, _, args)
		if IsValid(ply) and not SCPF.Permissions.Has(ply, permission) then
			ply:PrintMessage(HUD_PRINTCONSOLE, "You do not have permission to use " .. name)
			return
		end
		local ok, err = run(ply, args)
		if not ok and IsValid(ply) then
			ply:PrintMessage(HUD_PRINTCONSOLE, tostring(err or "failed"))
		end
	end)
end

registerCommand("scpf_scp_breach", "scpf.staff.containment", 1, 5,
	"scpf_scp_breach <scpId> [reason]", function(actor, args)
		local ok, err = Containment.Breach(args[1], actor, table.concat(args, " ", 2))
		if not ok then return false, err end
		return true
	end)

registerCommand("scpf_scp_recontain", "scpf.staff.containment", 1, 5,
	"scpf_scp_recontain <scpId> [reason]", function(actor, args)
		local ok, err = Containment.Recontain(args[1], actor, table.concat(args, " ", 2))
		if not ok then return false, err end
		return true
	end)

-- The player-side verbs of the containment loop. Without them every breach and
-- recontainment needs staff at a console, which makes the SCPs scenery on a
-- server with no admin online. Both still pass the population gate, the breach
-- cooldown, the alert rules and the audit trail: they are permissions, not
-- overrides.
registerCommand("scpf_scp_escape", "scpf.scp.escape", 0, 3,
	"scpf_scp_escape [reason]", function(actor, args)
		if not IsValid(actor) or not actor.IsPlayer or not actor:IsPlayer() then
			return false, "only the SCP itself can use this"
		end

		local roleId = SCPF.Roles and SCPF.Roles.GetPlayerRole and SCPF.Roles.GetPlayerRole(actor)
		local scpId = roleId and SCPF.Roles.GetSCPId and SCPF.Roles.GetSCPId(roleId)
		if not scpId then return false, "your role is not an SCP" end

		local reason = table.concat(args or {}, " ")
		if reason == "" then reason = "escaped containment" end
		local ok, err = Containment.Breach(scpId, actor, reason)
		if not ok then return false, err end
		return true
	end)

registerCommand("scpf_mtf_recontain", "scpf.mtf.recontain", 1, 5,
	"scpf_mtf_recontain <scpId> [reason]", function(actor, args)
		local ok, err = Containment.Recontain(args[1], actor, table.concat(args, " ", 2))
		if not ok then return false, err end
		return true
	end)
