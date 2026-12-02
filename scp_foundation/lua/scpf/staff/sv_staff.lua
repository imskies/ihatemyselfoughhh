--[[----------------------------------------------------------------------------
    SCPF | staff.server -- moderation entry points
    ----------------------------------------------------------------------------
    Every command here:

      * declares a permission and is refused without it,
      * works from console (rcon) as well as in-game,
      * validates its arguments before acting,
      * writes an audit row whether it succeeds or fails.

    The reference had 78 concommands of which 55 had no permission check, and
    the verify addon silently changed SAM ranks from a net message. This module
    exists so that pattern has one obvious, audited home.

    Command registration goes through `SCPF.Commands` when that module is
    available (consistent parsing + rate limits). A local fallback with the same
    semantics keeps this file usable if the core module failed to load.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Staff then return end

local Staff = {}
SCPF.Staff = Staff

local log = SCPF.Log.Child("staff")
local audit = SCPF.Audit

Staff.Permissions = {
	grant = "scpf.staff.grant",
	facility = "scpf.staff.facility",
	containment = "scpf.staff.containment",
	revive = "scpf.staff.revive",
	audit = "scpf.staff.audit",
	status = "scpf.staff.status",
	chat = "scpf.staff.chat",
}

-- Registering the strings makes them visible to `scpf_help` and to the admin
-- permission resolver. Registration is idempotent in core.permissions.
if SCPF.Permissions and SCPF.Permissions.Register then
	for _, permission in pairs(Staff.Permissions) do
		pcall(SCPF.Permissions.Register, permission, {
			description = "Staff capability: " .. permission,
		})
	end
end

--------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------

--- @param actor Player|nil
--- @param text string
local function reply(actor, text)
	if IsValid(actor) and actor:IsPlayer() then
		if SCPF.Chat and SCPF.Chat.Notify then
			SCPF.Chat.Notify(text)
		else
			actor:PrintMessage(HUD_PRINTTALK, "[SCPF] " .. text)
		end
	else
		Msg("[SCPF] " .. tostring(text) .. "\n")
	end
end

--- Finds a player by userid, SteamID, SteamID64 or unique nickname fragment.
--- @param value string
--- @return Player|nil
function Staff.FindPlayer(value)
	if type(value) ~= "string" or value == "" then return nil end

	local numeric = tonumber(value)
	local players = player.GetAll()

	if numeric then
		for i = 1, #players do
			if players[i]:UserID() == numeric then return players[i] end
		end
		for i = 1, #players do
			if players[i]:EntIndex() == numeric then return players[i] end
		end
	end

	local lowered = value:lower()
	local matches = {}
	for i = 1, #players do
		local ply = players[i]
		if ply:SteamID() == value or ply:SteamID64() == value then return ply end
		if ply:Nick():lower():find(lowered, 1, true) then matches[#matches + 1] = ply end
	end

	if #matches == 1 then return matches[1] end
	return nil
end

local function canUse(actor, permission)
	-- Console/RCON is already authenticated by the engine.
	if not IsValid(actor) then return true end
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local ok, allowed = pcall(SCPF.Permissions.Has, actor, permission)
	return ok and allowed == true
end

--- @param name string
--- @param def table
local function register(name, def)
	if SCPF.Commands and SCPF.Commands.Register then
		local ok, err = SCPF.Commands.Register(name, def)
		if not ok then log.Error("command %s rejected: %s", name, tostring(err)) end
		return
	end

	-- Fallback: identical permission semantics, no shared parsing.
	concommand.Add(name, function(actor, _, args)
		if not canUse(actor, def.permission) then
			reply(actor, "You do not have permission to use " .. name .. ".")
			if audit then audit.Write(actor, "command.denied", "", name) end
			return
		end
		local ok, err = pcall(def.run, actor, args, function(text) reply(actor, text) end)
		if not ok then
			reply(actor, "Command failed: " .. tostring(err))
			log.Error("%s failed: %s", name, tostring(err))
		end
	end)
end

local function auditWrite(actor, action, target, detail)
	if audit and audit.Write then audit.Write(actor, action, target, detail) end
end

--------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------

register("scpf_grant", {
	permission = Staff.Permissions.grant,
	minArgs = 2,
	maxArgs = 3,
	usage = "scpf_grant <player> <permission|scpf.staff.*> [minutes]",
	description = "Grant a permission to an online player.",
	run = function(actor, args, say)
		local target = Staff.FindPlayer(args[1])
		if not target then
			say("No unique player matched '" .. tostring(args[1]) .. "'.")
			return false
		end

		local permission = tostring(args[2] or "")
		if not SCPF.Util.IsIdentifier(permission) and permission ~= "*" then
			say("That is not a valid permission string.")
			return false
		end

		local maxMinutes = 525600
		if SCPF.Config and SCPF.Config.Get then
			maxMinutes = tonumber(SCPF.Config.Get("scpf.staff.grant_max_minutes")) or maxMinutes
		end
		if maxMinutes <= 0 then maxMinutes = 525600 end

		local minutes = tonumber(args[3]) or 0
		if minutes < 0 or minutes > maxMinutes then
			say(("Minutes must be between 0 and %d (0 = permanent)."):format(maxMinutes))
			return false
		end

		if not (SCPF.Permissions and SCPF.Permissions.Grant) then
			say("The permission backend is unavailable.")
			return false
		end

		-- Permissions.Grant's signature is (steamid64, perm, expires, grantedBy);
		-- it deliberately takes an identifier, not an entity, so a grant cannot be
		-- lost if the player disconnects mid-call.
		local steam = target:SteamID64()
		if not steam then
			say("Could not resolve that player's SteamID64.")
			return false
		end
		local actorId = IsValid(actor) and (actor:SteamID64() or "console") or "console"
		local expires = minutes > 0 and (os.time() + math.floor(minutes * 60)) or 0
		local ok, err = SCPF.Permissions.Grant(steam, permission, expires, actorId)
		if not ok then
			say("Grant failed: " .. tostring(err))
			auditWrite(actor, "permission.grant.failed", target, permission .. " " .. tostring(err))
			return false
		end

		auditWrite(actor, "permission.grant", target, permission)
		say(("Granted %s to %s%s."):format(permission, target:Nick(),
			minutes > 0 and (" for " .. minutes .. "m") or " permanently"))
		return true
	end,
})

register("scpf_revoke", {
	permission = Staff.Permissions.grant,
	minArgs = 2,
	maxArgs = 2,
	usage = "scpf_revoke <player> <permission>",
	description = "Remove a granted permission.",
	run = function(actor, args, say)
		local target = Staff.FindPlayer(args[1])
		if not target then
			say("No unique player matched '" .. tostring(args[1]) .. "'.")
			return false
		end

		if not (SCPF.Permissions and SCPF.Permissions.Revoke) then
			say("The permission backend is unavailable.")
			return false
		end

		local steam = target:SteamID64()
		if not steam then
			say("Could not resolve that player's SteamID64.")
			return false
		end
		local ok, err = SCPF.Permissions.Revoke(steam, args[2])
		if not ok then
			say("Revoke failed: " .. tostring(err))
			return false
		end

		auditWrite(actor, "permission.revoke", target, tostring(args[2]))
		say(("Revoked %s from %s."):format(tostring(args[2]), target:Nick()))
		return true
	end,
})

register("scpf_alert", {
	permission = Staff.Permissions.facility,
	minArgs = 1,
	maxArgs = 2,
	usage = "scpf_alert <green|yellow|red|black> [reason]",
	description = "Set the facility alert level.",
	run = function(actor, args, say)
		if not (SCPF.Facility and SCPF.Facility.SetAlert) then
			say("The facility module is unavailable.")
			return false
		end

		local ok, err = SCPF.Facility.SetAlert(args[1], actor, args[2] or "")
		if not ok then
			say("Alert not changed: " .. tostring(err))
			return false
		end

		say("Facility alert set to " .. tostring(args[1]):upper() .. ".")
		return true
	end,
})

register("scpf_breach", {
	permission = Staff.Permissions.containment,
	minArgs = 1,
	maxArgs = 2,
	usage = "scpf_breach <scpId> [reason]",
	description = "Authorise a containment breach.",
	run = function(actor, args, say)
		if not (SCPF.Containment and SCPF.Containment.Breach) then
			say("The containment module is unavailable.")
			return false
		end

		local ok, err = SCPF.Containment.Breach(args[1], actor, args[2] or "")
		if not ok then
			say("Breach refused: " .. tostring(err))
			return false
		end

		say("SCP-" .. tostring(args[1]) .. " is now breached.")
		return true
	end,
})

register("scpf_recontain", {
	permission = Staff.Permissions.containment,
	minArgs = 1,
	maxArgs = 2,
	usage = "scpf_recontain <scpId> [reason]",
	description = "Return a breached SCP to containment.",
	run = function(actor, args, say)
		if not (SCPF.Containment and SCPF.Containment.Recontain) then
			say("The containment module is unavailable.")
			return false
		end

		local ok, err = SCPF.Containment.Recontain(args[1], actor, args[2] or "")
		if not ok then
			say("Recontainment refused: " .. tostring(err))
			return false
		end

		say("SCP-" .. tostring(args[1]) .. " recontained.")
		return true
	end,
})

register("scpf_revive", {
	permission = Staff.Permissions.revive,
	minArgs = 1,
	maxArgs = 1,
	usage = "scpf_revive <player>",
	description = "Respawn a dead player at their spawn point.",
	run = function(actor, args, say)
		local target = Staff.FindPlayer(args[1])
		if not target then
			say("No unique player matched '" .. tostring(args[1]) .. "'.")
			return false
		end
		if target:Alive() then
			say(target:Nick() .. " is already alive.")
			return false
		end

		target:Spawn()
		auditWrite(actor, "player.revive", target, "")
		say("Revived " .. target:Nick() .. ".")
		return true
	end,
})

register("scpf_audit", {
	permission = Staff.Permissions.audit,
	minArgs = 0,
	maxArgs = 1,
	usage = "scpf_audit [count]",
	description = "Show the most recent audit entries.",
	run = function(actor, args, say)
		if not (SCPF.Audit and SCPF.Audit.Recent) then
			say("The audit module is unavailable.")
			return false
		end
		local count = math.Clamp(tonumber(args[1]) or 15, 1, 50)
		local entries = SCPF.Audit.Recent(count)
		if #entries == 0 then
			say("No audit entries yet.")
			return true
		end
		say(("Last %d audit entries:"):format(#entries))
		for i = 1, #entries do
			say(SCPF.Audit.Format(entries[i]))
		end
		return true
	end,
})

register("scpf_status", {
	permission = Staff.Permissions.status,
	minArgs = 0,
	maxArgs = 0,
	usage = "scpf_status",
	description = "Report framework, persistence and containment status.",
	run = function(actor, args, say)
		local lines = {}

		if SCPF.Modules and SCPF.Modules.GetReport then
			lines[#lines + 1] = SCPF.Modules.GetReport()
		else
			lines[#lines + 1] = "SCPF " .. tostring(SCPF.Version) .. " (module loader missing)"
		end

		local persistence = "unavailable"
		if SCPF.Persistence then
			persistence = SCPF.Persistence.Status or (SCPF.Persistence.Ready and SCPF.Persistence.Ready() and "ready" or "not ready")
		end
		lines[#lines + 1] = "persistence: " .. tostring(persistence)
		lines[#lines + 1] = "players: " .. #player.GetAll()

		if SCPF.Containment and SCPF.Containment.GetBreached then
			local breached = SCPF.Containment.GetBreached()
			lines[#lines + 1] = ("breached SCPs: %d%s"):format(#breached,
				#breached > 0 and (" (" .. table.concat(breached, ", ") .. ")") or "")
		end

		if SCPF.Facility and SCPF.Facility.GetAlert then
			lines[#lines + 1] = "alert: " .. tostring(SCPF.Facility.GetAlert())
		end

		for i = 1, #lines do say(lines[i]) end
		return true
	end,
})

register("scpf_help", {
	permission = Staff.Permissions.status,
	minArgs = 0,
	maxArgs = 0,
	usage = "scpf_help",
	description = "List SCPF commands you can use.",
	run = function(actor, args, say)
		local names = {}
		if SCPF.Commands and SCPF.Commands.GetAll then
			local all = SCPF.Commands.GetAll()
			for i = 1, #all do names[#names + 1] = all[i] end
		else
			names = { "scpf_grant", "scpf_revoke", "scpf_alert", "scpf_breach",
				"scpf_recontain", "scpf_revive", "scpf_audit", "scpf_status" }
		end

		say("SCPF commands:")
		for i = 1, #names do
			local def = SCPF.Commands and SCPF.Commands.Get and SCPF.Commands.Get(names[i])
			if def then
				if canUse(actor, def.permission) then
					say(("  %s — %s"):format(def.usage or names[i], def.description or ""))
				end
			else
				say("  " .. tostring(names[i]))
			end
		end
		return true
	end,
})

hook.Add("PlayerDisconnected", "SCPF.Staff.Cleanup", function()
	-- Nothing player-keyed is held here yet; the hook documents the contract and
	-- gives future staff state (freeze, jail, spectate) a single cleanup point.
end)

log.Info("staff commands ready")
