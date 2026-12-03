#!/usr/bin/env python3
"""Unit tests for launcher/scpf_launcher.py.

Run from the repository root:
    python3 -m unittest discover -s launcher/tests -v

No Garry's Mod, Steam or network access is required. Install tests use a fake
addons tree in a temporary directory; only the addon module's pure decisions
(path parsing, safety rules, command construction, checklist rendering) run.
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LAUNCHER_DIR = Path(__file__).resolve().parents[1]
MODULE_PATH = LAUNCHER_DIR / "scpf_launcher.py"
SPEC = importlib.util.spec_from_file_location("scpf_launcher", MODULE_PATH)
assert SPEC and SPEC.loader
L = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = L  # dataclasses resolve their module from sys.modules
SPEC.loader.exec_module(L)


# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------


def make_source(root: Path, lua_files: int = 1) -> Path:
    source = root / "src" / "scp_foundation"
    (source / "lua" / "scpf").mkdir(parents=True)
    (source / "addon.json").write_text('{"title":"test"}', encoding="utf-8")
    (source / "lua" / "scpf" / "manifest.lua").write_text("SCPF = SCPF or {}", encoding="utf-8")
    for index in range(lua_files):
        (source / "lua" / ("module_%d.lua" % index)).write_text("-- test\n", encoding="utf-8")
    return source


def make_gmod(root: Path, client: bool = True, dedicated: bool = False) -> Path:
    game = root / "GarrysMod"
    (game / "garrysmod" / "addons").mkdir(parents=True)
    if client:
        (game / "gmod").write_text("", encoding="utf-8")
    if dedicated:
        (game / "srcds_linux").write_text("", encoding="utf-8")
    return game


def run_main(argv, capsys=None):
    """Run main() with stdout captured; return (code, text)."""
    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        code = L.main(argv)
    return code, buffer.getvalue()


class TempTree(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.source = make_source(self.tmp)
        self.game = make_gmod(self.tmp)
        self.install = L.detect_gmod(str(self.game))
        self.assertIsNotNone(self.install)

    def tearDown(self):
        self._tmp.cleanup()


# ---------------------------------------------------------------------------
# Steam library parsing / detection
# ---------------------------------------------------------------------------


class DetectionTest(TempTree):
    def test_parse_modern_library_folders(self):
        text = """
        "libraryfolders"
        {
            "0"
            {
                "path"      "/home/player/.local/share/Steam"
                "apps"      { "4000" "1" }
            }
            "1"
            {
                "path"      "/mnt/games/Steam Library"
            }
        }
        """
        paths = L.parse_library_folders(text)
        self.assertEqual(
            [str(path) for path in paths],
            ["/home/player/.local/share/Steam", "/mnt/games/Steam Library"],
        )

    def test_parse_old_library_folders(self):
        text = '"libraryfolders" { "1" "/mnt/one" "2" "/mnt/two" }'
        self.assertEqual([str(p) for p in L.parse_library_folders(text)], ["/mnt/one", "/mnt/two"])

    def test_parse_removes_duplicates(self):
        text = '"libraryfolders" { "0" { "path" "/mnt/one" } "1" { "path" "/mnt/one" } }'
        self.assertEqual(len(L.parse_library_folders(text)), 1)

    def test_normalize_accepts_root_gmod_and_addons(self):
        gmod = self.game / "garrysmod"
        self.assertEqual(L.normalize_gmod_path(str(self.game)), self.game.resolve())
        self.assertEqual(L.normalize_gmod_path(str(gmod)), self.game.resolve())
        self.assertEqual(L.normalize_gmod_path(str(gmod / "addons")), self.game.resolve())

    def test_normalize_accepts_steam_library(self):
        library = self.tmp / "library"
        common = library / "steamapps" / "common" / "GarrysMod"
        (common / "garrysmod" / "addons").mkdir(parents=True)
        self.assertEqual(L.normalize_gmod_path(str(library)), common)

    def test_normalize_rejects_unrelated_folder(self):
        unrelated = self.tmp / "not-a-game"
        unrelated.mkdir()
        self.assertIsNone(L.normalize_gmod_path(str(unrelated)))

    def test_detect_from_explicit_path(self):
        install = L.detect_gmod(str(self.game))
        self.assertIsNotNone(install)
        self.assertEqual(install.root, self.game.resolve())
        self.assertEqual(install.gmod, self.game.resolve() / "garrysmod")
        self.assertIsNotNone(install.client_exe)

    def test_detect_from_environment(self):
        install = L.detect_gmod(None, {"GMOD_PATH": str(self.game)})
        self.assertIsNotNone(install)
        self.assertEqual(install.source, "GMOD_PATH")

    def test_detect_explicit_invalid_does_not_fall_back(self):
        self.assertIsNone(L.detect_gmod(str(self.tmp / "missing")))

    def test_dedicated_executable_is_found(self):
        game = make_gmod(self.tmp / "dedicated", client=False, dedicated=True)
        install = L.detect_gmod(str(game))
        self.assertIsNotNone(install)
        self.assertIsNotNone(install.dedicated_exe)
        self.assertIsNone(install.client_exe)


# ---------------------------------------------------------------------------
# Source checks and installation
# ---------------------------------------------------------------------------


class SourceTest(TempTree):
    def test_fake_source_is_usable(self):
        info = L.check_source(self.source)
        self.assertTrue(info["ok"])
        # manifest.lua also lives under lua/, so the fake source has two files.
        self.assertGreaterEqual(info["lua_count"], 1)

    def test_real_source_has_all_lua_files(self):
        info = L.check_source(L.DEFAULT_SOURCE)
        self.assertTrue(info["ok"], info)
        self.assertGreaterEqual(info["lua_count"], L.MIN_LUA_FILES)

    def test_missing_manifest_is_rejected(self):
        (self.source / "lua" / "scpf" / "manifest.lua").unlink()
        info = L.check_source(self.source)
        self.assertFalse(info["ok"])
        self.assertIn("manifest", "; ".join(info["problems"]))

    def test_missing_source_is_rejected(self):
        info = L.check_source(self.tmp / "nope")
        self.assertFalse(info["ok"])


class InstallTest(TempTree):
    def test_install_links_or_copies(self):
        action, message = L.install_addon(self.source, self.install)
        self.assertIn(action, ("linked", "copied"))
        dest = self.install.addons / L.ADDON_DIR_NAME
        self.assertTrue((dest / "addon.json").is_file(), message)
        if os.name != "nt":
            self.assertEqual(L.addon_state(self.source, self.install), "linked")

    def test_second_install_is_idempotent(self):
        L.install_addon(self.source, self.install)
        action, _message = L.install_addon(self.source, self.install)
        self.assertEqual(action, "already")

    def test_relative_source_creates_a_working_link(self):
        relative = os.path.relpath(self.source, Path.cwd())
        action, message = L.install_addon(relative, self.install)
        self.assertIn(action, ("linked", "copied"), message)
        dest = self.install.addons / L.ADDON_DIR_NAME
        self.assertTrue((dest / "lua" / "scpf" / "manifest.lua").is_file())
        if os.name != "nt":
            self.assertEqual(action, "linked")
            self.assertTrue(os.readlink(str(dest)).startswith("/"))

    def test_install_refuses_a_foreign_folder(self):
        dest = self.install.addons / L.ADDON_DIR_NAME
        dest.mkdir()
        marker = dest / "user-file.txt"
        marker.write_text("keep me", encoding="utf-8")
        action, message = L.install_addon(self.source, self.install)
        self.assertEqual(action, "refused")
        self.assertIn("not created by this launcher", message)
        self.assertTrue(marker.is_file(), "a foreign folder must never be deleted")

    def test_force_replaces_a_link_to_another_folder(self):
        if os.name == "nt":
            self.skipTest("POSIX symlink test")
        other = self.tmp / "other-addon"
        other.mkdir()
        (other / "addon.json").write_text("{}", encoding="utf-8")
        dest = self.install.addons / L.ADDON_DIR_NAME
        os.symlink(str(other), str(dest), target_is_directory=True)

        action, _message = L.install_addon(self.source, self.install)
        self.assertEqual(action, "refused")
        action, _message = L.install_addon(self.source, self.install, force=True)
        self.assertEqual(action, "linked")
        self.assertTrue((dest / "lua" / "scpf" / "manifest.lua").is_file())

    def test_launcher_copy_is_refreshed(self):
        with mock.patch.object(L, "_create_link", return_value=False):
            action, _message = L.install_addon(self.source, self.install)
            self.assertEqual(action, "copied")
            self.assertTrue((self.install.addons / L.ADDON_DIR_NAME / L.COPY_MARKER).is_file())

            (self.source / "lua" / "module_0.lua").write_text("-- updated\n", encoding="utf-8")
            action, _message = L.install_addon(self.source, self.install)
            self.assertEqual(action, "refreshed")
            copied = self.install.addons / L.ADDON_DIR_NAME / "lua" / "module_0.lua"
            self.assertIn("updated", copied.read_text(encoding="utf-8"))

    def test_uninstall_removes_our_link_and_keeps_the_source(self):
        L.install_addon(self.source, self.install)
        action, _message = L.uninstall_addon(self.source, self.install)
        self.assertEqual(action, "removed")
        self.assertFalse(os.path.lexists(str(self.install.addons / L.ADDON_DIR_NAME)))
        self.assertTrue((self.source / "addon.json").is_file())

    def test_uninstall_refuses_a_foreign_folder_even_with_force(self):
        dest = self.install.addons / L.ADDON_DIR_NAME
        dest.mkdir()
        keep = dest / "keep.txt"
        keep.write_text("x", encoding="utf-8")
        action, _message = L.uninstall_addon(self.source, self.install, force=True)
        self.assertEqual(action, "refused")
        self.assertTrue(keep.is_file())

    def test_uninstall_copy_needs_force(self):
        with mock.patch.object(L, "_create_link", return_value=False):
            L.install_addon(self.source, self.install)
        action, _message = L.uninstall_addon(self.source, self.install)
        self.assertEqual(action, "refused")
        action, _message = L.uninstall_addon(self.source, self.install, force=True)
        self.assertEqual(action, "removed")

    def test_a_link_to_a_copy_is_not_classified_as_a_copy(self):
        if os.name == "nt":
            self.skipTest("POSIX symlink test")
        other = self.tmp / "someone-elses-copy"
        other.mkdir()
        (other / "addon.json").write_text("{}", encoding="utf-8")
        (other / L.COPY_MARKER).write_text("source=/elsewhere\n", encoding="utf-8")
        dest = self.install.addons / L.ADDON_DIR_NAME
        os.symlink(str(other), str(dest), target_is_directory=True)

        self.assertEqual(L.addon_state(self.source, self.install), "link-other")
        action, _message = L.install_addon(self.source, self.install)
        self.assertEqual(action, "refused")
        self.assertTrue((other / "addon.json").is_file(), "the link target must be untouched")

    def test_a_failed_copy_leaves_no_stuck_folder(self):
        def broken_copy(_source, dest):
            dest.mkdir(parents=True, exist_ok=True)
            (dest / "partial.txt").write_text("x", encoding="utf-8")
            raise OSError("disk full")

        dest = self.install.addons / L.ADDON_DIR_NAME
        with mock.patch.object(L, "_create_link", return_value=False), mock.patch.object(
            L, "_copy_addon", side_effect=broken_copy
        ):
            action, _message = L.install_addon(self.source, self.install)
        self.assertEqual(action, "error")
        self.assertFalse(os.path.lexists(str(dest)), "a partial copy must be cleaned up")

        action, _message = L.install_addon(self.source, self.install)
        self.assertIn(action, ("linked", "copied"), "the next install must not be stuck")

    def test_dry_run_install_writes_nothing(self):
        action, _message = L.install_addon(self.source, self.install, dry_run=True)
        self.assertTrue(action.startswith("would-"))
        self.assertFalse(os.path.lexists(str(self.install.addons / L.ADDON_DIR_NAME)))


# ---------------------------------------------------------------------------
# Launch command construction
# ---------------------------------------------------------------------------


class LaunchCommandTest(TempTree):
    def test_client_command_has_the_expected_arguments(self):
        argv, cwd, error = L.build_launch_command(self.install, "client", "gm_construct", 4)
        self.assertIsNone(error)
        self.assertEqual(cwd, self.install.root)
        joined = " ".join(argv)
        self.assertIn("-console", joined)
        self.assertIn("+map gm_construct", joined)
        self.assertIn("+maxplayers 4", joined)
        self.assertIn("+sv_lan 1", joined)
        if os.name == "nt":
            self.assertNotIn("-game", joined)
        else:
            # Source's Linux launcher needs the game named explicitly.
            self.assertIn("-game garrysmod", joined)
            self.assertIn("-steam", joined)

    def test_dedicated_command_includes_the_game(self):
        game = make_gmod(self.tmp / "dedicated", client=False, dedicated=True)
        install = L.detect_gmod(str(game))
        argv, _cwd, error = L.build_launch_command(install, "dedicated", "gm_construct", 8)
        self.assertIsNone(error)
        joined = " ".join(argv)
        self.assertIn("-game garrysmod", joined)
        self.assertIn("+maxplayers 8", joined)

    def test_invalid_map_and_player_count_are_refused(self):
        _argv, _cwd, error = L.build_launch_command(self.install, "client", "gm_construct; rm -rf /", 4)
        self.assertIsNotNone(error)
        _argv, _cwd, error = L.build_launch_command(self.install, "client", "gm_construct", 0)
        self.assertIsNotNone(error)

    def test_missing_client_reports_a_manual_path(self):
        game = make_gmod(self.tmp / "no-client", client=False)
        install = L.detect_gmod(str(game))
        _argv, _cwd, error = L.build_launch_command(install, "client", "gm_construct", 4)
        self.assertIsNotNone(error)
        self.assertIn("map gm_construct", error)

    def test_second_client_uses_multirun_and_connect(self):
        argv, cwd, error = L.build_second_client_command(self.install, "127.0.0.1:27015")
        self.assertIsNone(error)
        self.assertEqual(cwd, self.install.root)
        joined = " ".join(argv)
        self.assertIn("-multirun", joined)
        self.assertIn("+connect 127.0.0.1:27015", joined)

    def test_second_client_rejects_a_bad_address(self):
        _argv, _cwd, error = L.build_second_client_command(self.install, "not-an-address")
        self.assertIsNotNone(error)

    def test_background_launch_redirects_its_log(self):
        log = self.tmp / "server.log"
        with mock.patch("subprocess.Popen") as popen, contextlib.redirect_stdout(
            io.StringIO()
        ):
            popen.return_value.pid = 123
            ok = L.run_launch(["srcds"], self.game, wait=False, log_path=log)
        self.assertTrue(ok)
        self.assertTrue(log.is_file())
        self.assertIsNotNone(popen.call_args.kwargs.get("stdout"))


# ---------------------------------------------------------------------------
# Checklist
# ---------------------------------------------------------------------------


class ChecklistTest(TempTree):
    def test_ids_are_unique_and_auto_keys_are_known(self):
        items = L.checklist_items()
        ids = [item["id"] for item in items]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertGreaterEqual(len(items), 25)
        for item in items:
            if "auto" in item:
                self.assertIn(item["auto"], ("source", "gmod", "mounted", "suite"))

    def test_auto_checks_pass_with_a_mounted_addon(self):
        L.install_addon(self.source, self.install)
        auto = L.evaluate_auto(self.install, self.source, run_suite=False)
        self.assertEqual(auto["source"][0], "PASS")
        self.assertEqual(auto["gmod"][0], "PASS")
        self.assertEqual(auto["mounted"][0], "PASS")
        self.assertEqual(auto["suite"][0], "SKIP")

    def test_auto_checks_fail_without_the_game(self):
        auto = L.evaluate_auto(None, self.source, run_suite=False)
        self.assertEqual(auto["gmod"][0], "FAIL")
        self.assertEqual(auto["mounted"][0], "FAIL")

    def test_markdown_checklist_matches_the_source(self):
        text = (LAUNCHER_DIR / "CHECKLIST.md").read_text(encoding="utf-8")
        markdown_ids = re.findall(r"^- \[ \] \*\*([A-Z]\d+) —", text, re.MULTILINE)
        source_ids = [item["id"] for item in L.checklist_items()]
        self.assertEqual(markdown_ids, source_ids)

        markdown_titles = re.findall(
            r"^- \[ \] \*\*[A-Z]\d+ — (.+)\*\*$", text, re.MULTILINE
        )
        source_titles = [item["title"] for item in L.checklist_items()]
        self.assertEqual(markdown_titles, source_titles)
        # The portable checklist must not depend on the Python launcher's
        # commands. Connecting a second client is a plain GMod console command.
        self.assertNotIn("second-client", text)

        # Steps and expectations are the part most likely to drift. Compare them
        # item by item rather than trusting the title check alone.
        for item in L.checklist_items():
            match = re.search(
                r"^- \[ \] \*\*" + re.escape(item["id"]) + r" — [^\n]*\*\*\n(.*?)(?=\n- \[ \] \*\*|\n## |\Z)",
                text,
                re.MULTILINE | re.DOTALL,
            )
            self.assertIsNotNone(match, "missing item " + item["id"])
            body = match.group(1)
            if item.get("steps"):
                do = re.search(r"^  - Do: ([^\n]*(?:\n    [^\n]*)*)", body, re.MULTILINE)
                self.assertIsNotNone(do, "missing Do for " + item["id"])
                lines = do.group(1).splitlines()
                normalized = [lines[0]] + [
                    line[4:] if line.startswith("    ") else line for line in lines[1:]
                ]
                self.assertEqual("\n".join(normalized), item["steps"], item["id"] + " steps")
            if item.get("expect"):
                expected = re.search(r"^  - Expected: ([^\n]*)$", body, re.MULTILINE)
                self.assertIsNotNone(expected, "missing Expected for " + item["id"])
                self.assertEqual(expected.group(1), item["expect"], item["id"] + " expectation")

    def test_report_names_the_failure(self):
        report = L.render_report(
            [
                {
                    "id": "D4",
                    "phase": "D. Containment loop",
                    "title": "Observation freezes 173",
                    "status": "FAIL",
                    "note": "moved while watched",
                }
            ],
            self.install,
            self.source,
        )
        self.assertIn("## Failures", report)
        self.assertIn("moved while watched", report)
        self.assertIn("| D4 |", report)

    def test_non_interactive_run_writes_a_report(self):
        L.install_addon(self.source, self.install)
        report = self.tmp / "report.md"
        code, output = run_main(
            [
                "checklist",
                "--gmod",
                str(self.game),
                "--source",
                str(self.source),
                "--non-interactive",
                "--report",
                str(report),
            ]
        )
        self.assertEqual(code, 0, output)
        self.assertTrue(report.is_file())
        text = report.read_text(encoding="utf-8")
        self.assertIn("not run (non-interactive)", text)
        self.assertIn("| A1 |", text)
        self.assertIn("SCPF framework test run", text)

    def test_print_does_not_prompt_and_lists_every_phase(self):
        code, output = run_main(
            ["checklist", "--print", "--gmod", str(self.game), "--source", str(self.source)]
        )
        self.assertEqual(code, 0)
        for phase in ("A. Boot and load", "D. Containment loop", "F. Wrap-up"):
            self.assertIn(phase, output)
        self.assertIn("[D4]", output)

    def test_input_retries_on_an_unknown_answer(self):
        with mock.patch("builtins.input", side_effect=["x", ""]), contextlib.redirect_stdout(
            io.StringIO()
        ):
            status, note = L._ask_result()
        self.assertEqual((status, note), ("PASS", ""))

    def test_fail_records_a_note(self):
        with mock.patch("builtins.input", side_effect=["f", "moved while watched"]):
            status, note = L._ask_result()
        self.assertEqual(status, "FAIL")
        self.assertEqual(note, "moved while watched")

    def test_quit_marks_the_rest_not_reached(self):
        L.install_addon(self.source, self.install)
        report = self.tmp / "quit-report.md"
        args = mock.Mock(
            suite=False,
            print=False,
            non_interactive=False,
            report=str(report),
            map="gm_construct",
            dedicated=False,
        )
        with mock.patch.object(L, "_ask_result", return_value=("QUIT", "")), contextlib.redirect_stdout(
            io.StringIO()
        ):
            code = L.run_checklist(self.install, self.source, args)
        self.assertEqual(code, 0)
        text = report.read_text(encoding="utf-8")
        self.assertIn("not reached (quit)", text)
        self.assertIn("stopped early", text)


# ---------------------------------------------------------------------------
# CLI end to end (still fake paths; no process is started)
# ---------------------------------------------------------------------------


class CliTest(TempTree):
    def test_doctor_json(self):
        code, output = run_main(
            [
                "doctor",
                "--json",
                "--gmod",
                str(self.game),
                "--source",
                str(self.source),
            ]
        )
        self.assertEqual(code, 0)
        data = json.loads(output)
        self.assertEqual(data["gmod"]["root"], str(self.game.resolve()))
        self.assertEqual(data["mounted"], "missing")
        self.assertGreaterEqual(data["checklist_items"], 25)

    def test_windows_batch_files_use_crlf(self):
        for name in ("Launch-SCPF-Test.bat", "Launch-SCPF-Test-NoPython.bat"):
            data = (L.REPO_ROOT / name).read_bytes()
            self.assertEqual(
                data.count(b"\n"),
                data.count(b"\r\n"),
                name + " contains a bare LF; cmd.exe expects CRLF",
            )

    def test_no_python_batch_has_library_detection_and_a_confirmed_plan(self):
        text = (L.REPO_ROOT / "Launch-SCPF-Test-NoPython.bat").read_text(encoding="utf-8")
        for feature in (
            "libraryfolders.vdf",
            "--dry-run",
            "--source",
            "set /p",
            "steamapps\\common\\GarrysMod",
            "lua\\scpf\\manifest.lua",
        ):
            self.assertIn(feature, text)
        self.assertIn("No changes were made", text)

    def test_no_python_batch_launches_an_already_mounted_addon(self):
        text = (L.REPO_ROOT / "Launch-SCPF-Test-NoPython.bat").read_text(encoding="utf-8")
        # Garry's Mod is located before the source is resolved: the destination
        # decides whether a source folder is needed at all.
        self.assertLess(text.index("call :find_steam"), text.index("call :find_source"))
        # A complete addon in garrysmod\addons counts as installed under either
        # name, and any other folder name is accepted too.
        self.assertIn(
            'if exist "%DEST%\\addon.json" if exist "%DEST%\\lua\\scpf\\manifest.lua" set "INSTALLED=1"',
            text,
        )
        # The rule lives in one routine, and every branch of it requires both
        # files: a folder that only has the manifest must not count as
        # installed, or the plan claims success and :apply then fails.
        self.assertIn("call :detect_install", text)
        self.assertIn("\n:detect_install", text)
        self.assertIn(
            'if exist "%ALT%\\addon.json" if exist "%ALT%\\lua\\scpf\\manifest.lua" set "ALT_OK=1"',
            text,
        )
        self.assertIn('for /d %%D in ("%GMOD%\\garrysmod\\addons\\*")', text)
        self.assertIn('if exist "%%D\\addon.json" if exist "%%D\\lua\\scpf\\manifest.lua" (', text)
        # Installed or broken-in-addons means no source resolution, no source
        # error and no copy. The broken case must be reported as broken, so it
        # has to be checked before the source step is even reached.
        self.assertIn(
            "call :detect_install\n\nrem An incomplete folder in addons", text
        )
        self.assertIn("if defined DEST_PROBLEM goto :source_skipped", text)
        self.assertIn("if defined INSTALLED goto :source_skipped", text)
        self.assertIn("\n:source_skipped", text)
        self.assertIn("already installed; nothing copied, nothing changed", text)
        # The source error must say what a source is: it is not the addons folder.
        self.assertIn("installs FROM", text)

    def test_doctor_without_game_returns_three(self):
        code, output = run_main(["doctor", "--gmod", str(self.tmp / "missing")])
        self.assertEqual(code, L.EXIT_NO_GMOD)
        self.assertIn("not found", output)

    def test_install_dry_run_then_real_install_then_uninstall(self):
        code, output = run_main(
            ["install", "--dry-run", "--gmod", str(self.game), "--source", str(self.source)]
        )
        self.assertEqual(code, 0, output)
        self.assertFalse(os.path.lexists(str(self.install.addons / L.ADDON_DIR_NAME)))

        code, output = run_main(["install", "--gmod", str(self.game), "--source", str(self.source)])
        self.assertEqual(code, 0, output)
        self.assertTrue(os.path.lexists(str(self.install.addons / L.ADDON_DIR_NAME)))

        code, output = run_main(["install", "--gmod", str(self.game), "--source", str(self.source)])
        self.assertEqual(code, 0, output)
        self.assertIn("already mounted", output)

        code, output = run_main(["uninstall", "--gmod", str(self.game), "--source", str(self.source)])
        self.assertEqual(code, 0, output)
        self.assertFalse(os.path.lexists(str(self.install.addons / L.ADDON_DIR_NAME)))

    def test_install_refusal_exits_six(self):
        dest = self.install.addons / L.ADDON_DIR_NAME
        dest.mkdir()
        keep = dest / "keep.txt"
        keep.write_text("x", encoding="utf-8")
        code, output = run_main(["install", "--gmod", str(self.game), "--source", str(self.source)])
        self.assertEqual(code, L.EXIT_REFUSED)
        self.assertTrue(keep.is_file())

    def test_launch_dry_run_does_not_start_a_process(self):
        L.install_addon(self.source, self.install)
        code, output = run_main(
            ["launch", "--dry-run", "--gmod", str(self.game), "--source", str(self.source)]
        )
        self.assertEqual(code, 0, output)
        self.assertIn("launch:", output)
        self.assertIn("+map gm_construct", output)

    def test_menu_prompts_for_the_second_client_address(self):
        args = mock.Mock(connect=None)
        with mock.patch(
            "builtins.input", side_effect=["7", "192.168.1.20:27015", "q"]
        ), mock.patch.object(L, "cmd_second_client") as handler, contextlib.redirect_stdout(
            io.StringIO()
        ):
            code = L._menu(args)
        self.assertEqual(code, 0)
        handler.assert_called_once()
        self.assertEqual(args.connect, "192.168.1.20:27015")

    def test_second_client_requires_an_explicit_address(self):
        code, output = run_main(
            ["second-client", "--dry-run", "--gmod", str(self.game), "--source", str(self.source)]
        )
        self.assertEqual(code, L.EXIT_USAGE, output)
        self.assertIn("--connect", output)
        self.assertIn("different Steam account", output)

    def test_second_client_dry_run(self):
        code, output = run_main(
            [
                "second-client",
                "--dry-run",
                "--connect",
                "127.0.0.1:27015",
                "--gmod",
                str(self.game),
                "--source",
                str(self.source),
            ]
        )
        self.assertEqual(code, 0, output)
        self.assertIn("-multirun", output)
        self.assertIn("+connect 127.0.0.1:27015", output)

    def test_launch_without_client_exits_five(self):
        game = make_gmod(self.tmp / "no-client", client=False)
        install = L.detect_gmod(str(game))
        L.install_addon(self.source, install)
        code, output = run_main(
            ["launch", "--no-install", "--gmod", str(game), "--source", str(self.source)]
        )
        self.assertEqual(code, L.EXIT_LAUNCH, output)

    def test_no_python_shell_launcher_installs(self):
        if os.name == "nt" or shutil.which("bash") is None:
            self.skipTest("bash is required")
        game = make_gmod(self.tmp / "shell-game")
        env = os.environ.copy()
        env["GMOD_PATH"] = str(game)
        dry = subprocess.run(
            ["bash", str(L.REPO_ROOT / "launch-no-python.sh"), "--dry-run"],
            cwd=str(L.REPO_ROOT),
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertIn("Would link", dry.stdout)
        self.assertFalse(
            os.path.lexists(str(game / "garrysmod" / "addons" / L.ADDON_DIR_NAME)),
            "--dry-run must not mount the addon",
        )

        completed = subprocess.run(
            ["bash", str(L.REPO_ROOT / "launch-no-python.sh"), "--install-only"],
            cwd=str(L.REPO_ROOT),
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        dest = game / "garrysmod" / "addons" / L.ADDON_DIR_NAME
        self.assertTrue((dest / "addon.json").is_file())
        self.assertIn("Would launch", completed.stdout)

        # The real path uses exec, so a fake executable's exit code is the
        # script's exit code; a launch failure must not be silent.
        fake = game / "gmod"
        pwd_file = game / "pwd.txt"
        fake.write_text(
            "#!/bin/sh\npwd > \"$PWD_FILE\"\nexit 0\n", encoding="utf-8"
        )
        os.chmod(str(fake), 0o755)
        env["PWD_FILE"] = str(pwd_file)
        launched = subprocess.run(
            ["bash", str(L.REPO_ROOT / "launch-no-python.sh")],
            cwd=str(L.REPO_ROOT),
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(launched.returncode, 0, launched.stderr)
        self.assertIn("Launching:", launched.stdout)
        self.assertEqual(pwd_file.read_text(encoding="utf-8").strip(), str(game.resolve()))

    def test_no_python_shell_launcher_needs_no_source_when_installed(self):
        if os.name == "nt" or shutil.which("bash") is None:
            self.skipTest("bash is required")
        game = make_gmod(self.tmp / "installed-game")
        # A manual copy under the repository's own folder name is what the
        # README recommends; it must count as installed.
        dest = game / "garrysmod" / "addons" / "scp_foundation"
        shutil.copytree(str(self.source), str(dest))

        # Run a copy of the script from a folder with no scp_foundation beside
        # it, so a source really is unavailable.
        isolated = self.tmp / "isolated"
        isolated.mkdir()
        script = isolated / "launch-no-python.sh"
        shutil.copy2(str(L.REPO_ROOT / "launch-no-python.sh"), str(script))
        self.assertFalse((isolated / "scp_foundation").exists())

        env = os.environ.copy()
        env["GMOD_PATH"] = str(game)
        run = subprocess.run(
            ["bash", str(script), "--dry-run"],
            cwd=str(isolated),
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("Addon already present: " + str(dest), run.stdout)
        self.assertIn("Would launch", run.stdout)

        # Without an installed addon the same isolated script still refuses:
        # the source is optional only when there is nothing to install.
        empty = make_gmod(self.tmp / "empty-game")
        env["GMOD_PATH"] = str(empty)
        refused = subprocess.run(
            ["bash", str(script), "--dry-run"],
            cwd=str(isolated),
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(refused.returncode, 4, refused.stdout)
        self.assertIn("installs FROM", refused.stderr)

        # An incomplete folder is reported as such, not as a missing source.
        broken = make_gmod(self.tmp / "broken-game")
        (broken / "garrysmod" / "addons" / "scpf_foundation").mkdir()
        env["GMOD_PATH"] = str(broken)
        incomplete = subprocess.run(
            ["bash", str(script), "--dry-run"],
            cwd=str(isolated),
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(incomplete.returncode, 4, incomplete.stdout)
        self.assertIn("incomplete", incomplete.stderr)
        self.assertNotIn("installs FROM", incomplete.stderr)

        # The same, under the repository's own folder name: a half-copied
        # folder must be reported rather than shadowed by a second install.
        alt = make_gmod(self.tmp / "alt-broken-game")
        (alt / "garrysmod" / "addons" / "scp_foundation").mkdir()
        env["GMOD_PATH"] = str(alt)
        alt_run = subprocess.run(
            ["bash", str(script), "--dry-run"],
            cwd=str(isolated),
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(alt_run.returncode, 4, alt_run.stdout)
        self.assertIn("scp_foundation", alt_run.stderr)
        self.assertIn("incomplete", alt_run.stderr)

    def test_bad_source_exits_four(self):
        code, output = run_main(
            ["install", "--gmod", str(self.game), "--source", str(self.tmp / "missing")]
        )
        self.assertEqual(code, L.EXIT_BAD_SOURCE, output)
        self.assertIn("not usable", output)


if __name__ == "__main__":
    unittest.main(verbosity=2)
