--[[----------------------------------------------------------------------------
    SCPF | roles.departments -- department definitions (data only)
    ----------------------------------------------------------------------------
    Departments are the stable half of the role model: a department owns ranks,
    colour and identity, while a role (jobs) owns the spawn kit. Keeping them
    apart is what stops the classic DarkRP problem of 161 flat jobs with no way
    to answer "who is senior to whom, and what may they open".

    Evidence for the names below: reference `darkrp_modification` job commands
    (fnd, dclass, istcadet/istguard, gensectrainee..gensecchiefwarden, ntf*),
    `darkrp_customthings/categories.lua` category names (GENSEC, NINE-TAILED FOX,
    Upsilon-11, XI-13, RED RIGHT HAND, RESEARCH AGENCY, MEDICAL STAFF, SITE
    COMMAND, SCP), and `docs/recon/atlas-systems.md`.

    Server owners override `SCPF.Departments.Definitions` in their own addon;
    nothing here is referenced by index, only by `id`.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Departments then return end

_G.SCPF = _G.SCPF or {}

local Departments = {}
SCPF.Departments = Departments

--- Ordered list: index is the UI sort order and the "seniority group" for
--- cross-department comparisons. Colour is {r,g,b} 0-255 to stay engine-free.
Departments.Definitions = {
	{
		id = "dclass",
		name = "Class-D Personnel",
		colour = { 214, 122, 32 },
		description = "Expendable test subjects. The entry role for new players.",
		ranks = { "Class-D" },
	},
	{
		id = "security",
		name = "General Security Department",
		colour = { 96, 148, 220 },
		description = "Site security: D-Block control, escorts, checkpoints, permits.",
		ranks = { "Cadet", "Guard", "Senior Guard", "Officer", "Captain", "Chief Warden" },
	},
	{
		id = "research",
		name = "Research Agency",
		colour = { 232, 214, 66 },
		description = "Runs tests, samples anomalies and authors documents.",
		ranks = { "Research Assistant", "Researcher", "Senior Researcher", "Executive Researcher" },
	},
	{
		id = "medical",
		name = "Medical Staff",
		colour = { 232, 128, 128 },
		description = "Treats injuries, runs psychological checks, certifies deaths.",
		ranks = { "Nurse", "Doctor", "Chief of Medicine" },
	},
	{
		id = "engineering",
		name = "Engineering Department",
		colour = { 120, 196, 148 },
		description = "Power, doors, ventilation and containment infrastructure.",
		ranks = { "Junior Engineer", "Engineer", "Senior Engineer", "Head of Engineering" },
	},
	{
		id = "administration",
		name = "Site Administration",
		colour = { 196, 196, 206 },
		description = "Site policy, authorisations, department budgets and announcements.",
		ranks = { "Administrator", "Site Director" },
	},
	{
		id = "mtf",
		name = "Mobile Task Force",
		colour = { 150, 108, 210 },
		description = "Armed response: recontainment, raids, high-risk escort.",
		ranks = { "Unit", "Specialist", "Commander" },
	},
	{
		id = "scp",
		name = "Anomalous Subjects",
		colour = { 170, 60, 60 },
		description = "Contained SCP instances. Not staff, not security, not allies.",
		ranks = { "Subject" },
	},
}

--- Reserved ids that may not be redefined at runtime.
Departments.Reserved = {
	dclass = true, security = true, research = true, medical = true,
	engineering = true, administration = true, mtf = true, scp = true,
}

--------------------------------------------------------------------------
-- Registry
--------------------------------------------------------------------------

local byId = {}
local order = {}

--- @param def table
--- @return boolean ok, string|nil err
function Departments.Register(def)
	if type(def) ~= "table" then return false, "department definition must be a table" end
	if type(def.id) ~= "string" or not def.id:match("^[a-z][a-z0-9_]*$") then
		return false, "department id must be lowercase a-z, 0-9, underscore"
	end
	if byId[def.id] then return false, ("duplicate department id %q"):format(def.id) end
	if type(def.name) ~= "string" or def.name == "" then
		return false, ("department %q needs a name"):format(def.id)
	end
	if type(def.ranks) ~= "table" or #def.ranks == 0 then
		return false, ("department %q needs at least one rank"):format(def.id)
	end
	for i = 1, #def.ranks do
		if type(def.ranks[i]) ~= "string" or def.ranks[i] == "" then
			return false, ("department %q rank #%d is not a name"):format(def.id, i)
		end
	end

	local colour = def.colour or { 200, 200, 200 }
	if type(colour) ~= "table" or #colour < 3 then
		return false, ("department %q needs a {r,g,b} colour"):format(def.id)
	end
	for i = 1, 3 do
		local channel = colour[i]
		if type(channel) ~= "number" or channel % 1 ~= 0 or channel < 0 or channel > 255 then
			return false, ("department %q colour channel %d must be an integer 0-255"):format(def.id, i)
		end
	end

	local record = {
		id = def.id,
		name = def.name,
		colour = { colour[1], colour[2], colour[3] },
		description = tostring(def.description or ""),
		ranks = {},
	}

	for i = 1, #def.ranks do record.ranks[i] = def.ranks[i] end

	byId[def.id] = record
	order[#order + 1] = record
	return true, nil
end

--- @param id string
--- @return table|nil
function Departments.Get(id)
	return byId[id]
end

--- @return table array in definition order
function Departments.GetAll()
	local out = {}
	for i = 1, #order do out[i] = order[i] end
	return out
end

--- @param id string
--- @return number|nil
function Departments.GetIndex(id)
	for i = 1, #order do
		if order[i].id == id then return i end
	end
	return nil
end

--- Rank name for a 1-based rank index; nil when out of range.
--- @param departmentId string
--- @param rankIndex number
--- @return string|nil
function Departments.GetRankName(departmentId, rankIndex)
	local department = byId[departmentId]
	if not department then return nil end
	if type(rankIndex) ~= "number" or rankIndex % 1 ~= 0 then return nil end
	return department.ranks[rankIndex]
end

--- @param departmentId string
--- @return number 0 when unknown
function Departments.GetRankCount(departmentId)
	local department = byId[departmentId]
	if not department then return 0 end
	return #department.ranks
end

--- Highest rank index for the department, used for access comparisons.
--- @param departmentId string
--- @return number
function Departments.GetMaxRank(departmentId)
	return Departments.GetRankCount(departmentId)
end

--------------------------------------------------------------------------
-- Bootstrap
--------------------------------------------------------------------------

for i = 1, #Departments.Definitions do
	local ok, err = Departments.Register(Departments.Definitions[i])
	if not ok and SCPF.Log then
		SCPF.Log.Error("departments: %s", tostring(err))
	end
end
