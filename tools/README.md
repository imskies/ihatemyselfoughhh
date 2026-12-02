# Reference reconnaissance (`recon.py`)

Read-only static analysis of an old Garry's Mod / DarkRP / SCP:RP server tree, so the
new framework is planned from evidence instead of folder names.

## Run it (Windows)

```bat
py    tools\recon.py C:\Users\Nick\Downloads\atlas-stuff
python tools\recon.py C:\Users\Nick\Downloads\atlas-stuff -o C:\Users\Nick\Desktop\recon-out
```

If `py` is not installed, use `python`. Any Python 3.9+ works; there is nothing to
install. Options: `--json-only`, `--max-file-bytes N` (default 2 MiB),
`--include-redacted-line` (off by default), `--owner YourName` (so your own addons
are not labelled third-party), `--help`.

Point it at either an addon collection (`addons/`, `gamemodes/`) or a dedicated-server
checkout (`srcds/garrysmod/addons/...`) — a `garrysmod/` wrapper is detected
automatically and the report still names the folder you passed in.

## What it writes

`recon-report.md` (readable), `recon-inventory.json` (machine-readable) and
`SANITIZATION.md`, into `<reference-folder>\..\atlas-recon-out` by default — outside
the reference tree. Use `-o` to put them somewhere else.

## What is safe to share

Secrets and personal data appear as `path:line  pattern  pre***len` — never the raw
value, never a whole config line. Read `SANITIZATION.md` first, and skim section 9 of
the report. **Safe:** classifications, hook/netstring/command inventories, risky
patterns, feature inventory. **Check first:** relative file paths, then delete the
files once you have pasted what you need.

## Guarantees

It opens files for reading only, makes no network calls, runs no Lua, never follows a
symlink out of the tree, and never creates, renames or deletes anything inside the
reference folder. Exit codes: `0` ok, `2` bad usage, `3` not a GMod tree, `4` failure.

## Tests

```bash
python3 -m unittest discover -s tools/tests -v
```
