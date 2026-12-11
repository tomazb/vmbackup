#!/usr/bin/env bash
# Fake provider driver. Tests copy this file to cloud_transport_fake.sh and
# point the cloud replication module at that directory. It records every
# entry point the module might call. Only upload is part of the contract.
# The module reads the CLOUD_TRANSPORT_* globals set here after it sources this
# file; ShellCheck sees only the assignments (SC2034).
# shellcheck disable=SC2034

: "${FAKE_DRIVER_LOG:=/dev/null}"
# setup_sandbox exports TMP. Stop here if it is missing; never fall back to /tmp.
: "${TMP:?cloud_transport_fake.sh needs the sandbox TMP}"

printf '%s\n' "sourced fake" >> "$FAKE_DRIVER_LOG"

cloud_transport_fake_init() { printf 'init %s\n' "$*" >> "$FAKE_DRIVER_LOG"; }
cloud_transport_fake_sync() { printf 'sync %s\n' "$*" >> "$FAKE_DRIVER_LOG"; }
cloud_transport_fake_verify() { printf 'verify %s\n' "$*" >> "$FAKE_DRIVER_LOG"; }
cloud_transport_fake_cleanup() { printf 'cleanup %s\n' "$*" >> "$FAKE_DRIVER_LOG"; }
cloud_transport_fake_test_connection() { printf 'test_connection %s\n' "$*" >> "$FAKE_DRIVER_LOG"; }
cloud_transport_fake_check_quota() { printf 'check_quota %s\n' "$*" >> "$FAKE_DRIVER_LOG"; }
cloud_transport_fake_get_free_space() {
  printf 'get_free_space %s\n' "$*" >> "$FAKE_DRIVER_LOG"
  printf '%s\n' 0
}

cloud_transport_fake_upload() {
  local dest_num=$1
  printf 'upload %s\n' "$*" >> "$FAKE_DRIVER_LOG"
  FAKE_UPLOAD_SEEN=$(( ${FAKE_UPLOAD_SEEN:-0} + 1 ))

  local set_metrics=${FAKE_SET_METRICS:-yes}
  local do_set=0
  if [[ $set_metrics == yes ]]; then
    do_set=1
  elif [[ $set_metrics == first && $FAKE_UPLOAD_SEEN -eq 1 ]]; then
    do_set=1
  fi
  if [[ $do_set -eq 1 ]]; then
    CLOUD_TRANSPORT_THROTTLE_COUNT=${FAKE_THROTTLE:-4}
    CLOUD_TRANSPORT_BWLIMIT_FINAL=${FAKE_BWLIMIT:-12345}
    CLOUD_TRANSPORT_DEST_AVAIL_BYTES=${FAKE_AVAIL:-111}
    CLOUD_TRANSPORT_DEST_TOTAL_BYTES=${FAKE_TOTAL:-222}
    CLOUD_TRANSPORT_DEST_SPACE_KNOWN=${FAKE_SPACE_KNOWN:-1}
    printf 'metric throttle %s\n' "$CLOUD_TRANSPORT_THROTTLE_COUNT" >> "$FAKE_DRIVER_LOG"
  fi

  if [[ ${FAKE_TOUCH_TOTALS:-yes} == yes ]]; then
    CLOUD_REPLICATION_TOTAL_BYTES=$(( ${CLOUD_REPLICATION_TOTAL_BYTES:-0} + ${FAKE_BYTES:-100} ))
    CLOUD_REPLICATION_TOTAL_FILES=$(( ${CLOUD_REPLICATION_TOTAL_FILES:-0} + ${FAKE_FILES:-2} ))
  fi

  if [[ ${FAKE_APPEND_STATUS:-yes} == yes ]]; then
    local name bytes files dur message st
    eval "name=\${CLOUD_DEST_${dest_num}_NAME}"
    bytes=${FAKE_BYTES:-100}
    files=${FAKE_FILES:-2}
    dur=${FAKE_DURATION:-7}
    message=${FAKE_MESSAGE:-}
    st=${FAKE_STATUS_TEXT:-success}
    CLOUD_REPLICATION_DEST_STATUS+=("${name}|${st}|${bytes}|${files}|${dur}|${message}")
  fi

  local rc=${FAKE_UPLOAD_RC:-0}
  if [[ -f $TMP/upload_rc_${dest_num} ]]; then
    rc=$(<"$TMP/upload_rc_${dest_num}")
  fi
  return "$rc"
}
