#!/usr/bin/env bash
# Verifies the session target and the session user units of crownos-base. The
# copies in a scratch directory run /bin/true, so the check does not need the
# CrownOS programs. systemd-analyze --user does not accept --root, and it needs
# a runtime directory, which a CI job does not set. A message that names a unit of
# the host is not a result of this check; any other failure is.
set -euo pipefail

base=$(cd "$(dirname "$0")/.." && pwd)/packaging/crownos-base
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
if [[ -z ${XDG_RUNTIME_DIR:-} ]]; then
    XDG_RUNTIME_DIR=$(mktemp -d /tmp/crownos-runtime.XXXXXX)
    chmod 0700 "$XDG_RUNTIME_DIR"
    trap 'rm -rf -- "$scratch" "$XDG_RUNTIME_DIR"' EXIT
    export XDG_RUNTIME_DIR
fi

cp -- "$base/session/crownos-session.target" "$base"/{theme-engine,crownlink,polkit-agent}/*.service "$scratch"
sed -i 's|^ExecStart=.*|ExecStart=/bin/true|' "$scratch"/*.service

command -v systemd-analyze >/dev/null || { echo 'verify-user-units: systemd-analyze is missing' >&2; exit 1; }

status=0
diagnostics=$(systemd-analyze --user verify "$scratch"/* 2>&1) || status=$?
own_diagnostics=$(grep -E 'crownos-session\.target|crownos-theme-engine\.service|crownos-polkit-agent\.service|crownlink-linux\.service' <<<"$diagnostics" || true)
if [[ -n $own_diagnostics ]]; then
    printf '%s\n' "$own_diagnostics" >&2
    exit 1
fi
unit_name='[[:alnum:]@_.-]+\.(service|socket|target|timer|path|mount|slice)'
unexplained=$(grep -Ev "$unit_name|^[[:space:]]*$" <<<"$diagnostics" || true)
if ((status != 0)) && { [[ -z $diagnostics ]] || [[ -n $unexplained ]]; }; then
    printf 'verify-user-units: systemd-analyze failed with status %s\n%s\n' "$status" "$diagnostics" >&2
    exit 1
fi
