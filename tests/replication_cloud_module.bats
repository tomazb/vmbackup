#!/usr/bin/env bats
# bats runs each test in its own shell. ShellCheck reports assignments there
# as lost subshell state (SC2030/SC2031); within a single test they are not.
# The code under test reads its settings from global variables and calls some
# functions by name, so assignments and functions here are used by sourced
# files ShellCheck does not follow (SC2034, SC2329).
# shellcheck disable=SC2030,SC2031,SC2034,SC2329
# Cloud replication module behaviour around the driver: init, lock, cancellation,
# reporting, and the standalone CLI.
#
# Tests tagged known-bug pass because of a bug that is not fixed yet. The
# comment above each one names the bug. When the bug is fixed the test is
# expected to change; that is not a regression. List them with
#   bats --filter-tags known-bug tests

load 'helpers/setup'

setup() {
  setup_sandbox
  install_fake_driver
  source_cloud_module
}

@test "init fails when the instance config is missing" {
  rm -f "$SCRIPT_DIR/config/ci/replication_cloud.conf"
  call cloud_replication_init
  assert_eq "$status" "1"
  assert_eq "$CLOUD_REPLICATION_INITIALIZED" "0"
}

@test "a disabled config initialises without rclone" {
  write_config 'CLOUD_REPLICATION_ENABLED="no"'
  local no_rclone
  no_rclone=$(path_without_rclone)
  # The fixture itself: this PATH must not find rclone on any host.
  PATH=$no_rclone run command -v rclone
  assert_eq "$status" "1"
  PATH=$no_rclone call cloud_replication_init
  assert_eq "$status" "0"
  assert_eq "$CLOUD_REPLICATION_INITIALIZED" "0"
  assert_rclone_calls
}

@test "an enabled config fails when rclone is not on PATH" {
  write_config 'CLOUD_REPLICATION_ENABLED="yes"'
  local no_rclone
  no_rclone=$(path_without_rclone)
  PATH=$no_rclone run cloud_replication_init
  assert_eq "$status" "1"
  assert_contains "$output" "rclone is not installed"
  assert_rclone_calls

  # Control: the same PATH with rclone added initialises. The failure above
  # is the missing rclone, not some other tool the short PATH left out.
  PATH=$FAKE_BIN:$no_rclone run cloud_replication_init
  assert_eq "$status" "0"
  assert_contains "$output" "initialized successfully"
}

@test "an enabled config fails when the transports directory is missing" {
  write_config 'CLOUD_REPLICATION_ENABLED="yes"'
  rm -rf "$SCRIPT_DIR/cloud_transports"
  call cloud_replication_init
  assert_eq "$status" "1"
}

@test "an enabled config initialises when the transports directory is empty" {
  write_config 'CLOUD_REPLICATION_ENABLED="yes"'
  rm -f "$SCRIPT_DIR/cloud_transports/"*
  call cloud_replication_init
  assert_eq "$status" "0"
  assert_eq "$CLOUD_REPLICATION_INITIALIZED" "1"
  call cloud_replication_init
  assert_eq "$status" "0"
}

@test "batch rejects a missing source and accepts a config with nothing enabled" {
  write_config "$(cat <<'EOF'
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_DEST_1_ENABLED="no"
CLOUD_DEST_1_NAME="off"
CLOUD_DEST_1_PROVIDER="fake"
CLOUD_DEST_1_REMOTE="off:"
CLOUD_DEST_1_PATH="x"
EOF
)"
  call cloud_replication_init
  call run_cloud_replication_batch "$TMP/does-not-exist"
  assert_eq "$status" "1"
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "0"
  refute_file_has "$FAKE_DRIVER_LOG" "upload "
}

@test "a cancellation flag before the batch skips every destination" {
  write_config "$(cat <<'EOF'
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_DEST_1_ENABLED="yes"
CLOUD_DEST_1_NAME="primary"
CLOUD_DEST_1_PROVIDER="fake"
CLOUD_DEST_1_REMOTE="remote:"
CLOUD_DEST_1_PATH="folder"
EOF
)"
  is_replication_cancelled() { return 0; }
  call cloud_replication_init
  : > "$FAKE_DRIVER_LOG"
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "1"
  refute_file_has "$FAKE_DRIVER_LOG" "upload "
}

@test "cancellation between destinations records cancelled and skips upload" {
  write_config "$(cat <<'EOF'
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_ON_FAILURE="continue"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_DEST_1_ENABLED="yes"
CLOUD_DEST_1_NAME="first"
CLOUD_DEST_1_PROVIDER="fake"
CLOUD_DEST_1_REMOTE="a:"
CLOUD_DEST_1_PATH="a"
CLOUD_DEST_2_ENABLED="yes"
CLOUD_DEST_2_NAME="second"
CLOUD_DEST_2_PROVIDER="fake"
CLOUD_DEST_2_REMOTE="b:"
CLOUD_DEST_2_PATH="b"
EOF
)"
  is_replication_cancelled() { [[ ${CANCEL_NOW:-0} -eq 1 ]]; }
  call cloud_replication_init
  # load_transports defines the driver; replace it after init so this
  # destination can raise the cancellation flag as it returns.
  cloud_transport_fake_upload() {
    printf 'upload %s\n' "$*" >> "$FAKE_DRIVER_LOG"
    CANCEL_NOW=1
    CLOUD_REPLICATION_DEST_STATUS+=("first|success|1|1|1|")
    return 0
  }
  : > "$FAKE_DRIVER_LOG"
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "1"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 1 $TMP/src"
  refute_file_has "$FAKE_DRIVER_LOG" "upload 2 "
  local line
  line=$(printf '%s\n' "${CLOUD_REPLICATION_DEST_STATUS[@]}")
  assert_contains "$line" "second|cancelled|0|0|0|Replication cancelled by operator"
}

@test "lock acquisition rejects a live owner and a young dead owner" {
  CLOUD_REPLICATION_USE_LOCKFILE=yes
  CLOUD_REPLICATION_LOCK_TIMEOUT=3600
  sleep 30 &
  SLEEPER=$!
  printf '%s\n' "$SLEEPER" > "$CLOUD_REPLICATION_LOCKFILE"
  call cloud_replication_acquire_lock
  assert_eq "$status" "1"

  kill "$SLEEPER"
  wait "$SLEEPER" || true
  SLEEPER=
  local dead
  dead=$(dead_pid)
  printf '%s\n' "$dead" > "$CLOUD_REPLICATION_LOCKFILE"
  touch -d '10 seconds ago' "$CLOUD_REPLICATION_LOCKFILE"
  call cloud_replication_acquire_lock
  assert_eq "$status" "1"
  assert_eq "$(cat "$CLOUD_REPLICATION_LOCKFILE")" "$dead"
}

@test "a stale lock whose owner is dead is replaced" {
  CLOUD_REPLICATION_USE_LOCKFILE=yes
  CLOUD_REPLICATION_LOCK_TIMEOUT=60
  dead_pid > "$CLOUD_REPLICATION_LOCKFILE"
  touch -d '2 hours ago' "$CLOUD_REPLICATION_LOCKFILE"
  call cloud_replication_acquire_lock
  assert_eq "$status" "0"
  assert_eq "$(cat "$CLOUD_REPLICATION_LOCKFILE")" "$$"
  cloud_replication_release_lock
  [[ ! -f $CLOUD_REPLICATION_LOCKFILE ]]
}

@test "release removes only a lock this process owns" {
  CLOUD_REPLICATION_USE_LOCKFILE=yes
  dead_pid > "$CLOUD_REPLICATION_LOCKFILE"
  cloud_replication_release_lock
  [[ -f $CLOUD_REPLICATION_LOCKFILE ]]
  printf '%s\n' "$$" > "$CLOUD_REPLICATION_LOCKFILE"
  cloud_replication_release_lock
  [[ ! -f $CLOUD_REPLICATION_LOCKFILE ]]
}

@test "info logs are suppressed when the cloud log level is error" {
  CLOUD_REPLICATION_LOG_LEVEL=error
  run cloud_log_info "hidden-info"
  assert_eq "$output" ""
  run cloud_log_error "shown-error"
  assert_contains "$output" "shown-error"
  assert_contains "$output" "ERROR"
}

@test "summary and stats are empty until a run, then follow the state file" {
  run get_cloud_replication_summary
  assert_eq "$output" "Cloud Replication: Not Run"

  mkdir -p "$STATE_DIR"
  cat > "$STATE_DIR/cloud_replication_state.txt" << 'EOF'
CLOUD_REPLICATION_START_TIME="2026-12-10 01:00:00 UTC"
CLOUD_REPLICATION_END_TIME="2026-12-10 01:01:09 UTC"
CLOUD_REPLICATION_TOTAL_BYTES=508559
CLOUD_REPLICATION_TOTAL_FILES=28
CLOUD_REPLICATION_TOTAL_ERRORS=0
CLOUD_REPLICATION_ENABLED="yes"
DEST_STATUS="sharepoint-backup|success|508559|28|69|"
DEST_PROVIDER="sharepoint-backup|sharepoint"
DEST_REMOTE="sharepoint-backup|sharepoint:"
EOF
  CLOUD_REPLICATION_START_TIME=
  CLOUD_REPLICATION_DEST_STATUS=()
  run get_cloud_replication_summary
  assert_contains "$output" "Status:      SUCCESS"
  assert_contains "$output" "28 files"
  assert_contains "$output" "1m 9s"
  assert_contains "$output" "sharepoint-backup: success"

  CLOUD_REPLICATION_START_TIME=
  CLOUD_REPLICATION_DEST_STATUS=()
  run get_cloud_replication_stats
  assert_contains "$output" "1/1 destinations"
  assert_contains "$output" "28 files"

  CLOUD_REPLICATION_START_TIME=
  CLOUD_REPLICATION_DEST_STATUS=()
  run get_cloud_replication_details
  assert_contains "$output" "sharepoint-backup"
  assert_contains "$output" "SUCCESS"
  assert_contains "$output" "sharepoint:"
}

@test "a disabled state file is reported as disabled" {
  mkdir -p "$STATE_DIR"
  cat > "$STATE_DIR/cloud_replication_state.txt" << 'EOF'
CLOUD_REPLICATION_START_TIME="2026-12-10 01:00:00 UTC"
CLOUD_REPLICATION_ENABLED="no"
EOF
  run get_cloud_replication_summary
  assert_eq "$output" "Cloud Replication: Disabled"
  run get_cloud_replication_stats
  assert_eq "$output" ""
}

# KNOWN BUG: --status, --test and --dry-run walk slots 1..<number of enabled
# destinations>, not the destination indexes. With slot 1 disabled and slot 2
# enabled the count is 1: slot 2 is never reached, and --status and --dry-run
# probe the disabled slot 1. The batch walks to the highest index.
# bats test_tags=known-bug
@test "cli --status stops at the enabled count and misses a later destination" {
  write_config "$(cat <<'EOF'
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_SCOPE="everything"
CLOUD_REPLICATION_SYNC_MODE="mirror"
CLOUD_DEST_1_ENABLED="no"
CLOUD_DEST_1_NAME="first"
CLOUD_DEST_1_PROVIDER="sharepoint"
CLOUD_DEST_1_REMOTE="first:"
CLOUD_DEST_1_PATH="one"
CLOUD_DEST_2_ENABLED="yes"
CLOUD_DEST_2_NAME="second"
CLOUD_DEST_2_PROVIDER="sharepoint"
CLOUD_DEST_2_REMOTE="second:"
CLOUD_DEST_2_PATH="two"
EOF
)"
  export SCRIPT_DIR CONFIG_INSTANCE PATH FAKE_RCLONE_DIR
  run bash "$ROOT/modules/replication_cloud_module.sh" --status
  assert_eq "$status" "0"
  assert_contains "$output" "Destination 1: first"
  [[ $output != *"Destination 2:"* ]]
  assert_rclone_calls version lsd about
  assert_call_is 2 lsd first: --max-depth 0
  assert_call_is 3 about first:
}

# KNOWN BUG: the same 1..<enabled count> walk. Slot 1 is disabled and skipped,
# slot 2 is never reached, so --test reports no enabled destinations.
# bats test_tags=known-bug
@test "cli --test has the same enabled-count bound" {
  write_config "$(cat <<'EOF'
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_DEST_1_ENABLED="no"
CLOUD_DEST_1_NAME="first"
CLOUD_DEST_1_PROVIDER="sharepoint"
CLOUD_DEST_1_REMOTE="first:"
CLOUD_DEST_1_PATH="one"
CLOUD_DEST_2_ENABLED="yes"
CLOUD_DEST_2_NAME="second"
CLOUD_DEST_2_PROVIDER="sharepoint"
CLOUD_DEST_2_REMOTE="second:"
CLOUD_DEST_2_PATH="two"
EOF
)"
  export SCRIPT_DIR CONFIG_INSTANCE PATH FAKE_RCLONE_DIR
  run bash "$ROOT/modules/replication_cloud_module.sh" --test
  assert_eq "$status" "0"
  assert_contains "$output" "No enabled destinations"
  # Only the dependency check ran: no destination was probed.
  assert_rclone_calls version
}

# KNOWN BUG: the same 1..<enabled count> walk, and --dry-run ignores the
# credential check's result: slot 1 is disabled and its secret expired in
# 2000, yet it is probed and the run exits 0.
# bats test_tags=known-bug
@test "cli --dry-run probes the disabled slot and ignores a later enabled one" {
  write_config "$(cat <<'EOF'
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_REPLICATION_SCOPE="everything"
CLOUD_REPLICATION_SYNC_MODE="mirror"
CLOUD_DEST_1_ENABLED="no"
CLOUD_DEST_1_NAME="first"
CLOUD_DEST_1_PROVIDER="sharepoint"
CLOUD_DEST_1_REMOTE="first:"
CLOUD_DEST_1_PATH="one"
CLOUD_DEST_1_SECRET_EXPIRY="2000-01-01"
CLOUD_DEST_2_ENABLED="yes"
CLOUD_DEST_2_NAME="second"
CLOUD_DEST_2_PROVIDER="sharepoint"
CLOUD_DEST_2_REMOTE="second:"
CLOUD_DEST_2_PATH="two"
EOF
)"
  export SCRIPT_DIR CONFIG_INSTANCE PATH FAKE_RCLONE_DIR STATE_DIR BACKUP_PATH
  run bash "$ROOT/modules/replication_cloud_module.sh" --dry-run "$TMP/src"
  assert_eq "$status" "0"
  assert_rclone_calls version lsd lsd about
  assert_call_is 2 lsd first: --max-depth 0
  assert_call_is 3 lsd first:one/
  assert_call_is 4 about first:
  assert_contains "$output" "Dry run complete"
}

@test "the real sharepoint driver fills the metrics the module reads" {
  rm -f "$SCRIPT_DIR/cloud_transports/cloud_transport_fake.sh"
  link_sharepoint_driver
  export SHAREPOINT_429_BACKOFF_BASE=0
  standard_logbody
  write_config "$(cat <<'EOF'
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_SCOPE="everything"
CLOUD_REPLICATION_SYNC_MODE="mirror"
CLOUD_REPLICATION_POST_VERIFY="checksum"
CLOUD_REPLICATION_ON_FAILURE="continue"
CLOUD_REPLICATION_DRY_RUN="no"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_REPLICATION_DEFAULT_BWLIMIT="0"
CLOUD_DEST_1_ENABLED="yes"
CLOUD_DEST_1_NAME="sp"
CLOUD_DEST_1_PROVIDER="sharepoint"
CLOUD_DEST_1_REMOTE="sharepoint:"
CLOUD_DEST_1_PATH="VMBackups"
CLOUD_DEST_1_VERIFY="checksum"
EOF
)"
  call cloud_replication_init
  assert_eq "$status" "0"
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "0"
  assert_eq "$CLOUD_REPLICATION_TOTAL_ERRORS" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_THROTTLE[sp]}" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_BWLIMIT[sp]}" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_AVAIL[sp]}" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_TOTAL[sp]}" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_SPACE_KNOWN[sp]}" "0"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "sp|success|1572864|2|"
  assert_rclone_calls version sync check
  assert_call_seq 2 "$TMP/src" sharepoint:VMBackups/
  assert_call_seq 3 check --checksum --one-way
  assert_call_seq 3 "$TMP/src" sharepoint:VMBackups/
  refute_file_has "$FAKE_RCLONE_DIR/tools.log" "virsh"
}
