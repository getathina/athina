import AthinaCore
import AthinaFeatures
import ComposableArchitecture
import Testing

/// The keyboard shortcuts as a client, through a hermetic run's scripted keys:
/// nothing is registered with the system.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HotKeysClientTests {
  @Test func aKeyIsHandledBeforeTheCallThatReportsItReturns() {
    let keys = ScriptedHotKeys()
    let client = HotKeysClient.scripted(keys)
    let handled = LockIsolated<[HotKeysClient.Event]>([])
    client.onEvent { event in handled.withValue { $0.append(event) } }

    var reported: [HotKeysClient.Event] = []
    for slot in [HotKeysClient.Slot.pushToTalk, .pause] {
      for event in [HotKeysClient.Event.pressed(slot), .released(slot)] {
        keys.send(event)
        reported.append(event)
        #expect(handled.value == reported, "handled by the time the report returns")
      }
    }
  }

  @Test func aKeyGoesToWhatWasInstalledLast() {
    let keys = ScriptedHotKeys()
    keys.send(.pressed(.pause))

    let client = HotKeysClient.scripted(keys)
    let first = LockIsolated<[HotKeysClient.Event]>([])
    let last = LockIsolated<[HotKeysClient.Event]>([])
    client.onEvent { event in first.withValue { $0.append(event) } }
    client.onEvent { event in last.withValue { $0.append(event) } }
    keys.send(.pressed(.pushToTalk))
    #expect(first.value.isEmpty)
    #expect(last.value == [.pressed(.pushToTalk)], "and nothing from before either was installed")
  }

  @Test(arguments: HotKeysClient.Slot.allCases)
  func aScriptedShortcutIsRegisteredWhenItIsSetAndUsable(slot: HotKeysClient.Slot) {
    let client = HotKeysClient.scripted(ScriptedHotKeys())
    #expect(client.register(HotKey.defaultPause, slot))
    #expect(!client.register(nil, slot))
    #expect(!client.register(HotKey(keyCode: 35, modifiers: [.shift]), slot))
  }

  @Test func shortcutsATestDidNotGiveFail() {
    withKnownIssue {
      _ = HotKeysClient.testValue.register(HotKey.defaultPause, .pause)
    }
  }
}
