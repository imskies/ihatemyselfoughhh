# Atlas reference — risk register

Evidence base: the archived tree at `reference/atlas-stuff` (`GMod/addons/`, 96 addon
directories, 1,171 Lua files, ~86,000 Lua lines). All `path:line` references below are
relative to `GMod/addons/`. The reference was read only; nothing in it was modified.

Method: static reading plus targeted greps for `net.Receive`, `sql.Query`, `concommand.Add`,
`RunString`/`CompileString`/`setfenv`/`_G[`, player-keyed tables, duplicate hook/net identifiers,
and hardcoded identifiers. Counts: **382 `net.Receive` handlers**, **78 `concommand.Add`**,
**60 `sql.Query` calls containing `..`**, **55 direct `RPExtraTeams` references**.

Severity: **critical** = exploitable for money/items/privilege or remote code execution;
**high** = client-trusted state, injection surface, or data exposure; **medium** = leak,
instability, or bypass requiring a precondition; **low** = hygiene.

Secrets: this document records **paths, line numbers and pattern names only**. No credential,
SteamID, IP or key value is reproduced. Two files hold secret-shaped data:
`atlas_verify/lua/verify/sv_verify.lua:3-7` (five module-scope DB constants — placeholders in
this archive, but the pattern is the hazard) and
`atlas_inventory/lua/inventory/items/devtool.lua:41,45,46` (a hardcoded SteamID).

## Severity summary

| # | Risk | Severity | Primary evidence |
|---|---|---|---|
| 1 | Department-funds withdrawal credits the player before the balance check | critical | `atlas_department/.../sv_deptmoneysys.lua:322-324` |
| 2 | Hardcoded-SteamID item kills other players on pickup/trade | critical | `atlas_inventory/lua/inventory/items/devtool.lua:41,45,46` |
| 3 | SQL built by string concatenation with client-influenced values | critical | 60 sites; worst `atlas_department/.../sv_deptmoneysys.lua:109,324,345,369` |
| 4 | Client-driven `RunString` from a net message | high | `guard-your-server/.../cl_luaguard.lua:3` |
| 5 | `_G[args[1]]` from a concommand argument | high | `scp_457/lua/weapons/swep-457/init.lua:72-104` |
| 6 | Character creation accepts client-supplied team/model with no permission check | high | `atlas_character/lua/character/sv_character.lua:53-64,308-309` |
| 7 | Client realm file writes to `sql` and ships a SteamID list to the server | high | `atlas_enforcer/.../evasion/cl_evasion.lua:10,25,30-32` |
| 8 | `net.ReadInt(32)` money amount with no bounds or cooldown | high | `atlas_department/.../sv_deptmoneysys.lua:354-356` |
| 9 | Unbounded player text written to networked vars | high | `atlas_hud/lua/autorun/server/sv_scprphud.lua:21-33` |
| 10 | Job-change path continues after a failed slot check | high | `scp1048/lua/autorun/server/sv_scp1048.lua:73-79` |

## 1. Client→server handlers that trust the client

**1.1 Department funds: credit before check → infinite money (critical).**
`atlas_department/lua/autorun/server/sv_deptmoneysys.lua:308` `updateDeptMoneyDepositWithdraw`
reads `amount` from the client (`:356 net.ReadInt(32)`), and on the withdraw branch does
`p:setDarkRPVar("money", money + posInt)` at `:322` **before** the department balance test at
`:323`, then returns without debiting the department at `:324`. Requesting more than the
department holds mints the difference into the player's wallet. There is no per-player cooldown
and no upper bound on `amount`.

**1.2 Deposit team restriction is commented out (high).** Same file `:315`: the
`AllowedDepositTeams` guard is commented out, so any job can deposit (and the log is written as
if it were authorised).

**1.3 Net handlers pass raw client ids into item operations (high).**
`atlas_inventory/lua/inventory/sv_inventory.lua:395-419`: `DestroyItem`, `UseItem`, `Craft`,
`EquipItem`, `UnequipItem` each `net.ReadInt(21)` a unique item id and hand it straight to
`INVENTORY:RemoveItem/UseItem/EquipItem`. Ownership is not checked at the boundary, and none of
the five handlers has a rate limit; correctness depends entirely on each downstream function.
`Inventory::TradeRequest` (`:661`) is a separate message from the command at `:650`, and
`TradeRequests` is keyed by SteamID64 with no expiry.

**1.4 Character creation takes the team and model from the payload (high).**
`atlas_character/lua/character/sv_character.lua:53` `validateCharParams` checks name shape,
`type`, description, height, `team` and `preferred_model`, but only for *validity* via
`Utility.isValidTeam` / `Utility.getFactionFromTeam` — there is no whitelist, playtime or
permission check before the row is committed at `:91`. The row is later applied at `:262-264`
(`CurChars` set before `ply:changeTeam`), so a client can create a character for a job it may
not join and rely on the apply path.

**1.5 Handler prints full client payloads to server console (high, data exposure).**
Same file `:308-309`, `:332`, `:372-376`, `:397`: `print("[MAL-C-DEBUG] ...")` plus
`PrintTable(data)` for every create/play/edit/delete. Character descriptions and names end up in
server logs; on a busy server this is unbounded log growth.

**1.6 `net.ReadString()` used for names with no length cap (high).** Same file `:334`, `:393`
read two unbounded strings then validate them; validation happens after allocation, and the
length error is only discovered by the validator.

**1.7 Staff teleport trusts only a user-group string table (medium).**
`atlas_staff_tele/lua/server/sv_tele.lua:19-30` hardcodes a staff usergroup whitelist, then
`:61` accepts a location index with no rate limit; `:95` calls `SetMoveType(MOVETYPE_WALK)` and
`SetPos` on the sender. It is sender-scoped, so not a direct exploit, but it bypasses ULX/SAM
rank checks and breaks if ranks are renamed.

**1.8 Weapon-switch message has no ownership check (medium).**
`atlas_hud/lua/autorun/server/sv_scprphud.lua:3-9`: `net.ReadEntity()` then
`p:SelectWeapon(wep:GetClass())` for any valid entity, with no check that the player owns the
weapon and no rate limit.

**1.9 Generic, unprefixed net strings (medium).** `net.Receive("_Notify")`
(`atlas_hud/lua/ui/hud.lua:284`), `net.Receive("funfish"/"deadfish"/"sadfish")`
(`breachmoney/lua/entities/scp_money/{cl_init,init}.lua`), `net.Receive("atlas_netmsg")`
(`au_core/lua/atlas_addons/*/sv_networking.lua:57`). Short generic names collide with other
addons and make an audit of what is reachable impossible.

**1.10 Two network strings are registered twice (medium).** `PA::notifyallplayers`,
`ATLAS.966.Remove`, `ATLAS.966.Receive` each appear in two `util.AddNetworkString` calls; the
second registration is silently ignored, so whichever handler registers first wins.

**1.11 Custom net dispatcher with no per-event validation (medium).**
`au_core/lua/atlas_addons/server/sv_networking.lua:57-80` dispatches `atlas_netmsg` by
8-bit protocol id plus string name into a handler table. It validates that the *header* exists
but never the body, and unknown headers call `ErrorNoHalt` with the sender's nick — attacker-
controlled volume into the server error stream.

**1.12 `RulesReply` handler can kick the sender only (low).**
`atlas_welcome/lua/welcome/sv_welcome.lua:14-23`: `net.ReadBool()` false → `ply:Kick`. Not an
escalation, but a client that sends false repeatedly can only harm itself and spams the log.

## 2. SQL construction

**2.1 String concatenation is the norm, not the exception (critical).** 60 `sql.Query` call
sites contain `..`. The worst family is `atlas_department/lua/autorun/server/sv_deptmoneysys.lua`:
`:109,117,120,126,319,324,338,343,345,369,404,410,412,422,423,429,433,434,444,445`. The same file
*does* use `sql.SQLStr` at `:502-514`, which proves the safe primitive was known and applied
inconsistently.

**2.2 Numeric interpolation (critical).** `:324` `SET Money = " .. data[1].money - posInt .. "`
and `:369` `SET Money = " .. deptMoney - deptMaintainCost .. "` interpolate arithmetic results.
Any type drift (a string from a prior row, a nil) produces either a SQL syntax error that is
swallowed or a silently wrong balance.

**2.3 Tool-driven progression writes (high).**
`atlas_progression/lua/progression/sv_progression.lua:31,33,36` interpolate `ply:SteamID64()` and
a `skill` / `level` value from the caller; `:53,57` interpolate `os.time()` into an UPDATE with
no WHERE clause (every row is rewritten).

**2.4 Shared elixir inventory (high).** `au_elixir/lua/elixir/sh_elixir.lua:46` `REPLACE INTO ...
VALUES ('" .. steamid .. "', " .. SQLStr(json) .. ")` and `:73` `WHERE id='" .. steamid .. "'`.
`SQLStr` is used for the JSON but not for the id.

**2.5 No transaction around multi-statement money moves (high).** The sequence read-balance →
update-wallet → update-department in `atlas_department` is not wrapped in `sql.Begin/Commit`, so
a mid-sequence failure leaves the two ledgers inconsistent.

**2.6 Table names are constants (good), but column/filter values are not parameterised.** GMod's
`sql` library has no prepared statements, so the only safe pattern is `sql.SQLStr` on every
string plus numeric coercion before interpolation — the rewrite should centralise this rather
than repeating it 60 times.

## 3. Commands, dynamic code and privilege

**3.1 `RunString` on data received from the network (high).**
`guard-your-server/lua/guardyourserver/modules/guardyourplayer/cl_luaguard.lua:1-4` receives
`GYS.GYP.SendLua` and calls `RunString(g)`. The server-side guard
(`sv_luaguard.lua:7-8`) is a *string blacklist* of known-bad one-liners, which is not a security
boundary and makes the client execute whatever the server (or anything able to send that net
string) supplies.

**3.2 `_G[args[1]]` from console-command arguments (high).**
`scp_457/lua/weapons/swep-457/init.lua:72,90,104` register `ADDTEAM457`, `DELETETEAM457`,
`LISTTEAMS`; `:80` and `:98` do `local teamConstant = _G[args[1]]`. An arbitrary global name can
be read and then used as a team id, and the commands have no visible rank check.

**3.3 Concommands without a permission check.** 55 of the 78 `concommand.Add` sites have no
`IsAdmin`/`IsSuperAdmin`/usergroup test in the handler. Representative:
`atlas_department/.../sv_deptmoneysys.lua:670` (`change_bots_teams`),
`atlas_hud/lua/ui/notification.lua:155` (`addTestNotifications`),
`atlas_ec_tools/lua/weapons/gmod_tool/stools/npctool_spawner.lua:404`
(`npctool_spawner_relationships_add`). Several of these are client-only or tool-scoped, but the
pattern means “does this command have a permission check?” cannot be answered by reading the
command list.

**3.4 Correct patterns exist but are local.** `scp_294/lua/scp294/sv_command.lua:5-31` checks
`IsSuperAdmin() or HasPermission("294_editconfig")`; `atlas_power/lua/research/power/sv_power.lua:161,178`
checks `IsSuperAdmin()`; `atlas_laundry/lua/autorun/server/sv_laundry.lua:29,48,60` checks inside
the handler. None of these share a helper, and `ply` is assumed non-nil, so a console invocation
(`ply == nil`) throws.

**3.5 Engine library patched globally (medium).**
`atlas_core/lua/atlascore/server/sv_errordetection.lua:1-7` replaces `sql`'s metatable to print
`m_strError`. Any other addon that assigns to `sql` loses its own error handling, and the
metatable makes `sql` writes behave differently for everyone.

**3.6 Staff chat/announcement path trusts usergroup strings (medium).**
`atlas_staff_tele/lua/server/sv_tele.lua:19-30` enumerates 21 rank strings. Renaming a ULX rank
silently removes staff access; adding one silently grants it.

## 4. Client authority

**4.1 Client realm writes to `sql` (high).**
`atlas_enforcer/lua/enforcer/modules/evasion/cl_evasion.lua:10` runs `sql.Query("SELECT ...")`
in a `cl_` file on `InitPostEntity`, and `:25` executes `INSERT INTO steamids`. `sql` is
server-only, so this either errors or (in a listen-server/singleplayer context) runs against the
local DB. The same block sends the accumulated SteamID list to the server at `:30-32` — a
client-side list of every SteamID the client has ever seen.

**4.2 Item pickup/trade kills other players (critical).**
`atlas_inventory/lua/inventory/items/devtool.lua:41` `OnPickup`, `:45-46` `OnTrade`: if the actor
or target is not one hardcoded SteamID, the victim is `Say("Fuck This")` + `KillSilent()`. This
is a developer backdoor left in a shipped item definition. It also demonstrates the deeper
problem: item hooks receive a *player* and act on it with no authority check.

**4.3 Job change continues after “job is full” (high).**
`scp1048/lua/autorun/server/sv_scp1048.lua:73-75` notifies the player that the 1048-A slots are
full but **does not return**, so `:77-79` still `StripWeapons()` and `SetTeam()`. The slot check
is advisory, and the player is teleported back afterwards (`:83-90`).

**4.4 Height/scale math applied from client data (medium).**
`atlas_character/.../sv_character.lua:270-277` derives `SetModelScale`, `SetViewOffset`,
`SetJumpPower` from the client-supplied `height` after only an `isValidCharHeight` shape check;
`:285-287` repeats it on every spawn.

**4.5 Damage and money are handled server-side (good).** `PostEntityTakeDamage` in
`atlas_inventory/lua/inventory/sv_inventory.lua:421` and the DarkRP money calls in
`atlas_department` are server-side; the problem is the *values* reaching them, not the realm.

## 5. Secrets and personal data

| Path | Line | Pattern | Note |
|---|---|---|---|
| `atlas_verify/lua/verify/sv_verify.lua` | 3-7 | DB host/user/password/database/port constants | Placeholders in this archive; the pattern ships credentials in source |
| `atlas_verify/lua/verify/sv_verify.lua` | 9 | `mysqloo.connect(...)` at file scope | Connect attempt on load; failure path retries via a 5 s looping timer |
| `atlas_inventory/lua/inventory/items/devtool.lua` | 41,45,46 | hardcoded SteamID64 | Grants one account exemption from a kill-on-pickup |
| `darkrp_modification/lua/darkrp_config/settings.lua` | 344-345 | `DefaultPlayerGroups` SteamIDs | Example placeholders; still trains owners to commit identifiers |
| `atlas_inventory/lua/inventory/items/devtool.lua` | 1-18 | model/material paths | No licence statement for the referenced assets |

No live credentials, IPs or real SteamIDs are reproduced here. The archive's README states that
runtime data and SQL ban exports were deliberately excluded, which is the right call.

## 6. Leaks, per-frame work and broadcast scope

**6.1 Player-keyed table with no disconnect cleanup.** `atlas_vents/lua/vents/sv_vents.lua:51`
`VENTS.HealthData[ply] = maxHP` (player object as key, only cleared when the vent session ends);
`atlas_quiz/lua/quiz/sv_quiz.lua:63` indexes an ongoing-quiz table by SteamID64;
`atlas_inventory/lua/inventory/systems/sh_weight.lua:41-76` caches speeds by SteamID64 and clears
only on the weight transition; `INVENTORY.TradeRequests` (see 1.3) never expires.

**6.2 Per-frame work in shared/client hooks (medium).** 40+ `Think`/`HUDPaint`/`Tick` hooks,
several doing more than drawing: `atlas_environment/lua/visuals/cl_shoot.lua:79,176`
(`uss_calculate`, `uss_detect_fire` — traces and entity scans every frame),
`atlas_hud/lua/ui/weapon.lua:211` (`Think` polling the attack bind),
`atlas_welcome/lua/welcome/interfaces/cl_interface_main.lua:306,399` (two `Think` hooks driving a
menu), `biobolt_devui/lua/devui/cl_ui.lua:14` (`Tick`). None is individually fatal; together they
are the difference between 30 and 60 tick on a full server.

**6.3 Unbounded strings written to network vars (high).**
`atlas_hud/lua/autorun/server/sv_scprphud.lua:21-33`: `/me` and `/rp` copy the entire chat line
into `SetNWString("SCPHUDNWStringForActions", msg)`. NW vars replicate to every client, so one
player can push an arbitrarily long string to everyone, repeatedly.

**6.4 Broadcast of data that should be targeted (medium).** `au_core/.../sv_networking.lua:117`
exposes `BroadcastEvent()` with no audience parameter; any protocol registered there can
broadcast. `atlas_department` syncs the full department table to clients
(`sv_dept_moneysys_table_sync_clients`) rather than sending the caller's row.

**6.5 Unbounded server console output from client actions (medium).** See 1.5 and 1.11; also
`atlas_enforcer/lua/enforcer/modules/warns/sv_warns.lua:62-63` `PrintTable` of a player's warnings
on a warn action.

## 7. Load order, coupling and globals

**7.1 Globals read before they exist (high).**
`atlas_verify/lua/verify/sv_verify.lua:56-60` calls `GAS.JobWhitelist:AddToWhitelist(...)` inside
the DB success callback. `GAS` is a third-party global with no presence check; if that addon is
absent or loads later, the callback throws after the player has been verified, leaving the
verification half-applied. The same file calls `RunConsoleCommand("sam", "setrank", ...)` at
`:51`, coupling identity to one admin mod's console syntax.

**7.2 Direct DarkRP internals instead of an adapter (high).** 55 `RPExtraTeams` references, e.g.
`atlas_character/lua/character/sv_character.lua:226,232,246`, `:264`, and
`darkrp_modification` itself. `RPExtraTeams` is a DarkRP implementation detail; any change to
the job table shape breaks characters, and the framework cannot run without DarkRP.

**7.3 Duplicate hook identifiers silently overwrite (medium).** Identical event+name pairs are
registered in more than one file, including `Inventory::PlayerSpawn`, `Inventory::WeightCheck`,
`CW20_Footstep`, `CW20_Grenade_InitPostEntity`, `CW20_RenderScreenspaceEffects`,
`CW20_processBulletsStartCommand`, `AUtils.NWTableReady`, `Atlas.Elixirs.RemoveInv`,
`CodeHUDFonts`, `DeathAnimsBrutal`, `GYS.RootGuard`, `AU.DoorSystem.Initialization`,
`ATLAS.SCP662.Drop`, `ATLAS.COLLAR.RemoveOnDeath`, `ATLAS:DEATH:EMSTRACK`, `ADQ_CLEARCACHE`.
GMod keeps only the last registration; the loser fails silently.

**7.4 Module entry point resets global state.** `atlas_character/lua/autorun/sh_char_load.lua:1`
`CHARACTER = {}` (not `or {}`), so any reload/`lua_run` clears `CurChars` and the apply queue.
The same file includes `sv_character.lua` before `sh_character.lua` (`:8-10`) while the server file
only requires config; order works by accident, not by contract. Commented-out UI loaders remain
at `:15` and `:26`.

**7.5 Six systems with no `autorun` entry at all.** Of 96 addon directories, 19 contain `lua/`
but no `lua/autorun/` file. Most are entity/weapon addons where that is correct, but
`atlas_raid_locker`, `scp4793`, `scp_774-3`, `lawboard`, `memorial`, `microphone` and
`toolgun_ent_logger` are plain libraries with no documented loader — they depend on some other
addon including them, which is exactly the invisible coupling that makes the tree hard to
maintain.

**7.6 File-scope side effects on load (medium).** `atlas_verify/.../sv_verify.lua:13` opens a
MySQL connection at file scope; `atlas_department/.../sv_deptmoneysys.lua:54-99` creates six
tables at file scope; `atlas_enforcer/.../cl_evasion.lua` queries the DB during `InitPostEntity`.
Load order therefore determines whether the first player sees a working system.

**7.7 Two parallel frameworks in one tree (medium).** `atlas_*` (ATLASCORE/ATLAS\*) and `au_*`
(`au_core` + `atlas_netmsg` dispatcher) both implement networking, utilities and UI; `autils` is a
third. `au_core/lua/atlas_addons/` is nested *inside* an `au_` addon while using the `atlas_`
prefix. There is no single owner for “core”.

## 8. Dead, duplicated and obsolete code

**8.1 `.old` file shipped.** `atlas_character/lua/character/ui/cl_ui_charscreen.lua.old` — the
replacement is loaded at `sh_char_load.lua:17`, the old file is dead weight (and reviewers cannot
tell which is authoritative).

**8.2 Duplicate/overlapping systems.** Money is written through at least four paths
(`atlas_department`, `atlas_inventory`, `atlas_progression`, `_levelsys`, plus DarkRP's own
`addMoney`); XP/levels exist in both `_levelsys` and `atlas_progression`; activity tracking in
`atlas_activity` and `_levelsys`; two HUD implementations (`atlas_hud` and
`darkrp_modification/lua/darkrp_modules/hudreplacement`); two death systems (`atlas_death`,
`atlas_death_screen`).

**8.3 Superseded Atlas addons.** `atlas_raid_locker` (158 lines, no entry point) overlaps
`au_raid_system`/`au_raid_resupply`; `atlas_store` overlaps `tebex_permaweapons`; `atlas_quiz`
overlaps `atlas_activity`.

**8.4 Commented-out code and debug scaffolding.** `atlas_power/lua/research/power/sv_power.lua:157`
(`--[[concommand.Add("flicker_lights"...`), `atlas_character/.../sv_character.lua:265`
(`--ply:setRPName(...)`), `atlas_progression/.../cl_upgrade_ui.lua:54` `PrintTable` left in a UI
path, and dozens of `//` comments (not valid Lua comments — they rely on `//` being parsed as an
empty statement followed by a comment, which fails on some constructs).

**8.5 Single-use third-party addons retained.** `guard-your-server` includes a Lua blacklist that
its own net handler bypasses; `forceshields`, `roll`, `nvg`, `thirdperson`, `minimize_swep` are
small Workshop-style addons vendored into the tree with no licence file. See licensing notes.

## 9. Must-fix in the rewrite

| Risk | Design rule that removes it |
|---|---|
| 1.1 credit-before-check | All balance mutations go through one `Economy.Apply(ply, delta, reason)` that checks funds first, clamps, and writes an audit row in the same transaction. No handler may touch money directly. |
| 1.1/8 unbounded amounts | Every numeric net field declares `min`/`max`/`int` and is rejected outside it; economy deltas are additionally clamped server-side. |
| 1.3 raw item ids | Net payload carries an *opaque* action id; the server resolves ownership from its own inventory table and rejects ids not owned by the sender. |
| 1.4 client-picked job/model | Job, model, rank and access are chosen from server-side definitions; the client may only name a role id, and `Roles.CanJoin` re-checks limit, whitelist, playtime and permission. |
| 1.5/6.5 payload printing | No `PrintTable`/`print` of net payloads. Structured logger with levels; player-supplied text is never logged above debug. |
| 1.6 unbounded strings | One schema per message: `type`, `maxLen`, `required`; unknown keys rejected; total payload size capped before deserialisation. |
| 1.9/7.3 generic names | Single namespace `scpf.*` for net strings, hooks and convars; the registry rejects duplicate ids at boot. |
| 2.x SQL concatenation | Repository layer only: drivers expose typed methods (`SaveCharacter`, `SaveGrant`), SQL lives in one file, identifiers are a fixed allowlist, values go through one escape/coerce function. |
| 2.5 multi-step money | Transactional helper around multi-write operations; on failure, no partial state is reported as success. |
| 3.1 dynamic code | No `RunString`/`CompileString`/`loadstring` on network or database input, anywhere. CI check greps for them. |
| 3.2 `_G[...]` | No dynamic global lookup; enums are explicit tables keyed by validated strings. |
| 3.3 concommands | Every command is registered through one helper that takes a `permission` string; console is treated as a distinct, explicitly allowed caller. |
| 3.5 engine table patching | Never set metatables on engine libraries; wrap `sql.Query` in the persistence layer and log its error return. |
| 4.1 client-side DB | Client code never references `sql`, `file` or persistence; enforced by a lint rule on `cl_` files. |
| 4.2 hardcoded SteamID | No identity literals in code; privileged exemptions are grants in the database, audited. |
| 6.1 player-keyed leaks | Every per-player cache is cleared from one `PlayerDisconnected`/`PlayerLoaded` owner, not by each module. |
| 6.2 per-frame work | `Think` is for input/prediction only; world scans run on a 0.1–0.5 s timer with a bounded entity list. |
| 6.3 networked strings | NW vars are for small, bounded, non-textual state; text goes through targeted net messages with a length cap. |
| 7.1 missing dependency | Optional integrations are behind `Integrations.Detect`/`Get`; a missing addon returns `nil` and the caller degrades, never indexes through it. |
| 7.2 DarkRP internals | One `roles` backend interface; DarkRP is an adapter, and the native backend works without it. |
| 7.4 loader state | Module loader is idempotent, records what loaded, and never resets a namespace table on re-include. |
| 7.5 invisible loaders | Every module is listed in one manifest with an explicit realm and dependencies; orphan files fail the boot report. |
| 8.1–8.5 dead code | No `.old`/`.bak` in the repo; one owner per system; third-party code only as a documented Workshop dependency, never vendored. |

