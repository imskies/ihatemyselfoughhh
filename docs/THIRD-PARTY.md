# Third-party code, assets and licensing

This project ships **code only**. It bundles no Workshop addon, no Valve asset, no SCP:CB content and
no third-party model or sound. Everything visual is a configurable path; the defaults are placeholders
you must replace with content you are licensed to use.

Nothing here is legal advice. Verify every licence before you monetise a server.

## Our split

| Layer | What it is | Licence | Location |
|---|---|---|---|
| Framework code | Lua written for this project | MIT (`LICENSE`) | `scp_foundation/` |
| SCP names, designations, lore text | CC BY-SA 3.0 material derived from the SCP Wiki | CC BY-SA 3.0, attribution required | role/config descriptions only |
| Assets (models, sounds, materials, maps) | **not shipped** | owner-supplied | configured by path |

The SCP Wiki's *Games Licensing Guidelines* treat source code as separate from assets: code may carry
a software licence (MIT/GPL), while assets and narrative derived from the Wiki must be CC BY-SA 3.0
with attribution. That is why the split above exists — do not relicense the whole repository as MIT if
you add SCP-derived art or long lore text to it.

## Attribution format

For every SCP used, credit:

```text
SCP-173 by Moto42, from the SCP Foundation Wiki:
https://scp-wiki.wikidot.com/scp-173
Licensed under CC BY-SA 3.0: https://creativecommons.org/licenses/by-sa/3.0/
Changes: shortened and adapted for Garry's Mod gameplay.
```

Keep a `CREDITS.md` with one entry per SCP, and list it in-game (`!credits` if you add one).

## Hard rules

1. **No SCP-173 photograph or "peanut" sculpture likeness.** The well-known image is Keisuke
   Yamamoto's photograph of Izumi Kato's *Untitled 2004*. It is not CC-licensed; the Wiki removed it
   in 2022. Use an original generic concrete/rebar statue placeholder, and let the owner supply a
   licensed model. Selling anything using that likeness has been explicitly called out by the Wiki as
   legally risky.
2. **No Workshop files in Git or FastDL.** A Workshop subscription is a licence to *use*, not to
   redistribute. Use `resource.AddWorkshop(id)` or a collection; never commit a `.gma` or extracted
   addon.
3. **No Valve retail assets.** No HL2/CS:S/Portal/TF2/L4D models, sounds or maps in the repo or on a
   FastDL host. Workshop rules forbid uploading retail content; mounting a game you own is not a
   redistribution licence.
4. **No unlicensed assets.** "No licence stated" means all rights reserved. Do not copy code, models or
   sounds from an addon whose licence you cannot point at.
5. **No CC BY-NC material on a monetised server.** CC BY-SA permits commercial use; CC BY-NC does not.
6. **No GPL code inside an MIT-only distribution** unless you accept GPL obligations for the combined
   work. Prefer an external dependency.
7. **Ambiguous licence = blocked.** Record it and ask the author; do not guess.

## Reference dependency map (not bundled)

The old stack depended on these. None are vendored in this project; the ones marked *optional* are
detected at runtime, the rest are the owner's responsibility.

| Dependency | Used by the reference for | Bundled here | Why / replacement |
|---|---|---|---|
| DarkRP | gamemode, jobs, money, chat, doors | **No** | optional adapter; native role backend works without it |
| SAM | admin permissions, announcements, NPC tools | **No** | not required; admin status resolves through `IsAdmin`/`IsSuperAdmin` and custom resolvers |
| ULX | admin groups | **No** | optional; usergroups map through a permission resolver |
| ServerGuard | admin groups | **No** | optional; same resolver path |
| FAdmin | admin groups | **No** | optional; same resolver path |
| MRS (ranks) | `{RANK}` name formatting | **No** | role ranks come from `roles/sh_departments.lua`; MRS was absent from the archive and rank display was already broken |
| GAS (job whitelists) | whitelisting via MySQL | **No** | permissions + grants replace it |
| mysqloo | MySQL access in `atlas_verify` | **No** | SQLite driver ships; a MySQL driver is a future adapter |
| Atlas Data (private HTTP API) | all persistence | **No** | repository + local drivers |
| Customizable Weaponry 2.0 | `atlas_weapon` (275 files) | **No** | use as an external Workshop dependency behind an adapter if wanted |
| FA:S 2.0 | `atlas_medical` | **No** | deferred; do not vendor |
| `guard-your-server` | Lua "guard" that runs net-supplied code | **No** | dropped; it is itself the vulnerability |
| Guthen SCP modules (173/096/keycard/base) | SCP behaviour | **No** | CC BY-SA 3.0 per their README; subscribe on the Workshop. Their code is reusable with attribution, their embedded third-party art may not be |
| SCP: Containment Breach assets | sounds/models | **No** | CC BY-SA 3.0, but excludes old SCP-173 assets; ship as an optional owner-supplied pack |
| SCP-079 pack, SCP Assets, SCP Sounds | models/sounds | **No** | no licence stated or no provenance — treat as all rights reserved |
| GuthSCP SCP-049 (RevanAngel) | SCP-049 system | **No** | **licence conflict**: repo metadata says GPL-3.0, README says CC BY-SA 3.0. Blocked until clarified |

## Placeholder policy

- Models default to a stock HL2 player model that ships with GMod; SCP roles use the same placeholder
  until the owner configures a licensed model path.
- Sounds are empty by default (`scpf.facility.alarm_sound = ""`). Point it at a file you own.
- No materials, no particles, no decals are shipped.
- A CI/lint check should fail on committed binaries (`.mdl`, `.vvd`, `.vtx`, `.phy`, `.vmt`, `.vtf`,
  `.wav`, `.mp3`, `.ogg`, `.gma`, `.bsp`) unless explicitly allowlisted.

## If you fork this and add content

1. Keep `LICENSES/MIT.txt` and add `LICENSES/CC-BY-SA-3.0.txt` when you add SCP-derived assets.
2. Put SCP-derived narrative in a separate content folder with its own licence header.
3. Add each new asset row to the table above with source URL, licence, and the date you checked.
4. Do not sell access to SCP-173's former image or any model reproducing it.
5. Get legal review before monetising a large SCP-derived asset pack.
