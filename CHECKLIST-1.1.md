# SCPF 1.1.0 — in-game test checklist

Everything below has code and offline coverage, but **none of it has been run in Garry's Mod on this
machine** (no engine, wine or GPU here). This is the playtest pass. Run it on a listen server first,
then with a second client for the multiplayer items.

Boot line to expect in the server console (client joins later):

```
[SCPF][boot] server 1.1.0: 41 loaded, 0 failed, 0 skipped, 8 other-realm
```

and on the client:

```
[SCPF][boot] client 1.1.0: 25 loaded, 0 failed, 0 skipped, 24 other-realm
```

`scpf_status` must list every module as loaded. If either line says `failed` or `DEGRADED`, stop and
send me that line plus the failing module ids.

---

## 1. Fresh join and character creator

- [ ] Join with no character. The **fullscreen character-selection overlay** opens by itself: the
      world is dimmed behind a centered personnel terminal showing **CHARACTER SELECTION**. If it does
      not, run `scpf_characters` or press **F4**. The **CLOSE** button dismisses it without choosing.
- [ ] Press **CREATE CHARACTER** in slot 1.
- [ ] Enter a name such as `A. Reyes`.
- [ ] Pick a model from the **Model** list (e.g. `Citizen male 01`); the preview changes.
- [ ] Move the **Skin** slider, set a **Bodygroups** value such as `0:1` and move **Height** to
      `1.05`; save with **Create**.
- [ ] Expected: chat says `Creating character...`, the slot card shows the name, role `Class-D
      Personnel`, a model preview, your description, and `Last played: ...`.
- [ ] Click **PLAY** on that card. Expected: the terminal closes, you spawn, and the HUD shows your
      name, `Class-D Personnel` and `Security`/`D-Class` department.
- [ ] Reopen F4, **Characters**, **APPEARANCE** on the active card. Change the model, bodygroups,
      height and description, save. Expected: `Appearance saved.`, your world model changes
      immediately, and the change survives a respawn (kill yourself or change job).
- [ ] Create a second character in slot 2 with a different model. Click **PLAY**; expected: it loads
      and the first character is no longer marked ACTIVE.

Failure signs: the menu stays empty, `Create` does nothing, the model list is blank, or
`Appearance could not be saved`.

## 2. F4 job menu and taking a job

- [ ] Open **F4 → JOBS**. Expected: a search box, department headings and **cards** (two per row) with
      a colour stripe, job name, department/rank and a short briefing.
- [ ] Click a card. Expected: the right-hand pane shows the model preview, description, access,
      salary and limit; the job you are currently on says **CURRENT JOB** instead of **TAKE JOB**.
- [ ] Click **TAKE JOB** on `Researcher`. Expected: `Requesting Researcher...`, you respawn on the job,
      the HUD updates, and the job's keycard/medkit/weapon is in your inventory (see §7).
- [ ] Try a whitelisted job such as `MTF Unit` as a non-staff player. Expected: the card says
      `LOCKED` and the reason names the whitelist grant.
- [ ] Search `doc`. Expected: only matching jobs remain; clear the search and press Enter to restore
      the list.
- [ ] Reopen F4. Expected: the job you are on is still selectable and the detail pane follows your
      selection.

## 3. Job creator (staff)

- [ ] As an admin, open **F4 → JOB CREATOR** (the nav item only appears with `scpf.staff.jobs`).
- [ ] Press **NEW CUSTOM JOB**. Fill: name `Containment Analyst`, department `Research`, rank `2`,
      model `models/player/mossman.mdl`, health `100`, limit `2`, description `Watches the watchers.`,
      loadout `weapon_pistol`, permissions `scpf.research.test`, access `research_wing`.
- [ ] Save. Expected: `Job saved.`, the terminal rebuilds, and a card with a `CUSTOM` badge appears
      under Research.
- [ ] Click the card → **TAKE JOB** as a character. Expected: it applies like any built-in job.
- [ ] Edit it: change the name, save, and confirm the card/name updates and the team colour follows
      the RGB fields.
- [ ] Select the custom job and press **DUPLICATE JOB**. Expected: a second `... Copy` card appears and
      can be taken independently.
- [ ] Press **DISABLE JOB** on the copy. Expected: its badge says `DISABLED`, **TAKE JOB** is locked,
      and an existing holder can still finish their current life; press **ENABLE JOB** to restore it.
- [ ] Delete it with **DELETE → CONFIRM?**. Expected: `Job deleted.`, the card disappears, and anyone
      on it is moved to `Class-D Personnel`.
- [ ] Try a permission of `*` or `scpf.staff.ban`. Expected: refused with a message; the job is not
      created.
- [ ] Try a model outside the stock allowlist (e.g. `models/props/cs_office/chair.mdl`) and a weapon
      class that is not installed. Expected: both are refused with a clear message.
- [ ] Restart the map/server and reopen F4. Expected: the custom job is still there (it persists in
      `data/scpf/jobs.json`). If chat says `saved for this session only`, the server could not write
      `data/scpf/`; treat that as a storage-permission failure, not a successful persistent save.

## 4. Scoreboard and chat

- [ ] Hold **Tab**. Expected: a custom dark scoreboard with the server name, a rules/report hint,
      and name, role, department, ping and playtime for every connected player; release Tab and it
      closes.
- [ ] Type `!report a player is blocking the door` in chat. Expected: the line is **not** spoken IC;
      you get `Report #N sent to staff`.
- [ ] Type `!code red test drill`. Expected: the alert changes to RED for everyone with an audit row
      and a chat notice.
- [ ] Type `!code purple`. Expected: usage message, no alert change.
- [ ] As a non-staff player, `!code red` must be refused. As staff, it must work.
- [ ] Say `hello` normally. Expected: it still goes through IC chat; `!` commands never leak into IC.

## 5. Admin suite

- [ ] As an admin, run `scpf_admin` (or F4 → **ADMIN PANEL**). Expected: tabs **Players**,
      **Reports**, **Logs**.
- [ ] Players tab: use **Warn**, **Freeze**, **Jail**, **Slay**, **Mute** and **Strip** on a second
      player. Each should apply on the server and appear in Logs. A muted player cannot use IC/OOC/
      department chat or voice; `scpf_unmute <player>` clears it.
- [ ] Logs tab: type part of an action in the filter field. Expected: only matching log rows remain;
      clear it to restore the full tail.
- [ ] Reports tab: claim and close the report from §4. Expected: status changes; the reporting player
      is not required to be online for the stored report to remain.
- [ ] Run `scpf_ban <player> 10 test`; expected: the player is kicked and cannot rejoin for 10
      minutes. `scpf_unban <steamid64>` clears it.
- [ ] Replay tab: pick a player and press **Load replay**. Expected: a top-down trail of the last
      minute, a frame slider and event markers (hurt/died/role/chat). **Play / pause** animates the
      trail; clicking an event jumps to that moment.
- [ ] Run `scpf_sit <player>`; expected: you are teleported to the player, like `scpf_goto`.
      Run `scpf_nlr <player>` after a death; expected: the remaining 120-second window or a clear
      `outside the NLR window` message. This is an advisory timer, not an area lock.
- [ ] Run `scpf_audit 20`; expected: a readable audit tail including the actions above.
- [ ] Confirm a non-admin cannot open the panel or run the commands.

## 6. SCP-173 and SCP-096 SWEPs, 096 bag

Use a listen server where you are superadmin, or grant yourself the role:

- [ ] `scpf_role <your name> scp173`; accept the respawn. Expected: `weapon_scpf_173` is in your
      inventory. Left-click a non-SCP player within range; expected: damage, cooldown, no damage to
      other SCPs.
- [ ] `scpf_role <your name> scp096`; expected: `weapon_scpf_096` is in your inventory. Left-click a
      player; expected: melee damage with the configured cooldown.
- [ ] Bagging: give yourself `weapon_scpf_096_bag` (or take an MTF job), face a **calm** SCP-096 and
      left-click. Expected: either the bag succeeds (the 096's screen goes black with `RESTRAINT
      BAG`, sight no longer enrages them, the bag expires after `scpf.scp096.bag_seconds`) or the roll
      fails with a thrash message. Try several times; chance is `scpf.scp096.bag_chance` (0.35).
- [ ] While enraged, the bag must be refused with `SCP-096 is enraged. Get away.`
- [ ] On a second client, look at a bagged SCP-096. Expected: a dark bag marker is drawn over the
      head; the victim sees the full-screen blackout. When the bag expires, both go away.
- [ ] Config: `scpf_config_set scpf.scp096.bag_chance 1` then retry; expected: every attempt succeeds.
      Set it back to `0.35`.

## 7. Keycards and keypads

- [ ] Take a job with a card, e.g. `Security Guard` (Level 2) or `Researcher` (Level 2). Expected: the
      keycard SWEP is in your inventory (it is inert; it is a carried credential).
- [ ] As staff, spawn **SCPF Keypad** from the Entities tab and place it beside a door.
- [ ] Spawn **SCPF Keycard Scanner** nearby and press E with a card: expected `Scanner: Level N keycard detected.`; with no card it says no card was found. The scanner grants no access.
- [ ] Look at the keypad, run `scpf_keypad_config`. Set level `3`, group empty, PIN `1234`; save.
      Expected: the world label shows `LVL 3`.
- [ ] As a Level 2 card holder, press E. Expected: `Access denied: requires LVL 3` and a PIN prompt;
      entering `1234` opens the linked door.
- [ ] As a Level 3+ holder, press E. Expected: `Access granted.` without the PIN.
- [ ] Enter a wrong PIN three times. Expected: a short lockout; the correct PIN is refused until it
      expires.
- [ ] A role with the keypad's access group opens it even without a card; a role without the group and
      without a high enough card does not.
- [ ] Confirm the PIN is never visible in a client console/NW var dump.
- [ ] Restart the map/server and walk back to the keypad. Expected: its level, group and PIN are
      restored from `data/scpf/keypads.json`; the keypad must spawn at the same position. A keypad
      that was moved and saved is treated as a new, unconfigured keypad on purpose.
- [ ] Clear it with level `0`, group empty and PIN empty; save, restart, then try the old `1234`.
      Expected: the pad is `OPEN`, asks for no PIN, and the old PIN does nothing. If the notice says
      the write failed, report it: a read-only `data/scpf` directory cannot guarantee persistence.
- [ ] Delete the keypad, restart the map, and return to the same coordinates. Expected: it is not
      recreated and its old record does not resurrect.
- [ ] Move a configured keypad and restart immediately without opening its config. Expected: its
      old position does not recreate it with the old PIN; the moved pad carries its config to the new
      position (or stays unconfigured if the move was not a saveable map edit).
- [ ] Change to another map, place a keypad at the same coordinates, and press E. Expected: the old
      map's level/group/PIN are not applied. Return to the original map; its correct config may load.

## 8. Medical

- [ ] Take `Doctor`. Expected: `weapon_scpf_medkit` and `weapon_scpf_defib` are in your inventory
      (`Nurse` gets the medkit only).
- [ ] Hurt a player until they are **downed** (below `scpf.medical.down_threshold`, default 20). They
      should be frozen, with a bleed-out timer (`scpf.medical.bleedout_seconds`, default 120).
- [ ] As the medic, aim at the downed player and **right-click** with the medkit. Expected: revive to
      injured, `You were revived`, cooldown enforced.
- [ ] Aim at an injured standing player and **left-click**. Expected: treatment to healthy.
- [ ] Aim at the downed player with the **defibrillator** and left-click. Expected: the same revive
      path, with its own cooldown; it must be refused for a healthy or dead player.
- [ ] As staff, spawn **SCPF Treatment Bed** from the Entities tab in the medical bay. Injure a medic,
      have them press E on the bed. Expected: `Treated at the medical bay.`; a player without
      `scpf.medical.treat` is refused.
- [ ] Let a downed player bleed out. Expected: death, and the revive no longer works.
- [ ] Try treating a healthy or dead player. Expected: a clear refusal, not a silent no-op.
- [ ] `scpf_medical <player>` prints their state; `scpf_medical <player> down` and `treat` work for
      staff.

## 9. HUD, scoreboard and chat skin

- [ ] HUD identity card: name, role, department (config `scpf.hud.show_department`), HP and AP bars
      (`scpf.hud.show_health`). Take damage and confirm the bars move.
- [ ] Chat: timestamps, channel tags (`[IC]`, `[OOC]`, `[DEPT]`, `[RADIO]`, `[STAFF]`), and a readable
      radio feed in the HUD.
- [ ] While bagged as SCP-096, the screen is black except the restraint message; removing/expiring the
      bag restores the view.

## 10. Persistence and shutdown

- [ ] Create a character, take a role, disconnect, reconnect. Expected: the character list is intact,
      the active character reloads if autoload is configured, otherwise it waits for selection.
- [ ] Change a character's appearance, disconnect, reconnect. Expected: the model, bodygroups,
      height and description persist.
- [ ] Create a custom job, restart the map. Expected: the job is still registered and its team works.
- [ ] Run `scpf_status`; expected: all modules loaded, no failed/skipped, persistence reports its
      driver.

## 11. Optional offline checks (no Garry's Mod)

```bash
# Lua 5.1 must be on PATH
LUA=lua LUAC=luac bash tests/run.sh
python3 -m unittest discover -s launcher/tests
python3 -m unittest discover -s tools/tests
```

Expected: **22 specs passed, 0 failed**; the two Python suites pass. These prove syntax, manifest
resolution, pure logic and cross-module requests, not rendering or engine physics.

---

### Known limits (not bugs to report)

- The F4 menu, Derma panels, SWEPs, entities, keypads and the bag overlay are **not runtime-verified**
  here; this checklist is the verification.
- The first-run character screen is a fullscreen dimmed-world overlay; later F4 visits are a normal
  window. The overlay is Derma-only and has no model animation or background artwork.
- The job creator has create/edit/duplicate/disable/delete; the admin suite has mute/gag/strip,
  filterable logs and an advisory NLR timer, but not a full NLR area lock.
- The admin NLR helper is an advisory 120-second timer plus `scpf_sit`; it does not block the player
  from returning to the death area.
- Bodygroups use the raw `group:value` pairs; the UI does not enumerate a model's bodygroup names.
- On a DarkRP backend, built-in jobs are mirrored at boot; a custom job created at runtime is a native
  team until the adapter is rerun (the job itself is still registered and playable in the framework).
- Role loadouts use stock HL2 models and placeholder crowbar view/world models; replace them with
  content you are licensed to ship.
- Keycard/keypad door linking uses the nearest door within 200 units, or `ent.SCPFLinkedDoor` set by a
  map script. Test your actual map doors.
- Client HUD config overrides do not yet have a transport; the shared defaults are what clients draw.
  This is a known gap, not part of 1.1.
