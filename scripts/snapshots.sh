#!/usr/bin/env bash
# UI snapshot gates: render every snapshot the way CI does, compare the
# renders with the approved set, and approve a drift from the renders CI made
# (docs/ci.md "UI snapshot baselines" and "UI snapshot smoke test").
#
# Usage: scripts/snapshots.sh <command>
#   gate [<k>/<n>]  what CI runs: render twice, fail unless the two renders
#                   are the same picture, then fail on any drift from the
#                   baselines; with k/n, only the snapshots CI shard k of n
#                   renders and compares (SnapshotShard, in Sources/SnapshotDiff)
#   smoke [<k>/<n>] what CI's snapshots-smoke runs: draw every snapshot in
#                   the test process with swift-snapshot-testing and fail on any
#                   drift from its reference image; with k/n, only the snapshots
#                   shard k of n draws, by the SnapshotShard table the full gate
#                   splits by (CI runs it whole, on one runner)
#   smoke-local [<base>]
#                   what local validation runs: draw the smoke set on this Mac
#                   at HEAD and at <base> (by default HEAD's merge-base with
#                   origin/main) and report every screen that changed, was
#                   added or was removed; fails only when a snapshot could not
#                   be drawn
#   checkpoints [<athina-e2e option> ...]
#                   what CI's test-e2e job runs: every API-tier scenario of the
#                   end-to-end harness, twice, failing unless both runs pass and
#                   their checkpoints are the same pictures, then on any drift of
#                   a checkpoint from its baseline in Tests/Checkpoints; the
#                   options go to `athina-e2e run`, as CI's --launch open does
#   approve         what `make snapshots-approve` runs: every approval below, each
#                   from HEAD's newest completed, non-cancelled full-suite CI
#                   run, a push to main or a run by hand on a branch (docs/ci.md
#                   "Gate 3: everything on main works"); all three are fetched and checked before any
#                   approved image changes, and when one has no run to take,
#                   nothing changes and it fails naming each one missing.
#                   Every fetched image is first recompressed losslessly with
#                   oxipng, so an approved image is smaller than CI's render
#                   but is the same 8-bit RGBA pixels, which is all every gate
#                   compares.
#                   Every approval lists the images it would add, change or
#                   delete before it writes any, and on a terminal asks first
#   baselines-approve [<run>]
#                   make the baselines match the renders of CI run <run>, every
#                   snapshots shard's together, by default HEAD's newest
#   smoke-approve [<run>]
#                   make the smoke test's references match the set CI run <run>
#                   published for every snapshot, by default HEAD's newest
#   checkpoints-approve [<run>]
#                   make Tests/Checkpoints match the checkpoints CI run <run>
#                   took, by default HEAD's newest
#
# Output lands in build/snapshots: render-first/ and render-again/ hold the two
# renders; render/ holds the first once both finished and agree, with
# source-tree naming the git tree they were made from, and is what CI uploads
# for baselines-approve, with shard naming the shard it holds when there is one;
# report/index.html shows each drifted snapshot before, after, and
# where it changed, and determinism/ the same for two renders that did not match.
#
# The checkpoints' output lands in build/checkpoints, laid out as the
# snapshots' is: render-first/ and render-again/, render/ (with source-tree)
# once both runs passed and agree, report/ and determinism/, and runs/ holding
# each run's evidence.
#
# The smoke test's output lands in build/snapshots-smoke: references/ holds the
# set approving takes, every matching snapshot's reference and every other
# one's new render, with source-tree and shard as above, once every snapshot
# the run draws has rendered;
# drift/ holds the reference, the render and the difference of each snapshot
# that drifted; summary.md names them.
#
# smoke-local writes the same to build/snapshots-smoke-local/pass-<n>, one
# folder a pass, with the base commit's render as each reference, and
# summary.md; it keeps the base renders in
# ~/Library/Caches/athina-snapshots-smoke/<commit>, so every later run off the
# same base draws only HEAD.
#
# Each command ends in one summary line; swift's own output goes to
# build/logs (scripts/quietly.sh).
#
# ATHINA_APP names the app to render with (build/Owlside.app by default).
# Exit: 0 match, 1 drift or renders that differ, 2 bad usage or a step that
# could not run.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASELINES="$ROOT/Tests/Snapshots"
OUT="$ROOT/build/snapshots"
SMOKE_REFERENCES="$ROOT/Tests/UISnapshotsSmokeTests/__Snapshots__/UISnapshotsSmokeTests"
SMOKE_OUT="$ROOT/build/snapshots-smoke"
CHECKPOINT_BASELINES="$ROOT/Tests/Checkpoints"
CHECKPOINTS_OUT="$ROOT/build/checkpoints"
APP="${ATHINA_APP:-$ROOT/build/Owlside.app}"

SMOKE_LOCAL_OUT="$ROOT/build/snapshots-smoke-local"
SMOKE_CACHE="$HOME/Library/Caches/athina-snapshots-smoke"
# The longest a smoke test run may take, its build included, before it counts
# as hung.
SMOKE_TIME_LIMIT=1800

die() { echo "snapshots: $*" >&2; exit 2; }

# Runs the smoke test in the package at <root>: in UTC, as `--snapshot` renders,
# comparing with the images in <against> when that is set and writing to <out>
# when that is, with its output in build/logs/<log>.log. Stopped, the whole
# process group, after SMOKE_TIME_LIMIT.
smoke_test() {
  local root="$1" shard="$2" against="$3" out="$4" log="$5" waited=0 pid
  set -m
  (cd "$root" && TZ=UTC SNAPSHOT_ARTIFACTS="${out:-$root/build/snapshots-smoke}/artifacts" \
    UI_SNAPSHOTS_SMOKE_SHARD="$shard" UI_SNAPSHOTS_SMOKE_AGAINST="$against" \
    UI_SNAPSHOTS_SMOKE_OUTPUT="$out" \
    "$ROOT/scripts/quietly.sh" "$log" swift test --traits UISnapshotsSmoke --filter UISnapshotsSmokeTests) &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$SMOKE_TIME_LIMIT" ]; then
      echo "snapshots: the smoke test in $root ran past ${SMOKE_TIME_LIMIT}s; stopping it" >&2
      kill -TERM -- "-$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$pid"
}

diff_tool() {
  (cd "$ROOT" && scripts/quietly.sh snapshot-diff swift build -c release --product snapshot-diff >&2) || die "could not build snapshot-diff"
  "$ROOT/.build/release/snapshot-diff" "$@"
}

# Renders in UTC and US English, with scroll bars always shown as on the
# runner, whatever this Mac is set to: every clock time, date and number a
# view formats then reads the same on every machine. The -Apple* arguments
# reach the app's own preferences for this launch only and change no setting.
render() {
  local dir="$1"
  [ -x "$APP/Contents/MacOS/Owlside" ] || die "no app at $APP; run make build first"
  rm -rf "$dir"
  TZ=UTC "$APP/Contents/MacOS/Owlside" --snapshot "$dir" ${render_shard[@]+"${render_shard[@]}"} \
    -AppleLocale en_US -AppleLanguages '(en-US)' -AppleICUForce24HourTime NO -AppleShowScrollBars Always \
    || die "could not render every snapshot into $dir"
}

# Approving takes the images CI made of HEAD, in two steps: fetch_<kind> finds
# the run, downloads what it published and checks that it is HEAD's own,
# changing nothing in the checkout, and apply_<kind> writes it into the approved
# set. `approve` fetches every kind before it applies any. Each fetch step says
# every failure through die, never through set -e, since `approve` runs it in a
# subshell on the left of ||, where set -e does not apply.

need_gh() {
  command -v gh >/dev/null || die "approving needs the GitHub CLI (gh) to fetch the images CI made; make doctor says how to get it"
}

need_oxipng() {
  command -v oxipng >/dev/null || die "approving needs oxipng to losslessly shrink the images it writes (brew install oxipng); make doctor says what else is missing"
}

# Losslessly recompresses every PNG under <dir> in place. oxipng changes only
# how the pixels are compressed, never what they are, and gives the same bytes
# for the same pixels, so an image that did not change comes back byte for
# byte. --nx keeps each image the 8-bit RGBA a render is: the smoke test's
# swift-snapshot-testing draws a reference in the reference's own colour space
# and cannot load one reduced to a palette or to grey.
compress() {
  local dir="$1"
  find "$dir" -name '*.png' -print0 | xargs -0 oxipng --quiet --opt 4 --nx \
    || die "could not recompress the images in $dir with oxipng"
}

# Prints HEAD's newest completed full-suite CI run, a push to main or a run by
# hand (a pull request's run renders no image), that was neither cancelled nor
# skipped, or dies naming <what> it was wanted for and how to get one.
newest_run() {
  local what="$1" workflow=ci.yml head run going
  head="$(git -C "$ROOT" rev-parse HEAD)" || die "no HEAD commit"
  run="$(gh run list --workflow "$workflow" --commit "$head" --status completed --limit 20 --json databaseId,conclusion,event \
    --jq 'map(select(.event != "pull_request" and .conclusion != "skipped" and .conclusion != "cancelled")) | .[0].databaseId // empty')" \
    || die "could not list the $workflow runs of HEAD ($head)"
  if [ -z "$run" ]; then
    going="$(gh run list --workflow "$workflow" --commit "$head" --limit 20 --json databaseId,status,event \
      --jq 'map(select(.event != "pull_request" and .status != "completed")) | .[0].databaseId // empty' 2>/dev/null)" || going=""
    [ -z "$going" ] || die "the $workflow run of HEAD ($head) to take $what from, run $going, has not finished; wait for it"
    die "no finished full-suite $workflow run of HEAD ($head) to take $what from; push the branch and run the full suite on it (gh workflow run ci.yml --ref <branch>), or take them from main's run of the same commit"
  fi
  echo "$run"
}

head_tree() {
  git -C "$ROOT" rev-parse 'HEAD^{tree}' || die "no HEAD tree"
}

# Lists what applying would add, change or delete in the approved set, and on a
# terminal asks before anything is written; elsewhere, as for an agent, the
# list stands as the record and approving goes on. Each preview_<kind> prints
# the list for one kind and the number of images it would touch.
confirm() {
  local touched="$1"
  if [ "$touched" -eq 0 ]; then return 0; fi
  if [ -t 0 ]; then
    printf 'snapshots: write these %s image(s)? [y/N] ' "$touched"
    read -r answer
    case "$answer" in
      y | Y | yes) ;;
      *) echo "snapshots: approved nothing"; exit 1 ;;
    esac
  fi
}

# snapshot-diff's comparison of the approved set <baselines> with the fetched
# <render>, one line a snapshot that would change, into the report <report>.
preview_diff() {
  local what="$1" baselines="$2" render="$3" report="$4" said
  said="$(diff_tool compare "$baselines" "$render" --report "$report" | grep -v '^::')" || true
  echo "$what (${baselines#"$ROOT"/}):" >&2
  printf '%s\n' "$said" | sed 's/^/  /' >&2
  # Its last line says "all <m> snapshots match ..." or "<n> of <m> snapshots ...".
  printf '%s\n' "$said" | tail -n 1 | sed -nE 's/^all .*/0/p; s/^([0-9]+) of [0-9]+ snapshots .*/\1/p' | grep . || echo 0
}

preview_baselines() {
  preview_diff "the snapshots baselines" "$BASELINES" "$OUT/approved-run" "$OUT/approve-report"
}

preview_checkpoints() {
  preview_diff "the test-e2e checkpoints" "$CHECKPOINT_BASELINES" "$CHECKPOINTS_OUT/approved-run" "$CHECKPOINTS_OUT/approve-report"
}

# The smoke set replaces its folder whole, so what changes is any file that
# is not byte for byte the same.
preview_smoke() {
  local file name count=0
  echo "the smoke references (${SMOKE_REFERENCES#"$ROOT"/}):" >&2
  for file in "$SMOKE_OUT"/approved-run/*.png; do
    name="$(basename "$file")"
    if [ ! -f "$SMOKE_REFERENCES/$name" ]; then
      echo "  add $name" >&2; count=$((count + 1))
    elif ! cmp -s "$file" "$SMOKE_REFERENCES/$name"; then
      echo "  change $name" >&2; count=$((count + 1))
    fi
  done
  for file in "$SMOKE_REFERENCES"/*.png; do
    [ -f "$file" ] || continue
    name="$(basename "$file")"
    [ -f "$SMOKE_OUT/approved-run/$name" ] || { echo "  delete $name" >&2; count=$((count + 1)); }
  done
  [ "$count" -gt 0 ] || echo "  every reference already matches" >&2
  echo "$count"
}

# The snapshots baselines, from CI run <run> or HEAD's newest full suite.
fetch_baselines() {
  local run="${1:-}" tree first count k dir run_tree extra
  need_gh
  need_oxipng
  if [ -z "$run" ]; then
    run="$(newest_run "the snapshots baselines")" || exit 2
  fi
  tree="$(head_tree)" || exit 2
  # Each shard uploads the renders of its own snapshots as
  # snapshots-shard-<k>; approving takes them all together, and only
  # when every shard's are there, since a missing shard's snapshots would
  # read as removed and have their baselines deleted.
  rm -rf "$OUT/approved-run" "$OUT/approved-shards"
  gh run download "$run" --pattern 'snapshots-shard-*' --dir "$OUT/approved-shards" \
    || die "could not download the renders of CI run $run"
  first="$(cat "$OUT/approved-shards/snapshots-shard-1/shard" 2>/dev/null)" \
    || die "CI run $run has no renders from shard 1 to approve; a shard publishes them only when both its renders finished and agree"
  count="${first#*/}"
  mkdir -p "$OUT/approved-run" || die "could not make $OUT/approved-run"
  for k in $(seq 1 "$count"); do
    dir="$OUT/approved-shards/snapshots-shard-$k"
    [ "$(cat "$dir/shard" 2>/dev/null)" = "$k/$count" ] \
      || die "CI run $run has no renders from shard $k of $count to approve; a shard publishes them only when both its renders finished and agree"
    run_tree="$(cat "$dir/source-tree" 2>/dev/null)" \
      || die "shard $k of CI run $run does not name the source tree it rendered, so its renders cannot be matched to HEAD"
    [ "$run_tree" = "$tree" ] \
      || die "CI run $run rendered source tree $run_tree, not HEAD's ($tree), and approving it would bake another tree's UI into these baselines; run the full suite on HEAD (gh workflow run ci.yml --ref <branch>) and approve that run"
    cp "$dir"/*.png "$OUT/approved-run/" || die "could not copy the renders of shard $k of CI run $run"
  done
  extra="$(find "$OUT/approved-shards" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  [ "$extra" -eq "$count" ] || die "CI run $run has renders from $extra shards, not $count"
  compress "$OUT/approved-run"
}

apply_baselines() {
  diff_tool approve "$BASELINES" "$OUT/approved-run" >/dev/null
}

# The snapshots-smoke references, from CI run <run> or HEAD's newest full suite.
fetch_smoke() {
  local run="${1:-}" tree run_tree
  need_gh
  need_oxipng
  if [ -z "$run" ]; then
    run="$(newest_run "the snapshots-smoke references")" || exit 2
  fi
  tree="$(head_tree)" || exit 2
  # CI's one smoke runner uploads the set for every snapshot as
  # snapshots-smoke-set, only once every snapshot has rendered. A set
  # naming a shard holds only that shard's snapshots, and approving it would
  # delete every other reference as removed, so it is refused.
  rm -rf "$SMOKE_OUT/approved-run" "$SMOKE_OUT/approved-set"
  gh run download "$run" --name snapshots-smoke-set --dir "$SMOKE_OUT/approved-set" \
    || die "CI run $run has no snapshots-smoke-set to approve; the smoke job publishes one only once every snapshot has rendered"
  [ ! -f "$SMOKE_OUT/approved-set/shard" ] \
    || die "CI run $run published the set of shard $(cat "$SMOKE_OUT/approved-set/shard") only, not every snapshot's"
  run_tree="$(cat "$SMOKE_OUT/approved-set/source-tree" 2>/dev/null)" \
    || die "CI run $run does not name the source tree it rendered, so its renders cannot be matched to HEAD"
  [ "$run_tree" = "$tree" ] \
    || die "CI run $run rendered source tree $run_tree, not HEAD's ($tree), and approving it would bake another tree's UI into the references; run the full suite on HEAD (gh workflow run ci.yml --ref <branch>) and approve that run"
  mkdir -p "$SMOKE_OUT/approved-run" || die "could not make $SMOKE_OUT/approved-run"
  cp "$SMOKE_OUT"/approved-set/*.png "$SMOKE_OUT/approved-run/" || die "CI run $run published a smoke set with no images"
  compress "$SMOKE_OUT/approved-run"
}

apply_smoke() {
  # The set is every reference the test compares, so it replaces the folder
  # whole: a matching snapshot's file comes back byte for byte and shows no
  # change, and a removed snapshot's reference goes.
  mkdir -p "$SMOKE_REFERENCES"
  find "$SMOKE_REFERENCES" -name '*.png' -delete
  cp "$SMOKE_OUT"/approved-run/*.png "$SMOKE_REFERENCES/"
}

# The test-e2e checkpoints, from CI run <run> or HEAD's newest full suite.
fetch_checkpoints() {
  local run="${1:-}" tree run_tree
  need_gh
  need_oxipng
  if [ -z "$run" ]; then
    run="$(newest_run "the test-e2e checkpoints")" || exit 2
  fi
  tree="$(head_tree)" || exit 2
  rm -rf "$CHECKPOINTS_OUT/approved-run"
  # The job publishes its checkpoints only once both runs passed and agree.
  gh run download "$run" --name checkpoints --dir "$CHECKPOINTS_OUT/approved-run" \
    || die "CI run $run has no checkpoints to approve; its test-e2e job publishes them only once both runs of the API tier passed and took the same pictures"
  run_tree="$(cat "$CHECKPOINTS_OUT/approved-run/source-tree" 2>/dev/null)" \
    || die "CI run $run does not name the source tree its checkpoints were taken from, so they cannot be matched to HEAD"
  [ "$run_tree" = "$tree" ] \
    || die "CI run $run took its checkpoints of source tree $run_tree, not HEAD's ($tree), and approving them would bake another tree's UI into the baselines; run the full suite on HEAD (gh workflow run ci.yml --ref <branch>) and approve that run"
  compress "$CHECKPOINTS_OUT/approved-run"
}

apply_checkpoints() {
  diff_tool approve "$CHECKPOINT_BASELINES" "$CHECKPOINTS_OUT/approved-run" >/dev/null
}

# The line every approval ends in.
approved() {
  local touched="$1" where="$2"
  if [ "$touched" -eq 0 ]; then
    echo "approve: nothing to write, every approved image already matches CI's"
  else
    echo "approve: wrote $touched image(s); review them (git status $where), then commit them with the change that caused them"
  fi
}

command="${1:-}"
case "$command" in
  gate)
    [ "$#" -le 2 ] || die "usage: scripts/snapshots.sh gate [<k>/<n>]"
    shard="${2:-}"
    render_shard=()
    diff_shard=()
    if [ -n "$shard" ]; then
      render_shard=(--snapshot-shard "$shard")
      diff_shard=(--shard "$shard")
    fi
    rm -rf "$OUT/render" "$OUT/report" "$OUT/determinism"
    render "$OUT/render-first"
    render "$OUT/render-again"
    # Two renders of one build must be the same picture, by the rule the
    # baselines are held to, or a baseline could never be trusted to hold still.
    status=0
    diff_tool agree "$OUT/render-first" "$OUT/render-again" --report "$OUT/determinism" ${diff_shard[@]+"${diff_shard[@]}"} || status=$?
    if [ "$status" -eq 1 ]; then
      echo "snapshots: two renders of the same build differ; the renderer is not deterministic (see build/snapshots/determinism)" >&2
    fi
    [ "$status" -eq 0 ] || exit "$status"
    rm -rf "$OUT/determinism"
    git -C "$ROOT" rev-parse 'HEAD^{tree}' > "$OUT/render-first/source-tree"
    [ -z "$shard" ] || echo "$shard" > "$OUT/render-first/shard"
    mv "$OUT/render-first" "$OUT/render"
    diff_tool compare "$BASELINES" "$OUT/render" --report "$OUT/report" ${diff_shard[@]+"${diff_shard[@]}"}
    ;;

  checkpoints)
    shift
    rm -rf "$CHECKPOINTS_OUT"
    # Each run takes every API-tier scenario four at a time, and a scenario that
    # fails fails the gate: its checkpoints may be missing or of another state.
    for pass in first again; do
      "$ROOT/scripts/e2e/athina-e2e" run --tier api --jobs 4 --out "$CHECKPOINTS_OUT/runs/$pass" \
        --checkpoints "$CHECKPOINTS_OUT/render-$pass" "$@" all \
        || { echo "snapshots: an API-tier scenario failed (see build/checkpoints/runs/$pass), so its checkpoints are not compared" >&2; exit 1; }
    done
    status=0
    diff_tool agree "$CHECKPOINTS_OUT/render-first" "$CHECKPOINTS_OUT/render-again" --report "$CHECKPOINTS_OUT/determinism" || status=$?
    if [ "$status" -eq 1 ]; then
      echo "snapshots: two runs of the same build took different checkpoints (see build/checkpoints/determinism)" >&2
    fi
    [ "$status" -eq 0 ] || exit "$status"
    rm -rf "$CHECKPOINTS_OUT/determinism"
    git -C "$ROOT" rev-parse 'HEAD^{tree}' > "$CHECKPOINTS_OUT/render-first/source-tree"
    mv "$CHECKPOINTS_OUT/render-first" "$CHECKPOINTS_OUT/render"
    diff_tool compare "$CHECKPOINT_BASELINES" "$CHECKPOINTS_OUT/render" --report "$CHECKPOINTS_OUT/report"
    ;;

  smoke)
    [ "$#" -le 2 ] || die "usage: scripts/snapshots.sh smoke [<k>/<n>]"
    shard="${2:-}"
    rm -rf "$SMOKE_OUT"
    mkdir -p "$SMOKE_OUT"
    # SNAPSHOT_ARTIFACTS keeps swift-snapshot-testing's own copy of each
    # failing render in this checkout rather than the temporary folder; the
    # test reads the shard from UI_SNAPSHOTS_SMOKE_SHARD, since swift test
    # passes a test no arguments.
    status=0
    smoke_test "$ROOT" "$shard" "" "" snapshots-smoke || status=1
    if [ -d "$SMOKE_OUT/references" ]; then
      git -C "$ROOT" rev-parse 'HEAD^{tree}' > "$SMOKE_OUT/references/source-tree"
      if [ -n "$shard" ]; then echo "$shard" > "$SMOKE_OUT/references/shard"; fi
    fi
    {
      echo "## UI snapshot smoke test${shard:+, shard $shard}"
      echo
      if [ -d "$SMOKE_OUT/drift" ] && [ -n "$(ls -A "$SMOKE_OUT/drift")" ]; then
        echo "Drifted from its reference, or has none yet (the shard's snapshots-smoke-report artifact holds each one's images):"
        echo
        for snapshot in "$SMOKE_OUT"/drift/*; do echo "- \`$(basename "$snapshot")\`"; done
      elif [ "$status" -eq 0 ]; then
        echo "Every snapshot matches its reference."
      else
        echo "No snapshot drifted, but the test failed; see its output."
      fi
    } > "$SMOKE_OUT/summary.md"
    # Either folder is missing when nothing drifted or nothing rendered.
    drifted="$({ find "$SMOKE_OUT/drift" -mindepth 1 -maxdepth 1 2>/dev/null || true; } | wc -l | tr -d ' ')"
    drawn="$({ find "$SMOKE_OUT/references" -name '*.png' 2>/dev/null || true; } | wc -l | tr -d ' ')"
    if [ "$status" -eq 0 ]; then
      echo "snapshots-smoke: passed, all $drawn snapshots match their references"
    elif [ "$drifted" -gt 0 ]; then
      echo "snapshots-smoke: failed, $drifted of $drawn snapshots drifted from the runner's references (expected on a Mac unlike the runner); build/snapshots-smoke/summary.md" >&2
    else
      echo "snapshots-smoke: failed, the smoke test did not finish; log build/logs/snapshots-smoke.log" >&2
    fi
    exit "$status"
    ;;

  approve)
    [ "$#" -eq 1 ] || die "usage: scripts/snapshots.sh approve"
    # Without these every fetch below fails, and would read as three approvals
    # with no run to take.
    need_gh
    need_oxipng
    # Every kind is fetched, each from its own run, before any is applied, so
    # a kind with no run to take leaves every approved set as it was.
    missing=()
    ( fetch_baselines ) || missing+=("the snapshots baselines (Tests/Snapshots): scripts/snapshots.sh baselines-approve")
    ( fetch_smoke ) || missing+=("the smoke references (Tests/UISnapshotsSmokeTests): scripts/snapshots.sh smoke-approve")
    ( fetch_checkpoints ) || missing+=("the test-e2e checkpoints (Tests/Checkpoints): scripts/snapshots.sh checkpoints-approve")
    if [ "${#missing[@]}" -gt 0 ]; then
      {
        echo "snapshots: approved nothing; ${#missing[@]} of 3 approvals have no run of HEAD to take, for the reasons above:"
        for approval in "${missing[@]}"; do echo "  - $approval"; done
        echo "snapshots: once each has its run, make snapshots-approve again; to take only some, run their own commands (each takes a run id too)"
      } >&2
      exit 2
    fi
    touched=$(($(preview_baselines) + $(preview_smoke) + $(preview_checkpoints)))
    confirm "$touched"
    apply_baselines
    apply_smoke
    apply_checkpoints
    approved "$touched" "Tests/Snapshots Tests/UISnapshotsSmokeTests Tests/Checkpoints"
    ;;

  baselines-approve)
    [ "$#" -le 2 ] || die "usage: scripts/snapshots.sh baselines-approve [<run id>]"
    fetch_baselines "${2:-}"
    touched="$(preview_baselines)"
    confirm "$touched"
    apply_baselines
    approved "$touched" Tests/Snapshots
    ;;

  smoke-approve)
    [ "$#" -le 2 ] || die "usage: scripts/snapshots.sh smoke-approve [<run id>]"
    fetch_smoke "${2:-}"
    touched="$(preview_smoke)"
    confirm "$touched"
    apply_smoke
    approved "$touched" Tests/UISnapshotsSmokeTests
    ;;

  checkpoints-approve)
    [ "$#" -le 2 ] || die "usage: scripts/snapshots.sh checkpoints-approve [<run id>]"
    fetch_checkpoints "${2:-}"
    touched="$(preview_checkpoints)"
    confirm "$touched"
    apply_checkpoints
    approved "$touched" Tests/Checkpoints
    ;;

  smoke-local)
    [ "$#" -le 2 ] || die "usage: scripts/snapshots.sh smoke-local [<base commit>]"
    started=$(date +%s)
    if [ -n "${2:-}" ]; then
      base="$(git -C "$ROOT" rev-parse --verify "${2}^{commit}")" || die "no commit $2"
    else
      base="$(git -C "$ROOT" merge-base HEAD origin/main)" || die "no merge-base of HEAD and origin/main"
    fi
    cache="$SMOKE_CACHE/$base"
    # A few details, such as a dark switch's knob or a text field laid out a
    # point off, settle one of two ways in one process and hold it through
    # every draw there. So the base is drawn in several processes and a
    # snapshot matches when it matches any of their sets, and one that differs
    # from all of them is drawn again in fresh processes, changed only when it
    # differs in every one of the passes.
    sets=3
    passes=3
    compared=1
    if ! git -C "$ROOT" show "$base:Tests/UISnapshotsSmokeTests/UISnapshotsSmokeTests.swift" 2>/dev/null \
      | grep -q UI_SNAPSHOTS_SMOKE_ONLY; then
      # A base from before this mode cannot draw its set for comparing, so
      # HEAD is drawn alone, which still fails on a snapshot it cannot draw.
      compared=0
    elif [ ! -f "$cache/complete" ]; then
      # The base's own sources, from git archive rather than a worktree, so
      # nothing is added to the repository every checkout shares.
      mkdir -p "$SMOKE_CACHE"
      work="$(mktemp -d "$SMOKE_CACHE/base.XXXXXX")"
      trap 'rm -rf "$work"' EXIT
      git -C "$ROOT" archive "$base" | tar -x -C "$work" || die "could not unpack $base"
      mkdir -p "$work/none" "$work/sets"
      echo "snapshots: drawing the smoke set of the base, $base, in $sets processes, once for this base"
      for k in $(seq 1 "$sets"); do
        smoke_test "$work" "" "$work/none" "$work/out" snapshots-base \
          || { echo "snapshots: the base, $base, could not draw every snapshot" >&2; exit 1; }
        mv "$work/out/references" "$work/sets/$k"
      done
      touch "$work/sets/complete"
      # Another run may have drawn the same base meanwhile; either will do.
      [ -f "$cache/complete" ] || { rm -rf "$cache"; mv "$work/sets" "$cache"; }
    fi
    rm -rf "$SMOKE_LOCAL_OUT"
    mkdir -p "$SMOKE_LOCAL_OUT/none"
    against="$SMOKE_LOCAL_OUT/none"
    if [ "$compared" -eq 1 ]; then
      against="$(seq -f "$cache/%g" -s : 1 "$sets")"
    fi
    status=0
    smoke_test "$ROOT" "" "$against" "$SMOKE_LOCAL_OUT/pass-1" snapshots || status=1
    drawn="$SMOKE_LOCAL_OUT/pass-1/references"
    changed=()
    added=()
    removed=()
    last="$SMOKE_LOCAL_OUT/pass-1"
    if [ "$status" -eq 0 ] && [ "$compared" -eq 1 ]; then
      for snapshot in "$SMOKE_LOCAL_OUT"/pass-1/drift/*; do
        [ -d "$snapshot" ] || continue
        if [ -f "$snapshot/reference.png" ]; then
          changed+=("$(basename "$snapshot")")
        else
          added+=("$(basename "$snapshot")")
        fi
      done
      for file in "$cache"/1/*.png; do
        [ -f "$drawn/$(basename "$file")" ] || removed+=("$(basename "$file" .png)")
      done
      pass=1
      while [ "${#changed[@]}" -gt 0 ] && [ "$pass" -lt "$passes" ]; do
        pass=$((pass + 1))
        last="$SMOKE_LOCAL_OUT/pass-$pass"
        only="$(IFS=,; echo "${changed[*]}")"
        UI_SNAPSHOTS_SMOKE_ONLY="$only" smoke_test "$ROOT" "" "$against" "$last" "snapshots-pass-$pass" || { status=1; break; }
        still=()
        for name in "${changed[@]}"; do
          [ -d "$last/drift/$name" ] && still+=("$name")
        done
        changed=(${still[@]+"${still[@]}"})
      done
    fi
    {
      echo "## UI smoke screens on this Mac, HEAD against $base"
      echo
      if [ "$status" -ne 0 ]; then
        echo "HEAD could not draw every snapshot; see the test output."
      elif [ "$compared" -eq 0 ]; then
        echo "HEAD drew all $(find "$drawn" -name '*.png' | wc -l | tr -d ' ') snapshots. The base comes from before this comparison, so there is nothing to compare them with."
      else
        echo "Changed: ${#changed[@]}, added: ${#added[@]}, removed: ${#removed[@]}, of $(find "$drawn" -name '*.png' | wc -l | tr -d ' ') drawn."
        [ "$((${#changed[@]} + ${#added[@]} + ${#removed[@]}))" -eq 0 ] || echo
        for name in ${changed[@]+"${changed[@]}"}; do
          echo "- changed \`$name\`: base $last/drift/$name/reference.png, HEAD $last/drift/$name/failure.png, difference $last/drift/$name/difference.png"
        done
        for name in ${added[@]+"${added[@]}"}; do
          echo "- added \`$name\`: HEAD $SMOKE_LOCAL_OUT/pass-1/drift/$name/failure.png"
        done
        for name in ${removed[@]+"${removed[@]}"}; do
          echo "- removed \`${name#snapshot.}\`: base $cache/1/$name.png"
        done
      fi
      echo
      echo "Took $(($(date +%s) - started)) s."
    } > "$SMOKE_LOCAL_OUT/summary.md"
    grep '^- ' "$SMOKE_LOCAL_OUT/summary.md" || true
    total="$({ find "$drawn" -name '*.png' 2>/dev/null || true; } | wc -l | tr -d ' ')"
    if [ "$status" -ne 0 ]; then
      echo "snapshots: failed, HEAD could not draw every snapshot; log build/logs/snapshots.log" >&2
    elif [ "$compared" -eq 0 ]; then
      echo "snapshots: passed, HEAD drew all $total; the base, $base, predates the comparison, so nothing was compared"
    else
      echo "snapshots: ${#changed[@]} changed, ${#added[@]} added, ${#removed[@]} removed of $total against $base in $(($(date +%s) - started)) s; build/snapshots-smoke-local/summary.md"
    fi
    exit "$status"
    ;;

  *)
    die "usage: scripts/snapshots.sh gate [<k>/<n>] | smoke [<k>/<n>] | smoke-local [<base commit>] | checkpoints [<athina-e2e option> ...] | approve | baselines-approve [<run id>] | smoke-approve [<run id>] | checkpoints-approve [<run id>]"
    ;;
esac
