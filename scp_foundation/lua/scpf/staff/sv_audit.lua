--[[----------------------------------------------------------------------------
    SCPF | staff.audit -- append-only audit trail
    ----------------------------------------------------------------------------
    Every privileged action goes through here. Two records are kept:

      * a bounded in-memory ring for immediate display (`scpf_audit`),
      * a persisted row through `SCPF.Persistence.WriteAudit` when available.

    Audit rows are never broadcast. Reading them requires `scpf.staff.audit`,
    which is checked by the command, not here -- this module is a recorder.

    Evidence: the reference had 55 unpermissioned concommands and no single
    record of staff actions; SAM's log was per-addon and incomplete, which is why
    `atlas_verify` could silently change a player's rank
    (`atlas_verify/.../sv_verify.lua:56-60`).
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Audit then return end

local Audit = {}
SCPF.Audit = Audit

Audit.Ring = {}
Audit.RingMax = 200

local log = SCPF.Log.Child("audit")

--- Normalises the actor argument to a SteamID64, "console", or "system".
--- @param actor any
--- @return string, string
local function actorIdentity(actor)
	if actor == nil then return "system", "system" end
	if type(actor) == "string" then return actor, actor end

	if IsValid and IsValid(actor) and actor.IsPlayer and actor:IsPlayer() then
		local steam = SCPF.Util.SteamID64(actor)
		return steam or "unknown", SCPF.Util.PlayerName(actor)
	end

	return "system", "system"
end

--- Records one action.
--- @param actor Player|string|nil
--- @param action string  dotted verb, e.g. "role.change"
--- @param target string|Player|nil
--- @param detail string|nil
--- @return table entry
function Audit.Write(actor, action, target, detail)
	-- Callers in other modules may pass a row table (defensive style) instead of
	-- positional arguments. Normalise both shapes here so an audit can never be
	-- silently recorded with a nil action.
	if type(actor) == "table" and action == nil then
		local row = actor
		actor, action, target, detail = row.actor, row.action, row.target, row.detail
	end
	action = tostring(action or "unknown")
	local steam, display = actorIdentity(actor)

	local targetId, targetName = "", ""
	if type(target) == "string" then
		targetId, targetName = target, target
	elseif target ~= nil then
		targetId = SCPF.Util.SteamID64(target) or ""
		targetName = SCPF.Util.PlayerName(target)
	end

	local entry = {
		ts = os.time(),
		actor = steam,
		actorName = display,
		action = SCPF.Util.Truncate(tostring(action or "unknown"), 64),
		target = SCPF.Util.Truncate(targetId or "", 32),
		targetName = SCPF.Util.Truncate(targetName or "", 64),
		detail = SCPF.Util.Truncate(SCPF.Util.SanitizeString(tostring(detail or ""), 256), 256),
	}

	Audit.Ring[#Audit.Ring + 1] = entry
	while #Audit.Ring > Audit.RingMax do table.remove(Audit.Ring, 1) end

	if SCPF.Persistence and SCPF.Persistence.Ready and SCPF.Persistence.Ready() then
		local ok, err = pcall(SCPF.Persistence.WriteAudit, entry)
		if not ok then
			log.Warn("could not persist audit entry: %s", tostring(err))
		end
	end

	log.Debug("%s by %s -> %s (%s)", entry.action, entry.actorName, entry.targetName, entry.detail)
	return entry
end

--- Newest first.
--- @param count number|nil
--- @return table
function Audit.Recent(count)
	count = math.max(1, math.floor(tonumber(count) or 20))
	local out = {}
	for i = #Audit.Ring, 1, -1 do
		out[#out + 1] = Audit.Ring[i]
		if #out >= count then break end
	end
	return out
end

--- Formats an entry for chat/console output.
--- @param entry table
--- @return string
function Audit.Format(entry)
	local stamp = os.date("%H:%M:%S", entry.ts or os.time())
	local who = entry.actorName or entry.actor or "?"
	local target = (entry.targetName ~= "" and entry.targetName) or nil
	local suffix = target and (" -> " .. target) or ""
	return ("[%s] %s %s%s %s"):format(stamp, who, entry.action, suffix, entry.detail or "")
end

hook.Add("ShutDown", "SCPF.Audit.Shutdown", function()
	Audit.Ring = {}
end)

log.Info("audit trail ready")
