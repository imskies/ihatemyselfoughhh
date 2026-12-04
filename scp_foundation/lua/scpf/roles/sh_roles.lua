--[[----------------------------------------------------------------------------
    SCPF | roles.roles -- role (job) definitions and the shared registry
    ----------------------------------------------------------------------------
    Shared by both realms: the client needs the definitions to render the job
    menu and the HUD, the server needs them to decide what a role may do. The
    definitions are data; `Roles.Apply` (server file) is the only thing allowed
    to act on them.

    Retained from the reference: character identity is separate from SteamID and
    a job is more than a model (reference `atlas_character` + `darkrp` jobs).
    Redesigned: one validated schema instead of 161 hand-written DarkRP tables,
    explicit department + rank instead of name prefixes, and permissions/access
    as data instead of `customCheck` closures that cannot be inspected.

    Lua 5.1 only: no goto/continue, no bitwise operators.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Roles then return end

_G.SCPF = _G.SCPF or {}

local Roles = {}
SCPF.Roles = Roles

Roles.Definitions = Roles.Definitions or {}
Roles.ById = {}
Roles.Order = {}
Roles.TeamIndex = {}      -- roleId -> GMod team index (server assigns)
Roles.DefaultJob = "dclass"

local VALID_MODEL = "%.mdl$"
local MAX_ROLES = 256
local MAX_LOADOUT = 16
local MAX_PERMISSIONS = 32
local MAX_ACCESS = 24

--------------------------------------------------------------------------
-- Permission names used by the built-in roles. Registering them centrally
-- means ULX/admin-derived rights are resolved in one place instead of every
-- role inventing its own string.
--------------------------------------------------------------------------

Roles.BuiltinPermissions = {
	"scpf.security.armory",
	"scpf.security.permits",
	"scpf.research.test",
	"scpf.research.authorise",
	"scpf.medical.treat",
	"scpf.medical.revive",
	"scpf.eng.power",
	"scpf.admin.announce",
	"scpf.admin.authorise",
	"scpf.mtf.recontain",
	"scpf.scp.escape",
}

--------------------------------------------------------------------------
-- Validation helpers
--------------------------------------------------------------------------

local function isStringArray(value, maxItems)
	if type(value) ~= "table" then return false end
	if #value > maxItems then return false end
	for i = 1, #value do
		if type(value[i]) ~= "string" or value[i] == "" then return false end
	end
	return true
end

local function isColour(value)
	if type(value) ~= "table" or #value < 3 then return false end
	for i = 1, 3 do
		local channel = value[i]
		if type(channel) ~= "number" or channel % 1 ~= 0 or channel < 0 or channel > 255 then
			return false
		end
	end
	return true
end

local function isPositiveInteger(value)
	return type(value) == "number" and value % 1 == 0 and value >= 0
end

--- Full structural validation of one role definition.
--- Pure: no registry lookup except departments, so it is unit-testable.
--- @param def table
--- @return boolean ok, string|nil err
function Roles.ValidateDefinition(def)
	if type(def) ~= "table" then return false, "role must be a table" end

	if type(def.id) ~= "string" or not def.id:match("^[a-z][a-z0-9_]*$") then
		return false, "role id must be lowercase a-z, 0-9, underscore"
	end
	if type(def.name) ~= "string" or def.name == "" then
		return false, ("role %q needs a name"):format(def.id)
	end

	local department = SCPF.Departments and SCPF.Departments.Get(def.department)
	if not department then
		return false, ("role %q references unknown department %q")
			:format(def.id, tostring(def.department))
	end

	if type(def.rank) ~= "number" or def.rank % 1 ~= 0 then
		return false, ("role %q needs an integer rank"):format(def.id)
	end
	if def.rank < 1 or def.rank > #department.ranks then
		return false, ("role %q rank %d is outside department %q (1..%d)")
			:format(def.id, def.rank, department.id, #department.ranks)
	end

	if not isColour(def.colour) then
		return false, ("role %q needs a {r,g,b} colour"):format(def.id)
	end

	if type(def.model) ~= "string" or not def.model:match(VALID_MODEL) then
		return false, ("role %q needs a .mdl model path"):format(def.id)
	end
	if not def.model:match("^models/") then
		return false, ("role %q model must live under models/"):format(def.id)
	end

	local health = def.health
	if health ~= nil and (type(health) ~= "number" or health < 1 or health > 10000) then
		return false, ("role %q health must be 1..10000"):format(def.id)
	end

	local armor = def.armor
	if armor ~= nil and (type(armor) ~= "number" or armor < 0 or armor > 10000) then
		return false, ("role %q armor must be 0..10000"):format(def.id)
	end

	for _, key in ipairs({ "walkSpeed", "runSpeed" }) do
		local speed = def[key]
		if speed ~= nil and (type(speed) ~= "number" or speed < 0 or speed > 2000) then
			return false, ("role %q %s must be 0..2000"):format(def.id, key)
		end
	end

	if def.loadout ~= nil then
		if not isStringArray(def.loadout, MAX_LOADOUT) then
			return false, ("role %q loadout must be an array of weapon class names"):format(def.id)
		end
		for i = 1, #def.loadout do
			if not def.loadout[i]:match("^[%w_%-%.]+$") then
				return false, ("role %q loadout entry %q is not a weapon class")
					:format(def.id, def.loadout[i])
			end
		end
	end

	if def.limit ~= nil and not isPositiveInteger(def.limit) then
		return false, ("role %q limit must be an integer >= 0"):format(def.id)
	end

	if def.permissions ~= nil then
		if not isStringArray(def.permissions, MAX_PERMISSIONS) then
			return false, ("role %q permissions must be an array of strings"):format(def.id)
		end
		for i = 1, #def.permissions do
			local perm = def.permissions[i]
			if not (perm == "*" or perm:match("^[%a_][%w_]*%.[%w_%.]*%*?$")) then
				return false, ("role %q permission %q is not namespaced"):format(def.id, perm)
			end
		end
	end

	if def.access ~= nil then
		if not isStringArray(def.access, MAX_ACCESS) then
			return false, ("role %q access must be an array of access group ids"):format(def.id)
		end
		for i = 1, #def.access do
			if not def.access[i]:match("^[a-z][a-z0-9_]*$") then
				return false, ("role %q access entry %q is not an access group")
					:format(def.id, def.access[i])
			end
		end
	end

	if def.salary ~= nil and (type(def.salary) ~= "number" or def.salary < 0 or def.salary > 1000000) then
		return false, ("role %q salary must be 0..1000000"):format(def.id)
	end

	if def.scpId ~= nil and (type(def.scpId) ~= "string" or def.scpId == "") then
		return false, ("role %q scpId must be a non-empty string"):format(def.id)
	end

	if def.playtimeRequired ~= nil and
		(type(def.playtimeRequired) ~= "number" or def.playtimeRequired < 0 or def.playtimeRequired > 100000) then
		return false, ("role %q playtimeRequired must be 0..100000 seconds"):format(def.id)
	end

	if def.adminOnly ~= nil and type(def.adminOnly) ~= "boolean" then
		return false, ("role %q adminOnly must be a boolean"):format(def.id)
	end

	return true, nil
end

--------------------------------------------------------------------------
-- Registry
--------------------------------------------------------------------------

--- @param def table
--- @return boolean ok, string|nil err
function Roles.Register(def)
	if Roles.ById[def and def.id] then
		return false, ("duplicate role id %q"):format(tostring(def and def.id))
	end
	if #Roles.Order >= MAX_ROLES then
		return false, ("role limit reached (%d)"):format(MAX_ROLES)
	end

	local ok, err = Roles.ValidateDefinition(def)
	if not ok then return false, err end

	local record = {
		id = def.id,
		name = def.name,
		department = def.department,
		rank = def.rank,
		colour = { def.colour[1], def.colour[2], def.colour[3] },
		model = def.model,
		health = def.health or 100,
		armor = def.armor or 0,
		-- MTF and SCP slots are whitelisted by default: an unvetted player must
		-- not be able to take a recontainment team or a containment-class subject.
		-- A server can set `whitelisted = false` on its own role to opt out.
		whitelisted = def.whitelisted == true
			or (def.whitelisted ~= false and (def.department == "mtf" or def.department == "scp")),
		walkSpeed = def.walkSpeed,
		runSpeed = def.runSpeed,
		loadout = {},
		limit = def.limit or 0,
		permissions = {},
		-- `permissions` are granted by the role; `requirements` gate entry. Keeping
		-- them separate is what lets a role grant a permission its holder did not
		-- already have.
		requirements = {},
		access = {},
		spawnGroup = def.spawnGroup or (def.department .. "_spawn"),
		scpId = def.scpId,
		salary = def.salary or 0,
		adminOnly = def.adminOnly == true,
		playtimeRequired = def.playtimeRequired or 0,
		description = tostring(def.description or ""),
		noCharacter = def.noCharacter == true,
		disabled = def.disabled == true,
	}

	for i = 1, #(def.loadout or {}) do record.loadout[i] = def.loadout[i] end
	for i = 1, #(def.permissions or {}) do record.permissions[i] = def.permissions[i] end
	for i = 1, #(def.requirements or {}) do record.requirements[i] = def.requirements[i] end
	for i = 1, #(def.access or {}) do record.access[i] = def.access[i] end

	Roles.ById[record.id] = record
	Roles.Order[#Roles.Order + 1] = record

	-- Central registration so `Permissions.Has` never has to guess a name.
	if SCPF.Permissions and SCPF.Permissions.Register then
		for i = 1, #record.permissions do
			SCPF.Permissions.Register(record.permissions[i], {
				description = "Granted by role " .. record.name,
			})
		end
	end

	return true, nil
end

--- Removes a role from the registry. Custom jobs are the only intended caller;
--- removing a built-in at runtime would leave its team and any character that
--- stored it pointing at a role that no longer exists.
--- @param id string
--- @return boolean removed
function Roles.Unregister(id)
	if type(id) ~= "string" or not Roles.ById[id] then return false end
	for i = 1, #Roles.Order do
		if Roles.Order[i].id == id then
			table.remove(Roles.Order, i)
			break
		end
	end
	Roles.ById[id] = nil
	return true
end

--- @param id string
--- @return table|nil
function Roles.Get(id)
	return Roles.ById[id]
end

--- @param teamIndex number
--- @return table|nil
function Roles.GetByTeam(teamIndex)
	for i = 1, #Roles.Order do
		if Roles.TeamIndex[Roles.Order[i].id] == teamIndex then
			return Roles.Order[i]
		end
	end
	return nil
end

--- @return table array sorted by department order then rank
function Roles.GetAll()
	local out = {}
	for i = 1, #Roles.Order do out[i] = Roles.Order[i] end

	local function departmentOrder(role)
		if SCPF.Departments and SCPF.Departments.GetIndex then
			return SCPF.Departments.GetIndex(role.department) or 999
		end
		return 999
	end

	table.sort(out, function(a, b)
		local da, db = departmentOrder(a), departmentOrder(b)
		if da ~= db then return da < db end
		if a.rank ~= b.rank then return a.rank < b.rank end
		return a.id < b.id
	end)

	return out
end

--- @param departmentId string
--- @return table
function Roles.GetByDepartment(departmentId)
	local out = {}
	for i = 1, #Roles.Order do
		if Roles.Order[i].department == departmentId then
			out[#out + 1] = Roles.Order[i]
		end
	end
	table.sort(out, function(a, b) return a.rank < b.rank end)
	return out
end

--- @return table array of role ids
function Roles.GetIds()
	local out = {}
	for i = 1, #Roles.Order do out[i] = Roles.Order[i].id end
	return out
end

--- @param id string
--- @return boolean
function Roles.Exists(id)
	return Roles.ById[id] ~= nil
end

--- @param id string
--- @return number 0 when unlimited/unknown
function Roles.GetLimit(id)
	local role = Roles.ById[id]
	return role and role.limit or 0
end

--- @param id string
--- @return string
function Roles.GetName(id)
	local role = Roles.ById[id]
	return role and role.name or tostring(id)
end

--- @param id string
--- @return string|nil scp id ("173") for SCP roles
function Roles.GetSCPId(id)
	local role = Roles.ById[id]
	return role and role.scpId or nil
end

--- @return table array of roles that are SCP instances
function Roles.GetSCPRoles()
	local out = {}
	for i = 1, #Roles.Order do
		if Roles.Order[i].scpId then out[#out + 1] = Roles.Order[i] end
	end
	return out
end

--------------------------------------------------------------------------
-- Join checks (pure half; sv_roles supplies the live player half)
--------------------------------------------------------------------------

--- @param role table
--- @param context table { count=number, hasPermission=function(perm)->bool,
---                        playtime=number, isStaff=boolean }
--- @return boolean ok, string|nil reason
function Roles.CheckJoin(role, context)
	if type(role) ~= "table" then return false, "unknown role" end
	context = context or {}

	if role.disabled then
		return false, ("%s is disabled"):format(role.name or role.id or "that job")
	end

	if role.limit and role.limit > 0 then
		local count = tonumber(context.count) or 0
		if count >= role.limit then
			return false, ("%s is full (%d/%d)"):format(role.name, count, role.limit)
		end
	end

	if role.adminOnly and not context.isStaff then
		return false, ("%s is restricted to staff"):format(role.name)
	end

	-- A whitelisted role needs an explicit grant, not merely an empty slot. The
	-- grant is a normal permission (`scpf.roles.<id>`) so it can come from the
	-- built-in grant command, CAMI, ULX or a group mapping. Staff bypass it so a
	-- mistake cannot lock the people who fix mistakes out of their own server.
	if role.whitelisted and not context.isStaff then
		if not context.hasPermission or not context.hasPermission("scpf.roles." .. role.id) then
			return false, ("%s requires a whitelist grant (scpf.roles.%s)"):format(role.name, role.id)
		end
	end

	if role.playtimeRequired and role.playtimeRequired > 0 then
		-- Without a playtime source (vanilla GMod, no DarkRP) the requirement
		-- cannot be verified. Refuse rather than silently letting everyone in.
		if context.playtimeKnown == false then
			return false, ("%s requires playtime that this server cannot verify"):format(role.name)
		end
		local playtime = tonumber(context.playtime) or 0
		if playtime < role.playtimeRequired then
			return false, ("%s requires %s more playtime")
				:format(role.name, SCPF.Util.FormatDuration(role.playtimeRequired - playtime))
		end
	end

	-- `permissions` are GRANTED by the role, not required to take it. Only an
	-- explicit requirements list may gate entry, otherwise a role could never be
	-- joined by the players it is supposed to grant rights to.
	if context.hasPermission then
		for i = 1, #(role.requirements or {}) do
			local requirement = role.requirements[i]
			if not context.hasPermission(requirement) then
				return false, ("%s requires the %s permission"):format(role.name, requirement)
			end
		end
	end

	return true, nil
end

--------------------------------------------------------------------------
-- Default definitions
--------------------------------------------------------------------------

-- Model note: every default below is a stock Half-Life 2 player model that
-- ships with Garry's Mod, so the framework runs without any content pack. Give
-- your roleplay models their own paths in your own addon; do not ship other
-- people's SCP models (see docs/THIRD-PARTY.md).
local DEFAULTS = {
	{
		id = "dclass", name = "Class-D Personnel", department = "dclass", rank = 1,
		colour = { 214, 122, 32 }, model = "models/player/police.mdl",
		health = 100, loadout = {}, limit = 0, spawnGroup = "dclass_spawn",
		access = { "dclass_block", "cafeteria" },
		description = "Scavenge, be tested, survive, or escape.",
	},
	{
		id = "security_cadet", name = "Security Cadet", department = "security", rank = 1,
		colour = { 96, 148, 220 }, model = "models/player/barney.mdl",
		health = 100, armor = 25, loadout = { "weapon_pistol", "weapon_stunstick", "weapon_scpf_keycard_l1" },
		limit = 0, access = { "dclass_block", "checkpoint_lcz" },
	},
	{
		id = "security_guard", name = "Security Guard", department = "security", rank = 2,
		colour = { 96, 148, 220 }, model = "models/player/barney.mdl",
		health = 110, armor = 40, loadout = { "weapon_pistol", "weapon_stunstick", "weapon_scpf_keycard_l2" },
		limit = 0, access = { "dclass_block", "checkpoint_lcz", "checkpoint_hcz" },
	},
	{
		id = "security_officer", name = "Security Officer", department = "security", rank = 4,
		colour = { 72, 120, 200 }, model = "models/player/police.mdl",
		health = 120, armor = 60, loadout = { "weapon_pistol", "weapon_stunstick", "weapon_scpf_keycard_l3" },
		permissions = { "scpf.security.armory", "scpf.security.permits" },
		access = { "dclass_block", "checkpoint_lcz", "checkpoint_hcz", "armory" },
	},
	{
		id = "security_captain", name = "Security Captain", department = "security", rank = 5,
		colour = { 60, 104, 176 }, model = "models/player/police.mdl",
		health = 130, armor = 75, loadout = { "weapon_pistol", "weapon_stunstick", "weapon_scpf_keycard_l4" },
		permissions = { "scpf.security.armory", "scpf.security.permits" },
		access = { "dclass_block", "checkpoint_lcz", "checkpoint_hcz", "armory", "admin_office" },
	},
	{
		id = "researcher", name = "Researcher", department = "research", rank = 2,
		colour = { 232, 214, 66 }, model = "models/player/mossman.mdl",
		health = 100, loadout = { "weapon_scpf_keycard_l2" }, permissions = { "scpf.research.test" },
		limit = 0, access = { "research_wing", "checkpoint_lcz", "cafeteria" },
	},
	{
		id = "senior_researcher", name = "Senior Researcher", department = "research", rank = 3,
		colour = { 214, 196, 40 }, model = "models/player/mossman.mdl",
		health = 100, loadout = { "weapon_scpf_keycard_l3" },
		permissions = { "scpf.research.test", "scpf.research.authorise" },
		limit = 3, access = { "research_wing", "checkpoint_lcz", "checkpoint_hcz", "cafeteria" },
	},
	{
		id = "medical_nurse", name = "Nurse", department = "medical", rank = 1,
		colour = { 232, 128, 128 }, model = "models/player/alyx.mdl",
		health = 100, loadout = { "weapon_scpf_medkit", "weapon_scpf_keycard_l2" },
		permissions = { "scpf.medical.treat" },
		limit = 0, access = { "medical_bay", "checkpoint_lcz", "cafeteria" },
	},
	{
		id = "medical_doctor", name = "Doctor", department = "medical", rank = 2,
		colour = { 214, 108, 108 }, model = "models/player/alyx.mdl",
		health = 100, loadout = { "weapon_scpf_medkit", "weapon_scpf_defib", "weapon_scpf_keycard_l3" },
		permissions = { "scpf.medical.treat", "scpf.medical.revive" },
		limit = 3, access = { "medical_bay", "checkpoint_lcz", "checkpoint_hcz" },
	},
	{
		id = "engineer", name = "Engineer", department = "engineering", rank = 2,
		colour = { 120, 196, 148 }, model = "models/player/eli.mdl",
		health = 100, loadout = { "weapon_pistol", "weapon_scpf_keycard_l2" },
		permissions = { "scpf.eng.power" },
		limit = 3, access = { "engineering", "checkpoint_lcz", "checkpoint_hcz" },
	},
	{
		id = "administrator", name = "Administrator", department = "administration", rank = 1,
		colour = { 196, 196, 206 }, model = "models/player/breen.mdl",
		health = 100, loadout = { "weapon_scpf_keycard_l4" }, permissions = { "scpf.admin.announce" },
		limit = 2, access = { "admin_office", "checkpoint_lcz", "checkpoint_hcz", "cafeteria" },
	},
	{
		id = "site_director", name = "Site Director", department = "administration", rank = 2,
		colour = { 220, 220, 230 }, model = "models/player/breen.mdl",
		health = 100, loadout = { "weapon_scpf_keycard_l5" },
		permissions = { "scpf.admin.announce", "scpf.admin.authorise" },
		limit = 1, access = { "admin_office", "checkpoint_lcz", "checkpoint_hcz", "armory" },
	},
	{
		id = "mtf_unit", name = "MTF Unit", department = "mtf", rank = 1,
		colour = { 150, 108, 210 }, model = "models/player/combine_soldier.mdl",
		health = 150, armor = 100,
		loadout = { "weapon_smg1", "weapon_pistol", "weapon_scpf_keycard_l3", "weapon_scpf_096_bag" },
		permissions = { "scpf.mtf.recontain" },
		limit = 0, access = { "checkpoint_hcz", "armory", "scp_chambers" },
	},
	{
		id = "mtf_specialist", name = "MTF Specialist", department = "mtf", rank = 2,
		colour = { 136, 96, 196 }, model = "models/player/combine_soldier.mdl",
		health = 175, armor = 120,
		loadout = { "weapon_ar2", "weapon_pistol", "weapon_scpf_keycard_l4", "weapon_scpf_096_bag" },
		permissions = { "scpf.mtf.recontain" },
		limit = 6, access = { "checkpoint_hcz", "armory", "scp_chambers" },
	},
	{
		id = "mtf_commander", name = "MTF Commander", department = "mtf", rank = 3,
		colour = { 122, 84, 182 }, model = "models/player/combine_soldier.mdl",
		health = 200, armor = 140,
		loadout = { "weapon_ar2", "weapon_pistol", "weapon_scpf_keycard_l5", "weapon_scpf_096_bag" },
		permissions = { "scpf.mtf.recontain" },
		limit = 2, access = { "checkpoint_hcz", "armory", "scp_chambers", "admin_office" },
	},
	{
		id = "scp173", name = "SCP-173", department = "scp", rank = 1,
		colour = { 170, 60, 60 }, model = "models/player/combine_soldier.mdl",
		health = 1000, limit = 1, scpId = "173", spawnGroup = "scp_chamber",
		loadout = { "weapon_scpf_173" },
		permissions = { "scpf.scp.escape" },
		description = "Moves only when unobserved. Do not blink.",
	},
	{
		id = "scp096", name = "SCP-096", department = "scp", rank = 1,
		colour = { 170, 60, 60 }, model = "models/player/combine_soldier.mdl",
		health = 1500, limit = 1, scpId = "096", spawnGroup = "scp_chamber",
		loadout = { "weapon_scpf_096" },
		permissions = { "scpf.scp.escape" },
		description = "Do not look at its face.",
	},
}

Roles.Defaults = DEFAULTS

--------------------------------------------------------------------------
-- Bootstrap
--------------------------------------------------------------------------

--- Registers a list of definitions, collecting rather than aborting on errors
--- so one typo in a server override cannot take out the whole role list.
--- @param list table
--- @return number registered, table errors
function Roles.RegisterAll(list)
	local registered, errors = 0, {}
	for i = 1, #(list or {}) do
		local ok, err = Roles.Register(list[i])
		if ok then
			registered = registered + 1
		else
			errors[#errors + 1] = tostring(err)
		end
	end
	return registered, errors
end

--- Re-validates every registered role. Used by `scpf_status` and tests.
--- @return boolean ok, table errors
function Roles.ValidateDefinitions()
	local errors = {}
	for i = 1, #Roles.Order do
		local ok, err = Roles.ValidateDefinition(Roles.Order[i])
		if not ok then errors[#errors + 1] = tostring(err) end
	end
	return #errors == 0, errors
end

-- A server addon may replace the list by setting SCPF.Roles.Definitions
-- before this file loads; an empty list means "use the built-in defaults".
local toRegister = (#Roles.Definitions > 0) and Roles.Definitions or DEFAULTS
local registered, errors = Roles.RegisterAll(toRegister)
if #errors > 0 and SCPF.Log then
	for i = 1, #errors do SCPF.Log.Error("roles: %s", errors[i]) end
end
if registered > 0 and SCPF.Log then
	SCPF.Log.Info("roles: registered %d role definitions", registered)
end
