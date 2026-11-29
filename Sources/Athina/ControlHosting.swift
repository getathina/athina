import AppKit
import AthinaCore
import CoreGraphics
import Foundation

#if ControlAPI
  import AthinaControl
  import AthinaControlProtocol
#endif

/// Whether this build carries the end-to-end harness's control API: only a
/// build with the ControlAPI package trait, which the development bundle turns
/// on and the release build never does (docs/e2e.md "The control API").
enum ControlAvailability {
  #if ControlAPI
    static let compiledIn = true
  #else
    static let compiledIn = false
  #endif
}

#if ControlAPI
  extension AppState: ControlHost {
    var controlSettings: ControlValue {
      guard let data = try? JSONEncoder().encode(settings),
        let value = try? JSONDecoder().decode(ControlValue.self, from: data)
      else { return .null }
      return value
    }

    /// Settled as `--snapshot` settles a window, and captured this run's one
    /// way; the last capture, marked unsettled, when no two in a row agree.
    func controlCapture(_ window: NSWindow) async throws -> ControlCapture {
      if let bitmap = try await Snapshots.settledCapture(of: window) {
        return ControlCapture(image: try bitmap.cgImage(), settled: true)
      }
      let hosting = window.contentView ?? NSView()
      for _ in 0..<8 {
        if let image = try await Snapshots.capture(window: window, hosting: hosting) {
          return ControlCapture(image: image, settled: false)
        }
        try await Task.sleep(until: .now + .milliseconds(150), clock: .continuous)
      }
      throw ControlCaptureError(window: window.title)
    }

    var controlMenu: MenuModel { menuModel }

    func controlPerform(_ command: MenuModel.Command) {
      perform(command)
    }

    func controlOutsideClick(at location: CGPoint) -> Bool {
      clickOutside(at: location)
    }

    func controlHotKeyRegistered(_ key: ControlHotKey) -> Bool {
      switch key {
      case .pause: hotKeyRegistered
      case .talkBack: pushToTalkRegistered
      }
    }

    func controlHotKey(_ key: ControlHotKey, isDown: Bool) {
      if isDown {
        hotKeyPressed(Self.slot(of: key))
      } else {
        hotKeyReleased(Self.slot(of: key))
      }
    }

    private static func slot(of key: ControlHotKey) -> HotKeyCenter.Slot {
      switch key {
      case .pause: .pause
      case .talkBack: .pushToTalk
      }
    }

    func controlHear(_ words: String) -> Bool {
      hear(words)
    }

    func controlObserve(_ scripted: ScriptedObservation) async -> ScriptedOutcome {
      await observe(scripted)
    }

    func controlSetIdle(_ idle: Bool) async -> Bool {
      await setScriptedIdle(idle)
    }

    func controlJournalRows(_ sql: String) async throws -> [[String]] {
      try await journalRows(sql)
    }

    func controlAdvanceClock(by seconds: TimeInterval) -> String? {
      if let refusal = advanceRefusal(by: seconds) { return refusal }
      advanceClock(by: seconds)
      return nil
    }

    var controlClock: (now: Date, movedAhead: TimeInterval) { (clock.date, clockMovedAhead) }

    func controlOpenLink(_ url: URL) -> Bool {
      SettingsPane.open(link: url)
    }

    var controlFileChooserIsUp: Bool { scriptedFileChooserIsUp }

    func controlChooseFile(_ url: URL) -> Bool {
      chooseFile(url)
    }
  }

  /// ScreenCaptureKit missed the window every time it was asked for it.
  struct ControlCaptureError: LocalizedError {
    let window: String
    var errorDescription: String? { "ScreenCaptureKit kept missing the window \"\(window)\"" }
  }
#endif
