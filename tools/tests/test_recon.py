#!/usr/bin/env python3
"""Tests for tools/recon.py.

Builds a synthetic Garry's Mod tree in a temporary directory, runs the scanner
as a real subprocess (so exit codes are real), and asserts:

  * detector counts and include-graph resolution
  * orphan / dead-code detection
  * addon classification
  * exit codes 0 / 2 / 3
  * the JSON schema keys
  * the critical privacy property: no raw secret or PII value appears in any
    generated output, and private IPs are not reported at all

Run: python3 -m unittest discover -s tools/tests -v
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

TOOLS_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(TOOLS_DIR, "recon.py")

# --------------------------------------------------------------------------
# Fixture content. Every secret below is fake and must be treated as such.
# --------------------------------------------------------------------------

FAKE = {
    "sv_password": "hunter2secret",
    "rcon_password": "rconpass12345",
    "db_password": "Sup3rS3cretDbPassw0rd",
    # Assembled at runtime so this fake fixture never matches a secret
    # scanner's Discord-token pattern inside the blob itself.
    "discord_token": ".".join((
        "MTAxMjM0NTY3ODkwMTIzNDU2", "GhIjKl", "mnOpQrStUvWxYz0123456789abcdef",
    )),
    "email": "nick@atlas-rp.com",
    "public_ip": "104.18.32.7",
    "private_ip": "192.168.1.50",
    "steamid_a": "76561198012345678",
    "steamid_b": "76561198087654321",
    "env_api_key": "abcdef1234567890abcdef1234567890",
}

TEXT_FILES = {
    "addons/darkrp_modification/addon.json": """{
  "title": "DarkRP Modification",
  "type": "gamemode",
  "tags": ["roleplay", "scp"]
}
""",
    "addons/darkrp_modification/lua/autorun/sv_dm_init.lua": """
-- Fixture: DarkRP modification bootstrap
include("darkrp_modules/sv_jobs.lua")

team.SetUp(1, "Foundation", Color(0, 120, 255))

hook.Add("PlayerInitialSpawn", "dm_spawn_notify", function(ply)
    ply:PrintMessage(HUD_PRINTTALK, "Welcome to the site.")
end)
""",
    "addons/darkrp_modification/lua/darkrp_modules/sv_jobs.lua": """
-- Fixture: DarkRP jobs plus a couple of legacy behaviours
include("darkrp_modules/missing_module.lua")

DarkRP.createJob("Civil Protection", {
    color = Color(0, 0, 255),
    model = "models/player/police.mdl",
    command = "cp",
    max = 4,
    salary = 100,
    admin = 0,
    category = "Foundation",
})

hook.Add("PlayerSay", "darkrp_chat_override", function(ply, text)
    return text
end)

concommand.Add("atlas_give_money", function(ply, cmd, args)
    DarkRP.addMoney(ply, tonumber(args[1]) or 0)
end)

CreateConVar("atlas_salary_scale", "1", FCVAR_ARCHIVE)
""",
    "addons/atlas_core/addon.json": """{
  "title": "Atlas Core",
  "author": "Nick",
  "type": "addon",
  "tags": ["framework"]
}
""",
    "addons/atlas_core/lua/autorun/atlas_core.lua": """
Atlas = Atlas or {}
Atlas.Version = "1.4.2"

include("atlas_core/sh_config.lua")
include("atlas_core/sv_db.lua")

util.AddNetworkString("atlas_sync")
util.AddNetworkString("atlas_job_request")

net.Receive("atlas_job_request", function(len, ply)
    local job = net.ReadString()
    ply:SetTeam(job)
end)

net.Start("atlas_sync")
net.Broadcast()

timer.Create("atlas_autosave", 0, 0, function() end)
""",
    "addons/atlas_core/lua/atlas_core/sh_config.lua": """
Atlas.Config = Atlas.Config or {}

Atlas.Config.Database = {
    host = "127.0.0.1",
    user = "atlas",
    pass = "%s",
    database = "atlas_rp",
}

Atlas.Config.Name = "Atlas RP"
""" % FAKE["db_password"],
    "addons/atlas_core/lua/includes/modules/atlas_util.lua": """
-- Fixture: a require()d module, not an orphan.
local U = {}
function U.clamp(n, lo, hi)
    return math.Clamp(n, lo, hi)
end
return U
""",
    "addons/atlas_core/lua/atlas_core/sv_db.lua": """
local util = require("atlas_util")

function Atlas.SavePlayer(ply)
    local sid = ply:SteamID64()
    sql.Query("REPLACE INTO atlas_players (steamid, name) VALUES ('" .. sid .. "', '" .. ply:Nick() .. "')")
end
""",
    "addons/atlas_core/lua/atlas_core/orphan_module.lua": """
-- Fixture: nothing includes this file and it is not engine-autoloaded.
local unused = 1
""",
    # Regression guard: a local addon whose name contains a generic word used by
    # public addons ("hud") must not be classified third-party.
    "addons/atlas_hud/lua/autorun/atlas_hud.lua": """
-- Fixture: local HUD addon.
local HUDPanel = {}
""",
    "addons/big_public_addon/addon.json": """{
  "title": "Public Thing",
  "workshopid": "987654321"
}
""",
    "addons/big_public_addon/lua/autorun/vendor_thing.lua": """
include("atlas_core/sh_config.lua")

hook.Add("Initialize", "public_thing_init", function()
    local model = "models/props_c17/oildrum001.mdl"
end)

resource.AddWorkshop("987654321")
""",
    "cfg/server.cfg": """// Fixture server config
hostname "Atlas RP"
sv_password "%s"
rcon_password "%s"
sv_downloadurl "http://fastdl.atlas-rp.com/fastdl/"
sv_allowcslua 1
""" % (FAKE["sv_password"], FAKE["rcon_password"]),
    "data/atlas_players.sql": """-- Fixture export (fake rows)
CREATE TABLE atlas_players (id INTEGER, steamid TEXT, name TEXT);
INSERT INTO atlas_players VALUES (1, '%s', 'Nick');
INSERT INTO atlas_players VALUES (2, '%s', 'Other');
""" % (FAKE["steamid_a"], FAKE["steamid_b"]),
    "data/bot_config.lua": """
DISCORD_TOKEN = "%s"
ATLAS_EMAIL = "%s"
PUBLIC_ENDPOINT = "%s"
LAN_GATEWAY = "%s"
""" % (FAKE["discord_token"], FAKE["email"], FAKE["public_ip"], FAKE["private_ip"]),
    "data/.env": """DB_PASSWORD=%s
API_KEY=%s
""" % (FAKE["db_password"], FAKE["env_api_key"]),
}

BINARY_FILES = {
    "addons/assets_pack/models/props/oildrum.mdl": b"\x00\x01MDL\x00\xff" * 16,
    "addons/assets_pack/materials/vgui/thing.vtf": b"\x00VTF\x00" + bytes(range(32)),
    # Invalid UTF-8 on purpose: the scanner must tolerate it, not crash.
    "data/legacy_notes.txt": b"caf\xe9 notes from an old host\n",
    # Comfortably over the 1024-byte limit used by the --max-file-bytes test.
    "data/big_export.txt": ("row payload from an old export\n" * 200).encode(),
}

REQUIRED_KEYS = [
    "schema_version", "root_basename", "generated_utc", "counts", "addons",
    "includes", "hooks", "net_strings", "concommands", "convars", "sql",
    "risky", "secrets", "assets", "unresolved", "errors",
]


def build_fixture(base):
    root = os.path.join(base, "atlas-stuff")
    for rel, content in TEXT_FILES.items():
        path = os.path.join(root, rel.replace("/", os.sep))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(content)
    for rel, blob in BINARY_FILES.items():
        path = os.path.join(root, rel.replace("/", os.sep))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as fh:
            fh.write(blob)
    return root


def run_recon(root, outdir, extra=None):
    cmd = [sys.executable, SCRIPT, root, "-o", outdir]
    if extra:
        cmd.extend(extra)
    return subprocess.run(cmd, capture_output=True, text=True, timeout=120)


class ReconFixtureTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="recon-test-")
        cls.root = build_fixture(cls.tmp)
        cls.out = os.path.join(cls.tmp, "out")
        cls.proc = run_recon(cls.root, cls.out)
        cls.json_path = os.path.join(cls.out, "recon-inventory.json")
        cls.md_path = os.path.join(cls.out, "recon-report.md")
        with open(cls.json_path, encoding="utf-8") as fh:
            cls.inv = json.load(fh)
        with open(cls.md_path, encoding="utf-8") as fh:
            cls.md = fh.read()

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    # -- basics ------------------------------------------------------------

    def test_exit_code_ok(self):
        self.assertEqual(self.proc.returncode, 0, self.proc.stderr)

    def test_outputs_exist(self):
        self.assertTrue(os.path.isfile(self.json_path))
        self.assertTrue(os.path.isfile(self.md_path))
        self.assertTrue(os.path.isfile(os.path.join(self.out, "SANITIZATION.md")))

    def test_schema_keys(self):
        for key in REQUIRED_KEYS:
            self.assertIn(key, self.inv, "missing JSON key: %s" % key)
        self.assertEqual(self.inv["schema_version"], "1.0")

    def test_root_basename_only(self):
        self.assertEqual(self.inv["root_basename"], "atlas-stuff")
        with open(self.json_path, encoding="utf-8") as fh:
            raw = fh.read()
        self.assertNotIn(self.tmp, raw,
                         "absolute path leaked into the JSON output")

    # -- counts ------------------------------------------------------------

    def test_lua_and_file_counts(self):
        c = self.inv["counts"]
        self.assertEqual(c["lua_files"], 10)
        self.assertGreaterEqual(c["files_read"], 14)
        self.assertGreaterEqual(c["binary_files"], 2)
        self.assertGreater(c["lua_lines"], 0)

    def test_behaviour_inventory(self):
        c = self.inv["counts"]
        self.assertEqual(c["hooks"], 3)
        self.assertEqual(c["net_strings"], 2)
        self.assertEqual(c["net_receives"], 1)
        self.assertEqual(c["concommands"], 1)
        self.assertEqual(c["convars"], 1)
        self.assertEqual(c["teams"], 1)
        self.assertEqual(c["sql_calls"], 1)
        self.assertEqual(c["workshop_ids"], 1)

        hook_names = sorted(h["name"] for h in self.inv["hooks"])
        self.assertEqual(hook_names, ["Initialize", "PlayerInitialSpawn", "PlayerSay"])
        self.assertEqual(sorted(c["name"] for c in self.inv["concommands"]),
                         ["atlas_give_money"])

    # -- include graph -----------------------------------------------------

    def test_include_resolution(self):
        by_target = {i["target"]: i for i in self.inv["includes"]}
        self.assertTrue(by_target["darkrp_modules/sv_jobs.lua"]["resolved"])
        self.assertEqual(
            by_target["darkrp_modules/sv_jobs.lua"]["resolved_path"],
            "addons/darkrp_modification/lua/darkrp_modules/sv_jobs.lua")
        self.assertTrue(by_target["atlas_core/sh_config.lua"]["resolved"])

    def test_require_resolution(self):
        req = [i for i in self.inv["includes"] if i["plane"] == "require"]
        self.assertEqual(len(req), 1, req)
        self.assertTrue(req[0]["resolved"], req[0])
        self.assertEqual(req[0]["resolved_path"],
                         "addons/atlas_core/lua/includes/modules/atlas_util.lua")

    def test_unresolved_include_reported(self):
        targets = [u["target"] for u in self.inv["unresolved"]]
        self.assertIn("darkrp_modules/missing_module.lua", targets)
        self.assertEqual(self.inv["counts"]["unresolved_includes"], 1)

    def test_orphan_detection(self):
        orphans = [d["file"] for d in self.inv["dead_code"]]
        self.assertTrue(any(f.endswith("orphan_module.lua") for f in orphans),
                        "orphan_module.lua should be flagged: %r" % orphans)
        self.assertFalse(any("autorun" in f for f in orphans),
                         "lua/autorun files must never be called orphans")
        self.assertFalse(any(f.endswith("atlas_util.lua") for f in orphans),
                         "a require()d module must not be called an orphan")

    def test_cross_addon_coupling(self):
        edges = {(e["from_addon"], e["to_addon"]) for e in self.inv["coupling"]}
        self.assertIn(("addons/big_public_addon", "addons/atlas_core"), edges)

    # -- classification ----------------------------------------------------

    def test_classification(self):
        cls = {a["path"]: a["classification"] for a in self.inv["addons"]}
        self.assertEqual(cls["addons/darkrp_modification"], "darkrp-modification")
        self.assertEqual(cls["addons/atlas_core"], "custom")
        self.assertEqual(cls["addons/big_public_addon"], "third-party")
        self.assertEqual(cls["addons/assets_pack"], "server-data")
        self.assertEqual(cls["addons/atlas_hud"], "custom",
                         "generic vendor words must not make a local addon 'third-party'")

    def test_classification_has_evidence(self):
        for addon in self.inv["addons"]:
            self.assertTrue(addon["evidence"],
                            "%s classified without evidence" % addon["path"])

    # -- risky patterns ----------------------------------------------------

    def test_risky_rules(self):
        rules = {r["rule"] for r in self.inv["risky"]}
        for expected in ("concommand_no_permission_check",
                         "net_receive_no_validation",
                         "timer_zero_interval",
                         "sql_string_concat",
                         "cfg_sv_password",
                         "cfg_sv_allowcslua",
                         "cfg_sv_downloadurl"):
            self.assertIn(expected, rules, "missing risky rule %s in %r" % (expected, rules))

    def test_http_fastdl_flagged(self):
        d = [r for r in self.inv["risky"] if r["rule"] == "cfg_sv_downloadurl"]
        self.assertTrue(d and "http://" in d[0]["detail"])

    # -- secrets / privacy -------------------------------------------------

    def test_secrets_found(self):
        patterns = {s["pattern"] for s in self.inv["secrets"]}
        for expected in ("discord_bot_token", "steamid64", "email_address",
                         "public_ipv4", "rcon_password", "sql_dump_rows",
                         "db_table_password"):
            self.assertIn(expected, patterns, "missing secret pattern %s in %r"
                          % (expected, patterns))

    def test_private_ip_excluded(self):
        ip_findings = [s for s in self.inv["secrets"] if s["pattern"] == "public_ipv4"]
        self.assertEqual(len(ip_findings), 1,
                         "only the public address should be reported: %r" % ip_findings)

    def test_no_raw_secret_in_any_output(self):
        with open(self.json_path, encoding="utf-8") as fh:
            json_text = fh.read()
        sanitization = os.path.join(self.out, "SANITIZATION.md")
        with open(sanitization, encoding="utf-8") as fh:
            san_text = fh.read()
        blobs = {
            "recon-report.md": self.md,
            "recon-inventory.json": json_text,
            "SANITIZATION.md": san_text,
            "stdout": self.proc.stdout,
            "stderr": self.proc.stderr,
        }
        for name, raw in FAKE.items():
            for where, blob in blobs.items():
                self.assertNotIn(raw, blob,
                                 "raw value %r leaked into %s" % (name, where))

    def test_secret_values_are_redacted_shape(self):
        for s in self.inv["secrets"]:
            self.assertNotIn(" ", s["redacted"][:2])
            self.assertRegex(s["redacted"], r"^.{0,2}\*\*\*\d+$",
                             "unexpected redaction format: %r" % s["redacted"])

    def test_no_line_template_by_default(self):
        for s in self.inv["secrets"]:
            self.assertNotIn("line_template", s)

    # -- assets ------------------------------------------------------------

    def test_asset_reference(self):
        paths = [a["path"] for a in self.inv["assets"]]
        self.assertTrue(any(p.endswith("oildrum001.mdl") for p in paths), paths)

    def test_feature_inventory_present(self):
        self.assertIn("feature_inventory", self.inv)
        self.assertGreaterEqual(len(self.inv["feature_inventory"]), 2)


class ReconCliTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="recon-cli-")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_no_arguments_is_usage_error(self):
        proc = subprocess.run([sys.executable, SCRIPT], capture_output=True,
                              text=True, timeout=60)
        self.assertEqual(proc.returncode, 2)

    def test_missing_root_is_usage_error(self):
        proc = subprocess.run([sys.executable, SCRIPT,
                               os.path.join(self.tmp, "nope")],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 2)

    def test_help_works(self):
        proc = subprocess.run([sys.executable, SCRIPT, "--help"],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 0)
        self.assertIn("usage:", proc.stdout.lower())

    def test_empty_tree_exits_3(self):
        empty = os.path.join(self.tmp, "empty")
        os.makedirs(empty)
        proc = run_recon(empty, os.path.join(self.tmp, "out"))
        self.assertEqual(proc.returncode, 3, proc.stdout + proc.stderr)

    def test_json_only_writes_no_markdown(self):
        root = build_fixture(self.tmp)
        out = os.path.join(self.tmp, "json-out")
        proc = run_recon(root, out, ["--json-only"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(os.path.isfile(os.path.join(out, "recon-inventory.json")))
        self.assertFalse(os.path.isfile(os.path.join(out, "recon-report.md")))
        self.assertFalse(os.path.isfile(os.path.join(out, "SANITIZATION.md")))

    def test_max_file_bytes_skips_large_files(self):
        root = build_fixture(self.tmp)
        out = os.path.join(self.tmp, "small-out")
        proc = run_recon(root, out, ["--max-file-bytes", "1024"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        with open(os.path.join(out, "recon-inventory.json"), encoding="utf-8") as fh:
            inv = json.load(fh)
        skipped = [s["file"] for s in inv["skipped_files"]]
        self.assertIn("data/big_export.txt", skipped)
        self.assertTrue(all("max-file-bytes" in s["reason"] for s in inv["skipped_files"]
                            if s["file"] == "data/big_export.txt"))

    def test_redacted_line_mode_masks_values(self):
        root = build_fixture(self.tmp)
        out = os.path.join(self.tmp, "line-out")
        proc = run_recon(root, out, ["--include-redacted-line"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        with open(os.path.join(out, "recon-inventory.json"), encoding="utf-8") as fh:
            raw = fh.read()
        for name, value in FAKE.items():
            self.assertNotIn(value, raw, "raw value %r leaked with --include-redacted-line"
                             % name)

    def test_absolute_paths_never_leak(self):
        """OS error strings and symlink skips must not carry the absolute root."""
        root = build_fixture(self.tmp)
        outside = os.path.join(self.tmp, "outside.txt")
        with open(outside, "w", encoding="utf-8") as fh:
            fh.write("content outside the reference tree\n")
        os.symlink(outside, os.path.join(root, "data", "escape_link.txt"))
        locked = os.path.join(root, "data", "locked.txt")
        with open(locked, "w", encoding="utf-8") as fh:
            fh.write("locked\n")
        os.chmod(locked, 0)
        out = os.path.join(self.tmp, "scrub-out")
        try:
            proc = run_recon(root, out)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            with open(os.path.join(out, "recon-inventory.json"), encoding="utf-8") as fh:
                raw = fh.read()
            with open(os.path.join(out, "recon-report.md"), encoding="utf-8") as fh:
                md = fh.read()
        finally:
            os.chmod(locked, 0o600)

        self.assertNotIn(root, raw, "absolute root path leaked into JSON")
        self.assertNotIn(root, md, "absolute root path leaked into the report")
        self.assertNotIn("content outside the reference tree", raw,
                         "the scanner followed a symlink out of the tree")
        inv = json.loads(raw)
        skipped = {s["file"]: s["reason"] for s in inv["skipped_files"]}
        self.assertIn("data/escape_link.txt", skipped)
        self.assertIn("symlink", skipped["data/escape_link.txt"])

    def test_reference_tree_is_never_modified(self):
        root = build_fixture(self.tmp)

        def snapshot():
            state = {}
            for cur, _dirs, files in os.walk(root):
                for name in files:
                    path = os.path.join(cur, name)
                    rel = os.path.relpath(path, root)
                    with open(path, "rb") as fh:
                        state[rel] = (os.path.getsize(path), fh.read())
            return state

        before = snapshot()
        proc = run_recon(root, os.path.join(self.tmp, "ro-out"))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        after = snapshot()
        self.assertEqual(sorted(before), sorted(after),
                         "the scanner created or removed files in the reference tree")
        for rel in before:
            self.assertEqual(before[rel], after[rel],
                             "the scanner changed %s" % rel)

    def test_dedicated_server_layout(self):
        """srcds/garrysmod/addons/... must be found, and the report must name the
        folder the user pointed at, with output written outside it."""
        srcds = os.path.join(self.tmp, "atlas-stuff")
        gm = os.path.join(srcds, "garrysmod")
        addon = os.path.join(gm, "addons", "atlas_core", "lua", "autorun")
        os.makedirs(addon)
        with open(os.path.join(addon, "atlas_core.lua"), "w", encoding="utf-8") as fh:
            fh.write('hook.Add("Initialize", "atlas_init", function() end)\n')
        os.makedirs(os.path.join(gm, "cfg"))
        with open(os.path.join(gm, "cfg", "server.cfg"), "w", encoding="utf-8") as fh:
            fh.write('hostname "Atlas"\n')

        proc = subprocess.run([sys.executable, SCRIPT, srcds], capture_output=True,
                              text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("dedicated-server layout", proc.stderr)
        out = os.path.join(self.tmp, "atlas-recon-out")
        with open(os.path.join(out, "recon-inventory.json"), encoding="utf-8") as fh:
            inv = json.load(fh)
        self.assertEqual(inv["root_basename"], "atlas-stuff")
        self.assertEqual(inv["counts"]["hooks"], 1)
        self.assertEqual([a["path"] for a in inv["addons"] if a["kind"] == "addon"],
                         ["addons/atlas_core"])
        # The default output directory must not be created inside the reference tree.
        self.assertFalse(os.path.isdir(os.path.join(srcds, "atlas-recon-out")))

    def test_warns_when_output_inside_reference(self):
        root = build_fixture(self.tmp)
        out = os.path.join(root, "recon-out")
        proc = run_recon(root, out)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("INSIDE the reference tree", proc.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
