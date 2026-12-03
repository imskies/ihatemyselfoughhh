# Testing the framework locally

`launcher/scpf_launcher.py` finds your Garry's Mod install, mounts the addon into
`garrysmod/addons`, starts a local test server, and walks you through a 27-point checklist. It
records every answer in a Markdown report you can attach to a bug report.

It never edits the addon or the game, and it never deletes a folder it did not create.

> **No Python?** Copy `scp_foundation/` into `garrysmod/addons/` on the server **and every client**,
> start Garry's Mod and run `map gm_construct` in the console. The plain checklist is
> [`launcher/CHECKLIST.md`](../launcher/CHECKLIST.md). This whole tool is optional.

## Quick start

**Windows:** double-click `Launch-SCPF-Test.bat`, choose `5` (one-click run).

**Linux:** `./launch-scpf-test.sh run`

**Any OS with Python 3.8+:**

```bash
python3 launcher/scpf_launcher.py run
```

`run` installs the addon, starts a listen server on `gm_construct`, waits until Garry's Mod closes,
then runs the checklist. It prints the checklist size first; to read the steps before playing, run
`checklist --print` in another terminal. If GMod is already open, close it first: the existing
instance may take focus, the new process can exit immediately, and the checklist would start while
you are still in game.

Prefer to drive each step yourself?

```bash
python3 launcher/scpf_launcher.py doctor      # what was found, and what would run
python3 launcher/scpf_launcher.py install     # link/copy the addon only
python3 launcher/scpf_launcher.py launch      # start a local listen server
python3 launcher/scpf_launcher.py checklist   # just the checklist + report
python3 launcher/scpf_launcher.py second-client --connect <server-LAN-IP>:27015  # second machine
python3 launcher/scpf_launcher.py --help
```

## Without Python

Nothing about the addon needs Python, and you do not need the Python launcher to play-test it.

**Windows, one click:** double-click `Launch-SCPF-Test-NoPython.bat`. When it can find a Steam
install (registry or the usual paths), it reads every library registered in `libraryfolders.vdf` — so
a normal Steam-on-C setup with the game in `E:\steamlibrary` is detected. It mounts the addon
(junction, or a copy if junctions are refused), starts `gm_construct` and opens
`launcher/CHECKLIST.md` in Notepad. Before it changes anything it prints the plan and asks; press
`Y` to apply. If Steam is portable with no registry entry, or detection ever fails, drag the game
folder, the `steamapps` folder or the library root (`E:\steamlibrary`) onto the `.bat`.

Preview without changing anything:

```bat
Launch-SCPF-Test-NoPython.bat --dry-run
Launch-SCPF-Test-NoPython.bat "E:\steamlibrary" --dry-run
```

The batch must sit beside the `scp_foundation` folder (the folder containing `addon.json` and
`lua/scpf/manifest.lua`) — unless the addon is already in `garrysmod/addons/`, where the batch
detects it (any folder name) and launches without a source. If you only saved the `.bat` into
Downloads, download the whole repository or point at the addon:

```bat
Launch-SCPF-Test-NoPython.bat --source "C:\path\to\scp_foundation" --dry-run
```



**Linux/macOS:**

```bash
./launch-no-python.sh "$HOME/.local/share/Steam/steamapps/common/GarrysMod"
./launch-no-python.sh --install-only    # mount and print the command, do not start
```

It detects an addon already mounted in `garrysmod/addons` (any folder name) and skips the install
step, so the same command works for a copy you made by hand.

**Manual:** copy or symlink `scp_foundation/` into `garrysmod/addons/` on the server **and every
client** (a listen host is both), start Garry's Mod, open the console and run `map gm_construct`.

The no-Python wrappers start a listen server only. For a dedicated server, copy the addon into the
server's `garrysmod/addons/` and start it with `+map gm_construct`; the client needs its own copy too.

**Checklist:** [`launcher/CHECKLIST.md`](../launcher/CHECKLIST.md) has the same 27 checks in plain
Markdown. Tick the boxes in any text editor. The no-Python route does not score answers or write a
report; use the Python `checklist` command when you want a recorded run.

The existing `Launch-SCPF-Test.bat` falls back to the no-Python launcher automatically when Python
is not installed, so a double-click still works.

## Finding Garry's Mod

The Python launcher and the Windows batch read the Steam `libraryfolders.vdf` (all libraries, not
just the default one), the Windows registry, and the usual Windows install paths; the shell
launcher checks the standard Linux/macOS Steam roots. Override detection with `--gmod` or a
dragged folder when it fails:

```bash
# Windows
python launcher\scpf_launcher.py doctor --gmod "C:\Program Files (x86)\Steam\steamapps\common\GarrysMod"

# Linux
python3 launcher/scpf_launcher.py doctor --gmod "$HOME/.local/share/Steam/steamapps/common/GarrysMod"
```

`--gmod` also accepts the `garrysmod` folder, the `addons` folder, a Steam library root, or a
dedicated-server install. `GMOD_PATH` does the same through the environment. The folder must contain
`garrysmod/`.

## What install does

| Situation | Action |
|---|---|
| nothing at `garrysmod/addons/scpf_foundation` | creates a directory link (junction on Windows), or copies if a link is not permitted |
| a link this launcher made | reports "already mounted" and changes nothing |
| a copy this launcher made | refreshes it from the source, so edits are picked up |
| a link to a different folder | refuses; `--force` replaces the link, never its target |
| a real folder it did not create | refuses and leaves every file alone |

Remove the launcher's link or copy with:

```bash
python3 launcher/scpf_launcher.py uninstall
```

A copied addon needs `--force` for uninstall; a real folder is refused even with `--force`. Restart
Garry's Mod after install or uninstall so addons are remounted.

## The checklist

The checklist has six phases:

| Phase | What it covers |
|---|---|
| A. Boot and load | source/GMod/mount auto-checks, both boot lines, `scpf_status` |
| B. Character and role | first-join menu, create + Play + reopen, role application, characterless guard, reconnect |
| C. Chat and facility | channel prefixes, alert HUD, non-staff refusal |
| D. Containment loop | role grants, SCP-173, escape/breach, observation freeze, MTF recontain, solo gate |
| E. Persistence, config and economy | `scpf_storage`, one audited credit, config save/reload, invalid key |
| F. Wrap-up | console errors, audit trail, UI rendering |

Four checks are automatic: addon source, GMod detection, mount state, and (with `--suite`) the
offline Lua specs. The rest ask you to try something in game and answer:

- **Enter** — it worked
- **f** — it failed (you get one line for what happened)
- **s** — skip it
- **q** — stop; the report records the rest as skipped

Every manual step names the exact console command and the expected result, so you do not need to keep
this page open while testing.

### Solo and two-client paths

- **B4** needs a second account with no character. Skip it if you only have one account.
- **D1–D5** need two clients on **two machines (or a VM), each signed into a different Steam
  account**. Two GMod instances on one machine share a SteamID64, so SCPF sees one player: it is
  not a valid two-player test.

  On machine A, start the server with `launch` or `run` and note its LAN address. On machine B, copy
  this repository (or at least `scp_foundation/` and `launcher/`), install the addon there, then:

  ```bash
  python3 launcher/scpf_launcher.py second-client --connect <server-LAN-IP>:27015
  ```

  Windows on machine B: `Launch-SCPF-Test.bat second-client --connect <server-LAN-IP>:27015`.
  `second-client` mounts the addon locally before starting if `--source` is available. Without
  Python, launch GMod on machine B and run `connect <server-LAN-IP>:27015` in its console. Both
  clients must create/select a character; a spectator does not count. Then grant the roles from the
  server console. The breach population gate is 2. If you only have one machine and one account, skip
  D1–D5 and use D6 to test the solo gate; observation and recontain cannot be tested that way.
- **B5** does not auto-load a character by default. After reconnect the character is still listed;
  select it again. To test autoload, set `scpf.character.autoload_slot` to a slot, run
  `scpf_config_save`, and restart.
- **D3/D5** use the player-side verbs `scpf_scp_escape` and `scpf_mtf_recontain 173`; the roles must
  hold `scpf.scp.escape` and `scpf.mtf.recontain` (they do by default). A second escape while the
  SCP is still breached is refused as **already breached**. D5 tests the cooldown with a controlled
  sequence (set cooldown 0, breach, recontain, set 1800, escape), so it does not depend on how long
  the observation check took.

## The report

At the end the launcher prints a path such as:

```
launcher/test-runs/test-run-20261202-143000-1234.md
```

It contains the environment, every check with PASS/FAIL/SKIP, failure notes, and the command sheet.
Attach that file to an issue instead of describing the run from memory. `--report PATH` writes
somewhere else.

## Useful options

| Option | Effect |
|---|---|
| `--gmod PATH` | explicit Garry's Mod install |
| `--map NAME` | map for the local server (default `gm_construct`) |
| `--players N` | `maxplayers` (default 4) |
| `--dedicated` | use a dedicated server instead of a listen server |
| `--srcds PATH` | dedicated executable (Garry's Mod Dedicated Server is a separate Steam tool) |
| `--connect HOST:PORT` | required address for the `second-client` command |
| `--no-install` | launch without mounting/refreshing the addon |
| `--no-wait` | do not wait for the client to exit before the checklist |
| `--suite` | run `tests/run.sh` as part of the checklist (Linux/macOS with Lua installed) |
| `--non-interactive` | record automatic results and mark manual checks skipped |
| `--print` | print the checklist and exit |
| `--dry-run` | show install/launch actions without doing them |
| `--report PATH` | report location |
| `--json` | `doctor` output as JSON |

## What the launcher does not do

- It does not read the game console or inject commands. You type the commands; it records your
  answers.
- It does not verify rendering, physics or a real SQLite library. A launcher cannot replace the
  engine; see the verification limits in `README.md`.
- It does not install the dedicated server (Steam tool 4020) or a map. `gm_construct` ships with
  Garry's Mod; other maps must be installed normally. A dedicated server's log goes to
  `launcher/test-runs/dedicated-*.log` instead of mixing with checklist prompts.
- The second client must be on a second machine/VM with a different Steam account. Same-machine
  `-multirun` clients share a SteamID64; the launcher cannot make them two players. On Linux it
  launches `hl2.sh -steam -game garrysmod`; that path is best-effort and has not been run here. The
  macOS Garry's Mod client is not native, and the launcher does not manage Proton prefixes. Install
  the addon with `--no-install`/manual copy and launch GMod through Steam there.

## Troubleshooting

| Symptom | Fix |
|---|---|
| "Garry's Mod was not found" | pass `--gmod` with the folder that contains `garrysmod/` |
| "Python 3 was not found" (Windows) | use `Launch-SCPF-Test-NoPython.bat`, or the manual copy route; Python is only needed for scored checklists and reports |
| launch says "no client executable" | start GMod manually, open the console, run `map gm_construct` |
| the addon does not appear in game | restart GMod; check `garrysmod/addons/scpf_foundation` exists |
| a foreign folder blocks install | move or rename the existing `scpf_foundation`; the launcher will not delete it |
| dedicated launch says no executable | install Garry's Mod Dedicated Server, or pass `--srcds PATH` |
| checklist auto-check says the suite was skipped | run `bash tests/run.sh` manually, or omit `--suite` on Windows |
| `second-client` cannot connect | run it on a second machine/VM with another Steam account, pass the server's LAN IP (not `127.0.0.1`), and wait until the first client is on the map |

## Exit codes

| Code | Meaning |
|---|---|
| 0 | success / every check passed |
| 1 | one or more checklist checks failed |
| 2 | bad command-line usage |
| 3 | Garry's Mod not found |
| 4 | addon source incomplete, or a copy/install failed |
| 5 | could not launch the game or server |
| 6 | refused to modify an existing folder/link |

## Testing the launcher itself

```bash
python3 -m unittest discover -s launcher/tests -v
```

58 tests cover Steam library parsing, path normalisation, safe install/uninstall behaviour, partial
copy recovery, command construction (including the second client), checklist/report rendering and the
interactive answers. They use temporary fake trees; no Garry's Mod or network access is needed.
