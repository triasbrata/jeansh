# What up.sh and down.sh share. Sourced, not run.
dir="${WREN_PYROSCOPE_DIR:-$HOME/Library/Application Support/wren-pyroscope}"
port="${WREN_PYROSCOPE_PORT:-4040}"
bin="$dir/bin/pyroscope"

# The pid of the server this folder's up.sh started, if it is still that one: a
# number left in the file may have gone to another program since.
running() {
  local pid cmd
  pid="$(cat "$dir/pid" 2>/dev/null)" || return 1
  cmd="$(ps -p "$pid" -o command= 2>/dev/null)" || return 1
  case "$cmd" in "$bin "*) echo "$pid" ;; *) return 1 ;; esac
}
