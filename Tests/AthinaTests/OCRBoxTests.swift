import CoreGraphics
import Testing

@testable import Athina

/// The debug panel's OCR boxes are drawn on whole pixels (`OCRBox`), so their
/// outline has nothing to anti-alias and every render draws the same pixels.
struct OCRBoxTests {
  /// A line of the sample frame's code as the debug panel scales it: 500 by
  /// 18.2 pixels of the frame at 0.2875, with every edge between two pixels.
  private let scaled = CGRect(x: 71.875, y: 11.2125, width: 143.75, height: 5.2325)

  @Test(arguments: [1, 2] as [CGFloat])
  func everyEdgeIsOnAPixelBoundary(pixelsPerPoint scale: CGFloat) {
    let box = OCRBox(around: scaled, pixelsPerPoint: scale)
    for edge in [box.area.minX, box.area.minY, box.area.maxX, box.area.maxY] {
      #expect((edge * scale).rounded() == edge * scale)
    }
  }

  @Test func eachEdgeMovesOutToTheNextPixelBoundary() {
    let box = OCRBox(around: scaled, pixelsPerPoint: 1)
    #expect(box.area == CGRect(x: 71, y: 11, width: 145, height: 6))
    let retina = OCRBox(around: scaled, pixelsPerPoint: 2)
    #expect(retina.area == CGRect(x: 71.5, y: 11, width: 144.5, height: 5.5))
  }

  /// The box marks the whole region the text was recognized in.
  @Test(arguments: [1, 2] as [CGFloat])
  func theBoxHoldsTheRecognizedRegion(pixelsPerPoint scale: CGFloat) {
    #expect(OCRBox(around: scaled, pixelsPerPoint: scale).area.contains(scaled))
  }

  @Test func anEdgeOnAPixelBoundaryStaysThere() {
    let rect = CGRect(x: 3, y: 4, width: 5, height: 6)
    #expect(OCRBox(around: rect, pixelsPerPoint: 1).area == rect)
  }

  /// The outline is the ring of whole pixels one line width around the area,
  /// so it frames the text without covering it.
  @Test(arguments: [1, 2] as [CGFloat])
  func theOutlineIsTheRingOfPixelsAroundTheArea(pixelsPerPoint scale: CGFloat) {
    let box = OCRBox(around: scaled, pixelsPerPoint: scale)
    #expect(box.outerEdge == box.area.insetBy(dx: -OCRBox.lineWidth, dy: -OCRBox.lineWidth))
    let inRing = CGPoint(x: box.area.minX - OCRBox.lineWidth / 2, y: box.area.midY)
    #expect(box.outline.contains(inRing, eoFill: true))
    #expect(!box.outline.contains(CGPoint(x: box.area.midX, y: box.area.midY), eoFill: true))
    let beyond = CGPoint(x: box.outerEdge.minX - OCRBox.lineWidth / 2, y: box.area.midY)
    #expect(!box.outline.contains(beyond, eoFill: true))
  }

  /// The box of one narrow character still shows, a pixel wide, with its outline.
  @Test func aBoxNarrowerThanAPixelIsAPixelWide() {
    let box = OCRBox(around: CGRect(x: 10.2, y: 4.1, width: 0.2, height: 0.2), pixelsPerPoint: 1)
    #expect(box.area == CGRect(x: 10, y: 4, width: 1, height: 1))
    #expect(box.outerEdge == CGRect(x: 9, y: 3, width: 3, height: 3))
  }
}
