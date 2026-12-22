#!/usr/bin/env bash
# Runs all the tests (test/run_all.dart) and measures the line coverage of lib/: writes coverage/lcov.info, prints the
# total, and fails when a test fails or the total is under the floor given (a whole percent; none: no floor).
#
#   dart pub global activate coverage    (once)
#   tool/coverage.sh 86
#
# What runs in another program (the tests that start `lynd` or a compiled app) isn't counted.
set -uo pipefail
cd "$(dirname "$0")/.."
floor="${1:-0}"
mkdir -p coverage
rm -f coverage/coverage.json coverage/lcov.info
log=coverage/test.log

dart run --pause-isolates-on-exit --disable-service-auth-codes --enable-vm-service=0 test/run_all.dart > "$log" 2>&1 &
tests=$!
uri=""
for _ in $(seq 1 300); do
  uri=$(grep -a -o -m1 'http://127.0.0.1:[0-9]*/' "$log" || true)
  [ -n "$uri" ] && break
  kill -0 "$tests" 2>/dev/null || break
  sleep 1
done
if [ -z "$uri" ]; then
  cat "$log"; echo "coverage: the Dart VM service didn't start"; exit 1
fi
dart pub global run coverage:collect_coverage --wait-paused --resume-isolates --uri="$uri" \
  --scope-output=lyn_dart -o coverage/coverage.json
wait "$tests"
status=$?
grep -a -v 'The Dart VM service is listening\|The Dart DevTools debugger' "$log"
if [ "$status" -ne 0 ]; then
  echo "coverage: the tests failed"; exit 1
fi
dart pub global run coverage:format_coverage --lcov --in=coverage/coverage.json --out=coverage/lcov.info \
  --report-on=lib --package=.
awk -F: -v floor="$floor" '
  /^LF:/ { lines += $2 } /^LH:/ { hit += $2 }
  END {
    pct = lines ? 100 * hit / lines : 100
    printf "Line coverage of lib/: %.2f%% (%d of %d lines); the floor is %d%%\n", pct, hit, lines, floor
    if (pct < floor) { print "coverage: under the floor"; exit 1 }
  }' coverage/lcov.info
