--[[----------------------------------------------------------------------------
    weapon_scpf_keycard -- base class for the SCPF keycard SWEPs
    ----------------------------------------------------------------------------
    The card is carried, not fired. Its only job is to exist in the player's
    weapon list so `SCPF.Keycards.GetCarriedLevels` can see it. The level lives
    in the subclass (`SWEP.CardLevel`), never in a client-sent value.

    The models are stock HL2 placeholders. Ship your own card model when you
    have one you are allowed to distribute; see docs/THIRD-PARTY.md.
-----------------------------------------------------------------------------]]

if SERVER then AddCSLuaFile() end

SWEP.Base = "weapon_base"
SWEP.PrintName = "SCPF Keycard"
SWEP.Author = "SCPF"
SWEP.Category = "SCPF"
SWEP.Spawnable = false
SWEP.AdminSpawnable = false

SWEP.ViewModel = "models/weapons/v_crowbar.mdl"
SWEP.WorldModel = "models/weapons/w_crowbar.mdl"

SWEP.Weight = 1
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

SWEP.CardLevel = 1

function SWEP:Initialize()
	self:SetHoldType("normal")
end

function SWEP:PrimaryAttack()
	self:SetNextPrimaryFire(CurTime() + 0.4)
end

function SWEP:SecondaryAttack()
	self:SetNextSecondaryFire(CurTime() + 0.4)
end

function SWEP:Reload()
	return false
end
