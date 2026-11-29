#!/usr/bin/env bash
# Tests for scripts/accessibility-test-shard.sh. The real_* cases read the real
# ios/RegardsAccessibilityTests folder; the rest build a throwaway folder and
# point ACCESSIBILITY_TESTS_DIR at it. Runs under bash 3.2 and newer.

set -euo pipefail
export LC_ALL=C

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
script="$repo_root/scripts/accessibility-test-shard.sh"
fixture_enum="$repo_root/scripts/tests/fixtures/accessibility-test-shard/enumeration.txt"
real_dir="$repo_root/ios/RegardsAccessibilityTests"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 ($2)" >&2; failures=$((failures + 1)); }

# expect_status NAME WANT_STATUS ARGS...  (uses $ACCESSIBILITY_TESTS_DIR as set)
# Leaves stdout in $work/out and stderr in $work/err.
expect_status() {
  local name="$1" want="$2" got=0
  shift 2
  bash "$script" "$@" > "$work/out" 2> "$work/err" || got=$?
  if [[ "$got" -eq "$want" ]]; then pass "$name"; else fail "$name" "want exit $want, got $got"; fi
}

new_fixture() {
  rm -rf "$work/fx"
  mkdir -p "$work/fx"
  ACCESSIBILITY_TESTS_DIR="$work/fx"
  export ACCESSIBILITY_TESTS_DIR
}

unset ACCESSIBILITY_TESTS_DIR

# real_tree_partition
all="$(bash "$script" --list)"
ok=1
for n in 1 2 3 4 5 7; do
  : > "$work/union"
  min=999999; max=0
  k=1
  while [[ "$k" -le "$n" ]]; do
    bash "$script" "$k" "$n" > "$work/shard"
    size="$(wc -l < "$work/shard" | tr -d ' ')"
    [[ "$size" -lt "$min" ]] && min="$size"
    [[ "$size" -gt "$max" ]] && max="$size"
    sed 's/^-only-testing://' "$work/shard" >> "$work/union"
    k=$((k + 1))
  done
  if [[ "$(sort "$work/union")" != "$all" ]]; then ok=0; echo "n=$n: union differs from --list" >&2; fi
  if [[ -n "$(sort "$work/union" | uniq -d)" ]]; then ok=0; echo "n=$n: an id is in 2 shards" >&2; fi
  if [[ $((max - min)) -gt 1 ]]; then ok=0; echo "n=$n: sizes $min..$max differ by more than 1" >&2; fi
done
if [[ "$ok" -eq 1 ]]; then pass real_tree_partition; else fail real_tree_partition "see above"; fi

# real_tree_count_matches_loose_grep
listed="$(printf '%s\n' "$all" | wc -l | tr -d ' ')"
loose="$(cat "$real_dir"/*.swift | grep -c 'func test' || true)"
if [[ "$listed" -eq "$loose" && "$listed" -gt 0 ]]; then
  pass real_tree_count_matches_loose_grep
else
  fail real_tree_count_matches_loose_grep "list $listed, loose grep $loose"
fi

# deterministic
bash "$script" 2 3 > "$work/a"
bash "$script" 2 3 > "$work/b"
if cmp -s "$work/a" "$work/b"; then pass deterministic; else fail deterministic "outputs differ"; fi

# fixture_shapes
new_fixture
cat > "$work/fx/FooTests+Bar.swift" <<'SWIFT'
final class FooTests: XCTestCase {
    @MainActor
    func testA() throws {
    }

    func testB() async throws {
    }

    func testC() {
    }

    func helper() {
    }
}
SWIFT
expect_status fixture_shapes_exit 0 --list
want="RegardsAccessibilityTests/FooTests/testA
RegardsAccessibilityTests/FooTests/testB
RegardsAccessibilityTests/FooTests/testC"
if [[ "$(cat "$work/out")" == "$want" ]]; then pass fixture_shapes; else fail fixture_shapes "got: $(cat "$work/out")"; fi

# fixture_rejects_unmatched
bad_case() {
  local name="$1" line="$2"
  new_fixture
  printf 'final class FooTests {\n    func testOk() {\n    }\n%s\n    }\n}\n' "$line" > "$work/fx/FooTests.swift"
  expect_status "$name" 1 --list
  if grep -q 'FooTests.swift:4' "$work/err"; then pass "${name}_names_file_line"; else fail "${name}_names_file_line" "stderr: $(cat "$work/err")"; fi
}
bad_case fixture_rejects_two_space_indent '  func testD() {'
bad_case fixture_rejects_private '    private func testE() {'
bad_case fixture_rejects_params '    func testF(_ x: Int) {'

# fixture_rejects_duplicate
new_fixture
printf 'final class FooTests {\n    func testDup() {\n    }\n}\n' > "$work/fx/FooTests.swift"
printf 'extension FooTests {\n    func testDup() {\n    }\n}\n' > "$work/fx/FooTests+More.swift"
expect_status fixture_rejects_duplicate 1 --list

# empty_shard_fails
new_fixture
printf 'final class FooTests {\n    func testOne() {\n    }\n    func testTwo() {\n    }\n}\n' > "$work/fx/FooTests.swift"
expect_status empty_shard_fails 1 3 3
expect_status two_shards_of_two_work 0 2 2

# bad_args
expect_status bad_args_zero_k 64 0 3
expect_status bad_args_k_over_n 64 4 3
expect_status bad_args_zero_n 64 1 0
expect_status bad_args_not_a_number 64 a 3
expect_status bad_args_none 64
expect_status bad_args_one_number 64 1
expect_status bad_args_list_extra 64 --list x

# verify_equal / verify_extra / verify_missing
unset ACCESSIBILITY_TESTS_DIR
expect_status verify_equal 0 --verify "$fixture_enum"

{ cat "$fixture_enum"; printf '\n\tRegardsAccessibilityTests/ScreensAccessibilityTests/testBrandNewExtra()\n'; } > "$work/extra.txt"
expect_status verify_extra 1 --verify "$work/extra.txt"
if grep -q 'testBrandNewExtra' "$work/err"; then pass verify_extra_names_id; else fail verify_extra_names_id "stderr: $(cat "$work/err")"; fi

first="$(grep -m1 'RegardsAccessibilityTests/' "$fixture_enum" | sed -E 's/^[[:space:]]+//; s/\(\)$//')"
grep -vF -- "$first" "$fixture_enum" > "$work/missing.txt"
expect_status verify_missing 1 --verify "$work/missing.txt"
if grep -qF -- "$first" "$work/err"; then pass verify_missing_names_id; else fail verify_missing_names_id "stderr: $(cat "$work/err")"; fi

if [[ "$failures" -ne 0 ]]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all passed"
