--[[----------------------------------------------------------------------------
    staff_spec.lua -- audit ring buffer and command guard rails.

    Runs with plain Lua 5.1. Proves the two properties that matter most for
    moderation tooling: (1) every staff command declares a permission, and
    (2) the audit trail is bounded and survives a failing persistence layer.
-----------------------------------------------------------------------------]]

local ROOT = os.getenv("SCPF_ROOT") or "scp_foundation/lua/scpf/"
local passed, failed = 0, 0

local function ok(condition, label)
	if condition then passed = passed + 1 else
		failed = failed + 1
		io.write("FAIL: ", label, "\n")
	end
end

local function eq(actual, expected, label)
	if actual == expected then passed = passed + 1 else
		failed = failed + 1
		io.write(("FAIL: %s (expected %q, got %q)\n"):format(label, tostring(expected), tostring(actual)))
	end
end

--------------------------------------------------------------------------
-- Environment
--------------------------------------------------------------------------

_G.SCPF = { Loaded = {}, Failures = {}, Dev = { StrictGlobals = false } }
_G.SERVER = true
_G.CLIENT = false
_G.HUD_PRINTTALK = 3
_G.Msg = function() end

_G.hook = { Add = function() end, Remove = function() end, Run = function() end }
_G.concommand = { Add = function() end }

local captured = {}
_G.concommand.Add = function(name, fn) captured["concommand:" .. name] = fn end

-- Player doubles. `IsValid` is the only engine predicate these files use.
local function newPlayer(id, steam, nick, userid)
	return setmetatable({
		valid = true,
		id = id,
		steam = steam,
		nick = nick,
		userid = userid,
		alive = true,
	}, {
		__index = {
			IsPlayer = function() return true end,
			SteamID64 = function(self) return self.steam end,
			SteamID = function(self) return "STEAM_0:1:" .. self.id end,
			Nick = function(self) return self.nick end,
			UserID = function(self) return self.userid end,
			EntIndex = function(self) return self.id end,
			Alive = function(self) return self.alive end,
			Spawn = function(self) self.spawned = true end,
			PrintMessage = function() end,
			IsAdmin = function() return false end,
			IsSuperAdmin = function() return false end,
		},
	})
end

local admin = newPlayer(1, "76561198000000001", "Dr. Reyes", 101)
local target = newPlayer(2, "76561198000000002", "Class-D 1234", 102)
local players = { admin, target }

_G.IsValid = function(value) return type(value) == "table" and value.valid == true end
_G.player = { GetAll = function() return players end }

SCPF.Net = { Register = function() end, Send = function() end }
SCPF.Config = { Get = function() return nil end }

SCPF.Permissions = {
	registered = {},
	grants = {},
	revokes = {},
	Register = function(perm) SCPF.Permissions.registered[perm] = true; return true end,
	Has = function(ply, perm) return ply == admin end,
	Grant = function(steam, perm, expires, by)
		SCPF.Permissions.grants[#SCPF.Permissions.grants + 1] = {
			steam = steam, perm = perm, expires = expires, by = by,
		}
		return true
	end,
	Revoke = function(steam, perm)
		SCPF.Permissions.revokes[#SCPF.Permissions.revokes + 1] = { steam = steam, perm = perm }
		return true
	end,
	Invalidate = function() end,
}

local auditRows = {}
SCPF.Persistence = {
	Status = "ok",
	Ready = function() return true end,
	WriteAudit = function(row) auditRows[#auditRows + 1] = row end,
	RecentAudit = function() return auditRows end,
}

SCPF.Commands = {
	byName = {},
	order = {},
	Register = function(name, def)
		SCPF.Commands.byName[name] = def
		SCPF.Commands.order[#SCPF.Commands.order + 1] = name
		captured[name] = def.run
		return true
	end,
	Get = function(name) return SCPF.Commands.byName[name] end,
	GetAll = function() return SCPF.Commands.order end,
}

assert(loadfile(ROOT .. "core/sh_log.lua"))()
assert(loadfile(ROOT .. "core/sh_util.lua"))()
assert(loadfile(ROOT .. "staff/sv_audit.lua"))()
assert(loadfile(ROOT .. "staff/sv_staff.lua"))()

local Audit = SCPF.Audit
local Staff = SCPF.Staff
assert(Audit and Staff, "staff modules defined")

--------------------------------------------------------------------------
-- Actor identity: the single formatter audit, facility and containment share
--------------------------------------------------------------------------

local actorId, actorName = SCPF.Util.ActorIdentity(admin)
eq(actorId, "76561198000000001", "actor identity: player id is the SteamID64")
eq(actorName, "Dr. Reyes", "actor identity: player name is the nickname")
local labelId, labelName = SCPF.Util.ActorIdentity("server")
eq(labelId, "server", "actor identity: a label is its own id")
eq(labelName, "server", "actor identity: a label is its own name")
local nilId, nilName = SCPF.Util.ActorIdentity(nil)
eq(nilId, "console", "actor identity: nil is console")
eq(nilName, "console", "actor identity: nil name is console")
local emptyId, emptyName = SCPF.Util.ActorIdentity("")
eq(emptyId, "console", "actor identity: an empty label is console")
eq(emptyName, "console", "actor identity: an empty label name is console")
local otherId = SCPF.Util.ActorIdentity({})
eq(otherId, "console", "actor identity: a non-player value is console")

--------------------------------------------------------------------------
-- Audit ring buffer
--------------------------------------------------------------------------

for i = 1, 250 do
	Audit.Write(admin, "test.action", target, "entry " .. i)
end

eq(#Audit.Ring, 200, "ring buffer is bounded at 200")
eq(Audit.Ring[#Audit.Ring].actor, "76561198000000001", "audit stores the actor SteamID64")
eq(Audit.Ring[#Audit.Ring].actorName, "Dr. Reyes", "audit stores the actor nickname")
eq(Audit.Ring[#Audit.Ring].detail, "entry 250", "newest entry kept")
eq(Audit.Ring[1].detail, "entry 51", "oldest entries evicted")

local recent = Audit.Recent(5)
eq(#recent, 5, "Recent returns the requested count")
eq(recent[1].detail, "entry 250", "Recent is newest first")

local formatted = Audit.Format(recent[1])
ok(formatted:find("test.action", 1, true) ~= nil, "Format includes the action")
ok(formatted:find("Class%-D") ~= nil or formatted:find("Class-D", 1, true) ~= nil,
	"Format includes the target name")

eq(#auditRows, 250, "every entry reached persistence")

-- A dead persistence layer must not break the ring buffer.
SCPF.Persistence.WriteAudit = function() error("database gone") end
local okWrite = pcall(Audit.Write, admin, "test.degraded", target, "still recorded")
ok(okWrite, "audit survives a persistence failure")
eq(Audit.Ring[#Audit.Ring].action, "test.degraded", "entry still in the ring")

-- A missing actor must never leave the documented actor column blank.
local unattributed = Audit.Write(nil, "test.console", "", "")
eq(unattributed.actor, "console", "audit: nil actor is console")
eq(unattributed.actorName, "console", "audit: nil actor name is console")

--------------------------------------------------------------------------
-- Command registration
--------------------------------------------------------------------------

ok(#SCPF.Commands.order >= 8, "all staff commands registered")

local permissioned = 0
for _, name in ipairs(SCPF.Commands.order) do
	local def = SCPF.Commands.byName[name]
	if def and def.permission then permissioned = permissioned + 1 end
end
eq(permissioned, #SCPF.Commands.order, "every staff command declares a permission")

ok(SCPF.Permissions.registered["scpf.staff.grant"], "grant permission registered")
ok(SCPF.Permissions.registered["scpf.staff.containment"], "containment permission registered")

--------------------------------------------------------------------------
-- Argument validation
--------------------------------------------------------------------------

local said = {}
local function say(text) said[#said + 1] = tostring(text) end

local grant = SCPF.Commands.byName["scpf_grant"]
ok(grant ~= nil, "scpf_grant exists")

said = {}
grant.run(admin, { "102", "not a permission" }, say)
ok(#SCPF.Permissions.grants == 0, "invalid permission rejected before any grant")
ok(#said > 0 and said[1]:find("valid permission") ~= nil, "rejection explains why")

said = {}
grant.run(admin, { "102", "scpf.staff.audit", "0" }, say)
eq(#SCPF.Permissions.grants, 1, "valid grant reaches the backend")
eq(SCPF.Permissions.grants[1].steam, "76561198000000002", "grant uses SteamID64, not the entity")
eq(SCPF.Permissions.grants[1].perm, "scpf.staff.audit", "grant carries the permission")
eq(SCPF.Permissions.grants[1].by, "76561198000000001", "grant records the actor")

said = {}
grant.run(admin, { "102", "scpf.staff.audit", "999999" }, say)
ok(#said > 0 and said[1]:find("between") ~= nil, "absurd duration rejected")

said = {}
local revoke = SCPF.Commands.byName["scpf_revoke"]
revoke.run(admin, { "102", "scpf.staff.audit" }, say)
eq(#SCPF.Permissions.revokes, 1, "revoke reaches the backend")
eq(SCPF.Permissions.revokes[1].steam, "76561198000000002", "revoke uses SteamID64")

-- Unknown player must not silently act on the wrong person.
local ambiguous = newPlayer(3, "76561198000000003", "Class-D 9999", 103)
players[#players + 1] = ambiguous
said = {}
grant.run(admin, { "Class-D", "scpf.staff.audit", "0" }, say)
eq(#SCPF.Permissions.grants, 1, "ambiguous nickname does not grant to anyone")
ok(#said > 0 and said[1]:find("No unique player") ~= nil, "ambiguity is reported")

--------------------------------------------------------------------------
-- Status command tolerates missing subsystems
--------------------------------------------------------------------------

SCPF.Modules = { GetReport = function() return "SCPF test" end }
local status = SCPF.Commands.byName["scpf_status"]
said = {}
local statusOk = pcall(status.run, admin, {}, say)
ok(statusOk, "scpf_status runs without facility/containment")
ok(#said >= 3, "scpf_status reports several lines")

--------------------------------------------------------------------------

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
