#!/usr/bin/env bats

# Each test gets its own tmux server, with no config so no watcher runs, and its socket in the test's own
# folder, which bats removes, so a run leaves no socket behind in the shared tmux folder
setup() {
  # Poll results go to files, so each test keeps them in its own folder
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  bin="$BATS_TEST_DIRNAME/../scripts/sidebar"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexec %s -S %s/tmux.sock -f /dev/null "$@"\n' "$(command -v tmux)" "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/tmux"
  chmod +x "$BATS_TEST_TMPDIR/bin/tmux"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  tmux new -d -s main -x 120 -y 40
  tmux new -d -s work -x 120 -y 40
  pane=$(tmux display -p -t main '#{pane_id}')
}

teardown() {
  tmux kill-server 2>/dev/null || true
}

@test "local sessions are spaces of this computer" {
  TMUX_PANE=$pane run "$bin" build
  [[ $output == *"session:main|"* ]]
  [[ $output == *"session:work|"* ]]
  [[ $output == *"This computer"* ]]
}

@test "agents are grouped by state, the most urgent first" {
  tmux set -p -t work @agent_state idle \; set -p -t work @agent_since "$(date +%s)"
  other=$(tmux split-window -d -P -F '#{pane_id}' -t work)
  tmux set -p -t "$other" @agent_state blocked
  TMUX_PANE=$pane run "$bin" build
  blocked=$(grep -n 'Blocked' <<<"$output" | cut -d: -f1)
  idle=$(grep -n 'Idle' <<<"$output" | cut -d: -f1)
  [ -n "$blocked" ] && [ "$blocked" -lt "$idle" ]
  [[ $output == *"pane:$other|"* ]]
}

@test "the sidebar leaves itself out" {
  tmux set -p -t "$pane" @agent_state idle
  TMUX_PANE=$pane run "$bin" build
  [[ $output != *"pane:$pane|"* ]]
}

@test "pinned machines show with no connection, each with a new row" {
  tmux set -g @agents-hosts 'legion m1-max'
  TMUX_PANE=$pane run "$bin" build
  [[ $output == *"host:legion|"*"legion"* ]]
  [[ $output == *"host:m1-max|"*"new"* ]]
  legion=$(grep -n 'host:legion|' <<<"$output" | head -1 | cut -d: -f1)
  m1=$(grep -n 'host:m1-max|' <<<"$output" | head -1 | cut -d: -f1)
  [ "$legion" -lt "$m1" ]
}

@test "headless sessions leave the spaces and show as working agents named after their worktree" {
  mkdir -p "$BATS_TEST_TMPDIR/worktrees/orch/internal-42-fix-login"
  tmux new -d -s orch-orch-internal-42 -c "$BATS_TEST_TMPDIR/worktrees/orch/internal-42-fix-login"
  tmux set -g @agents-headless-sessions 'orch-*'
  "$BATS_TEST_DIRNAME/../scripts/agents" watch &
  sleep 3
  kill $!
  TMUX_PANE=$pane run "$bin" build
  [[ $output != *"session:orch-orch-internal-42|"* ]]
  [[ $output == *"Working"* ]]
  [[ $output == *"orch"*"fix-login"* ]]
}

@test "a split of a server pane never runs what the server put in its title" {
  printf '#!/bin/sh\nsleep 30\n' > "$BATS_TEST_TMPDIR/bin/ssh"
  chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
  marker="$BATS_TEST_TMPDIR/pwned"
  tmux set -p -t "$pane" @remote_session s1 \; set -p -t "$pane" @ssh_host box \; select-pane -t "$pane" -T "u@box: /tmp';touch $marker;'"
  run "$BATS_TEST_DIRNAME/../scripts/split" h "$pane"
  [ "$status" -eq 0 ]
  sleep 1
  [ ! -e "$marker" ]
  [[ "$(tmux list-panes -t main -F '#{pane_start_command}' | tail -1)" == *"connect box '' ''" ]]
}

@test "tree opens a server pane's tree on the left and the same key closes it" {
  printf '#!/bin/sh\nsleep 30\n' > "$BATS_TEST_TMPDIR/bin/ssh"
  chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
  tmux set -p -t "$pane" @remote_session s1 \; set -p -t "$pane" @ssh_host box \; select-pane -t "$pane" -T "u@box: ~/code"
  "$BATS_TEST_DIRNAME/../scripts/tree" "$pane"
  [[ "$(tmux list-panes -t main -F '#{@agents_tree} #{pane_start_command}')" == *'1 ssh -t box "cd ~/code'* ]]
  "$BATS_TEST_DIRNAME/../scripts/tree" "$pane"
  [ "$(tmux list-panes -t main | wc -l | tr -d ' ')" -eq 1 ]
}

@test "a pinned machine lists its sessions this Mac has no window on, to reattach" {
  printf '#!/bin/sh\nprintf "%%s\\n" "s-open|1|/home/u|u@box: ~" "s-old|0|/home/u/code/orch|u@box: ~/code/orch" "bad;rm -rf ~|2|/tmp|x"\n' > "$BATS_TEST_TMPDIR/bin/ssh"
  chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
  tmux set -g @agents-hosts box
  other=$(tmux new-window -d -P -F '#{pane_id}' -t main)
  tmux set -p -t "$other" @remote_session s-open \; set -p -t "$other" @ssh_host box
  "$BATS_TEST_DIRNAME/../scripts/agents" poll-sessions
  TMUX_PANE=$pane run "$bin" build
  [[ $output != *"attach:box:s-open|"* ]]
  [[ $output == *"attach:box:s-old|"*"orch"*"detached"* ]]
  [[ $output == *"attach:box:badrm-rf|"*"elsewhere"* ]]
}

@test "a session open in a split counts as open, not detached" {
  printf '#!/bin/sh\nprintf "%%s\\n" "s-one|1|/home/u|x" "s-two|1|/home/u|x"\n' > "$BATS_TEST_TMPDIR/bin/ssh"
  chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
  tmux set -g @agents-hosts box
  a=$(tmux new-window -d -P -F '#{pane_id}' -t main)
  b=$(tmux split-window -d -P -F '#{pane_id}' -t "$a")
  tmux set -p -t "$a" @remote_session s-one \; set -p -t "$a" @ssh_host box \; set -p -t "$b" @remote_session s-two \; set -p -t "$b" @ssh_host box
  "$BATS_TEST_DIRNAME/../scripts/agents" poll-sessions
  TMUX_PANE=$pane run "$bin" build
  [[ $output != *"attach:box:"* ]]
}

@test "a pinned machine shows the cpu, memory and load it reports, and only numbers" {
  printf '#!/bin/sh\ncat >/dev/null\nprintf "%%s\\n" "--stats--" "$STATS"\n' > "$BATS_TEST_TMPDIR/bin/ssh"
  chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
  tmux set -g @agents-hosts box
  STATS='12|45|0.30' "$BATS_TEST_DIRNAME/../scripts/agents" poll-sessions
  TMUX_PANE=$pane run "$bin" build
  [[ $output == *"host:box|"*"12% 45% 0.30"* ]]
  STATS="$(printf '9|1|1\033]52;c;eA==\007')" "$BATS_TEST_DIRNAME/../scripts/agents" poll-sessions
  [ ! -e "$XDG_STATE_HOME/tmux-agents/stats_box" ]
}

@test "with sessions as tabs, this computer lists the windows of the sidebar's session" {
  tmux set -g @agents-tabs sessions
  tmux rename-window -t main:0 editor
  second=$(tmux new-window -d -P -F '#{pane_id}' -t main -n logs)
  TMUX_PANE=$pane run "$bin" build
  [[ $output == *"pane:$second|"*"logs"* ]]
  [[ $output == *"editor"* ]]
  [[ $output != *"session:work|"* ]]
}

@test "this computer lists no windows or panes unless @agents-sidebar-panes is on" {
  tmux split-window -d -t main
  TMUX_PANE=$pane run "$bin" build
  [[ $output != *"window:"* ]]
  [[ $output != *"├"* ]]
}

@test "with @agents-sidebar-panes on, a split window lists its panes under it, leaving the sidebar out" {
  tmux set -g @agents-sidebar-panes on
  tmux rename-window -t main:0 editor
  a=$(tmux split-window -d -P -F '#{pane_id}' -t main)
  b=$(tmux split-window -d -P -F '#{pane_id}' -t main)
  win=$(tmux display -p -t main '#{window_id}')
  TMUX_PANE=$pane run "$bin" build
  [[ $output == *"session:main|"*"window:$win|"*"editor"* ]]
  [[ $(grep "^pane:$a|" <<<"$output" | head -1) == *[├└]* ]]
  [[ $(grep "^pane:$b|" <<<"$output" | head -1) == *[├└]* ]]
  [ "$(grep -c '└' <<<"$output")" -eq 1 ]
  [[ $output != *"pane:$pane|"* ]]
}

@test "with @agents-sidebar-panes on, a window with one pane is a row that goes to that pane" {
  tmux set -g @agents-sidebar-panes on
  work=$(tmux display -p -t work '#{pane_id}')
  TMUX_PANE=$pane run "$bin" build
  [[ $output == *"session:work|"*"pane:$work|"* ]]
  [[ $output != *"window:$(tmux display -p -t work '#{window_id}')|"* ]]
}

@test "sessions come in index order, like the tabs and the number keys, with or without panes" {
  tmux new -d -s aaa -x 120 -y 40
  for mode in off on; do
    tmux set -g @agents-sidebar-panes "$mode"
    TMUX_PANE=$pane run "$bin" build
    main=$(grep -n '^session:main|' <<<"$output" | cut -d: -f1)
    work=$(grep -n '^session:work|' <<<"$output" | cut -d: -f1)
    aaa=$(grep -n '^session:aaa|' <<<"$output" | cut -d: -f1)
    [ -n "$aaa" ] && [ "$main" -lt "$work" ] && [ "$work" -lt "$aaa" ]
  done
}

@test "a session's tab mark is the most urgent alert among its windows" {
  w1=$(tmux new-window -d -P -F '#{window_id}' -t work)
  w2=$(tmux new-window -d -P -F '#{window_id}' -t work)
  tmux set -w -t "$w1" @agent_alert done \; set -w -t "$w2" @agent_alert blocked
  "$BATS_TEST_DIRNAME/../scripts/agents" roll-up
  [ "$(tmux show -qv -t work @agent_session_alert)" = blocked ]
  [ -z "$(tmux show -qv -t main @agent_session_alert)" ]
  tmux set -wu -t "$w2" @agent_alert
  "$BATS_TEST_DIRNAME/../scripts/agents" roll-up
  [ "$(tmux show -qv -t work @agent_session_alert)" = done ]
}

@test "end-session kills only the named session on its server, and refuses an odd name" {
  log="$BATS_TEST_TMPDIR/ssh.log"
  printf '#!/bin/sh\ncat >/dev/null 2>&1 </dev/null\nprintf "%%s|" "$@" >> %s\necho >> %s\n' "$log" "$log" > "$BATS_TEST_TMPDIR/bin/ssh"
  chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
  run "$BATS_TEST_DIRNAME/../scripts/agents" end-session box s-old
  [ "$status" -eq 0 ]
  [[ "$(head -1 "$log")" == *"|box|tmux kill-session -t '=s-old'|" ]]
  : > "$log"
  run "$BATS_TEST_DIRNAME/../scripts/agents" end-session box "x';rm -rf ~;'"
  [ "$status" -eq 2 ]
  [ ! -s "$log" ]
}

@test "in the pane tree, a pane on a server reads as its host, also one connect opened" {
  tmux set -g @agents-sidebar-panes on
  tmux split-window -d -t main
  remote=$(tmux split-window -d -P -F '#{pane_id}' -t main)
  tmux set -p -t "$remote" @remote_session s1 \; set -p -t "$remote" @ssh_host box
  TMUX_PANE=$pane run "$bin" build
  [[ $output == *"pane:$remote|"*"box"*"ssh"* ]]
}

@test "reap closes a sidebar left alone in its window, and the session with it" {
  tmux set -p -t work @agent_sidebar 1
  run "$bin" reap
  [ "$status" -eq 0 ]
  run tmux has-session -t work
  [ "$status" -ne 0 ]
  tmux has-session -t main
}

@test "reap leaves a sidebar that has a pane next to it" {
  tmux set -p -t work @agent_sidebar 1
  tmux split-window -d -t work
  run "$bin" reap
  [ "$status" -eq 0 ]
  [ "$(tmux list-panes -t work | wc -l | tr -d ' ')" -eq 2 ]
}

@test "closing the last pane next to a sidebar closes the window through the hooks" {
  for hook in pane-exited after-kill-pane; do
    tmux set-hook -g "${hook}[70]" "run-shell -b '$bin reap'"
  done
  tmux set -p -t work @agent_sidebar 1
  other=$(tmux split-window -d -P -F '#{pane_id}' -t work)
  tmux kill-pane -t "$other"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if ! tmux has-session -t work 2>/dev/null; then
      break
    fi
    sleep 0.2
  done
  run tmux has-session -t work
  [ "$status" -ne 0 ]
}

@test "a new watcher takes over and the one already running stops" {
  tmux set -g @agents-interval 1
  "$BATS_TEST_DIRNAME/../scripts/agents" watch &
  old=$!
  sleep 1
  "$BATS_TEST_DIRNAME/../scripts/agents" watch &
  new=$!
  sleep 3
  [ "$(tmux show -gqv @agent_watch_pid)" = "$new" ]
  ! kill -0 "$old" 2>/dev/null
  kill -0 "$new"
  kill "$new"
}
