import Foundation
import TestSupport
import Testing

/// scripts/install-hooks.sh, `make hooks`, which installs the opt-in pre-commit
/// hook that runs gate 1 (docs/ci.md "Gate 1: the code follows the rules").
///
/// Always in a scratch repository, with none of the session's Git setup, and
/// only once its hooks are known to be inside it, so no test ever installs a
/// hook anywhere else.
@Suite(.temporaryDirectory) struct InstallHooksTests {
  private var directory: URL { TemporaryDirectory.url }
  private var repository: URL { directory.appendingPathComponent("repository") }
  private var hook: URL { repository.appendingPathComponent(".git/hooks/pre-commit") }

  /// A scratch repository whose hooks Git looks for in its own `.git/hooks`.
  private func scratchRepository() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["init", "-q", repository.path]
    process.currentDirectoryURL = directory
    var variables = ProcessInfo.processInfo.environment
    for (name, value) in ScriptRun.isolatedGit(home: directory) { variables[name] = value }
    process.environment = variables
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)

    let hooks = try ScriptRun(
      "install-hooks.sh",
      ["--where"],
      in: repository,
      environment: ScriptRun.isolatedGit(home: directory)
    )
    let installsIn = URL(
      fileURLWithPath: hooks.output.trimmingCharacters(in: .whitespacesAndNewlines)
    )
    try #require(
      installsIn.resolvingSymlinksInPath().path
        == hook.deletingLastPathComponent().resolvingSymlinksInPath().path
    )
  }

  private func install() throws -> ScriptRun {
    try ScriptRun(
      "install-hooks.sh",
      in: repository,
      environment: ScriptRun.isolatedGit(home: directory)
    )
  }

  @Test func itInstallsAHookThatRunsGateOne() throws {
    try scratchRepository()
    #expect(try install().status == 0)
    let text = try String(contentsOf: hook, encoding: .utf8)
    #expect(text.contains("# Installed by make hooks (scripts/install-hooks.sh)."))
    #expect(text.contains("exec scripts/pre-commit.sh"))
    #expect(FileManager.default.isExecutableFile(atPath: hook.path))
  }

  @Test func installingAgainRewritesItsOwnHook() throws {
    try scratchRepository()
    #expect(try install().status == 0)
    #expect(try install().status == 0)
  }

  @Test func aHookOfYourOwnIsLeftAsItIs() throws {
    try scratchRepository()
    try FileManager.default.createDirectory(
      at: hook.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data("#!/bin/sh\necho mine\n".utf8).write(to: hook)
    #expect(try install().status == 1)
    #expect(try String(contentsOf: hook, encoding: .utf8) == "#!/bin/sh\necho mine\n")
  }

  @Test func outsideARepositoryItInstallsNothing() throws {
    let run = try ScriptRun(
      "install-hooks.sh",
      in: directory,
      environment: ScriptRun.isolatedGit(home: directory)
    )
    #expect(run.status == 2)
  }
}
