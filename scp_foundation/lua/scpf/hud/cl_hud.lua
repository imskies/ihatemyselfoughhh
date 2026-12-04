--[[----------------------------------------------------------------------------
    SCPF | hud.client -- roleplay HUD
    ----------------------------------------------------------------------------
    Data sources, in order of preference:

      * networked player vars set by the owning server module
        (`SCPF.Name`, `SCPF.Department`, `SCPF.Rank`, `SCPF.Role`),
      * the global string `SCPF.Alert` written by the facility module,
      * the shared radio feed pushed by the chat renderer.

    The identity card carries name, role/rank, department and optional
    health/armour bars. Health and armour are read from the local player in
    HUDPaint; nothing here sends or requests a message.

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

--- Config toggle with a safe fallback. `GetOr` is preferred because it applies
--- the schema default when the operator has not overridden the value.
--- @param key string
--- @param fallback boolean
--- @return boolean
local function configBool(key, fallback)
	if SCPF.Config then
		if SCPF.Config.GetOr then return SCPF.Config.GetOr(key, fallback) == true end
		if SCPF.Config.Get then
			local value = SCPF.Config.Get(key)
			if type(value) == "boolean" then return value end
		end
	end
	return fallback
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

	local health = IsValid(ply) and math.max(0, math.floor(ply:Health() or 0)) or 0
	local armor = IsValid(ply) and math.max(0, math.floor(ply:Armor() or 0)) or 0
	local maxHealth = 100
	if IsValid(ply) and ply.GetMaxHealth then
		local value = tonumber(ply:GetMaxHealth())
		if value and value > 0 then maxHealth = value end
	end

	return {
		name = playerValue(ply, "SCPF.Name", IsValid(ply) and ply:Nick() or "Unknown"),
		department = department,
		rank = rank,
		role = role,
		health = health,
		armor = armor,
		maxHealth = maxHealth,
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

local function drawBar(x, y, w, h, ratio, colour)
	draw.RoundedBox(3, x, y, w, h, Color(32, 36, 44, 235))
	local fill = math.Clamp(tonumber(ratio) or 0, 0, 1) * w
	if fill > 2 then draw.RoundedBox(3, x, y, fill, h, colour) end
end

local function drawIdentity(ply, snapshot)
	local showHealth = configBool("scpf.hud.show_health", true)
	local showDepartment = configBool("scpf.hud.show_department", true)

	local health = math.max(0, math.floor(tonumber(snapshot.health) or 0))
	local armor = math.max(0, math.floor(tonumber(snapshot.armor) or 0))
	local maxHealth = math.max(1, tonumber(snapshot.maxHealth) or 100)

	local pad = 18
	local w = 286
	-- The card grows only when a section is actually shown, so turning the
	-- department line or the bars off leaves no empty box behind.
	local h = 62
	if showDepartment then h = h + 16 end
	if showHealth then h = h + 24 end

	local x, y = pad, ScrH() - h - 18

	draw.RoundedBox(6, x, y, w, h, Color(12, 14, 18, 218))
	draw.RoundedBox(6, x, y, 4, h, Color(accent()[1], accent()[2], accent()[3], 255))

	draw.SimpleText(snapshot.name, "SCPF.HUD.Name", x + 16, y + 7, Color(240, 240, 240))
	draw.SimpleText(snapshot.rank or snapshot.role, "SCPF.HUD.Small", x + 16, y + 29,
		Color(160, 168, 180))

	local cursor = y + 46
	if showDepartment then
		draw.SimpleText(snapshot.department, "SCPF.HUD.Small", x + 16, cursor,
			Color(accent()[1], accent()[2], accent()[3]))
		cursor = cursor + 16
	end

	if showHealth then
		local barX, barW = x + 44, w - 60
		draw.SimpleText("HP", "SCPF.HUD.Tiny", x + 16, cursor + 1, Color(150, 158, 170))
		drawBar(barX, cursor + 2, barW, 8, health / math.max(1, maxHealth),
			Color(92, 200, 120, 255))
		draw.SimpleText(tostring(health), "SCPF.HUD.Tiny", x + w - 14, cursor + 1,
			Color(220, 226, 232), TEXT_ALIGN_RIGHT)

		cursor = cursor + 14
		draw.SimpleText("AP", "SCPF.HUD.Tiny", x + 16, cursor + 1, Color(150, 158, 170))
		drawBar(barX, cursor + 2, barW, 6, math.min(armor, 255) / 255,
			Color(accent()[1], accent()[2], accent()[3], 255))
		draw.SimpleText(tostring(armor), "SCPF.HUD.Tiny", x + w - 14, cursor + 1,
			Color(220, 226, 232), TEXT_ALIGN_RIGHT)
	end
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

local function drawVoice(ply)
	if not (ply and ply.IsSpeaking and ply:IsSpeaking()) then return end
	ensureFont("SCPF.HUD.Voice", 13, 700)
	local text = "VOICE"
	local width = surface.GetTextSize and surface.GetTextSize(text) or 48
	local x, y = ScrW() * 0.5 - width * 0.5, ScrH() - 78
	draw.RoundedBox(4, x - 8, y - 3, width + 16, 20, Color(30, 90, 140, 220))
	draw.SimpleText(text, "SCPF.HUD.Voice", x, y, Color(220, 240, 255))
end

hook.Add("HUDPaint", "SCPF.HUD.Paint", function()
	if not enabled() then return end
	if not surface or not draw then return end

	ensureFont("SCPF.HUD.Name", 18, 600)
	ensureFont("SCPF.HUD.Small", 14, 500)
	ensureFont("SCPF.HUD.Alert", 16, 700)
	ensureFont("SCPF.HUD.Tiny", 12, 600)

	local ply = LocalPlayer and LocalPlayer()
	if not IsValid(ply) then return end

	local snapshot = HUD.GetSnapshot(ply)
	drawIdentity(ply, snapshot)
	drawAlert(snapshot)
	drawRadio()
	drawVoice(ply)
end)

hook.Add("SCPF.Chat.Radio", "SCPF.HUD.RadioRefresh", function()
	HUD.Invalidate()
end)

-- The bag is a blackout, not a tint: the subject cannot see who is in the room.
-- Drawn outside the HUD toggle because it is gameplay state, not decoration.
-- Other clients see the bag itself, not only the victim's blackout. The head
-- bone is the same one the HL2 ragdoll uses; a fallback above the origin keeps
-- the marker useful for a model without that bone.
hook.Add("PostPlayerDraw", "SCPF.Bag.Model", function(ply)
	if not IsValid(ply) or not ply.GetNWBool or not ply:GetNWBool("SCPF.Bagged", false) then return end
	if not (render and render.DrawSphere) then return end

	local position
	local bone = ply.LookupBone and ply:LookupBone("ValveBiped.Bip01_Head1")
	if bone then
		position = ply:GetBonePosition(bone)
	elseif ply.GetPos then
		position = ply:GetPos() + Vector(0, 0, 72)
	end
	if position then
		render.DrawSphere(position + Vector(0, 0, 3), 9, 14, 14, Color(8, 8, 10, 255))
	end
end)

hook.Add("HUDPaint", "SCPF.Bag.Overlay", function()
	if not surface or not draw then return end
	local ply = LocalPlayer and LocalPlayer()
	if not IsValid(ply) or not ply.GetNWBool then return end
	if not ply:GetNWBool("SCPF.Bagged", false) then return end

	ensureFont("SCPF.HUD.Bag", 28, 700)
	draw.RoundedBox(0, 0, 0, ScrW(), ScrH(), Color(0, 0, 0, 238))
	draw.SimpleText("RESTRAINT BAG", "SCPF.HUD.Bag", ScrW() * 0.5, ScrH() * 0.46,
		Color(210, 210, 210), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
	draw.SimpleText("You cannot see. Wait for the bag to be removed.", "SCPF.HUD.Small",
		ScrW() * 0.5, ScrH() * 0.46 + 34, Color(150, 150, 150), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end)

log.Debug("hud ready")
