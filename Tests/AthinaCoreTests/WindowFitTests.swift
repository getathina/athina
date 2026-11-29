import CoreGraphics
import Testing

@testable import AthinaCore

@Suite struct WindowFitTests {
  /// The Setup window's title bar and the footer under its page, which stay
  /// whole while the page scrolls.
  let setupTitleBar: CGFloat = 28
  let setupFooter: CGFloat = 52
  /// The permissions page, the tallest page Setup shows.
  let permissionsPage: CGFloat = 650

  /// A screen with room enough draws the page whole, as it always was.
  @Test func contentThatFitsKeepsItsOwnHeight() {
    // A 1440 by 900 display less its menu bar and the Dock.
    let visible: CGFloat = 806
    let room = visible - setupTitleBar - setupFooter
    #expect(WindowFit.height(ideal: permissionsPage, room: room) == permissionsPage)
  }

  /// A window not yet on a screen, or a render, which no display holds,
  /// draws the page whole.
  @Test func contentWithNoRoomKnownKeepsItsOwnHeight() {
    #expect(WindowFit.height(ideal: permissionsPage, room: nil) == permissionsPage)
  }

  /// On a 1280 by 800 display with the Dock showing, the page takes the room
  /// the screen leaves and scrolls the rest, so the window ends at the
  /// screen's visible bottom edge with its footer's buttons on the screen.
  @Test func contentTallerThanTheRoomTakesTheRoom() {
    let visible: CGFloat = 706
    let room = visible - setupTitleBar - setupFooter
    let page = WindowFit.height(ideal: permissionsPage, room: room)
    #expect(page == room)
    #expect(page + setupFooter + setupTitleBar == visible)
  }

  /// However little room a screen leaves, content is never drawn shorter
  /// than the floor, nor taller than its own height.
  @Test func contentNeverCollapses() {
    #expect(WindowFit.height(ideal: permissionsPage, room: 60) == WindowFit.minimumHeight)
    #expect(WindowFit.height(ideal: permissionsPage, room: -40) == WindowFit.minimumHeight)
    #expect(WindowFit.height(ideal: 150, room: 60) == 150)
  }

  /// The Settings window's title bar and toolbar, and the height of its
  /// tallest panes.
  let settingsChrome: CGFloat = 88
  let tallPane: CGFloat = 640

  /// On a 1024 by 768 display with the Dock showing, a tall Settings pane
  /// takes the room the screen leaves, so the window ends at the screen's
  /// visible bottom edge and the pane's form scrolls its last rows into view.
  @Test func aTallSettingsPaneFitsASmallDisplayWithTheDockShowing() {
    let visible: CGFloat = 674
    let pane = WindowFit.height(ideal: tallPane, room: visible - settingsChrome)
    #expect(pane == 586)
    #expect(pane + settingsChrome == visible)
  }

  /// With the Dock hidden, the same display has room for the whole pane.
  @Test func aTallSettingsPaneKeepsItsHeightWhereItFits() {
    let visible: CGFloat = 744
    #expect(WindowFit.height(ideal: tallPane, room: visible - settingsChrome) == tallPane)
  }
}
