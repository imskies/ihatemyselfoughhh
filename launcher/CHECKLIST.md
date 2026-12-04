# SCPF test checklist (no Python)

Portable companion to `launcher/scpf_launcher.py`. Nothing here needs Python; the addon itself never does.

## Launch without Python

**Windows:** copy or link `scp_foundation` into `garrysmod/addons/` on the server **and** every client (a listen-server host is both). Start Garry's Mod, open the console and run:

```text
map gm_construct
```

Or double-click `Launch-SCPF-Test-NoPython.bat`. When it can find the Steam install, it reads all Steam libraries (including a secondary library such as `E:\steamlibrary`), prints its plan before changing anything, mounts the addon after you confirm, starts the map and opens this checklist. For a no-change preview run `Launch-SCPF-Test-NoPython.bat --dry-run`; if Steam is portable with no registry entry, or detection fails, drag the game folder or library root onto the batch. The batch must sit beside `scp_foundation`; if the addon is elsewhere, add `--source "C:\path\to\scp_foundation"` (the folder with `addon.json` and `lua/scpf/manifest.lua`). If `scp_foundation` is already in `garrysmod/addons` (any folder name), the batch detects it and launches without a source.

**Linux/macOS:** copy or link `scp_foundation` into `garrysmod/addons/` on the server **and** every client, launch Garry's Mod, then run `map gm_construct` in the console. Or:

```bash
./launch-no-python.sh "$HOME/.local/share/Steam/steamapps/common/GarrysMod"
./launch-no-python.sh --install-only   # mount + print the command, do not start
```

It detects an addon already in `garrysmod/addons` (any folder name) and skips the mount.

The addon needs no Python at runtime. The Python launcher only adds automatic checks, interactive scoring and a Markdown report.

## How to use this list

Mark each box after you try it. The four automatic checks (A1-A4) are listed with the manual equivalent. Enter commands in the **server console** unless a step says player console.

**Two clients:** D1-D5 need two machines (or a VM) signed into different Steam accounts. Two GMod instances on one machine share a SteamID64, so SCPF sees one player. With one machine/account, skip D1-D5 and use D6 for the solo population gate.

If you want a recorded report, run the Python launcher's `checklist`; it writes `launcher/test-runs/test-run-*.md`.

## A. Boot and load

- [ ] **A1 — Addon source is complete**
  - Check: `scp_foundation/addon.json` and `scp_foundation/lua/scpf/manifest.lua` exist (43 Lua files in this repository).

- [ ] **A2 — Garry's Mod install found**
  - Check: the Garry's Mod folder you use contains `garrysmod/`.

- [ ] **A3 — Addon mounted in garrysmod/addons**
  - Check: `garrysmod/addons/scpf_foundation` exists and contains `addon.json`.

- [ ] **A4 — Offline specs pass (optional)**
  - Optional: with Lua installed, run `bash tests/run.sh`; skip this item if Lua tooling is unavailable.

- [ ] **A5 — Both realms report zero failures**
  - Do: Start the server, then read the server console and the client console after joining.
  - Expected: [SCPF][boot] server 1.1.0: 41 loaded, 0 failed, 0 skipped, 8 other-realm; a client line with 25 loaded, 0 failed, 24 other-realm. Neither line says 'running DEGRADED'.

- [ ] **A6 — scpf_status is clean**
  - Do: Server console: scpf_status
  - Expected: Every module is loaded; no failed or skipped entries. scpf_storage (E1) covers the persistence line separately.

## B. Character and role

- [ ] **B1 — Character menu opens first**
  - Do: Join as a player with no character yet.
  - Expected: The terminal opens by itself on the Character tab, with Roles second.

- [ ] **B2 — Create a character and press Play**
  - Do: Create a character in slot 1 (for example A. Reyes), then click Play.
  - Expected: The menu closes, the server logs no error, and the character notice says to use scpf_menu to reopen the terminal.

- [ ] **B3 — Select a role after Play**
  - Do: Console: scpf_menu. Open Roles and pick D-Class.
  - Expected: Team and model change, health matches the role, the HUD shows name and role, and the Character tab highlights the played character.

- [ ] **B4 — Role guard blocks a characterless player**
  - Do: Use a second account with no character: open the menu and try a role.
  - Expected: Every role button is disabled with 'Create or select a character first', and no role is applied.

- [ ] **B5 — Disconnect and reconnect**
  - Do: Disconnect, reconnect, then open the menu. Select the character again. To test autoload instead: scpf_config_set scpf.character.autoload_slot 1, scpf_config_save, restart, then reconnect. Restore the slot to 0 and save afterwards.
  - Expected: The character is still listed after reconnect. Selecting it restores the role; with autoload_slot 1 it loads without a click. scpf_storage must say sqlite, otherwise this only proves the in-memory session.

## C. Chat and facility

- [ ] **C1 — Chat channels route**
  - Do: Type /ooc hello, /ic hello, /me waves and /d hello in chat.
  - Expected: Each line is labelled and coloured; OOC reaches the whole server; IC and /me stop at the configured radius; department chat stays in the department.

- [ ] **C2 — Alert command changes the HUD**
  - Do: Server console: scpf_alert yellow "launcher drill"
  - Expected: The HUD banner turns yellow with the reason; scpf_audit 5 shows the console action.

- [ ] **C3 — Non-staff command is refused**
  - Do: As a non-admin player, type scpf_alert red in console.
  - Expected: The command is refused, nothing changes, and no audit row is written.

## D. Containment loop

- [ ] **D1 — Grant both SCP-loop roles**
  - Do: 1. Start the listen server.
    2. On a second machine/VM signed into a different Steam account, copy this repo, install the addon, start GMod and run in its console: connect <server LAN IP>:27015
    3. Both clients create/select a character; a spectator does not count.
    4. Server console:
      scpf_grant <scp player> scpf.roles.scp173 0
      scpf_grant <mtf player> scpf.roles.mtf_unit 0
  - Expected: Both clients are non-spectators with active characters. Both grants are accepted, appear in scpf_audit, and unlock the role on each player's Roles tab.

- [ ] **D2 — SCP-173 is playable**
  - Do: SCP client: pick SCP-173 on the Roles tab.
  - Expected: Role, team and model change; the SCP HUD is shown; the player moves at normal speed while unobserved.

- [ ] **D3 — Escape starts a breach**
  - Do: Server console: scpf_config_set scpf.containment.breach_cooldown 0. SCP client: scpf_scp_escape testing, then run it once more.
  - Expected: With two players the first breach is accepted (alert changes, audit row). The second is refused as 'already breached' -- it must not create a second breach. D5 tests the cooldown explicitly; D6 restores 120.

- [ ] **D4 — Observation freezes 173**
  - Do: The other client looks directly at 173, then looks away; finally stand close while nobody is looking.
  - Expected: 173 cannot move while clearly in view, moves fast when unobserved, and kills a player it reaches while breached.

- [ ] **D5 — MTF recontains 173**
  - Do: 1. MTF client: pick MTF Unit, then console: scpf_mtf_recontain 173 testing. 2. Server console: scpf_config_set scpf.containment.breach_cooldown 0. 3. SCP client: scpf_scp_escape (accepted). 4. MTF client: recontain 173 again. 5. Server console: scpf_config_set scpf.containment.breach_cooldown 1800. 6. SCP client: scpf_scp_escape immediately.
  - Expected: 173 returns to containment each time and the audit shows the MTF actor. The second breach is accepted because the cooldown is 0. The final escape is refused by the 1800s cooldown just set, deterministically -- it does not depend on how long D4 took. D6 sets it to 0 for the solo gate and restores 120.

- [ ] **D6 — Solo mode and the population gate**
  - Do: 1. If 173 is still breached, recontain it (server console: scpf_scp_recontain 173).
    2. scpf_config_set scpf.containment.breach_cooldown 0, then scpf_config_set scpf.containment.min_players 0, then scpf_scp_escape solo.
    3. Recontain 173 again (scpf_scp_recontain 173), then scpf_config_set scpf.containment.min_players 2, scpf_config_set scpf.containment.breach_cooldown 120, and scpf_config_save.
    4. scpf_scp_escape solo once more.
  - Expected: With the gate at 0 the breach succeeds solo. After recontaining and restoring 2, the escape is refused by the population gate (not 'already breached'). Bots never count as players or observers.

## E. Persistence, config and economy

- [ ] **E1 — Storage is healthy**
  - Do: Server console: scpf_storage
  - Expected: Driver sqlite, status ok, no DEGRADED line.

- [ ] **E2 — Economy credits once and audits**
  - Do: Server console:
      lua_run print(SCPF.Economy.Get(Entity(1)))
      lua_run SCPF.Economy.Apply(Entity(1), 100, "launcher test")
      lua_run print(SCPF.Economy.Get(Entity(1)))
      lua_run SCPF.Economy.Apply(Entity(1), -999999, "overdraft")
      lua_run print(SCPF.Economy.Get(Entity(1)))
      scpf_audit 4
  - Expected: The balance rises by exactly 100 and one economy.credit row is written. An overdraft changes neither the balance nor the audit.

- [ ] **E3 — Config set, reload and persist**
  - Do: scpf_config_set scpf.chat.ic_radius 300; scpf_config_get scpf.chat.ic_radius; scpf_config_save; scpf_config_reload
  - Expected: The value reads 300 after save and reload, and data/scpf/config.json contains it. A later restart also reads it; restarting is optional for this run.

- [ ] **E4 — Invalid config is refused, not fatal**
  - Do: scpf_config_set scpf.nope 1
  - Expected: An unknown-config-id message appears; the server keeps running and nothing is written.

## F. Wrap-up

- [ ] **F1 — No Lua errors or degraded state**
  - Do: Scroll the server and client consoles from the start of the run.
  - Expected: No 'Lua Error', no failed module and no DEGRADED line. Expected warnings (for example the memory fallback) are fine if you chose them.

- [ ] **F2 — Audit trail is complete**
  - Do: scpf_audit 20
  - Expected: Grants, breach, recontain, alert and economy each appear once with the right actor; no duplicate rows.

- [ ] **F3 — UI renders correctly**
  - Do: Look at the menu, HUD, chat and alert banner at your normal resolution.
  - Expected: No missing fonts or materials, no overlapping panels, no clipped text; the menu is fully usable with the mouse.

## Recording results without Python

Copy this file to a new name and tick the boxes in any text editor. If you want the structured report, use the Python launcher when it is available; the no-Python route deliberately does not parse the game console.

Known limits: no live Garry's Mod run was possible in the authoring environment. VGUI/rendering, real network serialisation, traces and a live SQLite library are code-verified only; a no-Python launch does not change that.
