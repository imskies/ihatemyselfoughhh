--[[ Spec: SCP-096 bag roll, eligibility and lifetime, without a live engine. ]]

local here = (arg and arg[0]) or "tests/specs/bag_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

SERVER, CLIENT = true, false
_G.__now = 100
_G.CurTime = function() return _G.__now end
_G.IsValid = function(ent) return ent ~= nil and ent.valid ~= false end
_G.HUD_PRINTCENTER = 4
_G.hook = { Add = function() end, Run = function() end, Remove = function() end }
_G.timer = {
	Exists = function() return false end,
	Create = function() end,
	Remove = function() end,
	Simple = function() end,
}

local audit = {}
local config = {}
local notify = {}

local function pos(x)
	return {
		x = x or 0,
		Distance = function(self, other) return math.abs(self.x - (other and other.x or 0)) end,
	}
end

local function player(role, opts)
	opts = opts or {}
	local ply = {
		role = role,
		enraged = opts.enraged == true,
		alive = opts.alive ~= false,
		x = opts.x or 0,
		id = opts.id or 1,
		valid = true,
		bag = nil,
	}
	function ply:IsPlayer() return true end
	function ply:Alive() return self.alive end
	function ply:GetPos() return pos(self.x) end
	function ply:SetNWBool(_, value) self.bag = value end
	function ply:SteamID64() return "7656119800000000" .. tostring(self.id) end
	function ply:UserID() return self.id end
	function ply:PrintMessage(_, text) notify[#notify + 1] = { ply = self, text = text } end
	return ply
end

_G.SCPF = {
	Log = { Child = function()
		return { Debug = function() end, Info = function() end, Warn = function() end, Error = function() end }
	end },
	Config = {
		GetOr = function(id, fallback)
			local value = config[id]
			if value ~= nil then return value end
			return fallback
		end,
	},
	Roles = {
		GetPlayerRole = function(ply) return ply and ply.role or nil end,
	},
	SCP096 = {
		IsEnraged = function(ply) return ply and ply.enraged == true end,
	},
	Audit = {
		Write = function(actor, action, target, detail)
			audit[#audit + 1] = { actor = actor, action = action, target = target, detail = detail }
		end,
	},
}

dofile(root .. "scp_foundation/lua/scpf/scp/sv_scp_bag.lua")

local Bag = SCPF.SCPBag
local passed, failed = 0, 0

local function check(name, cond, extra)
	if cond then
		passed = passed + 1
	else
		failed = failed + 1
		io.write(("FAIL %s%s\n"):format(name, extra and (" -- " .. extra) or ""))
	end
end

local function eq(name, actual, expected)
	check(name, actual == expected, ("expected %s, got %s"):format(tostring(expected), tostring(actual)))
end

check("module loaded", Bag ~= nil)
check("roll exists", type(Bag.Roll) == "function")
check("canbag exists", type(Bag.CanBag) == "function")

--------------------------------------------------------------------------
-- Pure roll
--------------------------------------------------------------------------
eq("chance 0 never bags", Bag.Roll(0, 0), false)
eq("chance 1 always bags", Bag.Roll(1, 0.999), true)
eq("roll below chance bags", Bag.Roll(0.5, 0.49), true)
eq("roll at chance fails", Bag.Roll(0.5, 0.5), false)
eq("nil chance fails", Bag.Roll(nil), false)
eq("negative chance fails", Bag.Roll(-1, 0), false)
eq("chance 1 ignores bad roll", Bag.Roll(1, "x"), true)

--------------------------------------------------------------------------
-- Eligibility
--------------------------------------------------------------------------
local actor = player("security_guard", { id = 1 })
local target = player("scp096", { id = 2, x = 10 })
check("docile 096 in reach can be bagged", Bag.CanBag(actor, target))

local selfTarget = player("scp096", { id = 3 })
eq("self bag refused", select(2, Bag.CanBag(selfTarget, selfTarget)), "You cannot bag yourself.")

local wrong = player("dclass", { id = 4 })
eq("wrong role refused", select(2, Bag.CanBag(actor, wrong)), "That is not SCP-096.")

local enraged = player("scp096", { id = 5, enraged = true })
eq("enraged refused", select(2, Bag.CanBag(actor, enraged)), "SCP-096 is enraged. Get away.")

local far = player("scp096", { id = 6, x = 500 })
eq("out of range refused", select(2, Bag.CanBag(actor, far)), "You are too far away.")

local dead = player("scp096", { id = 7, alive = false })
eq("dead target refused", select(2, Bag.CanBag(actor, dead)), "The subject is already dead.")

check("nil target refused", not Bag.CanBag(actor, nil))

--------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------
Bag.State = {}
eq("not bagged initially", Bag.IsBagged(target), false)
check("apply bag", Bag.SetBagged(target, 0, actor))
eq("bagged after apply", Bag.IsBagged(target), true)
eq("client flag set", target.bag, true)
check("apply reports remaining 0 (permanent)", Bag.GetRemaining(target) == 0)

Bag.RemoveBag(target, "test")
eq("removed", Bag.IsBagged(target), false)
eq("client flag cleared", target.bag, false)

Bag.State = {}
Bag.SetBagged(target, 10, actor)
_G.__now = _G.__now + 11
eq("timed bag expires", Bag.IsBagged(target), false)

--------------------------------------------------------------------------
-- Attempt and audit
--------------------------------------------------------------------------
Bag.State = {}
config["scpf.scp096.bag_chance"] = 0
local failedAttempt = Bag.Attempt(actor, target)
eq("chance 0 attempt fails", failedAttempt, false)
eq("bag not applied on failure", Bag.IsBagged(target), false)
check("failure audited", (function()
	for _, row in ipairs(audit) do
		if row.action == "scp096.bag.failed" then return true end
	end
	return false
end)())

audit = {}
config["scpf.scp096.bag_chance"] = 1
local ok = Bag.Attempt(actor, target)
eq("chance 1 attempt succeeds", ok, true)
eq("bag applied on success", Bag.IsBagged(target), true)
check("success audited", (function()
	for _, row in ipairs(audit) do
		if row.action == "scp096.bag" or row.action == "scp096.bag.apply" then return true end
	end
	return false
end)())
check("player was notified", #notify > 0)

Bag.RemoveBag(target, "test cleanup")

print(("bag_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
