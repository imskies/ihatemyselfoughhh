# External research: what a good SCP:RP framework has to get right

This is the outside-in half of the reconnaissance. The inside-out half is `RECONNAISSANCE.md`
(what the reference actually does). Sources are linked; anything unverified is marked.

## 1. "SCP:RP" is a server genre, not a shipped framework

There is no canonical Workshop gamemode called "SCP:RP". The name is a server/collection convention;
by subscribers the big *gamemodes* are Breach and SCP: Lost Control. Most SCP:RP servers are assembled
from many addons on top of an RP base. That matters for design: **the framework is the integration
layer, not the game**, so it has to be tolerant of missing or conflicting addons.

| Project | Licence | Type | Architecture worth stealing / avoiding |
|---|---|---|---|
| [Breach](https://steamcommunity.com/sharedfiles/filedetails/?id=862448114) | none stated | gamemode | Round-type driven, hard role list, 5 SCPs, keycards 1–5 as map items, requires 13 content addons. Abandoned since 2019. **Avoid:** no licence, no framework seam. |
| [SCP: Lost Control](https://github.com/danx91/SCP-LC) | CC BY-SA 3.0 | gamemode | OOP, SCPs/classes/items as plugins; the author's own post-mortem says Breach "was not coded well… fixing one problem caused 3 new ones". **Steal:** plugin seam per SCP. |
| [D-SCP Base](https://github.com/d3nosaur/GMOD-SCP-Base) | GPL-3.0 | addon base | `RegisterSCP(table)` + per-SCP `Hooks` dispatcher that only installs a GMod hook while a listener exists; `ActiveSCPs[ply]` mirrored to clients; JSON config with a generated VGUI. **Steal:** data-driven SCP registration and demand-driven hooks. |
| [GuthSCP base](https://github.com/Guthen/guthscpbase) + [173](https://github.com/Guthen/guthscp173) / [096](https://github.com/Guthen/guthscp096) / [keycard](https://github.com/Guthen/guthscpkeycard) | CC BY-SA 3.0 | addon framework | Shared base entity, shared sound system, entity-breaking layer, conflict workaround system, in-game config editor, map-entity tool for doors. **Steal:** one base entity + one config editor; access as data on doors. |
| [DarkRP-SO](https://github.com/OverlordAkise/darkrp-so) | MIT | gamemode (DarkRP strip) | Deletes what SCPRP never uses and keeps `allow_compatibility.lua` so old addons do not explode; converts umsg to net. **Steal:** compatibility shim instead of editing upstream. |
| [Luctus scprp-addons](https://github.com/OverlordAkise/scprp-addons) | GPL-3.0 | addon pack on DarkRP | ~50 small `luctus_*` systems (keycard, codes, breach, SCP management, research, exams, amnestics, SCPs). **Steal:** one system per addon, small files. |
| [Helix-SCPRP](https://github.com/SleepyMode/Helix-SCPRP) | Unlicense | Helix schema | Helix plugin model: `plugins/<id>/sh_plugin.lua`, `PLUGIN.name/author/description`, `ix.plugin.list`, `PluginShouldLoad`. See [Helix docs](https://docs.gethelix.co/manual/getting-started). |

### What the good ones do that the bad ones do not

1. Register content as **data** (`RegisterSCP(table)`), not as `hook.Add` soup per SCP.
2. **Install hooks/timers only while a listener exists** (D-SCP Base), so idle SCPs cost nothing.
3. Keep **one base entity**, one sound layer, one config editor, instead of each module rolling its own.
4. Put **access on data** (door → keycard level) with an in-game tool, not hardcoded door names.
5. Separate **SCP state** from the player entity and tear it down on switch/removal.
6. Ship a **plugin seam** so a server can add an SCP without forking the framework.
7. Provide a **compatibility shim** when replacing upstream behaviour.
8. Publish a **licence** — Breach and SCP-Site-Breach have none, which legally blocks reuse.
9. Write a **post-mortem** when rewriting; the SCP-LC note is the only one found, and it is the most
   useful document in this list.

## 2. What players and staff expect from the server

Evidence is weighted to public rules and accepted/denied suggestions from a large serious-RP server
(Civil Networks SCP-RP), so treat numbers as unverified and the *shape* as reliable.

1. **A persistent shift, not a round.** Every role needs something useful when the main event is not
   happening. The strongest failure evidence is SCPs sitting in cells for hours, D-Class waiting for
   researchers, and researchers sidelined by combat.
   ([XP guide](https://civilnetworks.net/community/threads/scp-rp-gaining-levels.27982),
   [SCP wait times](https://civilnetworks.net/community/threads/scp-wait-times-rp-involvement.39410))
2. **Breach pacing must be population-aware.** Low-pop servers accepted disabling breaches because one
   173 breach could last an hour. The framework needs a minimum player count, concurrency cap,
   cooldown, and SCP scaling.
   ([low-pop breach change](https://www.civilnetworks.net/community/threads/disable-breaches-on-very-low-pop.40833))
3. **Every SCP needs an objective and counterplay**, encoded as data: allowed abilities, speech policy,
   containment bounds, recontain method, "must attempt to leave".
   ([SCP rules table](https://civilnetworks.net/community/threads/scp-rp-rules.2244))
4. **Every role needs a handoff.** Research request → guard escort → D-Class assigned → SCP notified →
   document → possible breach. Without an in-game request layer, players coordinate on Discord, which
   the rules call metagaming.
5. **Rules should be mechanical where possible**: restraint, gunpoint, bodycam, NLR timer, raid
   authorisation, playtime gates, AFK-on-SCP. ([staff rulings](https://civilnetworks.net/community/threads/scp-rp-staff-rulings.23582))
6. **Separate OOC rules from IC policy.** Staff explicitly do not adjudicate in-character ethics
   disputes; code should support IC consequences instead.
7. **Performance is gameplay.** Players describe lag as making RP impossible; cosmetics and dupes are
   the usual cause. Budget entities, ragdolls and materials.
   ([lag thread](https://civilnetworks.net/community/threads/uk-the-lag-is-affecting-everyones-rp.25127))
8. **Monetise cosmetics and convenience, never unique combat power.** Permaweapons that override a job
   kit had to be disabled for ERT. ([monthly news](https://civilnetworks.net/community/threads/scp-monthly-news-july.39841))

Consequences adopted here: alert/breach state machine with cooldown and minimum population, audit trail
on every privileged transition, permission-gated staff commands, and no client-side authority anywhere.

## 3. Engine facts that changed the design

| Fact | Source | What we did |
|---|---|---|
| `sql.Query` has **no parameter binding**; `sql.QueryTyped(query, ...)` adds `?` binding only on builds ≥ 2025.05.29 | [sql.Query](https://wiki.facepunch.com/gmod/sql.Query), [sql.QueryTyped](https://wiki.facepunch.com/gmod/sql.QueryTyped) | Repository layer keeps all SQL in one driver, escapes with `sql.SQLStr`, whitelists identifiers, and documents the `QueryTyped` upgrade path. |
| `sql.SQLStr` is SQLite-only escaping, explicitly not for MySQL | [sql.SQLStr](https://wiki.facepunch.com/gmod/sql.SQLStr) | Driver is SQLite by default; MySQL needs a mysqloo driver with real prepared queries. |
| `hook.Call` returns the **first non-nil** result, max 6 values; iteration order is `pairs()` and undefined | [hook.Call](https://wiki.facepunch.com/gmod/hook.Call), [source](https://github.com/Facepunch/garrysmod/blob/master/garrysmod/lua/includes/modules/hook.lua) | The test shim now matches that exactly; no design depends on hook order. |
| `util.AddNetworkString` is mandatory, once, and shares ~4095 slots with `SetNW*`/`SetGlobalString` | [util.AddNetworkString](https://wiki.facepunch.com/gmod/util.AddNetworkString) | Every id is registered centrally at load; the count is small and enumerable (`Net.GetRegistered`). |
| Net messages cap near 65 KB, and a ~256 KB reliable buffer overflow disconnects clients | [net](https://wiki.facepunch.com/gmod/net) | Our ceiling is 8 KB by default and outbound payloads are validated before send. |
| `net.ReadTable` does not preserve key order and cannot carry functions | [net.ReadTable](https://wiki.facepunch.com/gmod/net.ReadTable) | Messages are field-validated into a fresh table; nothing indexes by iteration order. |
| `concommand.Add` is **not** access controlled — the wiki says to check permissions yourself | [concommand.Add](https://wiki.facepunch.com/gmod/concommand.Add) | `SCPF.Commands` refuses to register a command without a permission unless it is console-only. |
| Canonical backdoors are `net.Receive → RunString` and `http.Fetch → RunString` | [workshop backdoors](https://will.io/blog/2014/01/07/workshop-backdoors) | The framework never compiles or executes strings; the recon tool flags those patterns in the reference. |
| `AddCSLuaFile` authorises a download; it does not load. `include` is realm-local | [AddCSLuaFile](https://wiki.facepunch.com/gmod/Global.AddCSLuaFile) | The module manifest declares realm, and the loader `AddCSLuaFile`s client/shared files on the server. |
| DarkRP: `playerCanChangeTeam` returns `canChange, reason`; `getJobTableByCommand` does not exist (real API is `DarkRP.getJobByCommand`) | [hook](https://darkrp.miraheze.org/wiki/Hooks/Server/playerCanChangeTeam), [interface](https://github.com/FPtje/DarkRP/blob/master/gamemode/modules/base/sh_interface.lua) | The DarkRP adapter is pcall-guarded and optional; the native team backend is the default. |
| CAMI is the portable privilege layer across ULX/ServerGuard/SAM/FAdmin | [CAMI docs](https://github.com/thestevec/helix-base/blob/master/docs/advanced/cami.md) | `Permissions.RegisterResolver` is the seam: a CAMI resolver can be dropped in without touching core. |

## 4. Licensing in one page

- SCP wiki text is **CC BY-SA 3.0**: attribution (title, author, source URL, licence, changes) and
  ShareAlike. Commercial use is allowed. ([licensing guide](https://scp-wiki.wikidot.com/licensing-guide))
- The **SCP-173 photograph / *Untitled 2004* is not CC** and must not be used, including a model that
  reproduces the sculpture's likeness. ([SCP-173](https://scp-wiki.wikidot.com/scp-173))
- Workshop addons are licensed for **use**, not redistribution: ship Workshop IDs and
  `resource.AddWorkshop`, never a vendored `.gma` or extracted files.
  ([Workshop rules](https://wiki.facepunch.com/gmod/Steam_Workshop_Rules))
- Valve retail assets may not be redistributed in addons or FastDL; attribution does not cure it.
- Framework code is MIT here; SCP-derived text belongs in a CC BY-SA layer. See `THIRD-PARTY.md`.

## 5. What this means for our build

Adopted: data-driven roles and SCP definitions; a small core with a dependency-ordered manifest; a
repository layer with one SQL file; central net registry with schemas and rate limits; permission
resolvers instead of hard-coded admin checks; audit on every privileged action; alert/breach state
machine with guards; optional DarkRP adapter that fails soft.

Deliberately not adopted: per-SCP hook soup, client-side observation authority, unregistered network
strings, `RunString` configuration, and vendored third-party content.

Deferred until the reference is better understood per-system: inventory, medical, progression,
weapons, disguise, vents, raid locker, verification/kiosk, mining, K9, vehicles. `ROADMAP.md` lists the
interface each must implement; economy was the first of these to ship (`SCPF.Economy`).
