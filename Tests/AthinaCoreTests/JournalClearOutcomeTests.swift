import Foundation
import Testing

@testable import AthinaCore

/// What Settings > Privacy says beside Delete Everything for each thing it can
/// do.
@Suite struct JournalClearOutcomeTests {
  @Test func deletingEverythingSaysSo() {
    let outcome = JournalClearOutcome.cleared
    #expect(outcome.deletedEverything)
    #expect(outcome.sentence == "Everything Owlside had kept was deleted.")
    #expect(outcome.detail == nil)
  }

  /// With no journal open, nothing is deleted, and the person is told so and
  /// what to do, with why it did not open kept for the tooltip.
  @Test func noJournalOpenSaysNothingWasDeleted() {
    let reason = "Could not open the journal at /tmp/journal.sqlite: SQLite error 14"
    let outcome = JournalClearOutcome.notOpen(reason)
    #expect(!outcome.deletedEverything)
    #expect(
      outcome.sentence
        == """
        Nothing was deleted, since Owlside could not open what it keeps on this Mac. Quit and \
        reopen Owlside, then try again.
        """
    )
    #expect(outcome.detail == reason)
  }

  /// A clear that fails may have deleted nothing or only part, so the person
  /// is told not everything was deleted and to try again, with the code's
  /// own text kept for the tooltip.
  @Test func aClearThatFailsSaysNotEverythingWasDeleted() {
    let reason = "SQLite error 10: disk I/O error"
    let outcome = JournalClearOutcome.failed(reason)
    #expect(!outcome.deletedEverything)
    #expect(outcome.sentence == "Owlside could not delete everything it has kept. Try again.")
    #expect(outcome.detail == reason)
  }
}
