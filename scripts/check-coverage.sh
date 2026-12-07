#!/usr/bin/env bash

# Compares the totals of an `llvm-cov export -summary-only` report with a minimum percentage for lines, functions and regions.
set -euo pipefail

if [ "$#" -ne 5 ]; then
  echo "usage: check-coverage.sh LABEL REPORT LINES FUNCTIONS REGIONS" >&2
  exit 2
fi

label="$1"
report="$2"
measurements=""
failures=""

check_metric() {
  local metric="$1" floor="$2" percent covered count shown
  percent="$(/usr/bin/plutil -extract "data.0.totals.$metric.percent" raw -o - "$report")"
  covered="$(/usr/bin/plutil -extract "data.0.totals.$metric.covered" raw -o - "$report")"
  count="$(/usr/bin/plutil -extract "data.0.totals.$metric.count" raw -o - "$report")"
  shown="$(/usr/bin/awk -v percent="$percent" 'BEGIN { printf "%.2f", percent }')"
  measurements="${measurements:+$measurements; }$metric $shown% ($covered/$count, minimum $floor%)"
  if /usr/bin/awk -v percent="$percent" -v floor="$floor" 'BEGIN { exit !(percent + 0 < floor + 0) }'; then
    failures="${failures}error: $label $metric coverage $shown% is below $floor%"$'\n'
  fi
}

check_metric lines "$3"
check_metric functions "$4"
check_metric regions "$5"

echo "$label: $measurements"
if [ -n "$failures" ]; then
  printf '%s' "$failures" >&2
  exit 1
fi
