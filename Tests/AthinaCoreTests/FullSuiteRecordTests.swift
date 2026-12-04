import Foundation
import TestSupport
import Testing

/// scripts/full-suite-record.sh, the record of which commits main's full suite
/// passed, from which alone a version is released (docs/ci.md "Releases only from
/// green commits").
///
/// Checked against a scratch remote, with a blob standing in for a commit, so no
/// commit is made, and with a stand-in for gh that answers as GitHub would about
/// the suite's runs.
@Suite(.temporaryDirectory) struct FullSuiteRecordTests {
  private var directory: URL { TemporaryDirectory.url }
  private var clone: URL { directory.appendingPathComponent("clone") }
  private var remote: URL { directory.appendingPathComponent("remote.git") }

  /// Git run in the scratch directory with nothing of the session's Git setup.
  @discardableResult
  private func git(_ arguments: [String], in place: URL? = nil) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = place ?? directory
    var variables = ProcessInfo.processInfo.environment
    for (name, value) in ScriptRun.isolatedGit(home: directory) { variables[name] = value }
    process.environment = variables
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = Pipe()
    try process.run()
    let printed = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0, "git \(arguments.joined(separator: " "))")
    return String(decoding: printed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A scratch clone and remote, and an object in the clone to record.
  private func object() throws -> String {
    try git(["init", "-q", "--bare", remote.path])
    try git(["init", "-q", clone.path])
    let blob = clone.appendingPathComponent("blob")
    try Data("a commit stands here\n".utf8).write(to: blob)
    return try git(["hash-object", "-w", "blob"], in: clone)
  }

  /// A stand-in for gh that prints `runs`, as `gh run list --jq` would print the
  /// suite's runs of the commit, one "<status> <conclusion>" a line.
  private func gh(answering runs: [String]) throws -> URL {
    let bin = directory.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let gh = bin.appendingPathComponent("gh")
    let lines = runs.map { "echo '\($0)'" }.joined(separator: "\n")
    try Data("#!/bin/sh\n\(lines)\n".utf8).write(to: gh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    return bin
  }

  private func record(
    _ arguments: [String],
    environment: [String: String?] = [:]
  ) throws -> ScriptRun {
    var variables = ScriptRun.isolatedGit(home: directory)
    for (name, value) in environment { variables[name] = value }
    return try ScriptRun(
      "full-suite-record.sh",
      ["--remote", remote.path] + arguments,
      in: clone,
      environment: variables
    )
  }

  @Test func aCommitHasNoRecordUntilOneIsAdded() throws {
    let sha = try object()
    #expect(try record(["check", sha]).status == 1)
    #expect(try record(["add", sha]).status == 0)
    #expect(try record(["check", sha]).status == 0)
    #expect(
      try git(["for-each-ref", "--format=%(objectname) %(refname)"], in: remote)
        == "\(sha) refs/full-suite-passed/\(sha)"
    )
  }

  /// A rerun of the suite records the same pass again.
  @Test func addingTwiceIsFine() throws {
    let sha = try object()
    #expect(try record(["add", sha]).status == 0)
    #expect(try record(["add", sha]).status == 0)
  }

  @Test func aRemoteItCannotReadIsAnError() throws {
    let sha = try object()
    let run = try ScriptRun(
      "full-suite-record.sh",
      ["--remote", directory.appendingPathComponent("nowhere.git").path, "check", sha],
      in: clone,
      environment: ScriptRun.isolatedGit(home: directory)
    )
    #expect(run.status == 2)
  }

  @Test(arguments: ["main", "abc123", String(repeating: "g", count: 40)])
  func onlyAFullCommitIdIsTaken(_ sha: String) throws {
    _ = try object()
    #expect(try record(["check", sha]).status == 2)
  }

  @Test func waitingSucceedsOnceTheRecordIsThere() throws {
    let sha = try object()
    #expect(try record(["add", sha]).status == 0)
    let bin = try gh(answering: [])
    let run = try record(["wait", sha], environment: ["PATH": "\(bin.path):/usr/bin:/bin"])
    #expect(run.status == 0)
  }

  /// A suite that finished without passing ends the wait at once: the version
  /// is not released from that commit.
  @Test func waitingFailsWhenTheSuiteFailedTheCommit() throws {
    let sha = try object()
    let bin = try gh(answering: ["completed failure"])
    let run = try record(["wait", sha], environment: ["PATH": "\(bin.path):/usr/bin:/bin"])
    #expect(run.status == 1)
    #expect(run.errors.contains("failed \(sha)"))
  }

  @Test func waitingFailsWhenTheSuiteNeverRanTheCommit() throws {
    let sha = try object()
    let bin = try gh(answering: [])
    let run = try record(
      ["wait", sha],
      environment: ["PATH": "\(bin.path):/usr/bin:/bin", "FULL_SUITE_START_MINUTES": "0"]
    )
    #expect(run.status == 1)
    #expect(run.errors.contains("never ran"))
  }

  /// A suite still running is waited for, until the limit.
  @Test func waitingGivesUpAtItsLimit() throws {
    let sha = try object()
    let bin = try gh(answering: ["in_progress ", "completed failure"])
    let run = try record(
      ["wait", sha],
      environment: ["PATH": "\(bin.path):/usr/bin:/bin", "FULL_SUITE_WAIT_MINUTES": "0"]
    )
    #expect(run.status == 1)
    #expect(run.errors.contains("had not passed"))
  }
}
