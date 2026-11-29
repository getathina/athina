import AppKit
import AthinaCore
import KeyboardShortcuts
import SwiftUI

/// Records a keyboard shortcut: KeyboardShortcuts' own recorder, bound to a
/// stored `HotKey`.
///
/// Click it and press the new combination, or press Escape to cancel. The
/// global shortcuts are held off while it records, so pressing one records
/// it. Delete or its clear button removes the shortcut. A combination in
/// `conflicts`, or one with a key a global shortcut cannot hold, is refused
/// beside the recorder: it keeps what it had and `refusal` says why, for the
/// pane to show under its label. KeyboardShortcuts itself refuses, with its
/// own alert, a combination the system or the app's menu uses, or one without
/// Control, Option, or Command that is not a function key.
struct ShortcutRecorder: NSViewRepresentable {
  /// What the shortcut is for, which VoiceOver reads as the control's label.
  let title: String
  /// The control's accessibility identifier, which end-to-end scenarios find
  /// it by.
  let identifier: String
  @Binding var hotKey: HotKey?
  /// Why the last combination pressed was refused, with what to do instead;
  /// nil once one is recorded or the shortcut is cleared.
  @Binding var refusal: String?
  var conflicts: [HotKey] = []
  /// Why a combination in `conflicts` is refused, with what to do instead.
  var conflictNote = "This combination is already in use. Choose another."

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  func makeNSView(context: Context) -> KeyboardShortcuts.RecorderCocoa {
    let coordinator = context.coordinator
    let recorder = KeyboardShortcuts.RecorderCocoa(shortcut: hotKey?.shortcut) { shortcut in
      coordinator.recorded(shortcut)
    }
    recorder.setAccessibilityLabel(title)
    recorder.setAccessibilityIdentifier(identifier)
    coordinator.recorder = recorder
    return recorder
  }

  func updateNSView(_ recorder: KeyboardShortcuts.RecorderCocoa, context: Context) {
    context.coordinator.parent = self
    recorder.setAccessibilityLabel(title)
    let shortcut = hotKey?.shortcut
    if recorder.shortcut != shortcut {
      recorder.shortcut = shortcut
    }
  }

  /// Takes what the recorder records into the binding, or refuses it.
  @MainActor
  final class Coordinator {
    var parent: ShortcutRecorder
    /// The recorder, so a refused combination can be taken back out of it.
    weak var recorder: KeyboardShortcuts.RecorderCocoa?

    init(_ parent: ShortcutRecorder) {
      self.parent = parent
    }

    func recorded(_ shortcut: KeyboardShortcuts.Shortcut?) {
      guard let shortcut else {
        parent.hotKey = nil
        parent.refusal = nil
        return
      }
      guard let key = HotKey(shortcut) else {
        refuse("This combination has a key a shortcut can't use. Choose another.")
        return
      }
      if parent.conflicts.contains(key) {
        refuse(parent.conflictNote)
        return
      }
      parent.hotKey = key
      parent.refusal = nil
      announce("\(parent.title) set to \(shortcut)")
    }

    /// Puts back what the recorder had, since it has already taken the
    /// combination, and says why beside it.
    private func refuse(_ reason: String) {
      recorder?.shortcut = parent.hotKey?.shortcut
      parent.refusal = reason
      announce(reason)
    }

    private func announce(_ text: String) {
      NSAccessibility.post(
        element: NSApp as Any,
        notification: .announcementRequested,
        userInfo: [
          .announcement: text,
          .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ]
      )
    }
  }
}
