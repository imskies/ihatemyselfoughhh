# Reconnaissance — executive summary

Subject: the archived Atlas SCP:RP stack now published at `imskies/ihatemyselfoughhh` (branch `main`,
commit `a68b823`), extracted read-only to `reference/atlas-stuff/`.
Detailed evidence: [`recon/atlas-systems.md`](recon/atlas-systems.md) and
[`recon/atlas-risk-register.md`](recon/atlas-risk-register.md).

## What is actually there

| Measure | Value |
|---|---|
| Addon directories under `GMod/addons/` | 96 |
| Lua files / Lua lines | 1,178 / 86,037 |
| Files failing `luac -p` (Lua 5.1) | **154 (13%)** |
| `hook.Add` sites | 520 |
| network strings | 349 |
| `concommand.Add` sites | 78 (55 without a permission check) |
| `CreateConVar` sites | 97 |
| `sql.Query` calls containing `..` | 60 |
| direct `RPExtraTeams` references | 55 |
| competing "core" frameworks | 3 (`atlas_core`, `au_core`, `autils`) |

The archive's README states runtime data and SQL ban exports were excluded. Two files still carry
secret-shaped material: `atlas_verify/lua/verify/sv_verify.lua:3-7` (DB host/user/password constants,
placeholders here) and `atlas_inventory/lua/inventory/items/devtool.lua:41,45,46` (hardcoded SteamID).
No values are reproduced anywhere in this project.

## Architecture as it actually loads

- Every addon ships its own `lua/autorun/*.lua`. There is **no cross-addon manifest**, no dependency
  declaration and no failure isolation.
- GMod loads addons by folder name, so the practical order is alphabetical: `atlas_character` loads
  **before** `atlas_core`, and `autils` loads **after** every `atlas_*` addon that calls it.
- It survives only because every cross-addon call is deferred into a function. Anything touched at
  file scope (a table, a constant, a connection) would be nil at load.
- Two additional loaders coexist: `au_core` recursively includes `atlas_addons/shared/*.lua` with
  `file.Find`, and `autils` has its own network handshake (which is broken — it passes a callback to
  `util.AddNetworkString`).
- Concrete load defects: `sh_load_progression.lua:3,5` double-includes; `sh_character.lua` is one
  line; `cl_ui_charscreen.lua.old` ships as dead code; `atlas_enforcer/.../sv_permissions.lua:2` calls
  `prin(` and throws at load; 19 addon directories have no autorun entry at all.

**Conclusion: the archive cannot run as-is.** It is a statement of intent; a rewrite must establish
load order, compile health and dependency presence from zero.

## Feature inventory

**Core** — `ATLASCORE.UTIL` (name/description/text validation, SteamID conversion, in-memory SteamID
cache, a rate limiter keyed by `UserID` with no cleanup), a NetReady handshake, a chat relay, and a
metatable patch on `sql` to print errors. No version, no manifest, no permissions.

**Player / roleplay** — multi-character identity (`atlas_character`), 161 DarkRP jobs across six
factions, department bank with maintenance (`atlas_department`), inventory with slots/crafting/trade
(`atlas_inventory`, 9.7k lines), per-module upgrade levels (`atlas_progression`), jobs activity log
(`atlas_activity`), disguise locker (`atlas_disguise`), vent network (`atlas_vents`), medical
bone damage/downed/revive (`atlas_medical`, vendored FA:S 2.0).

**Staff** — `atlas_enforcer` (bans, warnings, evasion, sprays, Derma UI) with seven SAM permissions at
admin level; staff teleport; tool stools in `atlas_event`. No local audit trail independent of the
external data service.

**Containment / site** — `atlas_breach` (per-SCP-job config in JSON, a client menu, a 120 s breach
window), `atlas_power` (power-down state, map-named lights, alarm entity), `atlas_site_eng`
(reactor/life-support singletons with job-gated repair), `scp_294` (self-contained vending machine),
`scp_1048`, `scp_131`, `scp_457`, `scp_714`, `scp_1025`, `au_scp_966`, `au_surface_anomaly`.

**Weapons / SCPs** — `atlas_weapon` is vendored Customizable Weaponry 2.0 (18.9k lines, 275 files);
`atlas_weapon_scps` supplies 035/106/662/682 SWEPs; `scpsweps_temp` supplies 096/939. SCP abilities
are SWEPs, not containment behaviour.

**UI** — `atlas_hud` (six files, several not compiling, no namespace), DarkRP's `hudreplacement`
module, `atlas_welcome`, `atlas_intro`, `atlas_death_screen`, `atlas_death`.

**Persistence** — `atlas_data`, an HTTP client for a separately hosted API whose URL is a placeholder
in this archive. Characters, bans, warnings, department money and activity all depend on it, with no
local fallback. Its own comment in `atlas_enforcer/.../sv_data.lua` says it does not escape values
because "Atlas Data is escaping them".

## Coupled, duplicated, obsolete, risky

**Coupled**

- 55 direct `RPExtraTeams` reads: characters, disguise, breach, department money and the HUD all
  depend on DarkRP's internal job table. There is no adapter boundary.
- `atlas_character` calls `MRS.GetNWdata`/`MRS.Ranks` for `{RANK}` formatting, but MRS is absent from
  the snapshot — rank display is broken here.
- `atlas_verify` calls `RunConsoleCommand("sam","setrank",...)` and `GAS.JobWhitelist`, both without
  presence checks.

**Duplicated**

- Money: `atlas_department`, `atlas_inventory`, `atlas_progression`, `_levelsys`, plus DarkRP itself.
- XP/levels: `_levelsys` and `atlas_progression`.
- HUD: `atlas_hud` and DarkRP `hudreplacement`.
- Death: `atlas_death` and `atlas_death_screen`.
- Core: `atlas_core`, `au_core`, `autils`.

**Obsolete / dead**

- `atlas_character/lua/character/ui/cl_ui_charscreen.lua.old`; `sh_character.lua` (one line);
  commented-out loader lines in `sh_char_load.lua:15,26`.
- `atlas_raid_locker` (two entities, no entry point) overlaps `au_raid_system`.
- `atlas_store` overlaps `tebex_permaweapons`; `atlas_quiz` overlaps `atlas_activity`.
- `atlas_environment` is client ambience only; `atlas_event` has no event system (three tool stools
  and an NPC spawnflag).

**Risky (top, full list in the risk register)**

| Severity | Finding | Evidence |
|---|---|---|
| critical | withdraw credits the player before the department balance check → money dupe | `atlas_department/.../sv_deptmoneysys.lua:322-324` |
| critical | shipped item kills non-whitelisted players on pickup/trade | `atlas_inventory/.../items/devtool.lua:41,45,46` |
| critical | 60 SQL sites built by concatenation | worst `atlas_department/.../sv_deptmoneysys.lua:109-445` |
| high | client-supplied method string dispatched straight into breach | `atlas_breach/.../sv/core.lua:104-112` |
| high | character creation accepts client team/model with validity-only checks | `atlas_character/.../sv_character.lua:53-64` |
| high | `RunString` on net data; `_G[args[1]]` from concommands | `guard-your-server/.../cl_luaguard.lua:3`, `scp_457/.../init.lua:72-104` |
| high | 55/78 concommands without permission checks | section 3.3 of the risk register |
| high | unbounded player text written to networked vars | `atlas_hud/.../sv_scprphud.lua:21-33` |
| high | vent PIN 1234, faction check commented out, no attempt counter | `atlas_vents/.../sv_vents.lua:8,90-97` |

## Retain / redesign / defer / drop shortlist

| Old system | Verdict | Why |
|---|---|---|
| character identity separate from Steam, ownership-scoped reads | **retain concept** | the most valuable idea in the reference; rebuild on a repository |
| department/rank structure, 161 jobs as data | **retain concept** | real server-specific shape; express as validated role definitions |
| "breach is an authorised SCP state transition with a window" | **retain concept** | right primitive; rebuild as a state machine with server checks |
| job-gated singleton site equipment, department budgets | **retain concept** | good RP texture; needs config-driven ids, not map entity names |
| disguise locker (swap + restore) | **retain concept** | needs an allowlist from config and restore-on-disconnect |
| auditability of staff actions | **retain concept** | replace the external ban service with a local append-only audit log |
| `atlas_core` utilities | **redesign** | keep the validators; bounded rate limiting, no engine metatable patch |
| `atlas_hud` | **redesign** | namespaced, receive-only, no DarkRP calls |
| `atlas_verify` | **drop** | credentials in source, unthrottled DB query, DB-driven rank grant |
| `atlas_weapon` (CW2.0) | **drop from tree** | vendored third-party code, licence unstated; use as external dependency |
| `au_core` | **drop** | competing loader with a "do not distribute" header |
| `atlas_inventory`, `atlas_medical`, `atlas_progression`, `atlas_power`, `atlas_store` | **defer** | large or licence-risky; interfaces specified in `ROADMAP.md` |
| `atlas_environment`, `atlas_event` framing | **drop** | cosmetic or empty; keep the three tool stools as staff tools |

## What this means for the rewrite

1. Own the four things the reference never owned: **load order, permissions, persistence, containment
   state**.
2. Keep DarkRP optional. The native backend must run with no gamemode addons installed.
3. Treat every client message as hostile until a schema says otherwise.
4. Put all SQL in one file and all player-keyed caches under one cleanup owner.
5. Ship no third-party code or assets; reference them as Workshop dependencies the owner subscribes to.
