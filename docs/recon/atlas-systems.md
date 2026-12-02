# Atlas reference — systems inventory

Snapshot: `reference/atlas-stuff/GMod/addons` from `imskies/ihatemyselfoughhh@a68b823`.
Method: entry point → main server/shared file per system, cross-checked with a tree-wide scan of
`net.Receive`, `util.AddNetworkString`, hooks, concommands, SQL and file I/O. Citations are
`file:line` where the line was verified by grep/read, otherwise `file` + function name. Nothing was
executed in Garry's Mod.

## Health snapshot (measured)

- 96 addon folders, **1,178 Lua files, 86,037 Lua lines**.
- **154/1,178 files (13%) fail `luac -p`** under Lua 5.1 semantics (GMod's LuaJIT baseline). Errors are
  real syntax problems — `unexpected symbol near '!'` ×51, `near '/'` ×26, `near '|'`, `near '*'`,
  `'=' expected near 'end'` — not GLua-only `continue` (0 failing files use it).
- Failing set includes **`darkrp_modification/lua/darkrp_customthings/jobs.lua:4374`** (`// ADD EXTRA
  JOBS BELOW!`), so this archive cannot load its own 161-job table unchanged.
- 520 `hook.Add` sites, 349 network strings, 78 concommands, 97 convars, 60 string-concatenated SQL
  queries.
- Hard dependencies in code: DarkRP (`RPExtraTeams`, `DarkRP.*`), SAM (21 files), the Atlas Data HTTP
  service, `mysqloo`, CW2.0, FA:S 2.0, GAS job whitelists, MRS ranks. **MRS appears in exactly one
  file** (`atlas_character/lua/character/sv_character.lua`) and is absent from the snapshot.

## Addon summary

| addon | lines | namespace | net | verdict |
|---|---|---|---|---|
| atlas_core | 303 | `ATLASCORE` | 2 | redesign |
| atlas_character | 3,432 | `CHARACTER` | 7 | retain concept, redesign |
| atlas_data | 270 | `ATLASDATA` | 0 | redesign |
| atlas_chat | 94 | `CHAT_CMDS` | 1 (unused) | defer |
| atlas_hud | 1,170 | none | 2 | redesign (does not compile) |
| atlas_department | 2,506 | `ATLAS_DEPTMONEYSYS` | 8 | redesign (does not compile) |
| atlas_inventory | 9,669 | `INVENTORY` | 29 | defer (large, partly sound) |
| atlas_progression | 734 | `PROGRESSION` | 4 | defer |
| atlas_enforcer | 2,848 | `ENFORCER` | 4 | redesign |
| atlas_breach | 1,257 | `Atlas_Breach`, `SCP` | 6 | retain concept, redesign |
| atlas_environment | 557 | `USS_CALC` | 0 | drop (cosmetic) |
| atlas_event | 590 | none | 1 | drop framing; keep 3 stools |
| atlas_medical | 5,761 | `ATLASMED`, FAS2 | 8 | defer; FAS2 licensing risk |
| atlas_power | 1,479 | `RESEARCH` | 2 | redesign (map-coupled) |
| atlas_site_eng | 196 | `AU_Site_Engineer` | 0 | retain concept |
| atlas_weapon | 18,935 | `CustomizableWeaponry` | 16 | drop (vendored CW2.0) |
| atlas_weapon_scps | 1,835 | `SCP`, `ATLASSCPSWEPS` | 31 | defer |
| atlas_disguise | 531 | `ADQ` | 4 | retain concept |
| atlas_vents | 323 | `VENTS` | 4 | redesign (PIN bug) |
| atlas_raid_locker | 158 | none | 0 | unclear |
| atlas_verify | 181 | none | 2 | drop (creds + rank grant) |
| atlas_activity | 668 | `ACTIVITY` | 2 | redesign (wrong hook) |
| atlas_store | 287 | `STORE` | 0 | defer |
| au_core | 968 | `AtlasAddons` | 1 | drop (no-reuse header) |
| autils | 566 | `autil` | 1 (broken) | defer |

---

## atlas_core

**Purpose.** Shared utilities, a client-ready handshake, a chat relay, a SQL error printer.

**Load.** `lua/autorun/sh_atlas_core.lua:1-23` — hand-written `if SERVER / elseif CLIENT`, shared
files `include`d then `AddCSLuaFile`d in the same branch (`:5-21`). No manifest, version or failure
isolation.

**API.** `ATLASCORE.UTIL` (`lua/atlascore/shared/sh_util.lua`): `isValidName` (3–10 alphabetic, `:3`),
`isSafeDescription` (allowlist, `:19`), profanity check with masked-character normalisation
(`:36-118`), `getSteamID64`/`getSteamID` (`:130-146`), a SteamID cache rebuilt on
`PlayerAuthed`/`PlayerDisconnected`, and `rateLimiter(ply, actionID, interval, times)`.

**Defects.** `rateLimiter` keys by `ply:UserID() .. "_" .. actionID` and never cleans up on disconnect
(recycled UserIDs can inherit a bucket). It is used by character actions and almost nowhere else.
`sv_errordetection.lua:1-7` replaces the metatable of the global `sql` library to print errors — a
global side effect on an engine library. `sh_sendchat.lua:3-18` sends an arbitrary `{...}` table to a
client which does `chat.AddText(unpack(args))` (no length/type cap). `sv_playernetworking.lua:5`
prints `ply:Nick()` on every connection and validates nothing.

**Persistence/config.** None.

**Verdict: redesign.** Keep the ideas (SteamID cache, text validator, rate limiter) and rebuild them
with bounded buckets, disconnect cleanup and explicit allowlists; drop the `sql` metatable hack.

---

## atlas_character

**Purpose.** Multi-character identity: create/edit/delete, faction model + height, apply
team/model/scale, gate job changes behind character selection.

**Load.** `lua/autorun/sh_char_load.lua:1-34`. `sh_character.lua` is **1 line**;
`ui/cl_ui_charscreen.lua.old` is dead.

**Net.** Seven strings at `sv_character.lua:16-22` (`ATLAS::Characters::{CreateChar,RequestChars,
SendChars,PlayChar,EditChar,DeleteChar,OpenUI}`); receivers at `:305`, `:312`, `:326`, `:366`, `:392`.

**Sound parts.** Creation validates shape before persistence — names, description allowlist, height,
team, faction, model (`validateCharParams`, `:39-52`). Every character query is scoped by
`ply:SteamID64()`, so one player cannot read another's sheet. `playerCanChangeTeam` blocks direct
team changes into character jobs and opens the UI instead.

**Defects.** `CreateChar` calls `PrintTable(data)` on the raw payload (`:305-309`, repeated on
play/edit/delete) → player-authored descriptions go to the server console/logs. `RetrieveChar` has
`-- TODO: Validate params` (`:122`) and builds its predicate from first/last name + SteamID64 via
ATLASDATA. `UpdateChar` implements edit as **delete-then-create**, so a failed create loses the
character. `Apply` stores the character in `CHARACTER.CurChars[steamid]` before
`ply:changeTeam(...)`, restores on failure, then prints raw team/slot numbers. Job limits are read ad
hoc (`team.NumPlayers` vs `RPExtraTeams[id].max`) inside the apply path, not as one rule. `{RANK}`
formatting needs `MRS.GetNWdata`/`MRS.Ranks` (`PlayerChangedTeam` handler) — MRS is missing.

**Persistence.** `atlas_characters` (default, `sh_char_config.lua:133`) via ATLASDATA (HTTP), not SQL.
`CharLimit = 3`.

**Config.** Factions (`FOUNDATION`, `CHAOS`, `CIVILIAN`, `D-CLASS`), per-faction gendered model lists,
job-model allowlist, 63–75 height table, table name.

**Verdict: retain concept, redesign.** Separation of Steam account from character is the most
valuable idea in the reference. Keep server-owned ownership checks, validate-before-persist, and the
"job changes go through character select" gate. Replace delete-then-create, ATLASDATA, payload
prints, ad-hoc limits and MRS coupling.

---

## atlas_data

**Purpose.** The entire persistence layer: an HTTP client for a separately hosted API.

**Evidence.** `lua/autorun/sh_load_atlasdata.lua:1-7`; `lua/atlasdata/sv_data.lua:1` sets
`ATLASDATA.APIURL` to a placeholder `X.X.X.X:XXXX/API` (value not reproduced). `:4-15` error-code map;
`:44` `defineRequestError`. Consumers call `ATLASDATA.CreateTable/CommitData/RequestData/DeleteData`.

**Why it matters.** Characters, bans, warnings, department money and activity all depend on a remote
service with no local fallback, so its availability is the server's availability. The trust boundary
is the service: `atlas_enforcer/lua/enforcer/data/sv_data.lua` (`CommitBan`) says *"I don't think we
need to escape any params because Atlas Data is escaping them but we can check."*

**Verdict: redesign.** Keep the repository-shaped API; implement it on `sql`/`mysqloo` behind a driver
with a local fallback.

---

## atlas_chat

**Purpose / evidence.** Client `!rules`/`!discord`/`!store` shortcuts only:
`sh_chatcmds_load.lua:1-8`, `cl_commands.lua:1-33` (`!cmd` → `gui.OpenURL`), `:36-51` (advert timer).
`sv_clearchat.lua:1` registers `Atlas.ClearChat` with **no receiver**.

**Verdict: defer.** Not a chat system; chat and adverts belong in their own modules.

---

## atlas_hud

**Purpose.** Client SCP-RP HUD (identity, notifications, overhead, tasks, weapon, medical) plus a
server shim for `/rp`, `/me`, weapon selection.

**Evidence.** `lua/autorun/sh_scprphud.lua:1-17` (`AddCSLuaFile` ×6, `include` ×6 on CLIENT). No
namespace at all. `sv_scprphud.lua:3-10` `net.Receive("SCPHUDWeaponChangeNetMessage")` reads an
**entity** and calls `p:SelectWeapon(wep:GetClass())`; it checks `IsValid(p)` and `Alive` but never
that the weapon belongs to `p` — a client-driven state change without an ownership check. `:14-36`
implements `/rp`/`/me` with `DarkRP.talkToRange` and `GAMEMODE.Config.talkDistance` — a hard DarkRP
dependency inside "HUD". `lua/ui/hud.lua:284` opens `net.Receive("_Notify")`, an unprefixed string.
Six files including `sv_scprphud.lua` and `ui/hud.lua` fail to compile.

**Verdict: redesign.** Keep the elements; build one namespaced, receive-only module with no DarkRP
calls. `/me` belongs to chat.

---

## atlas_department

**Purpose.** Per-department bank: shared money per job category, deposit/withdraw, hourly income,
maintenance and boosts, via a world terminal entity.

**Evidence.** Config is keyed by **category name strings** (`sh_deptmoneysys.lua:4-15`) and by **job
name** (`AllowedDepositTeams`, `:36-45`) — renaming a job/category silently changes permissions. Six
SQL tables created at boot (`sv_deptmoneysys.lua:55-99`). Queries concatenate strings, e.g.
`... WHERE department = '<dept>'` (`:109`) with `dept` from `ply:getJobCategory()` (`sh_deptmoneysys.lua:233`).
`sh_deptmoneysys.lua:1` is `// CONFIGURATION` and `sv_deptmoneysys.lua:355` is `if !IsValid(p)`;
both are syntax errors outside GLua, so **this addon does not compile as archived** (3 failing files).
`sv_deptmoneysys.lua:354` reads an amount and passes it to `updateDeptMoneyDepositWithdraw` with only
`IsValid` as a guard. `sv_pay_dept_maintain` (`:360`) indexes `SV_ATLAS_DEPTMONEYSYS_TABLE[dept]` with
no nil check.

**Verdict: redesign or drop.** Department budgets with maintenance pressure are good texture; the
implementation is string-coupled, uncompilable here and trusts category names.

---

## atlas_inventory

**Purpose.** Slot-limited items with weapons/armour, crafting, trading, weight, mining, garbage and
contraband.

**Evidence.** `lua/autorun/sh_load_inv.lua:1-45`; 29 strings.

**Sound parts.** `INVENTORY:AddItem` rejects a full inventory and unknown items before insert
(`sv_inventory.lua:52-80`). Trades validate partner entity, request token, distance (`>1000`) and
both players (`:661-700`). `Inventory::RepairArmor` is the best-validated receiver in the tree: bool
confirm, valid entity, `ent_armor_repair` class check, 400-unit distance, money check.

**Risky.** Item-mutating receivers take a raw `net.ReadInt(21)` and call
`RemoveItem/UseItem/EquipItem/UnequipItem` with no ownership pre-check at the receiver — safety rests
on the callee looking the id up in that player's table. `Inventory::TradeUpdate` applies a whole
`net.ReadTable()` with no schema. 7/81 files fail syntax check.

**Verdict: defer.** Re-derive a small slot inventory with server-owned ids and a strict per-message
schema; do not port 9.7k lines.

---

## atlas_progression

**Purpose.** Per-player, per-module upgrade levels (health, armour, weight, second heart) bought at
a node entity.

**Evidence.** `sh_load_progression.lua:1-14` includes `sh_config.lua` **twice** on the server (`:3`,
`:5`). `sv_progression.lua:25` creates `progression_data(steamid TEXT, module TEXT, level TEXT)`;
`:31-36` concatenates SteamID64, `skill` and `level` into SQL. `:40-41` `ResetData` runs
`DROP TABLE progression_data`; `:45-59` triggers it automatically on month change. `:157` is
`net.Receive("PROGRESSION.CL.BuyUpgrade")` — receiver validation **unverified**.

**Verdict: defer.** Keep per-module levels; use a parameterised repository and drop the destructive
monthly wipe.

---

## atlas_enforcer

**Purpose.** Staff moderation: bans, warnings, evasion, spray safeguard, mute/stop, Derma UI, SAM
permissions.

**Evidence.** `sh_load_enforcer.lua:1-34`. `sh_permissions.lua:1-10` registers seven SAM permissions
at `"admin"`: `give_warn`, `delete_warn`, `edit_warn`, `view_warning_db`, `view_ban_db`, `edit_ban`,
`delete_ban` — the only permission model in the reference. `sv_permissions.lua:1-2` is a stub whose
only statement is `prin("Loaded SAM Permissions for Enforcer")` (typo), so it **errors at load** and
the intended setup never runs. `data/sv_data.lua:10-24` creates tables via ATLASDATA; `CommitBan`
(`:26-50`) assumes remote escaping. No local audit trail independent of the service.

**Verdict: redesign.** Make ban/warn/evidence a local, append-only audit log with immutable
actor/target/reason/time; expose a permission resolver so SAM/ULX groups can map in.

---

## atlas_breach

**Purpose.** The SCP breach feature: per-SCP-job config (position, time, sound, adverts, queue limit),
a client menu, and the server transition that moves an SCP player out of containment.

**Evidence.** `lua/autorun/atlas_breach_load.lua:1-23`; four strings (`:10-14`). Config is JSON at
`atlas_breach/atlas_scps.json` (`scp_config.lua:5`), keyed by DarkRP **team id**, saved by job
**command** (`:32-58`), reversed on load (`:60-84`); `BreachTimeLimit = 120` (`:3`).
`sv/core.lua:104-112` is the security centre:
`net.Receive("Atlas_Breach::Interactions")` reads a method **string** and dispatches
`methods[method](ply)` with **no permission check, no rate limit, and no check that the player is an
SCP, alive, or in a breachable state** — any client can call `breach`. `Breach(ply)` (`:62`) is the
transition; `Add/Remove/Reset` (`:19-60`) and the team/spawn/disconnect hooks (`:114-148`) are the
whole state machine. No global containment state, alert level, cooldown or recontainment loop.

**Verdict: retain concept, redesign enforcement.** "A breach is an authorised SCP state transition
with a time window and spawn point" is the right primitive; validate role/state/permission/rate
server-side and key config by SCP id, not DarkRP team id.

---

## atlas_environment / atlas_event

**Purpose / evidence.** `atlas_environment` is client-only ambience (footsteps, view bob, shoot
visuals, vignette): `sh_atlas_ambience.lua:1-11`, namespace `USS_CALC`, 12 hooks, 0 strings, 6 failing
files. `atlas_event` has no event system: `sv_block_npc_wep_drop.lua:1-3` sets `spawnflags 8192` on
`PlayerSpawnNPC`; the rest is `sam/modules/npc_tools.lua` plus four tool stools (`npcweld`,
`self_color`, `self_material`, `superfreeze`).

**Verdict: drop environment; keep the stools as staff tools.** Random events live in
`au_random_events`, a different addon.

---

## atlas_medical

**Purpose / evidence.** Bone damage, downed/revive ("second chance") and defibs:
`atlas_medical_load.lua:1-22`, `second_chance/sv_sc.lua:1-40` (strings
`ATLAS.SecondChance.Revive/Kill/Msg`, SteamID64 allowlist; receiver permission checks **not read**).
11/38 files fail syntax check. FA:S 2.0 is vendored (`lua/weapons/fas2_base/*`) — third-party code
under its own licence.

**Verdict: defer.** Keep downed/revive by a medical role; do not vendor FAS2.

---

## atlas_power

**Purpose / evidence.** Facility power/research: power-down state, light flicker, pharma crafting and
world entities (`ent_alarm_alert`, `ent_power_deposit`, `ent_cover_button`); `sh_atlas_power.lua:1-18`,
namespace `RESEARCH`. `sv_power.lua:1-40` caches lights **by hardcoded map entity names**
(`lcz_light`, `hcz_light`, `ez_light`, `red_light_emergency`); `ISPOWERDOWN` is the only power state.
Research essences live in `atlas_inventory/lua/inventory/items/`, sharing a directory with inventory.

**Verdict: redesign.** Keep the power state; replace map-name coupling with a named-tag registry and
separate research items from inventory internals.

---

## atlas_site_eng

**Purpose / evidence.** Reactor, life support and containment control with job-gated repair:
`au_site_eng.lua:1-9` (three singleton slots, `Whitelisted_Jobs = { [TEAM_SITETECH or ""] = true }`),
`entities/reactor_system.lua:1-45` (`MaxHP 5000`, `DecayTime 7200`, one instance, `Use` repairs for
whitelisted jobs, `Think` decays HP). If jobs fail to load the whitelist silently becomes `[""]`.

**Verdict: retain concept.** Resolve team ids from config with nil checks.

---

## atlas_weapon / atlas_weapon_scps

**Purpose / evidence.** `atlas_weapon` is vendored Customizable Weaponry 2.0: `cw_init.lua:1-45+`
defines a **global** `loadFile` (`:4-7`), sets `CustomizableWeaponry` (`:19-20`) and hand-orders ~40
includes; 275 files, 18.9k lines. `atlas_weapon_scps` is SCP SWEPs/entities for 035/106/662/682
(`sh_atlas_scp_sys.lua:1` is just `SCP = SCP or {}`; `sh_swepvars.lua:1-4`; 31 strings, 3 failing files).

**Verdict: drop CW2.0** (third-party, licence unstated — use it as an external dependency behind an
adapter). **Defer the SCP SWEPs** until each SCP's behaviour is specified.

---

## atlas_disguise

**Purpose / evidence.** A locker that swaps model and strips weapons to a disguise, then restores:
`sh_load_disguise.lua:1-14`, `sv_disguise.lua:1-3`. `CanUseLocker` (`:8-16`) rejects blacklisted
jobs/factions via `RPExtraTeams`; `ApplyDisguise` (`:18-70`) caches model/inventory weapons, strips
everything outside a **hardcoded 25-entry allowlist** and sets speed 240; `RemoveDisguise` (`:72+`)
restores. Cached state is SteamID64-keyed; a disconnect-while-disguised cleanup path was **not found**.

**Verdict: retain concept.** Config-driven allowlists and an explicit restore on disconnect.

---

## atlas_vents

**Purpose.** Vent network with a keypad console; a shared PIN toggles openness.

**Evidence.** `atlas_vents_load.lua:1-7`; four strings. `VENTS.Code` defaults to **1234** (`:8`);
`ChangePin` picks a random 4-digit number (`:64-66`). `:90-97`:
`net.Receive("ATLAS.VENTS.PinEntry")` reads an int, compares it to `VENTS.Code`, calls `VENTS.Off()`.
The faction check is **commented out** (`:92`); there is no rate limit or attempt counter, so a client
can brute-force 10,000 PINs, and the PIN only changes after a successful open. `VENTS.Blocks`
(`:10-12`) is a stub — vent blocking is unimplemented.

**Verdict: redesign.** Permission-gated interaction with a server-side attempt counter and audit log.

---

## atlas_raid_locker

**Purpose: unclear.** Only `ent_ci_raid_boost_locker` and `ent_f_raid_boost_locker` (158 lines, no
autorun, no shared system, no strings). **Verdict: defer** — read both `init.lua` files first; as
archived it is two map entities, not a raid system.

---

## atlas_verify

**Purpose.** External account verification: query a MySQL `users` table by SteamID64, then grant a
rank and whitelist jobs.

**Evidence.** `sh_load_verify.lua:1-6`. `sv_verify.lua:1` `require("mysqloo")`; `:3-7` declare DB
host/user/password/database/port as **hardcoded literals** (placeholders here; values not
reproduced). `:47` concatenates `ply:SteamID64()` into the query. `:56` runs
`RunConsoleCommand("sam", "setrank", ply:SteamID(), "member")` — a DB row causes in-game rank
escalation — and `:58-60` grants `TEAM_EXPDCLASS`, `TEAM_ISTCADET`, `TEAM_EXPCIVI`. `:80-82`
`net.Receive("VERIFY:ME")` calls `VerifyPlayer` per message with **no rate limit** (unlimited MySQL
queries). `:19-22`/`:30-33` can stack reconnect timers.

**Verdict: drop.** Credentials in-tree, unbounded query trigger, DB-driven rank grant. If wanted, do
it out-of-band with credentials outside the addon and a signed, rate-limited grant.

---

## atlas_activity / atlas_store

**Purpose / evidence.** `atlas_activity` records job stints (`player_job_activity`: steamid, rpname,
job, start/end, duration) via ATLASDATA (`sv_activity.lua:6-24`); `:27-35` starts on
`PlayerInitialSpawn`, **`:38` hooks `"OnPlayerChangedTeam"`** — not a base GMod hook (it exists in
DarkRP, so this may only fire with DarkRP present) — and `:73+` commits on disconnect.
`atlas_store` is an entitlement table `store_roles(steamid, role, assigner, timestamp)` plus
assign/remove helpers (`sh_load_store.lua:1-26`, `sv_main.lua:1-40`).

**Verdict: redesign activity** (store locally, drop RP name, add retention); **defer store** (payment
integration is out of framework scope).

---

## au_core / autils

**Purpose / evidence.** `au_core` is a second, competing core: `sh_init.lua:1-24` auto-includes
`atlas_addons/shared/*.lua` via `file.Find` (`:11-16`) and initialises `AtlasAddons.Net` (`:18-20`);
`sv_networking.lua:1-40` maps type names to `net.Write*`/`net.Read*`. Its header says *"This file has
been copyrighted by Atlas Uprising. Do not distribute or copy any files."* (`:1-4`). `autils` holds
shared helpers and a VGUI toolkit; `sh_autils.lua:1` calls `AddCSLuaFile()` with no argument (no-op),
and `:20` calls `util.AddNetworkString("AUtils.NetworkReady", function ... end)` — the API takes only a
string, so the callback is discarded and **no `net.Receive` is registered**; `:25` fires
`hook.Run("AUtilFinishLoad")` at file scope before other addons load.

**Verdict: drop au_core** (competing loader, no-reuse header; the "declare a protocol once" idea is
worth reimplementing independently). **Defer autils** — review the VGUI helpers, never the network layer.

---

## Cross-cutting 1 — real load order, and where it breaks

1. Every addon ships its own `lua/autorun/*.lua`. GMod loads addons by folder name, each autorun file
   in filesystem order; there is **no cross-addon manifest or dependency declaration** anywhere.
2. Practical order is alphabetical by folder: `_chatradioaliases`, `_devfunc`, …, `amnestics`,
   `atlas_*`, `au_*`, `autils`. So **`atlas_character` loads before `atlas_core`**. It survives only
   because `sh_char_load.lua` never touches `ATLASCORE` at file scope; the first access is inside a
   function called later.
3. **`autils` loads last**, after every `atlas_*` addon that may call `autil.*`; safe only because
   calls are deferred.
4. **`atlas_data`** (persistence) also loads after character/department/enforcer, which call
   `ATLASDATA.*`; again saved by deferred calls.
5. Two loaders coexist: per-addon autorun and `au_core`'s `file.Find`. Nothing defines precedence or
   double-load behaviour.
6. Concrete load-layer defects: `sh_load_progression.lua:3`/`:5` double-include; `sh_character.lua`
   is one line and `cl_ui_charscreen.lua.old` ships dead; `sv_permissions.lua:2` throws on load;
   `sh_autils.lua:20` misuses `AddNetworkString`; 154 files (13%) do not compile, including the job
   table.
7. Consequence: the archive **cannot serve as a runnable baseline**. It is a statement of intent; any
   port must re-establish load order, compile health and dependency presence from zero.

## Cross-cutting 2 — the actual role/department/permission model

**Scale.** `darkrp_modification/lua/darkrp_customthings/jobs.lua` defines **161 jobs**. Factions:
`FOUNDATION` 89, `CHAOS` 31, `SCP` 25, `D-CLASS` 8, `CIVILIAN` 6, `STAFF` 1.

**Job shape.** DarkRP tables with custom fields consumed by Atlas addons: `command`, `faction`,
`department`, `category`, `isSCP`, `noChar`, `nameFormat`, `armorValue`, `max`, `salary`, `admin`,
`hasLicense`, `weapons`, `model(s)`, `PlayerSpawn` (SCP-096's job sets `ply:SetHealth(99999999)` and
gives `au_scp096_swep` — `jobs.lua`, SCP-096 entry).

**What actually gates a job.**
- `max` — the only enforced cap; SCP jobs are almost all `max = 1` (e.g. `scp035`, `scp096`).
- `admin` — present on all 161 jobs, mostly `0`.
- `hasLicense` — present on all 161, `false` on those inspected; used as a universal field, not a gate.
- `customCheck` — **zero occurrences**: no per-job predicate and no whitelist in code.
- Whitelists are external: `atlas_verify/sv_verify.lua:58-60` grants three GAS job whitelists from a
  MySQL row, and many descriptions end with "[APPLY ON THE FORUMS OR PURCHASE ON OUR STORE TO ACCESS]"
  (`jobs.lua`, e.g. SCP-049). The real gate is a forum/store process.
- Staff permission exists only as seven SAM permissions at admin level
  (`atlas_enforcer/lua/enforcer/sh_permissions.lua:2-9`); nothing else checks a permission.
- `atlas_department` gates money by **category name** (`sh_deptmoneysys.lua:4-15`) and **job name**
  (`:36-45`), so renaming a job changes permissions without review.
- Ranks: `atlas_character` formats `{RANK}` from `MRS.GetNWdata`/`MRS.Ranks` (`PlayerChangedTeam`
  handler); MRS is not in the snapshot, so rank display is broken here.

**Net effect.** There is no first-class permission model: role = DarkRP job, rank = external addon NW
data, whitelist = external DB, permission = SAM groups. A new framework must own all four.

## Cross-cutting 3 — the containment/breach model as implemented

1. **Breach is a job transition, not a simulation.** `Atlas_Breach.SCPs` maps DarkRP team id → config
   (`scp_config.lua`), persisted as JSON keyed by job command (`:32-58`). `Breach(ply)`
   (`sv/core.lua:62`) moves a **player** out of containment, starts adverts/sounds and a
   `BreachTimeLimit = 120` window (`scp_config.lua:3`).
2. **State is per-player and timer-based.** `Add/Remove/Reset` (`sv/core.lua:19-60`) plus
   `PlayerChangedTeam`/`PlayerSpawn`/`PlayerDisconnected` (`:114-148`) are the whole machine. No global
   containment status, alert level, breach counter, cooldown or recontainment objective.
3. **The trigger is client-authoritative.** `Atlas_Breach::Interactions` (`sv/core.lua:104-112`)
   dispatches a client-supplied method string into `Breach` with no permission, role or state check —
   the clearest "client asks, server obeys" in the tree.
4. **SCP abilities live in SWEPs, not containment.** `atlas_weapon_scps` supplies 035/106/662/682;
   `scpsweps_temp` supplies `weapon_scp096`, `weapon_scp939`, `scp-096/shared.lua`. SCP-096's whole
   "rage" model in `scpsweps_temp/lua/autorun/server/scp096.lua:1` is two convars
   (`scp096_crytime`, `scp096_ragetime`), two sounds and a freeze-on-death hook.
5. **No SCP-173 observation system exists.** `SCP-173` appears only as a job entry and in
   inventory/elixir text; there is no blink/LOS/freeze implementation to learn from.
6. **Facility signal is split three ways:** `atlas_power`'s `ent_alarm_alert` + map-named light
   flicker, `atlas_site_eng`'s reactor/life-support singletons, and `atlas_breach`'s
   `Atlas_Breach::PlaySound`. Nothing coordinates them.
7. **SCP-294 is the only self-contained SCP system:** `scp_294/lua/scp294/*` (config, server init,
   JSON at `scp294/data.txt`, SAM-gated `scp294_save/load/debug` concommands at `sv_command.lua:1-40`).
   A vending machine, but a good example of a feature that owns its data and commands.

**Net effect.** The reference models *breach as an event on a player job*, with no facility state and
no counterplay loop. A new framework should invert it: containment is a first-class state machine
(contained → breached → recontained) with SCP definitions, a population-aware breach director, and
per-SCP behaviour modules that read that state.

---

## Evidence gaps

- `atlas_raid_locker` — entity-only; behaviour not read.
- `atlas_progression` buy-upgrade receiver, `atlas_medical` second-chance receivers — validation not
  read; marked **unverified**.
- `atlas_inventory` callee-side ownership (`RemoveItem`/`UseItem`) — inferred from shape, not read
  line by line.
- No Garry's Mod, DarkRP, SAM, MRS, Atlas Data service or MySQL was available. Every "works/doesn't
  work" statement is a static-code statement; the 154 syntax failures are the only executed check.
