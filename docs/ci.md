# Continuous integration

CI runs on GitHub's `macos-26` runner, which ships Xcode 26 and the macOS 26
SDK this package targets, as four gates, each answering one question at its
own time:

1. **The code follows the rules**: it compiles and it lints, on every pull
   request and push, and on a Mac before each commit if you opt in (see [Gate 1:
   the code follows the rules](#gate-1-the-code-follows-the-rules)).
2. **This change works**: on a pull request, only the unit tests its change
   can affect, with its required checks meant to finish within five minutes
   (see [Gate 2: this change works](#gate-2-this-change-works)).
3. **Everything on main works**: after every push to main, the full suite,
   with a record of every commit it passed. When it fails, main is fixed
   forward, and a version is released only from a commit it passed (see [Gate
   3: everything on main works](#gate-3-everything-on-main-works) and [Releases
   only from green commits](#releases-only-from-green-commits)).
4. **The product is ready to release**: feature gates and phased rollouts.
   Nothing does this yet; every release goes to everyone at once
   ([Releasing](releasing.md)).

A pull request merges on gates 1 and 2: the `main` ruleset requires `lint`,
`pr-title` and `test`, and nothing slower, so a change lands within minutes of
its last push, and main can go red now and then. The end-to-end scenarios and
both screenshot gates run on main after the merge, where a failure is fixed by
the next pull request rather than reverted.

## Gate 1: the code follows the rules

`lint` runs `make lint`, which fails on any Swift style finding (see [Code
style](code-style.md)), on an import a target does not list among its
dependencies, on a relative link or anchor in the Markdown that does not
resolve and on any shellcheck finding in a shell script, then checks the rules
GitHub enforces on main against the committed ruleset (see [The
ruleset](#the-ruleset)). `pr-title` checks the pull request's title (see "The
pull request title", below). `test` starts by compiling the package and its
tests (`swift build --build-tests`), so a change that does not compile fails
there, before any test runs.

**The pre-commit hook.** `make hooks` installs an opt-in Git pre-commit hook
(`scripts/install-hooks.sh`) that runs `scripts/pre-commit.sh` before each
commit: `make lint`, then the same compile, which it skips when everything
staged is documentation. It goes where Git looks for the clone's hooks (`git
rev-parse --git-path hooks`), which every worktree of the clone shares, and in
a checkout without `scripts/pre-commit.sh` it does nothing. It never replaces a
hook it did not write; deleting the file it names removes it. Nothing installs
it but `make hooks`.

## Gate 2: this change works

On a pull request, `.github/workflows/ci.yml` runs `lint`; `test`, unless the
change is docs-only (see [Docs-only pull requests](#docs-only-pull-requests)):
the compile, then `make test TARGETS=<targets>`, the unit test targets the
change can affect; and `budget`, which reports how long those two took.
`pr-title` runs beside them in a workflow of its own. Draft or ready, every
push runs the same checks. Nothing slower runs on a pull request: the
end-to-end scenarios, `snapshots-smoke` and the `snapshots` shards cannot fit
its budget, so they run in gate 3, and on a branch by hand (see [Running the
full suite on a branch](#running-the-full-suite-on-a-branch)).

**Choosing the tests.** `scripts/relevant-tests.sh` reads what the pull
request changes, its merge commit against its base, and the package's targets
from `swift package dump-package`. Each changed file belongs to the target whose
directory holds it, and a change to a target can change every target that
depends on it, however far, so the tests that run are those of every test
target reachable from the changed targets over the reversed dependency edges,
found breadth first. The graph has every edge a build has: `make lint`'s
import check fails an import a target does not list among its dependencies,
and a dependency with a trait condition counts as an edge too. Documentation
selects nothing. Any other file outside the package's targets, such as a
script, a workflow, `Resources`, `Package.swift`, `.xcode-version`, the
quarantine list or an approved image, runs every unit test: tests read such
files as they run (the ruleset, the scripts, the app icon), and no list of
which would stay true. A change only to a target no test depends on runs no
test after the compile. `RelevantTestsTests` checks these rules, and the job's
summary names the targets it chose. On main every unit test runs.

The choice saves the tests' run, not the compile: SwiftPM builds every test
target into one bundle, so the compile is the same whatever is chosen, and
every unit test together runs in about 30 seconds on the runner.

**The budget.** A pull request's required checks are meant to finish within
five minutes of its push. The `budget` job, which no ruleset requires, reads
the run's jobs and puts a table in its summary of how long `lint` and `test`
each waited for a runner, how long each ran and when each finished
(`scripts/pr-budget.sh`). Over five minutes it adds a warning to the run that
names the largest part, a check's wait for a runner or one of its steps, and
still passes: an over-budget pull request is visible, never red. Measured on
the runner in December 2026:

| Change | Its required checks take | Within five minutes |
| --- | --- | --- |
| documentation only | `lint`, about a minute | yes |
| Swift, with main's build cache | `test`, 1.5 to 3.5 minutes: a compile of 25 to 130 seconds, about 30 seconds of tests, and setup | yes, once a runner starts within about a minute and a half |
| `Package.swift`, the pinned Xcode, or an evicted cache | `test`, 4.5 to 5.5 minutes: the compile starts empty, 160 to 250 seconds | not reliably |
| the end-to-end scenarios or either screenshot gate | 5 to 11 minutes each | no, so they are gate 3's |

The largest risk is the wait for a macOS runner. The account runs five at
once, and main's full suite takes nine, so a pull request pushed while it runs
waits; the table shows that as the wait. When the budget is exceeded, the
table says where to look: a test grown slow, a compile that missed the cache,
or runners busy with main.

## Gate 3: everything on main works

Every push to main runs the full suite in one `ci.yml` run: `lint`; `test`,
with every unit test; `test-e2e` (see [Checkpoints](#checkpoints));
`snapshots-smoke` (see [UI snapshot smoke test](#ui-snapshot-smoke-test)); and
`snapshots`, which `ci.yml` calls from `.github/workflows/snapshots.yml` on
four runners, `snapshots / snapshots (1/4)` to `snapshots / snapshots (4/4)`
(see [UI snapshot baselines](#ui-snapshot-baselines)). Then `full-suite`
passes only when every one of them passed. Every push keeps its own run, never
cancelled or skipped, so every commit on main gets its own verdict, and a
failure points at the one pull request that landed it. Every push to main also
runs `release-build` (`.github/workflows/release.yml`), which builds a
snapshot of the direct-download release with `make release`, signed and
notarized when the Apple secrets exist (see [Releasing](releasing.md#ci)),
outside the verdict.

**The record.** When `full-suite` passes on a push to main, the `record` job,
the only job in `ci.yml` that can write to the repository, adds
`refs/full-suite-passed/<sha>`, a ref pointing at the commit
(`scripts/full-suite-record.sh`). The record is a ref because GitHub deletes
check runs, workflow runs and commit statuses once the repository's retention
period has passed, and the record has to outlast them. It is outside
`refs/heads` and `refs/tags`, so no clone fetches it and no branch or tag list
shows it: `git ls-remote origin 'refs/full-suite-passed/*'` lists every commit
that passed, and `scripts/full-suite-record.sh check <sha>` asks about one. A
run re-run by hand that then passes is recorded; nothing in CI runs anything
again by itself (see "Flaky tests", below). Anyone who can push to the
repository could add such a ref, as they could push a tag.

**Fix forward.** When `full-suite` fails on a push to main, the `main-is-red`
job opens the issue "Main is red", or comments on it while it is open, naming
the commit, the run and who merged it (`scripts/failure-issue.sh`), so the
failure reaches whoever is on duty through GitHub's notifications. Nothing is
reverted by itself: the fix is a pull request like any other, and pull
requests keep merging on their fast checks meanwhile. Close the issue by hand
once the `full-suite` check of main's newest commit passes; runs can finish
out of order, so it is not closed for you.

### Running the full suite on a branch

`gh workflow run ci.yml --ref <branch>` runs the same full suite on the
branch's head and records nothing.
It is how an intended UI change gets its images approved before it merges:
when the branch has an open pull request, the snapshots drift comment goes on
it, and `make snapshots-approve` takes all three image sets from the run (see
[UI snapshot baselines](#ui-snapshot-baselines)). Without it, the change
merges, main's full suite fails on the drift, and the next pull request
approves the images from main's run of that commit. Its checks show on the
branch's head commit, and no ruleset reads them.

`make snapshots-approve` takes all three image sets from one run: HEAD's
newest completed, non-cancelled full-suite run of `ci.yml`, a push to main or
a run by hand, never a pull request's, which renders nothing. It fetches and
checks all three before it changes any approved image, so when one has no run
to take (a run still going, no full suite run on HEAD, a job that published
nothing), it changes nothing and fails naming each one missing and why. Once
all three are fetched, it lists every image it would add, change or delete in
each set before it writes any, and on a terminal asks first. It recompresses
every image it fetched with oxipng before listing any, losslessly: an approved
image takes less room than CI's render but holds the same pixels in the same
8-bit RGBA format, and every gate compares decoded pixels, never file bytes.
The format stays because the smoke test's swift-snapshot-testing cannot load a
reference reduced to a palette or to grey. `swift
scripts/png-lossless-check.swift <before> <after>` proves a recompression
lossless: the same pixels, and the same format.
`scripts/snapshots.sh baselines-approve`, `smoke-approve` and
`checkpoints-approve` each take one alone, from HEAD's newest full-suite run
or the run id given, for a change that drifts only some, listing theirs the
same way.

## Releases only from green commits

A version is released only from a commit main's full suite passed.
`scripts/release.sh`, which every release runs with `ATHINA_RELEASE_TAG` set,
from CI or from a Mac, refuses a commit without its
`refs/full-suite-passed/<sha>`. In CI, release-please tags the release commit
on the very push whose full suite is still running, so `release.yml` first
waits for that commit's verdict, polling its record and its run every minute
on Ubuntu (`scripts/full-suite-record.sh wait`): it goes on once the record is
there, and fails, building and publishing nothing, when the suite failed the
commit, never ran on it, or has not passed it within 120 minutes. A version
whose commit failed stays an unpublished draft: fix forward, then either
re-run the failed jobs and run the release workflow for the tag again, or
delete the draft and its tag so the next release pull request proposes the
next version (see [Releasing](releasing.md#each-release)). A snapshot build,
without a tag, as on every push to main, is not refused.

## The checks and their make targets

Each check is named for the make target that does its work on a Mac, so a
failing check says what to run:

| Check | Gate | On a Mac | In CI |
| --- | --- | --- | --- |
| `lint` | 1 | `make lint` | the same, then the ruleset check; on every pull request and push |
| `pr-title` | 1 | none | the pull request title (see "The pull request title", below) |
| `test` | 1, 2 and 3 | `make test`; `TARGETS=<names>` for some test targets only | a compile, then on a pull request the test targets its change can affect, and every one on main |
| `budget` | 2 | none | on a pull request, how long `lint` and `test` took against five minutes; over it, a warning, never a failure |
| `test-e2e` | 3 | `make test-e2e`, the end-to-end scenarios | the API tier twice, its checkpoints compared with their baselines (see [Checkpoints](#checkpoints)) |
| `snapshots-smoke` | 3 | `make snapshots-smoke` | the same |
| `snapshots / snapshots (k/4)` | 3 | `make snapshots`, the smoke set drawn at HEAD and at main | the full-fidelity gate on four runners (see [UI snapshot baselines](#ui-snapshot-baselines)) |
| `full-suite` | 3 | none | `lint`, `test`, `test-e2e`, `snapshots-smoke` and the shards all passed, on a push to main or a run by hand; on main, recorded |

`make snapshots-approve` takes the images the three image checks publish.
`.github/workflows/ci.yml` holds every check but `pr-title`, which is in
`.github/workflows/pr-title.yml`, and the shards, which ci.yml calls from
`.github/workflows/snapshots.yml`.

## The ruleset

The `main` ruleset requires `lint`, `pr-title` and `test`, each from GitHub
Actions itself (integration 15368), so a commit status of the same name cannot
stand in for one. It allows only squash merges, through its `pull_request`
rule, which requires no review, so main keeps one commit per pull request,
titled with its title; and it has no bypass. It does not require a branch to
be up to date with main, so a pull request is not rerun each time another
merges: main's full suite catches what two pull requests break together. There
is no merge queue; gate 3 runs after the merge instead. A skipped required
check counts as passed, which is how a docs-only pull request passes `test`.

The ruleset is kept in `.github/rulesets/main.json`; after a change to it,
apply it with

```sh
gh api -X PUT "repos/getathina/owlside/rulesets/$(gh api repos/getathina/owlside/rulesets --jq '.[] | select(.name == "main") | .id')" --input .github/rulesets/main.json
```

(`gh api -X POST repos/getathina/owlside/rulesets --input .github/rulesets/main.json`
creates it if it is gone). The PUT replaces the live ruleset as a whole. GitHub
never reads the file, so the `lint` job ends by checking that the two still
agree: `scripts/check-ruleset.sh` reads the rules GitHub applies to main from
the public `repos/getathina/owlside/rules/branches/main` endpoint and fails,
naming each one, when the required checks (each a context and its integration)
differ from the file's, even after a lint failure, so both are reported at
once. It compares nothing else: that endpoint merges the rules of every active
ruleset on main, so another ruleset, or a parameter GitHub adds to a rule, must
not fail it. A pull request that changes the file therefore fails `lint` until
the change is applied with the command above, which is the order it goes in:
apply, then run the job again, then merge.

## How the checks run

**The pull request title.** `pr-title` (`.github/workflows/pr-title.yml`)
fails unless a pull request's title follows Conventional Commits 1.0.0 as
CONTRIBUTING.md's [rules](../CONTRIBUTING.md#conventional-commits) apply it,
`type(scope)!: description` with the scope and the `!` optional, and fails a
title scoped with the app's name, `owlside`, or an earlier one, `athina` or
`mentor`, since the title becomes the squash commit's subject on main: the
repository's squash commit title setting, which the owner keeps in the
repository's settings rather than a file, is the pull request title. It runs
again when the title is edited, in a workflow of its own so an edit never
restarts `ci.yml`'s checks, so the title it last passed is the subject that
lands. It runs on GitHub's Ubuntu runner, in seconds.

**Dependency updates.** Renovate (`.github/renovate.json5`) opens the update
pull requests, weekly on Monday morning: one for the GitHub Actions the
workflows and `.github/actions` use, and one for the packages `Package.swift`
pins. Each is a pull request like any other, checked by CI the same way. A
release is offered only once it is three days old (`minimumReleaseAge`), time
for a broken or compromised release to be pulled first; one whose registry
gives no release date waits too, and security updates come at once. The
runner images are left out, since moving CI to a new macOS image is a
deliberate commit (see One Xcode, pinned, below). The root `Package.resolved` stays uncommitted (see
[UI snapshot smoke test](#ui-snapshot-smoke-test)), which Renovate does not
need. Nothing runs until two steps in the repository's settings, which take an
admin: install the Mend Renovate GitHub App on the repository, and turn on the
dependency graph and Dependabot alerts, which Renovate's security updates read;
no Dependabot configuration is used.

**Nightly.** `.github/workflows/nightly.yml` runs every night on main, and by
hand from the Actions tab: `make test FILTER='ReplayLoopTests|ReplayInterventionTests'`,
the check that fails a pull request on a stale replay fixture (see [The
committed fixtures](replay.md#the-committed-fixtures)) and the strict replay
of the committed set through the loop. It is replay only: no key, no call to a
model, no spend. When it fails it opens one issue, "Nightly: the replay
fixtures no longer match the current prompts", or comments the failed run on
that issue while it is open (`scripts/failure-issue.sh`, as main's full suite
does); close the issue once a run passes. No check requires it.

**Flaky tests.** Nothing in CI or the end-to-end harness runs a failed test
or scenario again to get a pass. A flaky one goes on the quarantine list,
`Tests/quarantine.json`, with an owner and the issue tracking its fix (see
[Quarantine](testing.md#quarantine)): it still runs in every job, and its
failure is reported as a warning on the run, not counted.

**A build cache.** Every macOS job that compiles the package restores
`.build` from an earlier run of the same job through
`.github/actions/swiftpm-cache`, so SwiftPM compiles only what changed. A
checkout stamps every file with the time it was checked out, which would make
every source look changed, so the action first sets each tracked file's time
from its git blob id: the same content has the same time in every checkout,
and different content a different one. SwiftPM still decides what is up to
date, from each source's time and size, as in any incremental build, so a
restored cache only saves work and never hides a change; a miss is a full
build. That holds because every target lists each module it imports among its
own dependencies in `Package.swift`: SwiftPM's native build system compiles a
target again when one of its sources or one of its listed dependencies'
modules changes, and never for a module the target reaches only through
another, so a change to that module that leaves the target in between's
interface as it was keeps the importing target's old objects. Incremental
builds on a Mac miss it the same way, and the cache made CI's builds
incremental, which is how it showed: `AthinaControlTests` imported
`AthinaCore` through `AthinaControl` alone, and a new parameter on a public
`AthinaCore` initializer left its object calling the old one, failing the
link; a change to a type's layout could have linked and run wrong. `make
lint` fails on such an import (see the import check below). The key names the job (which
fixes the configurations and traits it builds), the Xcode and Swift versions,
`Package.swift`, and the sources: a run of sources already cached restores
that cache and saves none, and otherwise the newest cache of the same job,
toolchain and manifest is restored. Only a successful run on a push to main
saves its own: a pull request's run and a run by hand only restore, so their
caches never push main's out of the repository's 10 GB, past which GitHub
evicts the least recently used, and a pull request's check spends no time
saving one.

**One Xcode, pinned.** Every macOS job selects the Xcode that `.xcode-version`
names, as `xcodebuild -version` prints it (26.6 today), through the shared
step in `.github/actions/select-xcode`: by its exact path on the runner,
`/Applications/Xcode_<version>.app` or the image's other name for it,
`/Applications/Xcode_<version>.0.app`, never the newest there. It fails,
naming the Xcodes the runner has, when neither exists, and fails when that
Xcode reports another version. So a new runner image changes no build, render
or formatting by itself: moving the pin is one deliberate commit that
refreshes both sets of approved images and runs `make format` with the new
swift-format (see [Code style](code-style.md) and [UI snapshot baselines](#ui-snapshot-baselines)). When GitHub's macOS
27 image leaves preview, CI moves to it in such a commit.

**Superseded runs.** A new push to a pull request cancels that pull request's
CI run still going, and a new run by hand on a branch the one before it, so a
superseded commit stops holding runners: the account runs five macOS jobs at
once. Pushes to main are never cancelled; each keeps its own run, so every
commit on main gets its verdict.

Local validation, the no-mistakes pipeline a change goes through before its
pull request, never runs the Xcode project steps, the full `snapshots` gate,
the checkpoint gate (`scripts/snapshots.sh checkpoints`) or `make snapshots-approve`
(or any other approve command), which only CI proves, and compares the UI smoke set
with main's on the Mac itself (see [UI snapshot smoke test](#ui-snapshot-smoke-test));
`test.instructions` in `.no-mistakes.yaml` carries that rule to its test step.


## Stacked pull requests

In a [stack](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/optimizing-ci-for-stacked-pull-requests),
every layer is a pull request like any other, and nothing in CI reads a
stack's metadata. Each layer runs gates 1 and 2 on its own change, its merge
commit against the layer below, so a layer that changes only documentation
is docs-only. No layer runs the screenshot tests, the top included, since no
pull request does: a layer whose images need approving runs the full suite on
its branch (see [Running the full suite on a
branch](#running-the-full-suite-on-a-branch)). Each layer that lands on main
gets its own full-suite run there, since every push to main keeps its run, so
a failure points at the layer that landed it; a layer landed after another's
run failed builds on a red main.

Open each layer as a pull request based on the branch below it, and link them
bottom to top:

```sh
gh api -X POST repos/getathina/owlside/stacks -F 'pull_requests[]=<bottom>' -F 'pull_requests[]=<next>'
```

A layer added later is linked with the same fields, for it alone, to
`repos/getathina/owlside/stacks/<stack>/add`.

## Docs-only pull requests

A pull request that changes only documentation cannot change a test result,
so it runs `lint`, whose `make lint` checks its links, and `pr-title`, and
nothing that builds: `test` is skipped. It gets every required check in about
a minute, as `lint` takes.

Documentation is a Markdown file at the top of the repository or anything
under `docs/`, except what a test, a script or a build step reads, which is
code: `README.md`, whose icon `MarkAssetTests` checks against
`Resources/Mark`, and `docs/release-notes/`, which `scripts/release.sh` puts in
a release's notes. A Markdown file anywhere else, beside the sources, tests,
scripts or workflows, is code as well. A pull request with any code in it runs
`test`, its documentation selecting no test (see [Gate 2: this change
works](#gate-2-this-change-works)). `scripts/docs-only.sh` holds these rules
and `DocsOnlyTests` checks them, so a new doc that something reads goes into
its `case` in the same change; the pre-commit hook asks it too, to skip its
compile.

A first job in `ci.yml`, `changes`, asks `scripts/docs-only.sh` about the
diff between the pull request's merge commit and its base, its first parent,
and `test` reads its answer in its `if`. The skip is a job's, never the
workflow's: `paths-ignore` on a workflow would leave the required checks never
reported, so the pull request would wait for them for ever. A skipped job
still reports a check run under its own name, and a skipped required check
counts as passed. When `changes` itself fails, `test` gets no answer and runs,
and only a `pull_request` event is ever docs-only: pushes to main, runs by
hand, the nightly run and releases run everything.

The link check (`scripts/check-links.swift`), part of `make lint` and so of
`lint` on every pull request and push, reads every tracked Markdown file, not only the changed ones, so a
renamed heading or a moved doc fails wherever it was linked from. Each
relative link must name a file or folder in the checkout, and each `#anchor` a
heading of the file it points into, as GitHub slugs it, or an `id` or `name`
attribute there. A link with a scheme, such as `https:`, is not followed, so
it needs no network and adds nothing that can flake. `make check` runs it too.

The import check (`scripts/check-imports.swift`), also part of `make lint`,
reads the package from `swift package dump-package` and every target's Swift
files, and fails when a target imports a module of this package, or a package
product, that is not among its own dependencies, whatever their conditions
(see "A build cache" in [How the checks run](#how-the-checks-run)), and which
keeps the graph the test selection reads whole. SwiftPM's own
`--explicit-target-dependency-import-check` accepts any module a target
reaches through its dependencies, so it cannot catch this.

## UI snapshot baselines

`Tests/Snapshots` holds the approved render of every snapshot, light and dark,
rendered on the CI runner, which is the one reference environment. The
`snapshots` gate runs in the full suite (gate 3) on four runners at once, the
`snapshots / snapshots (1/4)` to `snapshots / snapshots (4/4)` jobs, and
passes only when all four do. Each (`scripts/snapshots.sh
gate <k>/4`) builds the app, renders its own snapshots twice and fails unless
the two renders are the same picture, then compares each render with its
baseline and fails on any drift. Which shard renders a snapshot is fixed in
`SnapshotShard.assignment` (`Sources/SnapshotDiff`), which keeps the four even:
a new snapshot needs a line there, since a render fails while any snapshot has
no shard or any line names a snapshot that is gone, and a baseline whose
snapshot has no shard is compared by the first, so a removed snapshot is still
caught. `scripts/snapshots.sh gate` with no shard renders and compares them
all. A pixel counts
as changed when any of its channels moves by more than 6 of 255: that covers
the shading an anti-aliased edge can pick up and the window server's glass,
which on the runner draws a dark switch's knob one of two ways from one window
to the next (a few dozen pixels, up to 5 of 255 apart), and nothing a person
would see, since a shifted edge, a new colour or a moved line moves some
channel much further. A new snapshot fails until its baseline is approved, and
a baseline the renderer no longer produces fails until it is deleted. For
every drifted snapshot the shard lists what changed in its summary and uploads
the `snapshots-report-shard-<k>` artifact: the approved image, the new render and the
difference (changed pixels in red over a faded copy), one folder each, with an
`index.html` that shows them side by side at real size. The comparison is
`snapshot-diff` (`Sources/SnapshotDiff`, with unit tests), and the renderer
uses the same rule.

On a full suite run by hand on a branch with an open pull request, the
`snapshots drift comment` job, which runs once every shard has finished and
is not required, puts the drift where the reviewer already is: one comment on
the pull request, updated in place by
every later run, with a row per drifted snapshot showing its approved image,
the new render and the difference inline
(`scripts/snapshot-drift-comment.sh`). A comment's image needs a public
address and an artifact needs a login to fetch, so the job pushes the report's
images in a commit of their own over `refs/ui-snapshots-drift/pr-<number>`, a
ref outside `refs/heads` that no clone fetches and no branch list shows,
replaced on each run, and the comment reads them from
`raw.githubusercontent.com` at that commit. Once a run finds no drift, it says
so in the comment and deletes the ref; with no comment yet, it posts none. A
push to main has no pull request, and gets no comment.

A render is the same on every run because nothing in it depends on when or
where it was made:

- **A fixed clock.** Every sample stands still at one moment,
  `Snapshots.referenceDate`, so every age, clock time and date reads the same,
  and `scripts/snapshots.sh` renders in UTC and US English with scroll bars
  always shown, whatever the Mac is set to.
- **Animations off.** No SwiftUI animation runs; a pulsing symbol draws at rest
  and a readout that ticks every second draws once (`drawsStill`); and once the
  view has settled, Core Animation's clock in the window stops at a time before
  any animation began, so a spinner draws its resting state.
- **A fixed backdrop.** The render window is opaque and paints the window
  background of its appearance, so glass and materials sample that and never
  what is behind the window. Dark mode's wallpaper tinting still reads the
  desktop picture, which the runner never changes.
- **Settled, and agreed.** A window opens with no animation and is first
  captured once three of the display's frames in a row changed nothing in it:
  no view waiting for layout or to be drawn, no Core Animation animation
  running, and no layer moved, resized, faded or recoloured since the frame
  before, as a switch's knob is while it springs across, so a task that loads
  what a view shows, or an image fading in, is waited for as long as it takes
  and no longer (`DisplayFrames`). It is then
  captured, a frame apart, until two captures in a row are identical byte for
  byte, a wholly transparent capture of a window not yet drawn counting as
  none, since the end of a slow fade, such as the title bar's to a new
  appearance, changes too little per frame for a looser match to tell it is
  still moving, and each snapshot is rendered in fresh windows until two in a
  row agree,
  because AppKit now and then lays a text field out a point off in one window;
  a new window whose first capture is already the picture the last settled on
  agrees with it at once. Four snapshots render at a time, each in windows of
  its own, since most of a render is waiting on the display and on
  ScreenCaptureKit: every snapshot renders in about 20 seconds on a Mac, where
  a fixed wait before each window's first capture took 176. Captures are kept
  in sRGB whatever the display's profile.
- **One way of capturing.** A run captures every window with ScreenCaptureKit
  when it has Screen Recording, as the runner does, and renders each window's
  layer tree when it does not, and says which on its first line. The two draw
  glass differently, so a run never mixes them: a ScreenCaptureKit capture
  that fails is taken again, never drawn the other way.

**Approving an intended change.** Push the change, run the full suite on
its branch (`gh workflow run ci.yml --ref <branch>`, see [Running the full
suite on a branch](#running-the-full-suite-on-a-branch)), let `snapshots`
fail on the drift, look at the drift comment or the report, then run `make
snapshots-approve` (see [Gate 3: everything on main
works](#gate-3-everything-on-main-works); `scripts/snapshots.sh
baselines-approve [<run id>]` takes these alone), which downloads the renders
of all four shards of HEAD's newest full-suite run, the `snapshots-shard-<k>`
artifacts, and makes `Tests/Snapshots` match them: a changed or new
snapshot's render replaces its baseline, a removed snapshot's baseline is
deleted, and every other file is left alone.
A shard publishes its renders only once both its renders finished and agree,
and approve refuses a run unless every shard did, since a missing shard's
snapshots would read as removed; so a run that failed, timed out or was
cancelled before then has nothing to approve, and the renders name the source tree they were made from, which
approve refuses unless it is HEAD's own. A run renders the commit it ran on,
the branch's head, so after a later push run the full suite again before
approving. Commit the images with the change that caused them; the pull
request then shows each one before and after, and main's full suite passes
once it lands. A UI change that lands without them fails main's full suite,
and the next pull request approves them from main's run of that commit. Baselines never come from a developer's Mac, and there is no local
comparison: a Mac on another macOS, at another display scale, renders text
edges and glass differently everywhere, so only the runner's renders are
compared or approved.

**A runner change is a deliberate refresh.** The baselines depend on the
runner's macOS image and the Xcode that `.xcode-version` pins (see [Continuous
integration](#continuous-integration)). Moving to a new image or a new pin changes the renders with no
change to the app; approve them from a CI run of an unchanged commit, in a
commit of their own that names the new image or Xcode, so a real UI change is
never approved under it.

**Size.** The set is a few megabytes of PNGs, rendered at the
runner's 1x scale, and an approval adds only the images that changed to the
history, so the repository keeps them as ordinary files rather than in Git LFS,
which would add a download quota and an extra step to every checkout.

## UI snapshot smoke test

`snapshots-smoke` is the fast UI check, run in the full suite on every push to
main and on a branch by hand (gate 3). `make snapshots-smoke` (`scripts/snapshots.sh smoke`) runs
the `UISnapshotsSmokeTests` target, which draws every snapshot `--snapshot`
renders, from the same list (`Snapshots.specs()`) and the same sample data,
light and dark, in the same kind of window, settled by the same rule, and
compares each with its reference image in
`Tests/UISnapshotsSmokeTests/__Snapshots__/UISnapshotsSmokeTests` with
[swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing).
The two gates cannot drift apart: a snapshot added to the list is in both.

In CI it runs on one runner, the `snapshots-smoke` job, which runs `make
snapshots-smoke` and draws every snapshot. Most of that job is fetching and
compiling, which the build cache cuts to what changed (see "A build cache" in
[How the checks run](#how-the-checks-run)); drawing every image takes
about a minute, where four runners each compiled the test again for a quarter
of the drawing.
`make snapshots-smoke SHARD=<k>/4` still draws only the snapshots
`SnapshotShard` gives shard k (the test reads the shard from
`UI_SNAPSHOTS_SMOKE_SHARD`), should it be split again.

It draws each window inside the test process, with swift-snapshot-testing's
view strategy on the window's frame view (the view under the content that
paints the window's background), rather than capturing it from the window
server, so it builds and runs in a fraction of the time `snapshots` takes.
Its pictures leave out what only the window server composites: Liquid Glass
and materials are not drawn, so a toast shows its words and controls on the
plain window background, and what sits on glass can take another colour or,
like the toast's button bezels, close button and microphone in light mode,
not show at all. Scroll bars are always shown, as on the runner, whatever the
Mac is set to. It catches a changed
layout, text, colour, control or state; how glass looks is `snapshots`' to
check. A pixel matches when it is within 2 Delta E of the reference (a
perceptual precision of 98 percent), the difference the eye cannot see, which
covers anti-aliasing and nothing a person would notice. A render reads the same
on every run for the reasons a `--snapshot` render does (see [UI snapshot
baselines](#ui-snapshot-baselines)), in UTC and the runner's US English locale, drawn at the runner's
1x scale whatever the display's: a fixed clock, animations and Core Animation's clock stopped, a window
with a fixed backdrop, and captures until two in a row agree, in fresh windows
until two agree. A window drawn in process is drawn as its layers stand, so
it skips the frames `--snapshot` waits for before its first capture.

The test never records a reference. A snapshot with no reference fails, as a
drifted one does, and a reference no snapshot produces fails until it is
deleted. The job names each drifted snapshot in its summary and uploads the
`snapshots-smoke-report` artifact: one folder per snapshot with the
reference (`reference.png`), the new render (`failure.png`) and their
difference (`difference.png`), or only the render when there is no reference
yet.

The target and its one dependency sit behind the `UISnapshotsSmoke` package
trait, which only `make snapshots-smoke` and `make snapshots`
turn on. Without it the target
has no tests and no dependencies, so a plain `swift test` (what `make test`
runs), `test`, the app, `make release` and the Xcode project never
fetch, build or run it. It is pinned to one release in `Package.swift`, and
the package's `Package.resolved` is not committed, since a committed one would
have every build fetch every package it names.

**Approving an intended change.** Run the full suite on the change's branch
and let `snapshots-smoke` fail on the drift, look at the report, then run `make
snapshots-approve` (`scripts/snapshots.sh smoke-approve [<run id>]` takes these alone),
which downloads the set HEAD's newest full-suite run published (`snapshots-smoke-set`)
and makes the references folder match it exactly: the run's render of every
snapshot that drifted or was new, the reference of every one that matched,
which comes back unchanged, and nothing else, so a removed snapshot's
reference goes. The job publishes the set
only once every snapshot has rendered, the set names the source tree it was
made from, and approving refuses any tree but HEAD's, as it does for the
baselines, and a set that names a shard, which holds only that
shard's snapshots. A UI change drifts both gates, and `make snapshots-approve` takes
both from the same run of HEAD; commit the images together
with the change that caused them. References never come from a Mac: they are the
runner's, rendered at its 1x scale on its macOS, and a Mac on another macOS or
display scale draws differently everywhere, so `make snapshots-smoke` on a
Mac only shows how it would draw. The runner's image and the pinned Xcode are a
deliberate refresh here too, approved with the baselines in a commit of their
own.

**On a Mac, against main.** Since a Mac cannot match the runner's references,
local validation compares a change with main on the same Mac instead: `make
snapshots` (`scripts/snapshots.sh smoke-local`) draws the smoke
set at HEAD and at its merge-base with `origin/main` (or `BASE=<commit>`) and
compares each pair by the same 98 percent rule. A few details, such as a dark
switch's knob or a text field laid out a point off, settle one of two ways in
a process and keep it for every draw there, so the base is drawn in three
processes and a screen matches when it matches any of them, and a screen that
matches none is drawn again in up to two fresh processes and is changed only
when it differs every time. The base's sources come from `git archive` into a
temporary folder, never a worktree, and its renders are kept in
`~/Library/Caches/athina-snapshots-smoke/<commit>`, so later runs off the same
main draw only HEAD. It fails only when a snapshot could not be drawn (the test
failed, drew a blank picture, or ran past 30 minutes); a changed, added or
removed screen is a report, in `build/snapshots-smoke-local/summary.md` with
the base, new and difference images of each, for whoever reads the change to
judge. A base from before this mode has no set to compare, so HEAD is drawn
alone. The pixel comparison with the runner's references stays in CI.

## Checkpoints

A checkpoint is a picture of one of Owlside's windows at a step of an API-tier
scenario, in a state `--snapshot`'s sample data cannot show: a pane after its
switch was pressed, a sheet with a name typed into it. A scenario takes one
with `run.checkpoint(<window>, <step>)`, which asks the control API's
`snapshot` for the window in light and in dark and writes
`<scenario>/<step>-light.png` and `<step>-dark.png` under the run's
checkpoints folder (`checkpoints/` in its evidence, or `run --checkpoints
<dir>`). Only a window whose picture holds still from run to run is a
checkpoint, and one that did not settle is taken again, since a window still
moving from the step before can take longer to settle than the snapshot waits
on a loaded machine, and fails the scenario when it has not settled by the
third take; one that shows the
run's times, pid or journal path, such as the debug panel, or that moves on its
own, such as a suggestion's countdown, would differ every run, so a scenario
keeps its picture as plain evidence (`run.picture(<window>, <name>)`). An API-tier run draws dates, times and
numbers in UTC and US English with scroll bars always shown, as `--snapshot`
does, so a checkpoint reads the same on every machine that draws it alike.

A switch of the app's appearance can leave a window drawn one of two ways
until the next switch, and a capture settles on either: with a sheet or an
alert up, the dimmed title and toolbar icons of the window behind it now and
then keep the vibrant blending of an active window's title bar rather than the
plain drawing an inactive app's window has, as a hermetic run's always does,
and they do every time the app is switched away and back before AppKit has
drawn the appearance in between. So when `snapshot` switches a window to
another appearance, as it does for every dark picture on the runner, it takes
the picture again after switching to the other appearance and back, each
switch settled, which clears that drawing, until two takes in a row are the
same picture by the gate's rule below, and keeps the first of the two. A
window already drawn in the appearance asked for, as every light picture on
the runner is, switches nothing and is taken once, as is one that moves on its
own.

**The gate.** `test-e2e` (`scripts/snapshots.sh checkpoints`) runs every
API-tier scenario four at a time, twice, and fails when a scenario fails, when
the two runs took different pictures (reported in its
`checkpoints-report` artifact as `determinism/`, like two `--snapshot`
renders that differ), and on any drift of a checkpoint from its approved
baseline in `Tests/Checkpoints/<scenario>/`, by the rule and in the report
`snapshots` uses (see [UI snapshot baselines](#ui-snapshot-baselines)): a changed, new or removed
checkpoint fails until approved. The job, from a clean runner to the answer,
takes five to eleven minutes, more than a pull request's budget, so it runs in
the full suite on every push to main and on a branch by hand (gate 3). On the runner, whose display is 1024 by 768, it hides the Dock
first, through System Events: with it showing, the room left is less than the tallest Settings
panes need, so they shrink to fit it and every checkpoint of them would be a picture of a shorter
window than its baseline.

It launches the app through LaunchServices (`run --launch open`) rather than
under `sandbox-exec`: the runner image grants Accessibility to the job's
shell, and an app exec'd from it inherits that grant, so the run could never
catch a change that made the API tier need one; opened, the app is as
untrusted as the hermetic copy is on a Mac. `--launch open` runs the app
outside the sandbox, so the harness refuses it on a Mac that holds Owlside
data. The job does grant the hermetic copy's identifier Screen Recording, and
only that, in the runner's TCC database, so a checkpoint is captured with
ScreenCaptureKit, glass, title bar and toolbar included, as `snapshots`
captures a snapshot.

**Approving an intended change.** Run the full suite on the change's branch
and let `test-e2e` fail on the drift, look at the report, then run `make
snapshots-approve` (`scripts/snapshots.sh checkpoints-approve [<run id>]`
takes these alone), which downloads the `checkpoints` artifact of HEAD's
newest full-suite run and makes
`Tests/Checkpoints` match it the way it makes `Tests/Snapshots` match the
`snapshots` renders. The job publishes the artifact only once
both runs passed and agree, it names the source tree it was taken from, and
approving refuses any tree but HEAD's. Commit the images with the change that
caused them. Baselines never come from a Mac: on a Mac a checkpoint is
evidence of a run, never compared, since a Mac draws at another scale and
often on another macOS.
