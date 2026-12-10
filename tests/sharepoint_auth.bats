#!/usr/bin/env bats
# Non-interactive exits of the SharePoint auth helper. The interactive
# rclone config path is not exercised.

load 'helpers/setup'

setup() {
  setup_sandbox
}

@test "help exits 0" {
  run bash "$ROOT/cloud_transports/sharepoint_auth.sh" --help
  assert_eq "$status" "0"
  assert_contains "$output" "--test-only"
  assert_contains "$output" "--remote"
}

@test "an unknown option exits 1" {
  run bash "$ROOT/cloud_transports/sharepoint_auth.sh" --not-a-real-option
  assert_eq "$status" "1"
  assert_contains "$output" "Unknown option"
}

@test "test-only refuses to run when the user is not root" {
  if [[ $EUID -eq 0 ]]; then
    skip "already root"
  fi
  # The helper treats a set CONFIG_INSTANCE as a request to load that
  # instance before the root check. Drop the sandbox value.
  unset CONFIG_INSTANCE
  run bash "$ROOT/cloud_transports/sharepoint_auth.sh" --test-only --folder VMBackups
  assert_eq "$status" "1"
  assert_contains "$output" "must be run as root"
}
