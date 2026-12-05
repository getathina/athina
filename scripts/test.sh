#!/usr/bin/env bash
# `make test`, which CI's test check runs as it stands: swift test, the
# replayed loop and the fixture freshness check included, then the check that
# a build without the ControlAPI trait carries no control API (docs/e2e.md "The
# control API"), then the spend-cap check (scripts/launch-spend-cap-test.sh),
# which runs on the whole suite only and not on a filtered run. The debug Athina the tests' build already made is such a
# build, so it checks that one rather than compiling the package again; `swift
# build` only confirms it is current. Ends in one summary line; the whole
# output is in build/logs (scripts/quietly.sh).
#
# The tests on the quarantine list, Tests/quarantine.json, run on their own
# after the rest, and their failure is reported, not counted; nothing runs
# again (docs/testing.md "Quarantine"). A filter runs exactly the tests it
# matches, quarantined or not, and counts every one.
#
# Usage: scripts/test.sh [<filter>] [<targets>]
#   <filter>   runs only the tests matching it, as swift test --filter takes it
#   <targets>  runs only these test targets' tests, as scripts/relevant-tests.sh
#              names them for CI's test check on a pull request (docs/ci.md
#              "Gate 2: this change works"): `all`, the default; `none`, which
#              compiles the package and its tests and runs none; or test
#              target names separated by spaces. The quarantine list applies as
#              it does to all of them.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2
# Swift Testing ends each test binary's run with "Test run with <n> tests in
# <m> suites passed after ..." or "... failed after ... with <k> issues", and
# swift test runs several binaries, so the counts are summed.
runs() { grep -E 'Test run with [0-9]+ tests? ' "build/logs/$1.log" 2>/dev/null; }
tests() { runs "$1" | sed -E 's/.*Test run with ([0-9]+) tests?.*/\1/' | awk '{ n += $1 } END { print n + 0 }'; }
issues() { runs "$1" | grep ' failed after ' | sed -nE 's/.* with ([0-9]+) issues?.*/\1/p' | awk '{ n += $1 } END { print n + 0 }'; }

filter="${1:-}"
targets="${2:-}"
[ -n "$targets" ] || targets=all
# The selected targets' tests, as one pattern: each test's name starts with
# its target's, as AthinaCoreTests.ConsentTests does.
selection=""
case "$targets" in
all | none) ;;
*)
	read -ra names <<<"$targets"
	for name in "${names[@]}"; do
		[[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || {
			echo "test: \"$name\" is not a test target's name" >&2
			exit 2
		}
	done
	selection="^($(
		IFS='|'
		echo "${names[*]}"
	))\\."
	;;
esac

quarantined=""
if [ -n "$filter" ]; then
	scripts/quietly.sh test swift test --filter "$filter"
elif [ "$targets" = none ]; then
	scripts/quietly.sh test swift build --build-tests
else
	quarantined="$(scripts/quarantine.sh tests)" || exit 2
	scripts/quietly.sh test swift test ${selection:+--filter "$selection"} ${quarantined:+--skip "$quarantined"}
fi
status=$?
if [ "$status" -ne 0 ]; then
	if [ -n "$(runs test)" ]; then
		echo "test: failed, $(issues test) issues in $(tests test) tests; rerun one with make test FILTER=<name>, log build/logs/test.log" >&2
	else
		echo "test: failed before any test ran; log build/logs/test.log, and make doctor names a missing tool" >&2
	fi
	exit 1
fi
count="$(tests test)"
aside=""
if [ -n "$quarantined" ]; then
	if scripts/quietly.sh test-quarantined swift test --filter "$quarantined"; then
		aside=" (the $(tests test-quarantined) quarantined passed too)"
	else
		scripts/quarantine.sh report tests
		aside=" (the $(tests test-quarantined) quarantined failed, not counted: build/logs/test-quarantined.log)"
	fi
fi
if ! scripts/quietly.sh test-build swift build --product Athina; then
	echo "test: failed, swift build --product Athina did not build; log build/logs/test-build.log" >&2
	exit 1
fi
if [ "$targets" = all ] && ! scripts/launch-spend-cap-test.sh >/dev/null; then
	echo "test: failed, the spend cap scripts/launch.sh names is wrong; run scripts/launch-spend-cap-test.sh" >&2
	exit 1
fi
if ! scripts/check-no-control-api.sh "$(swift build --show-bin-path)/Athina" >/dev/null; then
	echo "test: failed, a build without the ControlAPI trait carries the control API" >&2
	exit 1
fi
case "$targets" in
all) ran="${count:-0} tests" ;;
none) ran="the package and its tests compiled, no test target affected" ;;
*) ran="${count:-0} tests of $targets" ;;
esac
echo "test: passed, ${ran}${aside} and no control API in a build without the trait; log build/logs/test.log"
