#!/usr/bin/env bash
set -euo pipefail

REPO=$(cd "$(dirname "$0")/../.." && pwd)
ROOT=$(mktemp -d "${TMPDIR:-/var/tmp}/kboard-update-notifications.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT
SHIMS="$ROOT/shims"
export HOME="$ROOT/home"
export CALLS="$ROOT/notifications.log"
STATE="$HOME/.local/state/kboard"
failures=0

mkdir -p "$SHIMS" "$HOME"
for tool in bash cat cut dirname find xargs sha256sum sort flock tee rm mkdir readlink basename sed env uname head tr; do
    ln -s "$(command -v "$tool")" "$SHIMS/$tool"
done
cat >"$SHIMS/pkg-config" <<'SHIM'
#!/bin/bash
library=$(find /usr/lib /usr/lib64 -maxdepth 2 -name libQt6Core.so.6 -print -quit 2>/dev/null)
[[ -n $library ]] || { echo 6.0.0; exit 0; }
version=$(basename "$(readlink -f "$library")")
echo "${version#libQt6Core.so.}"
SHIM
cat >"$SHIMS/gdbus" <<'SHIM'
#!/bin/bash
if [[ -n ${GDBUS_FAILS:-} ]]; then
    echo "$GDBUS_FAILS" >&2
    exit 1
fi
printf '%s\n' "$*" >>"$CALLS"
SHIM
chmod +x "$SHIMS/pkg-config" "$SHIMS/gdbus"

check() {
    local description=$1
    shift
    if "$@"; then
        echo "  ok    $description"
    else
        echo "  FAIL  $description"
        failures=$((failures + 1))
    fi
}

notified() {
    grep -qF -- "$1" "$CALLS" 2>/dev/null
}

notifications() {
    [[ -f $CALLS ]] || { echo 0; return; }
    wc -l <"$CALLS"
}

update() {
    PATH="$SHIMS" "$REPO/install.sh" --system-update >"$ROOT/update.out" 2>&1 || true
}

echo "A failed system update"
update
check "it records the failure" test -s "$STATE/update-failed"
check "it notifies once" test "$(notifications)" = 1
check "the notification says the rebuild failed" notified "KBoard rebuild failed"
check "the notification is critical" notified "<byte 2>"
check "the notification never expires" notified "{'urgency': <byte 2>} 0"
check "the notification names the log" notified "$STATE/update.log"
check "the notification names the retry" notified "run ./install.sh in $REPO"
check "the log holds the reason" grep -q "Missing required command" "$STATE/update.log"

echo "A later update with the same inputs"
: >"$CALLS"
update
check "it is skipped" grep -q "Last update failed for these inputs, skipping" "$ROOT/update.out"
check "the skip notifies once" test "$(notifications)" = 1
check "the skip notification says the rebuild was skipped" notified "KBoard rebuild skipped"
check "the skip notification is critical" notified "{'urgency': <byte 2>} 0"
check "the skip notification names the retry" notified "run ./install.sh in $REPO"
check "the skip leaves the failure recorded" test -s "$STATE/update-failed"

echo "A notification that cannot be sent"
rm -f "$STATE/update-failed"
: >"$CALLS"
GDBUS_FAILS="no notification service on the bus" update
check "the reason is logged" grep -q 'could not send the "KBoard rebuild failed" desktop notification: no notification service on the bus' "$ROOT/update.out"
check "the failure is still recorded" test -s "$STATE/update-failed"

echo "A missing notification tool"
rm -f "$STATE/update-failed"
rm "$SHIMS/gdbus"
update
check "the missing tool is logged" grep -q 'could not send the "KBoard rebuild failed" desktop notification: .*gdbus' "$ROOT/update.out"

if ((failures)); then
    echo "$failures check(s) failed"
    exit 1
fi
echo "All update notification checks passed."
