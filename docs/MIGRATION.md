# Migration from the Atlas stack

Reference: `reference/atlas-stuff/` (`imskies/ihatemyselfoughhh@a68b823`), 96 addon directories.
Evidence: [`recon/atlas-systems.md`](recon/atlas-systems.md). This is a **rewrite map**, not a port
guide: no file from the reference is copied, and no third-party code is vendored.

## Verdicts

Legend: **Retain** = idea kept and rebuilt · **Redesign** = same purpose, new implementation ·
**Defer** = not in this commit, interface specified in `ROADMAP.md` · **Drop** = deliberately not
carried over.

| Old addon | Lines | Verdict | New equivalent | Evidence / reason |
|---|---:|---|---|---|
| `atlas_core` | 303 | Redesign | `core/` (log, util, config, net, permissions, commands, modules) | validators worth keeping; rate limiter keys by `UserID` and never cleans up; `sql` metatable patch removed |
| `atlas_character` | 3,432 | Retain concept, redesign | `character/` | account/character split and ownership-scoped reads are the best idea in the tree; replace delete-then-create edit, payload printing, DarkRP coupling |
| `atlas_data` | 270 | Redesign | `persistence/` | repository-shaped API kept; HTTP service replaced by memory/sqlite drivers with a local fallback |
| `atlas_chat` | 94 | Defer (as shortcuts) | `chat/` covers channels; `!rules`/`!store` shortcuts not implemented | reference had no chat system, only URL shortcuts and an unreceived `Atlas.ClearChat` |
| `atlas_hud` | 1,170 | Redesign | `hud/cl_hud.lua` | one namespaced receive-only module; no DarkRP calls, no NW text |
| `atlas_department` | 2,506 | Defer | none yet; department budgets are a roadmap item | money dupe at `sv_deptmoneysys.lua:322-324`; string-concatenated SQL; does not compile |
| `atlas_inventory` | 9,669 | Defer | interface in `ROADMAP.md` | 29 net strings, raw client item ids, 7 files fail syntax; rebuild small, do not port |
| `atlas_progression` | 734 | Defer | interface in `ROADMAP.md` | double-included config, destructive monthly `DROP TABLE`, concatenated SteamID |
| `atlas_enforcer` | 2,848 | Redesign (partly shipped) | `staff/sv_audit.lua`, `staff/sv_staff.lua`, `permissions/` | ban/warn persistence deferred; the audit log and permission-gated commands ship now |
| `atlas_breach` | 1,257 | Retain concept, redesign | `containment/`, `facility/` | client-dispatched method string removed; state machine + audit + alert level |
| `atlas_environment` | 557 | Drop | none | client ambience only, 6 files do not compile |
| `atlas_event` | 590 | Drop framing, keep stools | staff tools (future) | no event system; three tool stools and an NPC spawnflag |
| `atlas_medical` | 5,761 | Defer | interface in `ROADMAP.md` | downed/revive is a real loop, but vendored FA:S 2.0 is a licensing and maintenance risk |
| `atlas_power` | 1,479 | Defer | `facility/` alert levels ship; power network deferred | hardcoded map entity names (`lcz_light`, `hcz_light`, …) |
| `atlas_site_eng` | 196 | Defer | roadmap: singleton site assets | good concept; whitelist resolves from team ids with no nil check |
| `atlas_weapon` (CW2.0) | 18,935 | Drop from tree | external Workshop dependency | vendored third-party code, licence unstated, 275 files |
| `atlas_weapon_scps` | 1,835 | Defer | `scp/` covers 173 and 096 only | SCP abilities must be specified per SCP before code; 31 net strings |
| `atlas_disguise` | 531 | Defer | roadmap: disguise module | concept good; hardcoded 25-weapon allowlist, no disconnect restore |
| `atlas_vents` | 323 | Defer | roadmap: vent network | PIN 1234, faction check commented out, no attempt counter |
| `atlas_raid_locker` | 158 | Defer | none | two map entities, no entry point; unclear purpose |
| `atlas_verify` | 181 | **Drop** | none | credentials in source, unthrottled MySQL query per message, DB-driven rank grant |
| `atlas_activity` | 668 | Defer | roadmap: activity log | hooks `OnPlayerChangedTeam`, which is not a base GMod hook |
| `atlas_store` | 287 | Defer | none | payment integration is out of framework scope |
| `au_core` | 968 | **Drop** | none | second competing loader with a "do not distribute" header |
| `autils` | 566 | Drop networking, defer VGUI review | none | `util.AddNetworkString(name, callback)` is not the API; handshake never registered |
| `_levelsys` | 1,214 | Drop (duplicate) | `progression` when it exists | duplicates XP/activity already present elsewhere |
| `scpsweps_temp` | 5,226 | Defer | `scp/` | SCP abilities as SWEPs with two convars; not a behaviour model |
| `scp_294` | 3,466 | Defer | roadmap: self-contained SCP feature | best-structured SCP in the tree: owns its data, config and commands |
| `scp_457`, `scp_1048`, `scp_131`, `scp_714`, `scp_1025`, `scp_774-3`, `scp4793` | ~1,900 | Defer | `scp/` registry | each needs a specified behaviour and server checks before import |
| `au_*` gameplay addons (raid, elixir, collars, tickets, supply depot, base defence, 966, surface anomaly, SOP) | ~8,000 | Defer | roadmap | see the AU section below |
| `darkrp_modification` | 7,786 | Redesign as data | `roles/sh_roles.lua`, `roles/sh_departments.lua` | 161 jobs, six factions; job table itself fails `luac -p` at line 4374 |
| `darkrp_overrides` | 47 | Drop | `chat/` covers advert formatting | one autorun advert tweak |
| CW2.0, FA:S 2.0, `mysqloo`, SAM, MRS, GAS | — | External only | adapters / documented dependencies | never vendored; see `THIRD-PARTY.md` |

## Role model migration

The reference's 161 DarkRP jobs collapse to a **role definition table** with validated fields:
`id`, `name`, `department`, `rank`, `colour`, `model`, `health`, `armour`, `loadspeed`, `loadout`,
`limit`, `permissions`, `access`, `spawnGroup`, `scpId`, `description`.

Mapping rules:

| DarkRP field | SCPF field | Note |
|---|---|---|
| `command` | `id` | validated identifier, not a display string |
| `name` | `name` | display only |
| `category` | `department` | the department owns colour and rank names |
| `max` | `limit` | `0` = unlimited; enforced by `Roles.CanJoin`, not by DarkRP |
| `salary` | `salary` | paid by the economy module when it exists |
| `weapons` | `loadout` | server-side list, given on spawn |
| `model` / `models` | `model` | one model per role; model choice is not client-supplied |
| `faction` | `department.faction` | `foundation`, `chaos`, `dclass`, `scp` |
| `isSCP` | `scpId` | presence links the role to containment |
| `customCheck` (absent) | `permissions` + `playtime` | real gates, server-side |
| `admin` | *(removed)* | staff is a permission, not a job |
| `hasLicense` (unused) | *(removed)* | licenses are access groups |

The **whitelist** concept moves from an external MySQL row (`atlas_verify`) to a permission grant:
`scpf.roles.<roleId>` granted through `scpf_grant`, time-limited and audited.

## Behaviour changes to expect

1. **No job can be joined by setting a team.** Direct `SetTeam` is intercepted; the character/role path
   is the only route, and it re-checks limit, permission and state.
2. **No character edit by delete-and-recreate.** Updates are a single row update; a failure leaves the
   original intact.
3. **Breach is staff-authorised and audited**, not a client-triggered job change. If you want
   player-triggered breaches, add a permission and a cooldown — not a dispatch table.
4. **Money is not implemented yet.** Do not migrate a server that depends on department budgets or the
   inventory economy until those modules land.
5. **DarkRP is optional.** If you keep DarkRP for its other features, set
   `scpf.roles.backend = "darkrp"`; if you do not, the native backend creates its own teams.

## AU addons

`au_core`, `au_tickets`, `au_elixir`, `au_imageprops`, `au_supply_depot`, `au_base_defense`,
`au_bomb_collar`, `au_ping_collar`, `au_raid_system`, `au_raid_resupply`, `au_scp_966`,
`au_surface_anomaly`, `au_sop`, `au_amnestics`, `au_afk` form a second, partially overlapping
stack. They are **not** migrated in this commit. `au_core` is dropped outright: it is a competing
loader with a no-reuse header. The rest are candidate feature modules once their behaviour is
specified; none should be copied, because they share the same client-trust patterns as the atlas
addons and several depend on `au_core`'s dispatcher.

## What is deliberately not carried over

- The external Atlas Data HTTP service and its implicit "the service escapes for us" trust model.
- `atlas_verify`'s credentials, MySQL query and `sam setrank` escalation.
- Vendored CW2.0, FA:S 2.0 and any Workshop addon in the tree.
- The 161-job flat table as code; it becomes configuration data with validation.
- The client-side breach menu that sends a method name to the server.
- Any `.old` file, commented-out loader, or duplicate system listed above.
