#!/usr/bin/env bash
# Splits the UI accessibility tests into shards for CI.
#
#   accessibility-test-shard.sh --list          every test id, sorted
#   accessibility-test-shard.sh K N             -only-testing lines for shard K of N
#   accessibility-test-shard.sh --verify FILE   diff xcodebuild's flat text
#                                               enumeration against --list
#
# Test ids come from the source files, so no build is needed. The class is the
# file name before "+" or ".swift". Every line with "func test" must match the
# strict pattern below, or the script exits 1: a method it cannot read would
# silently never run. Exit 64 is a usage error. A shard with no tests exits 1,
# because xcodebuild with no -only-testing would run the whole target.
#
# ACCESSIBILITY_TESTS_DIR overrides the source folder (used by the tests).

set -euo pipefail
export LC_ALL=C

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
dir="${ACCESSIBILITY_TESTS_DIR:-$repo_root/ios/RegardsAccessibilityTests}"
target="RegardsAccessibilityTests"
strict='^    func (test[A-Za-z0-9_]+)\(\)( async)?( throws)? \{$'

usage() {
  echo "usage: $0 --list | K N | --verify FILE" >&2
  exit 64
}

# Prints "<target>/<Class>/<method>" lines, unsorted. Exits 1 on a method that
# misses the strict pattern.
scan() {
  local file base class line n bad=0
  for file in "$dir"/*.swift; do
    [[ -e "$file" ]] || continue
    base="$(basename "$file" .swift)"
    class="${base%%+*}"
    n=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      n=$((n + 1))
      case "$line" in
        *"func test"*)
          if [[ "$line" =~ $strict ]]; then
            echo "$target/$class/${BASH_REMATCH[1]}"
          else
            echo "error: $(basename "$file"):$n: test method does not match the strict pattern: $line" >&2
            bad=1
          fi
          ;;
      esac
    done < "$file"
  done
  return $bad
}

list_ids() {
  local raw dups
  raw="$(scan)" || exit 1
  [[ -n "$raw" ]] || { echo "error: no tests found in $dir" >&2; exit 1; }
  dups="$(printf '%s\n' "$raw" | sort | uniq -d)"
  if [[ -n "$dups" ]]; then
    echo "error: duplicate test ids:" >&2
    printf '%s\n' "$dups" >&2
    exit 1
  fi
  printf '%s\n' "$raw" | sort
}

[[ $# -ge 1 ]] || usage

case "$1" in
  --list)
    [[ $# -eq 1 ]] || usage
    list_ids
    ;;
  --verify)
    [[ $# -eq 2 ]] || usage
    [[ -f "$2" ]] || { echo "error: no such file: $2" >&2; exit 64; }
    expected="$(list_ids)"
    actual="$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/\(\)$//' "$2" \
      | grep -E "^$target/[A-Za-z0-9_]+/test[A-Za-z0-9_]+$" | sort -u || true)"
    if [[ "$expected" != "$actual" ]]; then
      echo "error: the source list and xcodebuild's enumeration differ" >&2
      echo "< only in the source list, > only in the enumeration" >&2
      diff <(printf '%s\n' "$expected") <(printf '%s\n' "$actual") >&2 || true
      exit 1
    fi
    echo "verified: $(printf '%s\n' "$expected" | wc -l | tr -d ' ') tests match"
    ;;
  *)
    [[ $# -eq 2 ]] || usage
    [[ "$1" =~ ^[0-9]+$ && "$2" =~ ^[0-9]+$ ]] || usage
    k=$((10#$1)); n=$((10#$2))
    (( n >= 1 && k >= 1 && k <= n )) || usage
    ids="$(list_ids)"
    out="$(printf '%s\n' "$ids" | awk -v k="$k" -v n="$n" '(NR - 1) % n == k - 1 { print "-only-testing:" $0 }')"
    [[ -n "$out" ]] || { echo "error: shard $k of $n is empty" >&2; exit 1; }
    printf '%s\n' "$out"
    ;;
esac
