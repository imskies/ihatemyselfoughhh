--[[ Roles: definition validation, registry behaviour, join checks. ]]

local Roles = SCPF.Roles
local Departments = SCPF.Departments

--------------------------------------------------------------------------
-- Departments
--------------------------------------------------------------------------

checkEqual("departments: eight built-in departments", #Departments.GetAll(), 8)
checkTruthy("departments: security has six ranks", Departments.GetRankCount("security") == 6)
checkEqual("departments: rank name lookup", Departments.GetRankName("security", 1), "Cadet")
checkFalsy("departments: rank out of range is nil", Departments.GetRankName("security", 99))
checkFalsy("departments: duplicate id rejected",
	Departments.Register({ id = "security", name = "Dup", ranks = { "X" }, colour = { 1, 2, 3 } }))
checkFalsy("departments: bad colour rejected",
	Departments.Register({ id = "bad_colour", name = "Bad", ranks = { "X" }, colour = { 300, 0, 0 } }))

--------------------------------------------------------------------------
-- Registry
--------------------------------------------------------------------------

checkTruthy("roles: default roles registered", #Roles.GetAll() >= 15)

local security = Roles.GetByDepartment("security")
checkTruthy("roles: security department populated", #security >= 4)
checkTruthy("roles: department listing sorted by rank",
	security[1] and security[1].rank <= security[#security].rank)

checkFalsy("roles: duplicate id rejected", Roles.Register({
	id = "dclass", name = "Dup", department = "dclass", rank = 1,
	colour = { 1, 2, 3 }, model = "models/player/police.mdl",
}))

checkFalsy("roles: unknown department rejected", Roles.Register({
	id = "ghost", name = "Ghost", department = "nope", rank = 1,
	colour = { 1, 2, 3 }, model = "models/player/police.mdl",
}))

checkFalsy("roles: rank outside department rejected", Roles.Register({
	id = "overrank", name = "Overrank", department = "dclass", rank = 9,
	colour = { 1, 2, 3 }, model = "models/player/police.mdl",
}))

checkFalsy("roles: non-model rejected", Roles.Register({
	id = "nomodel", name = "No Model", department = "dclass", rank = 1,
	colour = { 1, 2, 3 }, model = "models/player/police.txt",
}))

checkFalsy("roles: model outside models/ rejected", Roles.Register({
	id = "badpath", name = "Bad Path", department = "dclass", rank = 1,
	colour = { 1, 2, 3 }, model = "../../etc/passwd.mdl",
}))

checkFalsy("roles: unnamespaced permission rejected", Roles.Register({
	id = "badperm", name = "Bad Perm", department = "dclass", rank = 1,
	colour = { 1, 2, 3 }, model = "models/player/police.mdl",
	permissions = { "Armory" },
}))

checkFalsy("roles: negative limit rejected", Roles.Register({
	id = "neglimit", name = "Neg", department = "dclass", rank = 1,
	colour = { 1, 2, 3 }, model = "models/player/police.mdl", limit = -1,
}))

--------------------------------------------------------------------------
-- Built-in definitions
--------------------------------------------------------------------------

local ok, errors = Roles.ValidateDefinitions()
checkTruthy("roles: every registered definition re-validates", ok, table.concat(errors, "; "))

local scpRoles = Roles.GetSCPRoles()
checkTruthy("roles: SCP roles present", #scpRoles >= 2)
for i = 1, #scpRoles do
	checkTruthy("roles: SCP role " .. scpRoles[i].id .. " has an scpId",
		type(scpRoles[i].scpId) == "string" and scpRoles[i].scpId ~= "")
end

checkEqual("roles: SCP-173 role maps to scp id 173", Roles.GetSCPId("scp173"), "173")
checkEqual("roles: unknown role name falls back to the id", Roles.GetName("nope"), "nope")

local mtf = Roles.Get("mtf_unit")
checkTruthy("roles: MTF carries the recontain permission",
	SCPF.Util.Contains(mtf.permissions, "scpf.mtf.recontain"))
checkTruthy("roles: role permissions are registered centrally",
	SCPF.Permissions.Registry["scpf.mtf.recontain"] ~= nil)

-- MTF and SCP slots must not be takeable by an unvetted player, otherwise the
-- recontainment team and the contained subjects are the same open role list.
local denied, denyReason = Roles.CheckJoin(mtf, {
	count = 0,
	hasPermission = function() return false end,
})
checkFalsy("join: MTF is whitelisted by default", denied)
checkTruthy("join: the refusal names the grant to issue",
	type(denyReason) == "string" and denyReason:find("scpf.roles.mtf_unit", 1, true) ~= nil)
checkTruthy("join: an explicit grant opens the slot", Roles.CheckJoin(mtf, {
	count = 0,
	hasPermission = function(perm) return perm == "scpf.roles.mtf_unit" end,
}))
checkTruthy("join: staff bypass the whitelist", Roles.CheckJoin(mtf, { count = 0, isStaff = true }))

--------------------------------------------------------------------------
-- Join checks
--------------------------------------------------------------------------

local role = Roles.Get("security_guard")
local okJoin = Roles.CheckJoin(role, { count = 0 })
checkTruthy("join: open role accepts", okJoin)

local limited = Roles.Get("site_director")
checkEqual("join: site director limit is 1", limited.limit, 1)
local okFull, reason = Roles.CheckJoin(limited, { count = 1 })
checkFalsy("join: full role rejects", okFull)
checkTruthy("join: rejection explains fullness", tostring(reason):find("full") ~= nil, reason)

local staffOnly = {
	name = "Staff Only", permissions = {}, access = {}, limit = 0, adminOnly = true,
}
local okAdmin, adminReason = Roles.CheckJoin(staffOnly, { count = 0, isStaff = false })
checkFalsy("join: adminOnly role rejects non-staff", okAdmin)
checkTruthy("join: admin rejection explains why", tostring(adminReason):find("staff") ~= nil, adminReason)
checkTruthy("join: adminOnly role accepts staff", Roles.CheckJoin(staffOnly, { count = 0, isStaff = true }))

-- `permissions` are granted by a role; only `requirements` gate entry.
local gatedByPermission = {
	name = "Gated", permissions = {}, requirements = { "scpf.test.join" }, access = {}, limit = 0,
}
local okPerm, permReason = Roles.CheckJoin(gatedByPermission, {
	count = 0,
	hasPermission = function() return false end,
})
checkFalsy("join: missing role permission rejects", okPerm)
checkTruthy("join: permission rejection names the permission",
	tostring(permReason):find("scpf") ~= nil, permReason)

checkTruthy("join: permission present accepts", Roles.CheckJoin(role, {
	count = 0, hasPermission = function() return true end,
}))

checkTruthy("join: playtime gate rejects new player", not Roles.CheckJoin(
	{ name = "Gated", permissions = {}, access = {}, limit = 0, playtimeRequired = 3600 },
	{ count = 0, playtime = 10 }))

--------------------------------------------------------------------------
-- Access
--------------------------------------------------------------------------

local officer = Roles.Get("security_officer")
checkTruthy("access: officer has armory", SCPF.Util.Contains(officer.access, "armory"))
checkFalsy("access: cadet has no armory", SCPF.Util.Contains(Roles.Get("security_cadet").access, "armory"))
