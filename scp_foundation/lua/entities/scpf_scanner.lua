--[[----------------------------------------------------------------------------
    scpf_scanner -- read-only keycard reader
    ----------------------------------------------------------------------------
    Place beside a checkpoint. Pressing E reports the highest SCPF keycard the
    player is carrying; it grants nothing and changes no access state. The
    server owns the read, so a client cannot spoof a level.
-----------------------------------------------------------------------------]]

if SERVER then AddCSLuaFile() end

ENT.Type = "anim"
ENT.Base = "base_gmodentity"
ENT.PrintName = "SCPF Keycard Scanner"
ENT.Author = "SCPF"
ENT.Category = "SCPF"
ENT.Spawnable = true
ENT.AdminSpawnable = true
ENT.Model = "models/props_lab/monitor01a.mdl"

function ENT:Initialize()
	self:SetModel(self.Model)
	self:PhysicsInit(SOLID_VPHYSICS)
	self:SetMoveType(MOVETYPE_VPHYSICS)
	self:SetSolid(SOLID_VPHYSICS)
	self:SetUseType(SIMPLE_USE)
	local phys = self:GetPhysicsObject()
	if IsValid(phys) then phys:Wake() end
end

function ENT:Use(activator)
	if not SERVER then return end
	if not IsValid(activator) or not activator:IsPlayer() then return end
	if not (SCPF.Keycards and SCPF.Keycards.GetCarriedLevels) then
		activator:PrintMessage(HUD_PRINTCENTER, "The keycard module is unavailable.")
		return
	end

	local levels = SCPF.Keycards.GetCarriedLevels(activator)
	if not levels or #levels == 0 then
		activator:PrintMessage(HUD_PRINTCENTER, "Scanner: no SCPF keycard detected.")
		return
	end

	local highest = 0
	for i = 1, #levels do
		highest = math.max(highest, tonumber(levels[i]) or 0)
	end
	local label = highest >= (SCPF.Keycards.Omni or 6) and "OMNI"
		or ("Level " .. tostring(highest))
	activator:PrintMessage(HUD_PRINTCENTER, "Scanner: " .. label .. " keycard detected.")
end
