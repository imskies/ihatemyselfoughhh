--[[----------------------------------------------------------------------------
    tests/support.lua -- the `check*` helpers the standalone specs share
    ----------------------------------------------------------------------------
    Those specs read as a list of assertions with a label first:
        checkEqual("departments: rank name lookup", actual, expected)
    This file provides them and keeps a pass/fail tally the runner can read.
-----------------------------------------------------------------------------]]

local Support = { passed = 0, failed = 0, failures = {} }

local function report(ok, label, detail)
	if ok then
		Support.passed = Support.passed + 1
		return true
	end
	Support.failed = Support.failed + 1
	local message = "FAIL: " .. tostring(label) .. (detail and (" -- " .. detail) or "")
	io.write(message, "\n")
	Support.failures[#Support.failures + 1] = message
	return false
end

function checkTruthy(label, value)
	return report(value and true or false, label,
		value and nil or ("expected truthy, got " .. tostring(value)))
end

function checkFalsy(label, value)
	return report(not value, label,
		value and ("expected falsy, got " .. tostring(value)) or nil)
end

function checkEqual(label, actual, expected)
	return report(actual == expected, label,
		("expected %q, got %q"):format(tostring(expected), tostring(actual)))
end

function checkNotEqual(label, actual, unexpected)
	return report(actual ~= unexpected, label,
		("did not expect %q"):format(tostring(unexpected)))
end

function checkNear(label, actual, expected, tolerance)
	tolerance = tolerance or 0.0001
	local ok = type(actual) == "number" and math.abs(actual - expected) <= tolerance
	return report(ok, label, ("expected %s +/- %s, got %s"):format(
		tostring(expected), tostring(tolerance), tostring(actual)))
end

function checkContains(label, haystack, needle)
	if type(haystack) == "string" then
		return report(haystack:find(needle, 1, true) ~= nil, label,
			("%q not found"):format(tostring(needle)))
	end
	for _, value in ipairs(haystack or {}) do
		if value == needle then return report(true, label) end
	end
	return report(false, label, ("%q not found"):format(tostring(needle)))
end

function checkNoErrors(label, fn)
	local ok, err = pcall(fn)
	return report(ok, label, ok and nil or tostring(err))
end

--- Prints the tally and exits non-zero on failure, for specs run standalone.
function Support.Finish(name)
	io.write(("%s: %d passed, %d failed\n"):format(name or "spec", Support.passed, Support.failed))
	os.exit(Support.failed == 0 and 0 or 1)
end

return Support
