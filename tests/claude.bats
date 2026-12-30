#!/usr/bin/env bats

# Claude's own session list, from a fake claude that prints list.json, on a private tmux server. Commands here
# name its socket, and the scripts reach it through a tmux in the test's own folder
setup() {
  root="$BATS_TEST_DIRNAME/.."
  dir=${BATS_TEST_TMPDIR:?}
  sock="$dir/tmux.sock"
  sep=$'\x1f'
  export HOME="$dir/home" XDG_STATE_HOME="$dir/state"
  mkdir -p "$HOME" "$dir/bin" "$dir/app"
  tmux_bin=$(command -v tmux)
  printf '#!/bin/sh\nexec %s -S %s -f /dev/null "$@"\n' "$tmux_bin" "$sock" > "$dir/bin/tmux"
  # claude agents prints the list, anything else is a session that stays open
  printf '#!/bin/sh\nif [ "$1" = agents ]; then cat %s/list.json; exit; fi\nsleep 60\n' "$dir" > "$dir/bin/claude"
  # Notifications are written down, not shown
  printf '#!/bin/sh\necho "$*" >> %s/notes\n' "$dir" > "$dir/bin/terminal-notifier"
  chmod +x "$dir/bin/"*
  [ -x "$dir/bin/tmux" ]
  PATH="$dir/bin:$PATH"
  "$tmux_bin" -S "$sock" -f /dev/null new -d -s main -x 120 -y 40 -c "$dir/app"
  "$tmux_bin" -S "$sock" set -g @agents-interval 1
  pane=$("$tmux_bin" -S "$sock" display -p -t main '#{pane_id}')
  watcher=
}

teardown() {
  if [ -n "$watcher" ]; then
    kill "$watcher" 2>/dev/null || true
  fi
  "$tmux_bin" -S "$sock" kill-server 2>/dev/null || true
}

list() {
  printf '%s\n' "$1" > "$dir/list.new"
  mv "$dir/list.new" "$dir/list.json"
}

background() {
  list "[{\"pid\":${2:-1},\"id\":\"58f393f2\",\"cwd\":\"/w/shop/.claude/worktrees/x\",\"kind\":\"background\",\"name\":\"fix login\",\"state\":\"$1\"}]"
}

watch() {
  "$root/scripts/agents" watch 3>&- &
  watcher=$!
}

# Retries a check for up to 15 seconds, since a quiet list is read every 10
eventually() {
  local _
  for _ in $(seq 75); do
    if "$@"; then
      return 0
    fi
    sleep 0.2
  done
  return 1
}

state_is() {
  [ "$("$tmux_bin" -S "$sock" show -pqv -t "$pane" @agent_state)" = "$1" ]
}

bg_is() {
  [ "$(cut -d "$sep" -f2 "$XDG_STATE_HOME/tmux-agents/claude_bg" 2>/dev/null)" = "$1" ]
}

lib() {
  bash -c 'source "$1/scripts/lib.sh"; shift; "$@"' _ "$root" "$@"
}

@test "the list folds status, what it waits for and background state into ours, as plain text" {
  list '[{"pid":1,"kind":"interactive","status":"busy"},
    {"pid":2,"kind":"interactive","status":"waiting","waitingFor":"permission prompt"},
    {"pid":3,"kind":"interactive","status":"waiting","waitingFor":"input needed"},
    {"pid":4,"id":"a1","kind":"background","status":"idle","state":"blocked"},
    {"id":"a2","kind":"background","state":"done","name":"x\u001f\u001b]52;c\ny"}]'
  run lib claude_sessions
  [ "$status" -eq 0 ]
  [ "$(cut -d "$sep" -f4 <<<"$output" | tr '\n' ' ')" = "working blocked asking blocked done " ]
  [ "$(tail -1 <<<"$output" | cut -d "$sep" -f8-)" = "x]52;cy" ]
}

@test "a Claude that cannot list, or the option off, fails so the screen is read" {
  list 'error: unknown option --json'
  run lib claude_sessions
  [ "$status" -ne 0 ]
  list '[]'
  run lib claude_sessions
  [ "$status" -eq 0 ]
  "$tmux_bin" -S "$sock" set -g @agents-session-list off
  run lib claude_sessions
  [ "$status" -ne 0 ]
}

@test "a session is matched to its pane through a shell, and an attach by its id" {
  sessions="30${sep}${sep}interactive${sep}working${sep}${sep}s-1
40${sep}${sep}interactive${sep}idle${sep}${sep}s-nested
9${sep}bg1${sep}background${sep}blocked${sep}${sep}s-2
99${sep}${sep}interactive${sep}idle${sep}${sep}s-elsewhere"
  ps="   10     1 -zsh
   30    10 claude
   40    30 claude
   20     1 -zsh
   50    20 /usr/local/bin/claude attach bg1
   99     1 claude"
  run lib claude_panes "$sessions" "$ps" "%1 10
%2 20"
  [ "$(sort <<<"$output")" = "%1${sep}working${sep}${sep}s-1
%2${sep}blocked${sep}bg1${sep}s-2" ]
}

@test "a pane takes its state from the list, whatever its screen says" {
  pid=$("$tmux_bin" -S "$sock" display -p -t "$pane" '#{pane_pid}')
  list "[{\"pid\":$pid,\"kind\":\"interactive\",\"status\":\"waiting\",\"waitingFor\":\"permission prompt\"}]"
  watch
  eventually state_is blocked
  list "[{\"pid\":$pid,\"kind\":\"interactive\",\"status\":\"busy\"}]"
  eventually state_is working
  list "[{\"pid\":$pid,\"kind\":\"interactive\",\"status\":\"idle\"}]"
  eventually state_is waiting
}

@test "a background session shows with the agents, notifies when it needs you, and leaves when stopped" {
  background working
  watch
  eventually bg_is working
  TMUX_PANE=$pane run "$root/scripts/sidebar" build
  [[ $output == *"claude:58f393f2|"*"shop"*"fix login"* ]]
  [ ! -e "$dir/notes" ]
  background blocked
  eventually bg_is blocked
  eventually grep -q 'claude · shop.*fix login.*needs you · background' "$dir/notes"
  background stopped
  eventually bg_is ''
}

@test "a background session that failed shows as blocked, and old finished ones never come back" {
  background done ''
  sed -i.bak 's/"pid":1,//' "$dir/list.json"
  watch
  eventually test -f "$XDG_STATE_HOME/tmux-agents/claude_bg"
  bg_is ''
  background working
  eventually bg_is working
  background failed
  eventually bg_is blocked
  grep -q 'failed' "$XDG_STATE_HOME/tmux-agents/claude_bg"
}

@test "a background session attached in a pane leaves its own row to that pane" {
  "$tmux_bin" -S "$sock" set -p -t "$pane" @agent_bg 58f393f2
  mkdir -p "$XDG_STATE_HOME/tmux-agents"
  printf '58f393f2%sblocked%s1%sshop%sfix login%s\n' "$sep" "$sep" "$sep" "$sep" "$sep" > "$XDG_STATE_HOME/tmux-agents/claude_bg"
  TMUX_PANE=$pane run "$root/scripts/sidebar" build
  [[ $output != *"claude:58f393f2|"* ]]
}

@test "an exact session id is saved only when it has a transcript" {
  # tmux names the pane after its process, and a copy of bash called claude passes for Claude
  src=$(type -a -p bash | grep -v '^/bin/' | head -1)
  mkdir -p "$dir/fake"
  cp "${src:-$(command -v bash)}" "$dir/fake/claude"
  p=$("$tmux_bin" -S "$sock" new-window -d -P -F '#{pane_id}' -t main -c "$dir/app" "'$dir/fake/claude' -c 'while :; do sleep 1; done'")
  sleep 0.5
  pid=$("$tmux_bin" -S "$sock" display -p -t "$p" '#{pane_pid}')
  app=$("$tmux_bin" -S "$sock" display -p -t "$p" '#{pane_current_path}')
  sid=11111111-2222-3333-4444-555555555555
  list "[{\"pid\":$pid,\"kind\":\"interactive\",\"status\":\"idle\",\"sessionId\":\"$sid\"}]"
  "$root/scripts/resume" save
  grep -q "claude$sep$" "$XDG_STATE_HOME/tmux-agents/resume"
  proj="$HOME/.claude/projects/$(printf '%s' "$app" | tr -c 'A-Za-z0-9' '-')"
  mkdir -p "$proj"
  : > "$proj/$sid.jsonl"
  "$root/scripts/resume" save
  grep -q "claude$sep$sid$" "$XDG_STATE_HOME/tmux-agents/resume"
}

@test "a pane attached to a background session is saved to attach again" {
  src=$(type -a -p bash | grep -v '^/bin/' | head -1)
  mkdir -p "$dir/fake"
  cp "${src:-$(command -v bash)}" "$dir/fake/claude"
  # The copy of bash runs a script named attach, so its arguments read like the real command
  printf 'while :; do sleep 1; done\n' > "$dir/app/attach"
  "$tmux_bin" -S "$sock" new-window -d -t main -c "$dir/app" "'$dir/fake/claude' attach 58f393f2"
  sleep 0.5
  background blocked
  "$root/scripts/resume" save
  grep -q "attach${sep}58f393f2$" "$XDG_STATE_HOME/tmux-agents/resume"
}

@test "a background session that died while blocked never shows, Claude keeps its last state" {
  background blocked
  sed -i.bak 's/"pid":1,//' "$dir/list.json"
  watch
  eventually test -f "$XDG_STATE_HOME/tmux-agents/claude_bg"
  sleep 1
  bg_is ''
}

@test "an attached pane keeps its tag while the list cannot be read" {
  "$tmux_bin" -S "$sock" set -p -t "$pane" @agent_bg 58f393f2
  list 'error: unknown option --json'
  watch
  sleep 3
  [ "$("$tmux_bin" -S "$sock" show -pqv -t "$pane" @agent_bg)" = 58f393f2 ]
}

@test "a separator in a folder name never reaches arithmetic as code" {
  src=$(type -a -p bash | grep -v '^/bin/' | head -1)
  mkdir -p "$dir/fake" "$dir/x${sep}now[\$(touch $dir/pwned)]"
  cp "${src:-$(command -v bash)}" "$dir/fake/claude"
  "$tmux_bin" -S "$sock" new-window -d -t main -c "$dir/x${sep}now[\$(touch $dir/pwned)]" "'$dir/fake/claude' -c 'while :; do sleep 1; done'"
  list '[]'
  watch
  sleep 4
  [ ! -e "$dir/pwned" ]
  kill -0 "$watcher"
}
