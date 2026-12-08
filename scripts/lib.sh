# Shared by the watcher and the sidebar, sourced, not run
sep=$'\x1f'
ssh_cmds='^(ssh|mosh-client)$'
agent_cmds='^(claude|codex|opencode)$'

# Prints the host of an ssh command line, skipping options that take a value
ssh_target() {
  local a skip= host=
  set -f
  set -- $1
  set +f
  shift
  for a in "$@"; do
    if [[ -n $skip ]]; then
      skip=
      continue
    fi

    case $a in
      (-[BbcDEeFIiJLlmOoPpQRSWw]) skip=1 ;;
      (-*) ;;
      (*) host=$a; break ;;
    esac
  done
  echo "${host#*@}"
}

# Prints the host an ssh pane points at, from its own process or the ssh it started
ssh_host_of() {
  local args
  args=$(printf '%s\n' "$2" | awk -v p="$1" '($1 == p || $2 == p) && $3 ~ /^ssh$|\/ssh$/ { $1 = $2 = ""; print; exit }')
  ssh_target "${args#"${args%%[![:space:]]*}"}"
}

# A title comes from whatever runs in the pane, a server too, so only plain text of it ever reaches a screen
plain() {
  printf '%s' "${1//[[:cntrl:]]/}"
}

# Agents prefix their title with a state glyph, ✳ idle or ◐ working, which is noise in a name
clean_title() {
  local t
  t=$(plain "$1")
  while [[ $t =~ ^[^[:alnum:][:space:]]+[[:space:]]+(.*)$ ]]; do
    t=${BASH_REMATCH[1]}
  done
  echo "$t"
}

# True when a session matches one of the space separated globs in @agents-headless-sessions
headless_session() {
  local p pats
  read -r -a pats <<EOF
$2
EOF
  for p in ${pats[@]+"${pats[@]}"}; do
    if [[ $1 == $p ]]; then
      return 0
    fi
  done
  return 1
}

# A runner that works in a worktree names the task after its folder, minus a leading id like internal-596326- or gh-issue-4133-
task_name() {
  local slug=${1##*/}
  if [[ $slug =~ ^[A-Za-z][A-Za-z-]*-[0-9]+-(.+)$ ]]; then
    slug=${BASH_REMATCH[1]}
  fi
  echo "$slug"
}

# An escape for a colour, kind 38 for text or 48 for background, from a #rrggbb theme value or a 256 colour fallback
colour() {
  if [[ $2 =~ ^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$ ]]; then
    printf '\e[%s;2;%d;%d;%dm' "$1" "0x${BASH_REMATCH[1]}" "0x${BASH_REMATCH[2]}" "0x${BASH_REMATCH[3]}"
  else
    printf '\e[%s;5;%sm' "$1" "$3"
  fi
}

# Reads the @thm_* palette a tmux theme sets, so the sidebar and picker follow it, with fixed colours when there is none
load_palette() {
  local muted fg green alert yellow blue surface dim badges
  IFS='|' read -r muted fg green alert yellow blue surface dim badges <<EOF
$(tmux display -p '#{@thm_muted}|#{@thm_fg}|#{@thm_green}|#{@thm_alert}|#{@thm_yellow}|#{@thm_blue}|#{@thm_surface}|#{@thm_bg_dim}|#{@thm_badges}')
EOF
  c_head=$(colour 38 "$muted" 245)
  c_meta=$(colour 38 "$muted" 242)
  c_name=$(colour 38 "$fg" 252)
  c_on=$(colour 38 "$green" 71)
  c_blocked=$(colour 38 "$alert" 203)
  c_working=$(colour 38 "$yellow" 179)
  c_asking=$(colour 38 "$blue" 75)
  c_idle=$(colour 38 "$muted" 245)
  c_sel=$(colour 48 "$surface" 236)
  c_badge_fg=$(colour 38 "$dim" 255)
  read -r -a badge_list <<EOF
$badges
EOF
}

# True when a title starts with an agent's state glyph and a space, like "✳ Fix login" or "◐ Fix login"
agent_title() {
  [[ $1 =~ ^[^[:alnum:][:space:]]+[[:space:]] ]]
}

# The agent behind a pane's foreground process, through a wrapper like passbox. The pane runs the wrapper and
# the wrapper runs the agent, and the agent is what the plugin tracks
agent_of() {
  local pid=$1 ps_out=$2 out=
  [[ -z $ps_out ]] && return 0
  out=$(_agent_of_walk "$pid" "$ps_out" 0)
  [[ -n $out ]] && printf '%s\n' "$out"
  return 0
}

_agent_of_walk() {
  local cur=$1 ps_out=$2 depth=$3 args base child out
  [[ $depth -ge 8 ]] && return 1
  args=$(printf '%s\n' "$ps_out" | awk -v p="$cur" '$1 == p { sub(/^[ ]*[0-9]+[ ]+[0-9]+[ ]+/, "", $0); print }')
  [[ -z $args ]] && return 1
  base=${args%% *}
  base=${base##*/}
  case $base in
    (claude|codex|opencode)
      printf '%s\n' "$base"
      return 0
      ;;
  esac
  while IFS=$'\n' read -r child; do
    [[ -z $child ]] && continue
    if out=$(_agent_of_walk "$child" "$ps_out" $(( depth + 1 ))); then
      printf '%s\n' "$out"
      return 0
    fi
  done <<EOF
$(printf '%s\n' "$ps_out" | awk -v p="$cur" '$2 == p { print $1 }')
EOF
  return 1
}

# The user ssh logs in as, from the target or the ssh config, resolved locally without connecting
ssh_user_of() {
  if [[ $1 == *@* ]]; then
    echo "${1%%@*}"
    return
  fi

  ssh -G "$1" 2>/dev/null | awk '$1 == "user" { print $2; exit }'
}

# Prints user@host and the folder its title shows for a pane on a server, and fails for a local pane
remote_of() {
  local cmd host user rsess pid title folder=''
  IFS=$sep read -r cmd host user rsess pid title <<EOF
$(tmux display -p -t "$1" "#{pane_current_command}$sep#{@ssh_host}$sep#{@ssh_user}$sep#{@remote_session}$sep#{pane_pid}$sep#{pane_title}")
EOF
  if [[ ! $cmd =~ $ssh_cmds && -z $rsess ]]; then
    return 1
  fi

  if [[ -z $host ]]; then
    host=$(ssh_host_of "$pid" "$(ps -A -o pid=,ppid=,args=)")
  fi

  if [[ -z $host ]]; then
    return 1
  fi

  # The title comes from the server, so take only plain path characters from it
  title=$(plain "$title")
  if [[ $title =~ :[[:space:]]*(~|~?/[A-Za-z0-9._/~-]*)$ ]]; then
    folder=${BASH_REMATCH[1]}
  fi
  printf '%s%s%s\n' "${user:+$user@}$host" "$sep" "$folder"
}

# The cd a server runs before a command, quoted for its shell, with ~ left for that shell to expand
remote_cd() {
  if [[ $1 == "~" ]]; then
    printf 'cd ~ 2>/dev/null; '
  elif [[ $1 == "~/"* ]]; then
    printf 'cd ~/%q 2>/dev/null; ' "${1#\~/}"
  elif [[ -n $1 ]]; then
    printf 'cd %q 2>/dev/null; ' "$1"
  fi
}

option() {
  local v
  v=$(tmux show -gqv "$1")
  echo "${v:-$2}"
}

# Poll results live in files, not tmux options, since tmux redraws every attached client after any
# set-option, and a value that changes each minute would flash the whole screen each minute
state_dir() {
  printf '%s' "${XDG_STATE_HOME:-$HOME/.local/state}/tmux-agents"
}

state_read() {
  cat "$(state_dir)/$1" 2>/dev/null
}

# Writes a value in one rename, and not at all when it is unchanged
state_write() {
  local d f tmp
  d=$(state_dir)
  f=$d/$1
  mkdir -p "$d"
  if [[ -f $f && "$(cat "$f")" == "$2" ]]; then
    return
  fi

  tmp=$(mktemp "$f.XXXXXX") && printf '%s' "$2" >"$tmp" && mv -f "$tmp" "$f"
}

state_clear() {
  rm -f "$(state_dir)/$1"
}

# Prints an OSC 7577 report telling the terminal how to start this program again, or with --clear that it should
# not. Nothing without the terminal's token, and the owner is the calling script
resume_report() {
  local body argv='' a mac
  if [[ -z ${OSC7577_TOKEN:-} ]]; then
    return 0
  fi

  if [[ $1 == --clear ]]; then
    body="pid=$$:time=$(date +%s):clear=1"
  else
    for a in "$@"; do
      argv+="${argv:+,}$(printf '%s' "$a" | base64 | tr -d '\n')"
    done
    body="pid=$$:time=$(date +%s):argv=$argv"
  fi
  if command -v sha256sum >/dev/null; then
    mac=$(printf '%s:%s' "$body" "$OSC7577_TOKEN" | sha256sum | cut -d' ' -f1)
  else
    mac=$(printf '%s:%s' "$body" "$OSC7577_TOKEN" | shasum -a 256 | cut -d' ' -f1)
  fi
  printf '\033]7577;%s:mac=%s\033\134' "$body" "$mac"
}
