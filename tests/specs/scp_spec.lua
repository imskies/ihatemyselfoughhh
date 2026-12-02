--[[ Spec: SCP-173 / SCP-096 decision helpers, loaded without a live engine. ]]

local here = (arg and arg[0]) or "tests/specs/scp_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

SERVER, CLIENT = true, false
_G.TEAM_SPECTATOR = 1
_G.IsValid = function(ent) return ent ~= nil and ent.valid ~= false end
_G.CurTime = function() return _G.__now or 0 end
_G.player = { GetAll = function() return {} end }
_G.hook = { Add = function() end, Run = function() end, Remove = function() end }
_G.timer = {
	Create = function() end, Remove = function() end,
	Exists = function() return false end, Simple = function() end,
}
_G.SCPF = {
	Log = { Child = function() return { Debug = function() end, Info = function() end,
		Warn = function() end, Error = function() end } end },
	Util = { PlayerName = function() return "player" end },
	Config = { Get = function() return nil end },
	Containment = { IsBreached = function() return false end, IsObserved = function() return false end },
	Roles = { GetPlayerRole = function() return nil end },
}

dofile(root .. "scp_foundation/lua/scpf/scp/sv_scp_base.lua")
dofile(root .. "scp_foundation/lua/scpf/scp/sv_scp_173.lua")
dofile(root .. "scp_foundation/lua/scpf/scp/sv_scp_096.lua")

local S173, S096 = SCPF.SCP173, SCPF.SCP096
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

--------------------------------------------------------------------------
-- SCP-173
--------------------------------------------------------------------------
check("base loaded", SCPF.SCPBase ~= nil)
check("module loaded", S173 ~= nil)
eq("role id", S173.ROLE_ID, "scp173")
eq("scp id", S173.SCP_ID, "173")
eq("base names the timer", S173.TIMER, "SCPF.SCP173.Tick")
check("base provides the kill path", type(S173.KillNearby) == "function")
check("base provides observer scanning", type(S096.FindObserver) == "function")
check("base provides lifecycle tracking", type(S096.TrackPlayer) == "function")
check("base provides the speed primitives", type(S173.SetSpeeds) == "function" and type(S173.SetFlag) == "function")

check("freezes with one observer", S173.ShouldFreeze(1) == true)
check("freezes with many observers", S173.ShouldFreeze(4) == true)
check("moves with no observers", S173.ShouldFreeze(0) == false)
check("nil observer count is safe", S173.ShouldFreeze(nil) == false)

local CanKill = SCPF.SCPBase.CanKill
check("kills at zero distance", CanKill(0, 90) == true)
check("kills at exact range", CanKill(90, 90) == true)
check("does not kill past range", CanKill(90.1, 90) == false)
check("rejects nil distance", CanKill(nil, 90) == false)
check("rejects NaN distance", CanKill(0 / 0, 90) == false)

--------------------------------------------------------------------------
-- SCP-096
--------------------------------------------------------------------------
check("module loaded", S096 ~= nil)
eq("role id", S096.ROLE_ID, "scp096")
eq("scp id", S096.SCP_ID, "096")

check("sighting straight on", S096.IsSighting(1.0, 100, 45, 3000) == true)
check("sighting at edge", S096.IsSighting(math.cos(math.rad(22.5)), 100, 45, 3000) == true)
check("no sighting outside cone", S096.IsSighting(math.cos(math.rad(40)), 100, 45, 3000) == false)
check("no sighting beyond range", S096.IsSighting(1.0, 4000, 45, 3000) == false)
check("no sighting behind", S096.IsSighting(-1.0, 100, 45, 3000) == false)
check("rejects NaN dot", S096.IsSighting(0 / 0, 100, 45, 3000) == false)
check("rejects nil", S096.IsSighting(nil, 100, 45, 3000) == false)

check("enraged before expiry", S096.ShouldEnrage(100, 50) == true)
check("calm at expiry", S096.ShouldEnrage(100, 100) == false)
check("calm after expiry", S096.ShouldEnrage(100, 150) == false)
check("zero expiry is calm", S096.ShouldEnrage(0, 0) == false)
check("nil expiry is calm", S096.ShouldEnrage(nil, 10) == false)

eq("remaining before expiry", S096.EnrageRemaining(100, 40), 60)
eq("remaining clamped at zero", S096.EnrageRemaining(100, 140), 0)
eq("remaining with nil", S096.EnrageRemaining(nil, 0), 0)

print(("scp_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
