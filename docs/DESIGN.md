# Design

## Goals

1. **Small dependable core, feature modules with declared dependencies.** A broken SCP should not
   take down chat.
2. **Server authority everywhere.** The client may express intent (a role id, a slot, a channel) and
   nothing else. It never sends a SteamID, a job, a rank, a money amount, damage, or a permission.
3. **One owner per concern.** One logger, one config schema, one network registry, one permission
   resolver, one persistence layer, one containment state machine.
4. **Explicit failure.** A missing optional addon or a dead database degrades one feature and says so;
   it never half-applies and never silently indexes through a nil global.

## Realm model

Garry's Mod runs two Lua states. SCPF mirrors that honestly:

- `sh_*.lua` is included **twice**, once per realm, and may only contain definitions and pure logic.
  It must never write server state into a table at file scope.
- `sv_*.lua` is included only on the server and never sent to clients.
- `cl_*.lua` is sent with `AddCSLuaFile` and included only on the client; it contains presentation and
  input only.

The module loader performs the `AddCSLuaFile` calls (server) and the `include` calls (matching realm)
from the manifest, so no file needs to know its own realm wiring.

## Module loader

`lua/autorun/scpf.lua` is the only auto-loaded file. It creates `SCPF`, loads
`core/sh_modules.lua` and `manifest.lua`, then calls `SCPF.Modules.Boot()`.

The loader:

1. validates every module (`id`, `realm`, `files`, `depends`), rejecting duplicates, path traversal,
   unknown/self/cyclic dependencies and non-client modules that depend on client-only ones;
2. derives load order with a **stable topological sort** (manifest order breaks ties), so the order is
   deterministic and declared once;
3. loads each file with `pcall(include, path)`, recording `loaded` / `failed` / `skipped` / `inactive`;
4. skips the dependants of a failed module and continues booting the rest;
5. in dev mode, snapshots `_G` before each file and warns about any new global other than `SCPF`.

Failure is a first-class state: `SCPF.Modules.GetReport()` is what `scpf_status` prints.

## Module dependency graph

```
core.log
  └─ core.util
       ├─ core.config ── config.defaults ── config.store (sv)
       ├─ core.net
       ├─ core.permissions ── permissions.server (sv) / permissions.client (cl)
       ├─ core.integrations
       ├─ core.commands
       └─ persistence.api ── driver.memory (sv) ─┐
                          └─ driver.sqlite (sv) ─┴─ persistence.server (sv)

config.defaults
  └─ roles.definitions
       ├─ roles.server (sv) ── roles.adapter.darkrp (optional)
       ├─ roles.client (cl)
       └─ character.shared
            ├─ character.server (sv)
            └─ character.client (cl)

character.server
  ├─ chat.shared ── chat.server (sv) / chat.client (cl)
  ├─ menu (cl)
  └─ staff.server (sv) ── audit.server (sv)

facility.shared
  └─ facility.server (sv)
       └─ containment.shared
            └─ containment.server (sv)
                 ├─ scp.173 (sv)
                 └─ scp.096 (sv)

hud.client (cl, reads net + config only)
```

Arrows mean "must load after". Client-only modules are leaves; nothing outside the client realm
depends on them, and the loader rejects a manifest that tries.

## Namespace and naming rules

- One global: `SCPF`. Everything else is a field, and the loader reports leaks.
- Subsystems are tables: `SCPF.Config`, `SCPF.Net`, `SCPF.Roles`, `SCPF.Persistence`, …
- Network strings, hooks, convars, timers and commands are all prefixed `scpf.` / `scpf_` /
  `SCPF.` and are registered through one helper each. The registry rejects duplicate ids at boot,
  which removes the "last registration silently wins" class of bug.
- File names say realm and purpose: `sv_character.lua`, `cl_hud.lua`, `sh_config.lua`.

## Configuration

Schema first, values second, overrides last:

1. each module defines its settings with `SCPF.Config.Define{...}` — id, type, default, bounds,
   description, category, `clientVisible`, `persist`;
2. `Define` validates the **default** immediately, so a bad default fails at boot with the id named;
3. overrides from `data/scpf/config.json` are validated one by one; unknown ids, wrong types and
   out-of-range values are rejected and logged, and the default stays;
4. `Config.ClientPayload()` exists to build the `clientVisible` subset, but **no synchronisation
   message is registered yet** (`docs/NET-PROTOCOL.md`, pending); clients currently read defaults,
   which is safe because those values only affect drawing.

Types are explicit (`boolean`, `number`, `string`, `enum`, `color`, `vector`, `list`, `flags`) and
coercion is centralised in `Config.Validate`, which is pure and covered by specs.

## Network protocol

`SCPF.Net.Register(id, def)` declares a message **once**, in the module that owns it:

```lua
SCPF.Net.Register("scpf.character.select", {
  direction = "c2s",
  rate = { limit = 3, window = 5 },
  fields = { slot = { type = "number", int = true, min = 1, max = 8, required = true } },
  handler = function(ply, msg) ... end,
})
```

Every `c2s` payload is validated before the handler runs:

- payload must be a table (or absent for a fieldless message);
- unknown keys are rejected, not ignored — this catches client-side version skew and smuggling;
- each field enforces `type`, `int`, `min`, `max`, `maxLen`, `enum`, `required`;
- strings are sanitised server-side (control characters, NUL) and length-capped before use;
- a per-player token bucket (`rate.limit` per `rate.window`) drops floods and counts violations;
- the handler runs inside `pcall`, so a bug returns an error to the log instead of a Lua panic;
- `IsValid(ply)` is checked before the handler.

Server→client payloads are validated too, in development, because a server-side typo is otherwise a
silent client crash. Payloads are never broadcast unless the message is explicitly marked public;
private data is sent per player. `docs/NET-PROTOCOL.md` is generated from the registry.

## Permissions

Three layers, resolved in order, deny by default:

1. **Engine groups** — `superadmin` implies `*`; `admin` implies every permission registered with
   `adminByDefault` (default true for `scpf.staff.*`).
2. **Explicit grants** — rows in `scpf_grants`, with optional expiry, written only by
   `scpf.staff.grant`, each write audited.
3. **Resolvers** — `SCPF.Permissions.RegisterResolver(id, fn, priority)` lets a server map ULX/SAM
   groups or a Discord role sync into `scpf.*` permissions without the core knowing about them.

The job/role layer contributes a resolver rather than being special-cased, so `Permissions` has no
dependency on `Roles`. Wildcards are matched by explicit prefix (`scpf.staff.*`), never by substring.

The client holds a mirrored read-only set for UI gating. Every action is re-checked server-side;
a client's `Has` result is never accepted as authority.

## Persistence

Repository pattern, not raw SQL scattered through gameplay code:

- `persistence/sh_persistence.lua` defines the API (`EnsureAccount`, `ListCharacters`,
  `CreateCharacter`, `UpdateCharacter`, `DeleteCharacter`, grants, audit) and delegates to a driver.
- `sv_driver_sqlite.lua` is the only file containing SQL. Table names come from a validated config
  prefix and a fixed allowlist; values are coerced by type and escaped through one function; `sql`
  errors are logged and returned, never metatable-patched.
- `sv_driver_memory.lua` implements the same API in Lua tables for tests and for degraded operation.
- `sv_persistence.lua` picks the driver, and on failure logs once and falls back to memory with
  `status = "degraded"` — the server stays up and says what happened.

GMod's `sql.Query` takes no bindings. `sql.QueryTyped` adds `?` binding, but only on builds from
2025-05-29 onward, so a `sql.SQLStr` path is still required for older servers. The mitigation here is
structural — one file, one escape function, typed values, allowlisted identifiers — rather than
per-call discipline. `docs/DATABASE.md` describes the upgrade to `QueryTyped` when the minimum build
allows it.

## Character and identity separation

- **Account** = SteamID64. Created and touched by the server on connect; never supplied by the client.
- **Character** = a row owned by an account: name, role, and a JSON data blob (progression, currency,
  flags). Slot-scoped, unique per `(steamid64, slot)`.
- Every read and write is scoped by the server's `ply:SteamID64()`. A client may name a slot or a
  character id; the server resolves ownership itself and rejects anything it does not own.
- Character data is validated before it is persisted (name shape, allowed role, data version) and
  again on load, so a corrupt row degrades to "no character" instead of a broken session.
- Selecting a character applies role → model → health/armour → loadout → spawn. It never trusts a
  role, model or team from the client.

## Chat

Channels are data (`ic`, `lo`, `ooc`, `dept`, `radio`, `staff`, `me`) with a kind
(`proximity` / `global` / `department` / `staff`), a radius, a colour and a permission. The server
computes the audience for each line — proximity by distance, department by role department, staff by
`scpf.staff.chat` — and sends the rendered line only to those players. The client renders
`scpf.chat.line`; it has no audience logic and cannot address a channel illegally.

Rate limiting is per player and per channel; text is sanitised and length-capped; `/me` is a
proximity emote, not a global broadcast.

## HUD and menus

`hud.client` draws an identity card, alert banner and radio feed from a small server-pushed state
snapshot (sent on change, not polled). `menu.client` is a Derma panel: character list, role list
grouped by department with availability. Every action it performs is a validated `c2s` message; the
menu never predicts a successful role change.

`Think`/`HUDPaint` only draw. World scans (e.g. SCP observation) run on a bounded timer over a small
entity list, not per frame.

## Facility and containment

Containment is a **state machine**, not a job transition:

```
contained --Breach(id, actor, reason)--> breached --Recontain(...)--> contained
```

- `SCPF.Containment.RegisterSCP{ id, class, roleId, model, alertLevel, behaviour }` is the registry.
- `Breach` validates permission (`scpf.staff.containment`), SCP existence, current state and the
  breach cooldown; it sets the facility alert, starts the breach window, notifies clients and writes
  an audit row. Recontain does the reverse.
- Breach cooldown, alert level and auto-recontain seconds are config
  (`scpf.containment.*`). Population-aware pacing (minimum combatants, maximum concurrent breaches)
  is **not implemented** — it is a roadmap item, listed in `ROADMAP.md`.
- Per-SCP behaviour lives in `scpf/sv_scp_*.lua` and reads containment state; it never mutates it
  directly. SCP-173 freezes while observed and moves when unobserved; SCP-096 enrages on being seen.

## Integrations

`core/sh_integrations.lua` provides `Register`, `Detect`, `Get` (nil when absent) and `Require`
(logs once, returns nil). Adapters register themselves:

- `roles/sv_adapter_darkrp.lua` registers a DarkRP job backend and is only consulted when
  `scpf.roles.backend` resolves to `darkrp`.
- `economy/sv_backend_darkrp.lua` registers a DarkRP wallet backend, consulted only when
  `scpf.economy.backend` resolves to `darkrp`.
- The core only probes for `DarkRP`, `ULX`, `ServerGuard`, `FAdmin` and `SAM` as globals in
  `core/sh_integrations.lua`; no gameplay module indexes them.

A missing optional addon returns `nil`; callers check and degrade. There is no "hard dependency on an
undocumented global".

## Degradation strategy

| Failure | Behaviour |
|---|---|
| a module fails to include | its dependants are skipped; everything else boots; `scpf_status` names it |
| SQLite unavailable | one error log, memory driver, `status = degraded`; server keeps running |
| DarkRP absent | native team backend and character-blob balance; DarkRP adapters not used |
| permission resolver absent | deny by default |
| client sends malformed payload | rejected before the handler, violation counted, no state change |
| a handler throws | `pcall` boundary logs and returns; no partial broadcast |
| shutdown | `ShutDown` hook saves dirty characters and flushes the audit buffer |

## Risk → rule mapping

Evidence for each row is in `docs/recon/atlas-risk-register.md` (paths only; no secrets reproduced).

| Risk found in the old framework | Rule in the new one |
|---|---|
| `atlas_department/.../sv_deptmoneysys.lua:322-324` credits before the balance check | no module mutates balances directly; `SCPF.Economy.Apply` checks, writes once and audits, and a refused change writes nothing |
| `atlas_department/...:356` unbounded `net.ReadInt(32)` | every numeric net field declares `min`/`max`/`int` |
| `atlas_inventory/.../sv_inventory.lua:395-419` raw client item ids | opaque ids resolved against the server's own table; ownership re-checked |
| `atlas_character/.../sv_character.lua:53-64` client-picked team/model | client may only name a role id; `Roles.CanJoin` decides; model comes from the role definition |
| `atlas_character/...:308-309` `PrintTable(payload)` | structured logger with levels; payload text never logged above debug |
| `atlas_verify/.../sv_verify.lua:3-7` credentials in source | no credentials in the project; `Secrets` are environment/config outside the addon |
| `atlas_verify/...:80-82` unthrottled DB query per message | per-message rate limit before any work |
| `atlas_breach/.../sv/core.lua:104-112` client-dispatched method string | c2s messages are fixed handlers, not dispatch tables keyed by client strings |
| `atlas_vents/.../sv_vents.lua:90-97` commented-out faction check, PIN 1234 | permission check + attempt counter + audited interaction |
| `atlas_core/.../sv_errordetection.lua:1-7` patches `sql`'s metatable | engine libraries are never modified; the persistence layer handles errors |
| `atlas_hud/.../sv_scprphud.lua:21-33` unbounded NW strings | bounded text fields; targeted net messages, not NW vars |
| 60 `sql.Query` sites using `..` | SQL exists in one driver file with typed values and one escaper |
| `atlas_department`, `atlas_inventory`, `_levelsys` all write money | one owner per concern: `SCPF.Economy.Apply` is the only balance writer |
| 19 addon dirs with no `autorun` entry | every module is in the manifest; orphan files fail the boot report |
| `atlas_character/sh_char_load.lua:1` `CHARACTER = {}` resets state | loader is idempotent and records state; no module resets a namespace on re-include |
