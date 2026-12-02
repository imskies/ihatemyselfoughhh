--[[ tests/assert.lua -- assertions that fail loudly and readably. ]]

local A = {}
local failures = 0

local function fail(message, level)
	failures = failures + 1
	error(message, (level or 1) + 1)
end

function A.truthy(value, message)
	if not value then fail(message or ("expected a truthy value, got " .. tostring(value))) end
	return value
end

function A.falsy(value, message)
	if value then fail(message or ("expected a falsy value, got " .. tostring(value))) end
	return value
end

function A.equal(actual, expected, message)
	if actual ~= expected then
		fail((message or "values differ") .. (": expected %q, got %q"):format(tostring(expected), tostring(actual)))
	end
	return actual
end

function A.notEqual(actual, unexpected, message)
	if actual == unexpected then
		fail((message or "values should differ") .. (": both were %q"):format(tostring(actual)))
	end
end

function A.near(actual, expected, tolerance, message)
	tolerance = tolerance or 0.0001
	if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
		fail((message or "numbers differ") .. (": expected %s +/- %s, got %s")
			:format(tostring(expected), tostring(tolerance), tostring(actual)))
	end
end

function A.contains(haystack, needle, message)
	if type(haystack) == "string" then
		if not haystack:find(needle, 1, true) then
			fail((message or "string does not contain") .. (": %q not in %q"):format(needle, haystack))
		end
		return
	end
	for _, value in ipairs(haystack or {}) do
		if value == needle then return end
	end
	fail((message or "table does not contain") .. ": " .. tostring(needle))
end

function A.notContains(haystack, needle, message)
	if type(haystack) == "string" then
		if haystack:find(needle, 1, true) then
			fail((message or "string should not contain") .. ": " .. tostring(needle))
		end
		return
	end
	for _, value in ipairs(haystack or {}) do
		if value == needle then
			fail((message or "table should not contain") .. ": " .. tostring(needle))
		end
	end
end

function A.inRange(value, low, high, message)
	if type(value) ~= "number" or value < low or value > high then
		fail((message or "value out of range") .. (": %s not in [%s, %s]")
			:format(tostring(value), tostring(low), tostring(high)))
	end
end

function A.errors(fn, message)
	local ok = pcall(fn)
	if ok then fail(message or "expected the function to error") end
end

function A.noErrors(fn, message)
	local ok, err = pcall(fn)
	if not ok then fail((message or "unexpected error") .. ": " .. tostring(err)) end
end

function A.failures()
	return failures
end

A.fail = fail

return A
