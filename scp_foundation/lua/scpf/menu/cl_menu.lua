--[[----------------------------------------------------------------------------
    SCPF | menu.client -- F4 personnel terminal
    ----------------------------------------------------------------------------
    One terminal, three surfaces:

      * JOBS    -- a card grid of every role, grouped by department, with a
                   detail pane; the card is a request, never an authority,
      * CHARACTERS -- slot cards plus the advanced creator (name, model, skin
                   and a short description), and the active character selector,
      * JOB CREATOR -- staff only; edits custom jobs through `roles.jobs`.

    The menu is display code. Every button sends the same request the server
    already validates (`scpf.roles.change`, `scpf.char.*`, `scpf.jobs.*`); a
    modified client can only ask for something it would be refused anyway.

    No external UI library: Derma only, stock fonts only, so the addon keeps its
    "no content pack" promise. F4 is rebound through PlayerButtonDown because
    GMod does not bind it by default; `scpf.menu.f4_enabled` turns it off.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Menu then return end

_G.SCPF = _G.SCPF or {}

local Menu = {}
SCPF.Menu = Menu

Menu.Frame = nil
Menu.Shell = nil
Menu.SelectorMode = false
Menu.Characters = {}
Menu.MaxSlots = 3
Menu.ActiveSlot = nil
Menu.SelectedRole = nil
Menu.Search = ""
Menu.Tab = "jobs"

local log = SCPF.Log.Child("menu")

local C = {
	bg = Color(12, 14, 18, 245),
	panel = Color(20, 23, 29, 255),
	card = Color(26, 30, 38, 255),
	cardHover = Color(34, 40, 50, 255),
	line = Color(48, 54, 66, 255),
	text = Color(232, 235, 240, 255),
	muted = Color(146, 153, 166, 255),
	accent = Color(96, 178, 255, 255),
	good = Color(96, 205, 132, 255),
	warn = Color(228, 184, 88, 255),
	bad = Color(220, 96, 96, 255),
	scp = Color(196, 108, 220, 255),
}

local function isPanel(panel)
	return panel ~= nil and IsValid(panel) ~= false
end

local function reply(text)
	if SCPF.Chat and SCPF.Chat.Notify then SCPF.Chat.Notify(text) end
end

local function hasPermission(permission)
	local ply = LocalPlayer()
	if not IsValid(ply) then return false end
	if not (SCPF.Permissions and SCPF.Permissions.Has) then return false end
	local ok, allowed = pcall(SCPF.Permissions.Has, ply, permission)
	return ok and allowed == true
end

local function departmentOf(role)
	if SCPF.Departments and SCPF.Departments.Get then
		local department = SCPF.Departments.Get(role.department)
		if department then return department end
	end
	return nil
end

local function departmentName(role)
	local department = departmentOf(role)
	return department and department.name or tostring(role.department or "Unassigned")
end

local function rankName(role)
	local department = departmentOf(role)
	if department and department.ranks and department.ranks[role.rank] then
		local entry = department.ranks[role.rank]
		return type(entry) == "table" and tostring(entry.name or role.rank) or tostring(entry)
	end
	return tostring(role.rank or "")
end

local function roleColour(role)
	local colour = role and role.colour or { 150, 150, 150 }
	return Color(colour[1] or 150, colour[2] or 150, colour[3] or 150, 255)
end

local function label(parent, text, font, colour)
	local panel = vgui.Create("DLabel", parent)
	panel:SetText(tostring(text or ""))
	if font then panel:SetFont(font) end
	if colour then panel:SetTextColor(colour) end
	return panel
end

local function paintButton(button, accent)
	local base = C.card
	button.Paint = function(self, w, h)
		local hovered = self:IsHovered()
		surface.SetDrawColor(hovered and C.cardHover or base)
		surface.DrawRect(0, 0, w, h)
		surface.SetDrawColor(accent or C.line)
		surface.DrawOutlinedRect(0, 0, w, h, 1)
	end
	button:SetTextColor(C.text)
	button:SetFont("DermaDefaultBold")
	return button
end

local function textButton(parent, text, width, onClick, accent)
	local button = vgui.Create("DButton", parent)
	button:SetText(text)
	button:SetTall(30)
	if width then button:SetWide(width) end
	paintButton(button, accent or C.line)
	button.DoClick = onClick
	return button
end

local function clear(panel)
	if not isPanel(panel) then return end
	panel:Clear()
end

--------------------------------------------------------------------------
-- Data pushed by other client modules
--------------------------------------------------------------------------

--- Called by `cl_character.lua` when the character list arrives.
--- @param characters table array of { id, slot, name, job, model, skin, description }
--- @param activeSlot number|nil
function Menu.SetCharacters(characters, activeSlot)
	if SCPF.Character and SCPF.Character.GetClientMaxSlots then
		local slots = tonumber(SCPF.Character.GetClientMaxSlots())
		if slots and slots >= 1 then Menu.MaxSlots = math.floor(slots) end
	end
	Menu.Characters = type(characters) == "table" and characters or {}
	Menu.ActiveSlot = activeSlot
	if isPanel(Menu.Frame) then Menu.Rebuild() end
end

--- Pulls the cached list out of the character client module.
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
	if active and not isPanel(Menu.Frame) then
		reply("Character loaded. Press F4 to reopen the terminal.")
	end
end)

hook.Add("SCPF.JobsUpdated", "SCPF.Menu.JobsUpdated", function()
	if isPanel(Menu.Frame) then Menu.Rebuild() end
end)

local autoOpened = false
hook.Add("SCPF.CharacterListUpdated", "SCPF.Menu.AutoOpen", function()
	if autoOpened then return end
	local character = SCPF.Character
	local active = character and character.GetClientActive and character.GetClientActive()
	if active then return end
	autoOpened = true
	Menu.Open("characters")
end)

--- @param slot number
--- @return table|nil
function Menu.FindCharacter(slot)
	for i = 1, #Menu.Characters do
		if tonumber(Menu.Characters[i].slot) == tonumber(slot) then
			return Menu.Characters[i]
		end
	end
	return nil
end

local function activeCharacter()
	local character = SCPF.Character
	if character and character.GetClientActive then return character.GetClientActive() end
	return nil
end

local function roleById(id)
	if SCPF.Roles and SCPF.Roles.Get then return SCPF.Roles.Get(id) end
	return nil
end

--------------------------------------------------------------------------
-- Character creator / appearance editor
--------------------------------------------------------------------------

--- @param slot number|nil nil when editing the active character
--- @param existing table|nil
function Menu.OpenCreator(slot, existing)
	if not isPanel(Menu.Frame) then return end
	if isPanel(Menu.Modal) then Menu.Modal:Remove() end

	local editing = existing ~= nil
	local appearance = {
		model = existing and existing.model or "",
		skin = existing and existing.skin or 0,
		description = existing and existing.description or "",
		bodygroups = existing and existing.bodygroups or {},
		height = existing and existing.height or 1,
	}

	local frame = vgui.Create("DFrame", Menu.Frame)
	frame:SetSize(560, 620)
	frame:Center()
	frame:SetTitle(editing and "Edit appearance" or "Create character")
	frame:MakePopup()
	frame:SetSizable(false)
	Menu.Modal = frame
	frame.OnRemove = function() if Menu.Modal == frame then Menu.Modal = nil end end

	local body = vgui.Create("DPanel", frame)
	body:Dock(FILL)
	body:DockMargin(10, 10, 10, 10)
	body.Paint = nil

	local function field(parent, title, value, tall)
		local row = vgui.Create("DPanel", parent)
		row:Dock(TOP)
		row:DockMargin(0, 4, 0, 4)
		row:SetTall(tall or 26)
		row.Paint = nil
		local titleLabel = label(row, title, "DermaDefaultBold", C.muted)
		titleLabel:Dock(TOP)
		titleLabel:SetTall(16)
		local entry = vgui.Create("DTextEntry", row)
		entry:Dock(FILL)
		entry:SetValue(tostring(value or ""))
		return entry, row
	end

	local nameEntry
	if not editing then
		nameEntry = field(body, "Name (2-32 letters)", "")
	end

	-- Model selector.
	local modelRow = vgui.Create("DPanel", body)
	modelRow:Dock(TOP)
	modelRow:DockMargin(0, 4, 0, 4)
	modelRow:SetTall(46)
	modelRow.Paint = nil
	local modelLabel = label(modelRow, "Model", "DermaDefaultBold", C.muted)
	modelLabel:Dock(TOP)
	modelLabel:SetTall(16)
	local modelCombo = vgui.Create("DComboBox", modelRow)
	modelCombo:Dock(FILL)
	local selectedModel = appearance.model
	local modelList = SCPF.Character and SCPF.Character.Models or {}
	for i = 1, #modelList do
		local option = modelList[i]
		modelCombo:AddChoice(option.label, option.id, option.id == selectedModel)
	end
	if selectedModel == "" and #modelList > 0 then
		-- Keep "Department uniform" (the empty id) selected for a new or
		-- default-appearance character. ChooseOptionID does not fire OnSelect
		-- while the callback is still unassigned, so selectedModel must stay
		-- empty rather than being replaced with the first visible option.
		modelCombo:ChooseOptionID(1)
	end

	-- Skin.
	local skinRow = vgui.Create("DPanel", body)
	skinRow:Dock(TOP)
	skinRow:DockMargin(0, 4, 0, 4)
	skinRow:SetTall(46)
	skinRow.Paint = nil
	local skinLabel = label(skinRow, "Skin", "DermaDefaultBold", C.muted)
	skinLabel:Dock(TOP)
	skinLabel:SetTall(16)
	local skinSlider = vgui.Create("DNumSlider", skinRow)
	skinSlider:Dock(FILL)
	skinSlider:SetMin(0)
	skinSlider:SetMax(SCPF.Character and SCPF.Character.MaxSkin or 32)
	skinSlider:SetDecimals(0)
	skinSlider:SetValue(tonumber(appearance.skin) or 0)

	local bodygroupsEntry = field(body, "Bodygroups (group:value, comma separated)",
		SCPF.Character and SCPF.Character.FormatBodygroups
			and SCPF.Character.FormatBodygroups(appearance.bodygroups) or "")

	local heightRow = vgui.Create("DPanel", body)
	heightRow:Dock(TOP)
	heightRow:DockMargin(0, 4, 0, 4)
	heightRow:SetTall(46)
	heightRow.Paint = nil
	label(heightRow, "Height (0.90 - 1.10, cosmetic scale)", "DermaDefaultBold", C.muted):Dock(TOP)
	local heightSlider = vgui.Create("DNumSlider", heightRow)
	heightSlider:Dock(FILL)
	heightSlider:SetMin(SCPF.Character and SCPF.Character.MinHeight or 0.9)
	heightSlider:SetMax(SCPF.Character and SCPF.Character.MaxHeight or 1.1)
	heightSlider:SetDecimals(2)
	heightSlider:SetValue(tonumber(appearance.height) or 1)

	local descriptionEntry
	descriptionEntry = field(body, "Description (optional, max 240)", appearance.description, 90)
	descriptionEntry:SetMultiline(true)

	-- Preview. A missing model is not fatal; the panel simply shows an error.
	local preview = vgui.Create("DModelPanel", body)
	preview:Dock(TOP)
	preview:DockMargin(0, 6, 0, 6)
	preview:SetTall(210)

	local function currentRoleModel()
		local active = activeCharacter()
		local role = active and roleById(active.job) or nil
		if role and role.model then return role.model end
		local ply = LocalPlayer()
		return IsValid(ply) and ply:GetModel() or "models/player/police.mdl"
	end

	local function refreshPreview()
		local model = selectedModel ~= "" and selectedModel or currentRoleModel()
		if preview.SetModel then pcall(preview.SetModel, preview, model) end
		if preview.SetCamPos then
			pcall(preview.SetCamPos, preview, Vector(40, 0, 62))
			pcall(preview.SetLookAt, preview, Vector(0, 0, 62))
		end

		-- Skin, bodygroups and height live on the preview entity; SetModel above
		-- replaces it, so re-apply them after every model change.
		local entity = preview.GetEntity and preview:GetEntity() or nil
		if IsValid(entity) then
			if entity.SetSkin then pcall(entity.SetSkin, entity, math.floor(skinSlider:GetValue() or 0)) end
			if entity.SetBodygroup then
				for group = 0, (SCPF.Character and SCPF.Character.MaxBodygroups or 16) - 1 do
					pcall(entity.SetBodygroup, entity, group, 0)
				end
				if SCPF.Character and SCPF.Character.ParseBodygroups then
					for group, value in pairs(SCPF.Character.ParseBodygroups(bodygroupsEntry:GetValue())) do
						pcall(entity.SetBodygroup, entity, tonumber(group) or 0, value)
					end
				end
			end
			if entity.SetModelScale then
				pcall(entity.SetModelScale, entity, heightSlider:GetValue() or 1, 0)
			end
		end
	end
	refreshPreview()

	skinSlider.OnValueChanged = function() refreshPreview() end
	heightSlider.OnValueChanged = function() refreshPreview() end
	bodygroupsEntry.OnChange = function() refreshPreview() end

	-- GMod's DComboBox signature is OnSelect(panel, index, value, data): the
	-- visible text is `value`, the stored model id is `data`. Using `value` here
	-- sent the label to the server, which correctly rejected it.
	modelCombo.OnSelect = function(_, _, _, data)
		selectedModel = tostring(data or "")
		refreshPreview()
	end

	local buttonRow = vgui.Create("DPanel", body)
	buttonRow:Dock(BOTTOM)
	buttonRow:SetTall(34)
	buttonRow.Paint = nil

	local cancel = textButton(buttonRow, "Cancel", 90, function() frame:Remove() end)
	cancel:Dock(RIGHT)
	cancel:DockMargin(6, 0, 0, 0)

	local submit = textButton(buttonRow, editing and "Save appearance" or "Create", 150, function()
		local chosen = {
			model = selectedModel or "",
			skin = math.floor(skinSlider:GetValue() or 0),
			description = descriptionEntry:GetValue() or "",
			bodygroups = SCPF.Character and SCPF.Character.ParseBodygroups
				and SCPF.Character.ParseBodygroups(bodygroupsEntry:GetValue()) or {},
			height = heightSlider:GetValue() or 1,
		}
		local character = SCPF.Character
		if not character then return end
		if editing then
			character.SetAppearance(slot, chosen)
			reply("Saving appearance...")
			frame:Remove()
			return
		end
		local name = nameEntry and nameEntry:GetValue() or ""
		local ok, _, err = character.ValidateName(name)
		if not ok then
			reply(tostring(err or "That name is not allowed."))
			return
		end
		if not slot then
			for candidate = 1, Menu.MaxSlots do
				if not Menu.FindCharacter(candidate) then slot = candidate break end
			end
		end
		if not slot then
			reply("All character slots are full.")
			return
		end
		character.Create(slot, name, chosen)
		reply("Creating character...")
		frame:Remove()
	end, C.accent)
	submit:Dock(RIGHT)
	submit:SetWide(150)

	-- Make the name entry the first thing typed into.
	if nameEntry then nameEntry:RequestFocus() end
end

--------------------------------------------------------------------------
-- Job creator (staff)
--------------------------------------------------------------------------

--- @param existing table|nil raw custom definition when editing
function Menu.OpenJobEditor(existing)
	if not isPanel(Menu.Frame) then return end
	if not hasPermission("scpf.staff.jobs") then
		reply("You do not have permission to edit jobs.")
		return
	end
	if isPanel(Menu.Modal) then Menu.Modal:Remove() end

	local frame = vgui.Create("DFrame", Menu.Frame)
	frame:SetSize(680, 700)
	frame:Center()
	frame:SetTitle(existing and "Edit custom job" or "Create custom job")
	frame:MakePopup()
	frame:SetSizable(false)
	Menu.Modal = frame
	frame.OnRemove = function() if Menu.Modal == frame then Menu.Modal = nil end end

	local scroll = vgui.Create("DScrollPanel", frame)
	scroll:Dock(FILL)
	scroll:DockMargin(10, 10, 10, 54)

	local function row(title, value, tall)
		local holder = vgui.Create("DPanel", scroll)
		holder:Dock(TOP)
		holder:DockMargin(0, 3, 0, 3)
		holder:SetTall(tall or 42)
		holder.Paint = nil
		local titleLabel = label(holder, title, "DermaDefaultBold", C.muted)
		titleLabel:Dock(TOP)
		titleLabel:SetTall(16)
		local entry = vgui.Create("DTextEntry", holder)
		entry:Dock(FILL)
		entry:SetValue(tostring(value or ""))
		if tall then entry:SetMultiline(true) end
		return entry
	end

	local def = existing or {}
	local colour = def.colour or { 200, 200, 200 }

	local nameEntry = row("Name", def.name or "")
	local deptRow = vgui.Create("DPanel", scroll)
	deptRow:Dock(TOP)
	deptRow:DockMargin(0, 3, 0, 3)
	deptRow:SetTall(42)
	deptRow.Paint = nil
	label(deptRow, "Department", "DermaDefaultBold", C.muted):Dock(TOP)
	local deptCombo = vgui.Create("DComboBox", deptRow)
	deptCombo:Dock(FILL)
	local departments = SCPF.Departments and SCPF.Departments.GetAll and SCPF.Departments.GetAll() or {}
	for i = 1, #departments do
		deptCombo:AddChoice(departments[i].name, departments[i].id, departments[i].id == def.department)
	end

	local rankEntry = row("Rank (within the department)", def.rank or 1)
	local modelEntry = row("Model path (.mdl)", def.model or "models/player/police.mdl")
	local descriptionEntry = row("Description", def.description or "", 60)

	local numbers = vgui.Create("DPanel", scroll)
	numbers:Dock(TOP)
	numbers:DockMargin(0, 3, 0, 3)
	numbers:SetTall(42)
	numbers.Paint = nil
	local numberFields = {}
	local numberDefs = {
		{ key = "health", label = "Health", value = def.health or 100, width = 80 },
		{ key = "armor", label = "Armor", value = def.armor or 0, width = 80 },
		{ key = "walkSpeed", label = "Walk", value = def.walkSpeed or 240, width = 80 },
		{ key = "runSpeed", label = "Run", value = def.runSpeed or 400, width = 80 },
		{ key = "limit", label = "Limit", value = def.limit or 0, width = 70 },
		{ key = "salary", label = "Salary", value = def.salary or 0, width = 80 },
	}
	for i = 1, #numberDefs do
		local spec = numberDefs[i]
		local holder = vgui.Create("DPanel", numbers)
		holder:Dock(LEFT)
		holder:SetWide(spec.width)
		holder:DockMargin(0, 0, 6, 0)
		holder.Paint = nil
		label(holder, spec.label, "DermaDefaultBold", C.muted):Dock(TOP)
		local entry = vgui.Create("DTextEntry", holder)
		entry:Dock(FILL)
		entry:SetValue(tostring(spec.value))
		numberFields[spec.key] = entry
	end

	local colourRow = vgui.Create("DPanel", scroll)
	colourRow:Dock(TOP)
	colourRow:DockMargin(0, 3, 0, 3)
	colourRow:SetTall(42)
	colourRow.Paint = nil
	local colourFields = {}
	local colourDefs = { { "R", 1 }, { "G", 2 }, { "B", 3 } }
	for i = 1, 3 do
		local holder = vgui.Create("DPanel", colourRow)
		holder:Dock(LEFT)
		holder:SetWide(70)
		holder:DockMargin(0, 0, 6, 0)
		holder.Paint = nil
		label(holder, colourDefs[i][1], "DermaDefaultBold", C.muted):Dock(TOP)
		local entry = vgui.Create("DTextEntry", holder)
		entry:Dock(FILL)
		entry:SetValue(tostring(colour[colourDefs[i][2]] or 200))
		colourFields[i] = entry
	end

	local loadoutEntry = row("Loadout (comma separated weapon classes)", table.concat(def.loadout or {}, ","), 42)
	local permissionsEntry = row("Permissions (comma separated)", table.concat(def.permissions or {}, ","), 42)
	local accessEntry = row("Access groups (comma separated)", table.concat(def.access or {}, ","), 42)

	local whitelistRow = vgui.Create("DCheckBoxLabel", scroll)
	whitelistRow:Dock(TOP)
	whitelistRow:DockMargin(0, 8, 0, 4)
	whitelistRow:SetText("Whitelisted (requires an explicit grant)")
	whitelistRow:SetValue(def.whitelisted == true)

	local buttons = vgui.Create("DPanel", frame)
	buttons:Dock(BOTTOM)
	buttons:SetTall(44)
	buttons:DockMargin(10, 0, 10, 8)
	buttons.Paint = nil

	local cancel = textButton(buttons, "Cancel", 90, function() frame:Remove() end)
	cancel:Dock(RIGHT)
	cancel:DockMargin(6, 6, 0, 6)

	local save = textButton(buttons, "Save job", 120, function()
		local departmentId = def.department or ""
		local _, selectedDepartment = deptCombo:GetSelected()
		if selectedDepartment then departmentId = selectedDepartment end
		local raw = {
			id = def.id or "",
			name = nameEntry:GetValue(),
			department = departmentId,
			rank = tonumber(rankEntry:GetValue()) or 1,
			colour = {
				tonumber(colourFields[1]:GetValue()) or 200,
				tonumber(colourFields[2]:GetValue()) or 200,
				tonumber(colourFields[3]:GetValue()) or 200,
			},
			model = modelEntry:GetValue(),
			health = tonumber(numberFields.health:GetValue()) or 100,
			armor = tonumber(numberFields.armor:GetValue()) or 0,
			walkSpeed = tonumber(numberFields.walkSpeed:GetValue()) or 240,
			runSpeed = tonumber(numberFields.runSpeed:GetValue()) or 400,
			limit = tonumber(numberFields.limit:GetValue()) or 0,
			salary = tonumber(numberFields.salary:GetValue()) or 0,
			description = descriptionEntry:GetValue(),
			loadout = loadoutEntry:GetValue(),
			permissions = permissionsEntry:GetValue(),
			access = accessEntry:GetValue(),
			whitelisted = whitelistRow:GetChecked() == true,
		}
		if SCPF.Roles and SCPF.Roles.SaveJob then
			SCPF.Roles.SaveJob(raw)
			reply("Saving job...")
			frame:Remove()
		end
	end, C.accent)
	save:Dock(RIGHT)
	save:DockMargin(6, 6, 0, 6)

	if existing and existing.id then
		local remove = textButton(buttons, "Delete", 90, function()
			local confirm = vgui.Create("DButton", buttons)
			confirm:SetText("Confirm?")
			confirm:SetWide(100)
			confirm:Dock(RIGHT)
			confirm:DockMargin(6, 6, 0, 6)
			paintButton(confirm, C.bad)
			confirm.DoClick = function()
				SCPF.Roles.DeleteJob(existing.id)
				reply("Deleting job...")
				frame:Remove()
			end
		end, C.bad)
		remove:Dock(LEFT)
		remove:DockMargin(0, 6, 0, 6)
	end
end

--------------------------------------------------------------------------
-- Jobs tab
--------------------------------------------------------------------------

local function roleAllowed(role)
	local ply = LocalPlayer()
	if not IsValid(ply) then return false, "" end
	local active = activeCharacter()
	if not active then return false, "Create or select a character first" end

	if SCPF.Roles and SCPF.Roles.CanJoin then
		local ok, allowed, reason = pcall(SCPF.Roles.CanJoin, ply, role.id)
		if ok and allowed ~= nil then return allowed == true, tostring(reason or "") end
	end

	if SCPF.Roles and SCPF.Roles.CheckJoin then
		local can = SCPF.Permissions and SCPF.Permissions.Has
		local ok, allowed, reason = pcall(SCPF.Roles.CheckJoin, role, {
			count = 0,
			isStaff = can and can(ply, "scpf.staff.status") or false,
			hasPermission = can and function(perm) return can(ply, perm) end or nil,
			playtime = ply.GetUTimeTotalTime and ply:GetUTimeTotalTime() or 0,
		})
		if ok then return allowed == true, tostring(reason or "") end
	end
	return true, ""
end

local function buildDetail(parent, role)
	clear(parent)
	if not role then
		local hint = label(parent, "Select a job card to inspect it.", "DermaDefault", C.muted)
		hint:Dock(TOP)
		hint:DockMargin(8, 12, 8, 8)
		hint:SetWrap(true)
		return
	end

	local heading = label(parent, string.upper(role.name or role.id), "DermaDefaultBold", roleColour(role))
	heading:Dock(TOP)
	heading:DockMargin(8, 8, 8, 0)
	heading:SetTall(20)

	local sub = label(parent, departmentName(role) .. "  //  " .. rankName(role),
		"DermaDefault", C.muted)
	sub:Dock(TOP)
	sub:DockMargin(8, 0, 8, 6)
	sub:SetTall(16)

	local preview = vgui.Create("DModelPanel", parent)
	preview:Dock(TOP)
	preview:DockMargin(8, 2, 8, 6)
	preview:SetTall(190)
	if role.model and preview.SetModel then pcall(preview.SetModel, preview, role.model) end
	if preview.SetCamPos then
		pcall(preview.SetCamPos, preview, Vector(40, 0, 62))
		pcall(preview.SetLookAt, preview, Vector(0, 0, 62))
	end

	local description = label(parent, role.description ~= "" and role.description
		or "No description supplied.", "DermaDefault", C.text)
	description:Dock(TOP)
	description:DockMargin(8, 2, 8, 4)
	description:SetWrap(true)
	description:SetAutoStretchVertical(true)

	local limit = tonumber(role.limit) or 0
	local detailText = ("Access: %s\nSalary: %d\nLimit: %s")
		:format(table.concat(role.access or {}, ", "):gsub("^$", "department only"),
			tonumber(role.salary) or 0,
			limit > 0 and tostring(limit) or "unlimited")
	local stats = label(parent, detailText, "DermaDefault", C.muted)
	stats:Dock(TOP)
	stats:DockMargin(8, 4, 8, 6)
	stats:SetWrap(true)
	stats:SetAutoStretchVertical(true)

	local currentRoleId = SCPF.Roles and SCPF.Roles.GetClientRoleId
		and SCPF.Roles.GetClientRoleId() or nil
	local isCurrent = currentRoleId == role.id

	local allowed, reason = roleAllowed(role)
	local take = textButton(parent, "TAKE JOB", nil, function()
		if not allowed then reply(reason ~= "" and reason or "You cannot take that job.") return end
		if SCPF.Roles and SCPF.Roles.RequestChange then
			SCPF.Roles.RequestChange(role.id)
			reply("Requesting " .. (role.name or role.id) .. "...")
			Menu.Close()
		end
	end, allowed and C.good or C.line)
	take:Dock(BOTTOM)
	take:DockMargin(8, 4, 8, 8)
	take:SetTall(34)
	if isCurrent then
		take:SetText("CURRENT JOB")
		take:SetEnabled(false)
	elseif not allowed and reason ~= "" then
		take:SetText("LOCKED")
		take:SetEnabled(false)
	end

	local custom = role.id:match("^custom_") ~= nil
	if custom and hasPermission("scpf.staff.jobs") then
		local edit = textButton(parent, "EDIT JOB", nil, function()
			local raw = SCPF.Roles.CustomJobs and SCPF.Roles.CustomJobs[role.id]
			Menu.OpenJobEditor(raw or { id = role.id, name = role.name, department = role.department })
		end, C.warn)
		edit:Dock(BOTTOM)
		edit:DockMargin(8, 0, 8, 0)
		edit:SetTall(28)

		local duplicate = textButton(parent, "DUPLICATE JOB", nil, function()
			if SCPF.Roles and SCPF.Roles.DuplicateJob then
				SCPF.Roles.DuplicateJob(role.id)
				reply("Duplicating " .. (role.name or role.id) .. "...")
			end
		end, C.accent)
		duplicate:Dock(BOTTOM)
		duplicate:DockMargin(8, 0, 8, 4)
		duplicate:SetTall(28)

		local toggle = textButton(parent, role.disabled and "ENABLE JOB" or "DISABLE JOB", nil, function()
			if SCPF.Roles and SCPF.Roles.SetJobEnabled then
				SCPF.Roles.SetJobEnabled(role.id, role.disabled == true)
				reply(role.disabled and ("Enabling " .. (role.name or role.id) .. "...")
					or ("Disabling " .. (role.name or role.id) .. "..."))
			end
		end, role.disabled and C.good or C.bad)
		toggle:Dock(BOTTOM)
		toggle:DockMargin(8, 0, 8, 4)
		toggle:SetTall(28)
	end
end

local function buildJobs(parent)
	local toolbar = vgui.Create("DPanel", parent)
	toolbar:Dock(TOP)
	toolbar:SetTall(40)
	toolbar:DockMargin(0, 0, 0, 6)
	toolbar.Paint = nil

	local search = vgui.Create("DTextEntry", toolbar)
	search:Dock(LEFT)
	search:SetWide(280)
	search:SetPlaceholderText("Search jobs...")
	search:SetValue(Menu.Search or "")
	search.OnEnter = function(self)
		Menu.Search = string.lower(self:GetValue() or "")
		Menu.Rebuild()
	end

	if hasPermission("scpf.staff.jobs") then
		local create = textButton(toolbar, "NEW CUSTOM JOB", 150, function()
			Menu.OpenJobEditor(nil)
		end, C.accent)
		create:Dock(RIGHT)
		create:SetTall(28)
	end

	local body = vgui.Create("DPanel", parent)
	body:Dock(FILL)
	body.Paint = nil

	local detail = vgui.Create("DPanel", body)
	detail:Dock(RIGHT)
	detail:SetWide(290)
	detail:DockMargin(8, 0, 0, 0)
	detail.Paint = function(_, w, h)
		surface.SetDrawColor(C.panel)
		surface.DrawRect(0, 0, w, h)
		surface.SetDrawColor(C.line)
		surface.DrawOutlinedRect(0, 0, w, h, 1)
	end

	local scroll = vgui.Create("DScrollPanel", body)
	scroll:Dock(FILL)
	scroll.Paint = nil

	local roles = SCPF.Roles and SCPF.Roles.GetAll and SCPF.Roles.GetAll() or {}
	local filtered, seenDepartment = {}, {}
	local searchText = Menu.Search or ""
	for i = 1, #roles do
		local role = roles[i]
		local haystack = string.lower(tostring(role.name or "") .. " " .. tostring(role.department or "")
			.. " " .. tostring(role.description or ""))
		if searchText == "" or haystack:find(searchText, 1, true) then
			filtered[#filtered + 1] = role
		end
	end

	if #filtered == 0 then
		local empty = label(scroll, "No jobs match that search.", "DermaDefault", C.muted)
		empty:Dock(TOP)
		empty:DockMargin(6, 12, 6, 6)
	elseif not Menu.SelectedRole or not SCPF.Roles.Get(Menu.SelectedRole) then
		Menu.SelectedRole = filtered[1].id
	end

	local function addDepartmentHeader(department)
		if seenDepartment[department] then return end
		seenDepartment[department] = true
		local header = label(scroll, string.upper(department), "DermaDefaultBold", C.accent)
		header:Dock(TOP)
		header:DockMargin(4, 10, 4, 2)
		header:SetTall(18)
	end

	local row = nil
	for i = 1, #filtered do
		local role = filtered[i]
		addDepartmentHeader(departmentName(role))

		-- The content pane is roughly 484 px beside the 290 px detail pane, so
		-- two 350 px cards used to overflow and clip the second card. Two 230 px
		-- cards fit with a 6 px gutter at the supported 1000 px frame width.
		if (i - 1) % 2 == 0 then
			row = vgui.Create("DPanel", scroll)
			row:Dock(TOP)
			row:SetTall(96)
			row:DockMargin(0, 0, 0, 6)
			row.Paint = nil
		end

		local selected = Menu.SelectedRole == role.id
		local card = vgui.Create("DButton", row)
		card:Dock(LEFT)
		card:SetWide(230)
		card:DockMargin(0, 0, 6, 0)
		card:SetText("")
		card.Paint = function(self, w, h)
			surface.SetDrawColor(selected and C.cardHover or C.card)
			surface.DrawRect(0, 0, w, h)
			surface.SetDrawColor(selected and C.accent or roleColour(role))
			surface.DrawRect(0, 0, 4, h)
			surface.SetDrawColor(self:IsHovered() and C.accent or C.line)
			surface.DrawOutlinedRect(0, 0, w, h, 1)
		end

		local nameLabel = label(card, role.name or role.id, "DermaDefaultBold", C.text)
		nameLabel:SetPos(14, 10)
		nameLabel:SetSize(145, 18)

		local deptLabel = label(card, departmentName(role) .. "  //  " .. rankName(role),
			"DermaDefault", C.muted)
		deptLabel:SetPos(14, 30)
		deptLabel:SetSize(202, 16)

		local descriptionLabel = label(card, role.description ~= "" and role.description or "No briefing.",
			"DermaDefault", C.muted)
		descriptionLabel:SetPos(14, 50)
		descriptionLabel:SetSize(202, 36)
		descriptionLabel:SetWrap(true)

		local badgeText = role.disabled and "DISABLED"
			or (role.id:match("^custom_") and "CUSTOM" or nil)
		if badgeText then
			local badge = label(card, badgeText, "DermaDefaultBold", role.disabled and C.bad or C.warn)
			badge:SetPos(158, 10)
			badge:SetSize(60, 16)
		end

		card.DoClick = function()
			Menu.SelectedRole = role.id
			buildDetail(detail, role)
			Menu.Rebuild()
		end
	end

	buildDetail(detail, SCPF.Roles.Get(Menu.SelectedRole))
end

--------------------------------------------------------------------------
-- Characters tab
--------------------------------------------------------------------------

local function buildCharacters(parent)
	local active = activeCharacter()

	local header = vgui.Create("DPanel", parent)
	header:Dock(TOP)
	header:SetTall(56)
	header:DockMargin(0, 0, 0, 8)
	header.Paint = function(_, w, h)
		surface.SetDrawColor(C.panel)
		surface.DrawRect(0, 0, w, h)
		surface.SetDrawColor(C.line)
		surface.DrawOutlinedRect(0, 0, w, h, 1)
	end
	local title = label(header, active and ("ACTIVE: " .. tostring(active.name or "Unknown"))
		or "NO ACTIVE CHARACTER", "DermaDefaultBold", active and C.good or C.warn)
	title:SetPos(12, 9)
	title:SetSize(420, 20)
	local subtitle = label(header, active
		and ("Role: " .. tostring(roleById(active.job) and roleById(active.job).name or active.job))
		or "Choose a character below, or create one to enter the facility.",
		"DermaDefault", C.muted)
	subtitle:SetPos(12, 30)
	subtitle:SetSize(560, 18)

	local scroll = vgui.Create("DScrollPanel", parent)
	scroll:Dock(FILL)
	scroll.Paint = nil

	-- Two 350px cards need about 730px. Below that, use one card per row so a
	-- small window or a 640px-wide selector does not clip the second card.
	local available = 0
	if isPanel(Menu.Frame) then available = Menu.Frame:GetWide() end
	if Menu.SelectorMode and isPanel(Menu.Shell) then available = Menu.Shell:GetWide() end
	available = math.max(260, available - 30)
	local perRow = available >= 730 and 2 or 1

	local row
	for slot = 1, Menu.MaxSlots do
		local character = Menu.FindCharacter(slot)
		local isActive = character and tonumber(character.slot) == tonumber(Menu.ActiveSlot)

		if (slot - 1) % perRow == 0 then
			row = vgui.Create("DPanel", scroll)
			row:Dock(TOP)
			row:SetTall(168)
			row:DockMargin(0, 0, 0, 8)
			row.Paint = nil
		end

		local card = vgui.Create("DPanel", row)
		card:Dock(LEFT)
		card:SetWide(perRow == 2 and 350 or available)
		card:DockMargin(0, 0, 8, 0)
		card.Paint = function(_, w, h)
			surface.SetDrawColor(C.card)
			surface.DrawRect(0, 0, w, h)
			surface.SetDrawColor(isActive and C.good or C.line)
			surface.DrawOutlinedRect(0, 0, w, h, isActive and 2 or 1)
			if isActive then
				surface.SetDrawColor(C.good)
				surface.DrawRect(0, 0, 4, h)
			end
		end

		local slotLabel = label(card, "SLOT " .. slot, "DermaDefaultBold", C.muted)
		slotLabel:SetPos(14, 8)
		slotLabel:SetSize(100, 16)

		local name = label(card, character and character.name or "Empty slot", "DermaDefaultBold",
			character and C.text or C.muted)
		name:SetPos(character and 108 or 14, 28)
		name:SetSize(character and 228 or 320, 22)

		if character then
			local job = roleById(character.job)
			local preview = vgui.Create("DModelPanel", card)
			preview:SetPos(12, 48)
			preview:SetSize(84, 104)
			preview:SetModel(character.model ~= "" and character.model
				or (job and job.model) or "models/player/police.mdl")
			if preview.SetCamPos then
				pcall(preview.SetCamPos, preview, Vector(36, 0, 56))
				pcall(preview.SetLookAt, preview, Vector(0, 0, 56))
			end

			local jobLabel = label(card, "Role: " .. tostring(job and job.name or character.job or "unknown"),
				"DermaDefault", C.muted)
			jobLabel:SetPos(108, 52)
			jobLabel:SetSize(228, 16)

			local modelLabel = label(card, character.model ~= "" and character.model
				or "Department uniform", "DermaDefault", C.muted)
			modelLabel:SetPos(108, 70)
			modelLabel:SetSize(228, 16)

			local played = character.updated and character.updated > 0
				and os.date("%Y-%m-%d", character.updated) or "never"
			local playedLabel = label(card, "Last played: " .. played, "DermaDefault", C.muted)
			playedLabel:SetPos(108, 86)
			playedLabel:SetSize(228, 16)

			if character.description and character.description ~= "" then
				local description = label(card, character.description, "DermaDefault", C.text)
				description:SetPos(108, 103)
				description:SetSize(228, 24)
				description:SetWrap(true)
			end

			local play = textButton(card, isActive and "PLAYING" or "PLAY", 78, function()
				if isActive then reply("That character is already active.") return end
				SCPF.Character.Select(slot)
				Menu.Close()
			end, isActive and C.good or C.accent)
			play:SetPos(108, 130)
			play:SetTall(28)
			play:SetWide(78)
			if isActive then play:SetEnabled(false) end

			local appearance = textButton(card, "APPEARANCE", 92, function()
				Menu.OpenCreator(slot, character)
			end)
			appearance:SetPos(192, 130)
			appearance:SetTall(28)
			appearance:SetWide(92)

			local remove = textButton(card, "DELETE", 62, function()
				local confirm = vgui.Create("DButton", card)
				confirm:SetText("CONFIRM?")
				confirm:SetPos(290, 130)
				confirm:SetSize(56, 28)
				paintButton(confirm, C.bad)
				confirm.DoClick = function()
					SCPF.Character.Delete(character.id)
					confirm:Remove()
				end
			end, C.bad)
			remove:SetPos(290, 130)
			remove:SetTall(28)
			remove:SetWide(56)
			if isActive then remove:SetEnabled(false) end
		else
			local hint = label(card, "No character in this slot.", "DermaDefault", C.muted)
			hint:SetPos(14, 64)
			hint:SetSize(300, 18)
			local create = textButton(card, "CREATE CHARACTER", 160, function()
				Menu.OpenCreator(slot, nil)
			end, C.accent)
			create:SetPos(14, 120)
			create:SetTall(30)
			create:SetWide(160)
		end
	end
end

--------------------------------------------------------------------------
-- Frame
--------------------------------------------------------------------------

local function navButton(parent, text, tab, active)
	local button = vgui.Create("DButton", parent)
	button:Dock(TOP)
	button:DockMargin(8, 4, 8, 0)
	button:SetTall(38)
	button:SetText(text)
	button:SetFont("DermaDefaultBold")
	button:SetTextColor(active and C.text or C.muted)
	button.Paint = function(self, w, h)
		surface.SetDrawColor(active and C.cardHover or C.panel)
		surface.DrawRect(0, 0, w, h)
		if active then
			surface.SetDrawColor(C.accent)
			surface.DrawRect(0, 0, 3, h)
		elseif self:IsHovered() then
			surface.SetDrawColor(C.line)
			surface.DrawOutlinedRect(0, 0, w, h, 1)
		end
	end
	button.DoClick = function()
		Menu.Tab = tab
		Menu.Rebuild()
	end
	return button
end

function Menu.Rebuild()
	if not isPanel(Menu.Frame) then return end
	local body = Menu.Frame.Body
	if not isPanel(body) then return end
	clear(body)

	if isPanel(Menu.TitleLabel) then
		local selector = Menu.SelectorMode and Menu.Tab == "characters"
		local headerWidth = 1000
		if isPanel(Menu.Frame) then headerWidth = Menu.Frame:GetWide() end
		if Menu.SelectorMode and isPanel(Menu.Shell) then headerWidth = Menu.Shell:GetWide() end
		local textWidth = math.max(160, headerWidth - 130)
		Menu.TitleLabel:SetText(selector and "CHARACTER SELECTION" or "SCP FOUNDATION")
		Menu.TitleLabel:SetSize(math.min(520, textWidth), 20)
		if isPanel(Menu.SubtitleLabel) then
			Menu.SubtitleLabel:SetText(selector
				and "Choose a character to enter the facility, or create a new identity."
				or "Personnel terminal // Site-19 intranet")
			Menu.SubtitleLabel:SetSize(math.min(620, textWidth), 16)
		end
	end

	if Menu.Tab == "characters" then
		buildCharacters(body)
	elseif Menu.Tab == "jobs" then
		buildJobs(body)
	elseif Menu.Tab == "creator" then
		local panel = vgui.Create("DPanel", body)
		panel:Dock(FILL)
		panel.Paint = nil
		local hint = label(panel, "Custom job creator", "DermaDefaultBold", C.text)
		hint:SetPos(10, 10)
		local text = label(panel, "Create a job with the button above, or select a CUSTOM card on the Jobs tab and choose EDIT JOB.",
			"DermaDefault", C.muted)
		text:SetPos(10, 34)
		text:SetSize(620, 40)
		text:SetWrap(true)
		local create = textButton(panel, "NEW CUSTOM JOB", 170, function()
			Menu.OpenJobEditor(nil)
		end, C.accent)
		create:SetPos(10, 84)
		create:SetTall(32)
	else
		buildJobs(body)
	end
end

local function selectorSize()
	local sw, sh = ScrW(), ScrH()
	local w = math.min(1000, math.max(560, sw - 40))
	local h = math.min(640, math.max(460, sh - 80))
	if w > sw then w = sw end
	if h > sh then h = sh end
	return w, h
end

--- @param tab string|nil "jobs" or "characters"
function Menu.Open(tab)
	-- F4 and scpf_menu arrive with no tab. A player who has not chosen a
	-- character must get the selector, not the jobs window that happens to be
	-- the saved tab value; this is also the checklist's F4 fallback.
	if not tab and not activeCharacter() then tab = "characters" end
	if tab then Menu.Tab = tab end
	if not vgui or not vgui.Create then return end

	-- The first-run character flow is a fullscreen overlay: a dimmed world with
	-- the terminal card in the middle. Later F4 visits stay a normal window so
	-- the menu does not take over a player's screen during normal play.
	local selectorMode = Menu.Tab == "characters" and not activeCharacter()

	if isPanel(Menu.Frame) then
		-- The character list can arrive after an early F4, when the normal
		-- window already exists. Recreate the frame so auto-open really becomes
		-- the fullscreen selector instead of silently staying a jobs-sized window.
		if selectorMode ~= Menu.SelectorMode then
			Menu.Close()
		else
			Menu.Rebuild()
			if SCPF.Character and SCPF.Character.RequestList then SCPF.Character.RequestList() end
			if SCPF.Roles and SCPF.Roles.RequestJobs then SCPF.Roles.RequestJobs() end
			if gui and gui.EnableScreenClicker then gui.EnableScreenClicker(true) end
			return
		end
	end

	-- EditablePanel has no DFrame title bar, so the dim covers the whole screen
	-- and the in-panel header is the only title the player sees.
	local frame = vgui.Create(selectorMode and "EditablePanel" or "DFrame")
	if not frame or not frame.SetSize then return end

	Menu.SelectorMode = selectorMode
	Menu.Frame = frame

	if selectorMode then
		frame:SetSize(ScrW(), ScrH())
		frame:SetPos(0, 0)
		if frame.SetPaintBackground then frame:SetPaintBackground(false) end
		frame.Paint = function(_, w, h)
			surface.SetDrawColor(6, 8, 12, 188)
			surface.DrawRect(0, 0, w, h)
		end
	else
		frame:SetSize(1000, 640)
		frame:Center()
		frame:SetTitle("SCP FOUNDATION // PERSONNEL TERMINAL")
		frame:SetSizable(false)
	end

	frame:MakePopup()
	frame.OnRemove = function()
		Menu.Frame = nil
		Menu.Shell = nil
		Menu.TitleLabel = nil
		Menu.SubtitleLabel = nil
	end

	local bodyParent = frame
	if selectorMode then
		local shellW, shellH = selectorSize()
		local shell = vgui.Create("DPanel", frame)
		shell:SetSize(shellW, shellH)
		shell:Center()
		shell.Paint = function(_, w, h)
			surface.SetDrawColor(C.bg)
			surface.DrawRect(0, 0, w, h)
			surface.SetDrawColor(C.accent)
			surface.DrawOutlinedRect(0, 0, w, h, 1)
		end
		Menu.Shell = shell
		bodyParent = shell
	end

	local body = vgui.Create("DPanel", bodyParent)
	body:Dock(FILL)
	body:DockMargin(0, 0, 0, 0)
	if selectorMode then
		body.Paint = nil
	else
		body.Paint = function(_, w, h)
			surface.SetDrawColor(C.bg)
			surface.DrawRect(0, 0, w, h)
		end
	end
	frame.Body = body

	local header = vgui.Create("DPanel", body)
	header:Dock(TOP)
	header:SetTall(58)
	header:DockMargin(10, 10, 10, 6)
	header.Paint = function(_, w, h)
		surface.SetDrawColor(C.panel)
		surface.DrawRect(0, 0, w, h)
		surface.SetDrawColor(C.accent)
		surface.DrawRect(0, h - 2, w, 2)
	end

	local headerWidth = 1000
	if isPanel(Menu.Frame) then headerWidth = Menu.Frame:GetWide() end
	if Menu.SelectorMode and isPanel(Menu.Shell) then headerWidth = Menu.Shell:GetWide() end
	local textWidth = math.max(160, headerWidth - 130)

	local title = label(header, selectorMode and "CHARACTER SELECTION" or "SCP FOUNDATION",
		"DermaDefaultBold", C.text)
	title:SetPos(14, 9)
	title:SetSize(math.min(520, textWidth), 20)
	Menu.TitleLabel = title
	local subtitle = label(header, selectorMode
		and "Choose a character to enter the facility, or create a new identity."
		or "Personnel terminal // Site-19 intranet", "DermaDefault", C.muted)
	subtitle:SetPos(14, 30)
	subtitle:SetSize(math.min(620, textWidth), 16)
	Menu.SubtitleLabel = subtitle

	local close = textButton(header, "CLOSE", 80, function() Menu.Close() end, C.bad)
	close:Dock(RIGHT)
	close:DockMargin(0, 14, 12, 14)
	close:SetTall(28)

	-- The first-run selector hides the navigation: the player must pick or
	-- create a character first, and the full width keeps two cards readable on
	-- smaller screens. Normal F4 visits keep the jobs/characters/admin tabs.
	if not selectorMode then
		local nav = vgui.Create("DPanel", body)
		nav:Dock(LEFT)
		nav:SetWide(176)
		nav:DockMargin(10, 0, 6, 10)
		nav.Paint = function(_, w, h)
			surface.SetDrawColor(C.panel)
			surface.DrawRect(0, 0, w, h)
			surface.SetDrawColor(C.line)
			surface.DrawOutlinedRect(0, 0, w, h, 1)
		end

		navButton(nav, "JOBS", "jobs", Menu.Tab == "jobs")
		navButton(nav, "CHARACTERS", "characters", Menu.Tab == "characters")
		if hasPermission("scpf.staff.jobs") then
			navButton(nav, "JOB CREATOR", "creator", Menu.Tab == "creator")
		end
		if hasPermission("scpf.staff.reports") then
			local admin = vgui.Create("DButton", nav)
			admin:Dock(TOP)
			admin:DockMargin(8, 10, 8, 0)
			admin:SetTall(38)
			admin:SetText("ADMIN PANEL")
			admin:SetFont("DermaDefaultBold")
			admin:SetTextColor(C.warn)
			admin.Paint = function(self, w, h)
				surface.SetDrawColor(self:IsHovered() and C.cardHover or C.panel)
				surface.DrawRect(0, 0, w, h)
				surface.SetDrawColor(C.warn)
				surface.DrawOutlinedRect(0, 0, w, h, 1)
			end
			admin.DoClick = function()
				Menu.Close()
				RunConsoleCommand("scpf_admin")
			end
		end

		local network = label(nav, "SITE-19 // SECURE", "DermaDefaultBold", C.good)
		network:Dock(BOTTOM)
		network:DockMargin(10, 0, 10, 10)
		network:SetTall(18)
	end

	local content = vgui.Create("DPanel", body)
	content:Dock(FILL)
	content:DockMargin(6, 0, 10, 10)
	content.Paint = nil

	-- Rebuild clears the content, never the header/nav shell.
	Menu.Frame.Body = content

	Menu.Rebuild()

	if SCPF.Character and SCPF.Character.RequestList then SCPF.Character.RequestList() end
	if SCPF.Roles and SCPF.Roles.RequestJobs then SCPF.Roles.RequestJobs() end
	if gui and gui.EnableScreenClicker then gui.EnableScreenClicker(true) end
end

function Menu.Close()
	if isPanel(Menu.Modal) then Menu.Modal:Remove() end
	Menu.Modal = nil
	if isPanel(Menu.Frame) then Menu.Frame:Remove() end
	Menu.Frame = nil
	Menu.Shell = nil
	Menu.TitleLabel = nil
	Menu.SubtitleLabel = nil
	Menu.SelectorMode = false
	if gui and gui.EnableScreenClicker then gui.EnableScreenClicker(false) end
end

function Menu.Toggle()
	if isPanel(Menu.Frame) then Menu.Close() else Menu.Open() end
end

concommand.Add("scpf_menu", function() Menu.Toggle() end)
concommand.Add("scpf_roles", function() Menu.Open("jobs") end)
concommand.Add("scpf_characters", function() Menu.Open("characters") end)

hook.Add("SCPF.Permissions.Changed", "SCPF.Menu.PermissionsChanged", function()
	if isPanel(Menu.Frame) then Menu.Rebuild() end
end)

hook.Add("OnScreenSizeChanged", "SCPF.Menu.Resize", function()
	if not isPanel(Menu.Frame) then return end
	if Menu.SelectorMode and isPanel(Menu.Shell) then
		Menu.Frame:SetSize(ScrW(), ScrH())
		local shellW, shellH = selectorSize()
		Menu.Shell:SetSize(shellW, shellH)
		Menu.Shell:Center()
		-- Card widths and header text are calculated at build time; rebuild the
		-- content so a resolution change cannot leave clipped cards behind.
		if isPanel(Menu.Frame) and isPanel(Menu.Frame.Body) then Menu.Rebuild() end
	else
		Menu.Frame:Center()
	end
end)

-- F4 is not bound by GMod. A player who is typing in chat or has a console open
-- should not get the terminal, so `gui.IsConsoleVisible` and `vgui.CursorVisible`
-- are checked. The config toggle is for servers that bind F4 themselves.
hook.Add("PlayerButtonDown", "SCPF.Menu.F4", function(ply, button)
	if ply ~= LocalPlayer() then return end
	if button ~= KEY_F4 then return end
	local enabled = true
	if SCPF.Config and SCPF.Config.Get then
		local value = SCPF.Config.Get("scpf.menu.f4_enabled")
		if value ~= nil then enabled = value == true end
	end
	if not enabled then return end
	if gui and gui.IsConsoleVisible and gui.IsConsoleVisible() then return end
	if vgui and vgui.CursorVisible and vgui.CursorVisible() and not isPanel(Menu.Frame) then return end
	Menu.Toggle()
end)

log.Debug("personnel terminal ready")
