#!/usr/bin/env bash
# ShellCheck gate for the runtime scripts and this test suite.
#
# The scripts that predate this gate carry several hundred findings. They are
# not switched off by code: a repo-wide "disable=SC2086" would also hide every
# new unquoted expansion. tests/shellcheck-baseline.tsv records instead, per
# file and per code, how many findings are accepted. The gate fails when a
# file has more findings of a code than its entry allows. A file with no entry
# is allowed none, so a new driver, a new library and everything under tests/
# are checked in full.
#
# The baseline holds counts, not line numbers. Editing a file does not disturb
# it; adding a finding does. One thing it cannot see: a finding fixed and
# another of the same code added to the same file in one change.
#
# Usage:
#   tests/run_shellcheck.sh              check against the baseline
#   tests/run_shellcheck.sh --tighten    lower entries to the current counts
#                                        and drop the ones that reached zero;
#                                        never adds an entry or raises one
#   tests/run_shellcheck.sh --bootstrap  write a new baseline; only when the
#                                        file does not exist
#
# To accept a new finding in an old file on purpose, raise its count in the
# baseline by hand; the edit then shows in review. Prefer a
# "# shellcheck disable=SCnnnn" line with the reason at the place it applies.
#
# Counts depend on the ShellCheck version, which the baseline names in its
# header. Under another version only the files without a baseline entry are
# checked, and a warning says so. SHELLCHECK_REQUIRE_PINNED=1 (set in CI) turns
# that mismatch into a failure. To move to a new version: delete the baseline,
# run --bootstrap under that version, and review the difference.
#
# ShellCheck runs with --norc so a personal ~/.shellcheckrc cannot change the
# result.

set -euo pipefail
export LC_ALL=C

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

baseline=tests/shellcheck-baseline.tsv

mode=check
case ${1:-} in
  '') ;;
  --tighten) mode=tighten ;;
  --bootstrap) mode=bootstrap ;;
  *)
    printf '%s\n' "usage: tests/run_shellcheck.sh [--tighten | --bootstrap]" >&2
    exit 2
    ;;
esac

if ! command -v shellcheck >/dev/null 2>&1; then
  printf '%s\n' "shellcheck is required" >&2
  exit 1
fi
version=$(shellcheck --version | awk '$1 == "version:" { print $2 }')

mapfile -d '' files < <(
  find . \( -name '*.sh' -o -name '*.bash' -o -name '*.bats' \) \
    -not -path './.git/*' \
    -not -path './tests/tmp/*' \
    -not -path './tests/fixtures/*' \
    -not -path './vmbackup-manager/*' \
    -not -path './build/*' \
    -not -path './archive/*' \
    -not -path './tests/soak/*' \
    -print0 | sort -z
)
if [[ ${#files[@]} -eq 0 ]]; then
  printf '%s\n' "shellcheck: no scripts found" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Exit status 1 means "findings", which is the normal case here. Anything
# higher, or anything on stderr, means ShellCheck could not do its job.
sc_status=0
shellcheck --norc -f gcc "${files[@]}" > "$work/raw" 2> "$work/err" || sc_status=$?
if [[ $sc_status -gt 1 || -s $work/err ]]; then
  printf '%s\n' "shellcheck: failed to run (exit $sc_status)" >&2
  cat "$work/err" "$work/raw" >&2
  exit 1
fi

# One finding per line: ./lib/x.sh:12:5: warning: text [SC2155]
finding='^\./([^:]+):[0-9]+:[0-9]+: [a-z]+: .* \[(SC[0-9]+)\]$'
if grep -v -E "$finding" "$work/raw" > "$work/unparsed"; then
  printf '%s\n' "shellcheck: output lines this script does not understand:" >&2
  cat "$work/unparsed" >&2
  exit 1
fi

# file <TAB> code <TAB> count
sed -E "s|$finding|\\1\\t\\2|" "$work/raw" | sort | uniq -c \
  | awk '{ print $2 "\t" $3 "\t" $1 }' > "$work/actual"

write_header() {
  cat << EOF
# ShellCheck findings accepted in the scripts that predate the gate.
# Read and maintained by tests/run_shellcheck.sh; its header explains the rules.
# Columns, tab-separated: file, code, accepted count.
# shellcheck-version: $version
EOF
}

if [[ $mode == bootstrap ]]; then
  if [[ -e $baseline ]]; then
    printf '%s\n' "shellcheck: $baseline exists; delete it first to rebuild it" >&2
    exit 1
  fi
  if grep -E '^tests/' "$work/actual" >&2; then
    printf '%s\n' "shellcheck: files under tests/ get no baseline entry; fix the findings above" >&2
    exit 1
  fi
  { write_header; cat "$work/actual"; } > "$baseline"
  printf '%s\n' "shellcheck: wrote $baseline ($(wc -l < "$work/actual") entries, ShellCheck $version)"
  exit 0
fi

if [[ ! -f $baseline ]]; then
  printf '%s\n' "shellcheck: $baseline is missing; run tests/run_shellcheck.sh --bootstrap" >&2
  exit 1
fi
pinned=$(sed -n 's/^# shellcheck-version: //p' "$baseline")
grep -v '^#' "$baseline" > "$work/allowed" || true

pinned_ok=1
if [[ $version != "$pinned" ]]; then
  pinned_ok=0
  if [[ ${SHELLCHECK_REQUIRE_PINNED:-0} == 1 || $mode == tighten ]]; then
    printf '%s\n' "shellcheck: version $version found, the baseline is for $pinned" >&2
    exit 1
  fi
  printf '%s\n' "shellcheck: WARNING: version $version found, the baseline is for $pinned." >&2
  printf '%s\n' "  Checking only the files without a baseline entry; CI checks the rest." >&2
fi

if [[ $mode == tighten ]]; then
  awk -F '\t' -v OFS='\t' '
    NR == FNR { actual[$1 FS $2] = $3; next }
    {
      now = (($1 FS $2) in actual) ? actual[$1 FS $2] : 0
      keep = (now < $3) ? now : $3
      if (keep > 0) print $1, $2, keep
    }
  ' "$work/actual" "$work/allowed" > "$work/tightened"
  { write_header; cat "$work/tightened"; } > "$baseline"
  printf '%s\n' "shellcheck: $baseline now has $(wc -l < "$work/tightened") entries (was $(wc -l < "$work/allowed"))"
  exit 0
fi

# Rows of file, code, found, allowed for every count above its allowance.
# Under a ShellCheck other than the pinned one, skip the files the baseline
# knows: their counts were taken with the pinned version.
awk -F '\t' -v OFS='\t' -v pinned_ok="$pinned_ok" '
  NR == FNR { allowed[$1 FS $2] = $3; known[$1] = 1; next }
  {
    if (!pinned_ok && ($1 in known)) next
    limit = (($1 FS $2) in allowed) ? allowed[$1 FS $2] : 0
    if ($3 > limit) print $1, $2, $3, limit
  }
' "$work/allowed" "$work/actual" > "$work/over"

if [[ -s $work/over ]]; then
  printf '%s\n' "shellcheck: findings above the baseline:" >&2
  while IFS=$'\t' read -r file code found limit; do
    printf '\n%s: %s found %s, baseline allows %s\n' "$file" "$code" "$found" "$limit" >&2
    grep -F -e "./$file:" "$work/raw" | grep -F -e "[$code]" >&2
  done < "$work/over"
  printf '\n%s\n' "Fix them, or see the header of tests/run_shellcheck.sh." >&2
  exit 1
fi

if [[ $pinned_ok -eq 1 ]]; then
  lower=$(awk -F '\t' '
    NR == FNR { actual[$1 FS $2] = $3; next }
    { now = (($1 FS $2) in actual) ? actual[$1 FS $2] : 0; if (now < $3) n++ }
    END { print n + 0 }
  ' "$work/actual" "$work/allowed")
  if [[ $lower -gt 0 ]]; then
    printf '%s\n' "shellcheck: $lower baseline entries can be lowered: tests/run_shellcheck.sh --tighten"
  fi
fi

printf '%s\n' "shellcheck: OK (${#files[@]} files, ShellCheck $version)"
