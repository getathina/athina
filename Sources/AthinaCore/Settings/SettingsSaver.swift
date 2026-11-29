import Foundation

/// Writes the settings to their file as they change, and says how each write
/// went.
///
/// A change to a consent answer is written at once, so a withdrawal holds from
/// the next launch on even if Athina quits a moment later. Any other change is
/// written once changes pause for `pause`, so typing in a field or dragging a
/// slider writes the file once rather than at every step.
@MainActor
public final class SettingsSaver {
  /// How long a change other than a consent answer waits for the next one
  /// before it is written.
  public static let pause: Duration = .milliseconds(300)

  /// Called after every write with the error it failed with, or with nil once
  /// one succeeds, so a failure can be said until a later write succeeds.
  public var onWrite: (((any Error)?) -> Void)?

  private let store: SettingsStore
  private let clock: any AthinaClock
  /// The settings last handed in, which the next change's consent answers are
  /// compared with.
  private var latest: SensingSettings
  private var waiting: Task<Void, Never>?

  /// A saver that writes to `store`, waiting on `clock`, starting from
  /// `settings`, the ones the launch began with.
  public init(
    store: SettingsStore,
    clock: any AthinaClock,
    startingFrom settings: SensingSettings
  ) {
    self.store = store
    self.clock = clock
    latest = settings
  }

  /// Writes `settings` in place of any write still waiting: at once when a
  /// consent answer changed, otherwise once changes pause.
  public func save(_ settings: SensingSettings) {
    let consentChanged = ModelProvider.allCases.contains {
      settings.consent(for: $0) != latest.consent(for: $0)
    }
    guard !consentChanged else {
      saveNow(settings)
      return
    }
    latest = settings
    waiting?.cancel()
    waiting = Task { [clock] in
      try? await clock.sleep(for: Self.pause)
      guard !Task.isCancelled else { return }
      self.write(settings)
    }
  }

  /// Writes `settings` now, in place of any write still waiting, as at quit.
  public func saveNow(_ settings: SensingSettings) {
    latest = settings
    waiting?.cancel()
    waiting = nil
    write(settings)
  }

  private func write(_ settings: SensingSettings) {
    do {
      try store.save(settings)
      onWrite?(nil)
    } catch {
      onWrite?(error)
    }
  }
}
