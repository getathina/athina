#!/usr/bin/env bash
# The record of which commits on main passed the full suite (gate 3, docs/ci.md
# "Gate 3: everything on main works"): a ref, refs/full-suite-passed/<sha>,
# pointing at the commit. CI's record job adds it once the full suite passed a
# push to main, and a release of a version refuses a commit without one
# (scripts/release.sh, .github/workflows/release.yml).
#
# It is a ref because GitHub deletes check runs, workflow runs and commit
# statuses once the repository's retention period has passed, and the record
# has to outlast them. Each commit has a ref of its own, so two runs finishing
# at once never race, and the namespace is outside refs/heads and refs/tags,
# so no clone fetches it and no branch or tag list shows it.
# FullSuiteRecordTests checks it against a scratch repository.
#
# Usage: scripts/full-suite-record.sh [--remote <remote>] <command> <sha>
#   add <sha>     record that the full suite passed <sha>, a commit this clone has
#   check <sha>   succeed only when <sha> has its record
#   wait <sha>    wait for the full suite on main to finish <sha>, for CI's release
#                 workflow: succeed once the record is there, and fail when the
#                 suite's run on main failed, when none had started after 10
#                 minutes, or after 120 minutes (needs gh)
#   --remote <remote>  the repository that holds the record; origin by default
# Exit: 0 yes, 1 no, 2 misuse or the repository could not be read.
set -uo pipefail

usage() {
	echo "usage: scripts/full-suite-record.sh [--remote <remote>] add|check|wait <sha>" >&2
	exit 2
}

remote=origin
if [ "${1:-}" = --remote ]; then
	[ "$#" -ge 2 ] || usage
	remote="$2"
	shift 2
fi
[ "$#" -eq 2 ] || usage
command="$1"
sha="$2"
[[ "$sha" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || {
	echo "full-suite-record: \"$sha\" is not a full commit id" >&2
	exit 2
}
REF="refs/full-suite-passed/$sha"

# 0 when the record is there, 1 when it is not, 2 when the remote cannot be read.
check() {
	local listed status
	listed="$(git ls-remote --exit-code "$remote" "$REF")"
	status=$?
	case "$status" in
	0) [ "${listed%%[[:space:]]*}" = "$sha" ] ;;
	2) return 1 ;;
	*)
		echo "full-suite-record: could not read $remote" >&2
		return 2
		;;
	esac
}

# The full suite's runs on pushes to main for the commit, one line each:
# their status, then their conclusion.
runs() {
	gh run list --workflow ci.yml --branch main --event push --commit "$sha" --limit 20 \
		--json status,conclusion --jq '.[] | "\(.status) \(.conclusion)"'
}

case "$command" in
add)
	git push --quiet "$remote" "$sha:$REF" || {
		echo "full-suite-record: could not record $sha on $remote" >&2
		exit 2
	}
	echo "full-suite-record: recorded that the full suite passed $sha ($REF)"
	;;
check)
	check
	status=$?
	if [ "$status" -eq 1 ]; then
		echo "full-suite-record: main's full suite has not passed $sha (no $REF on $remote)" >&2
	fi
	exit "$status"
	;;
wait)
	poll="${FULL_SUITE_POLL_SECONDS:-60}"
	start_limit=$((${FULL_SUITE_START_MINUTES:-10} * 60))
	limit=$((${FULL_SUITE_WAIT_MINUTES:-120} * 60))
	began="$(date +%s)"
	while :; do
		check
		case $? in
		0)
			echo "full-suite-record: main's full suite passed $sha"
			exit 0
			;;
		2) exit 2 ;;
		esac
		answer="$(runs)" || {
			echo "full-suite-record: could not list the runs of $sha" >&2
			exit 2
		}
		waited=$(($(date +%s) - began))
		if [ -n "$answer" ]; then
			# Still going, or passed with its record on the way: wait. Every run
			# finished and none passed: the suite failed this commit.
			if ! grep -qv '^completed ' <<<"$answer" && ! grep -qx 'completed success' <<<"$answer"; then
				echo "full-suite-record: main's full suite failed $sha, so it is not released; fix forward (docs/ci.md \"Gate 3: everything on main works\")" >&2
				exit 1
			fi
		elif [ "$waited" -ge "$start_limit" ]; then
			echo "full-suite-record: main's full suite never ran $sha; only a commit pushed to main has one" >&2
			exit 1
		fi
		if [ "$waited" -ge "$limit" ]; then
			echo "full-suite-record: main's full suite had not passed $sha after $((limit / 60)) minutes" >&2
			exit 1
		fi
		sleep "$poll"
	done
	;;
*) usage ;;
esac
