#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
script=$here/packages/fiordland-base/files/countme
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: wanted [$2], got [$3]"
    fails=1
  fi
}

mkdir -p "$T/bin"
cat >"$T/bin/curl" <<'EOF'
#!/bin/sh
[ -n "$CURL_FAIL" ] && exit 7
echo "$*" >>"$CURL_LOG"
EOF
chmod +x "$T/bin/curl"

NOW=1796601600
DAY=86400

reset() {
  rm -rf "$T/state" "$T/conf" "$T/cred" "$T/live" "$T/curl.log"
  touch "$T/machine-id" "$T/curl.log"
}

cm() {
  PATH="$T/bin:$PATH" CURL_LOG="$T/curl.log" CURL_FAIL="${CURL_FAIL:-}" \
    COUNTME_URL=https://example.test/countme COUNTME_CONF="$T/conf" COUNTME_STATE="$T/state/state" \
    COUNTME_CRED="$T/cred" COUNTME_LIVE="$T/live" COUNTME_MACHINE_ID="$T/missing-id" \
    COUNTME_NOW="$NOW" bash "$script" "$@"
}

sends() { grep -c . "$T/curl.log" || true; }
last_age() { tail -1 "$T/curl.log" | grep -o 'age=[0-9]*' || true; }

reset
cm run
check "first run sends one count" 1 "$(sends)"
check "a new install is in the first week bucket" age=1 "$(last_age)"
check "the request sends no ID or headers" "-fsS --max-time 20 --retry 2 --retry-delay 10 -o /dev/null -A fiordland-countme/1 -H Accept: https://example.test/countme?age=1" "$(cat "$T/curl.log")"
NOW=$((NOW + 2 * DAY)) cm run
check "a second run in the same week sends nothing" 1 "$(sends)"
NOW=$((NOW + 8 * DAY)) cm run
check "the next week sends again" 2 "$(sends)"
check "after a week the install is in bucket 2" age=2 "$(last_age)"
NOW=$((NOW + 40 * DAY)) cm run
check "after a month bucket 3" age=3 "$(last_age)"
NOW=$((NOW + 200 * DAY)) cm run
check "after six months bucket 4" age=4 "$(last_age)"
check "the state keeps only the first-seen time and last week" "first=$NOW" "$(head -1 "$T/state/state")"
check "the state has two lines" 2 "$(wc -l <"$T/state/state")"

reset
touch -d "@$((NOW - 400 * DAY))" "$T/machine-id"
born=$(stat -c %W "$T/machine-id")
if [ "$born" -gt 0 ] && [ "$born" -lt "$NOW" ]; then
  PATH="$T/bin:$PATH" CURL_LOG="$T/curl.log" COUNTME_URL=https://example.test/countme COUNTME_CONF="$T/conf" \
    COUNTME_STATE="$T/state/state" COUNTME_CRED="$T/cred" COUNTME_LIVE="$T/live" COUNTME_MACHINE_ID="$T/machine-id" \
    COUNTME_NOW=$((born + 400 * DAY)) bash "$script" run
  check "an older machine-id dates the install" age=4 "$(last_age)"
else
  echo "skip machine-id birth time (not supported by this filesystem)"
fi

reset
echo off >"$T/conf"
cm run
check "turned off in the config file sends nothing" 0 "$(sends)"
check "status says it is off" "counting   off (turned off in $T/conf)" "$(cm status | head -1)"
echo OFF >"$T/conf"
cm run
check "the config value is case insensitive" 0 "$(sends)"
echo on >"$T/conf"
cm run
check "turned back on sends again" 1 "$(sends)"

reset
echo off >"$T/cred"
cm run
check "a VM started with the countme=off credential sends nothing" 0 "$(sends)"
check "status names the VM credential" "counting   off (turned off for this virtual machine)" "$(cm status | head -1)"

reset
touch "$T/live"
cm run
check "the live ISO sends nothing" 0 "$(sends)"

reset
if CURL_FAIL=1 cm run 2>/dev/null; then failed=no; else failed=yes; fi
check "a failed send reports failure" yes "$failed"
check "a failed send does not mark the week as sent" "" "$(sed -n 's/^sent=//p' "$T/state/state" 2>/dev/null || true)"
cm run
check "the next try after a failure sends" 1 "$(sends)"

reset
check "status shows the exact request" "next send  https://example.test/countme?age=1" "$(cm status | sed -n 3p)"
if cm bogus 2>/dev/null; then bad=0; else bad=$?; fi
check "an unknown command is a usage error" 2 "$bad"

exit $fails
