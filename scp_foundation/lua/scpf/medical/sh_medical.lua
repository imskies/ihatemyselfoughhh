--[[----------------------------------------------------------------------------
    SCPF | medical.shared -- the injury state machine (pure)
    ----------------------------------------------------------------------------
    Deliberately small and semi-serious: a player is healthy, injured (bleeding),
    downed (revivable for a short window) or dead. There is no bone surgery, no
    organ model and no client-side state.

    Everything in this file is pure so the offline specs exercise the exact
    transitions the server uses. The server half (`sv_medical.lua`) owns the
    timers, health changes, permissions and audit rows and calls `Transition`
    instead of re-implementing the rules.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Medical and SCPF.Medical.Transition then return end

_G.SCPF = _G.SCPF or {}

local Medical = SCPF.Medical or {}
SCPF.Medical = Medical

Medical.States = {
	HEALTHY = "healthy",
	INJURED = "injured",
	DOWNED = "downed",
	DEAD = "dead",
}

Medical.Events = {
	DAMAGE = "damage",
	HEAL = "heal",
	DOWN = "down",
	REVIVE = "revive",
	DEATH = "death",
}

local STATES = Medical.States
local EVENTS = Medical.Events

local VALID_STATE = {
	healthy = true, injured = true, downed = true, dead = true,
}

--- The HUD reads an integer because NWInt is cheaper than a string and cannot
--- be spoofed by a client. Order is stable: do not renumber without a migration.
local STATE_TO_INT = { healthy = 0, injured = 1, downed = 2, dead = 3 }
local INT_TO_STATE = { [0] = "healthy", [1] = "injured", [2] = "downed", [3] = "dead" }

--- @param state any
--- @return boolean
function Medical.IsState(state)
	return VALID_STATE[state] == true
end

--- @param state any
--- @return boolean
function Medical.IsDowned(state)
	return state == STATES.DOWNED
end

--- A treatable player is injured but still standing. A downed player needs a
--- revive, not a bandage; treating them would skip the revive permission.
--- @param state any
--- @return boolean
function Medical.CanTreat(state)
	return state == STATES.INJURED
end

--- @param state any
--- @return boolean
function Medical.CanRevive(state)
	return state == STATES.DOWNED
end

--- @param state any
--- @return boolean
function Medical.IsAlive(state)
	return state == STATES.HEALTHY or state == STATES.INJURED or state == STATES.DOWNED
end

--- @param state any
--- @return number 0..3, -1 for an unknown state
function Medical.StateToInt(state)
	return STATE_TO_INT[state] or -1
end

--- @param value any
--- @return string
function Medical.IntToState(value)
	return INT_TO_STATE[tonumber(value) or -1] or STATES.HEALTHY
end

--- The single rule table. Returns the next state and a short reason; the server
--- logs the reason and never has to guess why a transition was refused.
--- @param current string
--- @param event string
--- @return string next, string|nil reason
function Medical.Transition(current, event)
	if not VALID_STATE[current] then
		return STATES.HEALTHY, "unknown current state"
	end

	if event == EVENTS.DAMAGE then
		if current == STATES.HEALTHY then return STATES.INJURED, "damaged" end
		if current == STATES.INJURED then return STATES.INJURED, "still injured" end
		if current == STATES.DOWNED then return STATES.DOWNED, "already downed" end
		return STATES.DEAD, "already dead"
	end

	if event == EVENTS.HEAL then
		if current == STATES.INJURED then return STATES.HEALTHY, "treated" end
		return current, "nothing to treat"
	end

	if event == EVENTS.DOWN then
		if current == STATES.HEALTHY or current == STATES.INJURED then
			return STATES.DOWNED, "downed"
		end
		if current == STATES.DOWNED then return STATES.DOWNED, "already downed" end
		return STATES.DEAD, "already dead"
	end

	if event == EVENTS.REVIVE then
		if current == STATES.DOWNED then return STATES.INJURED, "revived" end
		return current, "not downed"
	end

	if event == EVENTS.DEATH then
		if current == STATES.DEAD then return STATES.DEAD, "already dead" end
		return STATES.DEAD, "died"
	end

	return current, "unknown event"
end

--- Seconds left in the revive window. A downed player whose window has expired
--- is dead; the server turns that result into a kill.
--- @param downedAt number|nil
--- @param now number
--- @param window number
--- @return number
function Medical.ReviveTime(downedAt, now, window)
	local at = tonumber(downedAt)
	local current = tonumber(now)
	local limit = tonumber(window)
	if not at or not current or not limit or limit <= 0 then return 0 end
	local remaining = (at + limit) - current
	if remaining < 0 then return 0 end
	return remaining
end

--- Short label for chat / HUD messages.
--- @param state string
--- @return string
function Medical.Label(state)
	if state == STATES.INJURED then return "Injured" end
	if state == STATES.DOWNED then return "Downed" end
	if state == STATES.DEAD then return "Dead" end
	return "Healthy"
end
