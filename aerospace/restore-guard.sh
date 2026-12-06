#!/bin/bash
# Re-apply the window rules to windows that come back WITHOUT being detected.
#
# Why: AeroSpace 0.21.3 runs on-window-detected only for brand-new windows.
# A window restored from native minimize (e.g. Cisco Secure Client, which
# minimizes itself on VPN connect) or from a hidden app (cmd-h) lands on the
# FOCUSED workspace and skips every rule: no routing (route.sh / ws9 parking),
# no 'layout tiling', no smart-tile / grid-workspace.sh. See
# normalizeLayoutReason.swift in the AeroSpace source.
#
# How: minimized windows and windows of hidden apps drop out of
# 'list-windows --all'. We remember every window id seen (known) and the ids
# present last run (prev). An id that is present now, missing last run, but
# known from before was restored -> 'run-callback on-window-detected' re-runs
# the rules for it (route, tile, re-grid). Brand-new ids are skipped: their
# own on-window-detected already handled them.
#
# Runs from on-focus-changed (restoring a window focuses it). Cheap: one
# list-windows call when nothing changed.

AEROSPACE=/opt/homebrew/bin/aerospace
STATE_DIR=/tmp/aerospace-restore-guard
PREV="$STATE_DIR/prev"
KNOWN="$STATE_DIR/known"
LOCK="$STATE_DIR/lock"
export LC_ALL=C  # same collation for sort and comm
mkdir -p "$STATE_DIR"

# One run at a time. A skipped run loses nothing: prev isn't updated, so the
# next run still sees the restored window.
if ! mkdir "$LOCK" 2>/dev/null; then
    if [ -n "$(find "$LOCK" -maxdepth 0 -mtime +10s 2>/dev/null)" ]; then
        rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0
    else
        exit 0
    fi
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

# The focus event of a restore can fire BEFORE AeroSpace moves the window out
# of its minimized/hidden container, so check again a little later too.
check() {
    local cur restored id
    cur=$("$AEROSPACE" list-windows --all --format '%{window-id}' 2>/dev/null | sort -u)
    [ -n "$cur" ] || return
    touch "$PREV" "$KNOWN"

    # present now AND absent last run AND seen before
    restored=$(comm -23 <(echo "$cur") "$PREV" | comm -12 - "$KNOWN")

    echo "$cur" > "$PREV"
    sort -u "$KNOWN" <(echo "$cur") -o "$KNOWN"

    for id in $restored; do
        # A window that comes back floating was floated on purpose (ctrl-t or
        # a section b rule; everything else is tiled on detection). Re-running
        # the rules would tile it, so leave it as it is.
        "$AEROSPACE" list-windows --monitor all --format '%{window-id} %{window-layout}' \
            | grep -q "^$id floating$" && continue
        "$AEROSPACE" run-callback --window-id "$id" on-window-detected >/dev/null 2>&1
    done
}

check
sleep 0.4; check
sleep 1;   check
