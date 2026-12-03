#!/usr/bin/env python3
"""scpf_launcher.py -- install, start and test the SCPF framework locally.

Why this exists
---------------
The framework ships with no map content of its own. To test it you need three
things that are easy to get wrong: the addon in the right folder, Garry's Mod
started with a listen server, and the right console commands in the right order.
This launcher does the first two and walks you through the third, recording the
answers so a failed run can be handed to someone else.

It is deliberately conservative:

  * it never deletes a directory it did not create;
  * it prefers a directory link over a copy, and refreshes its own copy;
  * it never edits the addon or the game;
  * it never needs a network connection.

Standard library only. Python 3.8+. It is deliberately one file: copy it next
to `scp_foundation/` on a test box and it still runs, with no package install.

Commands
--------
  doctor        show what was detected and what would happen (default)
  install       link/copy scp_foundation into garrysmod/addons
  uninstall     remove the launcher's link/copy (a real folder is never removed)
  launch        install (unless --no-install) and start a listen/dedicated server
  second-client install locally and connect a second machine's client
  checklist     run the interactive test checklist and write a Markdown report
  run           install -> launch -> wait for the client to exit -> checklist

Exit codes
----------
  0 ok       1 checklist failures      2 bad usage
  3 no Garry's Mod found                4 addon source incomplete
  5 could not launch                    6 refused to touch an existing folder
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import platform
import re
import shlex
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple

LAUNCHER_VERSION = "1.0.0"
REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SOURCE = REPO_ROOT / "scp_foundation"
ADDON_DIR_NAME = "scpf_foundation"
COPY_MARKER = ".scpf-launcher-copy"
DEFAULT_MAP = "gm_construct"
DEFAULT_PLAYERS = 4
MIN_LUA_FILES = 40

EXIT_OK = 0
EXIT_FAIL = 1
EXIT_USAGE = 2
EXIT_NO_GMOD = 3
EXIT_BAD_SOURCE = 4
EXIT_LAUNCH = 5
EXIT_REFUSED = 6

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------


def _lexists(path: Path) -> bool:
    return os.path.lexists(str(path))


def _link_target(path: Path) -> Optional[str]:
    """Return a symlink/junction target, or None.

    ``os.path.islink`` is False for Windows junctions, but ``os.readlink``
    understands them, so this is the portable check.
    """
    try:
        return os.readlink(str(path))
    except (OSError, ValueError):
        return None


def _is_link_like(path: Path) -> bool:
    return os.path.islink(str(path)) or _link_target(path) is not None


def _within(child: Path, parent: Path) -> bool:
    try:
        return os.path.commonpath([str(child), str(parent)]) == str(parent)
    except ValueError:
        return False


def _quote(argv: Sequence[str]) -> str:
    if os.name == "nt":
        return subprocess.list2cmdline(list(argv))
    return " ".join(shlex.quote(part) for part in argv)


def _iso_now() -> str:
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


# ---------------------------------------------------------------------------
# Garry's Mod detection
# ---------------------------------------------------------------------------


@dataclass
class GameInstall:
    root: Path
    gmod: Path
    addons: Path
    client_exe: Optional[Path]
    dedicated_exe: Optional[Path]
    source: str

    def as_dict(self) -> Dict[str, object]:
        return {
            "root": str(self.root),
            "garrysmod": str(self.gmod),
            "addons": str(self.addons),
            "client": str(self.client_exe) if self.client_exe else None,
            "dedicated": str(self.dedicated_exe) if self.dedicated_exe else None,
            "detected_by": self.source,
        }


def _unescape_vdf(value: str) -> str:
    # VDF writes Windows paths with doubled backslashes.
    return value.replace("\\\\", "\\")


def parse_library_folders(text: str) -> List[Path]:
    """Extract library paths from steamapps/libraryfolders.vdf.

    Handles the modern ``"path" "..."`` form and the older
    ``"1" "D:\\SteamLibrary"`` form. Duplicates are removed, order preserved.
    """
    found: List[str] = []
    for match in re.finditer(r'"path"\s+"((?:[^"\\]|\\.)*)"', text, re.IGNORECASE):
        found.append(_unescape_vdf(match.group(1)))
    if not found:
        for match in re.finditer(r'"\d+"\s+"((?:[^"\\]|\\.)*)"', text):
            found.append(_unescape_vdf(match.group(1)))

    paths: List[Path] = []
    seen = set()
    for raw in found:
        path = Path(raw).expanduser()
        key = os.path.normcase(os.path.abspath(str(path)))
        if key in seen:
            continue
        seen.add(key)
        paths.append(path)
    return paths


def _steam_roots(environ: Optional[Dict[str, str]] = None) -> List[Path]:
    env = environ if environ is not None else os.environ
    roots: List[Path] = []

    explicit = env.get("STEAM_PATH")
    if explicit:
        roots.append(Path(explicit))

    system = platform.system()
    if system == "Windows":
        for key, value_name in (
            (r"Software\Valve\Steam", "SteamPath"),
            (r"Software\WOW6432Node\Valve\Steam", "InstallPath"),
            (r"Software\Valve\Steam", "InstallPath"),
        ):
            try:
                import winreg  # type: ignore

                with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key) as handle:
                    value, _ = winreg.QueryValueEx(handle, value_name)
                    if value:
                        roots.append(Path(value))
            except (ImportError, OSError):
                pass
        for variable in ("ProgramFiles(x86)", "ProgramFiles"):
            base = env.get(variable)
            if base:
                roots.append(Path(base) / "Steam")
    elif system == "Darwin":
        home = Path.home()
        roots.append(home / "Library" / "Application Support" / "Steam")
    else:
        home = Path.home()
        roots.extend(
            [
                home / ".steam" / "steam",
                home / ".steam" / "root",
                home / ".local" / "share" / "Steam",
                home / ".var" / "app" / "com.valvesoftware.Steam"
                / ".local" / "share" / "Steam",
                Path("/usr/share/steam"),
            ]
        )

    return roots


def normalize_gmod_path(value: str) -> Optional[Path]:
    """Accept a GMod root, a garrysmod folder, an addons folder, or a library.

    Returns the GMod root (the folder that contains ``garrysmod/``) or None.
    """
    path = Path(str(value)).expanduser()
    try:
        path = path.resolve()
    except OSError:
        path = Path(os.path.abspath(str(path)))

    if not path.exists():
        return None

    if (path / "garrysmod").is_dir():
        return path
    if path.name.lower() == "garrysmod":
        return path.parent
    if path.name.lower() == "addons" and path.parent.name.lower() == "garrysmod":
        return path.parent.parent

    # A Steam library root: <library>/steamapps/common/GarrysMod
    candidate = path / "steamapps" / "common" / "GarrysMod"
    if candidate.is_dir():
        return candidate
    return None


def _find_executable(root: Path, names: Sequence[str]) -> Optional[Path]:
    try:
        entries = {entry.name.lower(): entry for entry in root.iterdir() if entry.is_file()}
    except OSError:
        return None
    for name in names:
        found = entries.get(name.lower())
        if found is not None:
            return found
    return None


def _make_install(root: Path, detected_by: str) -> Optional[GameInstall]:
    gmod = root / "garrysmod"
    if not gmod.is_dir():
        return None
    if platform.system() == "Windows":
        client_names = ("gmod.exe", "hl2.exe")
        dedicated_names = ("srcds.exe",)
    else:
        client_names = ("gmod", "gmod.sh", "hl2.sh", "hl2_linux")
        dedicated_names = ("srcds_run", "srcds_linux", "srcds")
    return GameInstall(
        root=root,
        gmod=gmod,
        addons=gmod / "addons",
        client_exe=_find_executable(root, client_names),
        dedicated_exe=_find_executable(root, dedicated_names),
        source=detected_by,
    )


def detect_gmod(
    explicit: Optional[str] = None, environ: Optional[Dict[str, str]] = None
) -> Optional[GameInstall]:
    """Find Garry's Mod without guessing across the whole filesystem."""
    env = environ if environ is not None else os.environ

    candidates: List[Tuple[str, Path]] = []
    if explicit:
        candidates.append(("--gmod", Path(explicit)))
    elif env.get("GMOD_PATH"):
        candidates.append(("GMOD_PATH", Path(env["GMOD_PATH"])))

    for label, candidate in candidates:
        root = normalize_gmod_path(str(candidate))
        if root is not None:
            install = _make_install(root, label)
            if install is not None:
                return install
        return None

    for steam_root in _steam_roots(env):
        libraries = [steam_root]
        vdf = steam_root / "steamapps" / "libraryfolders.vdf"
        if vdf.is_file():
            try:
                libraries.extend(parse_library_folders(vdf.read_text(encoding="utf-8", errors="replace")))
            except OSError:
                pass

        seen = set()
        for library in libraries:
            key = os.path.normcase(str(library))
            if key in seen:
                continue
            seen.add(key)
            root = normalize_gmod_path(str(library / "steamapps" / "common" / "GarrysMod"))
            if root is None:
                continue
            install = _make_install(root, "Steam library " + str(library))
            if install is not None:
                return install
    return None


# ---------------------------------------------------------------------------
# Addon source and installation
# ---------------------------------------------------------------------------


def check_source(source: Path) -> Dict[str, object]:
    source = Path(source).expanduser()
    problems: List[str] = []
    warnings: List[str] = []

    if not source.is_dir():
        problems.append("not a directory: " + str(source))
        return {
            "ok": False,
            "path": str(source),
            "lua_count": 0,
            "has_addon_json": False,
            "has_manifest": False,
            "problems": problems,
            "warnings": warnings,
        }

    addon_json = source / "addon.json"
    manifest = source / "lua" / "scpf" / "manifest.lua"
    lua_dir = source / "lua"

    if not addon_json.is_file():
        problems.append("addon.json is missing")
    if not manifest.is_file():
        problems.append("lua/scpf/manifest.lua is missing")

    lua_count = 0
    if lua_dir.is_dir():
        lua_count = sum(1 for _ in lua_dir.rglob("*.lua"))
    if lua_count == 0:
        problems.append("no Lua files under lua/")
    elif lua_count < MIN_LUA_FILES:
        warnings.append(
            "fewer than %d Lua files; a trimmed source will still load" % MIN_LUA_FILES
        )

    return {
        "ok": not problems,
        "path": str(source),
        "lua_count": lua_count,
        "has_addon_json": addon_json.is_file(),
        "has_manifest": manifest.is_file(),
        "problems": problems,
        "warnings": warnings,
    }


def _write_copy_marker(dest: Path, source: Path) -> None:
    marker = dest / COPY_MARKER
    marker.write_text(
        "source=%s\ncreated=%s\nlauncher=%s\n"
        % (source.resolve(), _iso_now(), LAUNCHER_VERSION),
        encoding="utf-8",
    )


def addon_state(source: Path, install: GameInstall) -> str:
    """missing | linked | copy | link-other | foreign"""
    dest = install.addons / ADDON_DIR_NAME
    if not _lexists(dest):
        return "missing"

    # Resolve links before looking for the copy marker: a link must never be
    # mistaken for a launcher-owned copy just because its target contains one.
    try:
        if dest.resolve() == Path(source).expanduser().resolve():
            return "linked"
    except OSError:
        pass

    if _is_link_like(dest):
        return "link-other"

    if (dest / COPY_MARKER).is_file():
        return "copy"
    if dest.is_dir():
        return "foreign"
    return "foreign"


def _remove_link(path: Path) -> bool:
    try:
        os.unlink(str(path))
        return True
    except OSError:
        pass
    try:
        # A Windows junction is a directory reparse point; rmdir removes the
        # junction itself, not the target's contents.
        os.rmdir(str(path))
        return True
    except OSError:
        return False


def _create_link(source: Path, dest: Path) -> bool:
    try:
        if os.name == "nt":
            result = subprocess.run(
                ["cmd", "/c", "mklink", "/J", str(dest), str(source)],
                capture_output=True,
                text=True,
            )
            if result.returncode != 0:
                return False
        else:
            os.symlink(str(source), str(dest), target_is_directory=True)
    except (OSError, subprocess.SubprocessError):
        return False

    # Verify the link really exposes the addon before reporting success.
    try:
        if not (dest / "addon.json").is_file():
            _remove_link(dest)
            return False
    except OSError:
        _remove_link(dest)
        return False
    return True


def _copy_addon(source: Path, dest: Path) -> None:
    shutil.copytree(
        str(source),
        str(dest),
        ignore=shutil.ignore_patterns("data", "logs", "__pycache__", "*.pyc"),
    )
    _write_copy_marker(dest, source)


def install_addon(
    source: Path,
    install: GameInstall,
    force: bool = False,
    dry_run: bool = False,
) -> Tuple[str, str]:
    """Install the addon. Returns (action, human message).

    Actions: already | linked | copied | refreshed | would-* | refused | error
    """
    # Resolve before linking: a relative target would otherwise be interpreted
    # relative to the link's directory and create a broken link.
    source = Path(source).expanduser().resolve()
    dest = install.addons / ADDON_DIR_NAME
    state = addon_state(source, install)

    if state == "linked":
        return "already", "already mounted: " + str(dest)

    if state == "copy":
        if _within(source.resolve(), dest.resolve()):
            return "refused", "source is inside the existing copy; not replacing it"
        if dry_run:
            return "would-refresh", "would refresh the launcher copy at " + str(dest)
        try:
            shutil.rmtree(str(dest))
        except OSError as exc:
            return "error", "could not refresh %s: %s" % (dest, exc)
        # Fall through to recreate it.
    elif state == "link-other":
        if not force:
            return (
                "refused",
                "%s is a link to somewhere else; pass --force to replace the link" % dest,
            )
        if dry_run:
            return "would-link", "would replace the link at " + str(dest)
        if not _remove_link(dest):
            return "error", "could not remove the existing link at " + str(dest)
    elif state == "foreign":
        return (
            "refused",
            "%s already exists and was not created by this launcher; "
            "move it away first (nothing was deleted)" % dest,
        )
    elif state == "missing":
        pass
    else:
        return "error", "unexpected addon state: " + state

    if dry_run:
        return "would-link", "would link %s -> %s" % (dest, source)

    try:
        install.addons.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        return "error", "could not create %s: %s" % (install.addons, exc)

    if _create_link(source, dest):
        action = "refreshed" if state == "copy" else "linked"
        return action, "mounted %s -> %s" % (dest, source)

    try:
        _copy_addon(source, dest)
    except OSError as exc:
        # A half-copied directory has no marker and would otherwise look like a
        # foreign folder forever. It was created by this call, so remove it.
        if _lexists(dest) and not _is_link_like(dest):
            shutil.rmtree(str(dest), ignore_errors=True)
        return "error", "could not copy the addon: %s" % exc

    action = "refreshed" if state == "copy" else "copied"
    return action, "copied %s -> %s (link creation was not permitted)" % (source, dest)


def uninstall_addon(
    source: Path, install: GameInstall, force: bool = False, dry_run: bool = False
) -> Tuple[str, str]:
    dest = install.addons / ADDON_DIR_NAME
    state = addon_state(source, install)

    if state == "missing":
        return "none", "nothing installed at " + str(dest)

    if state == "linked":
        if dry_run:
            return "would-remove", "would remove the link at " + str(dest)
        return ("removed", "removed " + str(dest)) if _remove_link(dest) else (
            "error",
            "could not remove " + str(dest),
        )

    if state in ("copy", "link-other"):
        if not force:
            return (
                "refused",
                "%s is a %s; pass --force to remove it (the target is not touched)"
                % (dest, "copy" if state == "copy" else "link to another folder"),
            )
        if dry_run:
            return "would-remove", "would remove " + str(dest)
        if state == "link-other":
            return ("removed", "removed the link at " + str(dest)) if _remove_link(dest) else (
                "error",
                "could not remove " + str(dest),
            )
        try:
            shutil.rmtree(str(dest))
            return "removed", "removed the launcher copy at " + str(dest)
        except OSError as exc:
            return "error", "could not remove %s: %s" % (dest, exc)

    return (
        "refused",
        "%s was not created by this launcher; it was left untouched" % dest,
    )


# ---------------------------------------------------------------------------
# Launch
# ---------------------------------------------------------------------------

MAP_RE = re.compile(r"^[A-Za-z0-9_\-]{1,64}$")


def build_launch_command(
    install: GameInstall,
    mode: str,
    map_name: str = DEFAULT_MAP,
    players: int = DEFAULT_PLAYERS,
    exe_override: Optional[str] = None,
) -> Tuple[Optional[List[str]], Optional[Path], Optional[str]]:
    """Return (argv, cwd, error)."""
    if not MAP_RE.match(map_name or ""):
        return None, None, "invalid map name %r (letters, digits, _ and - only)" % map_name
    if players < 1 or players > 64:
        return None, None, "players must be between 1 and 64"

    if mode == "client":
        exe = Path(exe_override) if exe_override else install.client_exe
        if exe is None or not exe.is_file():
            return (
                None,
                None,
                "no Garry's Mod client executable found. Start GMod yourself, open the "
                "console and run: map %s" % map_name,
            )
        argv = [str(exe)]
        if os.name != "nt":
            # Source's Linux launcher (hl2.sh) needs the game named explicitly;
            # "-steam" keeps it attached to Steam rather than a bare engine run.
            argv += ["-steam", "-game", "garrysmod"]
        argv += [
            "-console",
            "-novid",
            "+map",
            map_name,
            "+maxplayers",
            str(players),
            "+sv_lan",
            "1",
        ]
        if exe.suffix.lower() == ".sh":
            argv = ["bash"] + argv
        return argv, install.root, None

    if mode == "dedicated":
        exe = Path(exe_override) if exe_override else install.dedicated_exe
        if exe is None or not exe.is_file():
            return (
                None,
                None,
                "no dedicated server executable found. Garry's Mod Dedicated Server "
                "is a separate Steam tool; pass --srcds PATH or use a listen server.",
            )
        argv = [
            str(exe),
            "-console",
            "-game",
            "garrysmod",
            "+map",
            map_name,
            "+maxplayers",
            str(players),
            "+sv_lan",
            "1",
        ]
        if exe.suffix.lower() == ".sh" or exe.name.startswith("srcds_run"):
            argv = ["bash"] + argv
        return argv, install.root, None

    return None, None, "unknown launch mode " + str(mode)


CONNECT_RE = re.compile(r"^[A-Za-z0-9_.\-]{1,253}:\d{1,5}$")


def build_second_client_command(
    install: GameInstall,
    address: str = "127.0.0.1:27015",
    exe_override: Optional[str] = None,
) -> Tuple[Optional[List[str]], Optional[Path], Optional[str]]:
    """A second GMod instance that connects to the test server.

    Use it on a second machine signed into a different Steam account. Two
    instances on one machine share a SteamID64, so the framework sees one
    account and the two-client tests are not meaningful.
    """
    if not CONNECT_RE.match(address or ""):
        return None, None, "invalid address %r; expected host:port" % address
    port_text = address.rsplit(":", 1)[-1]
    if not port_text.isdigit() or not (1 <= int(port_text) <= 65535):
        return None, None, "invalid port in %r; expected 1-65535" % address
    exe = Path(exe_override) if exe_override else install.client_exe
    if exe is None or not exe.is_file():
        return None, None, "no Garry's Mod client executable found"
    argv = [str(exe)]
    if os.name != "nt":
        argv += ["-steam", "-game", "garrysmod"]
    argv += ["-multirun", "-console", "-novid", "+connect", address]
    if exe.suffix.lower() == ".sh":
        argv = ["bash"] + argv
    return argv, install.root, None


def run_launch(
    argv: Sequence[str],
    cwd: Path,
    wait: bool,
    dry_run: bool = False,
    log_path: Optional[Path] = None,
) -> bool:
    print("launch: " + _quote(argv))
    print("    cwd: " + str(cwd))
    if dry_run:
        return True
    try:
        if not wait:
            if log_path is not None:
                try:
                    log_path.parent.mkdir(parents=True, exist_ok=True)
                    with open(str(log_path), "w", encoding="utf-8", errors="replace") as log:
                        process = subprocess.Popen(
                            list(argv),
                            cwd=str(cwd),
                            stdout=log,
                            stderr=subprocess.STDOUT,
                        )
                    print("server log: " + str(log_path))
                except OSError as exc:
                    print("could not open the server log (%s); using inherited output" % exc)
                    process = subprocess.Popen(list(argv), cwd=str(cwd))
            else:
                process = subprocess.Popen(list(argv), cwd=str(cwd))
            print("started pid %d; the launcher will not wait for it" % process.pid)
            return True
        completed = subprocess.run(list(argv), cwd=str(cwd))
        if completed.returncode != 0:
            print(
                "note: the game exited with code %d; check its console for errors"
                % completed.returncode
            )
        return True
    except KeyboardInterrupt:
        print("\nlaunch interrupted; the game may still be running")
        return True
    except (OSError, subprocess.SubprocessError) as exc:
        print("could not launch: %s" % exc)
        return False


# ---------------------------------------------------------------------------
# Checklist
# ---------------------------------------------------------------------------

CHECKLIST: Tuple[Tuple[str, Tuple[Dict[str, str], ...]], ...] = (
    (
        "A. Boot and load",
        (
            {"id": "A1", "title": "Addon source is complete", "auto": "source"},
            {"id": "A2", "title": "Garry's Mod install found", "auto": "gmod"},
            {"id": "A3", "title": "Addon mounted in garrysmod/addons", "auto": "mounted"},
            {"id": "A4", "title": "Offline specs pass (optional)", "auto": "suite"},
            {
                "id": "A5",
                "title": "Both realms report zero failures",
                "steps": "Start the server, then read the server console and the client "
                "console after joining.",
                "expect": "[SCPF][boot] server 1.0.1: 32 loaded, 0 failed, 0 skipped, "
                "6 other-realm; a client line with 21 loaded, 0 failed, "
                "17 other-realm. Neither line says 'running DEGRADED'.",
            },
            {
                "id": "A6",
                "title": "scpf_status is clean",
                "steps": "Server console: scpf_status",
                "expect": "Every module is loaded; no failed or skipped entries. "
                "scpf_storage (E1) covers the persistence line separately.",
            },
        ),
    ),
    (
        "B. Character and role",
        (
            {
                "id": "B1",
                "title": "Character menu opens first",
                "steps": "Join as a player with no character yet.",
                "expect": "The terminal opens by itself on the Character tab, with Roles second.",
            },
            {
                "id": "B2",
                "title": "Create a character and press Play",
                "steps": "Create a character in slot 1 (for example A. Reyes), then click Play.",
                "expect": "The menu closes, the server logs no error, and the character notice "
                "says to use scpf_menu to reopen the terminal.",
            },
            {
                "id": "B3",
                "title": "Select a role after Play",
                "steps": "Console: scpf_menu. Open Roles and pick D-Class.",
                "expect": "Team and model change, health matches the role, the HUD shows name "
                "and role, and the Character tab highlights the played character.",
            },
            {
                "id": "B4",
                "title": "Role guard blocks a characterless player",
                "steps": "Use a second account with no character: open the menu and try a role.",
                "expect": "Every role button is disabled with 'Create or select a character "
                "first', and no role is applied.",
            },
            {
                "id": "B5",
                "title": "Disconnect and reconnect",
                "steps": "Disconnect, reconnect, then open the menu. Select the character again. "
                "To test autoload instead: scpf_config_set scpf.character.autoload_slot 1, "
                "scpf_config_save, restart, then reconnect. Restore the slot to 0 and save afterwards.",
                "expect": "The character is still listed after reconnect. Selecting it restores "
                "the role; with autoload_slot 1 it loads without a click. scpf_storage must say "
                "sqlite, otherwise this only proves the in-memory session.",
            },
        ),
    ),
    (
        "C. Chat and facility",
        (
            {
                "id": "C1",
                "title": "Chat channels route",
                "steps": "Type /ooc hello, /ic hello, /me waves and /d hello in chat.",
                "expect": "Each line is labelled and coloured; OOC reaches the whole server; "
                "IC and /me stop at the configured radius; department chat stays in the department.",
            },
            {
                "id": "C2",
                "title": "Alert command changes the HUD",
                "steps": 'Server console: scpf_alert yellow "launcher drill"',
                "expect": "The HUD banner turns yellow with the reason; scpf_audit 5 shows "
                "the console action.",
            },
            {
                "id": "C3",
                "title": "Non-staff command is refused",
                "steps": "As a non-admin player, type scpf_alert red in console.",
                "expect": "The command is refused, nothing changes, and no audit row is written.",
            },
        ),
    ),
    (
        "D. Containment loop",
        (
            {
                "id": "D1",
                "title": "Grant both SCP-loop roles",
                "steps": "1. Start the listen server.\n"
                "2. On a second machine/VM signed into a different Steam account, copy this "
                "repo, install the addon, start GMod and run in its console: "
                "connect <server LAN IP>:27015\n"
                "3. Both clients create/select a character; a spectator does not count.\n"
                "4. Server console:\n"
                "  scpf_grant <scp player> scpf.roles.scp173 0\n"
                "  scpf_grant <mtf player> scpf.roles.mtf_unit 0",
                "expect": "Both clients are non-spectators with active characters. Both grants "
                "are accepted, appear in scpf_audit, and unlock the role on each player's Roles tab.",
            },
            {
                "id": "D2",
                "title": "SCP-173 is playable",
                "steps": "SCP client: pick SCP-173 on the Roles tab.",
                "expect": "Role, team and model change; the SCP HUD is shown; the player moves "
                "at normal speed while unobserved.",
            },
            {
                "id": "D3",
                "title": "Escape starts a breach",
                "steps": "Server console: scpf_config_set scpf.containment.breach_cooldown 0. "
                "SCP client: scpf_scp_escape testing, then run it once more.",
                "expect": "With two players the first breach is accepted (alert changes, audit "
                "row). The second is refused as 'already breached' -- it must not create a "
                "second breach. D5 tests the cooldown explicitly; D6 restores 120.",
            },
            {
                "id": "D4",
                "title": "Observation freezes 173",
                "steps": "The other client looks directly at 173, then looks away; finally "
                "stand close while nobody is looking.",
                "expect": "173 cannot move while clearly in view, moves fast when unobserved, "
                "and kills a player it reaches while breached.",
            },
            {
                "id": "D5",
                "title": "MTF recontains 173",
                "steps": "1. MTF client: pick MTF Unit, then console: scpf_mtf_recontain 173 "
                "testing. 2. Server console: scpf_config_set scpf.containment.breach_cooldown 0. "
                "3. SCP client: scpf_scp_escape (accepted). 4. MTF client: recontain 173 again. "
                "5. Server console: scpf_config_set scpf.containment.breach_cooldown 1800. "
                "6. SCP client: scpf_scp_escape immediately.",
                "expect": "173 returns to containment each time and the audit shows the MTF actor. "
                "The second breach is accepted because the cooldown is 0. The final escape is "
                "refused by the 1800s cooldown just set, deterministically -- it does not depend "
                "on how long D4 took. D6 sets it to 0 for the solo gate and restores 120.",
            },
            {
                "id": "D6",
                "title": "Solo mode and the population gate",
                "steps": "1. If 173 is still breached, recontain it (server console: "
                "scpf_scp_recontain 173).\n"
                "2. scpf_config_set scpf.containment.breach_cooldown 0, then "
                "scpf_config_set scpf.containment.min_players 0, then scpf_scp_escape solo.\n"
                "3. Recontain 173 again (scpf_scp_recontain 173), then "
                "scpf_config_set scpf.containment.min_players 2, "
                "scpf_config_set scpf.containment.breach_cooldown 120, and scpf_config_save.\n"
                "4. scpf_scp_escape solo once more.",
                "expect": "With the gate at 0 the breach succeeds solo. After recontaining and "
                "restoring 2, the escape is refused by the population gate (not 'already "
                "breached'). Bots never count as players or observers.",
            },
        ),
    ),
    (
        "E. Persistence, config and economy",
        (
            {
                "id": "E1",
                "title": "Storage is healthy",
                "steps": "Server console: scpf_storage",
                "expect": "Driver sqlite, status ok, no DEGRADED line.",
            },
            {
                "id": "E2",
                "title": "Economy credits once and audits",
                "steps": "Server console:\n"
                "  lua_run print(SCPF.Economy.Get(Entity(1)))\n"
                '  lua_run SCPF.Economy.Apply(Entity(1), 100, "launcher test")\n'
                "  lua_run print(SCPF.Economy.Get(Entity(1)))\n"
                '  lua_run SCPF.Economy.Apply(Entity(1), -999999, "overdraft")\n'
                "  lua_run print(SCPF.Economy.Get(Entity(1)))\n"
                "  scpf_audit 4",
                "expect": "The balance rises by exactly 100 and one economy.credit row is "
                "written. An overdraft changes neither the balance nor the audit.",
            },
            {
                "id": "E3",
                "title": "Config set, reload and persist",
                "steps": "scpf_config_set scpf.chat.ic_radius 300; "
                "scpf_config_get scpf.chat.ic_radius; scpf_config_save; scpf_config_reload",
                "expect": "The value reads 300 after save and reload, and "
                "data/scpf/config.json contains it. A later restart also reads it; restarting "
                "is optional for this run.",
            },
            {
                "id": "E4",
                "title": "Invalid config is refused, not fatal",
                "steps": "scpf_config_set scpf.nope 1",
                "expect": "An unknown-config-id message appears; the server keeps running and "
                "nothing is written.",
            },
        ),
    ),
    (
        "F. Wrap-up",
        (
            {
                "id": "F1",
                "title": "No Lua errors or degraded state",
                "steps": "Scroll the server and client consoles from the start of the run.",
                "expect": "No 'Lua Error', no failed module and no DEGRADED line. Expected "
                "warnings (for example the memory fallback) are fine if you chose them.",
            },
            {
                "id": "F2",
                "title": "Audit trail is complete",
                "steps": "scpf_audit 20",
                "expect": "Grants, breach, recontain, alert and economy each appear once with "
                "the right actor; no duplicate rows.",
            },
            {
                "id": "F3",
                "title": "UI renders correctly",
                "steps": "Look at the menu, HUD, chat and alert banner at your normal resolution.",
                "expect": "No missing fonts or materials, no overlapping panels, no clipped "
                "text; the menu is fully usable with the mouse.",
            },
        ),
    ),
)

COMMAND_SHEET = (
    "scpf_status",
    "scpf_storage",
    "scpf_audit 20",
    'scpf_alert yellow "launcher drill"',
    "scpf_config_set scpf.containment.min_players 0",
    "scpf_config_set scpf.containment.min_players 2",
    "scpf_config_save",
    "scpf_grant <player> scpf.roles.scp173 0",
    "scpf_grant <player> scpf.roles.mtf_unit 0",
    "scpf_scp_escape testing",
    "scpf_mtf_recontain 173 testing",
    "scpf_scp_recontain 173",
    "scpf_config_set scpf.containment.breach_cooldown 0",
    "scpf_config_set scpf.containment.breach_cooldown 1800",
    "scpf_config_set scpf.containment.breach_cooldown 120",
    "scpf_config_set scpf.chat.ic_radius 300",
    "scpf_config_set scpf.character.autoload_slot 1",
    "scpf_config_set scpf.character.autoload_slot 0",
    'lua_run SCPF.Economy.Apply(Entity(1), 100, "launcher test")',
    'lua_run SCPF.Economy.Apply(Entity(1), -999999, "overdraft")',
)


def checklist_items() -> List[Dict[str, str]]:
    items: List[Dict[str, str]] = []
    for phase, entries in CHECKLIST:
        for entry in entries:
            item = dict(entry)
            item["phase"] = phase
            items.append(item)
    return items


def _run_suite() -> Tuple[str, str]:
    if shutil.which("bash") is None:
        return "SKIP", "bash not found; run tests/run.sh manually"
    if shutil.which("lua") is None or shutil.which("luac") is None:
        return "SKIP", "lua/luac not on PATH; run tests/run.sh manually"
    try:
        completed = subprocess.run(
            ["bash", "tests/run.sh"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=300,
        )
    except (OSError, subprocess.SubprocessError, subprocess.TimeoutExpired) as exc:
        return "FAIL", "suite could not run: %s" % exc
    output = (completed.stdout + "\n" + completed.stderr).strip().splitlines()
    tail = " / ".join(output[-3:]) if output else "no output"
    return ("PASS" if completed.returncode == 0 else "FAIL"), tail


def evaluate_auto(
    install: Optional[GameInstall], source: Path, run_suite: bool
) -> Dict[str, Tuple[str, str]]:
    source_info = check_source(source)
    if source_info["ok"]:
        note = "%d Lua files" % source_info["lua_count"]
        if source_info["warnings"]:
            note += "; " + "; ".join(str(w) for w in source_info["warnings"])
        source_result = ("PASS", note)
    else:
        source_result = ("FAIL", "; ".join(str(p) for p in source_info["problems"]))

    if install is None:
        gmod_result = ("FAIL", "not found; pass --gmod PATH or set GMOD_PATH")
        mounted_result = ("FAIL", "cannot mount without a Garry's Mod install")
    else:
        gmod_result = ("PASS", str(install.root))
        state = addon_state(source, install)
        dest = install.addons / ADDON_DIR_NAME
        if state == "linked":
            mounted_result = ("PASS", "linked: " + str(dest))
        elif state == "copy":
            mounted_result = ("PASS", "launcher copy: " + str(dest))
        elif state == "foreign":
            mounted_result = ("PASS", "existing folder (not managed): " + str(dest))
        elif state == "link-other":
            mounted_result = ("FAIL", "link points somewhere else: " + str(dest))
        else:
            mounted_result = ("FAIL", "not installed in " + str(install.addons))

    if run_suite:
        suite_result = _run_suite()
    else:
        suite_result = ("SKIP", "run with --suite to include tests/run.sh")

    return {
        "source": source_result,
        "gmod": gmod_result,
        "mounted": mounted_result,
        "suite": suite_result,
    }


def _mark(item_id: str, phase: str, title: str, status: str, note: str = "") -> Dict[str, str]:
    return {
        "id": item_id,
        "phase": phase,
        "title": title,
        "status": status,
        "note": note,
    }


def _ask_result() -> Tuple[str, str]:
    while True:
        try:
            raw = input("       Enter=pass  f=fail  s=skip  q=quit > ").strip().lower()
        except EOFError:
            return "SKIP", "input closed"
        if raw in ("", "p", "pass"):
            return "PASS", ""
        if raw in ("f", "fail"):
            try:
                note = input("       what happened? ").strip()
            except EOFError:
                note = ""
            return "FAIL", note
        if raw in ("s", "skip"):
            return "SKIP", ""
        if raw in ("q", "quit"):
            return "QUIT", ""
        print("       enter, f, s or q")


def _print_item(item: Dict[str, str]) -> None:
    print("  [%s] %s" % (item["id"], item["title"]))
    for line in item.get("steps", "").splitlines():
        print("       " + line)
    if item.get("expect"):
        print("       expected: " + item["expect"])


def render_report(
    results: Sequence[Dict[str, str]],
    install: Optional[GameInstall],
    source: Path,
    extra: Optional[Dict[str, str]] = None,
) -> str:
    counts = {"PASS": 0, "FAIL": 0, "SKIP": 0}
    for result in results:
        counts[result["status"]] = counts.get(result["status"], 0) + 1

    lines: List[str] = [
        "# SCPF framework test run",
        "",
        "- When: %s" % _iso_now(),
        "- Launcher: %s" % LAUNCHER_VERSION,
        "- Platform: %s" % platform.platform(),
        "- Python: %s" % platform.python_version(),
        "- Addon source: %s" % Path(source).expanduser(),
        "- Garry's Mod: %s" % (install.root if install else "not found"),
        "- Result: %d passed, %d failed, %d skipped"
        % (counts.get("PASS", 0), counts.get("FAIL", 0), counts.get("SKIP", 0)),
        "",
    ]

    if extra:
        for key, value in extra.items():
            lines.append("- %s: %s" % (key, value))
        lines.append("")

    failures = [result for result in results if result["status"] == "FAIL"]
    if failures:
        lines.extend(["## Failures", ""])
        for result in failures:
            note = result["note"] or "no note recorded"
            lines.append("- **%s %s** -- %s" % (result["id"], result["title"], note))
        lines.append("")

    lines.extend(
        [
            "## Results",
            "",
            "| ID | Phase | Check | Result | Note |",
            "|---|---|---|---|---|",
        ]
    )
    for result in results:
        note = (result["note"] or "").replace("|", "\\|").replace("\n", " ")
        lines.append(
            "| %s | %s | %s | %s | %s |"
            % (
                result["id"],
                result["phase"].replace("|", "\\|"),
                result["title"].replace("|", "\\|"),
                result["status"],
                note,
            )
        )

    lines.extend(["", "## Console command sheet", "", "```text"])
    lines.extend(COMMAND_SHEET)
    lines.extend(["```", "", "Server console or RCON; console bypasses command permissions."])
    return "\n".join(lines) + "\n"


def default_report_path() -> Path:
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    return REPO_ROOT / "launcher" / "test-runs" / ("test-run-%s-%d.md" % (stamp, os.getpid()))


def run_checklist(install: Optional[GameInstall], source: Path, args: argparse.Namespace) -> int:
    auto = evaluate_auto(install, source, args.suite)
    items = checklist_items()

    if args.print:
        print("SCPF test checklist (%d items)" % len(items))
        printed_phase = ""
        for item in items:
            if item["phase"] != printed_phase:
                printed_phase = item["phase"]
                print("\n== %s ==" % printed_phase)
            print()
            _print_item(item)
            if item.get("auto"):
                print("       automatic: " + item["auto"])
        return EXIT_OK

    results: List[Dict[str, str]] = []
    print()
    print("SCPF test checklist")
    print("=" * 60)
    print("Mark each manual step after you try it. Automatic checks were evaluated now.")
    print("Notes are written verbatim to the report, so keep them short and specific.")
    print()

    interrupted = False
    current_phase = ""
    for item in items:
        if item["phase"] != current_phase:
            current_phase = item["phase"]
            print("\n-- %s --" % current_phase)

        if item.get("auto"):
            status, note = auto[item["auto"]]
            results.append(_mark(item["id"], item["phase"], item["title"], status, note))
            print("  [%s] %-4s %s (%s)" % (item["id"], status, item["title"], note))
            continue

        print()
        _print_item(item)
        if args.non_interactive:
            status, note = "SKIP", "not run (non-interactive)"
        else:
            status, note = _ask_result()
            if status == "QUIT":
                interrupted = True
                break
        results.append(_mark(item["id"], item["phase"], item["title"], status, note))

    if interrupted:
        done = {result["id"] for result in results}
        for item in items:
            if item["id"] not in done:
                results.append(
                    _mark(item["id"], item["phase"], item["title"], "SKIP", "not reached (quit)")
                )

    extra = {
        "Map used": args.map,
        "Launch mode": "dedicated" if args.dedicated else "listen server",
    }
    if interrupted:
        extra["Run"] = "stopped early (quit); unfinished checks are skipped"
    report = render_report(results, install, source, extra=extra)
    report_path = Path(args.report).expanduser() if args.report else default_report_path()
    try:
        report_path.parent.mkdir(parents=True, exist_ok=True)
        report_path.write_text(report, encoding="utf-8")
    except OSError as exc:
        print("could not write the report: %s" % exc)
        report_path = None  # type: ignore[assignment]

    passes = sum(1 for result in results if result["status"] == "PASS")
    failures = [result for result in results if result["status"] == "FAIL"]
    skips = sum(1 for result in results if result["status"] == "SKIP")

    print("\n" + "=" * 60)
    print("Result: %d passed, %d failed, %d skipped" % (passes, len(failures), skips))
    if failures:
        print("Failures:")
        for result in failures:
            print("  %s %s%s" % (result["id"], result["title"], (" -- " + result["note"]) if result["note"] else ""))
    if report_path is not None:
        print("Report: " + str(report_path))
    else:
        print("Report: not written")
    if interrupted:
        print("The run was stopped early; unfinished checks are marked skipped.")

    return EXIT_FAIL if failures else EXIT_OK


# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------


def _print_detection_failure() -> None:
    print("Garry's Mod was not found.")
    print("Pass its folder explicitly, for example:")
    print('  --gmod "C:\\Program Files (x86)\\Steam\\steamapps\\common\\GarrysMod"')
    print("or set GMOD_PATH to that folder.")
    print("The folder must contain a garrysmod/ subfolder.")


def _print_source_failure(source: Path, info: Dict[str, object]) -> None:
    print("The addon source at %s is not usable:" % source)
    for problem in info["problems"]:  # type: ignore[index]
        print("  - " + str(problem))
    print("Pass --source PATH pointing at the scp_foundation folder.")


def _prepare(
    args: argparse.Namespace, install_needed: bool = True
) -> Tuple[Optional[GameInstall], Dict[str, object], Optional[int]]:
    source = Path(args.source).expanduser()
    info = check_source(source)
    if install_needed and not info["ok"]:
        _print_source_failure(source, info)
        return None, info, EXIT_BAD_SOURCE

    install = detect_gmod(args.gmod)
    if install is None:
        _print_detection_failure()
        return None, info, EXIT_NO_GMOD
    return install, info, None


def _install_for(
    args: argparse.Namespace, install: GameInstall, source: Path
) -> Tuple[str, str]:
    return install_addon(source, install, force=args.force, dry_run=args.dry_run)


def cmd_doctor(args: argparse.Namespace) -> int:
    source = Path(args.source).expanduser()
    info = check_source(source)
    install = detect_gmod(args.gmod)

    report: Dict[str, object] = {
        "launcher": LAUNCHER_VERSION,
        "python": platform.python_version(),
        "platform": platform.platform(),
        "repo": str(REPO_ROOT),
        "source": info,
        "gmod": install.as_dict() if install else None,
        "mounted": addon_state(source, install) if install else "no-gmod",
        "checklist_items": len(checklist_items()),
    }

    if install:
        mode = "dedicated" if args.dedicated else "client"
        argv, cwd, error = build_launch_command(
            install,
            mode,
            args.map,
            args.players,
            args.srcds if args.dedicated else args.client_exe,
        )
        report["planned_launch"] = {
            "argv": argv,
            "cwd": str(cwd) if cwd else None,
            "error": error,
        }

    if args.json:
        print(json.dumps(report, indent=2))
        if not info["ok"]:
            return EXIT_BAD_SOURCE
        if install is None:
            return EXIT_NO_GMOD
        return EXIT_OK

    print("SCPF test launcher %s" % LAUNCHER_VERSION)
    print("  repo:   %s" % REPO_ROOT)
    print("  source: %s" % source)
    if info["ok"]:
        print("          ok, %d Lua files" % info["lua_count"])
    else:
        print("          NOT USABLE: " + "; ".join(str(p) for p in info["problems"]))
    for warning in info["warnings"]:  # type: ignore[index]
        print("          warning: " + str(warning))

    if install is None:
        print("  GMod:   not found")
        print()
        _print_detection_failure()
    else:
        print("  GMod:   %s (%s)" % (install.root, install.source))
        print("  addons: %s" % install.addons)
        print(
            "  client: %s"
            % (install.client_exe if install.client_exe else "not found (launch manually)")
        )
        print("  server: %s" % (install.dedicated_exe if install.dedicated_exe else "not found"))
        state = addon_state(source, install)
        print("  addon:  %s" % state)
        mode = "dedicated" if args.dedicated else "client"
        argv, cwd, error = build_launch_command(
            install,
            mode,
            args.map,
            args.players,
            args.srcds if args.dedicated else args.client_exe,
        )
        print()
        if argv:
            print("  launch: " + _quote(argv))
        else:
            print("  launch: not available -- " + str(error))
        print("  map:    %s, %d players" % (args.map, args.players))
    print("  checks: %d checklist items" % len(checklist_items()))
    print()
    launcher_cmd = "python3 " + _quote([str(Path(__file__).resolve())])
    print("Next: %s install" % launcher_cmd)
    print("      %s run" % launcher_cmd)

    if not info["ok"]:
        return EXIT_BAD_SOURCE
    if install is None:
        return EXIT_NO_GMOD
    return EXIT_OK


def cmd_install(args: argparse.Namespace) -> int:
    install, info, error = _prepare(args)
    if error is not None:
        return error
    assert install is not None
    action, message = _install_for(args, install, Path(args.source).expanduser())
    print(message)
    if action in ("linked", "copied", "refreshed", "already"):
        print("Restart Garry's Mod so the addon is mounted.")
        return EXIT_OK
    if action.startswith("would-"):
        return EXIT_OK
    return EXIT_REFUSED if action == "refused" else EXIT_BAD_SOURCE


def cmd_uninstall(args: argparse.Namespace) -> int:
    install = detect_gmod(args.gmod)
    if install is None:
        _print_detection_failure()
        return EXIT_NO_GMOD
    action, message = uninstall_addon(
        Path(args.source).expanduser(), install, force=args.force, dry_run=args.dry_run
    )
    print(message)
    if action in ("removed", "none") or action.startswith("would-"):
        return EXIT_OK
    return EXIT_REFUSED if action == "refused" else EXIT_BAD_SOURCE


def _launch_install(
    args: argparse.Namespace,
) -> Tuple[Optional[GameInstall], Optional[int]]:
    source = Path(args.source).expanduser()

    if args.no_install:
        install = detect_gmod(args.gmod)
        if install is None:
            _print_detection_failure()
            return None, EXIT_NO_GMOD
        return install, None

    install, _info, error = _prepare(args)
    if error is not None:
        return None, error
    assert install is not None

    action, message = install_addon(
        source, install, force=args.force, dry_run=args.dry_run
    )
    print(message)
    if action in ("refused", "error"):
        # A manually copied addon is still mounted and usable; only a link to
        # somewhere else (or a failed copy) is a reason to stop.
        if action == "refused" and addon_state(source, install) == "foreign":
            print("Using the existing addon folder; it is mounted but not managed by this launcher.")
            return install, None
        return None, EXIT_REFUSED if action == "refused" else EXIT_BAD_SOURCE
    return install, None


def _do_launch(args: argparse.Namespace, install: GameInstall) -> int:
    mode = "dedicated" if args.dedicated else "client"
    exe_override = args.srcds if args.dedicated else args.client_exe
    argv, cwd, error = build_launch_command(
        install, mode, args.map, args.players, exe_override
    )
    if error or argv is None or cwd is None:
        print("cannot launch: " + str(error))
        return EXIT_LAUNCH

    wait = not args.no_wait if mode == "client" else args.wait
    log_path = None
    if mode == "dedicated" and not wait:
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        log_path = REPO_ROOT / "launcher" / "test-runs" / ("dedicated-%s.log" % stamp)
    if not run_launch(argv, cwd, wait=wait, dry_run=args.dry_run, log_path=log_path):
        return EXIT_LAUNCH

    if not args.dry_run:
        if mode == "client" and wait:
            print("\nThe game has closed. Next: run the checklist.")
        elif mode == "dedicated" and not wait:
            print("\nThe server is running in the background.")
            if log_path is not None:
                print("Server log: " + str(log_path))
            print("Stop it from its own console. Closing this terminal may also stop it.")
            print("Run the checklist in another terminal; the D phase needs two clients.")
    return EXIT_OK


def cmd_launch(args: argparse.Namespace) -> int:
    install, code = _launch_install(args)
    if code is not None:
        return code
    assert install is not None
    return _do_launch(args, install)


def cmd_second_client(args: argparse.Namespace) -> int:
    if not args.connect:
        print("Pass --connect <server LAN IP>:27015")
        print("Run this on a second machine signed into a different Steam account.")
        print("Two instances on one machine share a SteamID64, so they are one player to SCPF.")
        return EXIT_USAGE

    # The second machine needs its own copy of the addon, mounted before GMod
    # starts. Install here rather than assuming the first machine's link exists.
    install, code = _launch_install(args)
    if code is not None:
        return code
    assert install is not None
    argv, cwd, error = build_second_client_command(
        install, args.connect, args.client_exe
    )
    if error or argv is None or cwd is None:
        print("cannot start the second client: " + str(error))
        return EXIT_LAUNCH
    if not run_launch(argv, cwd, wait=True, dry_run=args.dry_run):
        return EXIT_LAUNCH
    return EXIT_OK


def cmd_checklist(args: argparse.Namespace) -> int:
    install = detect_gmod(args.gmod)
    return run_checklist(install, Path(args.source).expanduser(), args)


def cmd_run(args: argparse.Namespace) -> int:
    install, code = _launch_install(args)
    if code is not None:
        return code
    assert install is not None

    if not args.non_interactive:
        print(
            "The checklist has %d items and starts after the game closes."
            % len(checklist_items())
        )
        print("To read the steps before playing, run this launcher with: checklist --print")

    launch_code = _do_launch(args, install)
    if launch_code != EXIT_OK:
        print("\nThe launch step failed; the checklist can still record what you see.")
    checklist_code = run_checklist(install, Path(args.source).expanduser(), args)
    return EXIT_FAIL if launch_code != EXIT_OK or checklist_code == EXIT_FAIL else EXIT_OK


# ---------------------------------------------------------------------------
# Interactive menu and CLI
# ---------------------------------------------------------------------------


def _menu(args: argparse.Namespace) -> int:
    actions = (
        ("1", "doctor       find Garry's Mod and show the plan", cmd_doctor),
        ("2", "install      mount the addon", cmd_install),
        ("3", "launch       start a local test server", cmd_launch),
        ("4", "checklist    walk through the tests and save a report", cmd_checklist),
        ("5", "run          install, launch, wait for exit, then checklist", cmd_run),
        ("6", "uninstall    remove the launcher's link or copy", cmd_uninstall),
        ("7", "second-client start a second GMod instance for the two-client tests", cmd_second_client),
    )
    while True:
        print()
        print("SCPF test launcher %s" % LAUNCHER_VERSION)
        for key, label, _handler in actions:
            print("  %s) %s" % (key, label))
        print("  q) quit")
        try:
            choice = input("select> ").strip().lower()
        except EOFError:
            return EXIT_OK
        if choice in ("q", "quit", ""):
            return EXIT_OK
        if choice == "7" and not args.connect:
            try:
                address = input("server LAN address (host:port)> ").strip()
            except EOFError:
                return EXIT_OK
            if not address:
                print("cancelled")
                continue
            args.connect = address
        for key, _label, handler in actions:
            if choice == key:
                handler(args)
                break
        else:
            print("unknown choice")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="scpf_launcher.py",
        description="Install, launch and test the SCPF Garry's Mod addon.",
        epilog="With no command in a terminal, an interactive menu is shown.",
    )
    parser.add_argument(
        "command",
        nargs="?",
        choices=(
            "doctor",
            "install",
            "uninstall",
            "launch",
            "checklist",
            "second-client",
            "run",
        ),
        help="what to do (default: doctor, or the menu in a terminal)",
    )
    parser.add_argument(
        "--gmod",
        metavar="PATH",
        help="Garry's Mod root, garrysmod folder, addons folder or Steam library",
    )
    parser.add_argument(
        "--source",
        metavar="PATH",
        default=str(DEFAULT_SOURCE),
        help="addon source folder (default: %(default)s)",
    )
    parser.add_argument("--map", default=DEFAULT_MAP, help="map to start (default: %(default)s)")
    parser.add_argument(
        "--players",
        type=int,
        default=DEFAULT_PLAYERS,
        help="maxplayers for the local server (default: %(default)s)",
    )
    parser.add_argument("--dedicated", action="store_true", help="use a dedicated server build")
    parser.add_argument("--srcds", metavar="PATH", help="dedicated server executable")
    parser.add_argument("--client-exe", metavar="PATH", help="Garry's Mod client executable")
    parser.add_argument(
        "--connect",
        default=None,
        metavar="HOST:PORT",
        help="second-client: server address (required), e.g. 192.168.1.20:27015",
    )
    parser.add_argument(
        "--no-install", action="store_true", help="launch without installing/refreshing the addon"
    )
    parser.add_argument(
        "--no-wait", action="store_true", help="do not wait for a client launch to exit"
    )
    parser.add_argument(
        "--wait", action="store_true", help="wait for a dedicated server (runs until stopped)"
    )
    parser.add_argument("--force", action="store_true", help="replace a link or launcher copy")
    parser.add_argument("--dry-run", action="store_true", help="show actions without changing anything")
    parser.add_argument("--json", action="store_true", help="doctor: machine-readable output")
    parser.add_argument("--suite", action="store_true", help="checklist: also run tests/run.sh")
    parser.add_argument(
        "--non-interactive",
        action="store_true",
        help="checklist: mark manual checks skipped instead of prompting",
    )
    parser.add_argument(
        "--print", action="store_true", help="checklist: print the checklist and exit"
    )
    parser.add_argument("--report", metavar="PATH", help="checklist: report output path")
    parser.add_argument("--version", action="version", version="%(prog)s " + LAUNCHER_VERSION)
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)

    if args.command is None:
        if sys.stdin.isatty() and not args.json:
            return _menu(args)
        args.command = "doctor"

    handlers = {
        "doctor": cmd_doctor,
        "install": cmd_install,
        "uninstall": cmd_uninstall,
        "launch": cmd_launch,
        "checklist": cmd_checklist,
        "second-client": cmd_second_client,
        "run": cmd_run,
    }
    try:
        return handlers[args.command](args)
    except KeyboardInterrupt:
        print("\ninterrupted")
        return 130


if __name__ == "__main__":
    sys.exit(main())
