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
# When both exist, the newer one is the current build: -nt is also true when only the package-named bundle exists.
test_binary="$build_directory/TokenRationTests.xctest/Contents/MacOS/TokenRationTests"
package_test_binary="$build_directory/TokenRationPackageTests.xctest/Contents/MacOS/TokenRationPackageTests"
if [[ "$package_test_binary" -nt "$test_binary" ]]; then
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

# The libraries the tests link: UsageState, TokenRation and TokenRationMCP, which the MCP area below measures again
# on its own binary. Left out are the launchers and TokenRationLive, which hold no decisions and which the test target
# cannot import, and the views and the call that runs the app (Application, StatusBarController, UsagePanelView), which
# drive AppKit and SwiftUI and no test runs; the rules they use live in measured files such as MenuBarLayout.
xcrun llvm-cov export "$test_binary" \
  -instr-profile="$profile" \
  -summary-only \
  -ignore-filename-regex='(^|/)(Tests|\.build)/|/Sources/(TokenRationLive|TokenRationLauncher|TokenRationMCPLauncher)/|/Sources/TokenRation/(Application|StatusBarController|UsagePanelView)\.swift' \
  > "$logic_report"

xcrun llvm-cov export "$mcp_binary" \
  -instr-profile="$profile" \
  -summary-only \
  -ignore-filename-regex='(^|/)(Tests|\.build)/|/Sources/(UsageState|TokenRation|TokenRationLive|TokenRationLauncher|TokenRationMCPLauncher)/' \
  > "$mcp_report"

"$script_directory/check-coverage.sh" "Libraries" "$logic_report" 90 90 90
"$script_directory/check-coverage.sh" "MCP server" "$mcp_report" 90 90 90
