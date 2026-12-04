#!/usr/bin/env bash
# Prints the unit test targets a change can affect, which CI's test check runs
# on a pull request (gate 2, docs/ci.md "Gate 2: this change works"): `all`,
# `none`, or the targets' names on one line, sorted.
#
# A changed file belongs to the package target whose directory holds it
# (Sources/<name>, Tests/<name>, or the manifest's own path for it, the
# longest that matches), and a change to a target can change every target
# that depends on it, directly or through others. So the answer is every test
# target reachable from the changed targets over the reversed dependency
# edges of `swift package dump-package`, found breadth first. That graph has
# every edge a build has: `make lint`'s import check fails any import a target
# does not list among its dependencies (scripts/check-imports.swift), and a
# dependency with a condition counts as an edge whatever its condition.
#
# Documentation, by scripts/docs-only.sh's rules, selects nothing. Any other
# file outside a target, such as a script, a workflow, Resources, Package.swift,
# .xcode-version, the quarantine list or an approved image, selects `all`:
# tests read such files as they run, and no list of which ones would stay
# true. A change with no files, or one that cannot be read, selects `all`
# too, so when in doubt everything runs. `none` means no test target can be
# affected; the package and its tests are still compiled. RelevantTestsTests
# checks these rules.
#
# Usage: scripts/relevant-tests.sh [--manifest <file>] <base> <head>
#        scripts/relevant-tests.sh [--manifest <file>] -   the paths on standard input
#   --manifest <file>  the package as this saved `swift package dump-package`
#                      answer, rather than asking SwiftPM
# Exit: 0 with the answer printed, 2 the change or the package could not be read.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2

usage() {
	echo "usage: scripts/relevant-tests.sh [--manifest <file>] <base> <head> | -" >&2
	exit 2
}

manifest=""
if [ "${1:-}" = --manifest ]; then
	[ "$#" -ge 2 ] || usage
	manifest="$2"
	shift 2
fi
if [ "$#" -eq 1 ] && [ "$1" = - ]; then
	paths="$(cat)"
elif [ "$#" -eq 2 ]; then
	# Both sides of a rename, so a file moved out of a target changes it.
	paths="$(git -c core.quotePath=false diff --name-only --no-renames "$1" "$2")" || {
		echo "relevant-tests: could not read the change from $1 to $2" >&2
		exit 2
	}
else
	usage
fi

if [ -z "$paths" ]; then
	echo all
	exit 0
fi

# The paths documentation leaves, one a line.
code=""
while IFS= read -r path; do
	if [ "$(printf '%s\n' "$path" | scripts/docs-only.sh -)" != true ]; then
		code+="$path"$'\n'
	fi
done <<<"$paths"
if [ -z "$code" ]; then
	echo none
	exit 0
fi

if [ -n "$manifest" ]; then
	package="$(cat "$manifest")" || exit 2
else
	package="$(swift package dump-package 2>/dev/null)" || {
		echo "relevant-tests: swift package dump-package failed" >&2
		exit 2
	}
fi

# shellcheck disable=SC2016 # jq's variables, not the shell's
SELECT='
  [.targets[] | {
    name,
    test: (.type == "test"),
    dir: ((.path // ((if .type == "test" then "Tests/" else "Sources/" end) + .name)) | rtrimstr("/")),
    dependencies: [.dependencies[] | (.byName // .target // empty)[0]]
  }] as $targets
  | ($targets | map(.name)) as $names
  # Each changed path to the target whose directory holds it, null for none.
  | def owner($path):
      [$targets[] | select(.dir as $dir | $path | startswith($dir + "/"))]
      | max_by(.dir | length) | .name;
  # Each target to the targets of this package that depend on it.
  (reduce $targets[] as $target ({};
      reduce ($target.dependencies[] | select(IN($names[]))) as $dependency
        (.; .[$dependency] += [$target.name]))) as $dependents
  # Breadth first from the changed targets: each target joins the frontier
  # once, and each of its edges is followed once.
  | def reach($seen; $frontier):
      if ($frontier | length) == 0 then $seen
      else ([$frontier[] | $dependents[.][]?] | unique - $seen) as $next
        | reach($seen + $next; $next)
      end;
  [$paths[] | owner(.)] as $owners
  | if any($owners[]; . == null) then "all"
    else ($owners | unique) as $changed
      | reach($changed; $changed) as $affected
      | [$targets[] | select(.test and (.name | IN($affected[]))) | .name] | sort
      | if length == 0 then "none" else join(" ") end
    end'

answer="$(jq -rn --argjson package "$package" --arg code "$code" \
	"\$package | (\$code | split(\"\n\") | map(select(. != \"\"))) as \$paths | $SELECT" 2>/dev/null)" || {
	echo "relevant-tests: could not read the package's targets" >&2
	exit 2
}
echo "$answer"
