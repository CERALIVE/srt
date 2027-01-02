#!/bin/bash
set -e

echo "FILESYSTEM state before running abi-check at $PWD"
ls -l
sha256sum libsrt-base.dump
sha256sum libsrt-pr.dump

RES=0
abi-compliance-checker -l libsrt -old libsrt-base.dump -new libsrt-pr.dump || RES=$?
# Flatten the report for download-preview
# Keep find's exit status even if it prints a path before failing.
list=$(mktemp)
trap 'rm -f -- "$list"' EXIT
find compat_reports -type f -name '*.html' -print0 >"$list"
mapfile -d '' -t reports <"$list"
if (( ${#reports[@]} != 1 )); then
  echo "Expected one ABI report, found ${#reports[@]}" >&2
  exit 1
fi
cp -- "${reports[0]}" compat_reports/compat_report.html
exit "$RES"
