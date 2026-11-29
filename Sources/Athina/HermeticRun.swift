import AppKit
import AthinaCore
import SwiftUI
import UniformTypeIdentifiers

/// Brings Athina forward for a window the person asked for.
///
/// Every such request goes through here, never `NSApp.activate()` directly,
/// so a hermetic run (`ControlMode.isHermetic`, docs/e2e.md "Hermetic runs") never
/// takes the front from whoever is using the Mac.
@MainActor
enum AppActivation {
  static func request() {
    guard !AppState.shared.controlMode.isHermetic else { return }
    NSApp.activate()
  }
}

extension View {
  /// The system's file chooser for one application, on the Applications
  /// folder with `confirmation` as its button, while `isPresented` is true;
  /// `onChoose` gets the app picked.
  ///
  /// Every file chooser goes through here, never `fileImporter` directly, so
  /// a hermetic run (docs/e2e.md "Hermetic runs") never shows the system's,
  /// which would show the Mac's own folders: its chooser shows nothing, and
  /// the control API's `choose-file` picks in it.
  func applicationChooser(
    isPresented: Binding<Bool>,
    confirmation: LocalizedStringKey,
    onChoose: @escaping (URL) -> Void
  ) -> some View {
    modifier(
      ApplicationChooser(isPresented: isPresented, confirmation: confirmation, onChoose: onChoose)
    )
  }
}

private struct ApplicationChooser: ViewModifier {
  @Environment(AppState.self)
  private var state

  @Binding var isPresented: Bool
  let confirmation: LocalizedStringKey
  let onChoose: (URL) -> Void

  func body(content: Content) -> some View {
    if state.controlMode.isHermetic {
      content.onChange(of: isPresented) { _, presented in
        guard presented else { return }
        state.openScriptedFileChooser { url in
          isPresented = false
          onChoose(url)
        }
      }
    } else {
      content
        .fileImporter(isPresented: $isPresented, allowedContentTypes: [.application]) { result in
          if case .success(let url) = result { onChoose(url) }
        }
        .fileDialogDefaultDirectory(
          FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        )
        .fileDialogConfirmationLabel(confirmation)
    }
  }
}
