import AthinaCore
import ComposableArchitecture

/// A hermetic run's keyboard shortcuts, which the control API's `hotkey`
/// presses, so none is registered with the system, where it would take the
/// combination from every other app.
///
/// They reach the app through `HotKeysClient.onEvent`, as the system's do,
/// and each is handled before the call that reports it returns.
@MainActor
public final class ScriptedHotKeys {
  private var handle: (@MainActor @Sendable (HotKeysClient.Event) -> Void)?

  /// Creates keys nobody handles yet.
  public init() {}

  /// Reports `event`, returning once it is handled, or at once when nobody
  /// handles the keys.
  public func send(_ event: HotKeysClient.Event) {
    handle?(event)
  }

  func onEvent(_ handle: @escaping @MainActor @Sendable (HotKeysClient.Event) -> Void) {
    self.handle = handle
  }
}

extension HotKeysClient {
  /// The live value of a hermetic run: `keys` are what is pressed, and a
  /// combination counts as registered when it is set and usable.
  ///
  /// None is registered, so letting go of every one does nothing: the control
  /// API goes on standing in for them.
  public static func scripted(_ keys: ScriptedHotKeys) -> HotKeysClient {
    HotKeysClient(
      onEvent: { keys.onEvent($0) },
      register: { hotKey, _ in hotKey?.isUsable == true },
      unregisterAll: {}
    )
  }
}
