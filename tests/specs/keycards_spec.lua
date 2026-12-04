--[[ Spec: keycard level parsing and the access decision (pure shared module). ]]

local here = (arg and arg[0]) or "tests/specs/keycards_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

_G.SCPF = {}
dofile(root .. "scp_foundation/lua/scpf/keycards/sh_keycards.lua")

local K = SCPF.Keycards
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
-- Level parsing
--------------------------------------------------------------------------

local parsed = K.ParseLevels("1, 3,5,3")
eq("three unique levels", #parsed, 3)
eq("sorted first", parsed[1], 1)
eq("sorted second", parsed[2], 3)
eq("sorted third", parsed[3], 5)

local tableParsed = K.ParseLevels({ 5, 2, 2, 6 })
eq("table parsed", #tableParsed, 3)
eq("table sorted", tableParsed[1], 2)

local single = K.ParseLevels(3)
eq("single number", #single, 1)
eq("single value", single[1], 3)

local invalid = K.ParseLevels("0, 7, 99, -1, x, 2.5")
eq("invalid values dropped", #invalid, 0)

local omni = K.ParseLevels("6")
eq("omni kept", omni[1], 6)

--------------------------------------------------------------------------
-- Access rule
--------------------------------------------------------------------------

check("required 0 is open", K.CanUse({}, 0))
check("nil required is open", K.CanUse({}, nil))
check("level 3 opens level 2", K.CanUse({ 3 }, 2))
check("level 2 does not open level 3", not K.CanUse({ 2 }, 3))
check("level 1 opens level 1", K.CanUse({ 1 }, 1))
check("omni opens level 5", K.CanUse({ 6 }, 5))
check("empty cards do not open level 1", not K.CanUse({}, 1))
check("string levels are accepted", K.CanUse("1,4", 3))
check("required above max is refused", not K.CanUse({ 5 }, 7))
check("highest of several wins", K.CanUse({ 1, 4 }, 4))

--------------------------------------------------------------------------
-- Classes and labels
--------------------------------------------------------------------------

eq("class for level 1", K.CardClass(1), "weapon_scpf_keycard_l1")
eq("class for level 5", K.CardClass(5), "weapon_scpf_keycard_l5")
eq("class for omni", K.CardClass(6), "weapon_scpf_keycard_omni")
eq("no class for 0", K.CardClass(0), nil)

eq("level for level 3 class", K.LevelForClass("weapon_scpf_keycard_l3"), 3)
eq("level for omni class", K.LevelForClass("weapon_scpf_keycard_omni"), 6)
eq("unknown class", K.LevelForClass("weapon_crowbar"), nil)
eq("non-string class", K.LevelForClass(nil), nil)

eq("label open", K.RequiredLabel(0), "OPEN")
eq("label level", K.RequiredLabel(4), "LVL 4")
eq("label omni", K.RequiredLabel(6), "OMNI")

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
