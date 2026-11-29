import Foundation

/// What a launch's command line gives for one flag that takes a value.
///
/// Every launch flag is read through this one rule: the value is the argument
/// after the flag's first appearance, and an empty argument, or one that starts
/// with `--`, is never a value, since it is the next flag or nothing at all.
/// So `--snapshot --replay dir` gives `--snapshot` no value rather than a
/// directory named `--replay`.
public enum LaunchArgument: Equatable, Sendable {
  /// The flag is not on the command line.
  case absent
  /// The flag is there with no value after it.
  case missingValue
  /// The flag is there with this value after it.
  case given(String)

  /// Reads `flag` from `arguments`, a launch's command line.
  public init(_ flag: String, in arguments: [String]) {
    guard let index = arguments.firstIndex(of: flag) else {
      self = .absent
      return
    }
    guard index + 1 < arguments.count else {
      self = .missingValue
      return
    }
    let next = arguments[index + 1]
    self = next.isEmpty || next.hasPrefix("--") ? .missingValue : .given(next)
  }

  /// Whether the flag is on the command line, with or without a value.
  public var isPresent: Bool { self != .absent }

  /// The flag's value, or nil when it is absent or has none.
  public var value: String? {
    guard case .given(let value) = self else { return nil }
    return value
  }
}
