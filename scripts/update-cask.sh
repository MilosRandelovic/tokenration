#!/bin/sh
# Rewrites the version and sha256 lines of TokenRation's Homebrew cask for a release.
#
# POSIX sh, run by release.sh: in CI to rewrite the cask, and with --dry-run in a local run. The cask holds exactly one line that
# starts `  version ` and one that starts `  sha256 `, each the key and one quoted value, and this script rewrites exactly those.
# The app's update check reads that version line from the tap's main branch, so a cask of any other shape stops the release here,
# rather than leaving a cask that still names the previous version while the release goes green.
#
# Usage: update-cask.sh [--dry-run] CASK VERSION SHA256
#   CASK       the cask file to rewrite, Casks/tokenration.rb in a checkout of homebrew-tokenration
#   VERSION    the release's version, numeric parts separated by dots, as the app reads it
#   SHA256     the release zip's SHA-256, 64 lowercase hex digits
#   --dry-run  print the cask as it would be written, and write nothing
#   --help     print this header
set -eu

print_header() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

dry_run=false
case "${1:-}" in
  --help)
    print_header
    exit 0
    ;;
  --dry-run)
    dry_run=true
    shift
    ;;
esac

if [ "$#" -ne 3 ]; then
  echo "usage: update-cask.sh [--dry-run] CASK VERSION SHA256" >&2
  exit 2
fi

cask=$1
version=$2
sha=$3

# Whether the whole of $1 matches the extended regular expression $2: grep -x alone matches line by line, so a value of
# several lines whose first one matches would pass it.
matches_whole() {
  case $1 in *"
"*) return 1 ;;
  esac
  printf '%s\n' "$1" | grep -Eqx "$2"
}

if ! matches_whole "$version" '[0-9]+(\.[0-9]+)*'; then
  echo "error: version '$version' is not numeric parts separated by dots" >&2
  exit 1
fi
if ! matches_whole "$sha" '[0-9a-f]{64}'; then
  echo "error: sha256 '$sha' is not 64 lowercase hex digits" >&2
  exit 1
fi

# Each line is held whole: one line that starts with the key, and that line nothing but the key and a quoted value.
require_one_line() {
  key=$1
  starting=$(grep -c "^  $key " "$cask" || true)
  whole=$(grep -c "^  $key \"[^\"]*\"\$" "$cask" || true)
  if [ "$starting" -ne 1 ] || [ "$whole" -ne 1 ]; then
    echo "error: $cask needs exactly one line '  $key \"...\"', and has $starting starting '  $key ', $whole of that shape" >&2
    exit 1
  fi
}

[ -f "$cask" ] || {
  echo "error: no cask at $cask" >&2
  exit 1
}
require_one_line version
require_one_line sha256

rewritten=$(awk -v version="$version" -v sha="$sha" '
  /^  version "[^"]*"$/ { print "  version \"" version "\""; next }
  /^  sha256 "[^"]*"$/ { print "  sha256 \"" sha "\""; next }
  { print }
' "$cask")

if [ "$dry_run" = true ]; then
  printf '%s\n' "$rewritten"
else
  printf '%s\n' "$rewritten" >"$cask"
  echo "==> Updated cask: $cask (version $version)"
fi
