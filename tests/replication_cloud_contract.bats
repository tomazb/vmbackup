#!/usr/bin/env bats
# bats runs each test in its own shell. ShellCheck reports assignments there
# as lost subshell state (SC2030/SC2031); within a single test they are not.
# The code under test reads its settings from global variables and calls some
# functions by name, so assignments and functions here are used by sourced
# files ShellCheck does not follow (SC2034, SC2329).
# shellcheck disable=SC2030,SC2031,SC2034,SC2329
# De facto contract between replication_cloud_module.sh and a cloud driver.
#
# The module sources every cloud_transport_*.sh. For an enabled destination
# whose secret is not already expired, and only when CLOUD_REPLICATION_DRY_RUN
# is not yes, it calls exactly one driver function:
#
#   cloud_transport_<provider>_upload <dest_num> <source_path>
#
# dest_num is the CLOUD_DEST_N index. source_path is the batch path unchanged.
# Return 0 is success. Any other status is failure and is returned as-is;
# the batch collapses that to 1. The module does not append a status line for
# that call. Immediately afterwards it copies, without clearing them first:
#
#   CLOUD_TRANSPORT_THROTTLE_COUNT      default 0
#   CLOUD_TRANSPORT_BWLIMIT_FINAL       default empty
#   CLOUD_TRANSPORT_DEST_AVAIL_BYTES    default 0
#   CLOUD_TRANSPORT_DEST_TOTAL_BYTES    default 0
#   CLOUD_TRANSPORT_DEST_SPACE_KNOWN    default 0
#
# into CLOUD_REPLICATION_DEST_*[destination name]. Decoy entry points
# (init, sync, verify, cleanup, test_connection, check_quota, get_free_space)
# are never called. Dry-run calls rclone itself and does not enter the driver.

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
  cloud_replication_load_transports
  CLOUD_REPLICATION_SCOPE=everything
  CLOUD_REPLICATION_SYNC_MODE=mirror
  CLOUD_REPLICATION_POST_VERIFY=none
  CLOUD_REPLICATION_DEFAULT_BWLIMIT=0
}

@test "loading transports sources every cloud_transport script" {
  assert_file_has "$FAKE_DRIVER_LOG" "sourced fake"
  # The file written here must contain the variable name, not this shell's value.
  # shellcheck disable=SC2016
  printf '%s\n' 'printf "sourced zeta\n" >> "$FAKE_DRIVER_LOG"' \
    > "$SCRIPT_DIR/cloud_transports/cloud_transport_zeta.sh"
  : > "$FAKE_DRIVER_LOG"
  cloud_replication_load_transports
  assert_file_has "$FAKE_DRIVER_LOG" "sourced fake"
  assert_file_has "$FAKE_DRIVER_LOG" "sourced zeta"
}

@test "an enabled destination calls only upload, with the index and source path" {
  set_dest 1 yes primary fake remote: folder
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 1 $TMP/src"
  refute_file_has "$FAKE_DRIVER_LOG" "init "
  refute_file_has "$FAKE_DRIVER_LOG" "sync "
  refute_file_has "$FAKE_DRIVER_LOG" "verify "
  refute_file_has "$FAKE_DRIVER_LOG" "cleanup "
  refute_file_has "$FAKE_DRIVER_LOG" "test_connection "
  refute_file_has "$FAKE_DRIVER_LOG" "check_quota "
  refute_file_has "$FAKE_DRIVER_LOG" "get_free_space "
  refute_file_has "$FAKE_RCLONE_DIR/tools.log" "virsh"
}

@test "upload success copies metrics and does not add a second status line" {
  set_dest 1 yes primary
  FAKE_THROTTLE=9
  FAKE_BWLIMIT=4242
  FAKE_AVAIL=1000
  FAKE_TOTAL=5000
  FAKE_SPACE_KNOWN=1
  FAKE_BYTES=50
  FAKE_FILES=3
  FAKE_DURATION=11
  export FAKE_THROTTLE FAKE_BWLIMIT FAKE_AVAIL FAKE_TOTAL FAKE_SPACE_KNOWN
  export FAKE_BYTES FAKE_FILES FAKE_DURATION
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_THROTTLE[primary]}" "9"
  assert_eq "${CLOUD_REPLICATION_DEST_BWLIMIT[primary]}" "4242"
  assert_eq "${CLOUD_REPLICATION_DEST_AVAIL[primary]}" "1000"
  assert_eq "${CLOUD_REPLICATION_DEST_TOTAL[primary]}" "5000"
  assert_eq "${CLOUD_REPLICATION_DEST_SPACE_KNOWN[primary]}" "1"
  assert_eq "${CLOUD_REPLICATION_DEST_PROVIDER[primary]}" "fake"
  assert_eq "${CLOUD_REPLICATION_DEST_REMOTE[primary]}" "remote:"
  assert_eq "${#CLOUD_REPLICATION_DEST_STATUS[@]}" "1"
  assert_eq "${CLOUD_REPLICATION_DEST_STATUS[0]}" "primary|success|50|3|11|"
  assert_eq "$CLOUD_REPLICATION_TOTAL_ERRORS" "0"
}

@test "a non-zero upload status is returned unchanged and counts as one error" {
  set_dest 1 yes primary
  FAKE_UPLOAD_RC=9
  export FAKE_UPLOAD_RC
  FAKE_THROTTLE=2
  export FAKE_THROTTLE
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "9"
  assert_eq "$CLOUD_REPLICATION_TOTAL_ERRORS" "1"
  assert_eq "${CLOUD_REPLICATION_DEST_THROTTLE[primary]}" "2"
  assert_eq "${#CLOUD_REPLICATION_DEST_STATUS[@]}" "1"
}

# KNOWN BUG: the module leaves the status line to the driver. A driver that
# returns non-zero without appending one fails the batch and then is missing
# from the email report and from SQLite.
# bats test_tags=known-bug
@test "failure without a driver status line increments errors and records nothing" {
  set_dest 1 yes primary
  FAKE_UPLOAD_RC=1
  FAKE_APPEND_STATUS=no
  export FAKE_UPLOAD_RC FAKE_APPEND_STATUS
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "1"
  assert_eq "$CLOUD_REPLICATION_TOTAL_ERRORS" "1"
  assert_eq "${#CLOUD_REPLICATION_DEST_STATUS[@]}" "0"
}

@test "unset metrics globals fall back to zero and an empty bandwidth limit" {
  set_dest 1 yes primary
  FAKE_SET_METRICS=no
  export FAKE_SET_METRICS
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_THROTTLE[primary]}" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_BWLIMIT[primary]}" ""
  assert_eq "${CLOUD_REPLICATION_DEST_AVAIL[primary]}" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_TOTAL[primary]}" "0"
  assert_eq "${CLOUD_REPLICATION_DEST_SPACE_KNOWN[primary]}" "0"
}

# KNOWN BUG: the module does not clear the CLOUD_TRANSPORT_* globals before an
# upload. A driver that leaves them unset reports the previous destination's
# throttle count, bandwidth cap and free space as its own.
# bats test_tags=known-bug
@test "metrics are not cleared between destinations" {
  set_dest 1 yes first
  set_dest 2 yes second
  FAKE_SET_METRICS=first
  FAKE_THROTTLE=4
  export FAKE_SET_METRICS FAKE_THROTTLE
  call cloud_replication_process_destination 1 "$TMP/src"
  call cloud_replication_process_destination 2 "$TMP/src"
  assert_eq "${CLOUD_REPLICATION_DEST_THROTTLE[first]}" "4"
  assert_eq "${CLOUD_REPLICATION_DEST_THROTTLE[second]}" "4"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 1 $TMP/src"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 2 $TMP/src"
}

@test "a disabled destination does not call the driver" {
  set_dest 1 no skipped
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "0"
  refute_file_has "$FAKE_DRIVER_LOG" "upload "
  assert_eq "${CLOUD_REPLICATION_DEST_STATUS[0]}" "skipped|disabled|0|0|0|Disabled in config"
}

@test "a missing upload function fails closed without calling rclone" {
  set_dest 1 yes orphan nosuch nosuch: bucket
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "1"
  assert_eq "${CLOUD_REPLICATION_DEST_STATUS[0]}" "orphan|failed|0|0|0|No transport for nosuch"
  assert_rclone_calls
}

@test "an expired secret skips the driver and a critical secret does not" {
  set_dest 1 yes old
  CLOUD_DEST_1_SECRET_EXPIRY=$(date -d 'yesterday' '+%Y-%m-%d')
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "1"
  refute_file_has "$FAKE_DRIVER_LOG" "upload "
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "Credentials expired"
  assert_contains "${CLOUD_REPLICATION_CREDENTIAL_WARNINGS[0]}" "EXPIRED"

  CLOUD_REPLICATION_DEST_STATUS=()
  CLOUD_REPLICATION_CREDENTIAL_WARNINGS=()
  CLOUD_DEST_1_SECRET_EXPIRY=$(date -d '+3 days' '+%Y-%m-%d')
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 1 $TMP/src"
  assert_contains "${CLOUD_REPLICATION_CREDENTIAL_WARNINGS[0]}" "CRITICAL"
}

@test "dry-run does not call the driver and probes rclone itself" {
  set_dest 1 yes primary fake sharepoint: VMBackups
  CLOUD_REPLICATION_DRY_RUN=yes
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "0"
  refute_file_has "$FAKE_DRIVER_LOG" "upload "
  assert_rclone_calls lsd lsd about
  assert_call_is 1 lsd sharepoint: --max-depth 0
  assert_call_is 2 lsd sharepoint:VMBackups/
  assert_call_is 3 about sharepoint:
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "dry-run-ok"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "Dry run passed"
}

@test "dry-run auth failure returns 1 and does not ask rclone about quota" {
  set_dest 1 yes primary fake sharepoint: VMBackups
  CLOUD_REPLICATION_DRY_RUN=yes
  printf '%s\n' 1 > "$FAKE_RCLONE_DIR/rc_lsd"
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "1"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "dry-run-failed"
  assert_rclone_calls lsd
}

@test "dry-run still passes when the destination path listing fails" {
  set_dest 1 yes primary fake sharepoint: VMBackups
  CLOUD_REPLICATION_DRY_RUN=yes
  printf '%s\n' 0 1 > "$FAKE_RCLONE_DIR/seq_lsd"
  call cloud_replication_process_destination 1 "$TMP/src"
  assert_eq "$status" "0"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "dry-run-ok"
  assert_rclone_calls lsd lsd about
}

@test "batch calls uploads in index order and skips a disabled slot" {
  write_config "$(cat <<EOF
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_SCOPE="everything"
CLOUD_REPLICATION_SYNC_MODE="mirror"
CLOUD_REPLICATION_POST_VERIFY="none"
CLOUD_REPLICATION_ON_FAILURE="continue"
CLOUD_REPLICATION_DRY_RUN="no"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_DEST_1_ENABLED="no"
CLOUD_DEST_1_NAME="skipped"
CLOUD_DEST_1_PROVIDER="fake"
CLOUD_DEST_1_REMOTE="skip:"
CLOUD_DEST_1_PATH="a"
CLOUD_DEST_2_ENABLED="yes"
CLOUD_DEST_2_NAME="kept"
CLOUD_DEST_2_PROVIDER="fake"
CLOUD_DEST_2_REMOTE="keep:"
CLOUD_DEST_2_PATH="b"
EOF
)"
  call cloud_replication_init
  assert_eq "$status" "0"
  : > "$FAKE_DRIVER_LOG"
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "0"
  refute_file_has "$FAKE_DRIVER_LOG" "upload 1 "
  assert_file_has "$FAKE_DRIVER_LOG" "upload 2 $TMP/src"
}

@test "batch returns 1 after a driver-specific failure and can abort the rest" {
  write_config "$(cat <<EOF
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_SCOPE="everything"
CLOUD_REPLICATION_SYNC_MODE="mirror"
CLOUD_REPLICATION_POST_VERIFY="none"
CLOUD_REPLICATION_ON_FAILURE="abort"
CLOUD_REPLICATION_DRY_RUN="no"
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
  printf '%s\n' 7 > "$TMP/upload_rc_1"
  call cloud_replication_init
  : > "$FAKE_DRIVER_LOG"
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "1"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 1 $TMP/src"
  refute_file_has "$FAKE_DRIVER_LOG" "upload 2 "
}

@test "batch continue runs later destinations after a failure" {
  write_config "$(cat <<EOF
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_SCOPE="everything"
CLOUD_REPLICATION_SYNC_MODE="mirror"
CLOUD_REPLICATION_POST_VERIFY="none"
CLOUD_REPLICATION_ON_FAILURE="continue"
CLOUD_REPLICATION_DRY_RUN="no"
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
  printf '%s\n' 7 > "$TMP/upload_rc_1"
  call cloud_replication_init
  : > "$FAKE_DRIVER_LOG"
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "1"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 1 $TMP/src"
  assert_file_has "$FAKE_DRIVER_LOG" "upload 2 $TMP/src"
}

@test "sqlite logging receives the driver status line and the copied metrics" {
  write_config "$(cat <<EOF
CLOUD_REPLICATION_ENABLED="yes"
CLOUD_REPLICATION_SCOPE="everything"
CLOUD_REPLICATION_SYNC_MODE="mirror"
CLOUD_REPLICATION_POST_VERIFY="none"
CLOUD_REPLICATION_ON_FAILURE="continue"
CLOUD_REPLICATION_DRY_RUN="no"
CLOUD_REPLICATION_USE_LOCKFILE="no"
CLOUD_DEST_1_ENABLED="yes"
CLOUD_DEST_1_NAME="primary"
CLOUD_DEST_1_PROVIDER="fake"
CLOUD_DEST_1_REMOTE="remote:"
CLOUD_DEST_1_PATH="folder"
EOF
)"
  sqlite_is_available() { return 0; }
  sqlite_log_replication_run() { printf '%s\n' "$*" >> "$TMP/sqlite.log"; printf '%s\n' 1; }
  FAKE_BYTES=50
  FAKE_FILES=3
  FAKE_DURATION=11
  FAKE_THROTTLE=9
  FAKE_BWLIMIT=4242
  FAKE_AVAIL=1000
  FAKE_TOTAL=5000
  FAKE_SPACE_KNOWN=1
  FAKE_MESSAGE=ok
  export FAKE_BYTES FAKE_FILES FAKE_DURATION FAKE_THROTTLE FAKE_BWLIMIT
  export FAKE_AVAIL FAKE_TOTAL FAKE_SPACE_KNOWN FAKE_MESSAGE
  call cloud_replication_init
  call run_cloud_replication_batch "$TMP/src"
  assert_eq "$status" "0"
  assert_file_has "$TMP/sqlite.log" "primary cloud fake mirror remote:"
  assert_file_has "$TMP/sqlite.log" "11 50 3 success ok"
  assert_file_has "$TMP/sqlite.log" "1000 5000 1 9 4242"
}
