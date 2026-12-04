--[[ Custom jobs: the pure editor helpers and the permission boundaries that
     stop a created job from becoming a second superadmin. ]]

-- `roles.jobs` is a server module. The prelude already gives it roles, config,
-- net and logging; only the two engine tables it touches at load are missing.
server = true
hook = { Add = function() end }
file = nil

include("scpf/roles/sv_jobs.lua")

local Jobs = SCPF.Jobs
local Roles = SCPF.Roles
checkTruthy("jobs: module loaded", Jobs ~= nil)

checkEqual("jobs: comma and whitespace split", #Jobs.SplitList("a, b c;d"), 4)
checkEqual("jobs: empty list", #Jobs.SplitList(""), 0)
checkEqual("jobs: slug normalises", Jobs.Slug("Security Chief!"), "security_chief")
checkEqual("jobs: empty slug has a fallback", Jobs.Slug("!!!"), "job")
checkTruthy("jobs: custom id prefix checked", Jobs.IsCustomId("custom_security_chief"))
checkFalsy("jobs: built-in id is not custom", Jobs.IsCustomId("security_chief"))

local valid = {
	name = "Containment Analyst",
	department = "research",
	rank = 2,
	model = "models/player/mossman.mdl",
	colourR = 40, colourG = 80, colourB = 120,
	health = 100, armor = 0, walkSpeed = 240, runSpeed = 400,
	limit = 2, salary = 10, description = "Watches the watchers.",
	loadout = "weapon_pistol, weapon_scpf_keycard_l2",
	permissions = "scpf.research.test, scpf.research.authorise",
	access = "research_wing, checkpoint_lcz",
}

local def, err = Jobs.BuildDefinition(valid, "custom_containment_analyst")
checkTruthy("jobs: valid definition builds", def ~= nil, err)
checkEqual("jobs: id preserved", def and def.id, "custom_containment_analyst")
checkEqual("jobs: loadout split", def and #def.loadout, 2)
checkEqual("jobs: permissions split", def and #def.permissions, 2)
checkEqual("jobs: access split", def and #def.access, 2)

local starDef, starErr = Jobs.BuildDefinition({
	name = "Cheat Job", department = "research", rank = 2,
	model = "models/player/mossman.mdl", permissions = "*",
}, "custom_cheat")
checkFalsy("jobs: wildcard permission refused", starDef ~= nil)
checkTruthy("jobs: wildcard refusal names the permission",
	starErr and starErr:find("cannot be granted", 1, true) ~= nil)

checkFalsy("jobs: staff permission refused", Jobs.BuildDefinition({
	name = "Fake Mod", department = "research", rank = 2,
	model = "models/player/mossman.mdl", permissions = "scpf.staff.ban",
}, "custom_fake_mod") ~= nil)

checkFalsy("jobs: permission administration refused", Jobs.BuildDefinition({
	name = "Grant Fairy", department = "research", rank = 2,
	model = "models/player/mossman.mdl", permissions = "scpf.permissions.grant",
}, "custom_grant_fairy") ~= nil)

checkFalsy("jobs: all-access bypass refused", Jobs.BuildDefinition({
	name = "Keycard Master", department = "research", rank = 2,
	model = "models/player/mossman.mdl", permissions = "scpf.access.all",
}, "custom_keycard_master") ~= nil)

checkFalsy("jobs: model outside the character allowlist refused", Jobs.BuildDefinition({
	name = "Chair", department = "research", rank = 2,
	model = "models/props/cs_office/chair.mdl",
}, "custom_chair") ~= nil)

-- The job editor's team creation is an engine concern; this spec only checks
-- the disable/enable edit path.
Roles.CreateTeams = function() return 0 end

local stateDef = Jobs.BuildDefinition(valid, "custom_state_test")
checkTruthy("jobs: state test definition builds", stateDef ~= nil)
if stateDef then
	Roles.Register(stateDef)
	Jobs.Definitions[stateDef.id] = stateDef
	local disabled = Jobs.SetEnabled(nil, stateDef.id, false)
	checkTruthy("jobs: disable keeps the existing id", disabled)
	local registered = Roles.Get(stateDef.id)
	checkTruthy("jobs: disabled role is marked", registered and registered.disabled == true)
	checkFalsy("jobs: disabled role cannot be joined", Roles.CheckJoin(registered, {}))
	local enabled = Jobs.SetEnabled(nil, stateDef.id, true)
	checkTruthy("jobs: enable reuses the existing id", enabled)
	registered = Roles.Get(stateDef.id)
	checkFalsy("jobs: enabled role is joinable", registered and registered.disabled == true)
end

checkFalsy("jobs: unknown department refused", Jobs.BuildDefinition({
	name = "Moon Base", department = "space", rank = 1,
	model = "models/player/police.mdl",
}, "custom_moon_base") ~= nil)

checkFalsy("jobs: rank outside department refused", Jobs.BuildDefinition({
	name = "Overranked", department = "research", rank = 99,
	model = "models/player/mossman.mdl",
}, "custom_overranked") ~= nil)

checkFalsy("jobs: empty name refused", Jobs.BuildDefinition({
	name = "  ", department = "research", rank = 1,
	model = "models/player/mossman.mdl",
}, "custom_empty") ~= nil)

local accessDef, accessErr = Jobs.BuildDefinition({
	name = "Bad Access", department = "research", rank = 1,
	model = "models/player/mossman.mdl", access = "Not An Access!",
}, "custom_bad_access")
checkFalsy("jobs: malformed access refused", accessDef ~= nil)
checkTruthy("jobs: malformed access states why", accessErr ~= nil)
