#!/usr/bin/env bash

# Shared bundle assembly, sourced by build-app.sh and release.sh.
APP_NAME="TokenRation"
MCP_NAME="tokenration-mcp"
BUNDLE_ID="com.milosrandelovic.tokenration"
BUILD_VERSION="1"
MIN_MACOS="14.0"
ICON_NAME="AppIcon"

# The version a build carries. release.yml passes the one it worked out from the pull requests' semver labels; any other
# build takes the latest version tag its checkout has, or 0.0.0 when it has none.
SHORT_VERSION="${SHORT_VERSION:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)}"
SHORT_VERSION="${SHORT_VERSION#v}"
SHORT_VERSION="${SHORT_VERSION:-0.0.0}"

# Build the release binary and lay out <APP_NAME>.app (unsigned).
# Sets $APP to the bundle path for the caller.
assemble_bundle() {
  local root
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  cd "$root" || return

  echo "==> Building release"
  # SwiftPM passes the deployment target to the linker but not the SDK version, so ld stamps
  # LC_BUILD_VERSION's sdk field with the deployment target instead of the SDK actually used.
  # AppKit reads that stamp to pick a control's appearance, so without this a local build renders
  # system controls as macOS 14 would while the released build renders them as its own SDK does.
  local sdkVersion
  sdkVersion="$(xcrun --show-sdk-version)"
  swift build -c release -Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_MACOS" -Xlinker "$sdkVersion"
  local binDir
  binDir="$(swift build -c release --show-bin-path)"
  local bin="$binDir/$APP_NAME"

  APP="$root/$APP_NAME.app"
  local contents="$APP/Contents"
  echo "==> Assembling $APP_NAME.app"
  rm -rf "$APP"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  cp "$bin" "$contents/MacOS/$APP_NAME"
  # Bundled MCP server; the Homebrew cask symlinks this onto the PATH.
  cp "$binDir/$MCP_NAME" "$contents/MacOS/$MCP_NAME"
  # LSUIElement keeps it out of the Dock, but Finder, Spotlight, the About panel and every
  # notification still show the icon.
  cp "$root/Resources/$ICON_NAME.icns" "$contents/Resources/$ICON_NAME.icns"

  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>$APP_NAME</string>
	<key>CFBundleDisplayName</key><string>$APP_NAME</string>
	<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
	<key>CFBundleExecutable</key><string>$APP_NAME</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
	<key>CFBundleVersion</key><string>$BUILD_VERSION</string>
	<key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
	<key>CFBundleIconFile</key><string>$ICON_NAME</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
}

# Updates the tap's cask for VERSION and SHA256, from the repository root, as release.sh runs it. The cask is TAP_CASK, or
# ../homebrew-tokenration/Casks/tokenration.rb when TAP_CASK is unset.
# - In GitHub Actions, with the cask present, update-cask.sh rewrites it; release.yml puts it in the tap's pull request.
# - In a local run, with the cask present, update-cask.sh only prints it rewritten (--dry-run), so the sibling tap
#   checkout is left as it was.
# - A missing cask fails in GitHub Actions, or when TAP_CASK is set, so a release stops before its tag rather than
#   releasing with no cask for the tap's pull request.
# - A local run with no cask and no TAP_CASK says there is nothing to print, and succeeds.
# Whatever update-cask.sh returns, this returns, so a cask it refuses fails here too.
update_tap_cask() {
  local version=$1 sha=$2 tapCask=${TAP_CASK:-}
  local cask=${tapCask:-../homebrew-tokenration/Casks/tokenration.rb}
  local scripts
  scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [ -f "$cask" ] && [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    "$scripts/update-cask.sh" "$cask" "$version" "$sha"
  elif [ -f "$cask" ]; then
    "$scripts/update-cask.sh" --dry-run "$cask" "$version" "$sha"
  elif [ -n "$tapCask" ] || [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    echo "ERROR: No cask at $cask." >&2
    return 1
  else
    echo "==> No cask at $cask to print; release.yml writes the cask in the tap's pull request."
  fi
}
