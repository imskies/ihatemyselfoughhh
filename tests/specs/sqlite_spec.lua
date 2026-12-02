--[[ Spec: SQLite driver executed against a recording `sql` facade.

     Garry's Mod owns the real `sql` library, so this is not a live SQLite test.
     What it does verify is the driver's actual behaviour: the schema statements
     it issues, the escaping boundary, that every ownership query carries the
     steamid in its WHERE clause, and that a query error degrades to a returned
     error instead of a thrown exception.
]]

local here = (arg and arg[0]) or "tests/specs/sqlite_spec.lua"
local root = here:match("^(.-)tests/specs/") or ""
if root == "" then root = "./" end

--------------------------------------------------------------------------
-- Recording sql facade
--------------------------------------------------------------------------
local statements = {}
local behaviour = { failNext = nil, rows = {}, insertedId = 7 }

_G.sql = {
	Query = function(statement)
		statements[#statements + 1] = statement
		if behaviour.failNext then
			local err = behaviour.failNext
			behaviour.failNext = nil
			return nil, err
		end
		if statement:find("last_insert_rowid", 1, true) then
			return { { id = behaviour.insertedId } }
		end
		if statement:match("^%s*SELECT") then
			return behaviour.rows
		end
		return {}
	end,
}

--------------------------------------------------------------------------
-- Minimal framework surface
--------------------------------------------------------------------------
local overrides = {}
local registered = {}

_G.SCPF = {
	Log = {
		Child = function()
			return {
				Debug = function() end, Info = function() end,
				Warn = function() end, Error = function() end,
			}
		end,
	},
	Config = {
		GetOr = function(id, fallback)
			local value = overrides[id]
			if value ~= nil then return value end
			return fallback
		end,
	},
	Persistence = {
		RegisterDriver = function(name, factory) registered[name] = factory end,
	},
}

dofile(root .. "scp_foundation/lua/scpf/persistence/sv_driver_sqlite.lua")

local S = SCPF.Persistence.SqliteDriver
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

local function last()
	return statements[#statements] or ""
end

local function findStatement(needle)
	for i = #statements, 1, -1 do
		if statements[i]:find(needle, 1, true) then return statements[i] end
	end
	return ""
end

--------------------------------------------------------------------------
-- Registration and schema
--------------------------------------------------------------------------
check("driver registered", registered["sqlite"] ~= nil)
check("driver factory returns the module", registered["sqlite"] and registered["sqlite"]() == S)
check("init succeeds", S.Init() == true)
eq("accounts table name", S.Tables.accounts, "scpf_accounts")
eq("characters table name", S.Tables.characters, "scpf_characters")
eq("grants table name", S.Tables.grants, "scpf_grants")
eq("audit table name", S.Tables.audit, "scpf_audit")

local creates = 0
for _, statement in ipairs(statements) do
	if statement:find("CREATE TABLE", 1, true) then creates = creates + 1 end
end
eq("four tables created", creates, 4)
check("character index created", table.concat(statements, "\n"):find("scpf_characters_steam", 1, true) ~= nil)

--------------------------------------------------------------------------
-- Escaping boundary
--------------------------------------------------------------------------
eq("quote is doubled", S.Escape("O'Brien"), "'O''Brien'")
eq("number is unquoted", S.Escape(42), "42")
eq("fraction keeps precision", S.Escape(1.5), "1.500000")
eq("boolean true is 1", S.Escape(true), "1")
eq("boolean false is 0", S.Escape(false), "0")
eq("nil is NULL", S.Escape(nil), "NULL")
eq("NaN is NULL", S.Escape(0 / 0), "NULL")
eq("infinity is NULL", S.Escape(math.huge), "NULL")

--------------------------------------------------------------------------
-- Characters: create, read, ownership
--------------------------------------------------------------------------
local id, err = S.CreateCharacter("76561198000000001", 1, "O'Brien", "scp096", '{"v":1}', 1000)
eq("create returns inserted id", id, 7)
check("create error is nil", err == nil, tostring(err))
local insert = findStatement("INSERT INTO scpf_characters")
check("insert carries the escaped name", insert:find("'O''Brien'", 1, true) ~= nil)
check("insert carries the job", insert:find("'scp096'", 1, true) ~= nil)

behaviour.rows = { { id = 7, steamid64 = "76561198000000001", slot = 1 } }
local row = S.GetCharacter(7, "76561198000000001")
check("owner read returns a row", row ~= nil)
check("read filters by owner", last():find("AND steamid64 = '76561198000000001'", 1, true) ~= nil)
check("read filters by id", last():find("WHERE id = 7", 1, true) ~= nil)

behaviour.rows = {}
check("empty result returns nil", S.GetCharacter(7, "76561198000000002") == nil)
check("foreign read still scopes by owner", last():find("AND steamid64 = '76561198000000002'", 1, true) ~= nil)
local updated, updateErr = S.UpdateCharacter(7, "76561198000000001", "New", "researcher", "{}", 2000)
check("owner update succeeds", updated == true, tostring(updateErr))
check("update scopes by owner", last():find("WHERE id = 7 AND steamid64 = '76561198000000001'", 1, true) ~= nil)

local deleted, deleteErr = S.DeleteCharacter(7, "76561198000000001")
check("owner delete succeeds", deleted == true, tostring(deleteErr))
check("delete scopes by owner", last():find("WHERE id = 7 AND steamid64 = '76561198000000001'", 1, true) ~= nil)

--------------------------------------------------------------------------
-- Failure degrades to an error, not an exception
--------------------------------------------------------------------------
behaviour.failNext = "database is locked"
local failedUpdate, failedErr = S.UpdateCharacter(7, "76561198000000001", "New", "researcher", "{}", 2000)
check("failed update returns false", failedUpdate == false)
eq("failed update returns the driver error", failedErr, "database is locked")

--------------------------------------------------------------------------
-- Audit and grants
--------------------------------------------------------------------------
S.WriteAudit({ ts = 1000, actor = "76561198000000001", action = "test", target = "", detail = "it's" })
check("audit escapes detail", last():find("'it''s'", 1, true) ~= nil)
check("audit writes five columns", last():find("(ts, actor, action, target, detail)", 1, true) ~= nil)

behaviour.rows = {}
S.RecentAudit(9999)
check("audit limit clamped to 500", last():find("LIMIT 500", 1, true) ~= nil)

S.SaveGrant("76561198000000001", "scpf.staff.breach", 0, "console")
check("grant upsert is a REPLACE", last():find("REPLACE INTO", 1, true) ~= nil)
check("grant keeps its permission", last():find("'scpf.staff.breach'", 1, true) ~= nil)

--------------------------------------------------------------------------
-- Table prefix is validated, never interpolated raw
--------------------------------------------------------------------------
overrides["scpf.persistence.table_prefix"] = "bad; DROP TABLE x;--"
check("init survives a hostile prefix", S.Init() == true)
eq("hostile prefix falls back", S.Tables.characters, "scpf_characters")

local joined = table.concat(statements, "\n")
check("hostile prefix never reaches SQL", joined:find("bad; DROP", 1, true) == nil)

overrides["scpf.persistence.table_prefix"] = nil

--------------------------------------------------------------------------
-- Missing library
--------------------------------------------------------------------------
local savedQuery = sql.Query
sql.Query = nil
local ok, initErr = S.Init()
check("init fails without a working sql library", ok == false)
eq("init explains the failure", initErr, "sql library unavailable")
sql.Query = savedQuery

print(("sqlite_spec: %d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
