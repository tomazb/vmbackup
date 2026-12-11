#!/usr/bin/env bash
# Run the bats suite. `make test` executes every tests/*.sh file.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if ! command -v bats >/dev/null 2>&1; then
  printf '%s\n' "bats (bats-core) is required" >&2
  exit 1
fi

exec bats "$@" "$root/tests"
