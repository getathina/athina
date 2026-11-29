import AppKit
import AthinaCore
import SwiftUI

extension EnvironmentValues {
  /// The height the screen leaves for the content of the window a view is in
  /// (`WindowFit`), or nil when the view is not held to a screen: before its
  /// window is on one, and in a render, whose window no display holds.
  @Entry var windowRoom: CGFloat? = nil
}

extension View {
  /// Gives the views inside `windowRoom`, the room their window's screen
  /// leaves them, and keeps it current as the window moves to another screen
  /// or the screens change.
  func readsWindowRoom() -> some View {
    modifier(WindowRoomReading())
  }
}

private struct WindowRoomReading: ViewModifier {
  @State private var room: CGFloat?

  func body(content: Content) -> some View {
    content
      .environment(\.windowRoom, room)
      .background(WindowRoomReader { room = $0 })
  }
}

/// Reads the room from the window it is in: the height of its screen's
/// visible frame, less the menu bar and the Dock, less what the window draws
/// around its content, its title bar and toolbar.
private struct WindowRoomReader: NSViewRepresentable {
  let report: @MainActor (CGFloat?) -> Void

  func makeNSView(context: Context) -> ReaderView {
    ReaderView(report: report)
  }

  func updateNSView(_ view: ReaderView, context: Context) {
    view.report = report
  }

  final class ReaderView: NSView {
    var report: @MainActor (CGFloat?) -> Void
    private var reported: CGFloat??

    init(report: @escaping @MainActor (CGFloat?) -> Void) {
      self.report = report
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not used")
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      if let window {
        // Coming on screen, and a resize too, since the toolbar a window
        // gains once it is up changes how much it draws around its content.
        let changes = [
          NSWindow.didChangeScreenNotification,
          NSWindow.didChangeOcclusionStateNotification,
          NSWindow.didResizeNotification,
        ]
        for name in changes {
          center.addObserver(self, selector: #selector(measure), name: name, object: window)
        }
        center.addObserver(
          self,
          selector: #selector(measure),
          name: NSApplication.didChangeScreenParametersNotification,
          object: nil
        )
      }
      // Not while SwiftUI is still putting the view in its window.
      Task { @MainActor [weak self] in self?.measure() }
    }

    @objc private func measure() {
      var room: CGFloat?
      if let window, let screen = window.screen {
        let chrome = window.frame.height - window.contentLayoutRect.height
        room = screen.visibleFrame.height - chrome
      }
      guard reported != .some(room) else { return }
      reported = .some(room)
      report(room)
    }
  }
}

/// A page at its own height, or scrolling in the room its window's screen
/// leaves once that is less (`WindowFit`), with the scroll bar shown as it
/// starts to scroll so the rest is seen to be there.
///
/// The page is always in the one scroll view, which has nothing to scroll
/// while the page fits, so the page keeps its identity, and whatever a person
/// typed into it, as it starts and stops scrolling.
struct RoomFittedPage<Content: View>: View {
  /// The height drawn beside the page in the same window that the room must
  /// also hold, such as a footer that stays in view.
  var reserved: CGFloat = 0
  @ViewBuilder let content: Content

  @Environment(\.windowRoom) private var room
  @Environment(\.displayScale) private var displayScale
  /// The page's own height, once it has been laid out.
  @State private var contentHeight: CGFloat?
  /// Where the scroll view's top falls in the window, which can be between
  /// two pixels when the window centres the page, as a render's does.
  @State private var top: CGFloat = 0

  var body: some View {
    let shown = contentHeight.map { WindowFit.height(ideal: $0, room: room.map { $0 - reserved }) }
    let scrolls = shown.map { $0 < contentHeight ?? 0 } ?? false
    ScrollView {
      content
        .onGeometryChange(
          for: CGFloat.self,
          of: { proxy in
            proxy.size.height
          },
          action: { height in
            contentHeight = height
          }
        )
        // The scroll view is put on whole pixels, which moves what it holds
        // by up to half a pixel; moved back, the page is drawn exactly where
        // it would be without one.
        .offset(y: top - (top * displayScale).rounded() / displayScale)
    }
    // A page that fits does not bounce either.
    .scrollBounceBehavior(.basedOnSize, axes: .vertical)
    .scrollIndicatorsFlash(trigger: scrolls)
    // As tall as the page until it is measured, so the window opens at the
    // size it keeps.
    .fixedSize(horizontal: false, vertical: shown == nil)
    .frame(height: shown)
    .onGeometryChange(
      for: CGFloat.self,
      of: { proxy in
        proxy.frame(in: .global).minY
      },
      action: { minY in
        top = minY
      }
    )
  }
}
