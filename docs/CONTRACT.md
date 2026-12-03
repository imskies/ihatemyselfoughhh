# SCPF internal contract

Authoritative for every module. If code disagrees with this file, the code is wrong.

## Namespace & files

- Single global: `SCPF`. No other globals may be created (the loader warns).
- Layout: `SCPF.<Subsystem>` tables. Subsystems: `Log`, `Util`, `Config`, `Net`, `Permissions`,
  `Commands`, `Modules`, `Integrations`, `Roles`, `Persistence`, `Character`, `Chat`, `HUD`,
  `Menu`, `Audit`, `Staff`, `Facility`, `Containment`, `Economy`.
- Files are `sh_*` (both realms), `sv_*` (server), `cl_*` (client), under `lua/scpf/<area>/`.
  Each file starts with `if SCPF and SCPF.X then return end` (or is a logic file with no table).
- Module list, realm and `depends` live only in `lua/scpf/manifest.lua`.
- Lua 5.1 / LuaJIT only: no `goto`, no `continue`, no `//`, no bitwise ops, no `utf8` library.
- No `print` in gameplay code: use `SCPF.Log` (child loggers via `SCPF.Log.Child("area")`).

## Logging

```lua
local log = SCPF.Log.Child("roles")
log.Info("...") log.Warn("...") log.Error("...") log.Debug("...")
```

## Config

```lua
SCPF.Config.Define{ id="scpf.core.x", type="number", default=5, min=0, max=10,
                    int=true, category="Core", description="..." }
SCPF.Config.Get(id)            -- value (nil + one warning if unknown)
SCPF.Config.Set(id, v)         -- -> ok, err ; validates
SCPF.Config.Validate(type, v, def) -- -> ok, coerced, err  (pure, testable)
```
Types: `boolean`, `number`, `string`, `enum`, `color`, `vector`, `list`, `flags`.
`clientVisible=true` only for display-only values. Never use client config for authority.
`data/scpf/config.json` is applied at file scope after the defaults, before persistence and roles
resolve their boot settings; a later reload cannot change a value that was already baked in.

## Network

```lua
SCPF.Net.Register("scpf.area.action", {
  direction = "c2s" | "s2c" | "both",
  fields = { slot = { type="number", int=true, min=1, max=8, required=true },
             reason = { type="string", maxLen=64 } },
  rate = { limit = 5, window = 2 },          -- c2s only
  handler = function(ply, payload) end,       -- server
  onReceive = function(payload) end,          -- client
})
SCPF.Net.Send(id, plyOrNilForBroadcast, payload)   -- server->client
SCPF.Net.Send(id, nil, payload)                    -- client->server
```
Payload fields are validated, coerced, unknown keys rejected, length/range/enum enforced.
`Net.ValidateFields(fields, payload)` must stay a pure function.

## Permissions

```lua
SCPF.Permissions.Register("scpf.staff.breach", { description = "..." })  -- adminByDefault auto for scpf.staff.*
SCPF.Permissions.Has(ply, "scpf.staff.breach")   -- server authoritative
SCPF.Permissions.HasAny(ply, {...})
SCPF.Permissions.Explain(ply, perm)              -- allowed, source
```
Deny by default. Wildcards: `scpf.*`, `scpf.staff.*`. Never trust a client permission claim.
Persisted grants are loaded on `PlayerInitialSpawn`; expiry is checked on read.

## Commands

```lua
SCPF.Commands.Register("scpf_alert", {
  permission = "scpf.staff.facility", minArgs = 1, maxArgs = 2,
  usage = "scpf_alert <green|yellow|red|black> [reason]",
  run = function(actor, args, reply) ... return true end,
})
```
`reply` prints to chat for players / console otherwise. Every command must set `permission`
unless `consoleOnly = true`. Handler failures are caught and reported.

## Roles

```lua
SCPF.Roles.Register(def)  -- validated: id, name, department, rank, colour, model, hp,
                          -- loadout, limit, permissions, access, spawnGroup, scpId
SCPF.Roles.Get(id) / GetAll() / GetByDepartment(dept)
SCPF.Roles.CanJoin(ply, id) -> ok, reason
SCPF.Roles.GetPlayerRole(ply) -> roleId
SCPF.Roles.Apply(ply, id) -> ok, err      -- server only, authoritative
```

## Persistence

Repository API only. No SQL outside `sv_driver_sqlite.lua`.

```lua
SCPF.Persistence.Ready() -> bool
SCPF.Persistence.EnsureAccount(steam64, now) -> ok
SCPF.Persistence.ListCharacters(steam64) -> rows|nil
SCPF.Persistence.CreateCharacter(steam64, slot, name, job, dataJson, now) -> id|nil, err
SCPF.Persistence.UpdateCharacter(id, steam64, name, job, dataJson, now) -> ok, err
SCPF.Persistence.DeleteCharacter(id, steam64) -> ok
SCPF.Persistence.ListGrants(steam64) / SaveGrant(...) / DeleteGrant(...)
SCPF.Persistence.WriteAudit(row) / RecentAudit(limit)
```
Drivers: `memory`, `sqlite`. Server falls back to memory and logs `degraded`.
`Ready()` is true whenever a driver can serve reads and writes, including the
memory fallback; `Status` (`ok` | `degraded`) says whether the store is durable.
Writes are synchronous; callbacks are not used. Every value is parameterised.

## Characters

```lua
SCPF.Character.ValidateName(name) -> ok, clean, err
SCPF.Character.NewData(roleId) -> table
SCPF.Character.Serialize(data) / Deserialize(json)
SCPF.Character.GetActive(ply) -> table|nil
SCPF.Character.Save(ply) -> ok
```
Account = SteamID64. Character = gameplay row owned by that account. Client never supplies its SteamID.

## Economy

```lua
SCPF.Economy.Get(ply)                           -- -> amount|nil, err
SCPF.Economy.CanAfford(ply, amount)             -- -> boolean
SCPF.Economy.Apply(ply, delta, reason[, actor]) -- -> ok, newBalance|err
SCPF.Economy.Compute(balance, delta[, max])     -- pure: -> ok, newBalance|nil, err
```

Server-only except `Compute`, which is pure and shared. `Apply` is the only
write path: read, check, write once, audit row, then `SCPF.EconomyChanged`. A refused change writes no balance and no audit row. A
negative delta that would take the balance below zero is refused, never clamped
to zero; a credit above `SCPF.Economy.MaxBalance` (1e12, the character loader's
ceiling) is clamped. Amounts are rounded to hundredths.

Backends are registered, like persistence drivers: `character` (the active
character blob) and `darkrp` (the DarkRP wallet). `scpf.economy.backend` is
`auto` (DarkRP when present), `character` or `darkrp`; the character backend is
the fallback. The character backend only marks the session dirty —
`Character.Save` remains the single SQL writer. No other module may write
`data.currency` or a DarkRP wallet, and none may move money outside `Apply`.

## Chat

Channels are data: `ic`, `lo`, `ooc`, `dept`, `radio`, `staff`, `me`. Server decides audience;
client only renders `scpf.chat.line`. No client-side audience logic.

## Facility / Containment

```lua
SCPF.Facility.GetAlert() -> id ; SCPF.Facility.SetAlert(id, actor, reason)
SCPF.Containment.RegisterSCP{ id="173", class="euclid", roleId="scp173", ... }
SCPF.Containment.Breach(id, actor, reason) -> ok, err
SCPF.Containment.Recontain(id, actor, reason) -> ok, err
SCPF.Containment.GetState(id) -> "contained"|"breached"
SCPF.Containment.HasLineOfSight(observer, target) -> bool
```

Actor arguments are `Player|string|nil` and are formatted only by
`SCPF.Util.ActorIdentity(actor) -> id, name`: a player yields SteamID64 (or
`"unknown"`) and nickname, a non-empty string is both id and name, and an
empty string, nil or any other value is `"console"`. Audit records, the
`granted_by` column, facility state and the staff net payloads all use it.

## SCP behaviour base (server)

`scp.base` owns tracking, the per-SCP timer, speeds, contact kills, observation
scanning and lifecycle. An SCP module supplies data and one `step`:

```lua
SCPF.SCPBase.Attach(SCP, {
  name = "SCP173", roleId = "scp173", scpId = "173",
  defaults = { speed = 420, ... }, configIds = { killRange = "kill_range" },
  flag = "scpf.scp173.frozen",
  step = function(ply, state, now, breached) ... end,
})
```

There is one config namespace (`scpf.<roleId>.*`), one NWBool flag, and one
`step` per SCP. `SCPF.SCPBase.CanKill(distance, range)` is the pure kill rule
the base applies; an SCP does not override it.

Attach adds `ROLE_ID`, `SCP_ID`, `TIMER`, `Cfg`, `HasRole`, `SetSpeeds`, `SetFlag`,
`RestoreSpeeds`, `ClearState`, `TryKill`, `KillNearby`, `CountObservers`,
`FindObserver`, `TrackPlayer`. Kill cooldowns are per victim.
`step` errors are caught and logged; they do not stop the timer.

## Module hygiene

- Clean up in `PlayerDisconnected` / `ShutDown`; no per-frame polling over all players.
- Timers: named (`SCPF.<area>.<purpose>`), removed on shutdown.
- Hooks: name `SCPF.<area>.<purpose>`.
- Never write to DarkRP or GMod core; integrate through `SCPF.Integrations`.
- Optional dependency missing => log once, disable that feature, keep running.
