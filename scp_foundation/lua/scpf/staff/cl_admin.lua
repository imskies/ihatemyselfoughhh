--[[----------------------------------------------------------------------------
    SCPF | staff.admin -- moderation panel
    ----------------------------------------------------------------------------
    A Derma panel for the actions `staff.moderation` owns. Every button sends
    one `scpf.admin.action` message; nothing is applied locally, and the server
    re-checks the permission, the target and the arguments before acting.

    Snapshots are pushed by the server after every change; the panel also asks
    once on open. It never receives private data it is not allowed to read: the
    server only sends to holders of `scpf.staff.reports`.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.AdminPanel then return end
if not CLIENT then return end

local AdminPanel = {}
SCPF.AdminPanel = AdminPanel

AdminPanel.Frame = nil
AdminPanel.Reports = {}
AdminPanel.Logs = {}
AdminPanel.ReplayData = nil
AdminPanel.ReplayIndex = 1
AdminPanel.ReplayCanvas = nil
AdminPanel.ReplayEvents = nil
AdminPanel.ReplaySteam = nil

local log = SCPF.Log.Child("staff.admin")

local function colour(r, g, b, a)
	if Color then return Color(r, g, b, a or 255) end
	return { r = r, g = g, b = b, a = a or 255 }
end

local function decode(text)
	if type(text) ~= "string" or text == "" then return {} end
	if type(util) ~= "table" or type(util.JSONToTable) ~= "function" then return {} end
	local ok, value = pcall(util.JSONToTable, text)
	if ok and type(value) == "table" then return value end
	return {}
end

local function requestSnapshots()
	if SCPF.Net and SCPF.Net.Send then
		SCPF.Net.Send("scpf.admin.request", nil, {})
	end
end

local function sendAction(payload)
	if not (SCPF.Net and SCPF.Net.Send) then return end
	local ok, err = SCPF.Net.Send("scpf.admin.action", nil, payload)
	if not ok then log.Warn("admin action refused: %s", tostring(err)) end
end

local function notify(text)
	if SCPF.Chat and SCPF.Chat.Notify then SCPF.Chat.Notify(text) end
end

--------------------------------------------------------------------------
-- Snapshot receivers
--------------------------------------------------------------------------

if SCPF.Net then
	SCPF.Net.Register("scpf.admin.reports", {
		direction = "s2c",
		fields = { payload = { type = "string", maxLen = 7000 } },
		onReceive = function(payload)
			local parsed = decode(payload.payload)
			AdminPanel.Reports = type(parsed.reports) == "table" and parsed.reports or {}
			if AdminPanel.Frame and IsValid(AdminPanel.Frame) then
				AdminPanel.RebuildReports()
			end
		end,
	})

	SCPF.Net.Register("scpf.admin.audit", {
		direction = "s2c",
		fields = { payload = { type = "string", maxLen = 7000 } },
		onReceive = function(payload)
			local parsed = decode(payload.payload)
			AdminPanel.Logs = type(parsed.lines) == "table" and parsed.lines or {}
			if AdminPanel.Frame and IsValid(AdminPanel.Frame) then
				AdminPanel.RebuildLogs()
			end
		end,
	})

	SCPF.Net.Register("scpf.replay.data", {
		direction = "s2c",
		fields = {
			steamid = { type = "string", maxLen = 24 },
			payload = { type = "string", maxLen = 8192 },
		},
		onReceive = function(payload)
			AdminPanel.ReplaySteam = payload.steamid
			AdminPanel.ReplayData = decode(payload.payload)
			AdminPanel.ReplayIndex = 1
			if AdminPanel.Frame and IsValid(AdminPanel.Frame) then
				AdminPanel.RebuildReplay()
			end
		end,
	})
end

--------------------------------------------------------------------------
-- Prompts
--------------------------------------------------------------------------

local function prompt(title, fields, onSubmit)
	if not (vgui and vgui.Create) then return end
	local frame = vgui.Create("DFrame")
	if not frame or not frame.SetSize then return end
	frame:SetSize(360, 120 + #fields * 30)
	frame:Center()
	frame:SetTitle(title)
	frame:MakePopup()

	local entries = {}
	local y = 30
	for i = 1, #fields do
		local field = fields[i]
		local label = vgui.Create("DLabel", frame)
		label:SetText(field.label)
		label:SetPos(12, y)
		label:SetSize(120, 20)

		local entry = vgui.Create("DTextEntry", frame)
		entry:SetPos(136, y)
		entry:SetSize(210, 22)
		entry:SetText(tostring(field.value or ""))
		entries[field.key] = entry
		y = y + 30
	end

	local submit = vgui.Create("DButton", frame)
	submit:SetPos(136, y + 6)
	submit:SetSize(100, 26)
	submit:SetText("Confirm")
	submit.DoClick = function()
		local values = {}
		for key, entry in pairs(entries) do
			values[key] = entry:GetValue()
		end
		local ok, reason = onSubmit(values)
		if ok ~= false then frame:Remove() end
		if type(reason) == "string" and reason ~= "" then notify(reason) end
	end

	local cancel = vgui.Create("DButton", frame)
	cancel:SetPos(246, y + 6)
	cancel:SetSize(100, 26)
	cancel:SetText("Cancel")
	cancel.DoClick = function() frame:Remove() end
end

--------------------------------------------------------------------------
-- Panel sections
--------------------------------------------------------------------------

local function playerRow(scroll, ply)
	local row = vgui.Create("DPanel", scroll)
	row:Dock(TOP)
	row:DockMargin(2, 2, 2, 2)
	row:SetTall(42)
	row.Paint = function(_, w, h)
		surface.SetDrawColor(24, 26, 32, 255)
		surface.DrawRect(0, 0, w, h)
	end

	local label = vgui.Create("DLabel", row)
	label:SetPos(10, 4)
	label:SetSize(320, 18)
	label:SetFont("DermaDefaultBold")
	label:SetText(ply:Nick() .. "  [" .. ply:SteamID64() .. "]")

	local sub = vgui.Create("DLabel", row)
	sub:SetPos(10, 22)
	sub:SetSize(320, 16)
	sub:SetText("Ping " .. tostring(ply.Ping and ply:Ping() or 0) ..
		"  |  " .. tostring(ply:GetNWString("SCPF.Role", "Unassigned")))
	sub:SetTextColor(colour(150, 155, 165))

	local buttons = {
		{ text = "Freeze", action = "freeze", x = 350 },
		{ text = "Jail", action = "jail", x = 412 },
		{ text = "Slay", action = "slay", x = 474 },
		{ text = "Kick", action = "kick", x = 536, prompt = "Reason", key = "reason" },
		{ text = "Ban", action = "ban", x = 598, prompt = "Minutes (0 = perm)", key = "minutes" },
		{ text = "Warn", action = "warn", x = 660, prompt = "Reason", key = "reason" },
		{ text = "Mute", action = "mute", x = 722 },
		{ text = "Strip", action = "strip", x = 784 },
	}

	for i = 1, #buttons do
		local spec = buttons[i]
		local button = vgui.Create("DButton", row)
		button:SetPos(spec.x, 10)
		button:SetSize(58, 24)
		button:SetText(spec.text)
		button.DoClick = function()
			if spec.action == "mute" then
				prompt("Mute " .. ply:Nick(), {
					{ label = "Minutes", key = "minutes", value = "5" },
					{ label = "Reason", key = "reason" },
				}, function(values)
					local minutes = tonumber(values.minutes)
					if not minutes or minutes % 1 ~= 0 or minutes < 1 then
						return false, "Minutes must be a whole number of at least 1."
					end
					sendAction({
						action = "mute",
						target = ply:SteamID64(),
						minutes = minutes,
						reason = tostring(values.reason or ""),
					})
				end)
			elseif spec.action == "strip" then
				sendAction({ action = "strip", target = ply:SteamID64() })
			elseif spec.action == "kick" or spec.action == "warn" then
				prompt(spec.text .. " " .. ply:Nick(), {
					{ label = spec.prompt, key = spec.key },
				}, function(values)
					sendAction({
						action = spec.action,
						target = ply:SteamID64(),
						reason = tostring(values.reason or ""),
					})
				end)
			elseif spec.action == "ban" then
				prompt("Ban " .. ply:Nick(), {
					{ label = "Minutes (0 = perm)", key = "minutes", value = "60" },
					{ label = "Reason", key = "reason" },
				}, function(values)
					local minutes = tonumber(values.minutes)
					if not minutes or minutes % 1 ~= 0 or minutes < 0 then
						return false, "Minutes must be a whole number (0 = permanent)."
					end
					sendAction({
						action = "ban",
						target = ply:SteamID64(),
						minutes = minutes,
						reason = tostring(values.reason or ""),
					})
				end)
			else
				sendAction({ action = spec.action, target = ply:SteamID64() })
			end
		end
	end
end

function AdminPanel.BuildPlayers(panel)
	panel:Clear()
	local scroll = vgui.Create("DScrollPanel", panel)
	scroll:Dock(FILL)
	local players = player.GetAll()
	table.sort(players, function(a, b) return a:Nick() < b:Nick() end)
	for i = 1, #players do playerRow(scroll, players[i]) end
	if #players == 0 then
		local empty = vgui.Create("DLabel", scroll)
		empty:Dock(TOP)
		empty:SetText("No players online.")
	end
end

function AdminPanel.RebuildReports()
	if not (AdminPanel.ReportsPanel and IsValid(AdminPanel.ReportsPanel)) then return end
	AdminPanel.ReportsPanel:Clear()
	local scroll = vgui.Create("DScrollPanel", AdminPanel.ReportsPanel)
	scroll:Dock(FILL)

	if #AdminPanel.Reports == 0 then
		local empty = vgui.Create("DLabel", scroll)
		empty:Dock(TOP)
		empty:SetText("No reports.")
		return
	end

	for i = #AdminPanel.Reports, 1, -1 do
		local report = AdminPanel.Reports[i]
		local row = vgui.Create("DPanel", scroll)
		row:Dock(TOP)
		row:DockMargin(2, 2, 2, 2)
		row:SetTall(52)
		row.Paint = function(_, w, h)
			surface.SetDrawColor(24, 26, 32, 255)
			surface.DrawRect(0, 0, w, h)
			local tint = report.status == "open" and colour(230, 200, 80) or colour(120, 160, 220)
			surface.SetDrawColor(tint.r, tint.g, tint.b, 255)
			surface.DrawRect(0, 0, 3, h)
		end

		local title = vgui.Create("DLabel", row)
		title:SetPos(10, 4)
		title:SetSize(470, 18)
		title:SetFont("DermaDefaultBold")
		title:SetText(("#%s [%s] %s"):format(tostring(report.id), tostring(report.status), tostring(report.name)))

		local body = vgui.Create("DLabel", row)
		body:SetPos(10, 24)
		body:SetSize(470, 18)
		body:SetText(tostring(report.reason or ""))
		body:SetTextColor(colour(150, 155, 165))

		local claim = vgui.Create("DButton", row)
		claim:SetPos(500, 12)
		claim:SetSize(70, 26)
		claim:SetText("Claim")
		claim:SetEnabled(report.status == "open")
		claim.DoClick = function()
			sendAction({ action = "claim", reportId = tonumber(report.id) or 0 })
		end

		local gotoButton = vgui.Create("DButton", row)
		gotoButton:SetPos(576, 12)
		gotoButton:SetSize(70, 26)
		gotoButton:SetText("Goto")
		gotoButton.DoClick = function()
			sendAction({ action = "goto", target = tostring(report.steamid64 or ""), reportId = tonumber(report.id) or 0 })
		end

		local close = vgui.Create("DButton", row)
		close:SetPos(652, 12)
		close:SetSize(70, 26)
		close:SetText("Close")
		close:SetEnabled(report.status ~= "closed")
		close.DoClick = function()
			prompt("Close report #" .. tostring(report.id), {
				{ label = "Outcome", key = "reason" },
			}, function(values)
				sendAction({
					action = "close",
					reportId = tonumber(report.id) or 0,
					reason = tostring(values.reason or ""),
				})
			end)
		end
	end
end

function AdminPanel.RebuildLogs()
	if not (AdminPanel.LogsBox and IsValid(AdminPanel.LogsBox)) then return end
	local query = tostring(AdminPanel.LogFilter or ""):lower()
	local lines = {}
	for i = 1, #AdminPanel.Logs do
		local line = tostring(AdminPanel.Logs[i] or "")
		if query == "" or line:lower():find(query, 1, true) then lines[#lines + 1] = line end
	end
	AdminPanel.LogsBox:SetText(table.concat(lines, "\n"))
	AdminPanel.LogsBox:GotoTextEnd()
end

--------------------------------------------------------------------------
-- Replay
--------------------------------------------------------------------------

local function stopReplayTimer()
	if timer and timer.Exists and timer.Exists("SCPF.Admin.Replay.Play") then
		timer.Remove("SCPF.Admin.Replay.Play")
	end
	AdminPanel.ReplayPlaying = false
end

--- @param panel DPanel
function AdminPanel.BuildReplay(panel)
	AdminPanel.ReplayPanel = panel
	AdminPanel.RebuildReplay()
end

function AdminPanel.RebuildReplay()
	local panel = AdminPanel.ReplayPanel
	if not (panel and IsValid(panel)) then return end
	stopReplayTimer()
	panel:Clear()

	local toolbar = vgui.Create("DPanel", panel)
	toolbar:Dock(TOP)
	toolbar:SetTall(34)
	toolbar:DockMargin(0, 0, 0, 6)
	toolbar.Paint = nil

	local combo = vgui.Create("DComboBox", toolbar)
	combo:Dock(LEFT)
	combo:SetWide(330)
	local players = player.GetAll()
	table.sort(players, function(a, b) return a:Nick() < b:Nick() end)
	for i = 1, #players do
		local target = players[i]
		local steam = target.SteamID64 and target:SteamID64() or ""
		if steam ~= "" then
			combo:AddChoice(target:Nick() .. "  [" .. steam .. "]", steam)
		end
	end

	local load = vgui.Create("DButton", toolbar)
	load:Dock(LEFT)
	load:SetWide(100)
	load:DockMargin(6, 0, 0, 0)
	load:SetText("Load replay")
	load.DoClick = function()
		local _, steam = combo:GetSelected()
		if steam and steam ~= "" and SCPF.Net and SCPF.Net.Send then
			SCPF.Net.Send("scpf.replay.request", nil, { steamid = steam })
		end
	end

	local data = AdminPanel.ReplayData
	local frames = data and data.frames or {}
	if #frames == 0 then
		local hint = vgui.Create("DLabel", panel)
		hint:Dock(TOP)
		hint:DockMargin(8, 12, 8, 8)
		hint:SetText("Select a player and press Load replay. The server keeps the last "
			.. tostring(SCPF.Replay and SCPF.Replay.MaxFrames or 60) .. " seconds.")
		hint:SetWrap(true)
		return
	end

	local title = vgui.Create("DLabel", panel)
	title:Dock(TOP)
	title:DockMargin(6, 2, 6, 2)
	title:SetFont("DermaDefaultBold")
	title:SetText(tostring(data.name or "Unknown") .. "  [" .. tostring(data.steamid or "") .. "]")

	local eventsPanel = vgui.Create("DScrollPanel", panel)
	eventsPanel:Dock(RIGHT)
	eventsPanel:SetWide(250)
	eventsPanel:DockMargin(8, 0, 0, 0)
	AdminPanel.ReplayEvents = eventsPanel

	local canvas = vgui.Create("DPanel", panel)
	canvas:Dock(FILL)
	canvas:DockMargin(0, 0, 0, 4)
	AdminPanel.ReplayCanvas = canvas

	local function nearestIndex(time)
		for i = 1, #frames do
			if tonumber(frames[i][1]) and tonumber(frames[i][1]) >= time then return i end
		end
		return #frames
	end

	canvas.Paint = function(_, w, h)
		surface.SetDrawColor(15, 17, 22, 255)
		surface.DrawRect(0, 0, w, h)

		local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
		for i = 1, #frames do
			local frame = frames[i]
			local x, y = tonumber(frame[2]) or 0, tonumber(frame[3]) or 0
			minX, maxX = math.min(minX, x), math.max(maxX, x)
			minY, maxY = math.min(minY, y), math.max(maxY, y)
		end
		local spanX, spanY = math.max(1, maxX - minX), math.max(1, maxY - minY)
		local pad = 18
		local function screen(frame)
			local x = pad + ((tonumber(frame[2]) or 0) - minX) / spanX * (w - pad * 2)
			local y = h - pad - ((tonumber(frame[3]) or 0) - minY) / spanY * (h - pad * 2)
			return x, y
		end

		surface.SetDrawColor(26, 30, 38, 255)
		for gx = 1, 5 do
			local x = w * gx / 6
			surface.DrawLine(x, 0, x, h)
		end
		for gy = 1, 4 do
			local y = h * gy / 5
			surface.DrawLine(0, y, w, y)
		end

		surface.SetDrawColor(90, 130, 190, 220)
		for i = 2, #frames do
			local ax, ay = screen(frames[i - 1])
			local bx, by = screen(frames[i])
			surface.DrawLine(ax, ay, bx, by)
		end

		local index = math.Clamp(AdminPanel.ReplayIndex or 1, 1, #frames)
		local dotX, dotY = screen(frames[index])
		surface.SetDrawColor(240, 200, 80, 255)
		surface.DrawRect(dotX - 4, dotY - 4, 8, 8)

		draw.SimpleText("LAST " .. tostring(#frames) .. "s", "DermaDefault", 8, 6,
			Color(160, 166, 178))
		draw.SimpleText("TOP-DOWN  X/Y", "DermaDefault", w - 110, h - 18,
			Color(120, 126, 138))
	end

	local slider = vgui.Create("DNumSlider", panel)
	slider:Dock(BOTTOM)
	slider:SetTall(30)
	slider:SetText("Frame")
	slider:SetMin(1)
	slider:SetMax(#frames)
	slider:SetDecimals(0)
	slider:SetValue(AdminPanel.ReplayIndex or 1)
	slider.OnValueChanged = function(_, value)
		AdminPanel.ReplayIndex = math.Clamp(math.floor(value or 1), 1, #frames)
	end

	local play = vgui.Create("DButton", panel)
	play:Dock(BOTTOM)
	play:SetTall(28)
	play:SetText("Play / pause")
	play.DoClick = function()
		if AdminPanel.ReplayPlaying then
			stopReplayTimer()
			return
		end
		AdminPanel.ReplayPlaying = true
		AdminPanel.ReplayIndex = 1
		timer.Create("SCPF.Admin.Replay.Play", 0.15, 0, function()
			if not (AdminPanel.Frame and IsValid(AdminPanel.Frame)) then stopReplayTimer() return end
			local current = (AdminPanel.ReplayIndex or 1) + 1
			if current > #frames then stopReplayTimer() return end
			AdminPanel.ReplayIndex = current
			if IsValid(slider) then slider:SetValue(current) end
		end)
	end

	if #(data.events or {}) == 0 then
		local none = vgui.Create("DLabel", eventsPanel)
		none:Dock(TOP)
		none:SetText("No events recorded.")
	else
		local base = tonumber(frames[1] and frames[1][1]) or 0
		for i = 1, #data.events do
			local event = data.events[i]
			local button = vgui.Create("DButton", eventsPanel)
			button:Dock(TOP)
			button:SetTall(30)
			button:DockMargin(0, 1, 0, 1)
			button:SetText(("%+.0fs  %s"):format((tonumber(event[1]) or base) - base, tostring(event[2] or "")))
			button:SetFont("DermaDefault")
			button.DoClick = function()
				AdminPanel.ReplayIndex = nearestIndex(tonumber(event[1]) or 0)
				if IsValid(slider) then slider:SetValue(AdminPanel.ReplayIndex) end
			end
		end
	end
end

--------------------------------------------------------------------------
-- Frame
--------------------------------------------------------------------------

function AdminPanel.Open(tab)
	if not (vgui and vgui.Create) then return end
	if AdminPanel.Frame and IsValid(AdminPanel.Frame) then
		AdminPanel.Frame:Remove()
		AdminPanel.Frame = nil
	end

	local frame = vgui.Create("DFrame")
	if not frame or not frame.SetSize then return end
	AdminPanel.Frame = frame
	frame:SetSize(860, 560)
	frame:Center()
	frame:SetTitle("SCP Foundation — Moderation")
	frame:MakePopup()
	frame.OnRemove = function() AdminPanel.Frame = nil end

	local sheet = vgui.Create("DPropertySheet", frame)
	sheet:Dock(FILL)
	sheet:DockMargin(6, 6, 6, 6)

	local players = vgui.Create("DPanel", sheet)
	local reports = vgui.Create("DPanel", sheet)
	local replay = vgui.Create("DPanel", sheet)
	local logs = vgui.Create("DPanel", sheet)
	for _, panel in ipairs({ players, reports, replay, logs }) do panel.Paint = nil end

	AdminPanel.BuildPlayers(players)
	AdminPanel.ReportsPanel = reports
	AdminPanel.RebuildReports()
	AdminPanel.BuildReplay(replay)

	local filter = vgui.Create("DTextEntry", logs)
	filter:Dock(TOP)
	filter:SetTall(24)
	filter:DockMargin(0, 0, 0, 4)
	filter:SetText("")
	filter.OnChange = function(self)
		AdminPanel.LogFilter = tostring(self:GetValue() or "")
		AdminPanel.RebuildLogs()
	end

	local box = vgui.Create("DTextEntry", logs)
	box:Dock(FILL)
	box:SetMultiline(true)
	box:SetEditable(false)
	AdminPanel.LogsBox = box
	AdminPanel.RebuildLogs()

	sheet:AddSheet("Players", players, "icon16/user.png")
	sheet:AddSheet("Reports", reports, "icon16/flag_red.png")
	sheet:AddSheet("Replay", replay, "icon16/film.png")
	sheet:AddSheet("Logs", logs, "icon16/text_list_bullets.png")

	if tab == "reports" then
		sheet:SetActiveTab(sheet.Items and sheet.Items[2] and sheet.Items[2].Tab)
	elseif tab == "replay" then
		sheet:SetActiveTab(sheet.Items and sheet.Items[3] and sheet.Items[3].Tab)
	end

	requestSnapshots()
	timer.Create("SCPF.Admin.Refresh", 4, 0, function()
		if AdminPanel.Frame and IsValid(AdminPanel.Frame) then requestSnapshots() end
	end)
end

function AdminPanel.Close()
	stopReplayTimer()
	if AdminPanel.Frame and IsValid(AdminPanel.Frame) then AdminPanel.Frame:Remove() end
	AdminPanel.Frame = nil
	if timer.Exists("SCPF.Admin.Refresh") then timer.Remove("SCPF.Admin.Refresh") end
end

local function canOpen()
	local ply = LocalPlayer()
	if not IsValid(ply) then return false end
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local permissions = { "scpf.staff.reports", "scpf.staff.mute", "scpf.staff.strip" }
	for i = 1, #permissions do
		local ok, allowed = pcall(SCPF.Permissions.Has, ply, permissions[i])
		if ok and allowed == true then return true end
	end
	return false
end

concommand.Add("scpf_admin", function()
	if not canOpen() then
		notify("You do not have permission to open the moderation panel.")
		return
	end
	AdminPanel.Open()
end)

concommand.Add("scpf_reports", function()
	if not canOpen() then return end
	AdminPanel.Open("reports")
end)

log.Debug("admin panel ready")
