--[[----------------------------------------------------------------------------
    Runner for the roles / persistence / character specs.
    Usage: $HOME/bin/lua tests/run_roles_persistence_character.lua
    Exit code 0 = all passed, 1 = at least one failure.
-----------------------------------------------------------------------------]]

local passed, failed = 0, 0
local failures = {}

function check(name, condition, detail)
	if condition then
		passed = passed + 1
	else
		failed = failed + 1
		failures[#failures + 1] = name .. (detail and (" -- " .. tostring(detail)) or "")
		io.write("FAIL  " .. name .. (detail and (" -- " .. tostring(detail)) or "") .. "\n")
	end
end

function checkEqual(name, actual, expected)
	check(name, actual == expected, ("expected %s, got %s"):format(tostring(expected), tostring(actual)))
end

function checkTruthy(name, value, detail)
	check(name, value and true or false, detail)
end

function checkFalsy(name, value, detail)
	check(name, not value, detail)
end

dofile("tests/specs/_prelude.lua")
dofile("tests/specs/roles_spec.lua")
dofile("tests/specs/persistence_spec.lua")
dofile("tests/specs/character_spec.lua")

io.write(("\n%d passed, %d failed\n"):format(passed, failed))
if failed > 0 then
	for i = 1, #failures do io.write("  - " .. failures[i] .. "\n") end
	os.exit(1)
end
