import ApplicationServices
import CoreGraphics
import Foundation
import Testing

@testable import AthinaCore

/// What a focus reading asks an app's accessibility elements for: the
/// callout's window-only reading never reaches the focused element.
@Suite struct FocusReadingTests {
  /// An element that answers from a table and logs every attribute asked of it
  /// and of the elements it refers to.
  final class FakeElement: AccessibilityElement {
    let name: String
    var strings: [String: String] = [:]
    var points: [String: CGPoint] = [:]
    var sizes: [String: CGSize] = [:]
    var elements: [String: FakeElement] = [:]
    var value: String?
    let log: Log

    final class Log {
      var asked: [String] = []
    }

    init(_ name: String, log: Log) {
      self.name = name
      self.log = log
    }

    func element(_ attribute: String) -> FakeElement? {
      log.asked.append("\(name).\(attribute)")
      return elements[attribute]
    }

    func string(_ attribute: String) -> String? {
      log.asked.append("\(name).\(attribute)")
      return strings[attribute]
    }

    func point(_ attribute: String) -> CGPoint? {
      log.asked.append("\(name).\(attribute)")
      return points[attribute]
    }

    func size(_ attribute: String) -> CGSize? {
      log.asked.append("\(name).\(attribute)")
      return sizes[attribute]
    }

    func textValue() -> String? {
      log.asked.append("\(name).\(kAXValueAttribute)")
      return value
    }
  }

  /// An editor app with a focused window and a focused text area holding a
  /// document.
  static func editor() -> (app: FakeElement, log: FakeElement.Log) {
    let log = FakeElement.Log()
    let window = FakeElement("window", log: log)
    window.strings[kAXTitleAttribute] = "notes.txt"
    window.points[kAXPositionAttribute] = CGPoint(x: 100, y: 50)
    window.sizes[kAXSizeAttribute] = CGSize(width: 800, height: 600)
    let text = FakeElement("text", log: log)
    text.strings[kAXRoleAttribute] = "AXTextArea"
    text.strings[kAXDescriptionAttribute] = "Editor"
    text.value = String(repeating: "a whole document ", count: 1000)
    let app = FakeElement("app", log: log)
    app.elements[kAXFocusedWindowAttribute] = window
    app.elements[kAXFocusedUIElementAttribute] = text
    return (app, log)
  }

  static func blank() -> FocusContext {
    FocusContext(
      timestamp: Date(timeIntervalSince1970: 1_700_000_000),
      pid: 42,
      bundleID: "com.example.editor",
      appName: "Editor"
    )
  }

  /// The reading the callout check compares carries the window and nothing of
  /// the focused element, and never asks the app for it.
  @AXActor @Test func windowReadingSkipsTheFocusedElement() {
    let (app, log) = Self.editor()
    var context = Self.blank()
    FocusTracker.read(app, into: &context, includingFocusedElement: false)

    #expect(context.windowTitle == "notes.txt")
    #expect(context.windowFrame == CGRect(x: 100, y: 50, width: 800, height: 600))
    #expect(context.windowSignature == "com.example.editor|notes.txt")
    #expect(context.focusedValue == nil)
    #expect(context.focusedValueLength == nil)
    #expect(context.focusedRole == nil)
    #expect(context.focusedDescription == nil)
    #expect(
      log.asked == [
        "app.\(kAXFocusedWindowAttribute)",
        "window.\(kAXTitleAttribute)",
        "window.\(kAXPositionAttribute)",
        "window.\(kAXSizeAttribute)",
      ]
    )
  }

  /// Every other reading still reads the focused element and its text, which
  /// shows the fake answers what the window reading leaves out.
  @AXActor @Test func fullReadingKeepsTheFocusedElement() {
    let (app, log) = Self.editor()
    var context = Self.blank()
    FocusTracker.read(app, into: &context, includingFocusedElement: true)

    #expect(context.windowSignature == "com.example.editor|notes.txt")
    #expect(context.focusedRole == "AXTextArea")
    #expect(context.focusedDescription == "Editor")
    #expect(context.focusedValueLength == 17_000)
    #expect(context.focusedValue?.count == FocusContext.maxValueLength)
    #expect(log.asked.contains("app.\(kAXFocusedUIElementAttribute)"))
    #expect(log.asked.contains("text.\(kAXValueAttribute)"))
  }
}
