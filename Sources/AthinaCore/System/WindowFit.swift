import CoreGraphics

/// How tall a window's content is drawn, so the whole window stays on its
/// screen.
///
/// macOS keeps a window's title bar on the screen and lets its bottom run off,
/// and it never shrinks a window that takes its size from its content. On a
/// small or scaled display, or with the Dock showing, the bottom of a tall
/// window would be out of reach: the buttons that end a Setup page, the last
/// rows of a Settings pane. So content keeps its own height while the window
/// fits, and takes the room the screen leaves once it does not, scrolling the
/// rest. Pure, so the rule is proven on numbers.
public enum WindowFit {
  /// The least height content is drawn at, however little room a screen
  /// leaves, so it never collapses to nothing.
  public static let minimumHeight: CGFloat = 200

  /// The height to draw content at whose own height is `ideal`.
  ///
  /// - Parameters:
  ///   - ideal: The content's own height.
  ///   - room: The height the window's screen leaves for the content: its
  ///     visible frame, less the menu bar and the Dock, less what the window
  ///     draws around the content, such as its title bar, toolbar and a footer
  ///     that stays in view. Nil when it is not known, as for a window not yet
  ///     on a screen and for a render, which no display holds.
  /// - Returns: `ideal` while it fits or the room is not known; otherwise the
  ///   room, but never less than `minimumHeight` nor more than `ideal`.
  public static func height(ideal: CGFloat, room: CGFloat?) -> CGFloat {
    guard let room, room < ideal else { return ideal }
    return max(room, min(ideal, minimumHeight))
  }
}
