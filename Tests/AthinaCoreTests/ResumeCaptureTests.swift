import Foundation
import Testing

@testable import AthinaCore

/// Sensing back from a pause, from idle or from an excluded app captures once
/// focus has settled, as after a switch, however long it was away.
///
/// Every time is in seconds since the run started, on the test clock.
@Suite(.timeLimit(.minutes(1)))
struct ResumeCaptureTests {
  typealias Kept = SensingRun.Kept

  @Test func theFirstCaptureAfterAPauseWaitsForFocusToSettle() async throws {
    let run = try await SensingRun()
    await run.launch()
    await run.advance(to: 1)
    await run.turn { await run.loop.setPaused(true) }
    // Paused for longer than the floor interval.
    await run.advance(to: 20)
    run.input.type()
    await run.turn { await run.loop.setPaused(false) }
    await run.advance(to: 20.5)
    let kept = try await run.kept()
    #expect(
      kept == [
        Kept(at: 0.25, reason: .focusChange),
        Kept(at: 20.25, reason: .focusChange),
      ]
    )
    await run.end()
  }

  @Test func theFirstCaptureAfterIdleWaitsForFocusToSettle() async throws {
    let run = try await SensingRun { $0.idleThreshold = 10 }
    await run.launch()
    // Idle for longer than the floor interval, until the poll after the input.
    await run.advance(to: 14)
    run.input.type()
    await run.advance(to: 15)
    #expect(try await run.times(of: .idleEnd) == [14.25])
    let kept = try await run.kept()
    #expect(
      kept == [
        Kept(at: 0.25, reason: .focusChange),
        Kept(at: 5.25, reason: .floor),
        Kept(at: 14.5, reason: .focusChange),
      ]
    )
    await run.end()
  }

  @Test func theFirstCaptureAfterAnExcludedAppWaitsForFocusToSettle() async throws {
    let run = try await SensingRun()
    await run.launch()
    await run.advance(to: 1)
    await run.turn { await run.focus.activate(.vault) }
    // In the excluded app for longer than the floor interval.
    await run.advance(to: 8)
    await run.turn { await run.focus.activate(.editor) }
    await run.advance(to: 8.5)
    let kept = try await run.kept()
    #expect(
      kept == [
        Kept(at: 0.25, reason: .focusChange),
        Kept(at: 8.25, reason: .focusChange),
      ]
    )
    await run.end()
  }

  @Test func theFirstCaptureAfterTypingInAnExcludedAppWaitsForFocusToSettle() async throws {
    let run = try await SensingRun()
    await run.launch()
    await run.advance(to: 1)
    await run.turn { await run.focus.activate(.vault) }
    await run.advance(to: 3)
    run.input.type()
    // The typing has long settled when the excluded app gives way on its
    // own, with no input.
    await run.advance(to: 6)
    await run.turn { await run.focus.activate(.editor) }
    await run.advance(to: 6.5)
    let kept = try await run.kept()
    #expect(
      kept == [
        Kept(at: 0.25, reason: .focusChange),
        Kept(at: 6.25, reason: .focusChange),
      ]
    )
    await run.end()
  }

  @Test func theFirstCaptureAfterIdleWaitsForFocusToSettleWhenItsInputHasSettled() async throws {
    let run = try await SensingRun { $0.idleThreshold = 10 }
    await run.launch()
    await run.advance(to: 12.5)
    // One input that has settled by the poll after it, which ends idle.
    run.input.type()
    await run.advance(to: 15)
    #expect(try await run.times(of: .idleEnd) == [14.25])
    let kept = try await run.kept()
    #expect(
      kept == [
        Kept(at: 0.25, reason: .focusChange),
        Kept(at: 5.25, reason: .floor),
        Kept(at: 14.5, reason: .focusChange),
      ]
    )
    await run.end()
  }

  @Test(arguments: [false, true])
  func theFirstCaptureAfterAPauseWaitsForFocusToSettleUnderShorterDelays(
    typedWhilePaused: Bool
  ) async throws {
    let run = try await SensingRun {
      $0.focusSettleDelay = 2
      $0.floorInterval = 1
      $0.inputSettleDelay = 0.1
    }
    await run.launch()
    await run.advance(to: 3.5)
    await run.turn { await run.loop.setPaused(true) }
    await run.advance(to: 10)
    if typedWhilePaused { run.input.setLastEvent(at: 8) }
    await run.turn { await run.loop.setPaused(false) }
    await run.advance(to: 12.5)
    // Neither the floor nor the input captures before focus has settled.
    let kept = try await run.kept().filter { $0.at >= 9 }
    #expect(kept == [Kept(at: 12, reason: .focusChange)])
    await run.end()
  }
}
