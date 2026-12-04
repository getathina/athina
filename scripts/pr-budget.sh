#!/usr/bin/env bash
# How long a pull request's required checks took against gate 2's budget of
# five minutes (docs/ci.md "Gate 2: this change works"), which CI's budget job
# reports on every pull request: a table of each required check's wait for a
# runner, its run and when it finished, then the time from the run's start to
# the last of them. Over the budget it prints a GitHub warning naming the
# largest part (a check's wait for a runner, or one of its steps), and still
# exits 0: the budget is reported, never enforced, so an over-budget pull
# request is visible without turning red. PRBudgetTests checks it on saved
# answers.
#
# Usage: scripts/pr-budget.sh [--summary <file>] <run.json> <jobs.json> [<check>...]
#   <run.json>   GitHub's answer for the run's attempt
#                (repos/<repo>/actions/runs/<id>/attempts/<n>)
#   <jobs.json>  its answer for that attempt's jobs (.../attempts/<n>/jobs)
#   <check>      the required checks this workflow runs; lint and test by default
#   --summary <file>  append the table to this file (the job summary) rather
#                     than print it
# Exit: 0 reported, 2 the answers could not be read.
set -uo pipefail

BUDGET_SECONDS=300

usage() {
	echo "usage: scripts/pr-budget.sh [--summary <file>] <run.json> <jobs.json> [<check>...]" >&2
	exit 2
}

summary=""
if [ "${1:-}" = --summary ]; then
	[ "$#" -ge 2 ] || usage
	summary="$2"
	shift 2
fi
[ "$#" -ge 2 ] || usage
run="$1"
jobs="$2"
shift 2
checks=("$@")
[ "${#checks[@]}" -gt 0 ] || checks=(lint test)

# shellcheck disable=SC2016 # jq's variables, not the shell's
REPORT='
  def seconds: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
  def mmss: (. / 60 | floor | tostring) + "m"
    + (. % 60 | tostring | if length < 2 then "0" + . else . end) + "s";
  $ARGS.positional as $checks
  | ($run[0].run_started_at | seconds) as $start
  | [$jobs[0].jobs[]
      | select(.name | IN($checks[]))
      | select(.conclusion != "skipped" and .started_at != null and .completed_at != null)
      | {name,
         waited: ((.started_at | seconds) - (.created_at | seconds)),
         ran: ((.completed_at | seconds) - (.started_at | seconds)),
         finished: ((.completed_at | seconds) - $start),
         steps: [.steps[]? | select(.started_at != null and .completed_at != null)
           | {name, took: ((.completed_at | seconds) - (.started_at | seconds))}]}]
  | sort_by(.finished) as $ran
  | ($ran | map(.finished) | max // 0) as $total
  | ([$ran[] | {part: "\(.name) waiting for a runner", took: .waited},
      (.name as $check | .steps[] | {part: "\($check): \(.name)", took})]
     | max_by(.took)) as $largest
  | "| Check | Waited for a runner | Ran | Finished after |",
    "| --- | --- | --- | --- |",
    ($ran[] | "| `\(.name)` | \(.waited | mmss) | \(.ran | mmss) | \(.finished | mmss) |"),
    "",
    if ($ran | length) == 0 then "No required check ran."
    elif $total <= $budget then
      "The required checks finished \($total | mmss) after the run started, within the \($budget / 60)-minute budget."
    else
      "The required checks finished \($total | mmss) after the run started, \($total - $budget | mmss) over the \($budget / 60)-minute budget. The largest part was \($largest.part) (\($largest.took | mmss)).",
      "::warning title=Over the \($budget / 60)-minute budget::The required checks finished \($total | mmss) after the run started; the largest part was \($largest.part) (\($largest.took | mmss)). See docs/ci.md \"Gate 2: this change works\"."
    end'

report="$(jq -rn --slurpfile run "$run" --slurpfile jobs "$jobs" --argjson budget "$BUDGET_SECONDS" \
	--args "$REPORT" "${checks[@]}" 2>/dev/null)" || {
	echo "pr-budget: could not read the run's jobs from $run and $jobs" >&2
	exit 2
}

warning="$(grep '^::warning ' <<<"$report" || true)"
table="$(grep -v '^::warning ' <<<"$report")"
if [ -n "$summary" ]; then
	printf '%s\n' "$table" >>"$summary"
else
	printf '%s\n' "$table"
fi
if [ -n "$warning" ]; then
	printf '%s\n' "$warning"
fi
