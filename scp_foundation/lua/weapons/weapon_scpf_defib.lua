--[[----------------------------------------------------------------------------
    weapon_scpf_defib -- doctor defibrillator
    ----------------------------------------------------------------------------
    Primary attack revives a downed player in front of the doctor. The client
    predicts only the cooldown; the trace, range, permission and downed-state
    check remain in `SCPF.Medical.Revive`, exactly like the medkit.
-----------------------------------------------------------------------------]]

if SERVER then AddCSLuaFile() end

SWEP.Base = "weapon_base"
SWEP.PrintName = "SCPF Defibrillator"
SWEP.Author = "SCPF"
SWEP.Category = "SCPF"
SWEP.Spawnable = true
SWEP.AdminSpawnable = true

-- Stock placeholder until licensed content is available.
SWEP.ViewModel = "models/weapons/v_crowbar.mdl"
SWEP.WorldModel = "models/weapons/w_crowbar.mdl"

SWEP.Weight = 4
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

SWEP.ReviveRange = 120
SWEP.ReviveCooldown = 4

function SWEP:Initialize()
	self:SetHoldType("normal")
end

--- @return Player|nil
function SWEP:FindTarget()
	local owner = self:GetOwner()
	if not IsValid(owner) then return nil end

	local trace = util.TraceLine({
		start = owner:GetShootPos(),
		endpos = owner:GetShootPos() + owner:GetAimVector() * (self.ReviveRange or 120),
		filter = owner,
		mask = MASK_SHOT,
	})
	local target = trace.Entity
	if IsValid(target) and target:IsPlayer() then return target end
	return nil
end

function SWEP:PrimaryAttack()
	self:SetNextPrimaryFire(CurTime() + (self.ReviveCooldown or 4))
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
		owner:PrintMessage(HUD_PRINTCENTER, "You cannot defibrillate yourself.")
		return
	end

	local ok, err = SCPF.Medical.Revive(owner, target)
	if not ok then
		owner:PrintMessage(HUD_PRINTCENTER, "Defibrillator refused: " .. tostring(err))
	end
end

function SWEP:SecondaryAttack()
	return false
end

function SWEP:Reload()
	return false
end
