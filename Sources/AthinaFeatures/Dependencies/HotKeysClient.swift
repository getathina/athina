import AthinaCore
import ComposableArchitecture

/// Athina's global keyboard shortcuts: registering each, and the call their
/// presses and releases come by.
///
/// The app's live value registers them with the system. A hermetic run's
/// registers nothing there and hears the keys the control API presses
/// (`ScriptedHotKeys`). A test gives its own, and one that gives none fails on
/// the first use.
@DependencyClient
public struct HotKeysClient: Sendable {
  /// One registration each.
  public enum Slot: CaseIterable, Sendable {
    /// Pausing and resuming watching.
    case pause
    /// Talking back, for as long as it is held.
    case pushToTalk
  }

  /// One shortcut going down or coming up.
  public enum Event: Equatable, Sendable {
    /// The slot's combination went down.
    case pressed(Slot)
    /// The slot's combination came up.
    case released(Slot)
  }

  /// Installs what handles every press and release, replacing any before it.
  ///
  /// It is called in the turn a key is reported, before the call that reports
  /// it returns. It is a call rather than a stream, which would hand each key
  /// over some turns later, pausing included.
  public var onEvent:
    @MainActor @Sendable (_ handle: @escaping @MainActor @Sendable (Event) -> Void) -> Void

  /// Registers the combination for the slot, replacing any previous one, with
  /// nil unregistering it; false when pressing it would never reach Athina.
  public var register: @MainActor @Sendable (_ hotKey: HotKey?, _ slot: Slot) -> Bool = {
    _,
    _ in false
  }

  /// Lets go of every combination.
  public var unregisterAll: @MainActor @Sendable () -> Void
}

extension HotKeysClient: TestDependencyKey {
  /// Fails the test on the first use.
  public static let testValue = HotKeysClient()
}

extension DependencyValues {
  /// The global keyboard shortcuts (`HotKeysClient`).
  public var hotKeys: HotKeysClient {
    get { self[HotKeysClient.self] }
    set { self[HotKeysClient.self] = newValue }
  }
}
