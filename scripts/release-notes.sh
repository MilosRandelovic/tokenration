#!/bin/sh
# Prints CHANGELOG.md's section for a version: the notes of that version's GitHub release.
#
# POSIX sh, run by release.yml before anything is built or tagged. CHANGELOG.md is the one source of release notes, so a
# version with no section there, or an empty one, stops the release before it starts.
#
# Usage: release-notes.sh VERSION [CHANGELOG]
#   VERSION    the version whose section is printed: the lines under the line `## [VERSION]`, up to the next `## ` heading,
#              without the blank lines around them
#   CHANGELOG  the changelog to read; CHANGELOG.md at the repository root when omitted
#   --help     print this header
set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

if [ "${1:-}" = --help ]; then
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
  exit 0
fi

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "usage: release-notes.sh VERSION [CHANGELOG]" >&2
  exit 2
fi

version=$1
changelog=${2:-"$SCRIPT_DIR/../CHANGELOG.md"}

[ -f "$changelog" ] || {
  echo "error: no changelog at $changelog" >&2
  exit 1
}

notes=$(awk -v heading="## [$version]" '
  $0 == heading { inside = 1; next }
  inside && /^## / { exit }
  inside { lines[++count] = $0 }
  END {
    first = 1
    while (first <= count && lines[first] ~ /^[[:space:]]*$/) first++
    last = count
    while (last >= first && lines[last] ~ /^[[:space:]]*$/) last--
    for (line = first; line <= last; line++) print lines[line]
  }
' "$changelog")

if [ -z "$notes" ]; then
  echo "error: $changelog has no notes under '## [$version]'" >&2
  exit 1
fi
printf '%s\n' "$notes"
