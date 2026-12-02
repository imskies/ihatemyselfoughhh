--[[----------------------------------------------------------------------------
    SCPF | facility.server -- authoritative alert state
    ----------------------------------------------------------------------------
    One source of truth for the site alert. Every change is:
      * validated against the shared level table,
      * idempotent (setting the same level twice is not an event),
      * broadcast once to everyone (public information, no private payload),
      * audited, and exposed as the SCPF.Facility.AlertChanged hook.

    The client cache is display-only; nothing here reads a client value.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF.Facility.State then return end

local Facility = SCPF.Facility
local log = SCPF.Log.Child("facility")

local function cfg(id, default)
	return SCPF.Config.GetOr(id, default)
end

Facility.State = {
	alert = "green",
	changedAt = 0,
	changedBy = "",
	reason = "",
}

--- Resolves an actor (Player, "console", or nil) to a loggable identity without
--- leaking anything beyond what an audit record needs.
--- @param actor Player|string|nil
--- @return string name, string id
local function actorLabel(actor)
	if IsValid(actor) and actor:IsPlayer() then
		return SCPF.Util.PlayerName(actor), SCPF.Util.SteamID64(actor) or ""
	end
	if type(actor) == "string" then return actor, "" end
	return "console", ""
end

--- Writes an audit record through whichever audit API is present. Kept
--- defensive so the facility still works when the audit module is disabled.
--- @param action string
--- @param actor string
--- @param detail string
local function audit(action, actor, detail)
	local A = SCPF.Audit
	if not A then return end
	if A.Record then
		pcall(A.Record, action, actor, "facility", detail)
	elseif A.Write then
		pcall(A.Write, { action = action, actor = actor, target = "facility", detail = detail })
	end
end

--- @return string
function Facility.GetDefaultAlert()
	local ok, canonical = Facility.ValidateAlert(cfg("scpf.facility.default_alert", "green"))
	return ok and canonical or "green"
end

--- Sets the site alert. Server authoritative.
--- @param id string
--- @param actor Player|string|nil
--- @param reason string|nil
--- @return boolean ok, string|nil err
function Facility.SetAlert(id, actor, reason)
	local ok, canonical, err = Facility.ValidateAlert(id)
	if not ok then
		log.Warn("rejected alert %s: %s", tostring(id), tostring(err))
		return false, err
	end

	reason = SCPF.Util.SanitizeString(reason or "", 160)
	local name, steamid = actorLabel(actor)
	local state = Facility.State

	if state.alert == canonical and state.reason == reason then
		return true
	end

	local previous = state.alert
	state.alert = canonical
	state.changedAt = SCPF.Util.UnixTime()
	state.changedBy = name

	-- The HUD reads this replicated global string; the authoritative value stays
	-- in Facility.State and is never read back from the client.
	if SetGlobalString then SetGlobalString("SCPF.Alert", canonical) end
	state.reason = reason

	Facility.Current = canonical
	Facility.Reason = reason
	Facility.ChangedAt = state.changedAt

	if SCPF.Net and SCPF.Net.Send then
		SCPF.Net.Send("scpf.facility.alert", nil, {
			alert = canonical,
			reason = reason,
			by = name,
			at = state.changedAt,
		})
	end

	log.Info("alert %s -> %s by %s (%s)", previous, canonical, name, reason ~= "" and reason or "no reason")
	audit("facility.alert", steamid ~= "" and steamid or name,
		("alert %s -> %s: %s"):format(previous, canonical, reason))

	hook.Run("SCPF.Facility.AlertChanged", canonical, previous, actor, reason)
	return true
end

--- Returns the site to its configured default once nothing is breached.
--- @param actor Player|string|nil
--- @param reason string|nil
--- @return boolean ok
function Facility.ResetAlert(actor, reason)
	return Facility.SetAlert(Facility.GetDefaultAlert(), actor, reason or "reset")
end

--- Public snapshot for the HUD and for late joiners.
--- @return table
function Facility.GetState()
	return {
		alert = Facility.State.alert,
		reason = Facility.State.reason,
		changedAt = Facility.State.changedAt,
		changedBy = Facility.State.changedBy,
	}
end

--- Sends the current alert to one player (used when a client finishes loading,
--- so it does not have to wait for the next change).
--- @param ply Player
function Facility.SyncTo(ply)
	if not IsValid(ply) then return end
	if not (SCPF.Net and SCPF.Net.Send) then return end
	SCPF.Net.Send("scpf.facility.alert", ply, {
		alert = Facility.State.alert,
		reason = Facility.State.reason,
		by = Facility.State.changedBy,
		at = Facility.State.changedAt,
	})
end

--------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------

hook.Add("InitPostEntity", "SCPF.Facility.Init", function()
	local default = Facility.GetDefaultAlert()
	Facility.State.alert = default
	Facility.State.reason = ""
	Facility.Current = default
	Facility.ChangedAt = SCPF.Util.UnixTime()
	log.Info("site alert initialised to %s", default)
end)

hook.Add("ShutDown", "SCPF.Facility.Shutdown", function()
	if timer.Exists("SCPF.Facility.Alarm") then timer.Remove("SCPF.Facility.Alarm") end
end)

--------------------------------------------------------------------------
-- Console commands (distinct names so the staff module can own the aliases)
--------------------------------------------------------------------------

-- `scpf_alert` is registered by the staff module, which owns the staff command
-- surface and its permission defaults. Registering it here as well would make
-- the effective implementation depend on module load order.
