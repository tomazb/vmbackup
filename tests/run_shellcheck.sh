#!/usr/bin/env bash
# ShellCheck the runtime scripts and this test suite.
# .shellcheckrc disables the pre-existing warning and note codes so a clean
# tree exits 0. New codes still fail.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if ! command -v shellcheck >/dev/null 2>&1; then
  printf '%s\n' "shellcheck is required" >&2
  exit 1
fi

mapfile -d '' files < <(
  find . \( -name '*.sh' -o -name '*.bats' \) \
    -not -path './.git/*' \
    -not -path './tests/tmp/*' \
    -not -path './tests/fixtures/*' \
    -not -path './vmbackup-manager/*' \
    -not -path './build/*' \
    -not -path './archive/*' \
    -not -path './tests/soak/*' \
    -print0 | LC_ALL=C sort -z
)

if [[ ${#files[@]} -eq 0 ]]; then
  printf '%s\n' "shellcheck: no scripts found" >&2
  exit 1
fi

shellcheck "${files[@]}"
printf '%s\n' "shellcheck: OK (${#files[@]} files)"
