#!/usr/bin/env bats
# SharePoint driver: rclone command line, exit-code handling, 429 retries,
# post-upload verification and the metrics globals it leaves behind.

load 'helpers/setup'

setup() {
  setup_sandbox
  load_sharepoint
}

@test "rclone args carry retries and tps limits and omit a zero bandwidth cap" {
  prime_sharepoint_dest mirror everything checksum 0
  CLOUD_REPLICATION_DEFAULT_TRANSFERS=4
  CLOUD_REPLICATION_DEFAULT_CHECKERS=8
  CLOUD_DEST_1_MIN_SIZE=1M
  CLOUD_DEST_1_MAX_SIZE=10G
  local line
  line=$(cloud_transport_sharepoint_build_rclone_args 1 0)
  assert_contains "$line" "--stats 30s --stats-one-line"
  assert_contains "$line" "--transfers=4"
  assert_contains "$line" "--checkers=8"
  assert_contains "$line" "--min-size=1M"
  assert_contains "$line" "--max-size=10G"
  assert_contains "$line" "--retries=3 --low-level-retries=10 --retries-sleep=10s"
  assert_contains "$line" "--tpslimit 4 --tpslimit-burst 8"
  [[ $line != *"--bwlimit"* ]]
  line=$(cloud_transport_sharepoint_build_rclone_args 1 4000000)
  assert_contains "$line" "--bwlimit=4000000"
}

@test "429 detection matches the numeric code and the lowercase phrases" {
  cloud_transport_sharepoint_check_429 "HTTP 429 from server"
  cloud_transport_sharepoint_check_429 "Too Many Requests"
  cloud_transport_sharepoint_check_429 "rate limit exceeded"
  cloud_transport_sharepoint_check_429 "throttled"
  if cloud_transport_sharepoint_check_429 "permission denied"; then
    printf '%s\n' "clean error was treated as 429" >&2
    return 1
  fi
  if cloud_transport_sharepoint_check_429 "Rate Limit"; then
    printf '%s\n' "Rate Limit matched; the check is case-sensitive" >&2
    return 1
  fi
}

@test "429 backoff reduces a byte-per-second cap and floors it at 1000000" {
  # The handler prints the new cap. Run it in this shell so the retry
  # counter it increments is still visible afterwards.
  cloud_transport_sharepoint_handle_429 4000000 > "$TMP/bw"
  assert_eq "$(cat "$TMP/bw")" "2000000"
  cloud_transport_sharepoint_handle_429 0 > "$TMP/bw"
  assert_eq "$(cat "$TMP/bw")" "0"
  cloud_transport_sharepoint_handle_429 1500000 > "$TMP/bw"
  assert_eq "$(cat "$TMP/bw")" "1000000"
  assert_eq "$SHAREPOINT_429_RETRY_COUNT" "3"
}

@test "mirror upload syncs, then checks with the everything-scope filters" {
  prime_sharepoint_dest mirror everything checksum 0
  CLOUD_REPLICATION_DEFAULT_TRANSFERS=4
  CLOUD_REPLICATION_DEFAULT_CHECKERS=8
  CLOUD_DEST_1_MIN_SIZE=1M
  CLOUD_DEST_1_MAX_SIZE=10G
  CLOUD_DEST_1_RETRIES=5
  CLOUD_DEST_1_LOW_LEVEL_RETRIES=12
  standard_logbody
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "sync"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--transfers=4"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--checkers=8"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--min-size=1M"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--max-size=10G"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--retries=5"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--low-level-retries=12"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--retries-sleep=10s"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--tpslimit"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--tpslimit-burst"
  assert_file_has "$FAKE_RCLONE_DIR/args" "+ /_state/backups/state-*.tar.gz"
  assert_file_has "$FAKE_RCLONE_DIR/args" "+ /_state/backups/"
  assert_file_has "$FAKE_RCLONE_DIR/args" "+ /_state/"
  assert_file_has "$FAKE_RCLONE_DIR/args" "- /_state/**"
  assert_file_has "$FAKE_RCLONE_DIR/args" "**/*.lock"
  assert_file_has "$FAKE_RCLONE_DIR/args" "$SRC"
  assert_file_has "$FAKE_RCLONE_DIR/args" "sharepoint:VMBackups/"
  assert_file_has "$FAKE_RCLONE_DIR/args" "check"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--checksum"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--one-way"
  refute_file_has "$FAKE_RCLONE_DIR/args" "--bwlimit=0"
  assert_eq "$CLOUD_TRANSPORT_THROTTLE_COUNT" "0"
  assert_eq "$CLOUD_TRANSPORT_BWLIMIT_FINAL" "0"
  assert_eq "$CLOUD_TRANSPORT_DEST_AVAIL_BYTES" "0"
  assert_eq "$CLOUD_TRANSPORT_DEST_TOTAL_BYTES" "0"
  assert_eq "$CLOUD_TRANSPORT_DEST_SPACE_KNOWN" "0"
  assert_eq "$CLOUD_REPLICATION_TOTAL_BYTES" "1572864"
  assert_eq "$CLOUD_REPLICATION_TOTAL_FILES" "2"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "sp|success|1572864|2|"
}

@test "accumulate-all copies and skips verification when verify is none" {
  prime_sharepoint_dest accumulate-all everything none 0
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "copy"
  if grep -F -x -q -e sync "$FAKE_RCLONE_DIR/args"; then
    printf '%s\n' "accumulate-all invoked rclone sync" >&2
    return 1
  fi
  if grep -F -x -q -e check "$FAKE_RCLONE_DIR/args"; then
    printf '%s\n' "verify=none still ran rclone check" >&2
    return 1
  fi
}

@test "a sync mode other than mirror uses rclone copy" {
  prime_sharepoint_dest mirrorred everything none 0
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "copy"
  if grep -F -x -q -e sync "$FAKE_RCLONE_DIR/args"; then
    printf '%s\n' "unknown sync mode invoked rclone sync" >&2
    return 1
  fi
}

@test "archives-only includes archive paths and still excludes lock files" {
  prime_sharepoint_dest mirror archives-only none 0
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "**/.archives/**"
  assert_file_has "$FAKE_RCLONE_DIR/args" "**/*.lock"
  refute_file_has "$FAKE_RCLONE_DIR/args" "- /_state/**"
}

@test "an empty scope is treated as everything" {
  prime_sharepoint_dest mirror everything none 0
  CLOUD_DEST_1_SCOPE=
  CLOUD_REPLICATION_SCOPE=
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "- /_state/**"
}

@test "an unknown scope fails closed before rclone runs" {
  prime_sharepoint_dest mirror weekly checksum 0
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "1"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "Unsupported scope 'weekly'"
  [[ ! -f $FAKE_RCLONE_DIR/args ]]
}

@test "size verification asks rclone to compare sizes one way" {
  prime_sharepoint_dest mirror everything size 0
  standard_logbody
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--size-only"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--one-way"
  refute_file_has "$FAKE_RCLONE_DIR/args" "--checksum"
}

@test "a verify mode other than checksum or size skips the check" {
  prime_sharepoint_dest mirror everything full 0
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  if grep -F -x -q -e check "$FAKE_RCLONE_DIR/args"; then
    printf '%s\n' "unknown verify mode ran rclone check" >&2
    return 1
  fi
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "sp|success|"
}

@test "a non-zero rclone status is logged with tu_rclone_exit_message" {
  prime_sharepoint_dest mirror everything none 0
  printf '%s\n' 3 > "$FAKE_RCLONE_DIR/rc_sync"
  printf '%s\n' "directory missing" > "$FAKE_RCLONE_DIR/stderr_sync"
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "1"
  assert_file_has "$TMP/cloud.log" "code=3 (directory not found)"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "sp|failed|0|0|"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "Upload failed"
  assert_eq "$CLOUD_REPLICATION_TOTAL_BYTES" "0"
  assert_eq "$CLOUD_TRANSPORT_THROTTLE_COUNT" "0"
  assert_eq "$CLOUD_TRANSPORT_DEST_SPACE_KNOWN" "0"
}

@test "an authentication failure points at sharepoint_auth.sh" {
  prime_sharepoint_dest mirror everything none 0
  printf '%s\n' 1 > "$FAKE_RCLONE_DIR/rc_sync"
  printf '%s\n' "401 Unauthorized" > "$FAKE_RCLONE_DIR/fail_stderr"
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "1"
  assert_file_has "$TMP/cloud.log" "AUTHENTICATION ERROR"
  assert_file_has "$TMP/cloud.log" "sharepoint_auth.sh"
}

@test "a 429 is retried with a lower bandwidth cap and then succeeds" {
  prime_sharepoint_dest mirror everything none 4000000
  printf '%s\n' 1 0 > "$FAKE_RCLONE_DIR/seq_sync"
  printf '%s\n' "429 Too Many Requests" > "$FAKE_RCLONE_DIR/fail_stderr"
  standard_logbody
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_eq "$(grep -F -x -c -e sync "$FAKE_RCLONE_DIR/args")" "2"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--bwlimit=4000000"
  assert_file_has "$FAKE_RCLONE_DIR/args" "--bwlimit=2000000"
  assert_eq "$CLOUD_TRANSPORT_THROTTLE_COUNT" "1"
  assert_eq "$CLOUD_TRANSPORT_BWLIMIT_FINAL" "2000000"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "sp|success|"
}

@test "repeated 429 responses stop after the retry cap" {
  SHAREPOINT_429_MAX_RETRIES=3
  load_sharepoint
  prime_sharepoint_dest mirror everything none 4000000
  printf '%s\n' "429 Too Many Requests" > "$FAKE_RCLONE_DIR/fail_stderr"
  printf '%s\n' 1 > "$FAKE_RCLONE_DIR/rc_sync"
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "1"
  assert_eq "$(grep -F -x -c -e sync "$FAKE_RCLONE_DIR/args")" "3"
  assert_eq "$CLOUD_TRANSPORT_THROTTLE_COUNT" "3"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "Upload failed"
}

@test "cancellation wins over a 429 and does not retry" {
  prime_sharepoint_dest mirror everything none 0
  is_replication_cancelled() { return 0; }
  printf '%s\n' 1 > "$FAKE_RCLONE_DIR/rc_sync"
  printf '%s\n' "429 Too Many Requests" > "$FAKE_RCLONE_DIR/fail_stderr"
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "1"
  assert_eq "$(grep -F -x -c -e sync "$FAKE_RCLONE_DIR/args")" "1"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "|cancelled|"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "Replication cancelled by operator"
}

@test "a failed post-upload check fails the destination without adding totals" {
  prime_sharepoint_dest mirror everything checksum 0
  standard_logbody
  printf '%s\n' 2 > "$FAKE_RCLONE_DIR/rc_check"
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "1"
  assert_eq "$CLOUD_REPLICATION_TOTAL_BYTES" "0"
  assert_eq "$CLOUD_REPLICATION_TOTAL_FILES" "0"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "sp|failed|1572864|2|"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "Post-upload verification failed"
  assert_eq "$CLOUD_TRANSPORT_DEST_SPACE_KNOWN" "0"
}

@test "accumulate-valid with no archive files is skipped and does not upload" {
  prime_sharepoint_dest accumulate-valid everything none 0
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_contains "${CLOUD_REPLICATION_DEST_STATUS[0]}" "sp|skipped|0|0|0|No valid files"
  [[ ! -f $FAKE_RCLONE_DIR/args ]]
}

@test "accumulate-valid uploads size-matched archives and skips a mismatch" {
  prime_sharepoint_dest accumulate-valid everything none 0
  local arch=$SRC/vm1/.archives
  mkdir -p "$arch"
  printf 'good-bytes' > "$arch/chain.zst"
  stat -c %s "$arch/chain.zst" > "$arch/.chain.size"
  printf 'bad-bytes' > "$arch/bad.zst"
  printf '0\n' > "$arch/.bad.size"
  printf 'plain' > "$arch/nomarker.zst"
  printf 'live' > "$SRC/vm1/disk.data"
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "copy"
  assert_file_has "$FAKE_RCLONE_DIR/files-from" "vm1/.archives/chain.zst"
  assert_file_has "$FAKE_RCLONE_DIR/files-from" "vm1/.archives/nomarker.zst"
  refute_file_has "$FAKE_RCLONE_DIR/files-from" "bad.zst"
  refute_file_has "$FAKE_RCLONE_DIR/files-from" "disk.data"
}

@test "vm excludes are trimmed and spaced names use the filesystem token" {
  prime_sharepoint_dest mirror everything none 0
  CLOUD_REPLICATION_VM_EXCLUDE=' web , db '
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "web/**"
  assert_file_has "$FAKE_RCLONE_DIR/args" "db/**"

  : > "$FAKE_RCLONE_DIR/args"
  EXIT_USAGE=7
  # shellcheck disable=SC1091
  source "$ROOT/lib/vm_name_utils.sh"
  CLOUD_REPLICATION_VM_EXCLUDE='My VM'
  local token legacy
  token=$(vm_fs_name "My VM")
  legacy=$(vm_fs_name_legacy "My VM")
  [[ $token != "$legacy" ]]
  call cloud_transport_sharepoint_upload 1 "$SRC"
  assert_eq "$status" "0"
  assert_file_has "$FAKE_RCLONE_DIR/args" "${token}/**"
  assert_file_has "$FAKE_RCLONE_DIR/args" "${legacy}/**"
}

@test "connection test follows rclone lsd and quota check does not set metrics" {
  prime_sharepoint_dest mirror everything none 0
  call cloud_transport_sharepoint_test_connection 1
  assert_eq "$status" "0"
  assert_file_has "$TMP/cloud.log" "Connection test: SUCCESS"

  printf '%s\n' 1 > "$FAKE_RCLONE_DIR/rc_lsd"
  call cloud_transport_sharepoint_test_connection 1
  assert_eq "$status" "1"
  assert_file_has "$TMP/cloud.log" "Connection test: FAILED"

  : > "$FAKE_RCLONE_DIR/rc_lsd"
  rm -f "$FAKE_RCLONE_DIR/rc_lsd"
  CLOUD_TRANSPORT_DEST_AVAIL_BYTES=5
  call cloud_transport_sharepoint_check_quota 1
  assert_eq "$status" "0"
  assert_eq "$CLOUD_TRANSPORT_DEST_AVAIL_BYTES" "5"
  assert_file_has "$TMP/cloud.log" "Total=10G"
}

@test "progress monitor parses an rclone stats line" {
  prime_sharepoint_dest mirror everything none 0
  local log=$TMP/rclone.log
  printf '%s\n' 'INFO  :   1.500 MiB / 3.000 MiB, 50%, 1.000 MiB/s, ETA 1s' > "$log"
  sleep 20 &
  local pid=$!
  _cloud_monitor_rclone_progress "$pid" "$log" 0 1 &
  local mon=$!
  local i
  for i in 1 2 3 4 5 6 7 8; do
    if grep -F -q -e "50%" "$TMP/cloud.log"; then
      break
    fi
    sleep 0.5
  done
  kill "$pid" "$mon" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  wait "$mon" 2>/dev/null || true
  assert_file_has "$TMP/cloud.log" "50%"
}
