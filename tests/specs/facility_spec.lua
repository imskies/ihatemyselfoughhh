--[[ Spec: facility alert data, ordering and client cache (pure, no engine). ]]

local here = (arg and arg[0]) or "tests/specs/facility_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

--------------------------------------------------------------------------
-- Minimal engine surface the shared module touches at load time
--------------------------------------------------------------------------
SERVER, CLIENT = false, false
_G.SCPF = {
	Log = { Child = function() return { Debug = function() end, Info = function() end,
		Warn = function() end, Error = function() end } end },
	Util = {
		UnixTime = os.time,
		SanitizeString = function(v, n) return tostring(v or ""):sub(1, n or 256) end,
	},
	Config = { Get = function() return nil end },
	Net = { Register = function(id, def) _G.__registered = _G.__registered or {}; _G.__registered[id] = def end },
}
hook = { Add = function() end, Run = function() end, Remove = function() end }

dofile(root .. "scp_foundation/lua/scpf/facility/sh_facility.lua")

local F = SCPF.Facility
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
-- Level data integrity
--------------------------------------------------------------------------
eq("four alert levels", #F.Order, 4)
eq("default is green", F.Default, "green")
eq("current starts green", F.GetAlert(), "green")

for index, id in ipairs(F.Order) do
	local def = F.Get(id)
	check("level " .. id .. " exists", def ~= nil)
	if def then
		eq("level " .. id .. " id matches", def.id, id)
		eq("level " .. id .. " order", def.order, index)
		check("level " .. id .. " has label", type(def.label) == "string" and #def.label > 2)
		check("level " .. id .. " has description", type(def.description) == "string" and #def.description > 4)
		check("level " .. id .. " colour has rgba",
			type(def.color) == "table" and #def.color == 4)
	end
end

--------------------------------------------------------------------------
-- Validation
--------------------------------------------------------------------------
local ok, canonical = F.ValidateAlert("red")
check("red accepted", ok == true)
eq("red canonical", canonical, "red")

ok, canonical = F.ValidateAlert("Code Red")
check("'Code Red' accepted", ok == true)
eq("'Code Red' canonical", canonical, "red")

ok, canonical = F.ValidateAlert("  BLACK  ")
check("whitespace tolerated", ok == true)
eq("BLACK canonical", canonical, "black")

ok, canonical, err = F.ValidateAlert("purple")
check("purple rejected", ok == false)
check("purple has no canonical", canonical == nil)
check("purple explains itself", type(err) == "string" and #err > 5)

ok = F.ValidateAlert(nil)
check("nil rejected", ok == false)
ok = F.ValidateAlert(42)
check("number rejected", ok == false)

--------------------------------------------------------------------------
-- Ordering
--------------------------------------------------------------------------
eq("red outranks yellow", F.Higher("yellow", "red"), "red")
eq("black outranks red", F.Higher("black", "red"), "black")
eq("green loses to yellow", F.Higher("green", "yellow"), "yellow")
eq("unknown falls back", F.Higher("nonsense", "yellow"), "yellow")
check("red at least yellow", F.AtLeast("red", "yellow") == true)
check("green not at least yellow", F.AtLeast("green", "yellow") == false)
check("yellow at least yellow", F.AtLeast("yellow", "yellow") == true)

--------------------------------------------------------------------------
-- Client cache
--------------------------------------------------------------------------
eq("set local black", F.SetLocalAlert("black", "test"), true)
eq("cached black", F.GetAlert(), "black")
eq("definition follows cache", F.GetDefinition().id, "black")
eq("reason cached", F.Reason, "test")
eq("bad local alert rejected", F.SetLocalAlert("nope"), false)
eq("cache unchanged after bad set", F.GetAlert(), "black")

local colour = F.Color("red")
check("colour helper returns rgba", type(colour) == "table" and #colour == 4)

--------------------------------------------------------------------------
-- Network contract was registered
--------------------------------------------------------------------------
check("registered scpf.facility.alert", _G.__registered ~= nil and _G.__registered["scpf.facility.alert"] ~= nil)
local def = _G.__registered and _G.__registered["scpf.facility.alert"]
check("alert message is s2c", def and def.direction == "s2c")
check("alert field is required", def and def.fields and def.fields.alert and def.fields.alert.required == true)
check("alert field is bounded", def and def.fields and def.fields.alert.maxLen == 16)

print(("facility_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
