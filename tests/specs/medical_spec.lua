--[[ Spec: the pure medical state machine (shared/medical/sh_medical.lua). ]]

local here = (arg and arg[0]) or "tests/specs/medical_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

_G.SCPF = {}

dofile(root .. "scp_foundation/lua/scpf/medical/sh_medical.lua")

local M = SCPF.Medical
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
	check(name, actual == expected, ("expected %q, got %q"):format(tostring(expected), tostring(actual)))
end

--------------------------------------------------------------------------
-- States and predicates
--------------------------------------------------------------------------

check("states are strings", type(M.States.HEALTHY) == "string")
check("healthy is a valid state", M.IsState(M.States.HEALTHY))
check("bogus is not a state", not M.IsState("bogus"))

check("injured is treatable", M.CanTreat(M.States.INJURED))
check("healthy is not treatable", not M.CanTreat(M.States.HEALTHY))
check("downed is not treatable", not M.CanTreat(M.States.DOWNED))
check("downed is revivable", M.CanRevive(M.States.DOWNED))
check("injured is not revivable", not M.CanRevive(M.States.INJURED))
check("downed predicate", M.IsDowned(M.States.DOWNED))
check("dead predicate", not M.IsDowned(M.States.DEAD))
check("dead is not alive", not M.IsAlive(M.States.DEAD))
check("downed is alive", M.IsAlive(M.States.DOWNED))

--------------------------------------------------------------------------
-- Transitions
--------------------------------------------------------------------------

local nextState, reason = M.Transition("healthy", "damage")
eq("healthy + damage -> injured", nextState, "injured")
check("damage reason", reason ~= nil)

eq("injured + damage stays injured", (M.Transition("injured", "damage")), "injured")
eq("injured + heal -> healthy", (M.Transition("injured", "heal")), "healthy")
eq("healthy + heal stays healthy", (M.Transition("healthy", "heal")), "healthy")
eq("injured + down -> downed", (M.Transition("injured", "down")), "downed")
eq("downed + down stays downed", (M.Transition("downed", "down")), "downed")
eq("downed + revive -> injured", (M.Transition("downed", "revive")), "injured")
eq("injured + revive stays injured", (M.Transition("injured", "revive")), "injured")
eq("dead + revive stays dead", (M.Transition("dead", "revive")), "dead")
eq("dead + damage stays dead", (M.Transition("dead", "damage")), "dead")

local unknownState, unknownReason = M.Transition("zombie", "damage")
eq("unknown state normalises to healthy", unknownState, "healthy")
check("unknown state gives a reason", unknownReason ~= nil)

local sameState = M.Transition("healthy", "explode")
eq("unknown event keeps the state", sameState, "healthy")

--------------------------------------------------------------------------
-- Revive window
--------------------------------------------------------------------------

eq("full window", M.ReviveTime(100, 100, 30), 30)
eq("halfway", M.ReviveTime(100, 115, 30), 15)
eq("expired clamps to zero", M.ReviveTime(100, 140, 30), 0)
eq("negative window", M.ReviveTime(100, 90, 0), 0)
eq("nil downedAt", M.ReviveTime(nil, 10, 30), 0)
eq("nil window", M.ReviveTime(10, 20, nil), 0)

--------------------------------------------------------------------------
-- Display mapping
--------------------------------------------------------------------------

eq("healthy int", M.StateToInt("healthy"), 0)
eq("injured int", M.StateToInt("injured"), 1)
eq("downed int", M.StateToInt("downed"), 2)
eq("dead int", M.StateToInt("dead"), 3)
eq("unknown int", M.StateToInt("zombie"), -1)
eq("int back to state", M.IntToState(2), "downed")
eq("bad int falls back to healthy", M.IntToState("nope"), "healthy")
eq("label", M.Label("downed"), "Downed")

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
