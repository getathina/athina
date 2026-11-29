/// One look at the menu bar's status items, as the API tier's hermetic watch makes it
/// (docs/e2e.md "Hermetic runs"): every running app's items read through accessibility, the
/// app under test's apart.
public struct BarLook: Equatable, Sendable {
  /// What reading one app's items in the bar gave.
  public enum Read: Equatable, Sendable {
    /// The app's items in the bar, 0 when it has none there or did not answer in time.
    case items(Int)
    /// Accessibility refused the read, as it refuses every read by a process macOS does not
    /// trust for it.
    case refused
  }

  /// The app under test's items in the bar.
  public let ours: Int
  /// Every app's items in the bar, the app under test's among them.
  public let all: Int
  /// Whether the look could not be made: every read in it was refused.
  ///
  /// Every read by a reader macOS does not trust is refused, so what such a look counted says
  /// nothing about the bar. One app refusing a read of its own items does not blind the look,
  /// whose other reads still count.
  public let failed: Bool

  /// The look made of reading the app under test, `ours`, and every other running app, `others`.
  public init(ours: Read, others: [Read]) {
    let reads = [ours] + others
    failed = reads.allSatisfy { $0 == .refused }
    self.ours = Self.items(ours)
    all = reads.reduce(0) { $0 + Self.items($1) }
  }

  /// The look as `hermetic-bar.log` keeps it: `failed`, or the app under test's items and
  /// every app's.
  public var logged: String { failed ? "failed" : "\(ours) \(all)" }

  private static func items(_ read: Read) -> Int {
    if case .items(let count) = read { return count }
    return 0
  }
}
