#!/usr/bin/env bash
# Shared fixtures for the vmbackup bats suite.
# vmbackup itself does not enable set -e. call() runs a function that way so
# a non-zero wait or rclone status is captured instead of aborting the caller.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export ROOT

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
