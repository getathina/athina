import AppKit
import AthinaCore
import SwiftUI

/// The Advanced pane: tools for looking inside Athina, off until the person
/// turns them on, as Safari's Advanced pane offers its features for web
/// developers, then the timing and tuning of capture (`CaptureSections`).
///
/// Turned on, the debug panel opens from here and from the menu bar menu's
/// Debug Panel command, as Safari's switch adds its Develop menu
/// (`DebugPanelAccess`).
struct AdvancedSettings: View {
  @Environment(AppState.self)
  private var state

  @Environment(\.dismissWindow)
  private var dismissWindow

  var body: some View {
    Form {
      SettingsSaveFailureSection()
      TroubleshootingSection()
      CaptureSections()
    }
    // Turned off, the panel goes too, so it is never left open with
    // nothing in the app that would have opened it.
    .onChange(of: state.settings.showDebugPanel) { _, enabled in
      if !enabled { dismissWindow(id: WindowID.debug) }
    }
  }
}

/// The debug panel's switch, and the button that opens it once it is on.
struct TroubleshootingSection: View {
  @Environment(AppState.self)
  private var state

  @Environment(\.openWindow)
  private var openWindow

  var body: some View {
    @Bindable var state = state
    Section(
      content: {
        Toggle(isOn: $state.settings.showDebugPanel) {
          Text("Enable debug panel")
          Text(
            """
            A window for troubleshooting Owlside: the latest screenshot and the text read from \
            it, each question put to a model and why, and what Owlside understands you to be \
            working toward.
            """
          )
        }
        .accessibilityIdentifier("advanced.enableDebugPanel")
        HStack {
          Spacer()
          Button("Open Debug Panel") {
            AppActivation.request()
            openWindow(id: WindowID.debug)
          }
          .disabled(!state.settings.showDebugPanel)
          .accessibilityIdentifier("advanced.openDebugPanel")
        }
      },
      header: {
        Text("Troubleshooting")
      }
    )
  }
}
