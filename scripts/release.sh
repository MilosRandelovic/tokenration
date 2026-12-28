#!/usr/bin/env bash

# Build, sign and notarize TokenRation.app, then rewrite the Homebrew cask's version and
# checksum. Run by release.yml for each release; also runnable locally, where it prints the cask as the
# release would write it and leaves the sibling tap checkout as it was.
#
# The app is signed with a "Developer ID Application" certificate and the hardened runtime, notarized
# and stapled. Without that certificate it refuses to build: an ad-hoc release would install but be
# quarantined by Gatekeeper on first launch.
#
# Environment:
#   SHORT_VERSION   the version to build (default: the latest version tag, or 0.0.0 when there is none)
#   SIGN_IDENTITY   signing identity to use instead of the first Developer ID found
#   NOTARY_PROFILE  stored notarytool credential profile (default: TokenRation-notary)
#   NOTARY_APPLE_ID, NOTARY_TEAM_ID, NOTARY_PASSWORD
#                   notary credentials, used instead of a stored profile
#   TAP_CASK        cask file to rewrite in GitHub Actions, or to print rewritten in a local run
#                   (default: ../homebrew-tokenration/Casks/tokenration.rb); a cask that is missing stops
#                   the release in GitHub Actions, or when TAP_CASK is set
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/common.sh

NOTARY_PROFILE="${NOTARY_PROFILE:-TokenRation-notary}"

# 1. Locate the Developer ID Application signing identity.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning \
  | awk -F'"' '/Developer ID Application/{print $2; exit}')}"
if [ -z "$IDENTITY" ]; then
  echo "ERROR: No 'Developer ID Application' certificate in your Keychain." >&2
  echo "You currently have:" >&2
  security find-identity -v -p codesigning | sed 's/^/    /' >&2
  echo "Create one in Xcode ▸ Settings ▸ Accounts ▸ Manage Certificates ▸ + ▸" >&2
  echo "'Developer ID Application' (needs a paid Apple Developer Program membership)." >&2
  exit 1
fi
echo "==> Signing identity: $IDENTITY"

# A distributable build starts from nothing. Incremental output is right for a dev loop, but
# what people install should not be linked against objects left by an earlier configuration —
# and a stale link is hard to spot, since the build reports success either way. Costs about
# nine seconds here, and nothing in CI, where the cache is empty regardless.
echo "==> Cleaning previous build output"
rm -rf .build

assemble_bundle

# 2. Sign with hardened runtime + secure timestamp (both required for notarization).
echo "==> Code-signing (Developer ID, hardened runtime)"
SIGN_ARGS=(--force --options runtime --timestamp --sign "$IDENTITY")
codesign "${SIGN_ARGS[@]}" "$APP/Contents/MacOS/$MCP_NAME"
codesign "${SIGN_ARGS[@]}" "$APP/Contents/MacOS/$APP_NAME"
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

# 3. Notarize (zip, submit, wait for Apple's verdict).
ZIP="$APP_NAME.zip"
rm -f "$ZIP"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
echo "==> Submitting to Apple notary service — may take a few minutes"
if [ -n "${NOTARY_APPLE_ID:-}" ]; then
  xcrun notarytool submit "$ZIP" --apple-id "$NOTARY_APPLE_ID" \
    --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_PASSWORD" --wait
else
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
fi

# 4. Staple the ticket onto the app and confirm Gatekeeper accepts it.
echo "==> Stapling notarization ticket"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
echo "==> Gatekeeper assessment:"
spctl -a -vvv -t install "$APP" || true

# 5. Produce the distributable zip and rewrite the Homebrew cask (in GitHub Actions) or print it (locally).
rm -f "$ZIP"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"

echo "==> Done. Notarized, stapled: $APP"
echo "    artifact: $(pwd)/$ZIP"
echo "    version:  $SHORT_VERSION"
echo "    sha256:   $SHA"

# The release's only cask step: a cask it cannot update fails the release here, before its tag. update_tap_cask's comment
# in common.sh gives each case.
update_tap_cask "$SHORT_VERSION" "$SHA"

cat <<NEXT

Publishing is release.yml's, on a push to main that brings a pull request to release: it tags the version its semver
labels give, creates the GitHub release with $ZIP and opens the tap's pull request, which carries its run's edit
to the cask. A local run only builds and prints the cask, and leaves the sibling tap checkout as it was.
NEXT
