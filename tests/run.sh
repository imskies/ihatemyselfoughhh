#!/usr/bin/env bash
# Syntax-check the whole addon, then run the offline specs.
# LUA / LUAC may be overridden; they default to whatever is on PATH.
set -uo pipefail

LUA="${LUA:-lua}"
LUAC="${LUAC:-luac}"

if ! command -v "$LUA" >/dev/null 2>&1; then
	echo "lua interpreter not found (set LUA=/path/to/lua)" >&2
	exit 127
fi

status=0

echo "== syntax check (luac -p) =="
count=0
while IFS= read -r -d '' file; do
	count=$((count + 1))
	if ! "$LUAC" -p "$file"; then
		echo "SYNTAX ERROR: $file" >&2
		status=1
	fi
done < <(find scp_foundation/lua -name '*.lua' -print0 | sort -z)

echo "checked $count files"
if [ "$status" -ne 0 ]; then
	echo "syntax check failed" >&2
	exit "$status"
fi

echo
echo "== specs =="
"$LUA" tests/run.lua
exit $?
