#!/bin/bash
# Launches btop (RAM) or htop (CPU) in its own floating, centered Rex window.
# The window closes when the monitor quits, and closing the window quits the monitor.
# (Previous version used Ghostty; see git history.)
MONITOR="${1:-btop}"
case "$MONITOR" in
  btop | htop) ;;
  *) exit 2 ;;
esac
CMD="exec /opt/homebrew/bin/$MONITOR"
[ "$MONITOR" = htop ] && CMD="$CMD --sort-key=PERCENT_CPU"

# sketchybar runs this with launchd's minimal PATH.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:$PATH"
REX=$(command -v rex) ||
  REX="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"

rex_windows() { omniwmctl query windows --bundle-id com.superlogical.rex 2>/dev/null | jq -r '.result.payload.windows[]?.id' | sort; }
rex_sessions() { "$REX" ls --json 2>/dev/null | jq -r '.sessions[].session_id' | sort; }

wins_before=$(rex_windows)
sess_before=$(rex_sessions)

# "New Window" opens a window on a fresh shell session; the monitor gets its own
# session, which `show` swaps into that window (the one Rex used last).
popup=$(osascript - "$MONITOR" "$CMD" <<'EOF'
on run argv
  tell application "Rex"
    perform "client.window.new"
    -- The new window is still creating its own session for a moment, and Rex
    -- refuses a second one until it finishes ("already creating a session").
    set s to missing value
    repeat 30 times
      try
        set s to new session named (item 1 of argv) running (item 2 of argv)
        exit repeat
      end try
      delay 0.1
    end repeat
    if s is missing value then error "Rex never accepted the new session"
    show s
    return id of s
  end tell
end run
EOF
)
popup=${popup##*/} # AppleScript ids carry a "<host>/" prefix

win=""
for _ in $(seq 30); do
  win=$(comm -13 <(echo "$wins_before") <(rex_windows) | head -1)
  [ -n "$win" ] && break
  sleep 0.1
done

close_rex_window() { # Rex's Close Window acts on the window it used last, so focus it first.
  omniwmctl window focus "$1" >/dev/null && sleep 0.2 &&
    osascript -e 'tell application "Rex" to perform "client.window.close"'
}

if [ -z "$popup" ] || [ -z "$win" ]; then # failed: leave nothing behind
  [ -n "$win" ] && close_rex_window "$win"
  comm -13 <(echo "$sess_before") <(rex_sessions) | while read -r s; do "$REX" kill "$s" >/dev/null 2>&1; done
  exit 1
fi

# Drop the throwaway shell session "New Window" created. Only sessions that did not
# exist before this script ran are candidates, and never the monitor's own.
comm -13 <(echo "$sess_before") <(rex_sessions) | grep -vx "$popup" | while read -r s; do
  "$REX" kill "$s" >/dev/null 2>&1
done

# The OmniWM config tiles Rex windows on creation; its init.luau centers a window that becomes floating.
omniwmctl window toggle-floating "$win" >/dev/null

# Tie the window and the session together: whichever goes first takes the other.
(
  while "$REX" ls --json 2>/dev/null | grep -q "\"$popup\"" &&
    rex_windows | grep -qx "$win"; do
    sleep 1
  done
  if rex_windows | grep -qx "$win"; then
    close_rex_window "$win"
  else
    "$REX" kill "$popup"
  fi
) </dev/null >/dev/null 2>&1 &
disown
