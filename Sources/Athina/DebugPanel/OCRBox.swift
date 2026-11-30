import CoreGraphics
import SwiftUI

/// Where the debug panel draws a box around a block of recognized text: on whole pixels.
///
/// Scaled to fit the panel, a block's edges land anywhere, mostly between two pixels, and a
/// one-point outline there covers parts of two pixels, which the window server does not
/// rasterize the same way every time (#128). Each edge is moved out to the next pixel boundary,
/// so the box holds the whole recognized region, and the outline is the ring of whole pixels
/// just outside it, filled rather than stroked, so it has no partial pixel, corner or join to
/// anti-alias and frames the text rather than covering it.
struct OCRBox: Equatable {
  /// The outline's width, in points.
  static let lineWidth: CGFloat = 1

  /// The rectangle the box fills: the recognized region, out to whole pixels.
  let area: CGRect
  /// The outline's outer edge, one line width outside `area`.
  let outerEdge: CGRect

  /// The box around `rect`, in a view drawn at `scale` pixels per point whose origin is
  /// on a pixel boundary.
  init(around rect: CGRect, pixelsPerPoint scale: CGFloat) {
    let minX = rect.minX.onPixelBoundary(.down, atScale: scale)
    let minY = rect.minY.onPixelBoundary(.down, atScale: scale)
    area = CGRect(
      x: minX,
      y: minY,
      width: rect.maxX.onPixelBoundary(.up, atScale: scale) - minX,
      height: rect.maxY.onPixelBoundary(.up, atScale: scale) - minY
    )
    outerEdge = area.insetBy(dx: -Self.lineWidth, dy: -Self.lineWidth)
  }

  /// The outline, to fill with the even-odd rule: inside `outerEdge` and outside `area`.
  var outline: Path {
    Path { path in
      path.addRect(outerEdge)
      path.addRect(area)
    }
  }
}

extension CGFloat {
  /// The length rounded by `rule` to a pixel boundary at `scale` pixels per point.
  func onPixelBoundary(_ rule: FloatingPointRoundingRule, atScale scale: CGFloat) -> CGFloat {
    (self * scale).rounded(rule) / scale
  }
}
