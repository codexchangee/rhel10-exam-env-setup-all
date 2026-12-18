#!/usr/bin/env bash
# Single entry point for workstation provisioning.
# workstations.sh is responsible for running servera.sh/serverb.sh once each.
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    exec sudo -E bash "$0" "$@"
fi

WORK_URL="${WORK_URL:-https://raw.githubusercontent.com/kartik23411/rhel10-exam-env-setup-all/main/workstations.sh}"
TMP_DIR=$(mktemp -d /tmp/runall.XXXXXX)
trap 'rm -rf "$TMP_DIR"' EXIT

if [[ -f "$SCRIPT_DIR/workstations.sh" ]]; then
    WORK_SCRIPT="$SCRIPT_DIR/workstations.sh"
    echo '[workstation] Using local workstations.sh.'
else
    command -v curl >/dev/null 2>&1 || { echo '[workstation] ERROR: curl is required.' >&2; exit 1; }
    WORK_SCRIPT="$TMP_DIR/workstations.sh"
    echo "[workstation] Downloading $WORK_URL..."
    curl -fsSL "$WORK_URL" -o "$WORK_SCRIPT"
fi

bash -n "$WORK_SCRIPT"
echo '[workstation] Starting workstation provisioning. Node scripts are run by workstations.sh only.'
bash "$WORK_SCRIPT"
echo '[workstation] Provisioning completed.'
