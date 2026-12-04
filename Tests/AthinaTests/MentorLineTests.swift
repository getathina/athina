import AthinaCore
import Foundation
import Testing

@testable import Athina

/// The menu's spend line, which says in plain words when Athina is asking
/// less often to stay under the hourly cap.
@MainActor
struct MentorLineTests {
  @Test func aSlowedCadenceSaysAthinaIsWaitingLongerToStayUnderTheLimit() {
    let state = Self.state(multiplier: 1.22)
    #expect(
      state.mentorLine
        == "Little Owl: $0.183 of $1.00 this hour via Anthropic and TypeSafe, waiting 1.2x longer to stay under the limit"
    )
  }

  @Test func anUnslowedCadenceSaysNothingAboutWaiting() {
    let state = Self.state(multiplier: 1)
    #expect(state.mentorLine == "Little Owl: $0.183 of $1.00 this hour via Anthropic and TypeSafe")
  }

  static func state(multiplier: Double) -> AppState {
    let state = AppState(sampleWithSettings: SensingSettings())
    state.mentorStatus.availability = .ready
    state.mentorStatus.spendThisHour = 0.183
    state.mentorStatus.cadenceMultiplier = multiplier
    return state
  }
}
