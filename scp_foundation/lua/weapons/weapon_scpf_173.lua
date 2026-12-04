--[[----------------------------------------------------------------------------
    SCPF | weapon_scpf_173 -- SCP-173 melee swing
    ----------------------------------------------------------------------------
    A SWEP so the subject has a weapon in the loadout sense. All damage is
    server-side: the client only predicts the animation. Only the SCP-173 role
    may use it, and it never hurts another SCP.
-----------------------------------------------------------------------------]]

if not SERVER and not CLIENT then return end

SWEP.Base = "weapon_base"
SWEP.PrintName = "SCP-173 — Snap"
SWEP.Author = "SCPF"
SWEP.Purpose = "Break the neck of a nearby subject."
SWEP.Category = "SCP Foundation"
SWEP.Spawnable = true
SWEP.AdminOnly = false

SWEP.Slot = 1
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

local function roleOf(ply)
	if SCPF and SCPF.Roles and SCPF.Roles.GetPlayerRole then
		return SCPF.Roles.GetPlayerRole(ply)
	end
	return nil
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

	if roleOf(owner) ~= "scp173" then
		notify(owner, "Only SCP-173 can use this.")
		return
	end

	local cooldown = tonumber(cfg("scpf.scp173.swep_cooldown", 1.5)) or 1.5
	self:SetNextPrimaryFire(CurTime() + cooldown)

	local range = tonumber(cfg("scpf.scp173.swep_range", 90)) or 90
	local damage = tonumber(cfg("scpf.scp173.swep_damage", 100)) or 100

	local start = owner:EyePos()
	local trace = util.TraceLine({
		start = start,
		endpos = start + owner:GetAimVector() * range,
		filter = owner,
		mask = MASK_SHOT or 117440513,
	})

	if not trace.Hit or not IsValid(trace.Entity) then return end
	local target = trace.Entity
	if not target:IsPlayer() or target == owner or not target:Alive() then return end

	if SCPF and SCPF.SCPBase and SCPF.SCPBase.IsScpRole then
		if SCPF.SCPBase.IsScpRole(roleOf(target)) then return end
	end

	target:TakeDamage(damage, owner, self)
end
