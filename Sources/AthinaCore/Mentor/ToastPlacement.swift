import CoreGraphics
import Foundation

/// Where the toast's panel goes on a screen, how long a note stays, and
/// whether a key press may take one down.
///
/// The toast opens under the menu bar at the top right of the screen. A
/// person may drag it off what it covers; from then until the next suggestion
/// it keeps the top edge and the horizontal place they gave it, growing and
/// shrinking downward from there as its content changes, rather than jumping
/// back over what they moved it off. Pure, so the rules are proven on
/// rectangles in AppKit's screen space (origin at the bottom left).
public enum ToastPlacement {
  /// The shortest time a note stays up.
  public static let minimumNoteDuration: TimeInterval = 4
  /// Words a person reads in a second, the pace a note's time on screen is set by.
  public static let wordsPerSecond: Double = 3

  /// The panel's frame for content of `size` on a screen whose visible frame
  /// is `visible`.
  ///
  /// Wherever it opens or was put, the toast is kept whole on the screen: one
  /// that would run past the bottom edge moves up, into its margin too, rather
  /// than hiding its buttons. One taller than the whole visible frame keeps its
  /// top under the menu bar, with its header and Close.
  ///
  /// - Parameters:
  ///   - size: The panel's size.
  ///   - visible: The screen's frame less the menu bar and the Dock.
  ///   - margin: The space kept from the visible frame's top and right edges
  ///     where the toast opens.
  ///   - movedTopLeft: The top-left corner the person dragged the panel to,
  ///     or nil when it has not been moved since the suggestion came.
  /// - Returns: The frame, in the visible frame's coordinates.
  public static func frame(
    size: CGSize,
    visible: CGRect,
    margin: CGFloat,
    movedTopLeft: CGPoint?
  ) -> CGRect {
    let place =
      movedTopLeft ?? CGPoint(x: visible.maxX - size.width - margin, y: visible.maxY - margin)
    let x = min(max(place.x, visible.minX), visible.maxX - size.width)
    let top = min(max(place.y, visible.minY + size.height), visible.maxY)
    return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
  }

  /// How long a note stays up: long enough to read it at `wordsPerSecond`,
  /// and never less than `minimumNoteDuration`.
  public static func noteDuration(for text: String) -> TimeInterval {
    let words = text.split(whereSeparator: \.isWhitespace).count
    return max(minimumNoteDuration, (Double(words) / wordsPerSecond).rounded(.up))
  }

  /// Whether a note that names a next step may notice a key going down to
  /// come down: only while Athina is allowed to watch and is watching (an
  /// active `SensingMode`), never before Allow, while paused, while an
  /// excluded app is in front, or in any other mode, where it is click-only.
  public static func noticesKeyPresses(in mode: SensingMode) -> Bool {
    mode.isActive
  }
}
