import Testing

@testable import AthinaCore

@Suite struct LaunchArgumentTests {
  @Test func aFlagIsReadWithTheArgumentAfterIt() {
    let arguments = ["Athina", "--replay", "fixtures", "--open", "settings:advanced"]
    #expect(LaunchArgument("--open", in: arguments) == .given("settings:advanced"))
    #expect(LaunchArgument("--replay", in: arguments).value == "fixtures")
    #expect(LaunchArgument("--settings", in: arguments) == .absent)
    #expect(!LaunchArgument("--settings", in: arguments).isPresent)
  }

  @Test func anotherFlagAnEmptyArgumentOrTheEndIsNeverAValue() {
    for arguments in [
      ["Athina", "--snapshot", "--replay", "fixtures"],
      ["Athina", "--snapshot", ""],
      ["Athina", "--snapshot"],
    ] {
      let argument = LaunchArgument("--snapshot", in: arguments)
      #expect(argument == .missingValue, "\(arguments)")
      #expect(argument.isPresent)
      #expect(argument.value == nil)
    }
  }

  @Test func aValueThatOnlyLooksLikeAShortOptionIsKept() {
    #expect(LaunchArgument("--time-scale", in: ["--time-scale", "-1"]) == .given("-1"))
  }

  @Test func onlyTheFirstAppearanceCounts() {
    let arguments = ["--open", "debug", "--open", "history"]
    #expect(LaunchArgument("--open", in: arguments) == .given("debug"))
  }
}
