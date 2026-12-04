--[[----------------------------------------------------------------------------
    scpf_keypad -- a wall keypad/scanner entity
    ----------------------------------------------------------------------------
    A player presses E: the server checks access groups first, then the required
    keycard level, then falls back to the PIN prompt. The client only draws the
    level label and collects the PIN/config values; it never decides access.

    Placement: spawn from the Entities tab (or a map), set it with
    `scpf_keypad_config` while looking at it (staff permission
    `scpf.staff.keycards`), then place a door within 200 units or set
    `ent.SCPFLinkedDoor` from your own map script.

    The model is a stock HL2 lab monitor. Replace it with your own prop if you
    want a different look; no external content is required.
-----------------------------------------------------------------------------]]

AddCSLuaFile()

ENT.Type = "anim"
ENT.Base = "base_gmodentity"
ENT.PrintName = "SCPF Keypad"
ENT.Author = "SCPF"
ENT.Category = "SCPF"
ENT.Spawnable = true
ENT.AdminSpawnable = true
ENT.Model = "models/props_lab/monitor01a.mdl"

if SERVER then
	function ENT:Initialize()
		self:SetModel(self.Model)
		self:PhysicsInit(SOLID_VPHYSICS)
		self:SetMoveType(MOVETYPE_VPHYSICS)
		self:SetSolid(SOLID_VPHYSICS)
		self:SetUseType(SIMPLE_USE)

		local physics = self:GetPhysicsObject()
		if IsValid(physics) then physics:Wake() end

		self:SetNWInt("SCPF.KeypadLevel", 0)
	end

	function ENT:Use(activator)
		if not IsValid(activator) or not activator:IsPlayer() then return end
		if not (SCPF.Keycards and SCPF.Keycards.CanOpen) then return end

		if SCPF.Keycards.CanOpen(activator, self) then
			SCPF.Keycards.Open(self, activator)
		else
			SCPF.Keycards.Prompt(activator, self)
		end
	end
end

if CLIENT then
	function ENT:Draw()
		self:DrawModel()

		if not (cam and cam.Start3D2D and EyeAngles and surface and surface.SetFont) then return end

		local level = self.GetNWInt and self:GetNWInt("SCPF.KeypadLevel", 0) or 0
		local group = self.GetNWString and self:GetNWString("SCPF.KeypadGroup", "") or ""
		local label = (SCPF.Keycards and SCPF.Keycards.RequiredLabel)
			and SCPF.Keycards.RequiredLabel(level) or ("LVL " .. tostring(level))
		if group ~= "" then label = label .. " / " .. group end

		local position = self:GetPos() + Vector(0, 0, 24)
		local angle = Angle(0, EyeAngles().y - 90, 90)
		cam.Start3D2D(position, angle, 0.12)
			surface.SetFont("DermaLarge")
			surface.SetTextColor(120, 200, 255, 240)
			surface.SetTextPos(0, 0)
			surface.DrawText(label)
		cam.End3D2D()
	end

	local function openPinPrompt(entIndex)
		if not vgui or not vgui.Create then return end

		local frame = vgui.Create("DFrame")
		if not frame then return end
		frame:SetSize(280, 170)
		frame:Center()
		frame:SetTitle("Keypad PIN")
		frame:MakePopup()

		local hint = vgui.Create("DLabel", frame)
		hint:SetText("Enter the 4-digit PIN")
		hint:Dock(TOP)
		hint:DockMargin(8, 10, 8, 4)
		hint:SetTall(20)

		local entry = vgui.Create("DTextEntry", frame)
		entry:Dock(TOP)
		entry:DockMargin(8, 4, 8, 4)
		entry:SetTall(28)
		entry:SetPlaceholderText("4 digits")

		local submit = vgui.Create("DButton", frame)
		submit:Dock(TOP)
		submit:DockMargin(8, 6, 8, 8)
		submit:SetTall(30)
		submit:SetText("Submit")
		submit.DoClick = function()
			if not (SCPF.Net and SCPF.Net.Send) then return end
			local code = entry:GetValue()
			if type(code) ~= "string" or not code:match("^%d%d%d%d$") then return end
			SCPF.Net.Send("scpf.keypad.enter", nil, { ent = entIndex, code = code })
			frame:Close()
		end
		entry.OnEnter = submit.DoClick
	end

	local registered = false
	local function registerPrompt()
		if registered or not (SCPF and SCPF.Net) then return end
		registered = true
		SCPF.Net.Register("scpf.keypad.prompt", {
			direction = "s2c",
			fields = {
				ent = { type = "number", int = true, min = 1, max = 65535, required = true },
				hasCode = { type = "boolean" },
			},
			onReceive = function(payload)
				openPinPrompt(payload.ent)
			end,
		})
	end

	registerPrompt()
	hook.Add("InitPostEntity", "SCPF.Keypad.PromptReceiver", registerPrompt)

	concommand.Add("scpf_keypad_config", function()
		if not (SCPF and SCPF.Permissions and SCPF.Permissions.Has) then return end
		if not SCPF.Permissions.Has(LocalPlayer(), "scpf.staff.keycards") then
			chat.AddText("You do not have permission to configure keypads.")
			return
		end
		if not (vgui and vgui.Create) then return end

		local trace = LocalPlayer():GetEyeTrace()
		local ent = trace and trace.Entity
		if not IsValid(ent) or ent:GetClass() ~= "scpf_keypad" then
			chat.AddText("Look at a keypad within reach.")
			return
		end

		local frame = vgui.Create("DFrame")
		frame:SetSize(320, 250)
		frame:Center()
		frame:SetTitle("Configure keypad")
		frame:MakePopup()

		local level = vgui.Create("DTextEntry", frame)
		level:Dock(TOP)
		level:DockMargin(8, 8, 8, 2)
		level:SetTall(26)
		level:SetPlaceholderText("Required level 0-6 (0 = open)")
		level:SetText(tostring(ent:GetNWInt("SCPF.KeypadLevel", 0)))

		local group = vgui.Create("DTextEntry", frame)
		group:Dock(TOP)
		group:DockMargin(8, 4, 8, 2)
		group:SetTall(26)
		group:SetPlaceholderText("Access group (empty = none)")
		group:SetText(ent:GetNWString("SCPF.KeypadGroup", ""))

		local code = vgui.Create("DTextEntry", frame)
		code:Dock(TOP)
		code:DockMargin(8, 4, 8, 2)
		code:SetTall(26)
		code:SetPlaceholderText("PIN (empty clears)")
		code:SetText("")

		local save = vgui.Create("DButton", frame)
		save:Dock(TOP)
		save:DockMargin(8, 8, 8, 4)
		save:SetTall(30)
		save:SetText("Save")
		save.DoClick = function()
			local levelValue = tonumber(level:GetValue()) or 0
			if not (SCPF.Net and SCPF.Net.Send) then return end
			SCPF.Net.Send("scpf.keypad.config", nil, {
				ent = ent:EntIndex(),
				level = levelValue,
				group = group:GetValue() or "",
				code = code:GetValue() or "",
			})
			frame:Close()
		end
	end)
end
