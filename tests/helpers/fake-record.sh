#!/usr/bin/env bash
# Generic stand-in for virsh, virtnbdbackup and virtnbdrestore.
# Records the command name and arguments, then exits 0.

dir=${FAKE_RCLONE_DIR:-}
if [[ -z $dir ]]; then
  printf '%s\n' "fake-record: FAKE_RCLONE_DIR is not set" >&2
  exit 97
fi
mkdir -p "$dir"
{
  basename "$0"
  printf '%s\n' "$@"
  printf '\n'
} >> "$dir/tools.log"
exit 0
