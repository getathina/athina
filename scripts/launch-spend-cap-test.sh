#!/usr/bin/env bash
# Checks the spend cap `scripts/launch.sh` names before a live launch spends:
# Owlside's own settings.json when it has one, otherwise Athina's, which is
# only read until the first live launch moves the folder, and the default
# when neither has a cap. The function is taken from launch.sh itself, so the
# test runs the code the script runs, without launching anything. macOS only,
# as plutil is. Exit 0 when every case passes.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2
scratch="$(mktemp -d "${TMPDIR:-/tmp}/spend-cap-test.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
eval "$(sed -n '/^spend_cap() {/,/^}/p' scripts/launch.sh)"

failures=0
# $1 is the case's name, $2 the expected text, and the rest are the
# settings files to write: `owlside` or `athina` followed by a cap.
check() {
	local name="$1" expected="$2" home="$scratch/$1"
	shift 2
	mkdir -p "$home/Library/Application Support"
	while [ "$#" -ge 2 ]; do
		mkdir -p "$home/Library/Application Support/$1"
		printf '{"mentor":{"hourlySpendCap":%s}}\n' "$2" >"$home/Library/Application Support/$1/settings.json"
		shift 2
	done
	local got
	got="$(HOME="$home" spend_cap)"
	if [ "$got" = "$expected" ]; then
		echo "spend-cap: $name: $got"
	else
		echo "spend-cap: $name: expected \"$expected\", got \"$got\"" >&2
		failures=$((failures + 1))
	fi
}

check owlside-only "\$0.30 an hour" owlside 0.3
check athina-only-until-the-move "\$0.40 an hour" athina 0.4
check owlside-wins-over-athina "\$0.30 an hour" owlside 0.3 athina 0.4
check neither-uses-the-default "\$1.00 an hour"

if [ "$failures" -gt 0 ]; then exit 1; fi
echo "spend-cap: all cases passed"
