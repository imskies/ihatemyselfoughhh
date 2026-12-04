# SCPF — a maintainable SCP:RP framework for Garry's Mod

A modular, server-authoritative replacement for the archived Atlas SCP:RP stack. It keeps the
gameplay ideas that were worth keeping (character identity separate from Steam, department/rank
structure, containment breaches as an authorised state change, staff auditability) and rebuilds them
on a small core with declared dependencies, validated networking, a single persistence layer and
honest failure behaviour.

The old framework is preserved **read-only** in `GMod/` for study. Nothing from it ships in the addon.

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
  lua/scpf/menu/           F4 personnel terminal + scoreboard (client), server-validated
  lua/scpf/medical/        injury, bleeding, downed, revive; medbed/treatment bed
  lua/scpf/keycards/       card levels, keypads, PIN policy, position-keyed persistence
  lua/scpf/staff/          audit log, moderation cases + permission-gated commands
  lua/weapons/             SCPF SWEPs (SCP melee, 096 bag, medkit, defib, keycards)
  lua/entities/            SCPF keypad, keycard scanner and treatment bed
  lua/scpf/facility/       alert levels
  lua/scpf/containment/    SCP registry + containment state machine
  lua/scpf/scp/            per-SCP behaviour modules
  lua/scpf/economy/        balances: one write path, character blob or DarkRP wallet
docs/                      design, migration, protocol, database, licensing, recon
tests/                     offline GMod API shim + Lua specs
tools/                     reference recon analyser (read-only scanner)
GMod/                      the archived framework, read-only, not loaded by the addon
```

## Install

1. Copy or symlink `scp_foundation/` into `garrysmod/addons/` on the server **and** the client
   collection (or publish it as one Workshop addon).
2. Start the server. The console prints a boot line per realm:
   `[SCPF][boot] server 1.1.0: N loaded, 0 failed`.
3. Join. The **F4 personnel terminal** opens by itself on **Characters**: create a character (name,
   model, skin, description), then **Play**. Reopen with **F4** (or `scpf_menu`) and pick a job from the
   **Jobs** card grid. A job cannot be taken before a character exists, and the server says so if a
   client asks anyway.

Nothing else is required. DarkRP is **optional** — the native role backend works standalone.

### Test it locally

**No Python needed for the addon.** The shortest route: copy `scp_foundation/` into `garrysmod/addons/`
on the server **and every client**, start Garry's Mod and run `map gm_construct` in the console. The
plain checklist is [`launcher/CHECKLIST.md`](launcher/CHECKLIST.md).

The repository also includes a launcher that finds Garry's Mod, mounts the addon into `garrysmod/addons`
without overwriting a folder it did not create, starts a listen server, and records a 27-point test
checklist with the exact console commands and expected results.

- **Windows:** double-click `Launch-SCPF-Test.bat` and choose the one-click run.
- **Linux/macOS:** `./launch-scpf-test.sh run`
- **Any OS with Python 3.8+:** `python3 launcher/scpf_launcher.py run`

Reports are written to `launcher/test-runs/`; see [`docs/TESTING.md`](docs/TESTING.md) for options,
the solo and two-client paths, and troubleshooting.

**No Python?** The addon never needs it. Double-click `Launch-SCPF-Test-NoPython.bat` on Windows (or
run `./launch-no-python.sh` on Linux/macOS), or simply copy `scp_foundation/` into
`garrysmod/addons/` on the server **and every client**, start Garry's Mod and run `map gm_construct`
in the console. Keep the batch beside the `scp_foundation` folder; if it is in Downloads and the
addon is elsewhere, point at the folder containing `addon.json` and `lua\scpf\manifest.lua` with
`--source`. If the addon is already inside `garrysmod/addons/` (under any folder name), the batch
detects it, skips the source step and just launches. The Windows batch
reads all Steam libraries when it can find the Steam install, so a normal `E:\steamlibrary` setup is
detected; it prints a plan before changing anything. Preview it with
`Launch-SCPF-Test-NoPython.bat "E:\steamlibrary" --dry-run`. The plain-language
checklist is [`launcher/CHECKLIST.md`](launcher/CHECKLIST.md); the Python launcher only adds scored
answers and a report.

MTF and SCP slots are **whitelisted by default**: they need the permission `scpf.roles.mtf_unit`
(respectively `scpf.roles.scp173`, `scpf.roles.scp096`, …). Grant it in-game with
`scpf_grant <player> scpf.roles.mtf_unit 0` or from your admin mod; staff bypass the check. If you want
an open role list, set `whitelisted = false` on that role in a server override.

Money has one owner: `SCPF.Economy.Apply(ply, delta, reason)`. By default the balance lives in the
character blob; with DarkRP installed and `scpf.economy.backend` on `auto`, it lives in the DarkRP
wallet instead and the blob stays at zero. Every accepted change writes one audit row
(`economy.credit` / `economy.debit`), and a refused change writes nothing at all.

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
| DarkRP | `DarkRP` global + `RPExtraTeams` | optional job backend (`scpf.roles.backend = darkrp`) and wallet (`scpf.economy.backend`) | native team backend; character-blob balance |
| ULX / SAM / ServerGuard | usergroup only | nothing directly; admins resolve through `IsAdmin`/`IsSuperAdmin` | same |
| Custom permission source | `SCPF.Permissions.RegisterResolver` | maps external groups to `scpf.*` permissions | deny by default |
| MySQL (`mysqloo`) | not used yet | future driver | SQLite driver |

The framework deliberately does **not** read `RPExtraTeams`, `DarkRP.*` or any other addon's
internals outside `roles/sv_adapter_darkrp.lua` and `economy/sv_backend_darkrp.lua`; the only other
place those globals appear is the presence probe in `core/sh_integrations.lua`.

## First-run checklist

- [ ] Console shows `0 failed` on both realms. If not, `scpf_status` prints the failing module ids.
- [ ] `data/scpf/config.json` appears after the first `scpf_config_set` or a clean shutdown; it is
      only written when there is something to persist (an empty or missing file is normal).
- [ ] Join: the Characters tab is in front. Create a character, click **Play**, reopen with **F4**,
      then choose a job on the Jobs tab. The full feature pass is [`CHECKLIST-1.1.md`](CHECKLIST-1.1.md).
- [ ] Change role, disconnect, reconnect: the character is still listed; selecting it again
      restores its role. Set `scpf.character.autoload_slot` to a slot (0 disables it), run
      `scpf_config_save`, and restart to test autoload.
- [ ] `scpf_alert yellow "test"` as an admin changes the HUD banner and writes an audit row.
- [ ] `scpf_breach 173` is refused for a non-staff player and audited for staff. It also obeys the
      population gate, so use two players or set `scpf.containment.min_players` to 0 first.
- [ ] SCP loop (two clients — the second on a second machine/VM signed into a different Steam
      account; launch GMod there and run `connect <server LAN IP>:27015`, or use the Python launcher's
      `second-client` command. Or solo after running `scpf_config_set scpf.containment.min_players 0`
      in the **server console**): run `scpf_grant <scp player> scpf.roles.scp173 0` and
      `scpf_grant <mtf player> scpf.roles.mtf_unit 0`. Take SCP-173, then type `scpf_scp_escape` in the
      SCP player's console. It freezes while the other client looks at it; put that client on the MTF
      role and type `scpf_mtf_recontain 173`. Bots are not observers and do not count toward the
      breach gate.
- [ ] Set `scpf.persistence.driver` to `memory` only for tests; a live server should use `sqlite`.

## Configuration

Defaults live in `lua/scpf/config/sh_defaults.lua` and are validated at boot. Overrides are written to
`data/scpf/config.json` and are applied at file scope, before the persistence driver, table prefix,
role backend and team base are resolved:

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
| The boot line still says `1.0.0` after an update | an older copy of the addon is still mounted | keep exactly one scpf folder under `garrysmod/addons/`, delete the stale one, restart |

## Verification status

Run it yourself:

```bash
LUA=lua LUAC=luac bash tests/run.sh
```

Last run in this repository: **22 specs, 0 failed**, exit 0, after `luac -p` accepted all 69 Lua files
(Lua 5.1 semantics). `tests/run.sh` runs the syntax pass first and then one process per spec, so a spec
cannot hide behind another's globals.

The integration spec is the one that matters most: it boots both realms, spawns three players, creates
and selects their characters, checks the role/team/model/health were applied, checks a role change straight
after Play is accepted and that pressing Play again keeps the role and the cooldown, checks that a job
which is no longer joinable falls back to the default instead of blocking the load, checks the client
permission mirror denies a staff permission, routes OOC chat, changes the site alert, breaches (with the
population gate satisfied) and recontains SCP-173, checks the audit trail, proves a stored grant is
loaded when its account joins, proves an unprivileged command is refused and a repeated one is cooled
down, and checks disconnect cleanup.

`economy_spec` (68 checks) proves the balance rule refuses an overdraft without writing the balance or
an audit row, that a refused change leaves both untouched, that an accepted one writes the balance,
one audit row and the change event, and that the backend follows `scpf.economy.backend` with the
character blob as the fallback. Its DarkRP wallet backend runs against a two-function double.

The launcher has its own suite: `python3 -m unittest discover -s launcher/tests -v` — 58 tests for
Steam library parsing, path normalisation, safe install/uninstall, launch command construction and
checklist/report rendering. Like the Lua suite, it uses fakes: no Garry's Mod was launched here.

**Limits, stated plainly:** none of this ran on a live Garry's Mod server. The harness is an API shim,
not the engine. Rendering, physics, real traces and real `net` serialisation were **not** executed, and
neither was a live SQLite library or DarkRP install. The SQLite driver and the DarkRP adapter are
executed against recording fakes (`sqlite_spec`, `darkrp_spec`): schema statements, escaping, ownership
clauses, registration calls and fallback behaviour are checked, but that is not the same as the engine
running them. The SQLite fake does return the string-typed columns the engine returns (that is how the
slot bug that blocked character selection was reproduced offline), but a live library is still unproven. Treat gameplay as code-verified, not play-tested — run it on a test server before your
live one.

## Licence and credits

Framework code: MIT, see `LICENSE`. SCP names and lore are CC BY-SA 3.0 and need attribution — see
`docs/THIRD-PARTY.md`. No Workshop or Valve assets are bundled; model and sound paths are configuration
and default to placeholder HL2 player models you should replace with content you are licensed to use.
The SCP-173 photograph/sculpture likeness is deliberately not used anywhere in this project.
