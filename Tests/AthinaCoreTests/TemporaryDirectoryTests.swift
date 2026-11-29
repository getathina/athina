import Foundation
import TestSupport
import Testing

@Suite struct TemporaryDirectoryTests {
  private struct Failure: Error {}

  /// The directory a scope handed its test.
  private actor Seen {
    var url: URL?
    func record(_ url: URL) { self.url = url }
  }

  @Test(.temporaryDirectory) func eachTestGetsAnEmptyDirectoryOfItsOwn() throws {
    let url = TemporaryDirectory.url
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
    #expect(url.path.hasPrefix(FileManager.default.temporaryDirectory.path))
  }

  @Test func theDirectoryAndWhatIsInItAreRemovedWhenTheTestEnds() async throws {
    let seen = Seen()
    try await TemporaryDirectory().provideScope(for: Test.current!, testCase: nil) {
      let url = TemporaryDirectory.url
      try Data("written".utf8).write(to: url.appendingPathComponent("file"))
      await seen.record(url)
    }
    let url = try #require(await seen.url)
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test func theDirectoryIsRemovedWhenTheTestFails() async throws {
    let seen = Seen()
    await #expect(throws: Failure.self) {
      try await TemporaryDirectory().provideScope(for: Test.current!, testCase: nil) {
        await seen.record(TemporaryDirectory.url)
        throw Failure()
      }
    }
    let url = try #require(await seen.url)
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }
}
