import Foundation
import TestSupport
import Testing

/// scripts/failure-issue.sh, which puts a failure on main in front of whoever is on
/// duty: the full suite's "Main is red" and the nightly's issue (docs/ci.md "Gate 3:
/// everything on main works").
///
/// One issue per title, commented on while it is open, so a run of failures is one
/// thread rather than a pile; checked with a stand-in for gh that answers the issue
/// list and writes down what it was asked to do.
@Suite(.temporaryDirectory) struct FailureIssueTests {
  private var directory: URL { TemporaryDirectory.url }
  private var calls: URL { directory.appendingPathComponent("calls") }

  /// Reports a failure with gh answering `openIssues` for the open issues.
  private func report(openIssues: String, listFails: Bool = false) throws -> ScriptRun {
    let bin = directory.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let gh = bin.appendingPathComponent("gh")
    let script = """
      #!/bin/sh
      printf '%s\\n' "$*" >> "\(calls.path)"
      if [ "$1 $2" = "issue list" ]; then
        \(listFails ? "exit 1" : "")
        cat <<'EOF'
      \(openIssues)
      EOF
      fi
      """
    try Data(script.utf8).write(to: gh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    return try ScriptRun(
      "failure-issue.sh",
      ["Main is red", "The full suite failed at abc.", "Fix forward."],
      environment: ["PATH": "\(bin.path):\(path)"]
    )
  }

  /// Every gh command line, in the order asked.
  private func asked() throws -> String {
    try String(contentsOf: calls, encoding: .utf8)
  }

  /// An open issue whose title only begins with the one wanted does not count.
  @Test func withNoOpenIssueItOpensOne() throws {
    let run = try report(openIssues: #"[{"number": 7, "title": "Main is red, again"}]"#)
    #expect(run.status == 0)
    let asked = try asked()
    #expect(
      asked.contains(
        "issue create --title Main is red --body The full suite failed at abc.\n\nFix forward.\n"
      )
    )
    #expect(!asked.contains("issue comment"))
  }

  @Test func withTheIssueOpenItComments() throws {
    let run = try report(openIssues: #"[{"number": 12, "title": "Main is red"}]"#)
    #expect(run.status == 0)
    let asked = try asked()
    #expect(asked.hasSuffix("issue comment 12 --body The full suite failed at abc.\n"))
    #expect(!asked.contains("issue create"))
  }

  @Test func whenGitHubCannotBeAskedItFails() throws {
    #expect(try report(openIssues: "[]", listFails: true).status == 2)
  }
}
