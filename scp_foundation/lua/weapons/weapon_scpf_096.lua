--[[----------------------------------------------------------------------------
    SCPF | weapon_scpf_096 -- SCP-096 melee swipe
    ----------------------------------------------------------------------------
    A swing for SCP-096 while enraged. Server-authoritative damage, cooldown and
    range; the client predicts nothing that matters.
-----------------------------------------------------------------------------]]

if not SERVER and not CLIENT then return end

SWEP.Base = "weapon_base"
SWEP.PrintName = "SCP-096 — Swipe"
SWEP.Author = "SCPF"
SWEP.Purpose = "Tear apart whatever is in reach."
SWEP.Category = "SCP Foundation"
SWEP.Spawnable = true
SWEP.AdminOnly = false

SWEP.Slot = 1
SWEP.SlotPos = 2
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

	if roleOf(owner) ~= "scp096" then
		notify(owner, "Only SCP-096 can use this.")
		return
	end

	local subject = SCPF and SCPF.SCP096
	if not (subject and subject.IsEnraged) then
		notify(owner, "The subject is not ready.")
		return
	end
	if not subject.IsEnraged(owner) then
		notify(owner, "You are calm. You cannot swing yet.")
		return
	end

	local cooldown = tonumber(cfg("scpf.scp096.swep_cooldown", 1.5)) or 1.5
	self:SetNextPrimaryFire(CurTime() + cooldown)

	local range = tonumber(cfg("scpf.scp096.swep_range", 85)) or 85
	local damage = tonumber(cfg("scpf.scp096.swep_damage", 80)) or 80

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
