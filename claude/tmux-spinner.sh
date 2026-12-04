#!/usr/bin/env bash
# usage: tmux-spinner.sh start|busy|done|wait|end

# Background (daemon-hosted) sessions don't run inside the pane, so they have no
# TMUX_PANE. The pane viewing one (`claude agents` / `claude attach`) carries the
# session's name as its pane title, so find the pane whose title matches.
if [ -z "$TMUX_PANE" ] || [ "$CLAUDE_CODE_SESSION_KIND" = bg ]; then
  TMUX_PANE=
  [ -t 0 ] && exit 0
  sid=$(sed -n 's/.*"session_id" *: *"\([^"]*\)".*/\1/p' | head -1)
  [ -n "$sid" ] || exit 0
  jobs="$HOME/.claude/jobs"
  state="${CLAUDE_JOB_DIR:-$jobs/${sid:0:8}}/state.json"

  # title_in <pane title> <state.json...>: is that title the name of one of those sessions?
  title_in() {
    local title=$1 t; shift
    # the title may carry a leading status glyph ("✳ name"): try with and without it
    for t in "$title" "${title#* }"; do
      t=${t//\\/\\\\}; t=${t//\"/\\\"}
      [ -n "$t" ] && grep -qsF "\"name\": \"$t\"" "$@" && return 0
    done
    return 1
  }

  panes=$(tmux list-panes -a -F '#{pane_id}|#{pane_tty}|#{@cld_sid}|#{pane_title}' 2>/dev/null)
  found=
  # 1. the pane titled with this session's name
  while IFS='|' read -r pane tty cached title; do
    title_in "$title" "$state" && { found=$pane; break; }
  done <<< "$panes"
  # 2. the pane this session was last seen in, unless it now shows another session
  if [ -z "$found" ]; then
    while IFS='|' read -r pane tty cached title; do
      [ "$cached" = "$sid" ] && ! title_in "$title" "$jobs"/*/state.json && { found=$pane; break; }
    done <<< "$panes"
  fi
  # 3. a brand-new session has no name yet: take the only viewer pane that isn't
  #    showing a named session
  if [ -z "$found" ] && ! grep -qs '"name": "' "$state"; then
    viewers=$(ps -axo tty=,command= | awk '/claude (agents|attach)/ { print "/dev/" $1 }')
    n=0
    while IFS='|' read -r pane tty cached title; do
      echo "$viewers" | grep -qx "$tty" || continue
      title_in "$title" "$jobs"/*/state.json && continue
      n=$((n + 1)); cand=$pane
    done <<< "$panes"
    [ "$n" = 1 ] && found=$cand
  fi

  if [ -z "$found" ]; then
    [ "$1" = busy ] || echo "$(date '+%F %T') $1 sid=$sid: no pane found; name: $(grep -s '"name"' "$state" | tr -s ' '); panes: $(echo "$panes" | tr '\n' ';')" >> /tmp/claude-spinner.log
    exit 0
  fi
  tmux set -p -t "$found" @cld_sid "$sid"
  TMUX_PANE=$found
fi
[ -z "$TMUX_PANE" ] && exit 0

win=$(tmux display -p -t "$TMUX_PANE" '#{window_id}')
pidfile="/tmp/claude-spinner-${win#@}.pid"

# busy: (re)start the spinner only if it isn't already running
if [ "$1" = busy ]; then
  read -r _ pid 2>/dev/null < "$pidfile" && [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && exit 0
  set -- start
fi

# Set $base to the window's current name minus any status we appended, so a
# manual rename is picked up. Fails if the window is gone.
read_base() {
  base=$(tmux display -p -t "$win" '#{window_name}' 2>/dev/null) || return 1
  case "$base" in
    *" ✓"|*" ?"|*" ⠋"|*" ⠙"|*" ⠹"|*" ⠸"|*" ⠼"|*" ⠴"|*" ⠦"|*" ⠧"|*" ⠇"|*" ⠏") base=${base% *} ;;
  esac
}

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
      while owns_pidfile && read_base && tmux rename-window -t "$win" "$base ${frames[i]}" 2>/dev/null; do
        i=$(( (i + 1) % ${#frames[@]} ))
        sleep 0.25
      done
    ) </dev/null >/dev/null 2>&1 &
    echo "$token $!" > "$pidfile"
    ;;
  done) stop_spinner; read_base && tmux rename-window -t "$win" "$base ✓" ;;
  wait) stop_spinner; read_base && tmux rename-window -t "$win" "$base ?" ;;
  end)  stop_spinner; read_base && tmux rename-window -t "$win" "$base"; tmux set -wu -t "$win" @cld_base ;;
esac
