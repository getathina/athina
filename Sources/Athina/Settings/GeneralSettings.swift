import AppKit
import AthinaCore
import SwiftUI

/// The General pane: whether Athina offers suggestions at all, and talking
/// back.
///
/// How suggestions are shown, what they are about and the kinds turned off
/// with Never for This are in the Little Owl pane.
struct GeneralSettings: View {
  @Environment(AppState.self)
  private var state

  var body: some View {
    @Bindable var state = state
    Form {
      SettingsSaveFailureSection()
      Section {
        Toggle(isOn: $state.settings.mentor.enabled) {
          Text("Offer suggestions")
          Text(
            "Athina points out a more helpful way to do what you are doing when it notices one."
          )
        }
      }

      VoiceSection()
    }
  }
}

// MARK: - Talk back

/// Talking back: the hotkey and what it needs on this Mac.
struct VoiceSection: View {
  @Environment(AppState.self)
  private var state

  @Environment(\.openWindow)
  private var openWindow

  @State private var refusal: String?

  var body: some View {
    @Bindable var state = state
    Section(
      content: {
        LabeledContent(
          content: {
            ShortcutRecorder(
              title: "Talk-back shortcut",
              identifier: "voice.talkBackShortcut",
              hotKey: $state.settings.mentor.pushToTalkHotKey,
              refusal: $refusal,
              conflicts: [state.settings.pauseShortcut].compactMap { $0 },
              conflictNote: "This combination is already the pause shortcut. Choose another."
            )
          },
          label: {
            Text("Talk-back shortcut")
            if let refusal {
              StatusLabel(refusal, kind: .warning)
            } else if state.isRunning,
              let key = state.settings.mentor.pushToTalkHotKey,
              !state.pushToTalkRegistered
            {
              StatusLabel(ShortcutProblem.sentence(for: key), kind: .warning)
            } else {
              Text("Hold it and speak, then let go to send.")
            }
          }
        )
        LabeledContent("Language") {
          Group {
            switch state.speechAvailability {
            case .available(let locale):
              StatusLabel("Available for \(locale)", kind: .success)
            case .unavailable(let reason):
              StatusLabel(reason, kind: .warning)
            }
          }
          .accessibilityIdentifier("settings.general.speechLanguage")
        }
        ForEach(Permission.optional) { permission in
          LabeledContent(permission.title) {
            PermissionBadge(granted: state.permissions.isGranted(permission))
          }
        }
        if !state.permissions.voiceGranted {
          HStack {
            Spacer()
            Button("Show Permissions…") { state.perform(.openPermissions) }
          }
        }
      },
      header: {
        Text("Talk back")
      },
      footer: {
        Text(
          """
          Hold the shortcut and say “tell me more,” “not now,” or “never for this” to \
          answer a suggestion, or ask a question about it and the answer appears in the \
          suggestion. Audio and transcripts stay on this Mac. Only your question, the \
          suggestion, and the text of the screen it was made from are sent, to \
          \(state.settings.mentor.provider.name).
          """
        )
        .mustRead()
      }
    )
  }
}
