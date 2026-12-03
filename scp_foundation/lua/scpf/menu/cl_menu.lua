--[[----------------------------------------------------------------------------
    SCPF | menu.client -- role and character menu
    ----------------------------------------------------------------------------
    A deliberately small derma panel instead of a UI framework dependency: the
    reference pulled in a full UI library for the F4 menu and then had two
    competing job menus. Here the menu only:

      * lists roles grouped by department with their limit/requirement text,
      * greys out roles the player cannot take,
      * asks the server to make the change.

    Every button is a REQUEST. `SCPF.Roles.CanJoin` on the client is advisory
    only; the server re-checks permission, limit, cooldown and character state
    before it touches the player. A compromised client can therefore only ask,
    never assert.

    Message ids are part of the framework contract:
      scpf.roles.change  { role = string }
      scpf.char.select   { slot = number }
      scpf.char.create   { slot = number, name = string }
      scpf.char.delete   { slot = number }
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Menu then return end

local Menu = {}
SCPF.Menu = Menu

Menu.Frame = nil
Menu.Characters = {}
Menu.MaxSlots = 3
Menu.ActiveSlot = nil

local log = SCPF.Log.Child("menu")

local function colour(r, g, b, a)
	if Color then return Color(r, g, b, a or 255) end
	return { r, g, b, a or 255 }
end

local function send(id, payload)
	if not (SCPF.Net and SCPF.Net.Send) then return false end
	local ok, err = pcall(SCPF.Net.Send, id, nil, payload)
	if not ok then
		log.Warn("could not send %s: %s", id, tostring(err))
		SCPF.Chat.Notify("That action is not available yet.")
		return false
	end
	return true
end

local function reply(text)
	if SCPF.Chat and SCPF.Chat.Notify then SCPF.Chat.Notify(text) end
end

--------------------------------------------------------------------------
-- Data pushed by other client modules
--------------------------------------------------------------------------

--- Called by `cl_character.lua` when the character list arrives.
--- @param characters table array of { id, slot, name, job }
--- @param activeSlot number|nil
function Menu.SetCharacters(characters, activeSlot)
	-- The server owns the slot limit; the menu renders however many it was told
	-- about, not the hard-coded default.
	if SCPF.Character and SCPF.Character.GetClientMaxSlots then
		local slots = tonumber(SCPF.Character.GetClientMaxSlots())
		if slots and slots >= 1 then Menu.MaxSlots = math.floor(slots) end
	end

	Menu.Characters = type(characters) == "table" and characters or {}
	Menu.ActiveSlot = activeSlot
	if Menu.Frame and IsValid(Menu.Frame) then Menu.Rebuild() end
end

--- Pulls the cached list out of the character client module. The menu never
--- requests or decodes the list itself; it renders what character.client holds.
--- @return boolean true when the frame was rebuilt from cached data
function Menu.RefreshFromCharacter()
	local character = SCPF.Character
	if not character or not character.GetClientCharacters then return false end

	local active = character.GetClientActive and character.GetClientActive()
	Menu.SetCharacters(character.GetClientCharacters() or {}, active and active.slot or nil)
	return true
end

hook.Add("SCPF.CharacterListUpdated", "SCPF.Menu.CharacterListUpdated", function(characters)
	local active = SCPF.Character and SCPF.Character.GetClientActive
		and SCPF.Character.GetClientActive()
	Menu.SetCharacters(characters or {}, active and active.slot or nil)
end)

hook.Add("SCPF.CharacterActiveUpdated", "SCPF.Menu.CharacterActive", function(active)
	Menu.RefreshFromCharacter()
	-- Selecting a character closes the terminal on the client while the server
	-- applies the role. Without this the player is left in the world with no hint
	-- that the next step is a chat command.
	if active and not (Menu.Frame and IsValid(Menu.Frame)) then
		reply("Character loaded. Type scpf_menu to reopen the terminal.")
	end
end)

-- Nothing else opens the menu, so without this a player who joins with no
-- character sits in spectator with no visible next step. Open once, when the
-- server's first character list arrives and no character is active.
local autoOpened = false
hook.Add("SCPF.CharacterListUpdated", "SCPF.Menu.AutoOpen", function()
	if autoOpened then return end
	local character = SCPF.Character
	local active = character and character.GetClientActive and character.GetClientActive()
	if active then return end
	autoOpened = true
	Menu.Open()
end)

--- @return table|nil
function Menu.FindCharacter(slot)
	for i = 1, #Menu.Characters do
		if tonumber(Menu.Characters[i].slot) == tonumber(slot) then
			return Menu.Characters[i]
		end
	end
	return nil
end

--------------------------------------------------------------------------
-- Panels
--------------------------------------------------------------------------

local function departmentName(role)
	if SCPF.Roles and SCPF.Roles.GetDepartment then
		local department = SCPF.Roles.GetDepartment(role.department)
		if department and department.name then return department.name end
	end
	return role.department or "Unassigned"
end

local function roleAvailability(ply, role)
	-- `CanJoin` is server-authoritative and therefore absent on the client. It is
	-- used when present (single-player/listen host) and otherwise we fall back to
	-- the shared, pure `CheckJoin` for the parts a client CAN know: staff-only
	-- and playtime. Limits and permissions are re-checked on the server anyway.
	if SCPF.Roles and SCPF.Roles.CanJoin then
		local ok, allowed, reason = pcall(SCPF.Roles.CanJoin, ply, role.id)
		if ok and allowed ~= nil then return allowed == true, tostring(reason or "") end
	end

	if SCPF.Roles and SCPF.Roles.CheckJoin then
		local can = SCPF.Permissions and SCPF.Permissions.Has
		local ok, allowed, reason = pcall(SCPF.Roles.CheckJoin, role, {
			count = 0,
			isStaff = can and can(ply, "scpf.staff.status") or false,
			-- Without this the client would grey out every whitelisted role for
			-- everyone, including the players who hold the grant. The server
			-- re-checks the same predicate, so this is display only.
			hasPermission = can and function(perm) return can(ply, perm) end or nil,
			playtime = ply.GetUTimeTotalTime and ply:GetUTimeTotalTime() or 0,
		})
		if ok then return allowed == true, tostring(reason or "") end
	end

	return true, ""
end

local function buildJobTab(panel, ply)
	local scroll = vgui.Create("DScrollPanel", panel)
	scroll:Dock(FILL)

	local currentDepartment = nil

	-- Read once: a role cannot be applied before a character owns it, and asking
	-- per role (17 times) was needless work on every menu build.
	local character = SCPF.Character
	local hasCharacter = not (character and character.GetClientActive) or character.GetClientActive() ~= nil

	local roles = {}
	if SCPF.Roles and SCPF.Roles.GetAll then
		roles = SCPF.Roles.GetAll() or {}
	end

	table.sort(roles, function(a, b)
		local da = tostring(a.department or "")
		local db = tostring(b.department or "")
		if da == db then return tostring(a.name) < tostring(b.name) end
		return da < db
	end)

	for i = 1, #roles do
		local role = roles[i]
		local dept = departmentName(role)

		if dept ~= currentDepartment then
			currentDepartment = dept
			local header = vgui.Create("DLabel", scroll)
			header:SetText(string.upper(dept))
			header:SetFont("DermaDefaultBold")
			header:SetTextColor(colour(120, 170, 240))
			header:Dock(TOP)
			header:DockMargin(4, 12, 4, 4)
			header:SetTall(20)
		end

		local allowed, reason
		if hasCharacter then
			allowed, reason = roleAvailability(ply, role)
		else
			-- Without this the auto-opened menu lets a new player click a role,
			-- closes itself, and the server has to refuse: the first-run dead end.
			allowed, reason = false, "Create or select a character first"
		end
		local limit = tonumber(role.limit) or 0

		local button = vgui.Create("DButton", scroll)
		button:Dock(TOP)
		button:DockMargin(4, 2, 4, 2)
		button:SetTall(46)
		button:SetText("")
		if not allowed then button:SetEnabled(false) end

		local name = vgui.Create("DLabel", button)
		name:SetText(role.name or role.id)
		name:SetFont("DermaDefaultBold")
		name:SetTextColor(allowed and colour(235, 235, 235) or colour(120, 120, 120))
		name:SetPos(10, 6)
		name:SetSize(320, 18)

		local detail = vgui.Create("DLabel", button)
		local detailText = (role.description or "")
		if limit > 0 then
			detailText = ("%s  |  slots: %d"):format(detailText, limit)
		end
		if not allowed and reason ~= "" then
			detailText = "Locked: " .. reason
		end
		detail:SetText(detailText)
		detail:SetTextColor(allowed and colour(150, 155, 165) or colour(150, 90, 90))
		detail:SetPos(10, 26)
		detail:SetSize(420, 16)

		button.DoClick = function()
			if not allowed then
				reply(reason ~= "" and reason or "You cannot take that role.")
				return
			end
			if send("scpf.roles.change", { role = role.id }) then
				reply("Requesting " .. (role.name or role.id) .. "...")
				Menu.Close()
			end
		end
	end
end

local function buildCharacterTab(panel, ply)
	local header = vgui.Create("DLabel", panel)
	header:SetText("Characters")
	header:SetFont("DermaDefaultBold")
	header:Dock(TOP)
	header:DockMargin(4, 8, 4, 6)
	header:SetTall(20)

	local scroll = vgui.Create("DScrollPanel", panel)
	scroll:Dock(FILL)

	for slot = 1, Menu.MaxSlots do
		local character = Menu.FindCharacter(slot)

		local row = vgui.Create("DPanel", scroll)
		row:Dock(TOP)
		row:DockMargin(4, 2, 4, 2)
		row:SetTall(48)
		row.Paint = function(_, w, h)
			surface.SetDrawColor(22, 24, 30, 255)
			surface.DrawRect(0, 0, w, h)
			if character and Menu.ActiveSlot == slot then
				surface.SetDrawColor(90, 200, 120, 255)
				surface.DrawRect(0, 0, 3, h)
			end
		end

		local label = vgui.Create("DLabel", row)
		label:SetPos(12, 6)
		label:SetSize(300, 18)
		label:SetFont("DermaDefaultBold")
		label:SetText(character and character.name or ("Empty slot " .. slot))
		label:SetTextColor(character and colour(235, 235, 235) or colour(130, 130, 130))

		local sub = vgui.Create("DLabel", row)
		sub:SetPos(12, 26)
		sub:SetSize(300, 16)
		sub:SetText(character and ("Role: " .. tostring(character.job or "unknown")) or "Create a character")
		sub:SetTextColor(colour(150, 155, 165))

		if character then
			local play = vgui.Create("DButton", row)
			play:SetPos(330, 9)
			play:SetSize(70, 28)
			play:SetText("Play")
			play.DoClick = function()
				if send("scpf.char.select", { slot = slot }) then
					Menu.Close()
				end
			end

				local remove = vgui.Create("DButton", row)
			remove:SetPos(406, 9)
			remove:SetSize(70, 28)
			remove:SetText("Delete")
			remove.DoClick = function()
				local confirm = vgui.Create("DButton", row)
				confirm:SetPos(482, 9)
				confirm:SetSize(90, 28)
			confirm:SetText("Confirm?")
				confirm.DoClick = function()
					-- The server identifies a character by its row id and then checks
					-- ownership against the session; the slot alone is not enough.
					if character.id then
						send("scpf.char.delete", { id = character.id })
					else
						reply("That character has no id yet; reopen the menu.")
					end
					confirm:Remove()
				end
			end
		end
	end

	local createRow = vgui.Create("DPanel", panel)
	createRow:Dock(BOTTOM)
	createRow:DockMargin(4, 6, 4, 8)
	createRow:SetTall(34)

	local entry = vgui.Create("DTextEntry", createRow)
	entry:Dock(LEFT)
	entry:DockMargin(0, 0, 6, 0)
	entry:SetWidth(420)
	entry:SetPlaceholderText("Character name (2-32 letters)")

	local button = vgui.Create("DButton", createRow)
	button:Dock(LEFT)
	button:SetWidth(100)
	button:SetText("Create")
	button.DoClick = function()
		local name = entry:GetValue()
		local emptySlot
		for slot = 1, Menu.MaxSlots do
			if not Menu.FindCharacter(slot) then emptySlot = slot break end
		end
		if not emptySlot then reply("All character slots are full.") return end
		if send("scpf.char.create", { slot = emptySlot, name = name }) then
			reply("Creating character...")
		end
	end
end

--------------------------------------------------------------------------
-- Frame
--------------------------------------------------------------------------

function Menu.Rebuild()
	if not Menu.Frame or not IsValid(Menu.Frame) then return end
	Menu.Frame.Content:Clear()

	local ply = LocalPlayer()
	if not IsValid(ply) then return end

	local tabs = vgui.Create("DPropertySheet", Menu.Frame.Content)
	tabs:Dock(FILL)

	local jobs = vgui.Create("DPanel", tabs)
	jobs.Paint = nil
	local characters = vgui.Create("DPanel", tabs)
	characters.Paint = nil

	buildJobTab(jobs, ply)
	buildCharacterTab(characters, ply)

	-- A player without a character can do nothing on the Roles tab, so show the
	-- Character tab first until they have one.
	local character = SCPF.Character
	local active = character and character.GetClientActive and character.GetClientActive()
	local sheets = {
		active and { "Roles", jobs, "icon16/group.png" } or { "Character", characters, "icon16/user.png" },
		active and { "Character", characters, "icon16/user.png" } or { "Roles", jobs, "icon16/group.png" },
	}
	for i = 1, #sheets do
		tabs:AddSheet(sheets[i][1], sheets[i][2], sheets[i][3])
	end
end

--- @param tab string|nil "roles" or "characters"
function Menu.Open(tab)
	if Menu.Frame and IsValid(Menu.Frame) then
		Menu.Frame:Remove()
		Menu.Frame = nil
	end

	if not vgui or not vgui.Create then return end

	local frame = vgui.Create("DFrame")
	-- A headless test realm can expose a stub `vgui` object with no panel methods;
	-- refuse rather than throwing out of whatever hook asked for the menu.
	if not frame or not frame.SetSize then return end
	Menu.Frame = frame
	frame:SetSize(760, 520)
	frame:Center()
	frame:SetTitle("SCP Foundation — Personnel Terminal")
	frame:MakePopup()
	frame.OnRemove = function() Menu.Frame = nil end

	local content = vgui.Create("DPanel", frame)
	content:Dock(FILL)
	content:DockMargin(6, 6, 6, 6)
	content.Paint = nil
	frame.Content = content

	-- RefreshFromCharacter calls SetCharacters, which rebuilds the frame. An
	-- explicit Rebuild here used to build the same 17 roles twice on every open;
	-- the list response then rebuilds once more with the real data. The fallback
	-- keeps the frame from opening blank if the character client is absent.
	if not Menu.RefreshFromCharacter() then Menu.Rebuild() end
	if SCPF.Character and SCPF.Character.RequestList then SCPF.Character.RequestList() end

	if tab == "characters" then
		-- The property sheet keeps its own tab state; this only documents intent.
		frame:SetTitle("SCP Foundation — Character Terminal")
	end

	if gui and gui.EnableScreenClicker then gui.EnableScreenClicker(true) end
end

function Menu.Close()
	if Menu.Frame and IsValid(Menu.Frame) then Menu.Frame:Remove() end
	Menu.Frame = nil
	if gui and gui.EnableScreenClicker then gui.EnableScreenClicker(false) end
end

function Menu.Toggle()
	if Menu.Frame and IsValid(Menu.Frame) then Menu.Close() else Menu.Open() end
end

concommand.Add("scpf_menu", function() Menu.Toggle() end)
concommand.Add("scpf_roles", function() Menu.Open("roles") end)

-- A grant can arrive while the menu is open (the server rebuilds the mirror).
-- Re-render so the newly allowed roles stop looking locked.
hook.Add("SCPF.Permissions.Changed", "SCPF.Menu.PermissionsChanged", function()
	if Menu.Frame and IsValid(Menu.Frame) then Menu.Rebuild() end
end)

hook.Add("OnScreenSizeChanged", "SCPF.Menu.Resize", function()
	if Menu.Frame and IsValid(Menu.Frame) then Menu.Frame:Center() end
end)

log.Debug("menu ready")
