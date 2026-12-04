#!/usr/bin/env bash
# Puts a failure on main in front of whoever is on duty: opens one issue with
# the title given, or, while one with that exact title is open, comments the
# new failure on it, so GitHub notifies the issue's watchers without a pile of
# issues. CI's full suite on a push to main (gate 3) and the nightly replay
# check call it (docs/ci.md "Gate 3: everything on main works" and
# "Nightly"). The issue is closed by hand once a run passes, since runs can
# finish out of order. FailureIssueTests checks it with a stand-in for gh.
#
# Usage: scripts/failure-issue.sh <title> <comment> [<more for a new issue>]
#   <comment>  what failed, where: the body of a new issue, or the comment
#   <more>     added below <comment> when the issue is new: what to do about it
# Exit: 0 reported, 2 GitHub could not be asked.
set -uo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
	echo "usage: scripts/failure-issue.sh <title> <comment> [<more for a new issue>]" >&2
	exit 2
fi
title="$1"
comment="$2"
more="${3:-}"

open="$(gh issue list --state open --search "in:title \"$title\"" --json number,title)" || {
	echo "failure-issue: could not list the open issues" >&2
	exit 2
}
number="$(jq -r --arg title "$title" 'map(select(.title == $title)) | .[0].number // empty' <<<"$open")" || exit 2
if [ -n "$number" ]; then
	gh issue comment "$number" --body "$comment" >/dev/null || exit 2
	echo "failure-issue: commented on issue $number, \"$title\""
else
	body="$comment"
	[ -z "$more" ] || body+=$'\n\n'"$more"
	gh issue create --title "$title" --body "$body" >/dev/null || exit 2
	echo "failure-issue: opened the issue \"$title\""
fi
