import Foundation

/// What Delete Everything did, as Settings > Privacy says it beside the
/// button.
///
/// Pure, so what the person is told is proven on values.
public enum JournalClearOutcome: Equatable, Sendable {
  /// Everything Athina had kept was deleted.
  case cleared
  /// Nothing was deleted, since the journal never opened this launch, with
  /// why it did not.
  case notOpen(String)
  /// The journal could not be cleared, with the code's own text: nothing, or
  /// not all of it, was deleted.
  case failed(String)

  /// Whether everything was deleted.
  public var deletedEverything: Bool { self == .cleared }

  /// What the person is told beside the button, and VoiceOver as it appears.
  public var sentence: String {
    switch self {
    case .cleared:
      "Everything Owlside had kept was deleted."
    case .notOpen:
      """
      Nothing was deleted, since Owlside could not open what it keeps on this Mac. Quit and \
      reopen Owlside, then try again.
      """
    case .failed:
      "Owlside could not delete everything it has kept. Try again."
    }
  }

  /// The code's own text, for the tooltip and the log; nil when everything
  /// was deleted.
  public var detail: String? {
    switch self {
    case .cleared: nil
    case .notOpen(let reason), .failed(let reason): reason
    }
  }
}
