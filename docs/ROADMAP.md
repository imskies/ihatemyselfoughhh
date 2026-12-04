# Roadmap and status

Status is what exists in the repository, not what is planned. Deferred items list the interface they
must implement so they can be added without reshaping the core. The "Requested, not started" section
below records asks that have no code; it is not a design commitment.

## Phase status

| Phase | Scope | Status |
|---|---|---|
| 1 | Recon, design, layout, compatibility plan | **Done** — `docs/RECONNAISSANCE.md`, `docs/DESIGN.md`, `docs/MIGRATION.md`, `docs/CONTRACT.md` |
| 2 | Bootstrap, config, module loader, logging, permissions, network, commands | **Done** — `core/*`, `config/*`, `permissions/*` |
| 3 | Roles, characters, spawn/loadout, persistence | **Done** — `roles/*`, `character/*`, `persistence/*` |
| 4 | Chat, HUD, menu, staff/audit | **Done** — `chat/*`, `hud/*`, `menu/*`, `staff/*` |
| 5 | Facility + containment foundation, 173 and 096 | **Done** — `facility/*`, `containment/*`, `scp/*` |
| 6 | Remaining reference systems | **In progress** — economy, medical, keycards/keypads, moderation, SWEPs and the 1.1 UI systems shipped; inventory, progression, disguise, vents, raid and the rest stay deferred |
| 7 | Docs, config examples, final review | **Partially** — this documentation set and `CHECKLIST-1.1.md` ship; `examples/` not yet added |

"Done" means the module is in the manifest, loads, and its pure logic is covered by specs. It does not
mean it was play-tested on a live server; see the verification section at the bottom.

Phase 6 shipped **economy** first: `SCPF.Economy.Get`, `CanAfford` and `Apply` are the only balance API;
the balance lives in the active character blob or, when DarkRP money is installed and
`scpf.economy.backend = auto`, in the DarkRP wallet. `Apply` checks, writes once and records the audit
row in the same call, and a refused change writes nothing. The interface is in `docs/CONTRACT.md`;
the reference's four competing money writers and its credit-before-check dupe have no equivalent here.

1.1.0 then shipped the owner's request set (`docs/REQUESTS.md`): 173/096 SWEPs and the 096 bag,
`!code`/`!report`, the F4 card menu and custom job creator, the advanced character creator and
selector, the HUD/chat skin, moderation with reports, semi-serious medical, the scoreboard, and
keycards/keypads. Their code and offline specs are listed in that file; the in-game pass is
[`CHECKLIST-1.1.md`](../CHECKLIST-1.1.md).

## Deferred systems

| System | Reference did | Why deferred | Interface it must implement |
|---|---|---|---|
| Inventory | slot items, weapons/armour, crafting, trade, weight, mining, contraband (9.7k lines, 29 net strings) | raw client item ids and no schema; too large to port safely in one step | `SCPF.Inventory` with server-owned integer ids: `Add(ply, itemId, count)`, `Remove(ply, uid, count)`, `Use(ply, uid)`, `Move(ply, uid, slot)`; one `c2s` message per action with a single `uid` field; persistence via a `scpf_inventory` table keyed `(steamid64, uid)`; every mutation audited when the item is privileged |
| Progression | per-module upgrade levels, XP, rank unlocks | destructive monthly `DROP TABLE`, concatenated SteamID | `SCPF.Progression` with `AddXP(ply, amount, source)`, `GetRank(ply, dept)`, `Unlock(ply, key)`; data in the character blob or a `scpf_progression(steamid64, key, value)` table; rank thresholds in `roles/sh_departments.lua` |
| Disguise | locker swap, strip to allowlist, restore | hardcoded 25-weapon allowlist, no disconnect restore | `SCPF.Disguise.Apply(ply, disguiseId)`, `Restore(ply)`; allowlist in config; `PlayerDisconnected` restore is mandatory |
| Vents | vent network behind a 4-digit PIN | PIN 1234, faction check commented out, brute-forceable | `SCPF.Vents` with permission-gated entry, per-player attempt counter, cooldown, audit row; no shared PIN |
| Raid locker | two boost-locker entities | purpose unclear, no entry point | `SCPF.Raid` with `StartRaid(faction, actor)`, `EndRaid(reason)`, population and cooldown gates |
| Verify | MySQL account check → rank grant | credentials in source, unthrottled query, DB-driven escalation | out-of-band grant: `SCPF.Permissions.Grant(steam64, perm, expires, actor)` called by an external service; never a query per message |
| Store / kiosk | entitlement table, purchase hooks | payment integration out of scope | `SCPF.Entitlements` read-only view over grants |
| Mining | ore nodes, reset timer | standalone minigame; no dependency on the core | optional module, `SCPF.Mining` with node registry |
| K9 / vehicles / props / laundry / quiz / intro / welcome / playurl | standalone content addons | not framework concerns | keep as separate addons; integrate only through `SCPF.Integrations` |
| Activity log | job stints per player | hooks a non-base event (`OnPlayerChangedTeam`) | `SCPF.Activity` writing `scpf_activity(steamid64, role, started, ended)` from framework events |
| Power / site engineering | reactor, life support, lights by map entity name | hardcoded map names | `SCPF.Facility.Systems` with named tags (`lcz.power`, `hcz.lights`) mapped in config, not entity names |

Shipped in 1.1.0 and therefore removed from this table: medical, keycards/keypads, moderation
cases and the SCP SWEPs. They are recorded with their code in `docs/REQUESTS.md`. Door linking has
shipped as `SCPF.Keycards` with a live-engine test still required; that test is item 7 of
`CHECKLIST-1.1.md`.

## Requested systems

The owner's full request list is in `docs/REQUESTS.md`. All eleven systems now have code; the
in-game verification pass is [`CHECKLIST-1.1.md`](../CHECKLIST-1.1.md).

## Deliberately dropped

`atlas_verify` (credentials + escalation), `au_core` (competing loader, no-reuse header), vendored
CW2.0 / FA:S 2.0, `atlas_environment` ambience, `_levelsys` (duplicate XP), all `.old` and
commented-out code. Rationale per addon: `docs/MIGRATION.md`.

## Verification actually performed

Command: `LUA=lua LUAC=luac bash tests/run.sh`. Last run in this repository: **22 specs, 0 failed, exit 0**.

| Check | Result |
|---|---|
| `luac -p` on all 65 shipped Lua files, Lua 5.1 (includes the new modules and SWEPs/entities) | pass, 0 syntax errors |
| Offline GMod shim, server + client boot | 41 server modules and 25 client modules loaded, 0 failed, 0 skipped, 8/24 other-realm |
| `core_spec` | 18 assertions — config/net/permissions/loader contracts |
| `config_boot_spec` | 8 — a seeded `data/scpf/config.json` is applied before persistence and roles resolve driver, table prefix and team base |
| `roles_spec`, `persistence_spec`, `character_spec`, `appearance_spec` | 41 / 46 / 37 / 23 — definitions, whitelist gating, driver ownership, serialise round-trip, appearance allowlist and the pre-1.1 shape |
| `jobs_spec` | 21 — custom job definition building, slug/list parsing, and refusal of wildcard, staff and permission-administration grants |
| `chat_spec`, `staff_spec`, `moderation_spec` | 45 / 41 / 38 — channels, command gating, bans/warns/reports and the moderation panel's server contract |
| `facility_spec`, `containment_spec`, `scp_spec`, `bag_spec` | 56 / 48 / 36 / 32 — alerts, breach state, the shared SCP base, and the bag roll/range/calm checks |
| `medical_spec`, `keycards_spec`, `keypad_persistence_spec` | 40 / 31 / 62 — injury transitions and revive windows; card levels, PIN cooldown/lockout and the access rule; cleared PINs stay cleared, old-map records do not load, moved pads drop their old position (including shutdown with entities present or removed), legacy/new-session records are covered, read failures never overwrite the file, failed moved/deleted writes are retried, and map cleanup/shutdown preserve records |
| `economy_spec` | 68 — overdraft refused with no write and no audit row, accepted change writes balance + one audit row + event, ceiling clamp, fractional rounding, backend selection and fallback, DarkRP wallet behind a double |
| `launcher` unit tests | 58 — Steam library parsing, GMod path normalisation, safe link/copy/refuse behaviour, launch command construction, checklist and report rendering (fake trees; no engine) |
| `sqlite_spec` | 60 — schema statements, escaping, ownership clauses, prefix validation, error degradation, executed against a recording `sql` facade |
| `darkrp_spec` | 27 — backend resolution in all three modes, category/job registration, team mapping, one failing job isolated, no DarkRP table writes |
| `integration_spec` | 21 cases end-to-end: boot → session → character → string-typed slot → role change straight after Play → Play again keeps role and cooldown → a taken job falls back → chat → alert → breach → audit → command denial/cooldown → player escape verb → stored grant loaded on join → disconnect |

Population-aware breach gating exists (`scpf.containment.min_players`) and defaults to **2 participating
players** — spectators do not count. Raise it if your site needs more before a breach is fair; set 0 to
disable the gate entirely. `scpf.containment.breach_cooldown` is the second half of the same policy.

**Not verified, and not claimed:** a live Garry's Mod server, rendering/VGUI, physics, engine net
serialisation, a live SQLite library, and a real DarkRP installation. The SQLite driver and DarkRP
adapter are now executed against recording fakes, which verifies their own logic and statement text
but not the engine running them. This is code verification, not a playtest.


## Known debt (deliberately not fixed here)

- Role `spawnGroup` routing and `scpf.character.respawn_delay` are defined but not applied: a character
  spawns at the map's default spawn point, and respawn timing is left to the gamemode/DarkRP. A map
  with named per-department spawn points needs that adapter before it can use them.
- Client display config has no transport yet: `Config.GetClientVisible` and `ApplyClientValues` exist,
  but no `scpf.config.sync` message is registered, so clients draw with the shared defaults and a
  server override of `scpf.hud.*` does not reach them.
- The SQLite driver and both DarkRP adapters (roles and economy) are exercised against fakes, never
  against a live library or DarkRP build. Their API shape still needs one boot on a real server.
- The shared SCP base covers 173 and 096 only. A third SCP that is not a contact killer (a timer,
  a sound, a prop) may need a different base rather than another flag on this one.

## Next three PRs (recommended order)

1. **Inventory on top of the character blob** — small, server-owned ids, one message per action.
2. **Economy consumers** — salaries and department budgets, both calling `Economy.Apply` and nothing
   else; the single write path is what makes them safe to add.
3. **Live-server verification pass** — boot on a real dedicated server with DarkRP present and absent,
   then door/access enforcement and a 32-player breach.
