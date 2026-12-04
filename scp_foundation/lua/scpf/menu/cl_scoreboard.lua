--[[----------------------------------------------------------------------------
    SCPF | menu.scoreboard -- Tab scoreboard
    ----------------------------------------------------------------------------
    Display only. It reads the player table and the NW strings the server already
    replicates for the HUD; it asks for no SteamID64, has no admin buttons and
    cannot change anything. Admin actions live in the moderation panel, where
    the server re-checks every request.

    The panel is rebuilt only while it is visible: showing Tab does the work,
    hiding it stops the refresh timer.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Scoreboard then return end
if not CLIENT then return end

local Scoreboard = {}
SCPF.Scoreboard = Scoreboard

Scoreboard.Frame = nil
Scoreboard.Refresh = 2

local log = SCPF.Log.Child("scoreboard")

local function colour(r, g, b, a)
	if Color then return Color(r, g, b, a or 255) end
	return { r = r, g = g, b = b, a = a or 255 }
end

local function departmentOf(ply)
	local department = ply.GetNWString and ply:GetNWString("SCPF.Department", "") or ""
	if department == "" then return "Unknown" end
	local info = SCPF.Departments and SCPF.Departments.Get and SCPF.Departments.Get(department)
	return info and info.name or department
end

local function roleOf(ply)
	local role = ply.GetNWString and ply:GetNWString("SCPF.Role", "") or ""
	if role == "" then return "Unassigned" end
	local info = SCPF.Roles and SCPF.Roles.Get and SCPF.Roles.Get(role)
	return info and info.name or role
end

local function staffTag(ply)
	if ply.IsSuperAdmin and ply:IsSuperAdmin() then return "SUPERADMIN" end
	if ply.IsAdmin and ply:IsAdmin() then return "ADMIN" end
	return nil
end

local function playtime(ply)
	local seconds = ply.GetUTimeTotalTime and ply:GetUTimeTotalTime() or 0
	seconds = tonumber(seconds) or 0
	if seconds < 3600 then return ("%dm"):format(math.floor(seconds / 60)) end
	return ("%.1fh"):format(seconds / 3600)
end

local function addHeader(scroll, text)
	local header = vgui.Create("DLabel", scroll)
	header:Dock(TOP)
	header:DockMargin(6, 10, 6, 2)
	header:SetTall(20)
	header:SetFont("DermaDefaultBold")
	header:SetTextColor(colour(120, 170, 240))
	header:SetText(string.upper(text))
end

local function addRow(scroll, ply)
	local row = vgui.Create("DPanel", scroll)
	row:Dock(TOP)
	row:DockMargin(4, 2, 4, 2)
	row:SetTall(30)
	row.Paint = function(_, w, h)
		surface.SetDrawColor(22, 24, 30, 235)
		surface.DrawRect(0, 0, w, h)
	end

	local name = vgui.Create("DLabel", row)
	name:SetPos(10, 6)
	name:SetSize(300, 18)
	name:SetFont("DermaDefaultBold")
	local tag = staffTag(ply)
	name:SetText(tag and ("[" .. tag .. "] " .. ply:Nick()) or ply:Nick())

	local role = vgui.Create("DLabel", row)
	role:SetPos(320, 6)
	role:SetSize(220, 18)
	role:SetText(roleOf(ply))
	role:SetTextColor(colour(170, 175, 185))

	local ping = vgui.Create("DLabel", row)
	ping:SetPos(548, 6)
	ping:SetSize(70, 18)
	ping:SetText(tostring(ply.Ping and ply:Ping() or 0) .. " ms")
	ping:SetTextColor(colour(150, 155, 165))

	local time = vgui.Create("DLabel", row)
	time:SetPos(626, 6)
	time:SetSize(90, 18)
	time:SetText(playtime(ply))
	time:SetTextColor(colour(150, 155, 165))
end

function Scoreboard.Rebuild()
	if not (Scoreboard.Frame and IsValid(Scoreboard.Frame)) then return end
	Scoreboard.Frame.Body:Clear()

	local heading = vgui.Create("DLabel", Scoreboard.Frame.Body)
	heading:Dock(TOP)
	heading:DockMargin(8, 4, 8, 2)
	heading:SetTall(26)
	heading:SetFont("DermaDefaultBold")
	heading:SetText(GetHostName and GetHostName() or "SCP Foundation")
	heading:SetTextColor(colour(220, 225, 235))

	local subheading = vgui.Create("DLabel", Scoreboard.Frame.Body)
	subheading:Dock(TOP)
	subheading:DockMargin(8, 0, 8, 6)
	subheading:SetTall(16)
	subheading:SetText("Grouped by department  |  use !report for rule breaks  |  staff are tagged")
	subheading:SetTextColor(colour(130, 138, 150))

	local scroll = vgui.Create("DScrollPanel", Scoreboard.Frame.Body)
	scroll:Dock(FILL)

	local players = player.GetAll()
	table.sort(players, function(a, b)
		local da, db = departmentOf(a), departmentOf(b)
		if da == db then return a:Nick() < b:Nick() end
		return da < db
	end)

	local department = nil
	for i = 1, #players do
		local ply = players[i]
		local current = departmentOf(ply)
		if current ~= department then
			department = current
			addHeader(scroll, current)
		end
		addRow(scroll, ply)
	end
	if #players == 0 then
		local empty = vgui.Create("DLabel", scroll)
		empty:Dock(TOP)
		empty:SetText("No players online.")
	end
end

function Scoreboard.Open()
	if not (vgui and vgui.Create) then return end
	if Scoreboard.Frame and IsValid(Scoreboard.Frame) then
		Scoreboard.Rebuild()
		Scoreboard.Frame:Show()
		return
	end

	local frame = vgui.Create("DFrame")
	if not frame or not frame.SetSize then return end
	Scoreboard.Frame = frame
	frame:SetSize(760, 560)
	frame:Center()
	frame:SetTitle("SCP Foundation — Personnel")
	frame:MakePopup()
	frame.OnRemove = function() Scoreboard.Frame = nil end

	local body = vgui.Create("DPanel", frame)
	body:Dock(FILL)
	body:DockMargin(6, 6, 6, 6)
	body.Paint = nil
	frame.Body = body

	Scoreboard.Rebuild()
	timer.Create("SCPF.Scoreboard.Refresh", Scoreboard.Refresh, 0, function()
		if Scoreboard.Frame and IsValid(Scoreboard.Frame) then Scoreboard.Rebuild() end
	end)
end

function Scoreboard.Close()
	if Scoreboard.Frame and IsValid(Scoreboard.Frame) then Scoreboard.Frame:Remove() end
	Scoreboard.Frame = nil
	if timer.Exists("SCPF.Scoreboard.Refresh") then timer.Remove("SCPF.Scoreboard.Refresh") end
end

hook.Add("ScoreboardShow", "SCPF.Scoreboard.Show", function()
	Scoreboard.Open()
	return true
end)

hook.Add("ScoreboardHide", "SCPF.Scoreboard.Hide", function()
	Scoreboard.Close()
	return true
end)

concommand.Add("scpf_scoreboard", function()
	if Scoreboard.Frame and IsValid(Scoreboard.Frame) then Scoreboard.Close() else Scoreboard.Open() end
end)

log.Debug("scoreboard ready")
