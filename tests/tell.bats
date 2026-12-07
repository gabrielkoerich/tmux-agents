#!/usr/bin/env bats

# Each test gets its own tmux server, with no config so no watcher runs, and its socket in the test's own
# folder, which bats removes, so a run leaves no socket behind in the shared tmux folder
setup() {
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  bin="$BATS_TEST_DIRNAME/../scripts/tell"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexec %s -S %s/tmux.sock -f /dev/null "$@"\n' "$(command -v tmux)" "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/tmux"
  chmod +x "$BATS_TEST_TMPDIR/bin/tmux"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  tmux new -d -s main -x 200 -y 40 cat
  one=$(tmux display -p -t main '#{pane_id}')
  two=$(tmux split-window -d -P -F '#{pane_id}' -t main cat)
  shell=$(tmux split-window -d -P -F '#{pane_id}' -t main cat)
  tmux set -p -t "$one" @agent_state idle \; select-pane -t "$one" -T '✳ Fix login'
  tmux set -p -t "$two" @agent_state working \; select-pane -t "$two" -T '◐ Review the ledger'
}

teardown() {
  tmux kill-server 2>/dev/null || true
}

screen() {
  tmux capture-pane -p -J -t "$1"
}

@test "rows lists the panes with an agent and no other" {
  run "$bin" rows
  [[ $output == *"$one"* ]]
  [[ $output == *"$two"* ]]
  [[ $output != *"$shell"* ]]
  [[ $output == *"Review the ledger"* ]]
}

@test "rows leaves out the pane it is given, and with local the agents on a server" {
  tmux set -p -t "$two" @ssh_host vps
  run "$bin" rows "$one"
  [[ $output != *"$one"* ]]
  [[ $output == *"$two"* ]]
  run "$bin" rows '' local
  [[ $output == *"$one"* ]]
  [[ $output != *"$two"* ]]
}

@test "tell types the message into the agent's pane, under a line that names the sender" {
  TMUX_PANE=$one run "$bin" "$two" check the import
  [ "$status" -eq 0 ]
  sleep 0.3
  out=$(screen "$two")
  [[ $out == *"From the agent in tmux pane $one"* ]]
  [[ $out == *"not from the user"* ]]
  [[ $out == *"scripts/tell' $one"* ]]
  [[ $out == *"check the import"* ]]
}

@test "tell reads the message from stdin when it gets none" {
  TMUX_PANE=$one run bash -c "printf 'two\nlines' | '$bin' '$two'"
  [ "$status" -eq 0 ]
  sleep 0.3
  out=$(screen "$two")
  [[ $out == *"two"* ]]
  [[ $out == *"lines"* ]]
}

@test "an agent on a server is asked to answer on its screen, it cannot run tell" {
  tmux set -p -t "$two" @ssh_host vps
  TMUX_PANE=$one run "$bin" "$two" hello
  [ "$status" -eq 0 ]
  sleep 0.3
  out=$(screen "$two")
  [[ $out == *"answer here"* ]]
  [[ $out != *"scripts/tell'"* ]]
}

@test "tell refuses a pane with no agent, its own pane and an odd id" {
  TMUX_PANE=$one run "$bin" "$shell" hello
  [ "$status" -eq 2 ]
  TMUX_PANE=$one run "$bin" "$one" hello
  [ "$status" -eq 2 ]
  TMUX_PANE=$one run "$bin" '%1; kill-server' hello
  [ "$status" -eq 2 ]
  [[ $(screen "$shell") != *hello* ]]
}

@test "tell refuses an empty message" {
  TMUX_PANE=$one run "$bin" "$two" ''
  [ "$status" -eq 2 ]
}

@test "the brief carries your message, the other agent's pane and the command to reach it" {
  run "$bin" brief "$one" "$two" 'agree on the schema'
  [[ $output == "agree on the schema"* ]]
  [[ $output == *"tmux pane $two"* ]]
  [[ $output == *"Review the ledger"* ]]
  [[ $output == *"scripts/tell' $two"* ]]
  [[ $output == *"your pane is $one"* ]]
}

@test "the brief for an agent on a server says to read its answer from the pane" {
  tmux set -p -t "$two" @ssh_host vps
  run "$bin" brief "$one" "$two" ''
  [[ $output == "Talk to the agent"* ]]
  [[ $output == *"capture-pane -p -J -t '$two'"* ]]
  [[ $output != *"your pane is"* ]]
}
