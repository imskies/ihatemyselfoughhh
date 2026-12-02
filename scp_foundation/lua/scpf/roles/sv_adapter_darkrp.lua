--[[----------------------------------------------------------------------------
    SCPF | roles.adapter.darkrp -- optional DarkRP bridge
    ----------------------------------------------------------------------------
    The reference server ran on DarkRP, so the new framework has to be able to
    live next to it without a fork. This adapter is the only file that knows
    DarkRP exists.

    Contract:
      * never edit, include or monkey-patch DarkRP core files
      * use only the public `DarkRP.createJob` / `DarkRP.createCategory` API
      * every call is pcall-guarded: a DarkRP version change disables the
        adapter, it does not take the framework down
      * if DarkRP is absent, or the backend is "native", the native team system
        in sv_roles.lua stays in charge and this file does nothing

    Verification limit: DarkRP is not installed in this workspace, so the calls
    below are checked for shape against the documented API, not executed against
    a live DarkRP. `scpf_status` reports which backend actually won.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Roles and SCPF.Roles.Backend then return end

_G.SCPF = _G.SCPF or {}
if not SCPF.Roles then return end

local Roles = SCPF.Roles
local log = SCPF.Log.Child("roles.darkrp")

local function cfg(id, fallback)
	return SCPF.Config.GetOr(id, fallback)
end

--- @return boolean
local function hasDarkRP()
	return type(DarkRP) == "table" and type(DarkRP.createJob) == "function"
end

--- Resolves the configured backend against what is actually installed.
--- @return string "native"|"darkrp", string reason
function Roles.ResolveBackend()
	local configured = tostring(cfg("scpf.roles.backend", "auto") or "auto")

	if configured == "native" then
		return "native", "configured native"
	end

	if not hasDarkRP() then
		if configured == "darkrp" then
			log.Warn("backend is 'darkrp' but DarkRP is not installed; using native teams")
		end
		return "native", "DarkRP not detected"
	end

	return "darkrp", "DarkRP detected"
end

--------------------------------------------------------------------------
-- Registration
--------------------------------------------------------------------------

local function categoryFor(departmentId)
	if not SCPF.Departments then return nil end
	local department = SCPF.Departments.Get(departmentId)
	if not department then return nil end

	local ok = pcall(function()
		DarkRP.createCategory({
			name = department.name,
			categorises = "jobs",
			startExpanded = true,
			color = Color(department.colour[1], department.colour[2], department.colour[3]),
			sortOrder = (SCPF.Departments.GetIndex(departmentId) or 50) * 10,
		})
	end)

	if not ok then
		log.Warn("DarkRP.createCategory failed for %s", departmentId)
	end

	return department.name
end

--- Creates DarkRP jobs for every SCPF role and points Roles.TeamIndex at the
--- team ids DarkRP assigned, so the rest of the framework keeps working.
--- @return number created
function Roles.RegisterDarkRPJobs()
	local created = 0
	local categories = {}

	for _, role in ipairs(Roles.GetAll()) do
		local category = categories[role.department]
		if category == nil then
			category = categoryFor(role.department) or "SCP Foundation"
			categories[role.department] = category
		end

		local payload = {
			color = Color(role.colour[1], role.colour[2], role.colour[3]),
			model = role.model,
			description = role.description,
			weapons = role.loadout,
			command = role.id,
			max = role.limit,
			salary = role.salary,
			admin = role.adminOnly and 1 or 0,
			vote = false,
			hasLicense = false,
			candemote = false,
			category = category,
			-- A role that is an SCP instance must never be treated as a normal
			-- Foundation job by other DarkRP addons.
			PlayerSpawn = nil,
		}

		local ok, teamIndex = pcall(DarkRP.createJob, role.name, payload)

		if ok and type(teamIndex) == "number" then
			Roles.TeamIndex[role.id] = teamIndex
			Roles.TeamToRole[teamIndex] = role.id
			created = created + 1
		else
			log.Warn("DarkRP.createJob failed for %s: %s", role.id, tostring(teamIndex))
		end
	end

	return created
end

--------------------------------------------------------------------------
-- Boot
--------------------------------------------------------------------------

local backend, reason = Roles.ResolveBackend()
Roles.Backend = backend
Roles.BackendReason = reason

if backend == "darkrp" then
	local count = Roles.RegisterDarkRPJobs()
	log.Info("DarkRP backend active (%d jobs registered) -- %s", count, reason)
else
	log.Info("native team backend active -- %s", reason)
end
