#!/usr/bin/env bats
# Behaviour of lib/transfer_utils.sh and the exit-code constants the cloud CLI uses.

load 'helpers/setup'

setup() {
  setup_sandbox
  # shellcheck disable=SC1091
  source "$ROOT/lib/transfer_utils.sh"
}

@test "byte formatter uses binary units and falls back for zero" {
  assert_eq "$(tu_format_bytes 0)" "0B"
  assert_eq "$(tu_format_bytes 1536)" "1.5KiB"
  assert_eq "$(tu_format_bytes 1048576)" "1.0MiB"
}

@test "byte parser accepts integers, IEC text, spaces and thousands separators" {
  assert_eq "$(tu_parse_bytes 1234567)" "1234567"
  assert_eq "$(tu_parse_bytes "489.967 MiB")" "513767637"
  assert_eq "$(tu_parse_bytes "1.234GiB")" "1324997411"
  assert_eq "$(tu_parse_bytes "1.5GiB")" "1610612736"
  assert_eq "$(tu_parse_bytes "512 B")" "512"
  assert_eq "$(tu_parse_bytes "1,234,567")" "1234567"
  assert_eq "$(tu_parse_bytes garbage)" "0"
  assert_eq "$(tu_parse_bytes "")" "0"
}

# KNOWN BUG: numfmt follows the host locale. Under a comma-decimal locale the
# formatter prints "1,5KiB", and the parser reads the "." in rclone's
# "489.967 MiB" as a thousands separator: the result is 1000 times too large.
# The driver feeds rclone's stats line to the parser, so a host with such a
# system locale reports wrong transfer sizes. The rest of the suite runs under
# LC_ALL=C (helpers/setup.bash) and does not see this.
# bats test_tags=known-bug
@test "byte helpers give different values under a comma-decimal locale" {
  local locale_name='' candidate
  for candidate in de_DE.utf8 sl_SI.utf8; do
    if locale -a 2>/dev/null | grep -F -x -q -e "$candidate"; then
      locale_name=$candidate
      break
    fi
  done
  if [[ -z $locale_name ]]; then
    skip "neither de_DE.utf8 nor sl_SI.utf8 is installed"
  fi
  # The exact wrong values depend on the host's numfmt and locale data, so the
  # test asserts only that they are not the C-locale values. A fix that pins
  # the numeric locale makes both lines fail; then assert equality instead.
  [[ $(LC_ALL=$locale_name tu_format_bytes 1536) != "1.5KiB" ]]
  [[ $(LC_ALL=$locale_name tu_parse_bytes "489.967 MiB") != "513767637" ]]
}

@test "rate, elapsed time and ETA use the documented sentinels" {
  assert_eq "$(tu_format_rate 0)" "--"
  assert_eq "$(tu_format_rate -1)" "--"
  assert_eq "$(tu_format_rate 1048576)" "1.0MiB/s"
  assert_eq "$(tu_format_elapsed 0)" "0m 0s"
  assert_eq "$(tu_format_elapsed 90)" "1m 30s"
  assert_eq "$(tu_format_elapsed 3661)" "1h 1m"
  assert_eq "$(tu_calculate_eta 0 100)" "--"
  assert_eq "$(tu_calculate_eta 100 0)" "--"
  assert_eq "$(tu_calculate_eta 10485760 1048576)" "0m 10s"
}

@test "progress line reports percent, interval rate and ETA" {
  local line
  line=$(tu_format_progress 524288 1048576 10)
  assert_eq "$line" "Progress: 512KiB / 1.0MiB (50%) @ 52KiB/s - ETA 0m 10s (0m 10s elapsed)"
}

@test "progress percent is capped at 100 when current exceeds total" {
  local line
  line=$(tu_format_progress 200 100 5)
  assert_contains "$line" "(100%)"
}

@test "directory and file sizes come from du and stat" {
  printf 'abcd' > "$TMP/src/four.txt"
  assert_eq "$(tu_get_dir_size "$TMP/src/four.txt")" "4"
  local dir_size
  dir_size=$(tu_get_dir_size "$TMP/src")
  [[ $dir_size -ge 4 ]]
  assert_eq "$(tu_get_dir_size "$TMP/missing")" "0"
}

@test "replication log path is type, endpoint and timestamp under STATE_DIR" {
  local path
  path=$(tu_get_replication_log_path cloud sp 2026-12-10_010000)
  assert_eq "$path" "$STATE_DIR/replication_logs/cloud/sp_2026-12-10_010000.log"
  [[ -d $STATE_DIR/replication_logs/cloud ]]
}

@test "rclone exit codes map to the documented messages" {
  assert_eq "$(tu_rclone_exit_message 0)" "success"
  assert_eq "$(tu_rclone_exit_message 1)" "syntax/usage error"
  assert_eq "$(tu_rclone_exit_message 2)" "error not otherwise categorised"
  assert_eq "$(tu_rclone_exit_message 3)" "directory not found"
  assert_eq "$(tu_rclone_exit_message 4)" "file not found"
  assert_eq "$(tu_rclone_exit_message 5)" "temporary error (retry may succeed)"
  assert_eq "$(tu_rclone_exit_message 6)" "less serious errors (some transfers failed)"
  assert_eq "$(tu_rclone_exit_message 7)" "fatal error (retries didn't help)"
  assert_eq "$(tu_rclone_exit_message 8)" "transfer limit exceeded"
  assert_eq "$(tu_rclone_exit_message 9)" "check failed (files differ)"
  assert_eq "$(tu_rclone_exit_message 10)" "unknown error (code: 10)"
  assert_eq "$(tu_rclone_exit_message 99)" "unknown error (code: 99)"
}

@test "rsync exit codes map known partial-transfer codes and unknown codes" {
  assert_eq "$(tu_rsync_exit_message 0)" "success"
  assert_eq "$(tu_rsync_exit_message 23)" "partial transfer due to error"
  assert_eq "$(tu_rsync_exit_message 24)" "partial transfer due to vanished source files"
  assert_eq "$(tu_rsync_exit_message 99)" "unknown error (code: 99)"
}

@test "transfer monitor returns the child exit code" {
  bash -c 'sleep 0.2; exit 3' &
  local pid=$!
  call tu_monitor_transfer "$pid" 100 true echo 1
  assert_eq "$status" "3"
  assert_eq "${TU_MONITOR_LAST_BYTES:-0}" "0"
}

@test "sourcing transfer_utils again is a no-op" {
  # shellcheck disable=SC1091
  source "$ROOT/lib/transfer_utils.sh"
  assert_eq "$(tu_format_bytes 1536)" "1.5KiB"
}

@test "exit code constants match the shared table and survive a second source" {
  # shellcheck disable=SC1091
  source "$ROOT/lib/exit_codes.sh"
  # shellcheck disable=SC1091
  source "$ROOT/lib/exit_codes.sh"
  assert_eq "$EXIT_OK" "0"
  assert_eq "$EXIT_ERROR" "1"
  assert_eq "$EXIT_CONFIG" "2"
  assert_eq "$EXIT_LOCK" "3"
  assert_eq "$EXIT_STORAGE" "4"
  assert_eq "$EXIT_VM" "5"
  assert_eq "$EXIT_TOOL" "6"
  assert_eq "$EXIT_USAGE" "7"
  assert_eq "$EXIT_DEPENDENCY" "8"
}
