--[[----------------------------------------------------------------------------
    SCPF | facility.shared -- alert levels as data
    ----------------------------------------------------------------------------
    Alert levels are pure data so the server, the HUD, the alarm and the tests all
    agree on the same set. The server owns the authoritative level; clients keep
    a read-only cache in SCPF.Facility.Current for display only.

    Nothing here trusts a client value: SetLocalAlert is presentation state.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Facility then return end

_G.SCPF = _G.SCPF or {}

local Facility = {}
SCPF.Facility = Facility

local log = SCPF.Log and SCPF.Log.Child("facility") or nil

Facility.Levels = {
	green = {
		id = "green", order = 1, label = "Code Green", short = "GREEN",
		color = { 88, 168, 112, 255 },
		description = "Normal site operations.",
		sound = "",
	},
	yellow = {
		id = "yellow", order = 2, label = "Code Yellow", short = "YELLOW",
		color = { 226, 186, 78, 255 },
		description = "Containment anomaly reported; SCP movement unconfirmed.",
		sound = "",
	},
	red = {
		id = "red", order = 3, label = "Code Red", short = "RED",
		color = { 214, 74, 74, 255 },
		description = "Containment breach in progress.",
		sound = "",
	},
	black = {
		id = "black", order = 4, label = "Code Black", short = "BLACK",
		color = { 168, 64, 196, 255 },
		description = "Site-wide catastrophic failure; all personnel respond.",
		sound = "",
	},
}

Facility.Order = { "green", "yellow", "red", "black" }
Facility.Default = "green"
Facility.Current = "green"   -- client display cache (server mirrors it)
Facility.Reason = ""
Facility.ChangedAt = 0

--- Normalises and validates an alert id.
--- @param id any
--- @return boolean ok, string|nil canonical, string|nil err
function Facility.ValidateAlert(id)
	if type(id) ~= "string" then
		return false, nil, "alert id must be text"
	end
	local canonical = id:lower():gsub("^%s+", ""):gsub("%s+$", "")
	if canonical:sub(1, 5) == "code " then canonical = canonical:sub(6) end
	local def = Facility.Levels[canonical]
	if not def then
		return false, nil, "unknown alert level '" .. tostring(id) .. "'"
	end
	return true, def.id, nil
end

--- @param id string
--- @return table|nil
function Facility.Get(id)
	if type(id) ~= "string" then return nil end
	return Facility.Levels[id:lower()]
end

--- @return string
function Facility.GetAlert()
	return Facility.Current or Facility.Default
end

--- @return table
function Facility.GetDefinition()
	return Facility.Levels[Facility.GetAlert()] or Facility.Levels[Facility.Default]
end

--- @param id string
--- @return table r,g,b,a
function Facility.Color(id)
	local def = Facility.Get(id)
	return def and def.color or Facility.Levels[Facility.Default].color
end

--- @param a string
--- @param b string
--- @return string the more severe of the two
function Facility.Higher(a, b)
	local defA, defB = Facility.Get(a), Facility.Get(b)
	if not defA then return defB and defB.id or Facility.Default end
	if not defB then return defA.id end
	return defA.order >= defB.order and defA.id or defB.id
end

--- @param a string
--- @param b string
--- @return boolean true when a is at least as severe as b
function Facility.AtLeast(a, b)
	local defA, defB = Facility.Get(a), Facility.Get(b)
	if not defA or not defB then return false end
	return defA.order >= defB.order
end

--- Client-side cache only. Never call this on the server as authority.
--- @param id string
--- @param reason string|nil
function Facility.SetLocalAlert(id, reason)
	local ok, canonical = Facility.ValidateAlert(id)
	if not ok then return false end
	local changed = Facility.Current ~= canonical
	Facility.Current = canonical
	Facility.Reason = reason or ""
	Facility.ChangedAt = SCPF.Util and SCPF.Util.UnixTime and SCPF.Util.UnixTime() or os.time()
	if changed then
		hook.Run("SCPF.Facility.LocalAlertChanged", canonical)
	end
	return true
end

--------------------------------------------------------------------------
-- Client presentation: banner + optional alarm loop
--------------------------------------------------------------------------
if CLIENT then
	--- Reads a numeric/bool/string config with a safe default so this module
	--- still behaves when the config module or a given key is absent.
	local function cfg(id, default)
		return SCPF.Config.GetOr(id, default)
	end

	local ALARM_TIMER = "SCPF.Facility.Alarm"

	local function stopAlarm()
		if timer.Exists(ALARM_TIMER) then timer.Remove(ALARM_TIMER) end
	end

	local function startAlarm(soundPath, interval)
		stopAlarm()
		if type(soundPath) ~= "string" or soundPath == "" then return end
		interval = math.max(2, tonumber(interval) or 20)
		timer.Create(ALARM_TIMER, interval, 0, function()
			local ply = LocalPlayer and LocalPlayer()
			if not IsValid(ply) then return end
			ply:EmitSound(soundPath, 75, 100)
		end)
	end

	local function applyAlarm(levelId)
		local def = Facility.Get(levelId)
		local configured = cfg("scpf.facility.alarm_sound", def and def.sound or "")
		if type(configured) == "string" and configured ~= "" then
			startAlarm(configured, cfg("scpf.facility.alarm_interval", 20))
		else
			stopAlarm()
		end
	end

	hook.Add("SCPF.Facility.LocalAlertChanged", "SCPF.Facility.Alarm", function(levelId)
		applyAlarm(levelId)
	end)

	hook.Add("ShutDown", "SCPF.Facility.Alarm", stopAlarm)

	--- Sound paths are external assets. If none is configured this is silent by
	--- design, and we say so once so an operator does not hunt for a bug.
	local sound = cfg("scpf.facility.alarm_sound", "")
	if type(sound) ~= "string" or sound == "" then
		if log then log.Debug("no scpf.facility.alarm_sound configured; alarm is silent") end
	end
end

--------------------------------------------------------------------------
-- Network contract (registered once, per realm)
--------------------------------------------------------------------------
if SCPF.Net and SCPF.Net.Register then
	SCPF.Net.Register("scpf.facility.alert", {
		direction = "s2c",
		fields = {
			alert = { type = "string", required = true, maxLen = 16 },
			reason = { type = "string", maxLen = 160 },
			by = { type = "string", maxLen = 64 },
			at = { type = "number" },
		},
		onReceive = function(payload)
			Facility.SetLocalAlert(payload.alert, payload.reason)
			Facility.Reason = payload.reason or ""
			Facility.ChangedAt = payload.at or Facility.ChangedAt
		end,
	})
end
