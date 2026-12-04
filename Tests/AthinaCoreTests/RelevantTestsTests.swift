import Foundation
import TestSupport
import Testing

/// scripts/relevant-tests.sh, which chooses the unit test targets CI's test check
/// runs on a pull request (docs/ci.md "Gate 2: this change works").
///
/// A target missing from its answer lets a change merge with a test that
/// would have failed unrun, so every target that depends on a changed one,
/// however far, is in it; a file it cannot place selects everything.
@Suite(.temporaryDirectory) struct RelevantTestsTests {
  /// A package as `swift package dump-package` describes it: a chain from Core
  /// through App to AppTests, a conditional edge, a test library with its own
  /// path, a target whose name begins another's, and a tool no test depends on.
  private static var manifest: [String: Any] {
    [
      "name": "sample",
      "targets": [
        target("Core", dependencies: [product("GRDB")]),
        target("CoreKit"),
        target("Control", dependencies: [byName("Core")]),
        target(
          "App",
          type: "executable",
          dependencies: [byName("Core"), conditional("Control", trait: "ControlAPI")]
        ),
        target("Tool", type: "executable", dependencies: [byName("Core")]),
        target("Support", path: "Tests/Support"),
        target("Nested", path: "Sources/Core/Nested"),
        target("CoreTests", type: "test", dependencies: [byName("Core"), byName("Support")]),
        target("CoreKitTests", type: "test", dependencies: [byName("CoreKit")]),
        target("ControlTests", type: "test", dependencies: [byName("Control")]),
        target("AppTests", type: "test", dependencies: [byName("App")]),
        target("NestedTests", type: "test", dependencies: [byName("Nested")]),
      ],
    ]
  }

  private static func target(
    _ name: String,
    type: String = "regular",
    path: String? = nil,
    dependencies: [[String: Any]] = []
  ) -> [String: Any] {
    var target: [String: Any] = ["name": name, "type": type, "dependencies": dependencies]
    target["path"] = path ?? NSNull()
    return target
  }

  private static func byName(_ name: String) -> [String: Any] { ["byName": [name, NSNull()]] }

  private static func conditional(_ name: String, trait: String) -> [String: Any] {
    ["target": [name, ["platformNames": [String](), "traits": [trait]]]]
  }

  private static func product(_ name: String) -> [String: Any] {
    ["product": [name, "\(name).swift", NSNull(), NSNull()]]
  }

  /// The answer for a change to `paths`, on the sample package.
  private func select(
    _ paths: [String],
    manifest: Any = RelevantTestsTests.manifest
  ) throws
    -> ScriptRun
  {
    let file = TemporaryDirectory.url.appendingPathComponent("manifest.json")
    try JSONSerialization.data(withJSONObject: manifest).write(to: file)
    return try ScriptRun(
      "relevant-tests.sh",
      ["--manifest", file.path, "-"],
      input: paths.joined(separator: "\n")
    )
  }

  private func selected(_ paths: [String]) throws -> String {
    let run = try select(paths)
    #expect(run.status == 0, "\(run.errors)")
    return run.output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Core reaches CoreTests directly, ControlTests through Control, and
  /// AppTests through App and through the conditional edge to Control.
  @Test func aChangeSelectsEveryTestTargetThatDependsOnItHoweverFar() throws {
    #expect(try selected(["Sources/Core/Model.swift"]) == "AppTests ControlTests CoreTests")
  }

  @Test func aConditionalDependencyCounts() throws {
    #expect(try selected(["Sources/Control/Server.swift"]) == "AppTests ControlTests")
  }

  @Test func aTestTargetsOwnChangeSelectsIt() throws {
    #expect(try selected(["Tests/AppTests/AppTests.swift"]) == "AppTests")
    #expect(try selected(["Tests/CoreTests/Fixtures/a.json"]) == "CoreTests")
  }

  @Test func aTargetWithItsOwnPathIsFoundThere() throws {
    #expect(try selected(["Tests/Support/Directory.swift"]) == "CoreTests")
  }

  /// A target inside another's directory owns its files, and a name that
  /// begins another's never matches it.
  @Test func theDeepestDirectoryOwnsAFile() throws {
    #expect(try selected(["Sources/Core/Nested/Leaf.swift"]) == "NestedTests")
    #expect(try selected(["Sources/CoreKit/Kit.swift"]) == "CoreKitTests")
  }

  @Test func aTargetNoTestReachesSelectsNone() throws {
    #expect(try selected(["Sources/Tool/main.swift"]) == "none")
  }

  @Test func documentationSelectsNothing() throws {
    #expect(try selected(["docs/ci.md", "CONTRIBUTING.md"]) == "none")
    #expect(try selected(["docs/ci.md", "Sources/CoreKit/Kit.swift"]) == "CoreKitTests")
  }

  /// Tests read scripts, workflows, resources and approved images as they
  /// run, so a file outside every target selects everything.
  @Test(arguments: [
    "scripts/test.sh", ".github/workflows/ci.yml", "Package.swift", "Resources/Info.plist",
    "Tests/quarantine.json", "Tests/Snapshots/menu-light.png", "README.md", "Sources/stray.swift",
  ])
  func aFileOutsideEveryTargetSelectsAll(_ path: String) throws {
    #expect(try selected(["Sources/Tool/main.swift", path]) == "all")
  }

  @Test func noChangeSelectsAll() throws {
    #expect(try selected([]) == "all")
  }

  @Test func aPackageItCannotReadIsAnError() throws {
    #expect(try select(["Sources/Core/Model.swift"], manifest: ["targets": "none"]).status == 2)
  }
}
