#!/usr/bin/env bash
set -euo pipefail

script_directory="$(cd "$(dirname "$0")" && pwd)"
repository_root="$(dirname "$script_directory")"
cd "$repository_root"

swift test --parallel --enable-code-coverage --explicit-target-dependency-import-check error

coverage_json="$(swift test --show-codecov-path)"
coverage_directory="$(dirname "$coverage_json")"
build_directory="$(dirname "$coverage_directory")"
profile="$coverage_directory/default.profdata"
# SwiftPM names the test bundle after the test target or after the package, depending on its build system.
test_binary="$build_directory/TokenRationTests.xctest/Contents/MacOS/TokenRationTests"
package_test_binary="$build_directory/TokenRationPackageTests.xctest/Contents/MacOS/TokenRationPackageTests"
if [[ ! -e "$test_binary" && -e "$package_test_binary" ]]; then
  test_binary="$package_test_binary"
fi
mcp_binary="$build_directory/tokenration-mcp"

for required_file in "$profile" "$test_binary" "$mcp_binary"; do
  if [[ ! -e "$required_file" ]]; then
    echo "error: coverage input is missing: $required_file" >&2
    exit 1
  fi
done

coverage_temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/tokenration-coverage.XXXXXX")"
trap 'rm -rf "$coverage_temporary_directory"' EXIT

logic_report="$coverage_temporary_directory/logic.json"
mcp_report="$coverage_temporary_directory/mcp.json"

# The launchers, the live dependencies, the views and the start-up wiring are left out: no test runs them, by the
# rule that tests never reach this Mac's real state.
xcrun llvm-cov export "$test_binary" \
  -instr-profile="$profile" \
  -summary-only \
  -ignore-filename-regex='(^|/)(Tests|\.build)/|/Sources/(TokenRationLive|TokenRationLauncher|TokenRationMCPLauncher)/|/Sources/TokenRation/(Application|AppDelegate|StatusBarController|UsagePanelView)\.swift' \
  > "$logic_report"

xcrun llvm-cov export "$mcp_binary" \
  -instr-profile="$profile" \
  -summary-only \
  -ignore-filename-regex='(^|/)(Tests|\.build)/|/Sources/(UsageState|TokenRation|TokenRationLive|TokenRationLauncher|TokenRationMCPLauncher)/' \
  > "$mcp_report"

"$script_directory/check-coverage.sh" "Core and application model" "$logic_report" 90 90 90
"$script_directory/check-coverage.sh" "MCP server" "$mcp_report" 90 90 90
