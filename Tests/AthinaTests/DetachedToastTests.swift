import AthinaCore
import Foundation
import Testing

@testable import Athina

/// A detached state's toast answered at the toast, as its buttons answer it:
/// the app hears of it as it does in a running one.
@MainActor
struct DetachedToastTests {
  /// Not Now on the toast takes it down, snoozes its app and category, and
  /// says so in a note, as the app does with the toast's Not Now.
  @Test func notNowAtTheToastReachesTheApp() throws {
    let suggestion = try #require(SampleSuggestions.make(now: Snapshots.referenceDate).first)
    let state = AppState(sampleWithSettings: SensingSettings())
    state.journaledSuggestions = [suggestion]
    state.showLastSuggestion()
    #expect(state.activeSuggestion?.id == suggestion.id)

    state.features.send(.toast(.answerButtonTapped(.notNow)))

    #expect(state.activeSuggestion == nil)
    #expect(state.settings.mentor.snoozes.map(\.appName) == [suggestion.appName])
    let note = try #require(state.consequence(of: .notNow, for: suggestion))
    #expect(state.features.toast.note?.text == note)
  }
}
