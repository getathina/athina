# Replay fixtures

Recorded model calls that `ReplayClaudeClient` serves in the loop tests and in
`make run`. See docs/replay.md for the format and the rules.

The set is current at prompt version 11. It was recorded live on 2026-11-29 in
`make record` sessions from a staged scenario and nothing else.

- **The scene.** The two documents in `scenario/` were open in TextEdit, each window filling the
  1728 by 1117 point built-in display from its top left corner. Their text was enlarged through
  Format > Font > Bigger to 20 points, so TextEdit marks both windows Edited, which the
  recognized text shows. The script's first line was wrapped after "terminal", as
  `scripts/e2e/lib/harness.sh` (`stage_scenario_documents`) stages it, so a replay staged by the
  harness puts the script where the model saw it.
- **The journal and exclusions.** Each session started on an empty journal, with every other
  app excluded: Athina itself, the terminal and the system's prompt windows included.
- **The models.**
  - Triage and the TypeSafe Test Connection ran on TypeSafe's Jev 1.14.
  - The mentor tier, and with it the follow-up, ran on Claude Sonnet 5 at medium effort.
  - The understanding refresh and the provider's Test Connection ran on Claude Haiku 4.5, the
    cheapest model offered for each.
- **The settings.** For the session, the mentor tier's minimum interval was at its highest, the
  refresh interval at its lowest (five minutes of active use), and the idle threshold an hour.
- **Driving.** The session was driven without keystrokes:
  - windows were raised through the accessibility API;
  - the follow-up was typed into the debug panel's Talk back field;
  - Test Connection was pressed in Settings > Models, once under Model provider and once under
    First look.

Every file was read, text and screenshot, before it was committed.

The understanding refresh comes from a second, short session. It started on an empty journal
with only reading-notes.txt in front, so its request writes the first record rather than
rewriting one. Its active use was ended by switching to Finder, an excluded app, and back, so
its recent events list those switches. Its answer reads them as the user looking for reference
material.

| File | Kind | Model | Moment | Answer |
| --- | --- | --- | --- | --- |
| `20261129T104149.494Z-test-53c15e45.json` | test | Jev 1.14 | Settings > Models > First look > Test Connection | greeting, 0.99 |
| `20261129T104155.066Z-test-31ab22d7.json` | test | Claude Haiku 4.5 | Settings > Models > Model provider > Test Connection | OK |
| `20261129T105134.114Z-triage-d8e30c16.json` | triage | Jev 1.14 | reading-notes.txt in front at launch | not worth a look, 0.14 (sign: consuming) |
| `20261129T105203.182Z-triage-39a69537.json` | triage | Jev 1.14 | switch to cleanup-script.txt | worth a look, 0.92 (sign: risky step) |
| `20261129T105203.315Z-mentor-287bd145.json` | mentor | Claude Sonnet 5, medium effort | the same moment, with the screenshot and no understanding yet | risk, confidence 0.95, with a region on `rm -rf $BUILD_ROOT/*`; the first understanding |
| `20261129T105223.175Z-followUp-8d69d4a4.json` | followUp | Claude Sonnet 5, medium effort | "which line do you mean, and what should I change it to", typed into Talk back | names the line, gives the guard and the quoted replacement |
| `20261129T105236.689Z-triage-09318824.json` | triage | Jev 1.14 | switch back to reading-notes.txt, with the understanding | not worth a look, 0.62 (sign: consuming) |
| `20261129T152012.833Z-understanding-52c917fa.json` | understanding | Claude Haiku 4.5 | periodic refresh, after five minutes of active use with no mentor call | a first understanding with two goals |

The kept recordings cost an estimated $0.0251.
