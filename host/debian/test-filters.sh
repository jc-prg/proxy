#!/bin/sh
#--------------------------------------------
# jc://proxy/ - check the fail2ban filters against a JSON security log
#--------------------------------------------
# usage: ./test-filters.sh                  check test/access.sample.json (expects 3 + 3 hits)
#        ./test-filters.sh <access.json>    check a real log (prints the hits only)
#
# Uses fail2ban-regex from the host, or - if fail2ban is not installed - from a throwaway
# container (FAIL2BAN_IMAGE, default crazymax/fail2ban:1.1.0).
#--------------------------------------------
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
LOG="${1:-$HERE/test/access.sample.json}"
LOG="$(cd "$(dirname "$LOG")" && pwd)/$(basename "$LOG")"
IMAGE="${FAIL2BAN_IMAGE:-crazymax/fail2ban:1.1.0}"

regex() {  # $1 = log file, $2 = filter file
  if command -v fail2ban-regex >/dev/null 2>&1; then
    fail2ban-regex -v "$1" "$2"
  else
    docker run --rm --entrypoint fail2ban-regex \
      -v "$(dirname "$1"):/log:ro" -v "$HERE/fail2ban/filter.d:/filter:ro" \
      "$IMAGE" -v "/log/$(basename "$1")" "/filter/$(basename "$2")"
  fi
}

rc=0
for f in nginx-sec-auth:3 nginx-sec-scan:3; do
  name="${f%%:*}"; expected="${f##*:}"
  out="$(regex "$LOG" "$HERE/fail2ban/filter.d/$name.conf")"
  hits="$(printf '%s\n' "$out" | awk '/^Lines:/{for(i=2;i<=NF;i++) if($i=="matched,") print $(i-1); exit}')"
  printf '\n== %s: %s matched\n' "$name" "$hits"
  # matched ip + parsed time (must be the UTC time of "ts", not shifted by an hour)
  printf '%s\n' "$out" | grep -E '^\| +[0-9a-f.:]+  [A-Z][a-z]{2} ' || true
  if [ $# -eq 0 ] && [ "$hits" != "$expected" ]; then
    echo "FAIL: expected $expected matches"; rc=1
  fi
done
[ $# -eq 0 ] && [ $rc -eq 0 ] && echo && echo "OK: all filters match the sample as expected"
exit $rc
