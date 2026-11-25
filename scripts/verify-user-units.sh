#!/usr/bin/env bash
# Verifies the session target and the session user units of crownos-base. The
# copies in a scratch directory run /bin/true, so the check does not need the
# CrownOS programs. systemd-analyze --user does not accept --root.
set -euo pipefail

base=$(cd "$(dirname "$0")/.." && pwd)/packaging/crownos-base
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

cp -- "$base/session/crownos-session.target" "$base"/{theme-engine,crownlink,polkit-agent}/*.service "$scratch"
sed -i 's|^ExecStart=.*|ExecStart=/bin/true|' "$scratch"/*.service

diagnostics=$(systemd-analyze --user verify "$scratch"/* 2>&1) || true
if [[ -n $diagnostics ]]; then
    printf '%s\n' "$diagnostics" >&2
    exit 1
fi
