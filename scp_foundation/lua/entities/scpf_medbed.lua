--[[----------------------------------------------------------------------------
    scpf_medbed -- treatment bed / bay prop
    ----------------------------------------------------------------------------
    A map or staff can place this bed in the medical bay. A player with
    `scpf.medical.treat` presses E while injured and the existing server-side
    Medical.Treat path heals them. It is deliberately not a free heal: the
    permission check and state machine stay in the medical module.
-----------------------------------------------------------------------------]]

if SERVER then AddCSLuaFile() end

ENT.Type = "anim"
ENT.Base = "base_gmodentity"
ENT.PrintName = "SCPF Treatment Bed"
ENT.Author = "SCPF"
ENT.Category = "SCPF"
ENT.Spawnable = true
ENT.AdminSpawnable = true
ENT.Model = "models/props_c17/FurnitureBed001a.mdl"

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
	if not (SCPF.Medical and SCPF.Medical.Treat) then
		activator:PrintMessage(HUD_PRINTCENTER, "The medical module is unavailable.")
		return
	end

	local ok, err = SCPF.Medical.Treat(activator, activator)
	if ok then
		activator:PrintMessage(HUD_PRINTCENTER, "Treated at the medical bay.")
	else
		activator:PrintMessage(HUD_PRINTCENTER, "Treatment refused: " .. tostring(err))
	end
end
