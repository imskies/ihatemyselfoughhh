--[[----------------------------------------------------------------------------
    SCPF | hud.client -- roleplay HUD
    ----------------------------------------------------------------------------
    Data sources, in order of preference:

      * networked player vars set by the owning server module
        (`SCPF.Name`, `SCPF.Department`, `SCPF.Rank`, `SCPF.Role`),
      * the global string `SCPF.Alert` written by the facility module,
      * the shared radio feed pushed by the chat renderer.

    There is no polling and no per-frame network traffic: NW vars and global
    strings are replicated by the engine, and HUDPaint only reads cached values.

    The reference's HUD wrote whole chat lines into `SetNWString`
    (`atlas_hud/.../sv_scprphud.lua:21-33`), which replicated every message to
    every client. Here the radio feed is local, bounded and transient.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.HUD then return end

local HUD = {}
SCPF.HUD = HUD

HUD.Enabled = true
HUD.Fonts = {}
HUD.ColourCache = {}
HUD.ColourCacheAt = 0
HUD.ColourCacheTTL = 5

local log = SCPF.Log.Child("hud")

local surface, draw, Color = surface, draw, Color
local DEFAULT_ACCENT = { 96, 165, 250 }

--------------------------------------------------------------------------
-- Fonts and colours
--------------------------------------------------------------------------

local function ensureFont(name, size, weight)
	if HUD.Fonts[name] then return end
	if not surface or not surface.CreateFont then return end
	surface.CreateFont(name, {
		font = "Roboto",
		size = size,
		weight = weight or 500,
		antialias = true,
		extended = true,
	})
	HUD.Fonts[name] = true
end

local function configColour(key, fallback)
	local now = SCPF.Util.Now()
	if now - HUD.ColourCacheAt > HUD.ColourCacheTTL then
		HUD.ColourCache = {}
		HUD.ColourCacheAt = now
	end
	if HUD.ColourCache[key] then return HUD.ColourCache[key] end

	local value
	if SCPF.Config and SCPF.Config.Get then value = SCPF.Config.Get(key) end
	local out = fallback
	if type(value) == "table" then
		-- Config colours are {r,g,b,a}; older callers and the fallback use an
		-- array. Accept both rather than silently ignoring the configured accent.
		local r, g, b = value.r or value[1], value.g or value[2], value.b or value[3]
		if r and g and b then out = { r, g, b } end
	end
	HUD.ColourCache[key] = out
	return out
end

local function accent()
	return configColour("scpf.hud.accent_color", DEFAULT_ACCENT)
end

local function enabled()
	if not HUD.Enabled then return false end
	if SCPF.Config and SCPF.Config.Get then
		local value = SCPF.Config.Get("scpf.hud.enabled")
		if value == false then return false end
	end
	-- Respect the player's own HUD preference.
	local drawHud = GetConVar and GetConVar("cl_drawhud")
	if drawHud and drawHud:GetBool() == false then return false end
	return true
end

--------------------------------------------------------------------------
-- State readers (cheap; no traces, no table scans)
--------------------------------------------------------------------------

local function playerValue(ply, key, fallback)
	if not IsValid(ply) then return fallback end
	local value = ply:GetNWString(key, "")
	if value == nil or value == "" then return fallback end
	return value
end

--- Called by other client modules when something they own changes.
function HUD.Invalidate()
	HUD.ColourCache = {}
	HUD.ColourCacheAt = 0
end

--- Snapshot for other modules/tests. Never touches the network.
--- @param ply Player
--- @return table
function HUD.GetSnapshot(ply)
	local role = playerValue(ply, "SCPF.Role", "")
	local department = playerValue(ply, "SCPF.Department", "")
	local rank = playerValue(ply, "SCPF.Rank", "")

	return {
		name = playerValue(ply, "SCPF.Name", IsValid(ply) and ply:Nick() or "Unknown"),
		department = department,
		rank = rank,
		role = role,
		alert = GetGlobalString and GetGlobalString("SCPF.Alert", "green") or "green",
		alive = IsValid(ply) and ply:Alive() or false,
	}
end

--------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------

local ALERTS = {
	green = { label = "CODE GREEN", colour = { 90, 200, 120 } },
	yellow = { label = "CODE YELLOW", colour = { 230, 200, 80 } },
	red = { label = "CODE RED", colour = { 230, 90, 90 } },
	black = { label = "CODE BLACK", colour = { 170, 120, 230 } },
}

local function drawIdentity(ply, snapshot)
	local pad = 18
	local x, y = pad, ScrH() - 84
	local w, h = 260, 66

	draw.RoundedBox(6, x, y, w, h, Color(12, 14, 18, 210))
	draw.RoundedBox(6, x, y, 4, h, Color(accent()[1], accent()[2], accent()[3], 255))

	draw.SimpleText(snapshot.name, "SCPF.HUD.Name", x + 16, y + 8, Color(240, 240, 240))
	draw.SimpleText(snapshot.rank or snapshot.role, "SCPF.HUD.Small", x + 16, y + 30, Color(160, 168, 180))
	draw.SimpleText(snapshot.department, "SCPF.HUD.Small", x + 16, y + 46,
		Color(accent()[1], accent()[2], accent()[3]))
end

local function drawAlert(snapshot)
	local alert = ALERTS[snapshot.alert] or ALERTS.green
	local label = alert.label
	local w = draw.GetTextSize and draw.GetTextSize(label, "SCPF.HUD.Alert") or 160
	local x = ScrW() * 0.5 - (w * 0.5 + 24)
	local y = 14

	draw.RoundedBox(4, x, y, w + 48, 30, Color(10, 12, 16, 200))
	draw.SimpleText(label, "SCPF.HUD.Alert", ScrW() * 0.5, y + 15,
		Color(alert.colour[1], alert.colour[2], alert.colour[3]), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end

local function drawRadio()
	local feed = SCPF.Chat and SCPF.Chat.RadioFeed
	if not feed or #feed == 0 then return end

	local now = SCPF.Util.Now()
	local x = ScrW() - 320
	local y = 90

	for i = 1, #feed do
		local entry = feed[i]
		local age = now - (entry.at or now)
		if age > 12 then break end
		local alpha = math.Clamp(255 - age * 18, 0, 255)

		draw.SimpleText(("%s: %s"):format(entry.name, entry.text), "SCPF.HUD.Small",
			x, y + (i - 1) * 18, Color(220, 220, 220, alpha))
	end
end

hook.Add("HUDPaint", "SCPF.HUD.Paint", function()
	if not enabled() then return end
	if not surface or not draw then return end

	ensureFont("SCPF.HUD.Name", 18, 600)
	ensureFont("SCPF.HUD.Small", 14, 500)
	ensureFont("SCPF.HUD.Alert", 16, 700)

	local ply = LocalPlayer and LocalPlayer()
	if not IsValid(ply) then return end

	local snapshot = HUD.GetSnapshot(ply)
	drawIdentity(ply, snapshot)
	drawAlert(snapshot)
	drawRadio()
end)

hook.Add("SCPF.Chat.Radio", "SCPF.HUD.RadioRefresh", function()
	HUD.Invalidate()
end)

log.Debug("hud ready")
