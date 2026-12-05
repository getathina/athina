# Contributing to Owlside

This file owns the development loop: setup, the everyday commands, the rules,
and how a change reaches `main`. The [README](README.md) introduces Owlside,
`docs/` holds the reference (listed under the README's
[Develop](README.md#develop)), and [AGENTS.md](AGENTS.md) holds the rules for
coding agents, with pointers into these docs.

## Requirements

- macOS 26 or later
- Xcode 26 or later with its command line tools (`swift`, `codesign`)
- For development: bash 4 or newer first on `PATH` (macOS ships 3.2; `brew
  install bash`), which the end-to-end harness runs on; `gh`,
  signed in, which `make snapshots-approve` downloads CI's renders with;
  `oxipng` (`brew install oxipng`), which it losslessly shrinks them with;
  `shellcheck` (`brew install shellcheck`), which `make lint` checks the shell
  scripts with; and, for
  the end-to-end harness's real-screen tier, Screen Recording and
  Accessibility granted to the terminal that runs it (see [Permissions](README.md#permissions)).
  `make doctor` names whatever is missing
- The app has two third-party dependencies, which SwiftPM fetches, pinned:
  KeyboardShortcuts, for its global keyboard shortcuts and their recorder
  (see [Keyboard shortcuts](docs/mentor-loop.md#keyboard-shortcuts)), and
  GRDB, through which the journal reaches the system SQLite (see
  [Journal](docs/architecture.md#journal)); the rest is the system's:
  SwiftUI, ScreenCaptureKit, Vision, the accessibility API, and AVFoundation
  and Speech for talking back
- The UI smoke test alone (see [UI snapshot smoke test](docs/ci.md#ui-snapshot-smoke-test)) uses
  swift-snapshot-testing, which SwiftPM fetches, pinned, only when that test
  runs; the app never links it
- The developer tools `athina-drive` and `snapshot-diff` alone take their
  command lines with swift-argument-parser, which SwiftPM fetches, pinned,
  with any build of the package; the app never links it

Run `make doctor` after cloning: it names each missing tool, then runs the
end-to-end harness's own doctor for the grants, the drive tool and the warm
home, which `scripts/e2e/athina-e2e warm` makes once per machine and again
with `--force` after a macOS upgrade (see
[The warm fixture home](docs/e2e.md#the-warm-fixture-home)).

## Build, run, test

```sh
make doctor                  # start here: names what this Mac is missing (Xcode, bash 4, gh, oxipng, shellcheck, the grants, the warm e2e home) and how to get each
make                         # lists every command with its variables under it, grouped Everyday and Occasional
make build                   # builds build/Athina.app, the development bundle (make all is the same)
make run                     # builds and launches a replay: recorded fixtures, no network, no key, no spend (TIME_SCALE=60 runs its clock faster)
make test                    # runs swift test, the replayed loop and the fixture freshness check included (FILTER=<name> for some tests, TARGETS=<names> for some test targets), then checks a build without the ControlAPI trait carries no control API, then runs the spend-cap check (scripts/launch-spend-cap-test.sh), as CI's test check does
make test-e2e                # runs the end-to-end scenarios, replays only (SCENARIO=<name>, JOBS=<n>; see docs/e2e.md)
make snapshots               # the smoke set drawn on this Mac at HEAD and at main, and every changed screen reported
make check                   # lint, test and snapshots: the one command to run before a push, and what local validation runs
make snapshots-approve       # after an intended UI change, takes the snapshots baselines, smoke references and e2e checkpoints from CI's full-suite run of HEAD, all or none, listing each image before it writes it (see docs/ci.md)
make lint                    # checks every Swift file against the style without changing it, that every target lists each module it imports among its dependencies, then that every relative link and anchor in the Markdown resolves, then shellcheck over every shell script, offline, as CI does
make format                  # formats every Swift file in place to Google's Swift style (see docs/code-style.md)

make hooks                   # opts in to a pre-commit hook that runs make lint and a compile of the package and its tests before each commit (see docs/ci.md)
make run-live SPEND=1        # builds and launches the live app, replacing only the copy this checkout's run-live or record launched (spends API credits, up to the spend cap it prints first; refused without SPEND=1)
make record SPEND=1          # the same, writing every model call to a fixture file (spends API credits; refused without SPEND=1)
make snapshots-smoke         # the UI smoke test as CI runs it, compared with the runner's references, which a Mac unlike the runner drifts from
make icons                   # rebuilds the app icon and the README's copy of it from AthinaMark.svg, and the menu bar mark from AthinaGaze.svg (their outputs are committed, so a plain build never needs it)
make demo                    # records a demo GIF of the real screen replaying the committed fixtures into build/demo.gif, not committed (takes the screen; see docs/replay.md)
make measure                 # samples the running app's CPU and memory for 60 seconds (PID=<pid> when several run)
make release                 # builds, signs, notarizes, and packages a direct-download release into build/release (see docs/releasing.md)
make clean                   # removes every build product
```

Each target ends in one summary line, saying whether it passed, what it
counted and where its evidence is, and on a failure the command to run next;
swift's own output goes to `build/logs/<name>.log` unless `VERBOSE=1` is set,
or `CI` is, as it is in GitHub Actions (`scripts/quietly.sh`).

None of the launch targets quits an Owlside it did not start: each one stops
only the copy its own lane launched earlier from this checkout, by the pid
`scripts/launch.sh` wrote to `build/<lane>.pid`, so other checkouts, other
replays, and an Owlside started any other way keep running. `make run-live`
and `make record` share the lane `live`; `make run` uses `replay`, or
`LANE=<name>` (see [Replays side by side](docs/replay.md#replays-side-by-side)). Because two live Athinas would share
one journal, one settings file, and one API bill, a live launch refuses to
start while another live Owlside runs and names it; a build from before the
rename, running as Mentor, counts as one. Nothing stops a person
launching a second copy from Finder, which was equally true before.

`Package.swift` defines the targets and `scripts/bundle.sh` wraps the release
binary in an app bundle with `Resources/Info.plist` and
`Resources/Athina.entitlements`, then signs it. `swift build` and `swift test`
work directly too. The bundle `make build` makes is a development one: it carries
the end-to-end harness's control API (the `ControlAPI` package trait, see [The
control API](docs/e2e.md#the-control-api)), which a release never does.

`Athina --snapshot <dir>` (`Sources/Athina/Snapshots.swift`) renders every
window with sample data to PNG files (light and dark) without starting the
pipeline or calling any model. It is how UI changes get checked without a
person at the screen; it needs no permissions and never reads the keychain.
Each view renders in a borderless window placed
below the desktop picture, where the window server still composites glass and
controls and ScreenCaptureKit still captures it, so nothing appears on screen
(the run puts no item in the menu bar either) and a tall Settings pane renders
whole. Replay mode has renders of its own. `open -n build/Athina.app --args
--replay <dir> --open debug` (or `settings`, `settings:<pane>` for `general`,
`mentoring`, `privacy`, `models`, or `advanced`,
`history`, or `consent`, `permissions`, `model`, `ready` for that page of the
Setup window) starts a replay with that window already open, which
is how a panel gets screenshotted from a shell
(`screencapture -l <window id>`). A replay opens the debug panel this way
whatever Settings > Advanced says; a live launch opens it only while
the switch there is on (see [Debug panel](docs/debug-panel.md)). Keep the `--replay`: a bare `open -n`
goes round `scripts/launch.sh`, so nothing stops it starting a second live
Owlside on the live journal, the live settings and the same API bill. The live
app's own windows open from its menu bar item, on the copy `make run-live`
already started; the debug panel opens there and from Settings > Advanced only once it
is turned on in that pane. `--record [<dir>]` chooses where model calls go,
`--time-scale <n>` and `--advance-clock <interval>` set a replay's clock,
`--replay-latency immediate` answers a replay's calls at once,
`--settings <path>` chooses the settings a replay starts from (see [Iterating
without the network](docs/replay.md)), and `--control <dir>` serves the end-to-end harness's
control API (see [The control API](docs/e2e.md#the-control-api)), with `--hermetic` and `--show-windows`
shaping such a launch (see [Hermetic runs](docs/e2e.md#hermetic-runs)).
Where a replay keeps its own files is not an argument: it makes a directory for
itself and says which on the line it writes as it starts.

## Rules

- **Replay, never a live call.** Build, test and verify against recorded
  fixtures: `make run`, the tests and the end-to-end harness all replay, with
  no key and no spend. `make run-live` and `make record` are the only targets
  that spend API credits, and each refuses to start without `SPEND=1`; a
  recording is deliberate: a change that bumps the prompt version in
  `Prompts.swift` or adds a call kind re-records the committed fixtures in the
  same change (see
  [The committed fixtures](docs/replay.md#the-committed-fixtures)).
- **The end-to-end harness, never hand-written driving.** Check the running
  app with `scripts/e2e/athina-e2e`, called bare. A change's evidence runs the
  API tier for anything in Owlside's own windows, and the real-screen tier only
  for a change to the menu bar item, toast dismissal, the Settings links or
  sensing (see [End-to-end harness](docs/e2e.md)).
- **Google's Swift style.** `make format` applies it and `make lint` must
  pass; [Code style](docs/code-style.md) lists the rules the linter cannot see.
- **Apple's Human Interface Guidelines**, as
  [Design conventions](docs/design.md) applies them.
- **Approved images come from CI, never from a Mac** (below).
- **Generated files are regenerated, never edited**: the app icon, the menu
  bar mark and the README icon come from `make icons`.
- **A make recipe stays one line**; logic beyond one command goes in a script
  in `scripts/`.
- **[Conventional Commits](#conventional-commits)** for every commit and
  pull request title.
- **No em dash** anywhere in the repository; use a plain dash.

## Conventional Commits

Every commit and every pull request title follows
[Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/#specification),
strictly:

- **The header** is `type(scope)!: description`, all lowercase up to the
  colon, with one space after it; the scope and the `!` are optional.
- **`feat`** is only a new feature of the Owlside app, and **`fix`** only a
  bug fix in the app. Everything else takes `build`, `chore`, `ci`, `docs`,
  `perf`, `refactor`, `revert`, `style` or `test`: a new test harness or
  scenario is `test`, developer tooling is `build` or `chore`.
- **A scope**, when given, is a noun naming one section of the codebase,
  such as `e2e`, `ci`, `settings`, `debug-panel`, `consent`, `replay`,
  `history`, `menu`, `snapshots` or `release`; never the app's name,
  `owlside`, or its earlier names, `athina` and `mentor`. A change that
  spans the app has no scope.
- **A breaking change**, such as removing or changing behaviour a person
  relies on, carries `!` before the colon and a `BREAKING CHANGE: ...`
  footer saying what breaks.
- **A revert** is `revert: ...` and names the commits it reverts in a
  `Refs: <sha>, ...` footer.
- **The pull request title** becomes the squash commit's subject on main,
  since the repository squashes under the pull request title (a repository
  setting the owner keeps, not a file), so it follows the same rules, and
  `pr-title`, a required check, fails a title that does not or that uses the
  scope `owlside`, `athina` or `mentor`. The squash commit's body is
  free-form under the spec, whatever GitHub fills it with; a breaking
  change's footer goes at its end.

For example `feat(history): search past suggestions`,
`fix(consent): keep Allow enabled after a relaunch`,
`test(e2e): cover the Talk back field`, `ci: cache the Swift build`, and
`refactor!: drop the Mentor data move`, whose body ends with
`BREAKING CHANGE: a journal from before the rename is no longer moved`.

## How a change reaches main

1. **Before the push**, `make check` runs `make lint`, `make test` and
   `make snapshots`, which draws the UI smoke set on this Mac at HEAD and at
   main and reports every screen the change altered, added or removed.
   Local validation never runs the full `snapshots` gate, the checkpoint gate
   or `make snapshots-approve`, which only CI proves, nor the Xcode project steps.
2. **On the pull request**, CI runs gates 1 and 2 on every push, draft or
   ready, and a newer push cancels the run still going: `lint`, `pr-title`,
   which also checks every edit of the title, and `test`, which compiles the
   package and its tests and runs only the test targets the change can
   affect. They are the three checks the `main` ruleset requires, meant to
   finish within five minutes; `budget` reports how long they took. A pull
   request that changes only documentation runs `lint` and `pr-title` alone
   (see [Docs-only pull requests](docs/ci.md#docs-only-pull-requests)), and a
   stack's layers run the same as any other pull request (see [Stacked pull
   requests](docs/ci.md#stacked-pull-requests)).
3. **An intended UI change**: run the full suite on the branch (`gh workflow
   run ci.yml --ref <branch>`), read each image report, then `make
   snapshots-approve` takes the `snapshots` baselines, the smoke references
   and the e2e checkpoints from that run of HEAD, all or none, naming any it
   is missing. Commit the images with the change. Approve only a drift the
   change meant.
4. **Merge** once the required checks pass: `gh pr merge --squash <number>`,
   or `--auto --squash` to merge as soon as they do. Squash is the only
   merge the ruleset allows. There is no merge queue.
5. **On main**, every push runs the full suite (gate 3): `test-e2e`,
   `snapshots-smoke` and the `snapshots` shards with the rest, and records
   each commit it passed, from which alone a version is released. When it
   fails, the "Main is red" issue says so, and the fix is the next pull
   request (see [Gate 3: everything on main
   works](docs/ci.md#gate-3-everything-on-main-works)).

[Continuous integration](docs/ci.md) has the detail, and
[Testing](docs/testing.md) says what each layer proves.
