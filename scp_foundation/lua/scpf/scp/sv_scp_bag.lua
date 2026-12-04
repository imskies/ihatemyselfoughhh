--[[----------------------------------------------------------------------------
    SCPF | scp.bag -- SCP-096 bag restraint
    ----------------------------------------------------------------------------
    A calm SCP-096 can be approached and bagged. The attempt is a server-side
    dice roll, never a client claim:

      * `Roll` is pure so the chance can be tested without the engine,
      * `CanBag` re-checks the actor, the target role, the calm state and range,
      * the bag is server state plus one NWBool for the client's model overlay,
      * a timed bag removes itself; a duration of 0 means "until removed".

    While bagged, SCP-096 cannot be enraged by sight. An existing rage still
    runs its course -- pulling a bag over a rampaging subject is not a cure.
-----------------------------------------------------------------------------]]

if not SERVER then return end
if SCPF and SCPF.SCPBag then return end

local log = SCPF.Log.Child("scp096.bag")

local Bag = {}
SCPF.SCPBag = Bag

Bag.State = {}                  -- [Player] = { expires = number, actor = Player|nil }
Bag.TimerPrefix = "SCPF.SCPBag."

local function cfg(id, fallback)
	if SCPF.Config and SCPF.Config.GetOr then
		return SCPF.Config.GetOr(id, fallback)
	end
	if SCPF.Config and SCPF.Config.Get then
		local value = SCPF.Config.Get(id)
		if value ~= nil then return value end
	end
	return fallback
end

local function roleOf(ply)
	if SCPF.Roles and SCPF.Roles.GetPlayerRole then
		return SCPF.Roles.GetPlayerRole(ply)
	end
	return nil
end

local function notify(ply, text)
	if not IsValid(ply) or type(text) ~= "string" then return end
	if ply.PrintMessage then
		ply:PrintMessage(HUD_PRINTCENTER or 4, tostring(text))
	end
end
Bag.Notify = notify

local function timerName(ply)
	local id = ply and ply.SteamID64 and ply:SteamID64()
	if id == nil and ply and ply.UserID then id = ply:UserID() end
	return Bag.TimerPrefix .. tostring(id or "player")
end

--------------------------------------------------------------------------
-- Pure roll
--------------------------------------------------------------------------

--- Decides one bag attempt. `roll` may be injected for tests; nil uses
--- `math.random()`. A chance of 0 never succeeds, a chance of 1 always does.
--- @param chance number 0..1
--- @param roll number|nil 0..1
--- @return boolean
function Bag.Roll(chance, roll)
	chance = tonumber(chance) or 0
	if chance <= 0 then return false end
	if chance >= 1 then return true end
	if type(roll) ~= "number" or roll ~= roll then
		roll = math.random()
	end
	return roll < chance
end

--------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------

--- @param ply Player
--- @return boolean
function Bag.IsBagged(ply)
	if not IsValid(ply) then return false end
	local state = Bag.State[ply]
	if not state then return false end
	local expires = tonumber(state.expires) or 0
	if expires > 0 and CurTime() >= expires then return false end
	return true
end

--- Seconds until the bag expires, or 0 for "until removed".
--- @param ply Player
--- @return number
function Bag.GetRemaining(ply)
	if not Bag.IsBagged(ply) then return 0 end
	local state = Bag.State[ply]
	local expires = tonumber(state and state.expires) or 0
	if expires <= 0 then return 0 end
	return math.max(0, expires - CurTime())
end

--- @param actor Player|nil
--- @return Player|nil
function Bag.GetActor(ply)
	local state = Bag.State[ply]
	return state and state.actor or nil
end

--- Applies the bag. `seconds` <= 0 means it stays until removed.
--- @param ply Player
--- @param seconds number|nil
--- @param actor Player|nil
--- @return boolean
function Bag.SetBagged(ply, seconds, actor)
	if not IsValid(ply) then return false end
	seconds = tonumber(seconds) or 0
	if seconds < 0 then seconds = 0 end

	Bag.State[ply] = {
		expires = seconds > 0 and (CurTime() + seconds) or 0,
		actor = actor,
	}
	ply:SetNWBool("SCPF.Bagged", true)

	local name = timerName(ply)
	if timer.Exists(name) then timer.Remove(name) end
	if seconds > 0 then
		timer.Create(name, seconds, 1, function()
			if IsValid(ply) then
				Bag.RemoveBag(ply, "expired")
			else
				Bag.State[ply] = nil
			end
		end)
	end

	if SCPF.Audit and SCPF.Audit.Write then
		pcall(SCPF.Audit.Write, actor, "scp096.bag.apply", ply,
			seconds > 0 and ("%ds"):format(seconds) or "until removed")
	end
	hook.Run("SCPF.SCP096.BagApplied", ply, actor, seconds)
	return true
end

--- @param ply Player
--- @param reason string|nil
--- @return boolean changed
function Bag.RemoveBag(ply, reason)
	local state = Bag.State[ply]
	if not state then return false end
	Bag.State[ply] = nil

	if IsValid(ply) then
		ply:SetNWBool("SCPF.Bagged", false)
		local name = timerName(ply)
		if timer.Exists(name) then timer.Remove(name) end
	end

	if SCPF.Audit and SCPF.Audit.Write then
		pcall(SCPF.Audit.Write, "system", "scp096.bag.remove", ply, tostring(reason or "removed"))
	end
	hook.Run("SCPF.SCP096.BagRemoved", ply, reason or "removed")
	return true
end

--------------------------------------------------------------------------
-- Attempt
--------------------------------------------------------------------------

--- Re-checks every condition a client could otherwise assert.
--- @param actor Player
--- @param target Player
--- @return boolean ok, string|nil reason
function Bag.CanBag(actor, target)
	if not IsValid(actor) or not actor:IsPlayer() or not actor:Alive() then
		return false, "You cannot do that right now."
	end
	if not IsValid(target) or not target:IsPlayer() then
		return false, "There is no subject in reach."
	end
	if actor == target then
		return false, "You cannot bag yourself."
	end
	if not target:Alive() then
		return false, "The subject is already dead."
	end
	if roleOf(target) ~= "scp096" then
		return false, "That is not SCP-096."
	end
	if Bag.IsBagged(target) then
		return false, "SCP-096 is already bagged."
	end
	if SCPF.SCP096 and SCPF.SCP096.IsEnraged and SCPF.SCP096.IsEnraged(target) then
		return false, "SCP-096 is enraged. Get away."
	end

	local range = tonumber(cfg("scpf.scp096.bag_range", 120)) or 120
	local distance = actor:GetPos():Distance(target:GetPos())
	if distance > range then
		return false, "You are too far away."
	end

	return true, nil
end

--- Runs one attempt: validate, roll, apply. Returns success plus a reason.
--- @param actor Player
--- @param target Player
--- @return boolean ok, string|nil reason
function Bag.Attempt(actor, target)
	local allowed, reason = Bag.CanBag(actor, target)
	if not allowed then
		notify(actor, reason)
		if SCPF.Audit and SCPF.Audit.Write then
			pcall(SCPF.Audit.Write, actor, "scp096.bag.denied", target, tostring(reason))
		end
		return false, reason
	end

	local chance = tonumber(cfg("scpf.scp096.bag_chance", 0.35)) or 0.35
	if not Bag.Roll(chance) then
		if SCPF.Audit and SCPF.Audit.Write then
			pcall(SCPF.Audit.Write, actor, "scp096.bag.failed", target,
				("chance %.2f"):format(chance))
		end
		notify(actor, "SCP-096 thrashes free. The bag is not secured.")
		notify(target, "Someone tries to force a bag over your head.")
		hook.Run("SCPF.SCP096.BagFailed", actor, target)
		return false, "roll failed"
	end

	local seconds = tonumber(cfg("scpf.scp096.bag_seconds", 300)) or 300
	if seconds < 0 then seconds = 0 end
	Bag.SetBagged(target, seconds, actor)

	if SCPF.Audit and SCPF.Audit.Write then
		pcall(SCPF.Audit.Write, actor, "scp096.bag", target,
			seconds > 0 and ("%ds"):format(seconds) or "until removed")
	end

	notify(actor, "The bag is secured over SCP-096's head.")
	notify(target, "A bag is pulled over your head.")
	log.Info("%s bagged %s for %s", tostring(actor), tostring(target),
		seconds > 0 and ("%ds"):format(seconds) or "good")
	return true, nil
end

--------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------

hook.Add("PlayerDeath", "SCPF.SCPBag.Death", function(ply)
	if Bag.State[ply] then Bag.RemoveBag(ply, "died") end
end)

-- A subject who leaves SCP-096 while bagged must not keep the blackout and the
-- sight immunity on their next role.
hook.Add("SCPF.RoleChanged", "SCPF.SCPBag.RoleChanged", function(ply, roleId)
	if roleId ~= "scp096" and Bag.State[ply] then
		Bag.RemoveBag(ply, "role changed")
	end
end)

hook.Add("PlayerDisconnected", "SCPF.SCPBag.Disconnect", function(ply)
	local name = timerName(ply)
	if timer.Exists(name) then timer.Remove(name) end
	Bag.State[ply] = nil
end)

hook.Add("ShutDown", "SCPF.SCPBag.Shutdown", function()
	for ply in pairs(Bag.State) do
		if IsValid(ply) then
			local name = timerName(ply)
			if timer.Exists(name) then timer.Remove(name) end
			ply:SetNWBool("SCPF.Bagged", false)
		end
	end
	Bag.State = {}
end)

log.Info("SCP-096 bag ready")
