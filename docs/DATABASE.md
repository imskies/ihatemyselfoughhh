# Database

## Status

| Item | State |
|---|---|
| Repository API (`persistence/sh_persistence.lua`) | present |
| Memory driver (`persistence/sv_driver_memory.lua`) | present; used for tests and as the degraded fallback |
| SQLite driver (`persistence/sv_driver_sqlite.lua`) | present; creates the four tables below at boot. Schema statements, escaping and ownership clauses are exercised offline against a recording `sql` facade (`tests/specs/sqlite_spec.lua`); not yet run against a live GMod `sql` library |
| MySQL driver | not planned for this phase |

The schema below matches `sv_driver_sqlite.lua` (`Sqlite.Tables`, `CREATE TABLE` block). If the two ever
disagree, the driver is authoritative and this file is the bug.

## Tables

Table names are `scpf_` + a fixed suffix. The prefix comes from `scpf.persistence.table_prefix`
(validated: `^[%a_][%w_]*_$`), and the suffix is a hardcoded allowlist — no identifier ever comes from
a player or a message.

### `scpf_accounts`

One row per Steam account. Identity only; no gameplay data.

| Column | Type | Notes |
|---|---|---|
| `steamid64` | TEXT PRIMARY KEY | server-supplied `ply:SteamID64()` |
| `first_seen` | INTEGER NOT NULL DEFAULT 0 | Unix seconds |
| `last_seen` | INTEGER NOT NULL DEFAULT 0 | Unix seconds, updated on connect |

### `scpf_characters`

One row per character slot. `data` is a JSON blob owned by the character module.

| Column | Type | Notes |
|---|---|---|
| `id` | INTEGER PRIMARY KEY | auto-increment rowid |
| `steamid64` | TEXT NOT NULL | owner; every query filters on it |
| `slot` | INTEGER NOT NULL | 1..`scpf.character.max_slots` |
| `name` | TEXT NOT NULL | validated display name, 2–32 chars |
| `job` | TEXT NOT NULL | role id, validated against `SCPF.Roles` on load |
| `data` | TEXT NOT NULL DEFAULT '{}' | JSON: progression, currency, flags, inventory (when added) |
| `created` | INTEGER NOT NULL DEFAULT 0 | Unix seconds |
| `updated` | INTEGER NOT NULL DEFAULT 0 | Unix seconds |

`currency` inside `data` is written only by `SCPF.Economy.Apply`. When the DarkRP wallet backend is
active the field stays 0 and the wallet is authoritative; the framework never keeps two live balances
for one account.

Constraints: `UNIQUE(steamid64, slot)`, index `<prefix>characters_steam` on `steamid64`.
The unique constraint is the slot rule: two creates for the same slot must fail at the database, not
just in Lua, so a race cannot produce two characters in one slot.

### `scpf_grants`

Explicit permissions. Expiry is a Unix timestamp, `0` = permanent.

| Column | Type | Notes |
|---|---|---|
| `steamid64` | TEXT NOT NULL | grantee |
| `perm` | TEXT NOT NULL | `scpf.*` identifier, validated before write |
| `expires` | INTEGER NOT NULL DEFAULT 0 | checked on read |
| `granted_by` | TEXT NOT NULL DEFAULT '' | actor SteamID64 or `console` |
| PRIMARY KEY | `(steamid64, perm)` | one row per permission |

### `scpf_audit`

Append-only record of privileged actions. No update or delete path in normal operation.

| Column | Type | Notes |
|---|---|---|
| `id` | INTEGER PRIMARY KEY | ordering |
| `ts` | INTEGER NOT NULL | Unix seconds |
| `actor` | TEXT NOT NULL | SteamID64 or `console` |
| `action` | TEXT NOT NULL | e.g. `alert.set`, `containment.breach`, `grant.add`, `economy.credit` |
| `target` | TEXT NOT NULL DEFAULT '' | SteamID64, SCP id, role id |
| `detail` | TEXT NOT NULL DEFAULT '' | short reason/context, length-capped |

Retention: `scpf.persistence.audit_retention_days` (default 30, `0` = keep forever). Pruning runs at
boot, not on a timer, so a long-running server does not accumulate an unbounded table between restarts.

## Column types at the driver boundary

`sql.Query` does not preserve column types. It returns **every** value as a string -- INTEGER columns
included (`"7"`, not `7`) -- a SQL NULL as the string `"NULL"`, `nil` for an empty result set and
`false` on error. The SQLite driver converts all of that at the boundary, in `query()` and the read
functions: the numeric columns above come back as Lua numbers, and the three return shapes become
rows-or-error.

Gameplay code therefore only ever sees typed values. This is not cosmetic: in Lua, a slot read as
`"1"` never equals the `1` the client sends, which is exactly how every stored character became
unselectable; and an expiry read as a string cannot be compared with `os.time()`, which made a stored
grant throw. If you add a read function to the driver, normalise its numeric columns the same way.

## Why there is no prepared statement

Garry's Mod's `sql` library exposes `sql.Query(string)`; it has **no parameter binding**. The only
safe primitives are:

- `sql.SQLStr(value)` to quote and escape a string, and
- explicit numeric coercion before interpolation.

The reference framework used string concatenation at 60 call sites and got it wrong at least once
(`atlas_department/.../sv_deptmoneysys.lua:109,324`). SCPF removes the opportunity instead of relying
on discipline:

1. **One file contains SQL.** Nothing outside `sv_driver_sqlite.lua` may reference `sql`.
2. **Typed values.** The repository API passes numbers as numbers and strings as strings; the driver
   coerces with `tonumber`/`tostring` and rejects anything else. A table or function argument is an
   error, not a `tostring` surprise.
3. **One escaper.** All strings go through a single local function that prefers `sql.SQLStr` when
   available and otherwise doubles quotes inside a quoted literal.
4. **Allowlisted identifiers.** Table names come from the validated prefix plus a constant suffix;
   column names are literals in the driver.
5. **No client values reach SQL.** Messages carry slot numbers, role ids and reason strings; the
   SteamID64 is always the server's own `ply:SteamID64()`. Reason strings are sanitised and
   length-capped by the net schema before they get near the driver.
6. **Errors are values.** `sql.Query` returns `nil, err`; the driver logs once and returns failure to
   the repository, which returns it to the caller. Nothing patches the engine table (contrast
   `atlas_core/.../sv_errordetection.lua`).

A lint rule should fail CI if `sql.Query` appears outside `persistence/sv_driver_sqlite.lua`.

## Where the file lives

GMod's server-side SQLite database is a single file in the server root (`garrysmod/sv.db`, or the
`srv/sv.db` path on some hosts). The framework does not change that setting. All SCPF tables live in
that database.

## Backup and restore

1. Stop the server (or at least remove it from service). SQLite writes are not safe to copy mid-write.
2. Copy the whole database file, not just the SCPF tables — the file is the unit of consistency.
3. To restore, stop the server, replace the file, start, then run `scpf_status` and confirm persistence
   is `ready` (not `degraded`).
4. To reset only SCPF data, drop `scpf_accounts`, `scpf_characters`, `scpf_grants`, `scpf_audit` and
   restart; the driver recreates them. **This deletes every character and grant.** Export first.

## Degraded mode

If the driver cannot open the database, `persistence.server` logs one error and switches to the memory
driver. The server stays up, characters work for the session, and nothing survives a restart.
`scpf_status` reports `persistence: degraded`. Do not treat a degraded server as healthy — fix the
database before accepting players.

## Migration from the reference

The reference stored characters through a remote HTTP service, not SQL. There is no row-level import
path, and none is provided: create characters fresh. If you must import, write a one-off script that
maps `atlas_characters` columns (`first_name`, `last_name`, `description`, `preferred_model`, `height`,
`team`) into the `data` JSON blob and resolves `team` to a SCPF role id; do not copy SteamIDs into the
repository.
