#!/bin/bash
# Route a newly detected Zoom window once its title is known.
#
# Why: Zoom creates the meeting window BEFORE it sets the "Zoom Meeting" title,
# so the title-based on-window-detected rule usually misses it and the window
# falls through to the "park on 9" rule. This script (run via exec-and-forget
# from that rule) polls the title for a few seconds; if it turns into a
# meeting window it goes to workspace $MEETING_WS (profile "meeting" role, see
# workspaces.sh) and joins that workspace's default grid (equal halves for 2
# windows, smart-tile.sh for 3+), then workspace 9 is re-gridded. The
# in-meeting chat panel is closed if Zoom opened it.
#
# AeroSpace passes the detected window as $AEROSPACE_WINDOW_ID; if that isn't
# set we fall back to scanning all Zoom windows.

AEROSPACE=/opt/homebrew/bin/aerospace
DIR="$(cd "$(dirname "$0")" && pwd)"
# Meeting/parking workspaces depend on the profile (laptop vs desk).
source "$DIR/workspaces.sh"
MEETING_WS=$(ws_for meeting)
PARK_WS=$(ws_for park)
MEETING_RE='Zoom Meeting'
# Default grid on the meeting workspace: equal halves for 2 windows, and
# smart-tile.sh's grid for 3+.
grid_meeting_ws() {
    "$AEROSPACE" balance-sizes --workspace "$MEETING_WS" >/dev/null 2>&1
    /bin/bash "$DIR/smart-tile.sh" "$MEETING_WS"
}

route_meetings() {
    # Reads "id workspace title" for candidate Zoom windows, moves meeting ones.
    # A freshly detected window ($AEROSPACE_WINDOW_ID) is placed even if the
    # title rule already put it on $MEETING_WS (it still needs the grid).
    local moved=1 id ws title
    while read -r id ws title; do
        [ -z "$id" ] && continue
        [ -n "$AEROSPACE_WINDOW_ID" ] && [ "$id" != "$AEROSPACE_WINDOW_ID" ] && continue
        if [[ "$title" =~ $MEETING_RE ]] && { [ "$ws" != "$MEETING_WS" ] || [ -n "$AEROSPACE_WINDOW_ID" ]; }; then
            "$AEROSPACE" layout --window-id "$id" tiling >/dev/null 2>&1
            "$AEROSPACE" move-node-to-workspace --window-id "$id" "$MEETING_WS" >/dev/null 2>&1
            grid_meeting_ws
            moved=0
        fi
    done < <("$AEROSPACE" list-windows --monitor all --app-bundle-id us.zoom.xos \
                 --format '%{window-id} %{workspace} %{window-title}' 2>/dev/null)
    return $moved
}

# Close the in-meeting chat panel if it's open. Zoom has no "chat closed by
# default" setting and remembers the last panel state, so check the View menu:
# it shows "Show chat" when the panel is closed, and another chat item (e.g.
# "Hide chat") when it's open; click that one. Needs Accessibility, which this
# script gets from AeroSpace (exec-and-forget from on-window-detected).
close_chat() {
    /usr/bin/osascript >/dev/null 2>&1 <<'OSA'
tell application "System Events" to tell process "zoom.us"
    repeat with mi in (menu items of menu 1 of menu bar item "View" of menu bar 1)
        set n to name of mi
        if n is not missing value and n contains "chat" and n does not start with "Show" then
            click mi
            exit repeat
        end if
    end repeat
end tell
OSA
}

# Poll ~6s for the title to appear.
for _ in $(seq 1 20); do
    if route_meetings; then
        # The panel can open a moment after the window, so check twice.
        close_chat; sleep 2; close_chat
        break
    fi
    sleep 0.3
done

"$DIR/grid-workspace.sh" "$PARK_WS"
