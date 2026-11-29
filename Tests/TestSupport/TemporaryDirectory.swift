import Foundation
import Testing

/// A fresh, empty directory under the temporary directory for each test it
/// scopes, removed with everything in it when that test ends, passed or failed,
/// so a run of the tests leaves the temporary directory as it found it.
///
/// Give a suite or a test the `.temporaryDirectory` trait, then read
/// `TemporaryDirectory.url` anywhere the test runs, a suite's stored
/// properties and helpers included: the suite's instance is made inside the
/// test's scope. Each case of a parameterized test gets its own directory.
public struct TemporaryDirectory: SuiteTrait, TestTrait, TestScoping {
  @TaskLocal private static var current: URL?

  /// The directory of the test running now.
  ///
  /// Reading it outside a test with the `.temporaryDirectory` trait is a
  /// mistake in the test, so it stops the run there.
  public static var url: URL {
    guard let current else {
      preconditionFailure(
        "TemporaryDirectory.url is read outside a test with the .temporaryDirectory trait"
      )
    }
    return current
  }

  /// The trait, which `.temporaryDirectory` spells in a test's traits.
  public init() {}

  /// Every test in a suite with the trait, nested suites included, gets its own directory.
  public var isRecursive: Bool { true }

  /// Makes the directory, runs the test with it as `url`, then removes it.
  public func provideScope(
    for test: Test,
    testCase: Test.Case?,
    performing function: @Sendable () async throws -> Void
  ) async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "athina-tests-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try await Self.$current.withValue(url) { try await function() }
  }
}

extension Trait where Self == TemporaryDirectory {
  /// A fresh directory for each test, removed when it ends (`TemporaryDirectory`).
  public static var temporaryDirectory: Self { TemporaryDirectory() }
}
