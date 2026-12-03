#!/usr/bin/env bash
# Start the SCPF test launcher from the repository root.
set -euo pipefail
cd "$(dirname "$0")"
exec python3 launcher/scpf_launcher.py "$@"
