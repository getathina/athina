#!/usr/bin/env bash
# Gate 1 before a commit (docs/ci.md "Gate 1: the code follows the rules"),
# which the opt-in hook `make hooks` installs runs: `make lint`, then a compile
# of the package and its tests, which CI's test check also starts with. The
# compile is skipped when everything staged is documentation by
# scripts/docs-only.sh's rules, and the compile's whole output is in
# build/logs/compile.log (scripts/quietly.sh). Ends in one summary line.
#
# Usage: scripts/pre-commit.sh
# Exit: 0 passed, 1 a check failed.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2

if ! scripts/lint.sh; then
	echo "pre-commit: failed at make lint; fix what it names (make format fixes the Swift style), then commit again" >&2
	exit 1
fi
staged="$(git -c core.quotePath=false diff --cached --name-only --no-renames)"
if [ -n "$staged" ] && [ "$(printf '%s\n' "$staged" | scripts/docs-only.sh -)" = true ]; then
	echo "pre-commit: passed, lint; only documentation is staged, so nothing was compiled"
	exit 0
fi
if ! scripts/quietly.sh compile swift build --build-tests; then
	echo "pre-commit: failed, the package or its tests did not compile; log build/logs/compile.log" >&2
	exit 1
fi
echo "pre-commit: passed, lint and a compile of the package and its tests"
