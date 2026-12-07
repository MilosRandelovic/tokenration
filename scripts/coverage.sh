#!/usr/bin/env bash
# Runs the suite with coverage and reports it per library, file by file. It reports only: the floors CI
# will enforce are set once these numbers have been seen.
set -euo pipefail

cd "$(dirname "$0")/.."

swift test --parallel --enable-code-coverage --explicit-target-dependency-import-check error

coverage_json="$(swift test --show-codecov-path)"
build_directory="$(dirname "$(dirname "$coverage_json")")"
profile="$(dirname "$coverage_json")/default.profdata"
# SwiftPM names the test bundle after the test target or after the package, depending on its build system.
test_binary="$build_directory/TokenRationTests.xctest/Contents/MacOS/TokenRationTests"
if [[ ! -e "$test_binary" ]]; then
  test_binary="$build_directory/TokenRationPackageTests.xctest/Contents/MacOS/TokenRationPackageTests"
fi
for required in "$profile" "$test_binary"; do
  if [[ ! -e "$required" ]]; then
    echo "error: coverage input is missing: $required" >&2
    exit 1
  fi
done

# One report per library the tests import. The executables are launchers, which no test runs.
report() {
  local area="$1" library="$2"
  echo
  echo "== $area (Sources/$library)"
  xcrun llvm-cov report "$test_binary" -instr-profile="$profile" "$PWD/Sources/$library"
}
report "App" TokenRationApp
report "Shared state" UsageState
