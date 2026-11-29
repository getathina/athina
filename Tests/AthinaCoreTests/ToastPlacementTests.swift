import CoreGraphics
import Testing

@testable import AthinaCore

@Suite struct ToastPlacementTests {
  /// A 1728 by 1117 display less a 33 point menu bar, in AppKit's space.
  let visible = CGRect(x: 0, y: 0, width: 1728, height: 1084)

  @Test func aToastOpensAtTheTopRightUnderTheMenuBar() {
    let frame = ToastPlacement.frame(
      size: CGSize(width: 382, height: 180),
      visible: visible,
      margin: 12,
      movedTopLeft: nil
    )
    #expect(frame == CGRect(x: 1728 - 382 - 12, y: 1084 - 180 - 12, width: 382, height: 180))
  }

  /// On a short screen, a toast taller than the room under the menu bar
  /// gives up its margin and sits on the bottom edge, its buttons on the
  /// screen.
  @Test func aToastTallerThanTheRoomUnderTheMenuBarKeepsItsButtonsOnTheScreen() {
    // A 1280 by 800 display less its menu bar and the Dock.
    let short = CGRect(x: 0, y: 70, width: 1280, height: 700)
    let frame = ToastPlacement.frame(
      size: CGSize(width: 382, height: 694),
      visible: short,
      margin: 12,
      movedTopLeft: nil
    )
    #expect(frame.minY == short.minY)
    #expect(frame.maxY <= short.maxY)
    #expect(frame.maxX == short.maxX - 12)
  }

  /// A toast taller than the whole visible frame keeps its top under the menu
  /// bar, where it opens and wherever it was dragged, so its header and Close
  /// stay in reach.
  @Test func aToastTallerThanTheScreenKeepsItsTopUnderTheMenuBar() {
    let short = CGRect(x: 0, y: 70, width: 1280, height: 620)
    let size = CGSize(width: 382, height: 720)
    for moved in [nil, CGPoint(x: 200, y: 400)] {
      let frame = ToastPlacement.frame(size: size, visible: short, margin: 12, movedTopLeft: moved)
      #expect(frame.maxY == short.maxY, "\(String(describing: moved))")
    }
  }

  /// Dragged aside, it keeps its top edge and place as it grows, rather than
  /// jumping back over what it was moved off.
  @Test func aDraggedToastGrowsDownwardWhereItWasPut() {
    let moved = CGPoint(x: 200, y: 900)
    let small = ToastPlacement.frame(
      size: CGSize(width: 382, height: 180),
      visible: visible,
      margin: 12,
      movedTopLeft: moved
    )
    let grown = ToastPlacement.frame(
      size: CGSize(width: 382, height: 460),
      visible: visible,
      margin: 12,
      movedTopLeft: moved
    )
    #expect(small.minX == 200 && small.maxY == 900)
    #expect(grown.minX == 200 && grown.maxY == 900 && grown.height == 460)
  }

  @Test func aDraggedToastStaysWholeOnTheScreen() {
    let low = ToastPlacement.frame(
      size: CGSize(width: 382, height: 460),
      visible: visible,
      margin: 12,
      movedTopLeft: CGPoint(x: 1600, y: 200)
    )
    #expect(low.minY == 0 && low.maxY == 460)
    #expect(low.maxX == 1728)
    let high = ToastPlacement.frame(
      size: CGSize(width: 382, height: 180),
      visible: visible,
      margin: 12,
      movedTopLeft: CGPoint(x: -50, y: 2000)
    )
    #expect(high.minX == 0 && high.maxY == 1084)
  }

  @Test func aNoteStaysLongEnoughToRead() {
    // A short note stays at least five seconds.
    #expect(ToastPlacement.noteDuration(for: "Nothing to reply to yet.") == 5)
    let instruction = """
      Athina needs Microphone and Speech Recognition to hear you. Answer the system's request, \
      then hold the shortcut again.
      """
    // 18 words at 3 a second.
    #expect(ToastPlacement.noteDuration(for: instruction) == 6)
  }

  @Test func aNoteNoticesKeyPressesOnlyWhileAthinaWatches() {
    for mode in [SensingMode.watching, .accessibilityOnly, .screenOnly] {
      #expect(ToastPlacement.noticesKeyPresses(in: mode), "\(mode)")
    }
    let silent: [SensingMode] = [
      .waitingForConsent, .paused, .excluded, .waitingForPermissions, .idle, .stopped,
    ]
    #expect(
      Set(silent).union([.watching, .accessibilityOnly, .screenOnly]) == Set(SensingMode.allCases)
    )
    for mode in silent {
      #expect(!ToastPlacement.noticesKeyPresses(in: mode), "\(mode)")
    }
  }

  @Test func noKeyPressIsNoticedBeforeAllowPausedOrWithAnExcludedAppInFront() {
    let granted = PermissionStatus(screenRecording: true, accessibility: true)
    let resolve = { (consented: Bool, paused: Bool, excluded: Bool) in
      SensingMode.resolve(
        consented: consented,
        paused: paused,
        permissions: granted,
        frontmostExcluded: excluded,
        idle: false
      )
    }
    #expect(!ToastPlacement.noticesKeyPresses(in: resolve(false, false, false)))
    #expect(!ToastPlacement.noticesKeyPresses(in: resolve(true, true, false)))
    #expect(!ToastPlacement.noticesKeyPresses(in: resolve(true, false, true)))
    #expect(ToastPlacement.noticesKeyPresses(in: resolve(true, false, false)))
  }
}
