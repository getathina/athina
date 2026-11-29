import AppKit
import Observation
import SwiftUI
import Testing

@testable import Athina

/// The Setup page's fit to its screen (`RoomFittedPage`), hosted in a window
/// that is never put on screen: a page that fits is exactly as tall as it is,
/// one taller than the room takes the room, and what a person typed into it is
/// kept as it starts and stops scrolling.
@MainActor
struct RoomFittedPageTests {
  @Test func aPageThatFitsIsAsTallAsItIs() throws {
    let page = try HostedPage(pageHeight: 300, room: 400)
    // From its first layout, before it is measured, so its window opens at
    // the size it keeps.
    #expect(page.firstHeight == 300)
    #expect(page.height == 300)
    page.room.height = nil
    page.settle()
    #expect(page.height == 300)
  }

  @Test func aPageTallerThanTheRoomTakesTheRoom() throws {
    let page = try HostedPage(pageHeight: 300, room: 220)
    #expect(page.height == 220)
  }

  @Test func whatWasTypedIsKeptAsThePageStartsAndStopsScrolling() throws {
    let page = try HostedPage(pageHeight: 300, room: 400)
    try page.type("sk-typed")
    #expect(page.typed == "sk-typed")

    page.room.height = 220
    page.settle()
    #expect(page.height == 220)
    #expect(page.typed == "sk-typed")

    page.room.height = 400
    page.settle()
    #expect(page.height == 300)
    #expect(page.typed == "sk-typed")
  }
}

/// The room a test gives the page, changed as a screen would change it.
@MainActor
@Observable
private final class Room {
  var height: CGFloat?

  init(height: CGFloat?) {
    self.height = height
  }
}

/// A page of a set height with a text field at its top, as the model page has
/// its key field.
private struct TypingPage: View {
  let height: CGFloat
  @State private var text = ""

  var body: some View {
    TextField("API key", text: $text)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .frame(height: height)
  }
}

private struct FittedTypingPage: View {
  let room: Room
  let pageHeight: CGFloat

  var body: some View {
    RoomFittedPage {
      TypingPage(height: pageHeight)
    }
    .environment(\.windowRoom, room.height)
    .frame(width: 600)
  }
}

/// The page in a window of its own that is never ordered on screen.
@MainActor
private final class HostedPage {
  let room: Room
  /// The page's height in its first layout.
  let firstHeight: CGFloat
  private let hosting: NSHostingView<FittedTypingPage>
  private let window: NSWindow

  init(pageHeight: CGFloat, room height: CGFloat?) throws {
    room = Room(height: height)
    hosting = NSHostingView(rootView: FittedTypingPage(room: room, pageHeight: pageHeight))
    window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 600, height: 600),
      styleMask: [.titled],
      backing: .buffered,
      defer: true
    )
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    firstHeight = hosting.fittingSize.height
    settle()
  }

  /// The page's height as its window would be sized to it.
  var height: CGFloat { hosting.fittingSize.height }

  /// What the page's text field holds.
  var typed: String? { field?.stringValue }

  /// Types into the page's text field, as a person would.
  func type(_ text: String) throws {
    let field = try #require(field)
    #expect(window.makeFirstResponder(field))
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.insertText(text, replacementRange: editor.selectedRange())
    settle()
  }

  /// Lets SwiftUI lay the page out and act on what it measured, as the
  /// window's own passes would.
  func settle() {
    for _ in 0..<6 {
      hosting.layoutSubtreeIfNeeded()
      RunLoop.main.run(mode: .default, before: .distantPast)
    }
  }

  private var field: NSTextField? {
    var views: [NSView] = [hosting]
    while let view = views.popLast() {
      if let field = view as? NSTextField, field.isEditable { return field }
      views.append(contentsOf: view.subviews)
    }
    return nil
  }
}
