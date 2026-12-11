#!/usr/bin/env bash
# Stand-in for rclone. Records every invocation and returns a scripted result.
#
# Control directory ($FAKE_RCLONE_DIR):
#   calls/<n>       arguments of the n-th invocation (from 1), one per line
#   seq_<sub>       exit codes, one per line, consumed from the top
#   rc_<sub>        exit code used when seq_<sub> is missing or empty
#   stdout_<sub>    stdout to print instead of the built-in body
#   stderr_<sub>    stderr printed when the exit code is non-zero
#   fail_stderr     fallback stderr for any non-zero exit
#   errors_to       "log": write that error text to --log-file=... instead of
#                   stderr. This is what rclone does. rclone 1.75.2 run with
#                   --log-file left stdout and stderr empty on failure. The
#                   default is stderr, which the SharePoint driver reads.
#   logbody         appended to --log-file=... only when the exit code is 0

set -u

dir=${FAKE_RCLONE_DIR:-}
if [[ -z $dir ]]; then
  printf '%s\n' "fake-rclone: FAKE_RCLONE_DIR is not set" >&2
  exit 97
fi
mkdir -p "$dir"

mkdir -p "$dir/calls"
call_no=1
while [[ -e $dir/calls/$call_no ]]; do
  call_no=$((call_no + 1))
done
if [[ $# -gt 0 ]]; then
  printf '%s\n' "$@" > "$dir/calls/$call_no"
else
  : > "$dir/calls/$call_no"
fi

sub=${1:-}
log_file=
for arg in "$@"; do
  case $arg in
    --log-file=*) log_file=${arg#--log-file=} ;;
    --files-from=*) cp "${arg#--files-from=}" "$dir/files-from" 2>/dev/null || true ;;
  esac
done

rc=0
seq_file=$dir/seq_$sub
if [[ -s $seq_file ]]; then
  rc=$(head -n 1 "$seq_file")
  tail -n +2 "$seq_file" > "$seq_file.next"
  mv "$seq_file.next" "$seq_file"
elif [[ -f $dir/rc_$sub ]]; then
  rc=$(<"$dir/rc_$sub")
fi

if [[ -n $log_file && -f $dir/logbody && $rc -eq 0 ]]; then
  cat "$dir/logbody" >> "$log_file"
fi

if [[ -f $dir/stdout_$sub ]]; then
  cat "$dir/stdout_$sub"
elif [[ $sub == version ]]; then
  printf '%s\n' "rclone v1.65.0-fake"
elif [[ $sub == about ]]; then
  printf '%s\n' "Total:   10G" "Used:    1G" "Free:    9G"
fi

if [[ $rc -ne 0 ]]; then
  err_file=
  if [[ -f $dir/stderr_$sub ]]; then
    err_file=$dir/stderr_$sub
  elif [[ -f $dir/fail_stderr ]]; then
    err_file=$dir/fail_stderr
  fi
  if [[ -n $err_file ]]; then
    if [[ -n $log_file && -f $dir/errors_to && $(<"$dir/errors_to") == log ]]; then
      cat "$err_file" >> "$log_file"
    else
      cat "$err_file" >&2
    fi
  fi
fi

exit "$rc"
