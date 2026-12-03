#!/usr/bin/env bash
# SCPF test launcher without Python (Linux/macOS).
#
#   ./launch-no-python.sh [GARRYS_MOD_FOLDER] [--install-only]
#
# Mounts scp_foundation into garrysmod/addons (symlink, or a copy if symlinks
# are not permitted), then starts a listen server on gm_construct. The addon
# itself never needs Python; this script mirrors the setup half of the Python
# launcher and prints the portable checklist path.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
GMOD="${GMOD_PATH:-}"
INSTALL_ONLY=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
	case "$1" in
		--install-only)
			INSTALL_ONLY=1
			;;
		--dry-run)
			INSTALL_ONLY=1
			DRY_RUN=1
			;;
		-h|--help)
			echo "Usage: $0 [GARRYS_MOD_FOLDER] [--install-only|--dry-run]"
			echo "  GARRYS_MOD_FOLDER  folder containing garrysmod/ (or set GMOD_PATH)"
			echo "  --install-only     mount the addon and print the launch command"
			echo "  --dry-run          print what would be mounted and launched, change nothing"
			exit 0
			;;
		--)
			shift
			break
			;;
		-*)
			echo "unknown option: $1" >&2
			exit 2
			;;
		*)
			GMOD="$1"
			;;
	esac
	shift
done

if [[ -z "$GMOD" ]]; then
	for candidate in \
		"$HOME/.steam/steam/steamapps/common/GarrysMod" \
		"$HOME/.local/share/Steam/steamapps/common/GarrysMod" \
		"$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam/steamapps/common/GarrysMod"; do
		if [[ -d "$candidate/garrysmod" ]]; then
			GMOD="$candidate"
			break
		fi
	done
fi

if [[ -z "$GMOD" || ! -d "$GMOD/garrysmod" ]]; then
	echo "Garry's Mod was not found." >&2
	echo "Pass the folder that contains garrysmod/, for example:" >&2
	echo "  $0 \"\$HOME/.local/share/Steam/steamapps/common/GarrysMod\"" >&2
	echo "or set GMOD_PATH." >&2
	exit 3
fi

GMOD="$(cd "$GMOD" && pwd)"
SOURCE="$ROOT/scp_foundation"
DEST="$GMOD/garrysmod/addons/scpf_foundation"

# An addon that is already mounted needs no source folder: the destination
# decides whether there is anything to install. Garry's Mod accepts any folder
# name, so a manual copy under the repository's own name counts too.
ALT="$GMOD/garrysmod/addons/scp_foundation"
INSTALLED=0
if [[ -f "$DEST/addon.json" && -f "$DEST/lua/scpf/manifest.lua" ]]; then
	INSTALLED=1
elif [[ -f "$ALT/addon.json" && -f "$ALT/lua/scpf/manifest.lua" ]]; then
	DEST="$ALT"
	INSTALLED=1
else
	shopt -s nullglob
	for candidate in "$GMOD"/garrysmod/addons/*/; do
		if [[ -f "$candidate/addon.json" && -f "$candidate/lua/scpf/manifest.lua" ]]; then
			DEST="${candidate%/}"
			INSTALLED=1
			break
		fi
	done
	shopt -u nullglob
fi

if [[ "$INSTALLED" -eq 1 ]]; then
	echo "Addon already present: $DEST"
elif [[ -e "$DEST" || -L "$DEST" || -e "$ALT" || -L "$ALT" ]]; then
	BROKEN="$DEST"
	if [[ -e "$ALT" || -L "$ALT" ]]; then BROKEN="$ALT"; fi
	echo "Addon already present but incomplete: $BROKEN" >&2
	echo "It needs addon.json and lua/scpf/manifest.lua to count as installed." >&2
	echo "Move or remove it yourself, then run this again." >&2
	exit 4
fi

if [[ "$INSTALLED" -eq 0 && (! -f "$SOURCE/addon.json" || ! -f "$SOURCE/lua/scpf/manifest.lua") ]]; then
	echo "Addon source is incomplete: $SOURCE" >&2
	echo "  it needs addon.json and lua/scpf/manifest.lua" >&2
	echo "That folder is what this script installs FROM; your addons folder is" >&2
	echo "$GMOD/garrysmod/addons." >&2
	echo "If scp_foundation is already installed there, the script detects it and" >&2
	echo "needs no source. Otherwise put the complete scp_foundation beside this" >&2
	echo "script, or install it yourself and run: map gm_construct" >&2
	exit 4
fi

if [[ "$INSTALLED" -eq 0 && "$DRY_RUN" -eq 1 ]]; then
	echo "Would link $DEST -> $SOURCE"
elif [[ "$INSTALLED" -eq 0 ]]; then
	mkdir -p "$GMOD/garrysmod/addons"
	if ln -s "$SOURCE" "$DEST" 2>/dev/null; then
		echo "Linked $DEST -> $SOURCE"
	elif cp -a "$SOURCE" "$DEST"; then
		echo "Copied $SOURCE -> $DEST"
	else
		rm -rf "$DEST"
		echo "Copy failed; removed the partial folder." >&2
		exit 4
	fi
fi

if [[ "$DRY_RUN" -eq 0 && ! -f "$DEST/addon.json" ]]; then
	echo "Install failed: $DEST/addon.json is missing." >&2
	exit 4
fi

EXE=""
for name in gmod hl2.sh; do
	if [[ -f "$GMOD/$name" ]]; then
		EXE="$GMOD/$name"
		break
	fi
done

if [[ -z "$EXE" ]]; then
	echo "No Garry's Mod client executable found in $GMOD." >&2
	echo "Start Garry's Mod yourself, open the console and run: map gm_construct" >&2
	echo "Checklist: $ROOT/launcher/CHECKLIST.md" >&2
	[[ "$INSTALL_ONLY" -eq 1 ]] && exit 0
	exit 5
fi

ARGS=(-steam -game garrysmod -console -novid +map gm_construct +maxplayers 4 +sv_lan 1)
if [[ "$EXE" == *.sh ]]; then
	CMD=(bash "$EXE" "${ARGS[@]}")
else
	CMD=("$EXE" "${ARGS[@]}")
fi

if [[ "$INSTALL_ONLY" -eq 1 ]]; then
	echo "Would launch: ${CMD[*]}"
	echo "Checklist: $ROOT/launcher/CHECKLIST.md"
	exit 0
fi

echo "Launching: ${CMD[*]}"
echo "Checklist: $ROOT/launcher/CHECKLIST.md"
echo "If Garry's Mod does not appear, launch it through Steam and run: map gm_construct"
# Source games resolve garrysmod/ from the working directory.
cd "$GMOD"
# Foreground: a failed launch reports its exit code instead of looking successful.
exec "${CMD[@]}"
