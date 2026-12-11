#!/usr/bin/env bash
# Shared fixtures for the vmbackup bats suite.
# The fixtures set globals and define functions that the tests and the code
# under test use by name, from files ShellCheck does not follow (SC2034, SC2329).
# shellcheck disable=SC2034,SC2329
# vmbackup itself does not enable set -e. call() runs a function that way so
# a non-zero wait or rclone status is captured instead of aborting the caller.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export ROOT

# Run every test in the C locale. numfmt, sort and date follow the host
# locale, and under a comma-decimal one (de_DE, sl_SI) the byte helpers return
# different numbers. transfer_utils.bats pins that under its own locale.
export LC_ALL=C

call() {
  set +e
  "$@"
  status=$?
  set -e
  return 0
}

assert_eq() {
  local actual=$1 expected=$2
  if [[ $actual != "$expected" ]]; then
    printf 'expected [%s]\nactual   [%s]\n' "$expected" "$actual" >&2
    return 1
  fi
}

assert_contains() {
  local haystack=$1 needle=$2
  if [[ $haystack != *"$needle"* ]]; then
    printf 'missing [%s] in:\n%s\n' "$needle" "$haystack" >&2
    return 1
  fi
}

assert_file_has() {
  local file=$1 needle=$2
  if ! grep -F -q -e "$needle" "$file"; then
    printf 'missing [%s] in %s\n' "$needle" "$file" >&2
    if [[ -f $file ]]; then
      cat "$file" >&2
    fi
    return 1
  fi
}

refute_file_has() {
  local file=$1 needle=$2
  if [[ -f $file ]] && grep -F -q -e "$needle" "$file"; then
    printf 'unexpected [%s] in %s\n' "$needle" "$file" >&2
    cat "$file" >&2
    return 1
  fi
}

# --- fake rclone call log ---------------------------------------------------
# fake-rclone.sh writes one file per invocation, $FAKE_RCLONE_DIR/calls/<n>,
# numbered from 1, holding one argument per line. The helpers below assert on
# one call at a time, so a flag that belongs to `rclone check` cannot be
# satisfied by the `rclone sync` before it, and `check` cannot be satisfied by
# `--checkers=8`.

rclone_call_file() {
  printf '%s\n' "$FAKE_RCLONE_DIR/calls/$1"
}

rclone_call_count() {
  local n=0
  while [[ -f $FAKE_RCLONE_DIR/calls/$((n + 1)) ]]; do
    n=$((n + 1))
  done
  printf '%s\n' "$n"
}

# Subcommand of every recorded call, in order, separated by spaces.
rclone_subcommands() {
  local n=1
  local -a subs=()
  while [[ -f $FAKE_RCLONE_DIR/calls/$n ]]; do
    subs+=("$(head -n 1 "$FAKE_RCLONE_DIR/calls/$n")")
    n=$((n + 1))
  done
  printf '%s\n' "${subs[*]}"
}

# assert_rclone_calls sync check
# The fake was run exactly this many times, with these subcommands, in this
# order. No arguments means rclone was never run.
assert_rclone_calls() {
  assert_eq "$(rclone_subcommands)" "$*"
}

reset_rclone_calls() {
  rm -rf "$FAKE_RCLONE_DIR/calls"
}

# Load the arguments of call <n> into the array CALL_ARGS. Fails when the call
# was never made, so a refute cannot pass because nothing ran.
_load_rclone_call() {
  local file
  file=$(rclone_call_file "$1")
  if [[ ! -f $file ]]; then
    printf 'rclone call %s was not recorded; calls were: [%s]\n' \
      "$1" "$(rclone_subcommands)" >&2
    return 1
  fi
  mapfile -t CALL_ARGS < "$file"
}

_show_rclone_call() {
  printf 'rclone call %s:\n' "$1" >&2
  printf '  [%s]\n' "${CALL_ARGS[@]}" >&2
}

# assert_call_has <n> <arg>...   every <arg> is a whole argument of call <n>
assert_call_has() {
  local n=$1 want arg found
  shift
  _load_rclone_call "$n" || return 1
  for want in "$@"; do
    found=0
    for arg in "${CALL_ARGS[@]}"; do
      if [[ $arg == "$want" ]]; then
        found=1
        break
      fi
    done
    if [[ $found -eq 0 ]]; then
      printf 'missing argument [%s]\n' "$want" >&2
      _show_rclone_call "$n"
      return 1
    fi
  done
}

# refute_call_has <n> <arg>...   no <arg> is a whole argument of call <n>
refute_call_has() {
  local n=$1 unwanted arg
  shift
  _load_rclone_call "$n" || return 1
  for unwanted in "$@"; do
    for arg in "${CALL_ARGS[@]}"; do
      if [[ $arg == "$unwanted" ]]; then
        printf 'unexpected argument [%s]\n' "$unwanted" >&2
        _show_rclone_call "$n"
        return 1
      fi
    done
  done
}

# assert_call_has_prefix <n> <prefix>   some argument of call <n> starts with it
assert_call_has_prefix() {
  local n=$1 prefix=$2 arg
  _load_rclone_call "$n" || return 1
  for arg in "${CALL_ARGS[@]}"; do
    [[ $arg == "$prefix"* ]] && return 0
  done
  printf 'no argument starts with [%s]\n' "$prefix" >&2
  _show_rclone_call "$n"
  return 1
}

# refute_call_has_prefix <n> <prefix>   no argument of call <n> starts with it
refute_call_has_prefix() {
  local n=$1 prefix=$2 arg
  _load_rclone_call "$n" || return 1
  for arg in "${CALL_ARGS[@]}"; do
    if [[ $arg == "$prefix"* ]]; then
      printf 'unexpected argument [%s] (prefix [%s])\n' "$arg" "$prefix" >&2
      _show_rclone_call "$n"
      return 1
    fi
  done
}

# assert_call_seq <n> <arg>...   the <arg>s are adjacent, in this order
assert_call_seq() {
  local n=$1 i j
  shift
  local -a want=("$@")
  _load_rclone_call "$n" || return 1
  for ((i = 0; i + ${#want[@]} <= ${#CALL_ARGS[@]}; i++)); do
    for ((j = 0; j < ${#want[@]}; j++)); do
      [[ ${CALL_ARGS[i + j]} == "${want[j]}" ]] || continue 2
    done
    return 0
  done
  printf 'missing adjacent arguments:\n' >&2
  printf '  [%s]\n' "${want[@]}" >&2
  _show_rclone_call "$n"
  return 1
}

# assert_call_is <n> <arg>...   the whole argument list of call <n>, in order.
# --log-file=<path> is left out of the comparison: the path carries a timestamp.
assert_call_is() {
  local n=$1 arg i
  shift
  local -a want=("$@") got=()
  _load_rclone_call "$n" || return 1
  for arg in "${CALL_ARGS[@]}"; do
    [[ $arg == --log-file=* ]] || got+=("$arg")
  done
  if [[ ${#got[@]} -eq ${#want[@]} ]]; then
    for ((i = 0; i < ${#want[@]}; i++)); do
      [[ ${got[i]} == "${want[i]}" ]] || break
    done
    [[ $i -eq ${#want[@]} ]] && return 0
  fi
  printf 'argument list differs. expected:\n' >&2
  printf '  [%s]\n' "${want[@]}" >&2
  printf 'actual (without --log-file):\n' >&2
  printf '  [%s]\n' "${got[@]}" >&2
  return 1
}

# --- host independence ------------------------------------------------------

# Print a directory that holds every command on the current PATH except
# rclone (and the fakes). Use it for one call only:
#   PATH=$(path_without_rclone) run cloud_replication_init
# /usr/bin:/bin is not a substitute: a distribution package puts rclone there.
path_without_rclone() {
  local dir=$TMP/no-rclone-bin entry
  local -a entries=()
  mkdir -p "$dir"
  IFS=: read -r -a entries <<< "$PATH"
  for entry in "${entries[@]}"; do
    [[ -d $entry && $entry != "$FAKE_BIN" ]] || continue
    # Earlier PATH entries win; ln reports the later duplicates and is ignored.
    find "$entry" -maxdepth 1 ! -type d ! -name rclone \
      -exec ln -s -t "$dir" {} + 2>/dev/null || true
  done
  printf '%s\n' "$dir"
}

# Print the PID of a process that has exited and been reaped. A fixed number
# such as 999999 can belong to a live process when kernel.pid_max is raised.
dead_pid() {
  bash -c 'exit 0' &
  local pid=$!
  wait "$pid"
  printf '%s\n' "$pid"
}

setup_sandbox() {
  TMP=$(mktemp -d)
  export TMP
  FAKE_BIN=$TMP/bin
  FAKE_RCLONE_DIR=$TMP/rclone-ctrl
  FAKE_DRIVER_LOG=$TMP/driver.log
  mkdir -p "$FAKE_BIN" "$FAKE_RCLONE_DIR"
  ln -s "$ROOT/tests/helpers/fake-rclone.sh" "$FAKE_BIN/rclone"
  ln -s "$ROOT/tests/helpers/fake-record.sh" "$FAKE_BIN/virsh"
  ln -s "$ROOT/tests/helpers/fake-record.sh" "$FAKE_BIN/virtnbdbackup"
  ln -s "$ROOT/tests/helpers/fake-record.sh" "$FAKE_BIN/virtnbdrestore"
  export FAKE_BIN FAKE_RCLONE_DIR FAKE_DRIVER_LOG
  export PATH="$FAKE_BIN:$PATH"
  export STATE_DIR=$TMP/state
  export BACKUP_PATH=$TMP/backups
  mkdir -p "$STATE_DIR" "$BACKUP_PATH" "$TMP/src"
  printf 'seed\n' > "$TMP/src/seed.txt"
  export SCRIPT_DIR=$TMP/proj
  export CONFIG_INSTANCE=ci
  mkdir -p "$SCRIPT_DIR/config/ci" "$SCRIPT_DIR/cloud_transports"
  export CLOUD_REPLICATION_USE_LOCKFILE=no
  export CLOUD_REPLICATION_LOCKFILE=$TMP/cloud.lock
  export CLOUD_REPLICATION_LOCK_TIMEOUT=3600
  : > "$FAKE_DRIVER_LOG"
}

teardown() {
  if [[ -n ${SLEEPER:-} ]]; then
    kill "$SLEEPER" 2>/dev/null || true
    wait "$SLEEPER" 2>/dev/null || true
  fi
  if [[ -n ${TMP:-} && -d $TMP ]]; then
    rm -rf "$TMP"
  fi
}

install_fake_driver() {
  cp "$ROOT/tests/helpers/cloud_transport_fake.sh" \
    "$SCRIPT_DIR/cloud_transports/cloud_transport_fake.sh"
}

link_sharepoint_driver() {
  ln -sfn "$ROOT/cloud_transports/cloud_transport_sharepoint.sh" \
    "$SCRIPT_DIR/cloud_transports/cloud_transport_sharepoint.sh"
}

write_config() {
  mkdir -p "$SCRIPT_DIR/config/${CONFIG_INSTANCE}" "$SCRIPT_DIR/cloud_transports"
  printf '%s\n' "$1" > "$SCRIPT_DIR/config/${CONFIG_INSTANCE}/replication_cloud.conf"
}

source_cloud_module() {
  # shellcheck disable=SC1091
  source "$ROOT/modules/replication_cloud_module.sh"
}

set_dest() {
  local n=$1 enabled=$2 name=$3 provider=${4:-fake} remote=${5:-remote:} path=${6:-folder}
  printf -v "CLOUD_DEST_${n}_ENABLED" '%s' "$enabled"
  printf -v "CLOUD_DEST_${n}_NAME" '%s' "$name"
  printf -v "CLOUD_DEST_${n}_PROVIDER" '%s' "$provider"
  printf -v "CLOUD_DEST_${n}_REMOTE" '%s' "$remote"
  printf -v "CLOUD_DEST_${n}_PATH" '%s' "$path"
}

load_sharepoint() {
  export SHAREPOINT_429_BACKOFF_BASE=${SHAREPOINT_429_BACKOFF_BASE:-0}
  export SHAREPOINT_429_MAX_RETRIES=${SHAREPOINT_429_MAX_RETRIES:-5}
  export SHAREPOINT_429_BW_REDUCE_PERCENT=${SHAREPOINT_429_BW_REDUCE_PERCENT:-50}
  cloud_log() { printf '%s %s\n' "$1" "$2" >> "$TMP/cloud.log"; }
  cloud_log_debug() { cloud_log debug "$1"; }
  cloud_log_info() { cloud_log info "$1"; }
  cloud_log_warn() { cloud_log warn "$1"; }
  cloud_log_error() { cloud_log error "$1"; }
  declare -ga CLOUD_REPLICATION_DEST_STATUS=()
  CLOUD_REPLICATION_TOTAL_BYTES=0
  CLOUD_REPLICATION_TOTAL_FILES=0
  # shellcheck disable=SC1091
  source "$ROOT/cloud_transports/cloud_transport_sharepoint.sh"
}

prime_sharepoint_dest() {
  local mode=${1:-mirror} scope=${2:-everything} verify=${3:-checksum} bw=${4:-0}
  CLOUD_DEST_1_ENABLED=yes
  CLOUD_DEST_1_NAME=sp
  CLOUD_DEST_1_PROVIDER=sharepoint
  CLOUD_DEST_1_REMOTE=sharepoint:
  CLOUD_DEST_1_PATH=VMBackups
  CLOUD_DEST_1_SYNC_MODE=$mode
  CLOUD_DEST_1_SCOPE=$scope
  CLOUD_DEST_1_VERIFY=$verify
  CLOUD_DEST_1_BWLIMIT=$bw
  CLOUD_REPLICATION_SYNC_MODE=$mode
  CLOUD_REPLICATION_SCOPE=$scope
  CLOUD_REPLICATION_POST_VERIFY=$verify
  CLOUD_REPLICATION_DEFAULT_BWLIMIT=$bw
  SRC=$TMP/src
}

standard_logbody() {
  cat > "$FAKE_RCLONE_DIR/logbody" << 'EOF'
INFO  : disk.qcow2: Copied (new)
INFO  : nvram: Copied (replaced)
Transferred:   1.500 MiB / 1.500 MiB, 100%, 1.000 MiB/s, ETA 0s
EOF
}
