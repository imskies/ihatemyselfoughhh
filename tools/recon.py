#!/usr/bin/env python3
"""recon.py -- read-only reconnaissance for a Garry's Mod server / addon tree.

Purpose
-------
Point this at an old Garry's Mod (DarkRP / SCP:RP) server folder and get back a
*sanitised* inventory you can safely paste into a chat or issue:

  * what addons exist and whether they look custom, third-party or DarkRP mods
  * the include() graph, orphaned Lua files and cross-addon coupling
  * hooks, network strings, console commands and convars (file:line)
  * SQL / file / dynamic-code usage and other risky patterns
  * secrets and personal data -- reported as path + line + pattern + REDACTED
    value only, never the raw value
  * asset references (models / materials / sounds / particles)
  * the questions you should answer before migrating anything

The tool never writes inside the reference tree (unless you force it with -o and
accept the warning) and never opens files for writing. It is standard library
only: copy it anywhere with Python 3.9+.

Exit codes: 0 ok, 2 bad usage, 3 nothing that looks like a GMod tree, 4 error.
"""

from __future__ import annotations

import argparse
import bisect
import datetime
import json
import os
import re
import sys
import tempfile
from collections import Counter, defaultdict

SCHEMA_VERSION = "1.0"
TOOL_VERSION = "1.0.0"

# --------------------------------------------------------------------------
# File handling policy
# --------------------------------------------------------------------------

# Directories we never descend into. `cache`, `node_modules` and VCS metadata
# are noise; `.git` in particular can be enormous.
SKIP_DIRS = {
    ".git", ".svn", ".hg", "node_modules", "cache", "__pycache__",
    ".idea", ".vscode", "bin", "obj", ".vs",
}

# Large opaque payloads: record them, never read them.
BINARY_EXT = {
    ".vpk", ".gma", ".bin", ".dll", ".so", ".dylib", ".exe", ".pdb",
    ".bsp", ".vvd", ".vtx", ".phy", ".ani", ".zip", ".7z", ".rar", ".gz",
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".tga", ".ico",
    ".vtf", ".vmt", ".mdl", ".wav", ".mp3", ".ogg", ".pcf", ".ttf", ".otf",
    ".db", ".sqlite", ".sqlite3", ".bak", ".cache", ".pyc", ".mp4", ".webm",
    ".psd", ".blend", ".fbx", ".obj", ".max", ".ase",
}

# Extensions we are willing to read and regex. Anything else is only counted,
# unless it sniffs as text (see looks_like_text).
TEXT_EXT = {
    ".lua", ".txt", ".cfg", ".json", ".jsonc", ".ini", ".sql", ".md",
    ".vdf", ".kv", ".vmf", ".env", ".yml", ".yaml", ".html", ".htm",
    ".css", ".js", ".ts", ".sh", ".bat", ".ps1", ".log", ".csv", ".lst",
    ".res", ".xml", ".toml", ".example", ".sample", ".dist", ".template",
}

LUA_EXT = ".lua"

# Engine-auto-loaded Lua paths. Files under these prefixes are never "orphans"
# even though no include() points at them.
AUTOLOAD_PATTERNS = (
    re.compile(r"(^|/)lua/autorun/"),
    re.compile(r"(^|/)lua/entities/[^/]+/(init|cl_init|shared)\.lua$"),
    re.compile(r"(^|/)lua/weapons/[^/]+/(init|cl_init|shared)\.lua$"),
    re.compile(r"(^|/)lua/effects/[^/]+\.lua$"),
    re.compile(r"(^|/)gamemode/(init|cl_init|shared)\.lua$"),
    re.compile(r"(^|/)gamemodes/[^/]+/gamemode/(init|cl_init|shared)\.lua$"),
    re.compile(r"(^|/)lua/includes/(init|util)\.lua$"),
    re.compile(r"(^|/)lua/vgui/d?erm?[a-z]*\.lua$"),
)

# Addon directory names that are recognisably third-party projects. Matched on
# word-ish boundaries so `atlas_ulx_bridge` does not become "third party".
# Deliberately excludes generic words (hud, wire, e2, load): `atlas_hud` and
# `atlas_wire_bridge` are local addons, not vendored ones.
KNOWN_VENDORS = (
    "ulx", "ulib", "xlib", "fadmin", "serverguard", "assmod", "sadmin",
    "sam", "m9k", "cw2", "arc9", "simfphys", "pac3", "wiremod",
    "pointshop", "advdupe2", "dupetool", "easyentity", "spacebuild",
    "darkrp",
)

# Feature-inventory buckets. First match wins per keyword list, scored.
FEATURE_BUCKETS = (
    ("core", (
        "core", "bootstrap", "loader", "load", "util", "config", "log",
        "framework", "namespace", "module",
    )),
    ("player-roleplay", (
        "character", "job", "department", "rank", "inventory", "medical",
        "progression", "economy", "disguise", "vent", "salary", "class",
        "darkrp_modules", "player",
    )),
    ("staff", (
        "admin", "staff", "enforcer", "verify", "audit", "ban", "report",
        "moderat", "permission", "group",
    )),
    ("containment-site", (
        "breach", "contain", "scp", "facility", "alarm", "power",
        "environment", "event", "site", "eng", "nuke", "warhead", "zone",
    )),
    ("weapons-scps", ("weapon", "swep", "gun", "damage", "melee", "ammo")),
    ("ui", ("hud", "chat", "vgui", "derma", "menu", "ui", "fonts", "notify")),
    ("persistence", ("data", "sql", "save", "load", "mysql", "persist", "db")),
)

# --------------------------------------------------------------------------
# Secret / PII patterns
#
# Every entry is (name, compiled regex, group index holding the sensitive text).
# Order matters only for nicer reports.
# --------------------------------------------------------------------------

DISCORD_TOKEN = r"(?:mfa\.[A-Za-z0-9_-]{84}|[MN][A-Za-z0-9]{23}\.[A-Za-z0-9_-]{6}\.[A-Za-z0-9_-]{27,})"

# (name, regex, context-regex-or-None). A context regex must also match the
# same line; that keeps 32-hex material hashes out of the API-key bucket.
SECRET_PATTERNS = [
    ("discord_bot_token", re.compile(DISCORD_TOKEN), None),
    ("steam_web_api_key", re.compile(r"\b[0-9A-Fa-f]{32}\b"),
     re.compile(r"(?i)steam|api|key|token|webapi")),
    ("aws_access_key_id", re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"), None),
    ("jwt", re.compile(r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"), None),
    # NOTE: anchored patterns use `[ \t]*`, never `\s*`, or the match starts on
    # the previous line and the reported line number is wrong.
    ("rcon_password", re.compile(r"(?im)^[ \t]*(?:rcon_password|sv_rcon_password|sv_password)[ \t]+(\S+)"), None),
    ("mysql_connection", re.compile(
        r"(?is)mysqloo\.connect\s*\(\s*[\"'][^\"']*[\"']\s*,\s*[\"'][^\"']*[\"']\s*,\s*[\"']([^\"']{4,})[\"']"), None),
    ("db_password_key", re.compile(
        r"(?i)\b(?:db_?pass(?:word)?|mysql_?pass(?:word)?|database_?password)\b[ \t]*[:=][ \t]*[\"']?([^\s\"',;]{6,})"), None),
    # `pass = "..."` inside a host/user/database block. The context window is a
    # few lines, because the password line itself does not say "host".
    ("db_table_password", re.compile(
        r"(?im)^[ \t]*pass(?:word)?[ \t]*[:=][ \t]*[\"']([^\"']{6,})[\"']"),
     re.compile(r"(?i)\bhost\b|\buser\b|\bdatabase\b|\bmysql\b|\bsql\b")),
    ("generic_secret_assignment", re.compile(
        r"(?i)\b(?:api[_-]?key|apikey|secret[_-]?key|client[_-]?secret|access[_-]?token|"
        r"auth[_-]?token|bot[_-]?token|private[_-]?key|password|passwd|secret)\b"
        r"\s*[:=]\s*[\"']([^\"'\s]{8,})[\"']"), None),
    ("generic_secret_kv", re.compile(
        r"(?im)^[ \t]*[A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD|PWD)[A-Z0-9_]*"
        r"[ \t]*=[ \t]*(\S{8,})[ \t]*$"), None),
    ("steamid64", re.compile(r"\b7656119[0-9]{10}\b"), None),
    ("steamid_legacy", re.compile(r"\bSTEAM_[0-5]:[01]:[0-9]{1,10}\b"), None),
    ("email_address", re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"), None),
    ("bearer_token", re.compile(r"(?i)\bbearer\s+([A-Za-z0-9._\-]{20,})"), None),
    ("private_key_block", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |PGP )?PRIVATE KEY-----"), None),
    ("steam_api_key_cfg", re.compile(r"(?im)^[ \t]*(?:sv_license?key|steam_?api_?key|sv_steamapi)[ \t]+(\S+)"), None),
]

# IPv4 is handled separately because we must exclude private / loopback / CGNAT
# ranges -- those are not PII and flagging them would bury the real findings.
IPV4_RE = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")

# Values that are obviously documentation placeholders, not live secrets.
PLACEHOLDER_HINTS = (
    "changeme", "change_me", "yourpassword", "your_password", "your-password",
    "example", "placeholder", "redacted", "xxxx", "****", "<your", "${",
    "todo", "insert_", "put_your", "password_here", "0.0.0.0", "127.0.0.1",
)

# Values that look like code rather than a credential.
NON_SECRET_VALUES = (
    "true", "false", "nil", "null", "none", "table.", "string.", "os.",
    "print", "function", "getter", "setter", "args", "self",
)


def is_private_ip(ip: str) -> bool:
    """True for addresses that are not personal data: private, loopback,
    link-local, CGNAT, reserved, multicast, broadcast or 0.0.0.0."""
    try:
        parts = [int(p) for p in ip.split(".")]
    except ValueError:
        return True
    if len(parts) != 4 or any(p > 255 for p in parts):
        return True
    a, b = parts[0], parts[1]
    if a == 0 or a == 10 or a == 127:
        return True
    if a == 169 and b == 254:
        return True
    if a == 172 and 16 <= b <= 31:
        return True
    if a == 192 and b == 168:
        return True
    if a == 100 and 64 <= b <= 127:
        return True
    if a >= 224:                      # multicast / reserved / broadcast
        return True
    if a == 255 and all(p == 255 for p in parts):
        return True
    if ip in ("255.255.255.255", "1.1.1.1", "8.8.8.8", "8.8.4.4"):
        # Well-known public resolvers are infrastructure, not personal data.
        return True
    return False


def redact(value: str) -> str:
    """Render a secret as `prefix***<len>`. Never returns the full value."""
    if value is None:
        return "***"
    v = value.strip()
    if len(v) <= 2:
        return "***%d" % len(v)
    return "%s***%d" % (v[:2], len(v))


class Redactor:
    """Masks every known secret pattern inside arbitrary text.

    Used on free-form fields (addon titles, tags, agent names) so the report
    cannot leak a credential that happened to be typed into a manifest.
    """

    def mask(self, text):
        """Mask secret-looking tokens in arbitrary free text.

        Defence in depth for report fields (addon titles, tags, identifiers).
        Works line by line: these fields are never multi-line.
        """
        if not isinstance(text, str) or not text:
            return text
        lines = text.split("\n")
        for i, line in enumerate(lines):
            window = "\n".join(lines[max(0, i - 3): i + 3])
            for _name, rx, ctx in SECRET_PATTERNS:
                if ctx is not None and not ctx.search(window):
                    continue

                def _sub(m):
                    whole = m.group(0)
                    group = m.group(1) if m.groups() else whole
                    masked = "***%d" % len(group)
                    return (whole.replace(group, masked, 1)
                            if group and group in whole else masked)

                try:
                    line = rx.sub(_sub, line)
                except re.error:                  # pragma: no cover - defensive
                    continue
            lines[i] = line
        out = "\n".join(lines)
        return IPV4_RE.sub(
            lambda m: m.group(0) if is_private_ip(m.group(0)) else "***redacted-ip***",
            out,
        )


# --------------------------------------------------------------------------
# Lua / text source model
# --------------------------------------------------------------------------


class Source:
    """One readable text file plus cached line offsets."""

    __slots__ = ("path", "rel", "text", "lines", "offsets", "error")

    def __init__(self, path: str, rel: str, text: str, error: str | None = None):
        self.path = path
        self.rel = rel.replace("\\", "/")
        self.text = text or ""
        self.lines = self.text.splitlines()
        self.error = error
        # Byte offset of the start of every line, for offset -> line lookups.
        self.offsets = [0]
        for i, ch in enumerate(self.text):
            if ch == "\n":
                self.offsets.append(i + 1)

    def line_of(self, pos: int) -> int:
        """1-based line number containing character offset `pos`."""
        if pos <= 0:
            return 1
        return bisect.bisect_right(self.offsets, pos)

    def line_text(self, lineno: int) -> str:
        if 1 <= lineno <= len(self.lines):
            return self.lines[lineno - 1]
        return ""

    @property
    def lua_lines(self) -> int:
        """Rough non-blank, non-comment line count for LOC accounting."""
        n = 0
        for ln in self.lines:
            s = ln.strip()
            if not s or s.startswith("--"):
                continue
            n += 1
        return n


def looks_like_text(path: str, sample: bytes) -> bool:
    if b"\x00" in sample:
        return False
    if not sample:
        return True
    printable = sum(1 for b in sample if 9 <= b <= 13 or 32 <= b <= 126)
    return printable / len(sample) > 0.85


def read_source(path: str, rel: str, max_bytes: int):
    """Read a text file tolerantly. Returns (Source, skipped_reason) or (None, reason)."""
    try:
        size = os.path.getsize(path)
    except OSError as exc:
        return None, "stat failed: %s" % exc
    if size > max_bytes:
        return None, "larger than --max-file-bytes (%d)" % size
    try:
        with open(path, "rb") as fh:
            raw = fh.read(max_bytes + 1)
    except OSError as exc:
        return None, "unreadable: %s" % exc
    if len(raw) > max_bytes:
        return None, "larger than --max-file-bytes"
    if not looks_like_text(path, raw[:4096]):
        return None, "binary content"
    text = raw.decode("utf-8", errors="replace")
    return Source(path, rel, text), None


# --------------------------------------------------------------------------
# Regexes for behavioural detectors
# --------------------------------------------------------------------------

STR = r"[\"']([^\"'\r\n]{1,256})[\"']"   # a short quoted literal

RE_INCLUDE = re.compile(r"\binclude\s*\(?\s*" + STR)
RE_ADDCSLUA = re.compile(r"\bAddCSLuaFile\s*\(?\s*" + STR)
RE_HOOK_ADD = re.compile(
    r"\bhook\.Add\s*\(\s*" + STR + r"\s*,\s*(?:" + STR + r"|([A-Za-z_][\w.]*))?")
RE_NET_START = re.compile(r"\bnet\.Start\s*\(\s*" + STR)
RE_NET_REG = re.compile(r"\butil\.AddNetworkString\s*\(\s*" + STR)
RE_NET_RECV = re.compile(r"\bnet\.Receive\s*\(\s*" + STR)
RE_CONCMD = re.compile(r"\bconcommand\.Add\s*\(\s*" + STR)
RE_CONVAR = re.compile(r"\bCreateConVar\s*\(\s*" + STR)
RE_TIMER = re.compile(
    r"\btimer\.(Create|Simple)\s*\(\s*" + STR + r"\s*,\s*([0-9]+(?:\.[0-9]+)?)")
RE_SQL = re.compile(r"\bsql\.(Query|QueryRow|Begin|Commit|LastError)\s*\(")
RE_FILE_IO = re.compile(r"\bfile\.(Write|Read|Append|Open|Delete)\s*\(")
RE_DYNAMIC_CODE = re.compile(r"\b(RunString|CompileString|CompileFile|loadstring|loadfile|dofile)\s*\(")
RE_SETFENV = re.compile(r"\bsetfenv\s*\(")
RE_GLOBAL_INDEX = re.compile(r"\b_G\s*\[")
RE_TEAM_SETUP = re.compile(r"\bteam\.SetUp\s*\(\s*([0-9]{1,4})\s*,\s*" + STR)
RE_WORKSHOP = re.compile(r"\bresource\.AddWorkshop\s*\(\s*" + STR)
RE_REQUIRE = re.compile(r"\brequire\s*\(\s*" + STR)
RE_ASSET = re.compile(
    r"[\"']((?:models|materials|sound|particles|resource/fonts)/[^\"'\r\n]{2,200}?"
    r"\.(?:mdl|vmt|vtf|wav|mp3|ogg|pcf|ttf|otf|png|jpg))[\"']", re.I)
# Only unindented assignments count as globals; indented ones are table fields.
RE_GLOBAL_ASSIGN = re.compile(r"^([A-Z][A-Za-z0-9_]{1,40})\s*=(?!=)", re.M)
RE_NAMESPACE_USE = re.compile(r"\b([A-Z][A-Za-z0-9_]{2,40})\s*[.:]\s*[A-Za-z_]", re.M)

# Third-party / framework integrations we care about when planning migration.
INTEGRATION_SIGNS = {
    "darkrp": (r"\bDarkRP\.", r"(?i)darkrp"),
    "ulx": (r"\bULib\.|\bulx\b", r"(?i)\bulx\b"),
    "fadmin": (r"\bFAdmin\.", r"(?i)fadmin"),
    "serverguard": (r"\bServerGuard\.", r"(?i)serverguard"),
    "mysqloo": (r"\bmysqloo\b", r"(?i)mysqloo"),
    "sam": (r"\bSAM\.", r"(?i)\bsam\b"),
    "pac3": (r"\bpac\.", r"(?i)\bpac3?\b"),
    "wire": (r"\bWire\.", r"(?i)\bwiremod\b"),
    "cw2": (r"\bCW2?\.", r"(?i)\bcw2?\.?\b"),
    "m9k": (r"\bm9k\b", r"(?i)\bm9k\b"),
    "arc9": (r"\bARC9\b", r"(?i)\barc9\b"),
    "pointshop": (r"\bPS2?\b|\bpointshop\b", r"(?i)pointshop"),
    "simfphys": (r"\bsimfphys\b", r"(?i)simfphys"),
}

# Reads that a well-formed net.Receive payload handler would use.
NET_READ_RE = re.compile(
    r"\bnet\.Read(?:String|UInt|Int|Long|Float|Bool|Table|Entity|Vector|Angle|"
    r"Data|Double|VarInt|UInt64)\b")
NET_GUARD_RE = re.compile(
    r"\bIsValid\s*\(|\b#\s*\w+\s*[<>]=?\s*\d|\bmath\.Clamp\b|\btonumber\s*\(|\btype\s*\(")
PERM_GUARD_RE = re.compile(
    r"IsAdmin|IsSuperAdmin|hasPrivilege|IsUserGroup|SCPF\.Permissions|"
    r"ULib\.ucl|ServerGuard|FAdmin|IsListenServerHost|CanTarget")

# Console variables whose presence in a shareable config file matters. The
# value is never recorded, only the key and the reason.
RISKY_CFG_CONVARS = {
    "sv_allowcslua": "clients may run Lua on the server (cheat / backdoor vector)",
    "sv_allowupload": "clients may upload files (spray / file abuse)",
    "sv_downloadurl": "fastdl configured; check it is https and does not expose the server dir",
    "sv_lan": "LAN mode; Steam auth and some admin checks behave differently",
    "sv_password": "server password present in a shareable file",
    "rcon_password": "rcon password present in a shareable file",
    "sv_rcon_whitelist_address": "rcon whitelist points at a specific address",
    "sv_cheats": "sv_cheats enabled",
    "sv_region": "region hint",
}


# --------------------------------------------------------------------------
# Discovery
# --------------------------------------------------------------------------


def discover_addon_roots(root: str):
    """Locate the things that behave like separately-loadable addons.

    Returns a list of (kind, abs_dir, rel_dir). `kind` is 'addon' or 'gamemode'.
    """
    found = []
    addons_dir = os.path.join(root, "addons")
    if os.path.isdir(addons_dir):
        for entry in sorted(os.listdir(addons_dir)):
            full = os.path.join(addons_dir, entry)
            if os.path.isdir(full) and not os.path.islink(full) and entry not in SKIP_DIRS:
                found.append(("addon", full, "addons/" + entry))

    gm_dir = os.path.join(root, "gamemodes")
    if os.path.isdir(gm_dir):
        for entry in sorted(os.listdir(gm_dir)):
            full = os.path.join(gm_dir, entry)
            if os.path.isdir(full) and not os.path.islink(full) and entry not in SKIP_DIRS:
                found.append(("gamemode", full, "gamemodes/" + entry))

    # The user may have pointed straight at one addon (has lua/ or addon.json).
    if not found and (os.path.isdir(os.path.join(root, "lua"))
                      or os.path.isfile(os.path.join(root, "addon.json"))
                      or os.path.isfile(os.path.join(root, "addon.txt"))):
        # The scan root itself is the addon; "." keeps every relative path owned.
        found.append(("addon", root, "."))

    return found


def lua_roots(root: str, addon_roots):
    """Directories that behave like `garrysmod/lua` for include() resolution."""
    bases = []
    seen = set()

    def add(p):
        try:
            rp = os.path.realpath(p)
        except OSError:
            return
        if rp in seen or not os.path.isdir(rp):
            return
        seen.add(rp)
        bases.append(p)

    add(os.path.join(root, "lua"))
    for _kind, full, _rel in addon_roots:
        add(os.path.join(full, "lua"))
        add(os.path.join(full, "gamemode"))          # legacy gamemode layout
    # Depth-sorted so shallower roots win ties deterministically.
    bases.sort(key=lambda p: (p.count(os.sep), p))
    return bases


# --------------------------------------------------------------------------
# The scanner
# --------------------------------------------------------------------------


class Recon:
    def __init__(self, root, outdir, max_file_bytes=2 * 1024 * 1024,
                 owner=None, include_redacted_line=False, display_root=None):
        self.root = os.path.abspath(root)
        # For a dedicated-server layout we scan <root>/garrysmod but still report
        # the folder the user pointed at.
        self.display_root = os.path.abspath(display_root or self.root)
        self.outdir = outdir
        self.max_file_bytes = max_file_bytes
        self.owner = (owner or "").strip().lower()
        self.include_redacted_line = include_redacted_line
        self.redactor = Redactor()
        self._secret_keys = set()

        self.errors = []
        self.sources = []                 # list[Source] (readable text)
        self.lua_sources = []             # list[Source] with .lua
        self.skipped = []                 # list[(rel, reason)]
        self.binary_files = []            # list[(rel, size)]
        self.all_files = []               # list[(rel, size)]
        self.addon_roots = []
        self.lua_roots = []

        # findings
        self.includes = []
        self.hooks = []
        self.net_strings = []
        self.net_receives = []
        self.concommands = []
        self.convars = []
        self.sql = []
        self.file_io = []
        self.risky = []
        self.secrets = []
        self.assets = []
        self.timers = []
        self.teams = []
        self.workshop_ids = []
        self.integrations = defaultdict(list)
        self.globals_by_file = defaultdict(set)

        self.addons = []
        self.dead_code = []
        self.duplicates = {}
        self.coupling = []
        self.feature_inventory = defaultdict(lambda: {"files": 0, "lua_lines": 0, "examples": []})

    # -- walking -----------------------------------------------------------

    def walk(self):
        root_real = os.path.realpath(self.root)
        for cur, dirs, files in os.walk(self.root, followlinks=False):
            # Never escape the root through a symlinked directory.
            dirs[:] = sorted(
                d for d in dirs
                if d not in SKIP_DIRS
                and not os.path.islink(os.path.join(cur, d))
                and self._inside(root_real, os.path.realpath(os.path.join(cur, d)))
            )
            for name in sorted(files):
                full = os.path.join(cur, name)
                rel = os.path.relpath(full, self.root).replace("\\", "/")
                try:
                    st = os.stat(full)
                except OSError as exc:
                    self.errors.append({"file": rel,
                                        "error": self._scrub("stat: %s" % exc)})
                    continue
                if os.path.islink(full):
                    # Record but never read: a link may point outside the tree.
                    self.skipped.append((rel, "symlink (not followed)"))
                    continue
                self.all_files.append((rel, st.st_size))
                ext = os.path.splitext(name)[1].lower()
                if ext in BINARY_EXT:
                    self.binary_files.append((rel, st.st_size))
                    continue
                if ext and ext not in TEXT_EXT:
                    with open(full, "rb") as fh:
                        head = fh.read(2048)
                    if not looks_like_text(full, head):
                        self.binary_files.append((rel, st.st_size))
                        continue
                src, reason = read_source(full, rel, self.max_file_bytes)
                if src is None:
                    self.skipped.append((rel, self._scrub(reason)))
                    continue
                self.sources.append(src)
                if ext == LUA_EXT:
                    self.lua_sources.append(src)

    @staticmethod
    def _inside(root_real, target_real):
        return target_real == root_real or target_real.startswith(root_real + os.sep)

    def _scrub(self, text):
        """Replace the absolute reference path with a placeholder.

        OS error strings (e.g. "Permission denied: C:\\Users\\Nick\\...") would
        otherwise put a username into a "sanitised" report.
        """
        if not isinstance(text, str) or not text:
            return text
        for needle in {self.display_root, os.path.realpath(self.display_root),
                       self.display_root.replace("\\", "/"),
                       self.root, os.path.realpath(self.root),
                       self.root.replace("\\", "/")}:
            if needle and len(needle) > 1:
                text = text.replace(needle, "<reference>")
        return text

    # -- analysis ----------------------------------------------------------

    def analyse(self):
        self.addon_roots = discover_addon_roots(self.root)
        self.lua_roots = lua_roots(self.root, self.addon_roots)
        self._build_addon_table()
        self._detect_integrations()
        for src in self.sources:
            if src.rel.lower().endswith(LUA_EXT):
                self._scan_lua(src)
            if src.rel.lower().endswith((".cfg", ".txt", ".ini", ".env", ".json", ".vdf", ".kv")):
                self._scan_cfg(src)
            self._scan_secrets(src)
        self._resolve_includes()
        self._dead_code()
        self._duplicates()
        self._coupling()
        self._feature_inventory()

    # ---- addon table / classification

    def _build_addon_table(self):
        per_addon = {}
        for kind, full, rel in self.addon_roots:
            per_addon[rel] = {
                "path": rel,
                "kind": kind,
                "name": os.path.basename(full.rstrip(os.sep)),
                "classification": "unknown",
                "evidence": [],
                "file_count": 0,
                "lua_files": 0,
                "lua_lines": 0,
                "addon_json": {},
                "workshop_ids": [],
            }

        # Files that live outside every addon (cfg/, data/, maps/, loose Lua)
        # need a home too, otherwise their counts vanish and the owner lookup
        # raises. When the scan root *is* an addon, discover_addon_roots already
        # registered it as "." and this block is skipped.
        if "." not in per_addon:
            per_addon["."] = {
                "path": ".", "kind": "server-root",
                "name": "(server root)",
                "classification": "unknown",
                "evidence": ["files outside addons/ (cfg, data, maps, loose lua)"],
                "file_count": 0, "lua_files": 0, "lua_lines": 0,
                "addon_json": {}, "workshop_ids": [],
            }

        def owner_of(rel):
            best = None
            for key in per_addon:
                if key == ".":
                    continue
                if rel == key or rel.startswith(key + "/"):
                    if best is None or len(key) > len(best):
                        best = key
            return best if best is not None else "."

        for rel, _size in self.all_files:
            key = owner_of(rel)
            per_addon[key]["file_count"] += 1
        for src in self.lua_sources:
            key = owner_of(src.rel)
            per_addon[key]["lua_files"] += 1
            per_addon[key]["lua_lines"] += src.lua_lines

        # addon.json / addon.txt metadata
        for key, info in per_addon.items():
            base = self.root if key == "." else os.path.join(self.root, key.replace("/", os.sep))
            for fname in ("addon.json", "addon.txt"):
                fp = os.path.join(base, fname)
                if not os.path.isfile(fp):
                    continue
                meta = self._read_addon_meta(fp, fname)
                if meta:
                    info["addon_json"] = meta
                    wid = meta.get("workshopid") or meta.get("id")
                    if wid and str(wid).isdigit():
                        info["workshop_ids"].append(str(wid))
                break

        # Drop buckets that own no files at all.
        per_addon = {k: v for k, v in per_addon.items() if v["file_count"] or v["lua_files"]}

        for info in per_addon.values():
            self._classify(info)

        self.addons = sorted(per_addon.values(), key=lambda a: a["path"])
        self._addon_owner_of = owner_of

    def _read_addon_meta(self, fp, fname):
        try:
            with open(fp, "rb") as fh:
                raw = fh.read(min(256 * 1024, self.max_file_bytes))
        except OSError as exc:
            self.errors.append({"file": os.path.basename(fp), "error": str(exc)})
            return {}
        text = raw.decode("utf-8", errors="replace")
        meta = {}
        if fname.endswith(".json"):
            try:
                data = json.loads(text)
                if isinstance(data, dict):
                    for k in ("title", "name", "type", "tags", "author",
                              "workshopid", "id", "description"):
                        if k in data:
                            v = data[k]
                            if isinstance(v, list):
                                v = [str(x) for x in v][:12]
                            meta[k] = v
            except (json.JSONDecodeError, ValueError) as exc:
                self.errors.append({"file": os.path.basename(fp),
                                    "error": "addon.json parse: %s" % exc})
        else:
            meta["raw_format"] = "addon.txt"
            m = re.search(r"[\"']name[\"']\s+[\"']([^\"']{1,120})[\"']", text, re.I)
            if m:
                meta["title"] = m.group(1)
        # Strip the free-text description: it is the field most likely to hold
        # a contact address or invite link, and we do not need it.
        meta.pop("description", None)
        return meta

    def _classify(self, info):
        name = info["name"].lower()
        path = info["path"].lower()
        ev = []
        cls = None

        if info["kind"] == "gamemode":
            cls = "gamemode"
            ev.append("lives under gamemodes/ (a gamemode, not an addon)")

        # 0. everything outside addons/: cfg, data, maps, loose scripts
        if cls is None and info["kind"] == "server-root":
            if info["lua_files"] == 0:
                cls = "server-data"
                ev.append("no Lua outside addons/ (configuration, data or assets only)")
            else:
                cls = "unknown"
                ev.append("loose Lua outside addons/; check how it is loaded")

        # 1. DarkRP customisation (checked before vendors: 'darkrp' is a vendor name)
        if cls is None and ("darkrp" in name or "darkrp" in path):
            if "override" in name or "override" in path:
                cls = "darkrp-override"
                ev.append("name/path contains both 'darkrp' and 'override'")
            else:
                cls = "darkrp-modification"
                ev.append("name/path contains 'darkrp'")
            if any("darkrp_modules" in s.rel.lower() for s in self.lua_sources):
                ev.append("tree contains lua/darkrp_modules/ (DarkRP module contract)")

        # 2. third-party evidence
        if cls is None:
            if info["workshop_ids"]:
                cls = "third-party"
                ev.append("declares a workshop id in addon metadata")
            elif any(re.search(r"(^|[_-])" + re.escape(v) + r"($|[_-])", name)
                     for v in KNOWN_VENDORS) and not self._owner_matches(name):
                cls = "third-party"
                ev.append("folder name matches a known public addon/vendor")
            elif self.owner and self._author(info) and not self._author(info).startswith(self.owner) \
                    and not self._owner_matches(name):
                cls = "third-party"
                ev.append("addon metadata author does not match --owner")

        # 3. asset/config-only addons
        if cls is None and info["lua_files"] == 0:
            cls = "server-data"
            ev.append("contains no Lua files (assets, config or data only)")

        if cls is None:
            cls = "custom"
            ev.append("contains Lua and no third-party or DarkRP marker")

        info["classification"] = cls
        info["evidence"] = ev

    def _author(self, info):
        return str(info.get("addon_json", {}).get("author", "")).strip().lower()

    def _owner_matches(self, name):
        if not self.owner:
            return False
        return self.owner in name or name in self.owner

    # ---- integrations

    def _detect_integrations(self):
        for src in self.sources:
            for name, patterns in INTEGRATION_SIGNS.items():
                for pat in patterns:
                    m = re.search(pat, src.text)
                    if m:
                        self.integrations[name].append(
                            {"file": src.rel, "line": src.line_of(m.start())})
                        break
        # Folder names are weak but useful evidence for a vendor addon.
        for info in self.addons:
            low = info["name"].lower()
            for name in INTEGRATION_SIGNS:
                if re.search(r"(^|[_-])" + re.escape(name) + r"($|[_-])", low):
                    self.integrations[name].append(
                        {"file": info["path"], "line": 0})

    # ---- Lua scanning

    def _scan_lua(self, src: Source):
        for m in RE_INCLUDE.finditer(src.text):
            target = m.group(1)
            self.includes.append({
                "file": src.rel, "line": src.line_of(m.start()),
                "plane": "include", "target": target,
                "resolved": None, "note": "",
            })
        for m in RE_ADDCSLUA.finditer(src.text):
            self.includes.append({
                "file": src.rel, "line": src.line_of(m.start()),
                "plane": "AddCSLuaFile", "target": m.group(1),
                "resolved": None, "note": "",
            })
        # require() loads lua/includes/modules/<name>.lua; counting it keeps
        # genuinely-used modules out of the orphan list.
        for m in RE_REQUIRE.finditer(src.text):
            self.includes.append({
                "file": src.rel, "line": src.line_of(m.start()),
                "plane": "require", "target": m.group(1),
                "resolved": None, "note": "",
            })

        for m in RE_HOOK_ADD.finditer(src.text):
            # group 1 = hook name, group 2 = identifier literal, group 3 = bare identifier
            ident = m.group(2) or m.group(3) or ""
            self.hooks.append({"file": src.rel, "line": src.line_of(m.start()),
                               "name": m.group(1), "identifier": ident})

        for m in RE_NET_REG.finditer(src.text):
            self.net_strings.append({"file": src.rel, "line": src.line_of(m.start()),
                                     "name": m.group(1), "origin": "util.AddNetworkString"})
        for m in RE_NET_START.finditer(src.text):
            self.net_strings.append({"file": src.rel, "line": src.line_of(m.start()),
                                     "name": m.group(1), "origin": "net.Start"})
        for m in RE_NET_RECV.finditer(src.text):
            line = src.line_of(m.start())
            self.net_receives.append({"file": src.rel, "line": line, "name": m.group(1)})
            self.net_strings.append({"file": src.rel, "line": line,
                                     "name": m.group(1), "origin": "net.Receive"})
            self._check_net_receive(src, line, m.group(1))

        for m in RE_CONCMD.finditer(src.text):
            line = src.line_of(m.start())
            self.concommands.append({"file": src.rel, "line": line, "name": m.group(1)})
            self._check_concommand_guard(src, line, m.group(1))

        for m in RE_CONVAR.finditer(src.text):
            self.convars.append({"file": src.rel, "line": src.line_of(m.start()),
                                 "name": m.group(1)})

        for m in RE_TIMER.finditer(src.text):
            kind, tname, interval = m.group(1), m.group(2), m.group(3)
            self.timers.append({"file": src.rel, "line": src.line_of(m.start()),
                                "name": tname, "interval": float(interval), "kind": kind})
            if kind == "Create" and float(interval) <= 0.0:
                self.risky.append({"file": src.rel, "line": src.line_of(m.start()),
                                   "rule": "timer_zero_interval",
                                   "detail": "timer.Create with interval 0 runs every tick"})

        for m in RE_SQL.finditer(src.text):
            op = m.group(1)
            line = src.line_of(m.start())
            snippet = src.text[m.start():m.start() + 600]
            self.sql.append({"file": src.rel, "line": line, "operation": op,
                             "concatenated": ".." in snippet})
            if op in ("Query", "QueryRow") and ".." in snippet:
                self.risky.append({"file": src.rel, "line": line,
                                   "rule": "sql_string_concat",
                                   "detail": "SQL built with .. concatenation; verify every value is escaped/coerced"})

        for m in RE_FILE_IO.finditer(src.text):
            self.file_io.append({"file": src.rel, "line": src.line_of(m.start()),
                                 "operation": m.group(1)})

        for m in RE_DYNAMIC_CODE.finditer(src.text):
            self.risky.append({"file": src.rel, "line": src.line_of(m.start()),
                               "rule": "dynamic_code",
                               "detail": "%s() executes code from a runtime string" % m.group(1)})
        for m in RE_SETFENV.finditer(src.text):
            self.risky.append({"file": src.rel, "line": src.line_of(m.start()),
                               "rule": "setfenv",
                               "detail": "setfenv sandboxing is easy to get wrong"})
        for m in RE_GLOBAL_INDEX.finditer(src.text):
            self.risky.append({"file": src.rel, "line": src.line_of(m.start()),
                               "rule": "global_index_write",
                               "detail": "_G[...] access hides dependencies and can clobber globals"})

        for m in RE_TEAM_SETUP.finditer(src.text):
            self.teams.append({"file": src.rel, "line": src.line_of(m.start()),
                               "team_id": m.group(1), "name": m.group(2)})

        for m in RE_WORKSHOP.finditer(src.text):
            self.workshop_ids.append({"file": src.rel, "line": src.line_of(m.start()),
                                      "id": m.group(1)})

        for m in RE_ASSET.finditer(src.text):
            self.assets.append({"file": src.rel, "line": src.line_of(m.start()),
                                "path": m.group(1)})

        for m in RE_GLOBAL_ASSIGN.finditer(src.text):
            self.globals_by_file[src.rel].add(m.group(1))

    def _check_net_receive(self, src: Source, line: int, name: str):
        """A net.Receive handler with no reads and no player validation in the
        next ~40 lines is a red flag: data arrives unchecked."""
        window = "\n".join(src.lines[line - 1: line + 40])
        if not NET_READ_RE.search(window):
            self.risky.append({
                "file": src.rel, "line": line, "rule": "net_receive_no_reads",
                "detail": "net.Receive('%s') has no net.Read* within 40 lines; "
                          "payload type/length are unvalidated" % name})
        elif not NET_GUARD_RE.search(window):
            self.risky.append({
                "file": src.rel, "line": line, "rule": "net_receive_no_validation",
                "detail": "net.Receive('%s') reads data but shows no IsValid/range/type check" % name})

    def _check_concommand_guard(self, src: Source, line: int, name: str):
        window = "\n".join(src.lines[line - 1: line + 60])
        if not PERM_GUARD_RE.search(window):
            self.risky.append({
                "file": src.rel, "line": line, "rule": "concommand_no_permission_check",
                "detail": "concommand '%s' has no visible admin/permission gate nearby" % name})

    # ---- cfg / convar scanning (values never emitted for watched convars)

    def _scan_cfg(self, src: Source):
        low = src.rel.lower()
        if not low.endswith((".cfg", ".txt", ".ini", ".env", ".vdf", ".kv")):
            return
        for i, raw_line in enumerate(src.lines, start=1):
            line = raw_line.strip()
            if not line or line.startswith(("//", "#", ";", "--")):
                continue
            # `key "value"`, `key value`, or inside an exec block.
            m = re.match(r'^"?([A-Za-z0-9_]+)"?\s+"?([^"]*)"?$', line)
            if not m:
                continue
            key = m.group(1).lower()
            if key not in RISKY_CFG_CONVARS:
                continue
            detail = RISKY_CFG_CONVARS[key]
            if key == "sv_downloadurl" and m.group(2).lower().startswith("http://"):
                detail = "fastdl is plaintext http:// (downgrade/MITM risk)"
            # Never store the value: only the key and the reason.
            self.risky.append({"file": src.rel, "line": i,
                               "rule": "cfg_" + key, "detail": detail})

    # ---- secrets

    def _context_window(self, src: Source, line: int, before: int = 3, after: int = 2) -> str:
        lo = max(0, line - 1 - before)
        hi = min(len(src.lines), line + after)
        return "\n".join(src.lines[lo:hi])

    def _add_secret(self, src: Source, line: int, pattern: str, value: str) -> None:
        """Record one finding, deduplicated so a value caught by two patterns
        is not reported twice."""
        key = (src.rel, line, redact(value))
        if key in self._secret_keys:
            return
        self._secret_keys.add(key)
        entry = {
            "file": src.rel,
            "line": line,
            "pattern": pattern,
            "redacted": redact(value),
        }
        if self.include_redacted_line:
            entry["line_template"] = self._masked_line(src.line_text(line), value)
        self.secrets.append(entry)

    def _scan_secrets(self, src: Source):
        text = src.text
        for name, rx, ctx in SECRET_PATTERNS:
            for m in rx.finditer(text):
                line = src.line_of(m.start())
                if ctx is not None and not ctx.search(
                        self._context_window(src, line)):
                    continue
                value = m.group(m.lastindex or 0) if m.groups() else m.group(0)
                if not value:
                    value = m.group(0)
                value = value.strip().strip("\"'")
                if len(value) < 6:
                    continue
                low = value.lower()
                if any(h in low for h in PLACEHOLDER_HINTS):
                    continue
                if low in NON_SECRET_VALUES:
                    continue
                if name in ("steam_web_api_key", "generic_secret_kv") and \
                        re.fullmatch(r"[0]+", low):
                    continue
                if name == "email_address" and low.endswith(
                        ("@example.com", "@example.org", "@test.com", "@localhost")):
                    continue
                self._add_secret(src, line, name, value)

        # Public IPv4 addresses only; private ranges are infrastructure noise.
        for m in IPV4_RE.finditer(text):
            ip = m.group(0)
            if is_private_ip(ip):
                continue
            self._add_secret(src, src.line_of(m.start()), "public_ipv4", ip)

        # SQL dumps: presence alone is the finding. Never include a row.
        if src.rel.lower().endswith(".sql"):
            n = len(re.findall(r"(?im)^\s*INSERT\s+INTO\b", text))
            if n:
                # `redacted` stays in the uniform `prefix***length` shape; the
                # pattern name carries the meaning.
                self.secrets.append({
                    "file": src.rel, "line": 1, "pattern": "sql_dump_rows",
                    "redacted": "***%d" % n,
                })

    def _masked_line(self, line: str, value: str) -> str:
        """Opt-in: render the line with every secret-looking token masked.

        This preserves the *shape* (key name, quoting) so the owner can locate
        the line, while keeping the value out of the output.
        """
        out = line
        if value:
            out = out.replace(value, "***")
        # Mask anything else on the line that our patterns would catch.
        for _name, rx, _ctx in SECRET_PATTERNS:
            out = rx.sub("***", out)
        out = IPV4_RE.sub(
            lambda m: m.group(0) if is_private_ip(m.group(0)) else "***",
            out)
        out = out.strip()
        return out[:160]

    # ---- include graph

    def _resolve_includes(self):
        # Lower-cased relative path -> real relative path, for case-insensitive
        # fallback (Windows-authored servers routinely have case mismatches).
        lower_map = {}
        for src in self.sources:
            lower_map.setdefault(src.rel.lower(), src.rel)
        # basename -> rel paths, so the last-resort suffix match stays O(1) per
        # include instead of scanning every file on a 10k-file tree.
        self._by_basename = defaultdict(list)
        for rel in lower_map.values():
            self._by_basename[os.path.basename(rel).lower()].append(rel)

        for inc in self.includes:
            target = inc["target"]
            if not target:
                inc["resolved"] = True
                inc["note"] = "no-argument call: refers to the current file"
                continue
            if inc["plane"] == "require":
                cand = self._resolve_require(target, lower_map)
                inc["resolved"] = bool(cand)
                inc["resolved_path"] = cand[0] if cand else ""
                inc["note"] = cand[1] if cand else "no lua/includes/modules/<name>.lua found"
                continue
            cand = self._resolve_one(inc["file"], target, lower_map)
            if cand:
                inc["resolved"] = True
                inc["resolved_path"] = cand[0]
                inc["note"] = cand[1]
            else:
                inc["resolved"] = False
                inc["note"] = "not found under any lua/ root"

    def _resolve_one(self, from_rel, target, lower_map):
        raw = target.replace("\\", "/").strip()
        variants = [raw]
        if not raw.lower().endswith(".lua"):
            variants.append(raw + ".lua")
        from_dir = os.path.dirname(from_rel).replace("\\", "/")

        for v in variants:
            # Relative to the calling file (GMod supports "./" and "../").
            if v.startswith("./") or v.startswith("../"):
                rel = os.path.normpath(os.path.join(from_dir, v)).replace("\\", "/")
                if rel in lower_map:
                    return lower_map[rel], ""
                if rel.lower() in lower_map:
                    return lower_map[rel.lower()], "case mismatch"
                continue
            # lua-root relative (the normal GMod rule).
            cleaned = v.lstrip("/")
            if cleaned.lower().startswith("lua/"):
                cleaned = cleaned[4:]
            for base in self.lua_roots:
                base_rel = os.path.relpath(base, self.root).replace("\\", "/")
                rel = (base_rel + "/" + cleaned).replace("//", "/")
                if rel in lower_map:
                    return lower_map[rel], ""
                if rel.lower() in lower_map:
                    return lower_map[rel.lower()], "case mismatch"

        # Last resort: a unique file elsewhere whose path ends with this target.
        # Only files with the same basename can possibly match.
        for v in variants:
            needle = "/" + v.lstrip("/")
            matches = [r for r in self._by_basename.get(os.path.basename(v).lower(), ())
                       if r.endswith(needle)]
            if len(matches) == 1:
                return matches[0], "matched by path suffix"
        return None

    def _resolve_require(self, name, lower_map):
        """require('x') -> lua/includes/modules/x.lua or .../x/init.lua."""
        clean = name.replace("\\", "/").strip().lstrip("/")
        if clean.lower().endswith(".lua"):
            clean = clean[:-4]
        for base in self.lua_roots:
            base_rel = os.path.relpath(base, self.root).replace("\\", "/")
            for suffix in ("/includes/modules/" + clean + ".lua",
                           "/includes/modules/" + clean + "/init.lua"):
                rel = (base_rel + suffix).replace("//", "/")
                if rel in lower_map:
                    return lower_map[rel], ""
                if rel.lower() in lower_map:
                    return lower_map[rel.lower()], "case mismatch"
        return None

    def _dead_code(self):
        included = set()
        for inc in self.includes:
            if inc.get("resolved") and inc.get("resolved_path"):
                included.add(inc["resolved_path"])
        for src in self.lua_sources:
            if src.rel in included:
                continue
            if any(p.search(src.rel) for p in AUTOLOAD_PATTERNS):
                continue
            self.dead_code.append({
                "file": src.rel,
                "lua_lines": src.lua_lines,
                "note": "not reached by include()/AddCSLuaFile() and not engine-autoloaded; "
                        "may be loaded by dofile/loadfile or a dynamic name -- verify",
            })

    def _duplicates(self):
        basenames = defaultdict(list)
        for src in self.lua_sources:
            basenames[os.path.basename(src.rel).lower()].append(src.rel)
        self.duplicates["same_basename"] = [
            {"basename": k, "files": sorted(v)}
            for k, v in sorted(basenames.items()) if len(v) > 1
        ]

        hooks = defaultdict(list)
        for h in self.hooks:
            if h["identifier"]:
                hooks[(h["name"], h["identifier"])].append(
                    "%s:%d" % (h["file"], h["line"]))
        self.duplicates["same_hook_identifier"] = [
            {"hook": k[0], "identifier": k[1], "locations": sorted(v)}
            for k, v in sorted(hooks.items()) if len(v) > 1
        ]

        nets = defaultdict(set)
        for n in self.net_strings:
            nets[n["name"]].add(n["origin"])
        self.duplicates["net_string_registered_twice"] = [
            {"name": k, "origins": sorted(v)}
            for k, v in sorted(nets.items())
            if "util.AddNetworkString" in v and len(
                [o for o in v if o == "util.AddNetworkString"]) > 1
        ]

        cmds = defaultdict(list)
        for c in self.concommands:
            cmds[c["name"]].append("%s:%d" % (c["file"], c["line"]))
        self.duplicates["concommand_defined_twice"] = [
            {"name": k, "locations": sorted(v)}
            for k, v in sorted(cmds.items()) if len(v) > 1
        ]

    def _coupling(self):
        owner = getattr(self, "_addon_owner_of", lambda rel: ".")
        # Cross-addon include edges.
        edges = defaultdict(set)
        for inc in self.includes:
            if not inc.get("resolved_path"):
                continue
            a, b = owner(inc["file"]), owner(inc["resolved_path"])
            if a != b:
                edges[(a, b)].add(inc["target"])
        for (a, b), targets in sorted(edges.items()):
            self.coupling.append({
                "from_addon": a, "to_addon": b,
                "reason": "include", "examples": sorted(targets)[:8],
            })

        # Global namespace use across addon boundaries: if addon A defines a
        # global and addon B references it, they are coupled through _G.
        defined = defaultdict(set)
        for rel, names in self.globals_by_file.items():
            defined[owner(rel)].update(names)
        referenced = defaultdict(set)
        for src in self.lua_sources:
            for m in RE_NAMESPACE_USE.finditer(src.text):
                referenced[owner(src.rel)].add(m.group(1))
        for a in sorted(referenced):
            for b in sorted(defined):
                if a == b:
                    continue
                shared = referenced[a] & defined[b]
                if shared:
                    self.coupling.append({
                        "from_addon": a, "to_addon": b, "reason": "shared_global",
                        "examples": sorted(shared)[:8],
                    })

    def _feature_inventory(self):
        for src in self.lua_sources:
            hay = src.rel.lower()
            scores = Counter()
            for bucket, keys in FEATURE_BUCKETS:
                for k in keys:
                    if k in hay:
                        scores[bucket] += 3
            # Secondary signal from content, weighted lower. Only the head of the
            # file is scanned so huge trees stay fast.
            low_text = src.text[:4096].lower()
            for bucket, keys in FEATURE_BUCKETS:
                for k in keys:
                    if k in low_text:
                        scores[bucket] += 1
            bucket = scores.most_common(1)[0][0] if scores else "unclassified"
            entry = self.feature_inventory[bucket]
            entry["files"] += 1
            entry["lua_lines"] += src.lua_lines
            if len(entry["examples"]) < 6:
                entry["examples"].append(src.rel)

    # -- summaries ---------------------------------------------------------

    def counts(self):
        return {
            "files_total": len(self.all_files),
            "files_read": len(self.sources),
            "files_skipped": len(self.skipped),
            "binary_files": len(self.binary_files),
            "lua_files": len(self.lua_sources),
            "lua_lines": sum(s.lua_lines for s in self.lua_sources),
            "addons": len(self.addons),
            "includes": len(self.includes),
            "unresolved_includes": sum(1 for i in self.includes if i["resolved"] is False),
            "hooks": len(self.hooks),
            "net_strings": len(set(n["name"] for n in self.net_strings)),
            "net_receives": len(self.net_receives),
            "concommands": len(self.concommands),
            "convars": len(self.convars),
            "sql_calls": len(self.sql),
            "file_io_calls": len(self.file_io),
            "timers": len(self.timers),
            "teams": len(self.teams),
            "asset_references": len(self.assets),
            "dead_code_candidates": len(self.dead_code),
            "risky_findings": len(self.risky),
            "secret_findings": len(self.secrets),
            "workshop_ids": len(set(w["id"] for w in self.workshop_ids)),
            "errors": len(self.errors),
        }

    def detected_frameworks(self):
        out = []
        for name, hits in sorted(self.integrations.items()):
            if hits:
                out.append({"name": name, "evidence": hits[:5], "hit_count": len(hits)})
        return out

    def is_gmod_tree(self):
        if self.addon_roots:
            return True
        markers = ("lua/autorun", "addon.json", "addon.txt", "gamemodes/", "addons/")
        rels = [r for r, _ in self.all_files]
        return any(any(m in r for m in markers) for r in rels)

    # -- serialisation -----------------------------------------------------

    def inventory(self):
        c = self.counts()
        inv = {
            "schema_version": SCHEMA_VERSION,
            "tool_version": TOOL_VERSION,
            "root_basename": os.path.basename(self.display_root) or "root",
            "generated_utc": datetime.datetime.now(datetime.timezone.utc)
                             .strftime("%Y-%m-%dT%H:%M:%SZ"),
            "counts": c,
            "frameworks": self.detected_frameworks(),
            "addons": [
                {
                    "path": a["path"],
                    "name": a["name"],
                    "kind": a["kind"],
                    "classification": a["classification"],
                    "evidence": a["evidence"],
                    "file_count": a["file_count"],
                    "lua_files": a["lua_files"],
                    "lua_lines": a["lua_lines"],
                    "workshop_ids": a["workshop_ids"],
                    "metadata": a["addon_json"],
                }
                for a in self.addons
            ],
            "includes": [
                {
                    "file": i["file"], "line": i["line"], "plane": i["plane"],
                    "target": i["target"], "resolved": i["resolved"],
                    "resolved_path": i.get("resolved_path", ""),
                    "note": i.get("note", ""),
                }
                for i in self.includes
            ],
            "unresolved": [
                {"file": i["file"], "line": i["line"], "target": i["target"],
                 "plane": i["plane"], "note": i.get("note", "")}
                for i in self.includes if i["resolved"] is False
            ],
            "dead_code": self.dead_code,
            "duplicates": self.duplicates,
            "coupling": self.coupling,
            "hooks": self.hooks,
            "net_strings": self.net_strings,
            "concommands": self.concommands,
            "convars": self.convars,
            "sql": self.sql,
            "file_io": self.file_io,
            "timers": self.timers,
            "teams": self.teams,
            "risky": self.risky,
            "secrets": sorted(self.secrets,
                               key=lambda s: (s["file"], s["line"], s["pattern"])),
            "assets": self.assets,
            "workshop_references": self.workshop_ids,
            "feature_inventory": {k: v for k, v in sorted(self.feature_inventory.items())},
            "skipped_files": [{"file": f, "reason": self._scrub(r)} for f, r in self.skipped],
            "binary_files": [{"file": f, "size": s} for f, s in self.binary_files],
            "errors": [{"file": e.get("file", "?"),
                        "error": self._scrub(e.get("error", ""))} for e in self.errors],
        }
        return inv


# --------------------------------------------------------------------------
# Markdown report
# --------------------------------------------------------------------------


def _cell(s):
    return str(s).replace("|", "\\|").replace("\n", " ")[:180]


def _safe(s, redactor):
    return _cell(redactor.mask(str(s)))


def render_markdown(inv, redactor):
    c = inv["counts"]
    lines = []
    A = lines.append

    A("# Garry's Mod reference reconnaissance")
    A("")
    A("Generated by `tools/recon.py` %s on %s." % (inv["tool_version"], inv["generated_utc"]))
    A("")
    A("Source tree: `%s` (basename only; full paths are deliberately not recorded)."
      % inv["root_basename"])
    A("")
    A("> **Sanitised output.** Secret and personal-data findings appear as")
    A("> `prefix***length` only. Read `SANITIZATION.md` before sharing.")
    A("")

    A("## 1. Summary")
    A("")
    A("| Metric | Count |")
    A("| --- | ---: |")
    for key in ("files_total", "files_read", "files_skipped", "binary_files",
                "lua_files", "lua_lines", "addons", "includes", "unresolved_includes",
                "hooks", "net_strings", "net_receives", "concommands", "convars",
                "sql_calls", "file_io_calls", "timers", "teams", "asset_references",
                "dead_code_candidates", "risky_findings", "secret_findings",
                "workshop_ids", "errors"):
        A("| %s | %d |" % (key, c[key]))
    A("")

    A("## 2. Addons and classification")
    A("")
    if not inv["addons"]:
        A("_No addon directories found._")
    else:
        A("| Path | Kind | Classification | Lua files | Lua lines | Evidence |")
        A("| --- | --- | --- | ---: | ---: | --- |")
        for a in inv["addons"]:
            A("| `%s` | %s | **%s** | %d | %d | %s |" % (
                _safe(a["path"], redactor), a["kind"], a["classification"],
                a["lua_files"], a["lua_lines"],
                _safe("; ".join(a["evidence"]), redactor)))
    A("")
    A("Classification legend: `custom` (local Lua, no third-party marker), "
      "`third-party` (workshop id, known vendor folder, or foreign author), "
      "`darkrp-modification` / `darkrp-override` (DarkRP customisation), "
      "`server-data` (assets/config/data only), `gamemode`, `unknown`.")
    A("")

    A("## 3. Detected frameworks and integrations")
    A("")
    if not inv["frameworks"]:
        A("_None detected by static signature._")
    else:
        A("| Name | Hits | First evidence |")
        A("| --- | ---: | --- |")
        for f in inv["frameworks"]:
            ev = f["evidence"][0] if f["evidence"] else {}
            where = "%s:%s" % (ev.get("file", "?"), ev.get("line", "?"))
            A("| %s | %d | `%s` |" % (_safe(f["name"], redactor), f["hit_count"],
                                      _safe(where, redactor)))
    A("")

    A("## 4. Load order and include graph")
    A("")
    A("%d include/AddCSLuaFile edges, %d unresolved." % (
        c["includes"], c["unresolved_includes"]))
    A("")
    if inv["unresolved"]:
        A("**Unresolved includes** (dynamic names, missing files, or a loader "
          "outside the scanned roots):")
        A("")
        A("| File | Line | Plane | Target |")
        A("| --- | ---: | --- | --- |")
        for u in inv["unresolved"][:60]:
            A("| `%s` | %d | %s | `%s` |" % (_safe(u["file"], redactor), u["line"],
                                             u["plane"], _safe(u["target"], redactor)))
        if len(inv["unresolved"]) > 60:
            A("")
            A("_…%d more in recon-inventory.json._" % (len(inv["unresolved"]) - 60))
        A("")

    if inv["dead_code"]:
        A("**Orphaned Lua candidates** (%d) — not included, not engine-autoloaded:"
          % len(inv["dead_code"]))
        A("")
        A("| File | Lines |")
        A("| --- | ---: |")
        for d in inv["dead_code"][:40]:
            A("| `%s` | %d |" % (_safe(d["file"], redactor), d["lua_lines"]))
        if len(inv["dead_code"]) > 40:
            A("")
            A("_…%d more in recon-inventory.json._" % (len(inv["dead_code"]) - 40))
        A("")

    A("## 5. Behaviour inventories")
    A("")

    def table(title, rows, cols, limit=400):
        A("### %s" % title)
        A("")
        if not rows:
            A("_None found._")
            A("")
            return
        A("| " + " | ".join(cols) + " |")
        A("| " + " | ".join("---" for _ in cols) + " |")
        for r in rows[:limit]:
            A("| " + " | ".join(str(x) for x in r) + " |")
        if len(rows) > limit:
            A("")
            A("_First %d of %d shown; full list in recon-inventory.json._" % (limit, len(rows)))
        A("")

    hook_counts = Counter(h["name"] for h in inv["hooks"])
    table("Hooks (%d registrations, %d distinct)" % (len(inv["hooks"]), len(hook_counts)),
          [("`%s`" % _safe(h["name"], redactor), _safe(h["identifier"], redactor),
            "`%s:%d`" % (_safe(h["file"], redactor), h["line"])) for h in inv["hooks"]],
          ["Hook", "Identifier", "Location"])

    netset = {}
    for n in inv["net_strings"]:
        netset.setdefault(n["name"], set()).add(n["origin"])
    table("Network strings (%d distinct)" % len(netset),
          [("`%s`" % _safe(k, redactor), ", ".join(sorted(v))) for k, v in sorted(netset.items())],
          ["Net string", "Used as"])

    table("Console commands (%d)" % len(inv["concommands"]),
          [("`%s`" % _safe(x["name"], redactor),
            "`%s:%d`" % (_safe(x["file"], redactor), x["line"])) for x in inv["concommands"]],
          ["Command", "Location"])

    table("ConVars (%d)" % len(inv["convars"]),
          [("`%s`" % _safe(x["name"], redactor),
            "`%s:%d`" % (_safe(x["file"], redactor), x["line"])) for x in inv["convars"]],
          ["ConVar", "Location"])

    table("Teams (%d)" % len(inv["teams"]),
          [(x["team_id"], _safe(x["name"], redactor),
            "`%s:%d`" % (_safe(x["file"], redactor), x["line"])) for x in inv["teams"]],
          ["Team id", "Name", "Location"])

    table("SQL calls (%d)" % len(inv["sql"]),
          [("`%s`" % x["operation"], "yes" if x["concatenated"] else "no",
            "`%s:%d`" % (_safe(x["file"], redactor), x["line"])) for x in inv["sql"]],
          ["Operation", "Concatenated?", "Location"])

    table("File I/O calls (%d)" % len(inv["file_io"]),
          [("`%s`" % x["operation"],
            "`%s:%d`" % (_safe(x["file"], redactor), x["line"])) for x in inv["file_io"]],
          ["Operation", "Location"])

    A("## 6. Feature inventory")
    A("")
    A("| Group | Lua files | Lua lines | Representative files |")
    A("| --- | ---: | ---: | --- |")
    for group, data in inv["feature_inventory"].items():
        A("| %s | %d | %d | %s |" % (group, data["files"], data["lua_lines"],
                                     _safe(", ".join("`%s`" % e for e in data["examples"][:3]),
                                           redactor)))
    A("")

    A("## 7. Coupling, duplication and dead code")
    A("")
    A("### Cross-addon include / global coupling")
    A("")
    if not inv["coupling"]:
        A("_No cross-addon coupling detected statically._")
    else:
        A("| From | To | Reason | Examples |")
        A("| --- | --- | --- | --- |")
        for e in inv["coupling"][:60]:
            A("| `%s` | `%s` | %s | %s |" % (_safe(e["from_addon"], redactor),
                                             _safe(e["to_addon"], redactor), e["reason"],
                                             _safe(", ".join(e["examples"]), redactor)))
        if len(inv["coupling"]) > 60:
            A("")
            A("_…%d more in recon-inventory.json._" % (len(inv["coupling"]) - 60))
    A("")

    dup = inv["duplicates"]
    A("### Duplicated definitions")
    A("")
    dup_any = False
    for key, label in (("same_hook_identifier", "Same hook + identifier registered more than once"),
                       ("net_string_registered_twice", "Network string registered more than once"),
                       ("concommand_defined_twice", "Console command defined more than once"),
                       ("same_basename", "Same Lua filename in multiple places")):
        rows = dup.get(key) or []
        if not rows:
            continue
        dup_any = True
        A("**%s** (%d)" % (label, len(rows)))
        A("")
        for row in rows[:25]:
            if key == "same_basename":
                A("- `%s`: %s" % (_safe(row["basename"], redactor),
                                  _safe(", ".join(row["files"]), redactor)))
            elif key == "same_hook_identifier":
                A("- `%s` / `%s`: %s" % (_safe(row["hook"], redactor),
                                         _safe(row["identifier"], redactor),
                                         _safe(", ".join(row["locations"]), redactor)))
            elif key == "net_string_registered_twice":
                A("- `%s`: %s" % (_safe(row["name"], redactor), ", ".join(row["origins"])))
            else:
                A("- `%s`: %s" % (_safe(row["name"], redactor),
                                  _safe(", ".join(row["locations"]), redactor)))
        if len(rows) > 25:
            A("- _…%d more_" % (len(rows) - 25))
        A("")
    if not dup_any:
        A("_No duplicate hook identifiers, net strings, commands or filenames._")
        A("")

    A("## 8. Risky patterns")
    A("")
    if not inv["risky"]:
        A("_No risky patterns matched._")
    else:
        by_rule = Counter(r["rule"] for r in inv["risky"])
        A("| Rule | Count | What it means |")
        A("| --- | ---: | --- |")
        for rule, n in by_rule.most_common():
            sample = next(r["detail"] for r in inv["risky"] if r["rule"] == rule)
            A("| `%s` | %d | %s |" % (rule, n, _safe(sample, redactor)))
        A("")
        A("Locations (first 60):")
        A("")
        for r in inv["risky"][:60]:
            A("- `%s:%d` **%s** — %s" % (_safe(r["file"], redactor), r["line"],
                                         r["rule"], _safe(r["detail"], redactor)))
        if len(inv["risky"]) > 60:
            A("- _…%d more in recon-inventory.json._" % (len(inv["risky"]) - 60))
        A("")

    A("## 9. Secrets and personal data (redacted)")
    A("")
    if not inv["secrets"]:
        A("_No credential or personal-data patterns matched._")
    else:
        A("**Every value below is redacted.** Rotate anything under a file that "
          "is actually live, then delete the finding list before sharing.")
        A("")
        A("| File | Line | Pattern | Redacted value |")
        A("| --- | ---: | --- | --- |")
        for s in inv["secrets"]:
            A("| `%s` | %d | %s | `%s` |" % (_safe(s["file"], redactor), s["line"],
                                             s["pattern"], _safe(s["redacted"], redactor)))
        A("")
        A("Checklist: rotate DB/rcon/sv_password/api keys, then remove or gitignore the "
          "files that held them. Do not copy `data/`, `cfg/`, `.sql` dumps or `.env` "
          "files into the new framework.")
        A("")

    A("## 10. Asset dependencies")
    A("")
    if not inv["assets"]:
        A("_No engine asset paths referenced from Lua._")
    else:
        byext = Counter(os.path.splitext(a["path"])[1].lower() for a in inv["assets"])
        A("| Type | References |")
        A("| --- | ---: |")
        for ext, n in byext.most_common():
            A("| `%s` | %d |" % (ext or "(none)", n))
        A("")
        A("First 80 references (these must exist in a mounted addon/workshop collection "
          "or the new framework will show errors):")
        A("")
        for a in inv["assets"][:80]:
            A("- `%s` — `%s:%d`" % (_safe(a["path"], redactor), _safe(a["file"], redactor),
                                     a["line"]))
        if len(inv["assets"]) > 80:
            A("- _…%d more in recon-inventory.json._" % (len(inv["assets"]) - 80))
        A("")

    if inv["workshop_references"]:
        A("### Workshop references from `resource.AddWorkshop`")
        A("")
        seen = set()
        for w in inv["workshop_references"]:
            if w["id"] in seen:
                continue
            seen.add(w["id"])
            A("- `%s` — `%s:%d`" % (w["id"], _safe(w["file"], redactor), w["line"]))
        A("")

    A("## 11. Not inspected")
    A("")
    if inv["binary_files"] or inv["skipped_files"]:
        A("%d binary/payload files were recorded but not read (`.vpk`, `.gma`, models, "
          "sounds, textures, archives), and %d text files were skipped (size, "
          "symlink or encoding). Full lists are in `recon-inventory.json`."
          % (len(inv["binary_files"]), len(inv["skipped_files"])))
    else:
        A("_Everything in the tree was readable text._")
    A("")

    A("## 12. Questions for the owner")
    A("")
    q = []
    for a in inv["addons"]:
        if a["classification"] in ("unknown", "server-data") and a["lua_files"] == 0:
            q.append("`%s` has no Lua — is it assets, config or dead weight? "
                     "Keep it only if something references it." % a["path"])
        if a["classification"] == "third-party":
            q.append("`%s` looks third-party — confirm you have redistribution/usage "
                     "rights and pin the exact workshop version you rely on." % a["path"])
    for u in inv["unresolved"][:10]:
        q.append("`%s:%d` includes `%s`, which was not found. Is it generated at runtime, "
                 "or is a dependency missing?" % (u["file"], u["line"], u["target"]))
    if inv["dead_code"]:
        q.append("%d Lua files are never included and are not engine-autoloaded. Which of "
                 "them are actually loaded by a dynamic name?" % len(inv["dead_code"]))
    if inv["secrets"]:
        q.append("Which of the %d secret/PII findings are still live? Rotate those first, "
                 "then confirm the new framework will not reuse them."
                 % len(inv["secrets"]))
    if inv["duplicates"].get("concommand_defined_twice"):
        q.append("Some console commands are defined twice — which definition wins in practice?")
    if not q:
        A("_Nothing outstanding from static analysis._")
    else:
        for item in q:
            A("- %s" % item)
    A("")

    if inv["errors"]:
        A("## 13. Scanner errors (non-fatal)")
        A("")
        for e in inv["errors"][:50]:
            A("- `%s`: %s" % (_safe(e.get("file", "?"), redactor), _safe(e.get("error", ""), redactor)))
        A("")

    return "\n".join(lines) + "\n"


SANITIZATION = """# What is redacted, and what to check before sharing

`recon.py` never copies raw credentials or personal data into its output. For every
match it writes only the file path, the line number, a pattern name, and a
redacted value of the form `pre***<original length>`.

Patterns covered: Discord bot tokens, Steam Web API keys, AWS access key ids,
JWTs and bearer tokens, PEM private-key headers, `rcon_password` /
`sv_rcon_password` / `sv_password` / `sv_licenseKey` lines, mysqloo connection
passwords, `*_password` / `*_secret` / `*_token` / `*_api_key` assignments,
`.env`-style `KEY=value` lines, SteamID64 and legacy SteamIDs, e-mail addresses,
public IPv4 addresses, and `INSERT INTO` rows inside `.sql` dumps.

Private, loopback, link-local, CGNAT and reserved IPv4 ranges and the public
resolver addresses `1.1.1.1` / `8.8.8.8` / `8.8.4.4` are treated as
infrastructure, not personal data, and are not listed.

## Before you paste the outputs anywhere

1. Open `recon-report.md` and skim section 9. Line numbers and pattern names are
   safe; the redacted value is `pre***len` and reveals at most two characters.
2. `recon-inventory.json` contains the same findings. It also contains **file
   paths** relative to your reference folder. If your folder name or addon names
   contain a person's name or a server hostname, rename them or delete the
   `skipped_files` / `binary_files` lists first.
3. `addon.json` `description` fields are deliberately **not** copied into the
   report; only title, type, tags and author are, and those pass through the
   redactor too.
4. Nothing is uploaded anywhere. The tool makes no network calls.
5. If you enabled `--include-redacted-line`, re-read those `line_template` entries:
   they preserve the shape of the line with every secret token masked, but a
   comment on the same line could still be sensitive.
6. After rotating live credentials, delete `recon-report.md` and
   `recon-inventory.json` from anywhere you may have pasted them.

## What the tool does not do

* It does not open files for writing and does not modify the reference tree.
* It does not read `.vpk`, `.gma`, models, sounds, textures, databases or archives.
* It does not execute any Lua, and does not resolve values computed at runtime —
  an include path built from a variable shows up as unresolved on purpose.
* Static analysis cannot prove a command is safe. "No permission check found" is a
  prompt to read the code, not a verdict.
"""


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------


def _default_outdir(root: str) -> str:
    parent = os.path.dirname(os.path.abspath(root))
    candidate = os.path.join(parent, "atlas-recon-out")
    root_real = os.path.realpath(root)
    try:
        inside = os.path.commonpath([root_real, os.path.realpath(candidate)]) == root_real
    except ValueError:
        inside = False
    if inside or not parent:
        candidate = os.path.join(tempfile.gettempdir(), "atlas-recon-out")
    return candidate


def build_parser():
    p = argparse.ArgumentParser(
        prog="recon.py",
        description="Read-only, sanitised reconnaissance of a Garry's Mod "
                    "(DarkRP / SCP:RP) server tree.",
        epilog="Exit codes: 0 ok, 2 bad usage, 3 nothing that looks like a GMod tree, "
               "4 unexpected error.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    p.add_argument("root", help="reference tree (the folder containing addons/ and gamemodes/)")
    p.add_argument("-o", "--outdir", default=None,
                   help="output directory (default: <root>/../atlas-recon-out)")
    p.add_argument("--max-file-bytes", type=int, default=2 * 1024 * 1024,
                   help="skip text files larger than this (default 2 MiB)")
    p.add_argument("--json-only", action="store_true",
                   help="write recon-inventory.json only (no markdown)")
    p.add_argument("--include-redacted-line", action="store_true",
                   help="add a value-masked copy of each secret's line (off by default)")
    p.add_argument("--owner", default=None,
                   help="your name/handle; addons matching it are treated as yours")
    p.add_argument("--version", action="version", version="recon.py " + TOOL_VERSION)
    return p


def main(argv=None) -> int:
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return 2 if exc.code not in (0,) else 0

    original_root = os.path.abspath(args.root)
    if not os.path.isdir(original_root):
        print("error: not a directory: %s" % args.root, file=sys.stderr)
        return 2
    if args.max_file_bytes < 1024:
        print("error: --max-file-bytes must be at least 1024", file=sys.stderr)
        return 2

    # A dedicated-server checkout is usually srcds/garrysmod/addons/...
    root = original_root
    nested = os.path.join(original_root, "garrysmod")
    if (os.path.isdir(nested)
            and not os.path.isdir(os.path.join(original_root, "addons"))
            and not os.path.isdir(os.path.join(original_root, "lua"))):
        root = nested
        print("note: dedicated-server layout detected; scanning garrysmod/", file=sys.stderr)

    outdir = (os.path.abspath(args.outdir) if args.outdir
              else _default_outdir(original_root))
    root_real = os.path.realpath(original_root)
    try:
        inside_root = os.path.commonpath([root_real, os.path.realpath(outdir)]) == root_real
    except ValueError:
        inside_root = False
    if inside_root:
        print("warning: output directory is INSIDE the reference tree (%s)." % outdir,
              file=sys.stderr)
        print("         The new files will appear next to the old addons; prefer -o outside.",
              file=sys.stderr)

    try:
        recon = Recon(root, outdir, max_file_bytes=args.max_file_bytes,
                      owner=args.owner,
                      include_redacted_line=args.include_redacted_line,
                      display_root=original_root)
        recon.walk()
        recon.analyse()
        if not recon.is_gmod_tree():
            print("error: no Garry's Mod structure found (no addons/, gamemodes/, "
                  "lua/autorun or addon.json)", file=sys.stderr)
            return 3
        inv = recon.inventory()
        os.makedirs(outdir, exist_ok=True)
        with open(os.path.join(outdir, "recon-inventory.json"), "w",
                  encoding="utf-8") as fh:
            json.dump(inv, fh, indent=2, ensure_ascii=False, sort_keys=False)
        if not args.json_only:
            md = render_markdown(inv, recon.redactor)
            with open(os.path.join(outdir, "recon-report.md"), "w", encoding="utf-8") as fh:
                fh.write(md)
            with open(os.path.join(outdir, "SANITIZATION.md"), "w", encoding="utf-8") as fh:
                fh.write(SANITIZATION)
        _print_summary(inv)
        print("\nwrote %s" % outdir)
        return 0
    except KeyboardInterrupt:
        print("interrupted", file=sys.stderr)
        return 4
    except OSError as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 4
    except Exception as exc:                                  # noqa: BLE001 - top-level guard
        print("error: unexpected failure: %r" % (exc,), file=sys.stderr)
        import traceback
        traceback.print_exc()
        return 4


def _print_summary(inv):
    c = inv["counts"]
    print("recon/%s  root=%s" % (inv["tool_version"], inv["root_basename"]))
    print("  %d files (%d read, %d binary), %d lua files / %d lua lines"
          % (c["files_total"], c["files_read"], c["binary_files"],
             c["lua_files"], c["lua_lines"]))
    print("  %d addons, %d hooks, %d net strings, %d concommands, %d convars"
          % (c["addons"], c["hooks"], c["net_strings"], c["concommands"], c["convars"]))
    print("  %d risky findings, %d secret/PII findings (redacted), %d unresolved includes"
          % (c["risky_findings"], c["secret_findings"], c["unresolved_includes"]))

    cls = Counter(a["classification"] for a in inv["addons"])
    if cls:
        print("  classification: " + ", ".join("%s=%d" % kv for kv in cls.most_common()))
    top = []
    for a in inv["addons"]:
        if a["lua_lines"]:
            top.append((a["lua_lines"], a["path"], a["classification"]))
    top.sort(reverse=True)
    if top:
        print("  largest addons: " + "; ".join("%s (%d lines, %s)" % (p, n, k)
                                               for n, p, k in top[:5]))
    if inv["risky"]:
        print("  top risky rules: " + ", ".join(
            "%s=%d" % kv for kv in Counter(r["rule"] for r in inv["risky"]).most_common(5)))


if __name__ == "__main__":
    sys.exit(main())
