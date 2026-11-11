import Foundation

/// Which variant of Athina's mark the menu bar shows, and the pure function
/// that decides it.
///
/// The menu bar's mark is one drawing, the Gaze of `Resources/Mark/AthinaGaze.svg`:
/// two eyes drawn as one line. Every variant keeps that outline and the same
/// width and changes only the eyes, so the modes read as one family rather
/// than as six different icons, and so the item never shifts the menu bar's
/// other extras sideways when Athina's state changes.
///
/// Two signals already carried elsewhere decide the variant, and this function
/// is the only place they are combined: `SensingMode` says what the pipeline is
/// doing, and `MentorStatus.Availability` says whether the mentor tier can
/// advise about it. Neither is changed here.
public enum MenuBarMark: String, CaseIterable, Sendable {
  /// Sensing, and the mentor can advise: the resting state.
  case watching
  /// Sensing is on, but the user has been away from the keyboard.
  case idle
  /// The user stopped Athina, it has not started, or it has not been
  /// allowed to watch: nothing is being captured.
  case paused
  /// The frontmost app is one the user excluded.
  case excluded
  /// Athina cannot work until the user does something: grant a permission,
  /// or paste an API key.
  case needsSomething
  /// Athina is sensing but is not advising for now: it is off in Settings,
  /// or the hourly spend cap has been reached and will roll over.
  case held

  /// The mark for a sensing mode and the mentor's availability.
  ///
  /// The sensing mode decides first, because a mode that is not watching is
  /// the more important thing to say: nothing is being captured at all.
  /// Availability only distinguishes the three watching modes from each
  /// other. While calls are replayed there is no live availability to
  /// report, so a replay reads as plain watching; a recording makes real
  /// calls, so its availability is the live one and is shown as such.
  public static func resolve(
    mode: SensingMode,
    availability: MentorStatus.Availability,
    offline: Bool
  ) -> MenuBarMark {
    switch mode {
    case .waitingForPermissions: return .needsSomething
    case .excluded: return .excluded
    case .paused, .stopped, .waitingForConsent: return .paused
    case .idle: return .idle
    case .watching, .screenOnly, .accessibilityOnly:
      guard !offline else { return .watching }
      switch availability {
      // The mode catches up with a withdrawal a moment later; the mark
      // never says watching once consent is gone.
      case .noConsent: return .paused
      case .ready: return .watching
      case .noAPIKey, .noTriageKey: return .needsSomething
      case .disabled, .capReached: return .held
      }
    }
  }
}
