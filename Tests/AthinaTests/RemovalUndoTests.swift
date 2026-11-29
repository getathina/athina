import AthinaCore
import Foundation
import SwiftUI
import Testing

@testable import Athina

/// How long the row that offers Undo stays under a Settings list after a
/// removal, on a clock that moves only when a test moves it.
@MainActor
struct RemovalUndoTests {
  @Test func theUndoRowGoesOnceItsTimeIsUp() async {
    let removal = RemovalUnderTest(assistiveTechnology: false)
    await removal.removeFirst()
    await removal.wait(RemovalUndo<String>.shownFor)
    #expect(removal.undo.last == nil)
  }

  /// With VoiceOver or Switch Control on, the row waits to be used however
  /// long it takes to reach, and goes once its time is up with neither on.
  @Test func theUndoRowWaitsWhileVoiceOverOrSwitchControlIsOn() async {
    let removal = RemovalUnderTest(assistiveTechnology: true)
    await removal.removeFirst()
    for _ in 0..<3 {
      await removal.wait(RemovalUndo<String>.shownFor)
      #expect(removal.undo.last?.name == "Keychain Access")
    }
    removal.flags.assistiveTechnology = false
    await removal.wait(RemovalUndo<String>.shownFor)
    #expect(removal.undo.last == nil)
  }

  /// Undo still puts the item back after the row has waited.
  @Test func undoFromTheRowThatWaitedPutsTheItemBack() async {
    let removal = RemovalUnderTest(assistiveTechnology: true)
    await removal.removeFirst()
    await removal.wait(RemovalUndo<String>.shownFor * 2)
    removal.undo.undo(into: removal.binding)
    #expect(removal.list.items == ["Keychain Access", "1Password"])
    #expect(removal.undo.last == nil)
  }
}

/// A list, the removals that act on it, and whether an assistive technology
/// is on, which the test changes.
@MainActor
private final class RemovalUnderTest {
  final class Items { var items = ["Keychain Access", "1Password"] }
  final class Flags {
    var assistiveTechnology: Bool
    init(_ on: Bool) { assistiveTechnology = on }
  }

  let clock = AdjustableClock(startingAt: Date(timeIntervalSince1970: 800_000_000))
  let list = Items()
  let flags: Flags
  let undo: RemovalUndo<String>

  init(assistiveTechnology: Bool) {
    let flags = Flags(assistiveTechnology)
    self.flags = flags
    undo = RemovalUndo(assistiveTechnologyIsRunning: { flags.assistiveTechnology })
  }

  var binding: Binding<[String]> {
    let list = list
    return Binding(get: { list.items }, set: { list.items = $0 })
  }

  func removeFirst() async {
    undo.remove(at: 0, named: "Keychain Access", from: binding, clock: clock, undoManager: nil)
    #expect(list.items == ["1Password"])
    await clock.waitForSleepers()
  }

  /// Moves the clock on by `duration` and lets the row's timer act on it.
  func wait(_ duration: Duration) async {
    clock.advance(by: duration)
    for _ in 0..<200 { await Task.yield() }
  }
}
