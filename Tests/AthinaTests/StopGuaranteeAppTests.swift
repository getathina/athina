import AthinaCore
import Foundation
import Testing

@testable import Athina

/// What the app shows after Pause, a withdrawal and Delete Everything, through
/// its own code, with a stand-in for the microphone on the test clock.
@MainActor
struct StopGuaranteeAppTests {
  /// What stops a suggestion from going on screen.
  enum Stop: CaseIterable, Sendable {
    case pause
    case withdrawal
  }

  @Test func deleteEverythingTakesDownTheToastAndEndsTheRecording() async throws {
    let talk = try TalkBack(toastUp: true)
    await talk.press()
    talk.expect(recording: true, listening: true)
    #expect(talk.state.toast.suggestion?.id == talk.first.id)

    await talk.state.clearJournal()
    await talk.settle()

    #expect(talk.state.activeSuggestion == nil)
    #expect(talk.state.toast.suggestion == nil)
    talk.expect(recording: false, listening: false)
    await talk.release()
    await talk.wait(3702)
    talk.expect(recording: false, listening: false)
    #expect(talk.state.lastTranscript == nil)
  }

  /// With no journal open, Delete Everything deletes nothing, and says so
  /// rather than showing what a deletion would.
  @Test func deleteEverythingWithNoJournalOpenSaysNothingWasDeleted() async throws {
    let talk = try TalkBack()

    let outcome = await talk.state.clearJournal()

    #expect(outcome == .notOpen("the journal is not open"))
    #expect(!outcome.deletedEverything)
    #expect(!talk.state.latestFrameCleared)
  }

  @Test(arguments: Stop.allCases)
  func aSuggestionThatArrivesAfterTheStopIsNotShown(stop: Stop) async throws {
    let talk = try TalkBack()
    switch stop {
    case .pause: talk.state.togglePause()
    case .withdrawal: talk.state.settings.withdrawConsent(at: talk.clock.date)
    }
    await talk.settle()

    talk.state.handle(.suggestion(talk.suggestion(2)))
    await talk.settle()

    #expect(talk.state.activeSuggestion == nil)
    #expect(talk.state.toast.suggestion == nil)
  }
}
