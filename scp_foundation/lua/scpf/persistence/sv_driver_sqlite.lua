--[[----------------------------------------------------------------------------
    SCPF | persistence.driver.sqlite -- the only file that writes SQL
    ----------------------------------------------------------------------------
    GMod's `sql` library executes one statement at a time and has no bind API.
    That is a real constraint, not a reason to concatenate raw input. The rules
    here are deliberately narrow:

      * every value goes through `esc()`, which uses `sql.SQLStr` when present
        and quote-doubling otherwise; numbers are type-checked before they are
        formatted, booleans become 1/0, nil becomes NULL
      * table and column names are fixed constants plus a validated prefix --
        never taken from a caller, a client or a config value without a pattern
      * every statement is a single query; there is no string assembly of
        clauses from user input anywhere in this file
      * ownership is enforced in the WHERE clause (`id = ? AND steamid64 = ?`),
        so a stolen character id updates nothing

    If `mysqloo` is ever adopted, this driver is the only file that changes.
-----------------------------------------------------------------------------]]

if SCPF and SCPF.Persistence and SCPF.Persistence.SqliteDriver then return end

_G.SCPF = _G.SCPF or {}
local Persistence = SCPF.Persistence
if not Persistence then return end
if not sql then return end

local log = SCPF.Log.Child("persistence.sqlite")

local Sqlite = {}
Persistence.SqliteDriver = Sqlite

local PREFIX = "scpf_"

local function cfg(id, fallback)
	return SCPF.Config.GetOr(id, fallback)
end

local function tableName(suffix, allowed)
	local prefix = tostring(cfg("scpf.persistence.table_prefix", PREFIX) or PREFIX)
	if not prefix:match("^[%a_][%w_]*_$") then
		log.Error("invalid table prefix %q; falling back to %q", prefix, PREFIX)
		prefix = PREFIX
	end
	local name = prefix .. suffix
	if not name:match("^[%a_][%w_]*$") then
		return nil
	end
	return name
end

--------------------------------------------------------------------------
-- Escaping
--------------------------------------------------------------------------

--- Converts one Lua value into a SQL literal. This is the boundary: nothing
--- else in the framework produces SQL text.
--- @param value any
--- @return string
local function esc(value)
	local kind = type(value)

	if value == nil then return "NULL" end

	if kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then return "NULL" end
		if value % 1 == 0 then return string.format("%d", value) end
		return string.format("%.6f", value)
	end

	if kind == "boolean" then
		return value and "1" or "0"
	end

	local text = tostring(value)
	if sql and type(sql.SQLStr) == "function" then
		return sql.SQLStr(text)
	end
	return "'" .. text:gsub("'", "''") .. "'"
end

Sqlite.Escape = esc

--- Runs one statement. Returns a row table on success, nil + err on failure.
--- `sql.Query` answers with a table for rows, **nil** for an empty result set
--- and **false** on error -- three different things the callers should not have
--- to remember. Normalised here, once.
--- @param statement string
--- @return table|nil rows, string|nil err
local function query(statement)
	if type(statement) ~= "string" then return nil, "statement must be a string" end

	local rows = sql.Query(statement)
	if rows == false then
		local message = "sql error"
		if type(sql.LastError) == "function" then
			message = tostring(sql.LastError() or message)
		end
		return nil, message
	end
	if rows == nil then return {} end
	return rows
end

--- `sql.Query` returns every column value as a string, including INTEGER
--- columns ("7", not 7), and a SQL NULL as the string "NULL". Gameplay code
--- compares ids, slots and expiry stamps against numbers, so the driver turns
--- the numeric columns back into numbers here -- the one place that knows the
--- schema. Without this, `row.slot == 1` is `"1" == 1`: false. A stored
--- character can never be selected, and a grant's expiry cannot be compared.
--- @param value any
--- @return number|nil
local function numberOf(value)
	if value == nil then return nil end
	return tonumber(value)
end

--- @param row table
--- @return table
local function normaliseCharacter(row)
	if type(row) ~= "table" then return row end
	row.id = numberOf(row.id)
	row.slot = numberOf(row.slot)
	row.created = numberOf(row.created)
	row.updated = numberOf(row.updated)
	return row
end

--------------------------------------------------------------------------
-- Schema
--------------------------------------------------------------------------

-- Every statement a failed schema run rejected. `Init` reports the first one,
-- so a read-only or locked database fails the driver instead of "succeeding"
-- with no tables -- which used to look to the player like a character that
-- could not be selected.
local schemaErrors = {}

local function createTable(statement)
	local _, err = query(statement)
	if err then
		log.Error("schema: %s", err)
		schemaErrors[#schemaErrors + 1] = err
		return false, err
	end
	return true
end

function Sqlite.Init()
	schemaErrors = {}

	if type(sql) ~= "table" or type(sql.Query) ~= "function" then
		return false, "sql library unavailable"
	end

	local accounts = tableName("accounts")
	local characters = tableName("characters")
	local grants = tableName("grants")
	local audit = tableName("audit")
	if not accounts or not characters or not grants or not audit then
		return false, "could not build table names"
	end

	Sqlite.Tables = {
		accounts = accounts, characters = characters, grants = grants, audit = audit,
	}

	createTable(([[
		CREATE TABLE IF NOT EXISTS %s (
			steamid64 TEXT PRIMARY KEY,
			first_seen INTEGER NOT NULL DEFAULT 0,
			last_seen  INTEGER NOT NULL DEFAULT 0
		)]]):format(accounts))

	createTable(([[
		CREATE TABLE IF NOT EXISTS %s (
			id         INTEGER PRIMARY KEY,
			steamid64  TEXT NOT NULL,
			slot       INTEGER NOT NULL,
			name       TEXT NOT NULL DEFAULT '',
			job        TEXT NOT NULL DEFAULT '',
			data       TEXT NOT NULL DEFAULT '{}',
			created    INTEGER NOT NULL DEFAULT 0,
			updated    INTEGER NOT NULL DEFAULT 0,
			UNIQUE (steamid64, slot)
		)]]):format(characters))

	createTable(([[
		CREATE INDEX IF NOT EXISTS %s_steam ON %s (steamid64)]]):format(characters, characters))

	createTable(([[
		CREATE TABLE IF NOT EXISTS %s (
			steamid64  TEXT NOT NULL,
			perm       TEXT NOT NULL,
			expires    INTEGER NOT NULL DEFAULT 0,
			granted_by TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (steamid64, perm)
		)]]):format(grants))

	createTable(([[
		CREATE TABLE IF NOT EXISTS %s (
			id     INTEGER PRIMARY KEY,
			ts     INTEGER NOT NULL DEFAULT 0,
			actor  TEXT NOT NULL DEFAULT '',
			action TEXT NOT NULL DEFAULT '',
			target TEXT NOT NULL DEFAULT '',
			detail TEXT NOT NULL DEFAULT ''
		)]]):format(audit))

	if #schemaErrors > 0 then
		return false, ("could not create the schema: %s"):format(tostring(schemaErrors[1]))
	end

	return true
end

function Sqlite.Shutdown() end

--------------------------------------------------------------------------
-- Accounts
--------------------------------------------------------------------------

function Sqlite.EnsureAccount(steam64, now)
	local _, err = query(([[
		INSERT OR IGNORE INTO %s (steamid64, first_seen, last_seen)
		VALUES (%s, %s, %s)]]):format(
		Sqlite.Tables.accounts, esc(steam64), esc(now), esc(now)))
	if err then return false, err end

	_, err = query(([[
		UPDATE %s SET last_seen = %s WHERE steamid64 = %s]]):format(
		Sqlite.Tables.accounts, esc(now), esc(steam64)))

	return err == nil
end

function Sqlite.GetAccount(steam64)
	local rows = query(([[
		SELECT steamid64, first_seen, last_seen FROM %s WHERE steamid64 = %s LIMIT 1]]):format(
		Sqlite.Tables.accounts, esc(steam64)))
	if not rows or not rows[1] then return nil end
	local row = rows[1]
	row.first_seen = numberOf(row.first_seen)
	row.last_seen = numberOf(row.last_seen)
	return row
end

function Sqlite.TouchAccount(steam64, now)
	local _, err = query(([[
		UPDATE %s SET last_seen = %s WHERE steamid64 = %s]]):format(
		Sqlite.Tables.accounts, esc(now), esc(steam64)))
	return err == nil
end

--------------------------------------------------------------------------
-- Characters
--------------------------------------------------------------------------

function Sqlite.ListCharacters(steam64)
	local rows, err = query(([[
		SELECT id, steamid64, slot, name, job, data, created, updated
		FROM %s WHERE steamid64 = %s ORDER BY slot ASC]]):format(
		Sqlite.Tables.characters, esc(steam64)))
	if not rows then return nil, err end
	for i = 1, #rows do normaliseCharacter(rows[i]) end
	return rows
end

function Sqlite.GetCharacter(id, steam64)
	local rows = query(([[
		SELECT id, steamid64, slot, name, job, data, created, updated
		FROM %s WHERE id = %s AND steamid64 = %s LIMIT 1]]):format(
		Sqlite.Tables.characters, esc(id), esc(steam64)))
	if not rows or not rows[1] then return nil end
	return normaliseCharacter(rows[1])
end

function Sqlite.CreateCharacter(steam64, slot, name, job, dataJson, now)
	local _, err = query(([[
		INSERT INTO %s (steamid64, slot, name, job, data, created, updated)
		VALUES (%s, %s, %s, %s, %s, %s, %s)]]):format(
		Sqlite.Tables.characters,
		esc(steam64), esc(slot), esc(name), esc(job), esc(dataJson), esc(now), esc(now)))
	if err then return nil, err end

	local rows = query("SELECT last_insert_rowid() AS id")
	if not rows or not rows[1] then return nil, "could not read inserted id" end
	return tonumber(rows[1].id)
end

function Sqlite.UpdateCharacter(id, steam64, name, job, dataJson, now)
	local _, err = query(([[
		UPDATE %s SET name = %s, job = %s, data = %s, updated = %s
		WHERE id = %s AND steamid64 = %s]]):format(
		Sqlite.Tables.characters,
		esc(name), esc(job), esc(dataJson), esc(now), esc(id), esc(steam64)))
	return err == nil, err
end

function Sqlite.DeleteCharacter(id, steam64)
	local _, err = query(([[
		DELETE FROM %s WHERE id = %s AND steamid64 = %s]]):format(
		Sqlite.Tables.characters, esc(id), esc(steam64)))
	return err == nil, err
end

--------------------------------------------------------------------------
-- Grants
--------------------------------------------------------------------------

function Sqlite.ListGrants(steam64)
	local rows, err = query(([[
		SELECT perm, expires, granted_by FROM %s WHERE steamid64 = %s]]):format(
		Sqlite.Tables.grants, esc(steam64)))
	if not rows then return nil, err end
	for i = 1, #rows do rows[i].expires = numberOf(rows[i].expires) end
	return rows
end

function Sqlite.SaveGrant(steam64, perm, expires, grantedBy)
	local _, err = query(([[
		REPLACE INTO %s (steamid64, perm, expires, granted_by)
		VALUES (%s, %s, %s, %s)]]):format(
		Sqlite.Tables.grants, esc(steam64), esc(perm), esc(expires), esc(grantedBy)))
	return err == nil, err
end

function Sqlite.DeleteGrant(steam64, perm)
	local _, err = query(([[
		DELETE FROM %s WHERE steamid64 = %s AND perm = %s]]):format(
		Sqlite.Tables.grants, esc(steam64), esc(perm)))
	return err == nil, err
end

--------------------------------------------------------------------------
-- Audit
--------------------------------------------------------------------------

function Sqlite.WriteAudit(row)
	local _, err = query(([[
		INSERT INTO %s (ts, actor, action, target, detail)
		VALUES (%s, %s, %s, %s, %s)]]):format(
		Sqlite.Tables.audit,
		esc(row.ts or os.time()), esc(row.actor or ""), esc(row.action or ""),
		esc(row.target or ""), esc(row.detail or "")))
	return err == nil, err
end

function Sqlite.RecentAudit(limit)
	limit = math.floor(tonumber(limit) or 50)
	if limit < 1 then limit = 1 end
	if limit > 500 then limit = 500 end

	local rows, err = query(([[
		SELECT ts, actor, action, target, detail FROM %s
		ORDER BY id DESC LIMIT %s]]):format(Sqlite.Tables.audit, esc(limit)))
	if not rows then return nil, err end
	for i = 1, #rows do rows[i].ts = numberOf(rows[i].ts) end
	return rows
end

Persistence.RegisterDriver("sqlite", function() return Sqlite end)
