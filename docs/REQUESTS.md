# Requested systems — implemented in 1.1.0

Recorded 2026-12-03 from the server owner. Every reference here — store addon, Workshop item or
community — is for inspiration only, not something to install, copy or imitate asset-for-asset: the goal is similar functionality, built
clean-room in this framework, with no paid addon, copied code, copied assets or copied branding.
The "Today" paragraphs below are the pre-1.1 survey kept for context; the status table records what
shipped. Nothing here has been play-tested in Garry's Mod on this machine; use
[`CHECKLIST-1.1.md`](../CHECKLIST-1.1.md) for the in-game pass.

Systems: 1 SCP SWEPs and 096 bag · 2 `!code` · 3 job creator · 4 character creator · 5 character
selection · 6 HUD/chat · 7 admin suite · 8 medical · 9 F4 menu · 10 scoreboard · 11 keycards/keypads.

## Implementation status (1.1.0)

| # | System | Code | Offline proof |
|---|---|---|---|
| 1 | 173/096 SWEPs, 096 bag | `scp/sv_scp_bag.lua`, `lua/weapons/weapon_scpf_173.lua`, `weapon_scpf_096.lua`, `weapon_scpf_096_bag.lua`; bag marker drawn by `hud/cl_hud.lua` | `bag_spec` |
| 2 | `!code` | `chat/sv_chat_commands.lua` (also `!report`) | `chat_spec`, `moderation_spec` |
| 3 | Job creator | `roles/sv_jobs.lua`, `roles/cl_roles.lua`, F4 editor in `menu/cl_menu.lua`; create/edit/duplicate/disable/delete, stock model and installed-weapon allowlists | `jobs_spec` |
| 4 | Advanced character creator | `character/{sh,sv,cl}_character.lua`, creator in `menu/cl_menu.lua` (model, skin, bodygroups, bounded height, description, preview) | `appearance_spec`, `character_spec` |
| 5 | Character selection overlay | Fullscreen dimmed-world selector in `menu/cl_menu.lua`; centered card terminal, model previews and last-played, auto-opens when no character is active; later F4 visits stay windowed | `character_spec`, `integration_spec` |
| 6 | HUD and chat | `hud/cl_hud.lua` (HP/AP, department, bag blackout), `chat/cl_chat.lua` (timestamps, tags) | `core_spec`, `chat_spec` |
| 7 | Admin suite | `staff/sv_moderation.lua`, `staff/sv_replay.lua`, `staff/cl_admin.lua` (bans, warns, reports, freeze/jail/slay, mute/strip, filterable logs, replay) | `moderation_spec` |
| 8 | Semi-serious medical | `medical/{sh,sv}_medical.lua`, `weapon_scpf_medkit.lua`, `weapon_scpf_defib.lua`, `entities/scpf_medbed.lua`, doctor/nurse loadouts | `medical_spec` |
| 9 | F4 job menu | `menu/cl_menu.lua` card grid, detail pane, search, departments, F4 bind | `roles_spec`, boot |
| 10 | Scoreboard | `menu/cl_scoreboard.lua` | boot (VGUI unverified) |
| 11 | Keycards and keypads | `keycards/{sh,sv}_keycards.lua`, `entities/scpf_keypad.lua`, `entities/scpf_scanner.lua`, six card SWEPs; level/group/PIN persisted by map+position in `data/scpf/keypads.json`, with clear tombstones and cleanup guards | `keycards_spec`, `keypad_persistence_spec` |

## Ground rules for all of it

- Server-authoritative: the client asks, the server validates and decides. No client-side damage,
  model, money, role, ban or code change.
- Derma only unless a UI library is explicitly approved later; one menu per job, no competing panels.
- Stored data is validated field by field and never executed as Lua. A JSON table is data, not code.
- Every privileged action writes an audit row, including denials.
- Each system ships in slices that boot and can be tested on their own; none of them is one giant PR.
- Where a request overlaps an existing deferral (medical, inventory, the weapons adapter, access), the
  ROADMAP row still owns the interface; this file records the request.

## 1. SCP-173 and SCP-096 SWEPs, and the 096 bag

**Reference:** none; direct request.

**Today.** Neither SCP has a loadout: `scp173` and `scp096` define health, limit and a permission but no
`loadout` (`roles/sh_roles.lua:536-548`). There is no `lua/weapons/` folder in the addon at all. Their
combat is passive and server-side in `scp/sv_scp_173.lua` and `scp/sv_scp_096.lua`: 173 freezes while
observed (default `scpf.scp173.freeze_when_observed`) and kills what it reaches while breached; 096
enrages when its face is seen while breached, then contact-kills its target.

**Wanted.** A SWEP for each SCP so it has a weapon in the loadout sense, and for 096 a bag interaction:
with a docile (calm) 096, another player can put a bag over its head; success is decided by a roll; a
bagged 096 cannot be enraged by someone seeing its face.

**What it needs.**

- SWEPs under `lua/weapons/`, server-authoritative damage and cooldowns; class names added to the role
  `loadout` (or through a future `SCPF.Weapons` adapter, which is deferred).
- Bag as server state on the 096 player, with a replicated visual for the model; the interaction is a
  request that re-checks "docile" on the server; the roll chance is a config value, the result is
  visible, and every attempt is audited.
- Decide how a bag comes off (voluntary, on death, on a timer, or staff only) and whether a failed roll
  angers 096.
- Being bagged must not make 096 harmless: it blocks the sight trigger while worn; an existing rage and
  its contact kill still apply.

**Open questions.** Who may bag (anyone, research, MTF, whitelisted)? Is the roll the chat `/roll` or a
dedicated interaction roll? Does the bag drop on death?

## 2. `!code` chat command (site alert codes)

**Reference:** none; direct request.

**Today.** `scpf_alert <green|yellow|red|black> [reason]` is a console/staff command registered at
`staff/sv_staff.lua:231` and gated by `scpf.staff.facility`; the alert itself is validated and audited
inside `Facility.SetAlert` (`facility/sv_facility.lua`). Chat resolves `/` prefixes (`/me`, `/lo`,
`/ooc`, `/d`, `/r`, `/a`; `chat/sh_chat.lua:92-132`). An unrecognised `/` line is handed back to the
engine's default chat (other addons may answer it), and `!` is not a prefix at all — a `!code` line is
plain text to the router and is spoken as IC unless it is intercepted before that path.

**Wanted.** `!code <green|yellow|red|black> [reason]` in chat, only when the rank is high enough.

**What it needs.** A `!` command path in the chat layer (or a `!code` alias that forwards to the same
handler), a permission/rank gate, the same `Facility.SetAlert` call, a reply with the result, and an
audit row for both success and denial. Rank maps to the existing permission model: GMod superadmin has
`*`, admin is auto-granted every registered `scpf.staff.*` permission flagged `adminByDefault`, and role
permissions plus stored grants add to that (`core/sh_permissions.lua:81`,
`permissions/sv_permissions.lua:78-80`). A raw numeric role rank is not used for permissions today.

**Ambiguity.** If "codes" means door/keypad/nuke codes rather than the site alert, that belongs to the
keycard/keypad system in §11; none of it exists yet.

## 3. Job creator

**References:** Nexus Job Creator, DConfig 2.

**What the references do.** In-game job editors: create and edit jobs with name, colour, model(s),
bodygroups, health/armour, weapons, limit, salary, description and category, applied without a restart,
persisted, with validation and staff controls. DConfig also edits categories and entities and can
export the result as Lua.

**Today.** Roles are static Lua tables registered at load (`roles/sh_roles.lua`), shared with the client
through the manifest, validated by `Roles.ValidateDefinition`, and mirrored to DarkRP jobs by the
adapter. The only job admin action is `scpf_role <player> <roleId>` force (`roles/sv_roles.lua:430`).
There is no creation, edit, delete, persistence or UI.

**Wanted.** An in-game job editor: create/edit/duplicate/disable a job, applied to the running server,
persisted, and visible to clients in the F4/selection menu without a restart.

**What it needs.**

- A persisted store (a table or a JSON file under `data/scpf/`) holding only validated fields; static
  roles stay as defaults and are registered first.
- Every stored job goes through the same `Roles.Register` and `ValidateDefinition`, so limits,
  permissions, department and loadout rules cannot be bypassed by the editor.
- A new s2c message for runtime job definitions: role definitions are currently shared files, so
  created jobs need their own sync path to reach the client menus.
- A permission (`scpf.staff.jobs`), audit rows, model and weapon class allowlists, delete/migrate
  handling, and DarkRP adapter registration for created jobs.
- No custom Lua checks in stored jobs; a JSON table cannot execute code, and we should not add an
  eval path.

**Open question.** Staff-only editor, or player-purchasable custom jobs like Nexus? For a semi-serious
server, staff-only is the safer default.

## 4. Advanced character creator

**Reference:** Advanced Character Creator.

**What the reference does.** Character creation with faction/subcategory, model selection, bodygroups,
size, name randomisation, per-character saved values (money, job, age, size, health, armour, position,
weapons), a preview, and editing later.

**Today.** Creating a character is a name (2-32 characters by default, `scpf.character.name_min` and
`scpf.character.name_max`) in an empty slot (`menu/cl_menu.lua`), with the rest coming from the role.
Character data already persists job, xp, currency, flags and a bounded inventory list
(`character/sh_character.lua`), but there are no appearance fields, and the creation screen has no
preview.

**Wanted.** Creation and later editing of model, skin/bodygroups, a bounded height, and an RP
description, with a live preview; saved per character.

**What it needs.** Allowlisted model/bodygroup values, new validated fields in the character data with a
`DataVersion` bump and migration for existing rows, server-side application on spawn/load, preview
panels in the menu, and size limits that cannot shrink or grow a hitbox unfairly. Name validation stays.

**Open question.** Does height belong at all? It changes the hitbox and the camera; if it stays, cap it
tightly.

## 5. Character selection overlay

**Reference:** Civil Networks (the owner's reference; its flow still needs the research noted below).

**Today.** The first character list auto-opens a fullscreen dimmed-world overlay before spawning, with
up to `scpf.character.max_slots` (default 3) character cards carrying a model preview, name, role and
last-played. Later F4 visits use the normal windowed terminal. There is no background artwork or model
animation.

**Wanted.** Implemented as the dimmed overlay with creation, Play and Delete reachable from each card;
the remaining research item is only whether a future flow should add artwork or a different card order.

**Research requested.** The owner asked us to look into how Civil Networks' selection flow works (screen
order, what each card shows, what a new player sees first) before we decide our own. That research has
not been done yet; the paragraph above is the direction, not the reference's spec.

**What it needs.** A Derma overlay frame and `PlayerModel` preview panels, reusing the existing
`scpf.char.select`, `scpf.char.create` and `scpf.char.delete` messages — no new authority. Keep the
auto-open and the "create or select a character first" path so a new player still lands on creation.
This should be the same panel system as the F4 menu's character page, not a second menu.

## 6. HUD and chat

**References:** Trabaho HUD, vg-chat.

**Today.** `hud/client` draws an identity card, alert banner and a local radio feed from NW vars and the
`SCPF.Alert` global string, with no polling (`hud/cl_hud.lua`). Chat supports IC proximity, `/me`, local
OOC, OOC, department, radio and staff channels with sanitising, length limits and per-channel cooldowns
(`chat/sh_chat.lua`, `chat/sv_chat.lua`); there is no custom chat skin.

**Wanted.** A modern HUD (health/armour, job and department, alert state, radio/voice indicators) and a
chat box with channel tags and a cleaner layout, keeping the existing channels and rules.

**What it needs.** Client-only skin work on top of existing server state: read engine health/armour,
keep drawing from cached NW values, add config colours and font fallbacks. No new authority and no
per-frame network traffic. A voice indicator must read the gamemode's voice state, not invent one.

## 7. Admin suite

**References:** Billy's Logs, Nexus Admin (players/bans/permissions/limits), Nexus Admin Replay,
eReports (reports, sits, NLR). The team link is the Billy's addons page; treat it as a reference for the
logging/sit suite.

**Today.** `staff/audit` keeps a 200-entry in-memory ring and a persisted audit row per action;
`scpf_audit [count]` prints recent entries. Staff commands cover grant/revoke, alert, breach/recontain,
revive, status and help. Permissions come from GMod groups (superadmin `*`, admin every registered
`scpf.staff.*` permission flagged `adminByDefault`), role permissions and stored grants. There is no
ban, warn, mute, jail, freeze, report, sit, replay or log UI.

**Wanted, in slices.**

1. **Player management** — kick, ban (timed and permanent, including offline SteamID64), warn, mute/gag,
   freeze, jail, slay, strip; enforcement on join; every action audited.
2. **Logs UI** — a searchable log with filters (player, action, time), plus damage/PvP events if we
   record them; permission-gated, no broadcast.
3. **Reports and sits** — `!report`, a ticket queue, claim, teleport to a sit area, NLR handling after a
   death, close with an outcome; persisted tickets.
4. **Replay** — position/combat/chat timeline recording and playback. The heaviest item; only worth it
   once the server is busy enough to need it.

**What it needs.** New persisted tables for bans, warns and reports; expiry and enforcement in the join
path before character load; a permission per action (ban, warn, reports, replay); audit integration;
and a Derma panel. Bans and logs protect the server, so they come before reports; replay comes last.

**Open question.** Is replay needed at launch, or later?

## 8. Medical

**Reference:** Odin Medicine 2. The owner asked for a semi-serious medical system, not a full surgery
simulator, framed around research: treating test subjects after tests rather than standing up a
separate hospital sim.

**Today.** No medical system exists. The permissions `scpf.medical.treat` and `scpf.medical.revive` are
registered and held by the nurse and doctor roles (`roles/sh_roles.lua:48-49,485,492`). The only related
command is staff `scpf_revive`, which respawns a dead player. Medical is already in the ROADMAP
deferred table, which owns the interface; this section only records the owner's scope.

**Wanted (semi-serious scope).** Injury states (bleeding, maybe a fracture), bandages/medkits that heal,
a downed state with a revive timer, a defibrillator, and a treatment bed or bay. No organ surgery and no
long procedure chains.

**What it needs.** A small server-side state machine (`healthy -> injured -> downed -> dead`), damage
hooks that set states, a healing item source (inventory is deferred; a medkit SWEP or a small item table
is enough for the first slice), permission gates from the medical roles, and integration with character
death/respawn. Decide whether injuries persist across restarts (bleeding probably should not).

**Open questions.** Permadeath? Does "downed" count as a character death for the role? How long is the
revive window?

## 9. F4 job menu

**Reference:** EF4 (job menu replacement with favourites, rules, staff list and in-game config).

**Today.** `menu/client` (`scp_foundation/lua/scpf/menu/cl_menu.lua`) is a 760×520 `DFrame`
("Personnel Terminal") with a `DPropertySheet`: a Roles tab of full-width role buttons with locked rows
disabled and a reason, and a Character tab with three slots by default (`scpf.character.max_slots`) plus
a create row. It auto-opens on the first character list when no character is active; `scpf_menu` and
`scpf_roles` reopen it. Role rows have no job icon or preview. `F4` is not bound here and DarkRP binds it
too.

**Wanted.** A DarkRP-style job menu on `F4`: department list, job cards (name, colour, model, salary,
limit, description, lock reason), a detail pane with one "Become" button, a search field, the current
job/character visible, and character switching inside the same menu. EF4's extras (favourites, rules,
staff list) are optional and would each need their own data source.

**What it needs.** The card menu itself, plus the job-data source handling both static and
creator-made jobs, plus the F4 bind collision check (fall back to the command and a notification rather
than taking DarkRP's key). UI specifics are deliberately not decided in this note.

**Known gaps that affect the cards.** No live per-role counts are sent to clients (`scpf.roles.sync`
carries only `role`/`name`; counts stay server-side), so a "3/6" needs a small read-only summary. Every
built-in role has `salary` 0 until salaries land with the economy consumers. Keep the request-only
contract from `cl_menu.lua:1-20` and the first-run path.

**Open question.** Job cards only, or EF4-style extras (favourites, rules, staff list)?

## 10. Scoreboard

**Reference:** vg-scoreboard.

**Today.** No scoreboard. The default Sandbox scoreboard is whatever the gamemode provides.

**Wanted.** A Tab scoreboard: players grouped by department/job, name, ping, playtime and staff tag,
with server name/rules links; display-only at first, no admin buttons.

**What it needs.** A client Derma panel reading `player.GetAll()`, or a light roster message if it shows
server-side playtime/role; hide SteamID64 from non-staff; no client authority. Admin actions from the
scoreboard would reuse the admin suite's permission-checked commands, not add new ones.

## 11. Keycards and keypads

**References:** [GuthSCP] Keycard (Workshop 3034740776), [SCP] Keycard model pack (Workshop
2939819521), and Billy's Keypads & Keycards. The owner asked for most of the inspiration to come from
Billy's, because it has both the keypads and the keycards.

**What Billy's does (the main reference).** Three methods: FaceID, keycards and PINs, each with
access groups (players/SteamIDs, usergroups, teams/jobs, door groups; keycard level on scanners).
Keycards have a name, any levels, a colour and job spawn, plus a RELOAD inventory and configurable
drop-on-death; cards can also be placed in the map for pickup (hidden, physics, quantity, permanent).
Also scanners, persistence profiles, an admin tool and an Access Logs SWEP, payment keypads, owner
notifications, PIN brute-force protection, keypad health/shield batteries, broken keypads, and support
for a separate official cracker.

**The other two.** GuthSCP: levels 1–5 + Omni, a configurator for map buttons, saved map data,
auto-use of the highest card held, right-click drop. The model pack: five levels, ten skins, models
only — its SWEP is a test and the author says to write your own.

**Today.** Roles carry `access` lists and `Roles.HasAccess`/`scpf.access.all` exist
(`roles/sv_roles.lua:110-121`), but nothing consumes them. `SCPF.Access` is a deferred ROADMAP
interface; there is no keypad/scanner entity, no keycard SWEP or item, and the character inventory is
only bounded strings with no item metadata.

**Options, none chosen.** The apparent minimum for the owner's ask: keycards (levels, colours, job
spawn), scanners and keypads, the access groups above, map persistence, admin tool and access logs.
Optional extras from Billy's: PIN and FaceID, RELOAD inventory and map pickups, card identification and
dynamic textures, keypad background colours, owner notifications, health/batteries/destruction,
payment keypads, Wiremod outputs, per-method permissions and the cracker. Not copied: Billy's models,
code, assets and branding; card models must be ours or CC-BY-SA.

**Verified blockers.** Nothing enforces access yet; there is no item metadata while inventory is
deferred; DarkRP owns its door locks, so a keypad must drive either its own doors or the DarkRP API,
never both. The check must sit behind the ROADMAP `SCPF.Access` interface — no second access module —
and that interface still waits on a live engine test (`PlayerUse`, door locking).

**Open questions.** Keycards first, then PIN, then FaceID? Levels 1–5 + Omni, or named groups? Cards as
SWEPs or inventory items? Keypads on DarkRP doors or our own entities? If `!code` meant keypad codes,
this is the system it belongs to.

## Reference links (as supplied)

- Job creator: <https://www.gmodstore.com/market/view/nexus-job-creator-create-custom-jobs>,
  <https://www.gmodstore.com/market/view/dconfig-2>
- Character creator: <https://www.gmodstore.com/market/view/advanced-character-creator>
- HUD and chat: <https://www.gmodstore.com/market/view/trabaho-premium-hud>,
  <https://www.gmodstore.com/market/view/vg-chat>
- Admin and logs: <https://www.gmodstore.com/market/view/billys-logs>,
  <https://www.gmodstore.com/teams/BoJBdeiQQyeknN6FvuBqMg>,
  <https://www.gmodstore.com/market/view/nexus-admin-mod-manage-players-bans-permissions-limits>,
  <https://www.gmodstore.com/market/view/gmod-admin-replay-let-admins-rewind-time-and-inspect-gameplay-history>,
  <https://www.gmodstore.com/market/view/ereports-eazy-reports-sit-system-with-nlr>
- Medical: <https://www.gmodstore.com/market/view/odin-medicine-2>
- F4 menu: <https://www.gmodstore.com/market/view/ef4-easy-f4-menu>
- Scoreboard: <https://www.gmodstore.com/market/view/vg-scoreboard>
- Keycards and keypads: <https://steamcommunity.com/sharedfiles/filedetails/?id=3034740776>,
  <https://steamcommunity.com/sharedfiles/filedetails/?id=2939819521>,
  <https://www.gmodstore.com/market/view/billys-keypads>
