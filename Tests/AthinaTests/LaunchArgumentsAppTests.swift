import Foundation
import Testing

@testable import Athina

/// The app's own launch flags follow the rule every other flag does: another
/// flag after one is never its value.
@MainActor
struct LaunchArgumentsAppTests {
  @Test func openTakesTheWindowAfterIt() {
    #expect(LaunchArguments.openArgument(in: ["Athina", "--open", "debug"]) == "debug")
  }

  @Test func openFollowedByAnotherFlagOrNothingOpensNoWindow() {
    #expect(LaunchArguments.openArgument(in: ["Athina", "--open", "--replay", "dir"]) == nil)
    #expect(LaunchArguments.openArgument(in: ["Athina", "--open", ""]) == nil)
  }

  @Test func snapshotTakesTheDirectoryAfterIt() {
    #expect(
      Snapshots.requestedDirectory(in: ["Athina", "--snapshot", "/tmp/renders"])
        == URL(fileURLWithPath: "/tmp/renders", isDirectory: true)
    )
  }

  @Test func snapshotFollowedByAnotherFlagRendersNowhere() {
    #expect(Snapshots.requestedDirectory(in: ["Athina", "--snapshot", "--replay", "dir"]) == nil)
    #expect(Snapshots.requestedDirectory(in: ["Athina", "--snapshot", ""]) == nil)
  }
}
