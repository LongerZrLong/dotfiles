#!/usr/bin/env bash
# usage: tmux-spinner.sh start|busy|done|wait|end

# Background (daemon-hosted) sessions don't run inside the pane, so they have no
# TMUX_PANE: find the pane showing them via its `claude attach <id>` process.
if [ -z "$TMUX_PANE" ] || [ "$CLAUDE_CODE_SESSION_KIND" = bg ]; then
  TMUX_PANE=
  [ -t 0 ] && exit 0
  sid=$(sed -n 's/.*"session_id" *: *"\([^"]*\)".*/\1/p' | head -1)
  [ -z "$sid" ] && exit 0
  tty=$(ps -axo tty=,command= | awk -v sid="$sid" '
    { for (i = 2; i < NF; i++) if ($i == "attach" && length($(i+1)) >= 8 && index(sid, $(i+1)) == 1) { print $1; exit } }')
  [ -z "$tty" ] || [ "$tty" = "??" ] && exit 0
  TMUX_PANE=$(tmux list-panes -a -F '#{pane_tty} #{pane_id}' 2>/dev/null | awk -v t="/dev/$tty" '$1 == t { print $2; exit }')
fi
[ -z "$TMUX_PANE" ] && exit 0

win=$(tmux display -p -t "$TMUX_PANE" '#{window_id}')
pidfile="/tmp/claude-spinner-${win#@}.pid"

# busy: (re)start the spinner only if it isn't already running
if [ "$1" = busy ]; then
  read -r _ pid 2>/dev/null < "$pidfile" && [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && exit 0
  set -- start
fi

# Remember the window's original name once (e.g. "cld")
base=$(tmux show -wqv -t "$win" @cld_base)
if [ -z "$base" ]; then
  base=$(tmux display -p -t "$win" '#{window_name}')
  tmux set -w -t "$win" @cld_base "$base"
fi

stop_spinner() {
  local pid
  read -r _ pid 2>/dev/null < "$pidfile" && [ -n "$pid" ] && kill "$pid" 2>/dev/null
  rm -f "$pidfile"
}

# pidfile holds "<token> <pid>". Hooks can fire concurrently, so a loop only
# keeps spinning while the pidfile still carries its own token.
owns_pidfile() {
  local t
  read -r t _ 2>/dev/null < "$pidfile" && [ "$t" = "$token" ]
}

case "$1" in
  start)
    stop_spinner
    token=$$
    echo "$token" > "$pidfile"
    (
      frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
      i=0
      while owns_pidfile && tmux rename-window -t "$win" "$base ${frames[i]}" 2>/dev/null; do
        i=$(( (i + 1) % ${#frames[@]} ))
        sleep 0.25
      done
    ) </dev/null >/dev/null 2>&1 &
    echo "$token $!" > "$pidfile"
    ;;
  done) stop_spinner; tmux rename-window -t "$win" "$base ✓" ;;
  wait) stop_spinner; tmux rename-window -t "$win" "$base ?" ;;
  end)  stop_spinner; tmux rename-window -t "$win" "$base"; tmux set -wu -t "$win" @cld_base ;;
esac
