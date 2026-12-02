--[[ Spec: DarkRP adapter executed against a fake DarkRP.

     DarkRP is not installed here, so this is not a live DarkRP test. It does
     execute the adapter's own logic: backend resolution in all three modes,
     category/job registration calls, team-index mapping, one failing job not
     taking the rest down, and the promise that the adapter never writes into
     the DarkRP table it is given.
]]

local here = (arg and arg[0]) or "tests/specs/darkrp_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

--------------------------------------------------------------------------
-- Framework surface
--------------------------------------------------------------------------
local overrides = {}

local function department(name, colour)
	return { name = name, colour = colour }
end

local departments = {
	science = department("Science", { 10, 20, 30 }),
	security = department("Security", { 40, 50, 60 }),
	scp = department("SCP", { 70, 80, 90 }),
}
local departmentIndex = { science = 1, security = 2, scp = 3 }

local function role(id, name, dept, opts)
	opts = opts or {}
	return {
		id = id, name = name, department = dept,
		colour = { 1, 2, 3 }, model = "models/test.mdl", description = "test role",
		loadout = { "weapon_pistol" }, limit = opts.limit or 4,
		salary = opts.salary or 50, adminOnly = opts.adminOnly or false,
	}
end

local roles = {
	role("researcher", "Researcher", "science", { limit = 4, salary = 50 }),
	role("scp173", "SCP-173", "scp", { limit = 1, salary = 0 }),
	role("guard", "Guard", "security", { limit = 6, salary = 60, adminOnly = true }),
}
local byId = {}
for _, def in ipairs(roles) do byId[def.id] = def end

local function log()
	return {
		Debug = function() end, Info = function() end,
		Warn = function() end, Error = function() end,
	}
end

_G.SCPF = {
	Log = { Child = function() return log() end },
	Config = {
		GetOr = function(id, fallback)
			local value = overrides[id]
			if value ~= nil then return value end
			return fallback
		end,
	},
	Roles = {
		GetAll = function() return roles end,
		Get = function(id) return byId[id] end,
		TeamIndex = {},
		TeamToRole = {},
	},
	Departments = {
		Get = function(id) return departments[id] end,
		GetIndex = function(id) return departmentIndex[id] end,
	},
}

_G.Color = function(r, g, b) return { r = r, g = g, b = b } end

local Roles = SCPF.Roles
local adapter = root .. "scp_foundation/lua/scpf/roles/sv_adapter_darkrp.lua"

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

local function resetBackend()
	Roles.Backend = nil
	Roles.BackendReason = nil
	Roles.TeamIndex = {}
	Roles.TeamToRole = {}
end

--------------------------------------------------------------------------
-- No DarkRP: native teams, no calls
--------------------------------------------------------------------------
_G.DarkRP = nil
overrides["scpf.roles.backend"] = "auto"
dofile(adapter)
eq("absent DarkRP resolves native", Roles.Backend, "native")
check("absent DarkRP explains why", tostring(Roles.BackendReason):find("not detected") ~= nil,
	Roles.BackendReason)

--------------------------------------------------------------------------
-- DarkRP present: jobs and categories registered
--------------------------------------------------------------------------
local jobCalls, categoryCalls = {}, {}
local nextTeam = 10

_G.DarkRP = {
	createCategory = function(payload)
		categoryCalls[#categoryCalls + 1] = payload
		return true
	end,
	createJob = function(name, payload)
		jobCalls[#jobCalls + 1] = { name = name, payload = payload }
		if name == "Guard" then error("duplicate job") end
		nextTeam = nextTeam + 1
		return nextTeam
	end,
}

overrides["scpf.roles.backend"] = "darkrp"
resetBackend()
dofile(adapter)

eq("DarkRP resolves the DarkRP backend", Roles.Backend, "darkrp")
eq("every role attempted", #jobCalls, 3)
eq("one category per department", #categoryCalls, 3)
eq("researcher team mapped", Roles.TeamIndex.researcher, 11)
eq("SCP team mapped", Roles.TeamIndex.scp173, 12)
check("failed job is not mapped", Roles.TeamIndex.guard == nil)
eq("reverse map stored", Roles.TeamToRole[11], "researcher")

local first = jobCalls[1] and jobCalls[1].payload or {}
eq("job command is the role id", first.command, "researcher")
eq("job carries the limit", first.max, 4)
eq("job carries the salary", first.salary, 50)
eq("non-admin job is not admin", first.admin, 0)

local last = jobCalls[3] and jobCalls[3].payload or {}
eq("admin role is marked admin", last.admin, 1)

local category = categoryCalls[1] or {}
eq("first category matches the first role's department", category.name, "Science")
eq("second category matches the second role's department", categoryCalls[2] and categoryCalls[2].name, "SCP")
eq("third category matches the third role's department", categoryCalls[3] and categoryCalls[3].name, "Security")
eq("category targets jobs", category.categorises, "jobs")
eq("category colour comes from the department", category.color and category.color.r, 10)
eq("category sort order follows the department index", category.sortOrder, 10)
eq("category starts expanded", category.startExpanded, true)

local darkrpKeys = 0
for _ in pairs(DarkRP) do darkrpKeys = darkrpKeys + 1 end
eq("adapter does not modify the DarkRP table", darkrpKeys, 2)

--------------------------------------------------------------------------
-- Native is honoured even when DarkRP is installed
--------------------------------------------------------------------------
overrides["scpf.roles.backend"] = "native"
resetBackend()
local beforeNative = #jobCalls
dofile(adapter)
eq("configured native wins", Roles.Backend, "native")
eq("native explains itself", Roles.BackendReason, "configured native")
eq("native registers no jobs", #jobCalls, beforeNative)

--------------------------------------------------------------------------
-- Requested DarkRP but not installed: degrade, do not crash
--------------------------------------------------------------------------
_G.DarkRP = nil
overrides["scpf.roles.backend"] = "darkrp"
resetBackend()
dofile(adapter)
eq("missing DarkRP falls back to native", Roles.Backend, "native")
check("missing DarkRP is reported", tostring(Roles.BackendReason):find("not detected") ~= nil,
	Roles.BackendReason)

print(("darkrp_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
