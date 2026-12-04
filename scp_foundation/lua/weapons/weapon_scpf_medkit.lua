--[[----------------------------------------------------------------------------
    weapon_scpf_medkit -- the first medical item
    ----------------------------------------------------------------------------
    Primary attack treats an injured player; secondary revives a downed one.
    Everything that matters is server-side: the trace, the range, the permission
    and the state check all happen in `SCPF.Medical`. The client only predicts
    the cooldown so the swing does not feel dead.

    The model is a stock HL2 crowbar placeholder. Replace it with your own model
    path once you have content you are allowed to ship.
-----------------------------------------------------------------------------]]

if SERVER then AddCSLuaFile() end

SWEP.Base = "weapon_base"
SWEP.PrintName = "SCPF Medkit"
SWEP.Author = "SCPF"
SWEP.Category = "SCPF"
SWEP.Spawnable = true
SWEP.AdminSpawnable = true

SWEP.ViewModel = "models/weapons/v_crowbar.mdl"
SWEP.WorldModel = "models/weapons/w_crowbar.mdl"

SWEP.Weight = 3
SWEP.AutoSwitchTo = false
SWEP.AutoSwitchFrom = false

SWEP.Primary.ClipSize = -1
SWEP.Primary.DefaultClip = -1
SWEP.Primary.Automatic = false
SWEP.Primary.Ammo = ""

SWEP.Secondary.ClipSize = -1
SWEP.Secondary.DefaultClip = -1
SWEP.Secondary.Automatic = false
SWEP.Secondary.Ammo = ""

SWEP.TreatRange = 110
SWEP.TreatCooldown = 1.2
SWEP.ReviveCooldown = 3

function SWEP:Initialize()
	self:SetHoldType("normal")
end

--- @return Player|nil
function SWEP:FindTarget()
	local owner = self:GetOwner()
	if not IsValid(owner) then return nil end

	local start = owner:GetShootPos()
	local finish = start + owner:GetAimVector() * (self.TreatRange or 110)
	local trace = util.TraceLine({
		start = start,
		endpos = finish,
		filter = owner,
		mask = MASK_SHOT,
	})
	local target = trace.Entity
	if IsValid(target) and target:IsPlayer() then return target end
	return nil
end

function SWEP:Treat()
	if not SERVER then return end
	local owner = self:GetOwner()
	if not IsValid(owner) then return end
	if not (SCPF.Medical and SCPF.Medical.Treat) then
		owner:PrintMessage(HUD_PRINTCENTER, "The medical module is unavailable.")
		return
	end

	local target = self:FindTarget()
	if not target then
		owner:PrintMessage(HUD_PRINTCENTER, "No patient in range.")
		return
	end
	if target == owner then
		owner:PrintMessage(HUD_PRINTCENTER, "You cannot treat yourself.")
		return
	end

	local ok, err = SCPF.Medical.Treat(owner, target)
	if not ok then
		owner:PrintMessage(HUD_PRINTCENTER, "Cannot treat: " .. tostring(err))
	end
end

function SWEP:Revive()
	if not SERVER then return end
	local owner = self:GetOwner()
	if not IsValid(owner) then return end
	if not (SCPF.Medical and SCPF.Medical.Revive) then
		owner:PrintMessage(HUD_PRINTCENTER, "The medical module is unavailable.")
		return
	end

	local target = self:FindTarget()
	if not target then
		owner:PrintMessage(HUD_PRINTCENTER, "No patient in range.")
		return
	end
	if target == owner then
		owner:PrintMessage(HUD_PRINTCENTER, "You cannot revive yourself.")
		return
	end

	local ok, err = SCPF.Medical.Revive(owner, target)
	if not ok then
		owner:PrintMessage(HUD_PRINTCENTER, "Cannot revive: " .. tostring(err))
	end
end

function SWEP:PrimaryAttack()
	self:SetNextPrimaryFire(CurTime() + (self.TreatCooldown or 1.2))
	self:Treat()
end

function SWEP:SecondaryAttack()
	self:SetNextSecondaryFire(CurTime() + (self.ReviveCooldown or 3))
	self:Revive()
end

function SWEP:Reload()
	return false
end
