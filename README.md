# SCPF — a maintainable SCP:RP framework for Garry's Mod

A modular, server-authoritative replacement for the archived Atlas SCP:RP stack. It keeps the
gameplay ideas that were worth keeping (character identity separate from Steam, department/rank
structure, containment breaches as an authorised state change, staff auditability) and rebuilds them
on a small core with declared dependencies, validated networking, a single persistence layer and
honest failure behaviour.

The old framework is preserved **read-only** in `reference/` for study. Nothing from it ships.

## Layout

```
scp_foundation/            the addon you install
  addon.json
  lua/autorun/scpf.lua     single entry point (both realms)
  lua/scpf/manifest.lua    module list, realms, dependency order
  lua/scpf/core/           loader, log, util, config, net, permissions, commands, integrations
  lua/scpf/config/         configuration schema + validated overrides
  lua/scpf/roles/          departments, roles, native + DarkRP backends
  lua/scpf/persistence/    repository API + memory/sqlite drivers
  lua/scpf/character/      identity, characters, save/load/respawn
  lua/scpf/chat/           channel routing (IC/local/OOC/department/radio/staff)
  lua/scpf/hud/            client HUD (presentation only)
  lua/scpf/menu/           character + role menu (client), server-validated
  lua/scpf/staff/          audit log + permission-gated commands
  lua/scpf/facility/       alert levels
  lua/scpf/containment/    SCP registry + containment state machine
  lua/scpf/scp/            per-SCP behaviour modules
docs/                      design, migration, protocol, database, licensing, recon
tests/                     offline GMod API shim + Lua specs
tools/                     reference recon analyser (read-only scanner)
reference/                 the archived framework, read-only, git-ignored
```

## Install

1. Copy or symlink `scp_foundation/` into `garrysmod/addons/` on the server **and** the client
   collection (or publish it as one Workshop addon).
2. Start the server. The console prints a boot line per realm:
   `[SCPF][boot] server 1.0.0: N loaded, 0 failed`.
3. Join. The character menu opens by itself; create a character; pick a role.

Nothing else is required. DarkRP is **optional** — the native role backend works standalone.

MTF and SCP slots are **whitelisted by default**: they need the permission `scpf.roles.mtf_unit`
(respectively `scpf.roles.scp173`, `scpf.roles.scp096`, …). Grant it in-game with
`scpf_grant <player> scpf.roles.mtf_unit 0` or from your admin mod; staff bypass the check. If you want
an open role list, set `whitelisted = false` on that role in a server override.

The containment loop works without an admin at a console: an SCP player calls `scpf_scp_escape` (its
role holds `scpf.scp.escape`) to start its own breach, and MTF calls `scpf_mtf_recontain <scpId>` (role
permission `scpf.mtf.recontain`) to put it back. Breaches still pass the population gate
(`scpf.containment.min_players`, default 2), the breach cooldown, the alert state machine and the audit
trail; these are permissions, not bypasses.

### Required

- Garry's Mod dedicated server (LuaJIT, `lua/autorun` support). No framework dependency.
- Write access to `garrysmod/data/scpf/` for configuration and logs.

### Optional (detected, never required)

| Integration | Detected by | What the framework uses it for | If absent |
|---|---|---|---|
| DarkRP | `DarkRP` global + `RPExtraTeams` | optional job backend (`scpf.roles.backend = darkrp`) | native team backend |
| ULX / SAM / ServerGuard | usergroup only | nothing directly; admins resolve through `IsAdmin`/`IsSuperAdmin` | same |
| Custom permission source | `SCPF.Permissions.RegisterResolver` | maps external groups to `scpf.*` permissions | deny by default |
| MySQL (`mysqloo`) | not used yet | future driver | SQLite driver |

The framework deliberately does **not** read `RPExtraTeams`, `DarkRP.*` or any other addon's
internals outside `roles/sv_adapter_darkrp.lua`.

## First-run checklist

- [ ] Console shows `0 failed` on both realms. If not, `scpf_status` prints the failing module ids.
- [ ] `data/scpf/config.json` appears after the first `scpf_config_set` or a clean shutdown; it is
      only written when there is something to persist (an empty or missing file is normal).
- [ ] Create a character, change role, disconnect, reconnect: the character is still there.
- [ ] `scpf_alert yellow "test"` as an admin changes the HUD banner and writes an audit row.
- [ ] `scpf_breach 173` is refused for a non-staff player and audited for staff.
- [ ] Set `scpf.persistence.driver` to `memory` only for tests; a live server should use `sqlite`.

## Configuration

Defaults live in `lua/scpf/config/sh_defaults.lua` and are validated at boot. Overrides are written to
`data/scpf/config.json` and are read on boot:

```json
{
  "scpf.core.log_level": "info",
  "scpf.character.max_slots": 3,
  "scpf.chat.ic_radius": 500,
  "scpf.containment.breach_cooldown": 300
}
```

- Unknown ids, wrong types and out-of-range values are **rejected and logged**, never silently
  coerced. The default stays in force.
- `scpf_config_reload` re-reads the file; `scpf_config_get <id>` prints the effective value.
- Client-visible values (`clientVisible = true`) are display-only. The server never trusts a config
  value that arrived from a client.

## Commands

| Command | Who | Purpose |
|---|---|---|
| `scpf_menu` | client, any | open the character/role menu |
| `scpf_roles` | client, any | open the role list |
| `scpf_status` | console / RCON | boot report and module states |
| `scpf_storage` | `scpf.staff.storage` | persistence driver and health |
| `scpf_config_get <id\|category>` | `scpf.staff.config` | print effective value(s) |
| `scpf_config_set <id> <value>` | `scpf.staff.config` | validate and persist an override |
| `scpf_config_save` | `scpf.staff.config` | write `data/scpf/config.json` |
| `scpf_config_reload` | `scpf.staff.config` | re-read the override file |
| `scpf_role <player> <roleId>` | `scpf.staff.roles` | force a role (bypasses limits) |
| `scpf_grant <player> <perm> [minutes]` | `scpf.staff.grant` | time-limited grant, audited |
| `scpf_revoke <player> <perm>` | `scpf.staff.grant` | revoke a grant, audited |
| `scpf_alert <green\|yellow\|red\|black> [reason]` | `scpf.staff.facility` | set the facility alert level |
| `scpf_breach <scpId> [reason]` | `scpf.staff.containment` | mark an SCP breached |
| `scpf_recontain <scpId> [reason]` | `scpf.staff.containment` | return an SCP to containment |
| `scpf_revive <player>` | `scpf.staff.revive` | respawn a player with their character intact |
| `scpf_audit [count]` | `scpf.staff.audit` | print recent audit rows |

Console/RCON is a distinct caller: it is allowed where a command is server-relevant, and every
invocation is recorded as actor `console`.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `framework is running DEGRADED` | a module failed to load | `scpf_status`, then fix the first failure; dependants are skipped by design |
| Characters do not persist | persistence fell back to `memory` | check the console for the SQLite error; verify `data/` is writable |
| `unknown config id` spam | typo or stale key in `config.json` | remove the key; unknown keys are ignored, not applied |
| Roles missing / no teams | manifest failure in `roles.*` | `scpf_status`; a roles failure disables character + chat role lookups |
| DarkRP jobs not appearing | `scpf.roles.backend` is `native` | set `auto` or `darkrp`, restart; see `MIGRATION.md` |
| Chat commands do nothing | `scpf.chat.enabled` false, or the prefix is wrong | prefixes are `/ic`, `/lo`, `/ooc`, `/d`, `/r`, `/a`, `/me` |

## Verification status

Run it yourself:

```bash
LUA=lua LUAC=luac bash tests/run.sh
```

Last run in this repository: **12 specs, 0 failed**, exit 0, after `luac -p` accepted all 40 Lua files
(Lua 5.1 semantics). `tests/run.sh` runs the syntax pass first and then one process per spec, so a spec
cannot hide behind another's globals.

The integration spec is the one that matters most: it boots both realms, spawns two players, creates and
selects their characters, checks the role/team/model/health were applied, checks the client permission
mirror denies a staff permission, routes OOC chat, changes the site alert, breaches (with the population
gate satisfied) and recontains SCP-173, checks the audit trail, proves an unprivileged command is refused
and a repeated one is cooled down, and checks disconnect cleanup.

**Limits, stated plainly:** none of this ran on a live Garry's Mod server. The harness is an API shim,
not the engine. Rendering, physics, real traces and real `net` serialisation were **not** executed, and
neither was a live SQLite library or DarkRP install. The SQLite driver and the DarkRP adapter are
executed against recording fakes (`sqlite_spec`, `darkrp_spec`): schema statements, escaping, ownership
clauses, registration calls and fallback behaviour are checked, but that is not the same as the engine
running them. Treat gameplay as code-verified, not play-tested — run it on a test server before your
live one.

## Licence and credits

Framework code: MIT, see `LICENSE`. SCP names and lore are CC BY-SA 3.0 and need attribution — see
`docs/THIRD-PARTY.md`. No Workshop or Valve assets are bundled; model and sound paths are configuration
and default to placeholder HL2 player models you should replace with content you are licensed to use.
The SCP-173 photograph/sculpture likeness is deliberately not used anywhere in this project.
