import Foundation

/// A run of one of the repository's shell scripts, as the CI scripts' tests make
/// it: through bash, with what it printed and how it exited.
struct ScriptRun {
  /// The repository, which holds `scripts/`.
  static let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AthinaCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // the repository

  /// How the script exited.
  let status: Int32
  /// What it printed on standard output.
  let output: String
  /// What it printed on standard error.
  let errors: String

  /// Runs `scripts/<script>` with `arguments` and `input` on its standard input,
  /// in `directory` (the repository by default), with this process's environment
  /// changed by `environment`, where a nil value removes the variable.
  init(
    _ script: String,
    _ arguments: [String] = [],
    input: String = "",
    in directory: URL = ScriptRun.repository,
    environment: [String: String?] = [:]
  ) throws {
    let errorsFile = FileManager.default.temporaryDirectory.appendingPathComponent(
      "script-errors-\(UUID().uuidString)"
    )
    FileManager.default.createFile(atPath: errorsFile.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: errorsFile) }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments =
      [Self.repository.appendingPathComponent("scripts/\(script)").path] + arguments
    process.currentDirectoryURL = directory
    var variables = ProcessInfo.processInfo.environment
    for (name, value) in environment { variables[name] = value }
    process.environment = variables
    let inputPipe = Pipe()
    let outputPipe = Pipe()
    process.standardInput = inputPipe
    process.standardOutput = outputPipe
    process.standardError = try FileHandle(forWritingTo: errorsFile)
    try process.run()
    inputPipe.fileHandleForWriting.write(Data(input.utf8))
    try inputPipe.fileHandleForWriting.close()
    let printed = outputPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    status = process.terminationStatus
    output = String(decoding: printed, as: UTF8.self)
    errors = String(decoding: try Data(contentsOf: errorsFile), as: UTF8.self)
  }

  /// This process's environment with no Git variable, `HOME` set to `home` and
  /// the system configuration off, so Git in a scratch repository reads only
  /// that repository's own configuration, whatever the session around the
  /// tests has set.
  static func isolatedGit(home: URL) -> [String: String?] {
    var environment: [String: String?] = [:]
    for name in ProcessInfo.processInfo.environment.keys where name.hasPrefix("GIT_") {
      environment[name] = .some(nil)
    }
    environment["HOME"] = home.path
    environment["XDG_CONFIG_HOME"] = home.path
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    return environment
  }
}
