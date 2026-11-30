#!/bin/bash
# Records raw tmux control-mode (-C) transcripts from the installed tmux into the test fixtures dir.
# Panes run a bare `sh` with a fixed prompt so transcripts contain no user/host/path data.
# Usage: Tests/Fixtures/record.sh   (requires tmux)
set -euo pipefail
OUT="$(cd "$(dirname "$0")/.." && pwd)/../Packages/TMacsCore/Tests/TMacsCoreTests/Fixtures"
mkdir -p "$OUT"
SOCK="tmacs-fixture-$$"
T() { tmux -L "$SOCK" -f /dev/null "$@"; }
trap 'T kill-server 2>/dev/null || true' EXIT

# Replace machine/user identifiers so fixtures are safe to commit.
sanitize() {
  sed -e "s/$(hostname)/testhost/g" -e "s/$(hostname -s)/testhost/g" -e "s#$HOME#/home/test#g" -e "s/$(id -un)/testuser/g"
}

record() { # name, then commands on stdin (one per line; "sleep N" supported)
  local name="$1"
  T kill-server 2>/dev/null || true
  T new-session -d -x 120 -y 30 -s fx "env -i PS1='\$ ' TERM=xterm sh"
  { sleep 0.4
    while IFS= read -r line; do
      if [[ "$line" == sleep* ]]; then eval "$line"; else printf '%s\n' "$line"; sleep 0.25; fi
    done
    sleep 0.4
  } | T -C attach -t fx 2>/dev/null | sanitize > "$OUT/$name.txt" || true
  T kill-server 2>/dev/null || true
}

record split-and-close <<'EOS'
list-windows -F '#{window_id} #{window_layout}'
split-window -h "env -i PS1='\$ ' TERM=xterm sh"
split-window -v -t %1 "env -i PS1='\$ ' TERM=xterm sh"
list-panes -s -F '#{pane_id} #{window_id} #{pane_active}'
kill-pane -t %2
list-windows -F '#{window_id} #{window_layout}'
EOS

record windows-lifecycle <<'EOS'
new-window -n second "env -i PS1='\$ ' TERM=xterm sh"
new-window -n "with space" "env -i PS1='\$ ' TERM=xterm sh"
rename-window -t @1 renamed
select-window -t @0
kill-window -t @2
list-windows -F '#{window_id} #{window_index} #{window_name} #{window_flags}'
EOS

record resize-storm <<'EOS'
split-window -h "env -i PS1='\$ ' TERM=xterm sh"
resize-pane -t %0 -x 20
resize-pane -t %0 -x 60
resize-pane -t %0 -x 40
refresh-client -C 100x25
refresh-client -C 140x40
refresh-client -C 80x24
resize-pane -Z -t %0
resize-pane -Z -t %0
EOS

record binary-output <<'EOS'
send-keys -t %0 -l "printf 'plain \\033[1;31mred\\033[0m back\\\\slash \\000nul \\377hi\\n'"
send-keys -t %0 Enter
send-keys -t %0 -l "printf '\\342\\202\\254 euro, tab\\there\\n'"
send-keys -t %0 Enter
list-panes -F '#{pane_id}'
EOS

# The list-windows format here must stay identical to WindowState.listFormat.
record sync-queries <<'EOS'
display-message -p '#{version}'
display-message -p -t %0 '#{session_id}|#{session_name}|#{window_id}'
list-windows -F '#{window_id}|#{window_index}|#{window_active}|#{window_flags}|#{pane_id}|#{window_layout}|#{window_visible_layout}|#{window_name}'
list-panes -s -F '#{pane_id}|#{window_id}|#{pane_active}|#{pane_width}|#{pane_height}|#{pane_title}'
display-message -p -t %0 '#{cursor_x},#{cursor_y},#{alternate_on}'
capture-pane -p -e -J -t %0
no-such-command
EOS
echo "recorded into $OUT"; ls -la "$OUT"
