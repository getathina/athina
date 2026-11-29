import AthinaCore
import ComposableArchitecture

/// The app in front and its window, as a callout reads them each time it
/// checks that the spot is still where the model saw it.
///
/// The app's live value reads the workspace and the focus tracker. A test
/// gives its own, and one that gives none fails on the first use.
@DependencyClient
public struct FrontmostClient: Sendable {
  /// The process id of the frontmost app, or nil when there is none.
  public var processID: @MainActor @Sendable () -> Int32? = { nil }

  /// A fresh accessibility read of the frontmost window, or nil when there is
  /// none to read.
  public var focus: @MainActor @Sendable () async -> FocusContext? = { nil }
}

extension FrontmostClient: TestDependencyKey {
  /// Fails the test on the first use.
  public static let testValue = FrontmostClient()
}

extension DependencyValues {
  /// The app in front and its window (`FrontmostClient`).
  public var frontmost: FrontmostClient {
    get { self[FrontmostClient.self] }
    set { self[FrontmostClient.self] = newValue }
  }
}
