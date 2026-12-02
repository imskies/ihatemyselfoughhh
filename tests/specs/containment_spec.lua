--[[ Spec: containment registry, state guards and observation geometry. ]]

local here = (arg and arg[0]) or "tests/specs/containment_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

--------------------------------------------------------------------------
-- Minimal engine surface
--------------------------------------------------------------------------
SERVER, CLIENT = false, false

local function makeVector(x, y, z)
	return {
		x = x or 0, y = y or 0, z = z or 0,
		Distance = function(self, other)
			local dx, dy, dz = self.x - other.x, self.y - other.y, self.z - other.z
			return math.sqrt(dx * dx + dy * dy + dz * dz)
		end,
	}
end

local function makeAngle(p, y)
	return { p = p or 0, y = y or 0, r = 0 }
end

_G.Vector = makeVector
_G.Angle = makeAngle
_G.IsValid = function(ent) return ent ~= nil and ent.valid ~= false end
_G.TEAM_SPECTATOR = 1
_G.hook = { Add = function() end, Run = function() end, Remove = function() end }
_G.player = { GetAll = function() return {} end }

_G.SCPF = {
	Log = { Child = function() return { Debug = function() end, Info = function() end,
		Warn = function() end, Error = function() end } end },
	Util = { UnixTime = os.time },
	Net = { Register = function(id, def) _G.__registered = _G.__registered or {}; _G.__registered[id] = def end },
	Roles = { Get = function() return nil end },
}

dofile(root .. "scp_foundation/lua/scpf/containment/sh_containment.lua")

local C = SCPF.Containment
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

local function near(name, actual, expected, tolerance)
	check(name, type(actual) == "number" and math.abs(actual - expected) <= (tolerance or 0.001),
		("expected %.4f, got %s"):format(expected, tostring(actual)))
end

--------------------------------------------------------------------------
-- Registry validation
--------------------------------------------------------------------------
local ok, clean, err = C.ValidateDefinition({
	id = "999", name = "SCP-999", class = "safe", roleId = "scp999",
	chamber = "scp999_chamber", recontain = "staff", description = "Test blob.",
})
check("valid definition accepted", ok == true, tostring(err))
eq("clean id", clean and clean.id, "999")
eq("clean class", clean and clean.class, "safe")
eq("clean recontain", clean and clean.recontain, "staff")

ok = C.ValidateDefinition({ id = "999", name = "X", class = "thaumiel", roleId = "scp999" })
check("bad class rejected", ok == false)
ok = C.ValidateDefinition({ id = "bad id", name = "Bad", class = "safe", roleId = "scpbad" })
check("bad id rejected", ok == false)
ok = C.ValidateDefinition({ id = "999", name = "X", class = "safe", roleId = "9bad" })
check("bad roleId rejected", ok == false)
ok = C.ValidateDefinition("nope")
check("non-table rejected", ok == false)

--------------------------------------------------------------------------
-- Built-in definitions
--------------------------------------------------------------------------
check("173 registered", C.Get("173") ~= nil)
check("096 registered", C.Get("096") ~= nil)
eq("173 is euclid", C.Get("173").class, "euclid")
eq("173 role", C.Get("173").roleId, "scp173")
eq("096 recontain method", C.Get("096").recontain, "mtf")
eq("two definitions", #C.GetAll(), 2)

ok, err = C.RegisterSCP({ id = "173", name = "dupe", class = "safe", roleId = "x" })
check("duplicate rejected", ok == false)
check("duplicate explains", type(err) == "string")

--------------------------------------------------------------------------
-- State guards
--------------------------------------------------------------------------
eq("173 starts contained", C.GetState("173"), "contained")
eq("no breaches yet", #C.GetBreached(), 0)
check("AnyBreached false", C.AnyBreached() == false)

ok, err = C.CanTransition("173", "breached")
check("contained -> breached allowed", ok == true, tostring(err))
ok = C.CanTransition("173", "contained")
check("contained -> contained rejected", ok == false)
ok = C.CanTransition("999", "breached")
check("unknown scp rejected", ok == false)
ok = C.CanTransition("173", "exploded")
check("invalid state rejected", ok == false)

C.SetState("173", "breached", { by = "tester", reason = "unit test", at = 100 })
eq("173 breached", C.GetState("173"), "breached")
check("AnyBreached true", C.AnyBreached() == true)
eq("breached list has one", #C.GetBreached(), 1)
eq("breached list entry", C.GetBreached()[1], "173")
eq("state stored by", C.States["173"].by, "tester")

C.SetState("173", "contained", { at = 200 })
eq("173 contained again", C.GetState("173"), "contained")
check("AnyBreached false again", C.AnyBreached() == false)

--------------------------------------------------------------------------
-- Observation geometry (pure)
--------------------------------------------------------------------------
-- Looking along +X (yaw 0, pitch 0).
near("target straight ahead", C.ObservationDot(0, 0, 0, 0, 0, 100, 0, 0), 1)
near("target directly behind", C.ObservationDot(0, 0, 0, 0, 0, -100, 0, 0), -1)
near("target at 90 degrees", C.ObservationDot(0, 0, 0, 0, 0, 0, 100, 0), 0)
near("target at 45 degrees", C.ObservationDot(0, 0, 0, 0, 0, 100, 100, 0), math.cos(math.rad(45)))
near("looking up at target above", C.ObservationDot(0, 0, 0, 0, -90, 0, 0, 100), 1)
near("looking down at target below", C.ObservationDot(0, 0, 0, 0, 90, 0, 0, -100), 1)
near("zero distance is a hit", C.ObservationDot(0, 0, 0, 0, 0, 0, 0, 0), 1)

--------------------------------------------------------------------------
-- IsObserved with fake players
--------------------------------------------------------------------------
-- Occlusion is an engine trace. `Player:Visible` does not exist in Garry's Mod,
-- so the old fake implemented a method the real game never had and the real
-- implementation silently skipped the check. Model the wall in TraceLine.
local wall = false
_G.IsValid = function(value) return value ~= nil end
_G.util = {
	TraceLine = function()
		return { Hit = wall, Entity = { wall = true } }
	end,
}

local function fakePlayer(x, y, z, yaw, pitch)
	local ply = { valid = true }
	function ply:GetPos() return makeVector(x, y, z) end
	function ply:EyePos() return makeVector(x, y, z) end
	function ply:EyeAngles() return makeAngle(pitch, yaw) end
	return ply
end

local target = { valid = true, GetPos = function() return makeVector(200, 0, 0) end }

local observer = fakePlayer(0, 0, 0, 0, 0)
check("observed when aimed at", C.IsObserved(observer, target, 100, 1500) == true)

local behind = fakePlayer(0, 0, 0, 180, 0)
check("not observed when facing away", C.IsObserved(behind, target, 100, 1500) == false)

local blocked = fakePlayer(0, 0, 0, 0, 0)
wall = true
check("not observed through a wall", C.IsObserved(blocked, target, 100, 1500) == false)
wall = false

local far = fakePlayer(0, 0, 0, 0, 0)
check("not observed out of range", C.IsObserved(far, target, 100, 100) == false)

local wide = fakePlayer(0, 0, 0, 45, 0, true)
check("not observed outside narrow cone", C.IsObserved(wide, target, 30, 1500) == false)
check("observed inside wide cone", C.IsObserved(wide, target, 120, 1500) == true)

check("invalid observer is not observing", C.IsObserved(nil, target, 100, 1500) == false)
check("invalid target is not observed", C.IsObserved(observer, nil, 100, 1500) == false)

--------------------------------------------------------------------------
-- Network contract
--------------------------------------------------------------------------
check("public message registered", _G.__registered["scpf.containment.public"] ~= nil)
check("staff message registered", _G.__registered["scpf.containment.state"] ~= nil)
eq("public message is s2c", _G.__registered["scpf.containment.public"].direction, "s2c")

print(("containment_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
