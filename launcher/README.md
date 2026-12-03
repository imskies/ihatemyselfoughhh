# SCPF test launcher

One-command local testing for the addon in this repository.

```bash
python3 launcher/scpf_launcher.py run
```

Windows: double-click `Launch-SCPF-Test.bat` (at the repository root). Linux/macOS:
`./launch-scpf-test.sh run`.

It detects Garry's Mod, mounts the addon into `garrysmod/addons` without overwriting anything it did
not create, starts a listen server, and walks through a recorded 27-point checklist.

No Python? Use `Launch-SCPF-Test-NoPython.bat` (Windows) or `./launch-no-python.sh` (Linux/macOS);
the portable checklist is [`CHECKLIST.md`](CHECKLIST.md). The addon itself never needs Python.
The Windows batch reads every Steam library from `libraryfolders.vdf` when it can find the Steam
install, accepts a library root such as `E:\steamlibrary`, and prints a plan before changing
anything. Keep it beside `scp_foundation`; if the addon is elsewhere, pass
`--source "C:\path\to\scp_foundation"` (a folder with `addon.json` and
`lua\scpf\manifest.lua`). If it is already in `garrysmod/addons`, the batch detects it and launches
without a source. Preview with
`Launch-SCPF-Test-NoPython.bat "E:\steamlibrary" --dry-run`.

Full documentation, options, solo/two-client paths and troubleshooting:
[`docs/TESTING.md`](../docs/TESTING.md).

Unit tests:

```bash
python3 -m unittest discover -s launcher/tests -v
```
