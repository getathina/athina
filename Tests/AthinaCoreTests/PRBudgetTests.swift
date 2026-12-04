import Foundation
import TestSupport
import Testing

/// scripts/pr-budget.sh, which reports how long a pull request's required checks
/// took against gate 2's five minutes (docs/ci.md "Gate 2: this change works").
///
/// It only reports: over the budget it warns, naming the part that took
/// longest, and still exits 0, so a slow pull request is visible, never red.
@Suite(.temporaryDirectory) struct PRBudgetTests {
  /// A job as GitHub's jobs answer has it, its times in seconds after `start`.
  private func job(
    _ name: String,
    created: Int,
    started: Int,
    steps: [(String, Int)],
    conclusion: String = "success"
  ) -> [String: Any] {
    var at = started
    let timedSteps: [[String: Any]] = steps.map { step in
      defer { at += step.1 }
      return ["name": step.0, "started_at": time(at), "completed_at": time(at + step.1)]
    }
    return [
      "name": name, "conclusion": conclusion, "created_at": time(created),
      "started_at": time(started), "completed_at": time(at), "steps": timedSteps,
    ]
  }

  private func time(_ seconds: Int) -> String {
    let formatter = ISO8601DateFormatter()
    return formatter.string(from: Date(timeIntervalSince1970: 1_800_000_000 + Double(seconds)))
  }

  private func report(_ jobs: [[String: Any]], checks: [String] = []) throws -> ScriptRun {
    let run = TemporaryDirectory.url.appendingPathComponent("run.json")
    let answer = TemporaryDirectory.url.appendingPathComponent("jobs.json")
    try JSONSerialization.data(withJSONObject: ["run_started_at": time(0)]).write(to: run)
    try JSONSerialization.data(withJSONObject: ["jobs": jobs]).write(to: answer)
    return try ScriptRun("pr-budget.sh", [run.path, answer.path] + checks)
  }

  @Test func withinTheBudgetItReportsWithoutAWarning() throws {
    let run = try report([
      job("lint", created: 5, started: 10, steps: [("Lint", 40)]),
      job("test", created: 15, started: 30, steps: [("Compile", 120), ("Test", 40)]),
    ])
    #expect(run.status == 0)
    #expect(run.output.contains("| `test` | 0m15s | 2m40s | 3m10s |"))
    #expect(run.output.contains("finished 3m10s after the run started, within the 5-minute budget"))
    #expect(!run.output.contains("::warning"))
  }

  /// The warning names the one part that took longest, here the wait for a runner.
  @Test func overTheBudgetItWarnsNamingTheLargestPartAndStillPasses() throws {
    let run = try report([
      job("lint", created: 5, started: 10, steps: [("Lint", 40)]),
      job("test", created: 15, started: 255, steps: [("Compile", 90), ("Test", 30)]),
    ])
    #expect(run.status == 0)
    #expect(run.output.contains("1m15s over the 5-minute budget"))
    #expect(
      run.output.contains(
        "::warning title=Over the 5-minute budget::The required checks finished 6m15s after the run started; the largest part was test waiting for a runner (4m00s)."
      )
    )
  }

  @Test func theLargestPartCanBeAStep() throws {
    let run = try report([
      job(
        "test",
        created: 0,
        started: 10,
        steps: [("Compile the package and its tests", 280), ("Test", 30)]
      )
    ])
    #expect(
      run.output.contains("the largest part was test: Compile the package and its tests (4m40s)")
    )
  }

  /// A skipped check, such as test on a docs-only pull request, and a job the
  /// budget does not cover, are left out.
  @Test func onlyTheRequiredChecksThatRanCount() throws {
    let run = try report([
      job("lint", created: 0, started: 5, steps: [("Lint", 50)]),
      job("test", created: 0, started: 5, steps: [("Test", 900)], conclusion: "skipped"),
      job("changes", created: 0, started: 5, steps: [("Classify", 900)]),
    ])
    #expect(!run.output.contains("`test`"))
    #expect(!run.output.contains("`changes`"))
    #expect(run.output.contains("finished 0m55s after the run started, within the 5-minute budget"))
  }

  @Test func theChecksCanBeNamed() throws {
    let run = try report(
      [job("test-e2e", created: 0, started: 5, steps: [("Run", 60)])],
      checks: ["test-e2e"]
    )
    #expect(run.output.contains("| `test-e2e` |"))
  }

  @Test func anAnswerItCannotReadIsAnError() throws {
    let run = TemporaryDirectory.url.appendingPathComponent("run.json")
    try Data("not json".utf8).write(to: run)
    #expect(try ScriptRun("pr-budget.sh", [run.path, run.path]).status == 2)
  }
}
