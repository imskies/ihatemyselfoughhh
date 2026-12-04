--[[----------------------------------------------------------------------------
    SCPF | weapon_scpf_096_bag -- restraint bag
    ----------------------------------------------------------------------------
    Primary attack on a calm SCP-096 asks the server to attempt the bag. All
    validation and the dice roll live in `SCPF.SCPBag`; this file only traces.
-----------------------------------------------------------------------------]]

if not SERVER and not CLIENT then return end

SWEP.Base = "weapon_base"
SWEP.PrintName = "SCP-096 Restraint Bag"
SWEP.Author = "SCPF"
SWEP.Purpose = "Pull a bag over a docile SCP-096's head."
SWEP.Category = "SCP Foundation"
SWEP.Spawnable = true
SWEP.AdminOnly = false

SWEP.Slot = 2
SWEP.SlotPos = 1
SWEP.DrawAmmo = false
SWEP.DrawCrosshair = true

SWEP.ViewModel = "models/weapons/v_crowbar.mdl"
SWEP.WorldModel = "models/weapons/w_crowbar.mdl"

SWEP.Primary.ClipSize = -1
SWEP.Primary.DefaultClip = -1
SWEP.Primary.Automatic = false
SWEP.Primary.Ammo = "none"

SWEP.Secondary.ClipSize = -1
SWEP.Secondary.DefaultClip = -1
SWEP.Secondary.Automatic = false
SWEP.Secondary.Ammo = "none"

local function cfg(id, fallback)
	if SCPF and SCPF.Config and SCPF.Config.GetOr then
		return SCPF.Config.GetOr(id, fallback)
	end
	return fallback
end

local function notify(ply, text)
	if not IsValid(ply) or not ply.PrintMessage then return end
	ply:PrintMessage(HUD_PRINTCENTER or 4, tostring(text))
end

function SWEP:Initialize()
	self:SetHoldType("melee")
end

function SWEP:Deploy()
	return true
end

function SWEP:PrimaryAttack()
	if not SERVER then return end

	local owner = self:GetOwner()
	if not IsValid(owner) or not owner:IsPlayer() then return end

	local cooldown = 1.5
	self:SetNextPrimaryFire(CurTime() + cooldown)

	local range = tonumber(cfg("scpf.scp096.bag_range", 120)) or 120
	local start = owner:EyePos()
	local trace = util.TraceLine({
		start = start,
		endpos = start + owner:GetAimVector() * range,
		filter = owner,
		mask = MASK_SHOT or 117440513,
	})

	if not trace.Hit or not IsValid(trace.Entity) or not trace.Entity:IsPlayer() then
		notify(owner, "Aim at SCP-096.")
		return
	end

	if not (SCPF and SCPF.SCPBag and SCPF.SCPBag.Attempt) then
		notify(owner, "The restraint system is unavailable.")
		return
	end

	SCPF.SCPBag.Attempt(owner, trace.Entity)
end
