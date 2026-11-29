import AthinaCore
import AthinaFeatures
import ComposableArchitecture
import CoreGraphics
import Foundation
import Testing

extension StoreTests {
  /// The screen the callout's checks see, and the frame the model saw of it.
  ///
  /// The frame is 1280 by 800 pixels of a 2560 by 1600 point display, the
  /// window filling it.
  fileprivate enum Sample {
    static let start = Date(timeIntervalSince1970: 1_789_473_600)
    static let window = CGRect(x: 0, y: 0, width: 2560, height: 1600)
    static let display = DisplayBounds(id: 1, bounds: window)
    /// Frames the second line of the observation's text.
    static let region = CalloutRegion(
      rect: CGRect(x: 6, y: 16, width: 108, height: 20),
      note: "this line"
    )
    /// Where `region` lands on the display, at two points a pixel.
    static let placement = CalloutPlacement(
      displayID: 1,
      screenRect: CGRect(x: 12, y: 32, width: 216, height: 40),
      note: "this line"
    )
    static let drawsCallouts = CalloutFeature.Readiness(
      showsCallouts: true,
      isHermetic: false
    )

    static func observation(
      _ id: Int64,
      at time: Date = start,
      text: String = "one\ntwo\nthree"
    ) -> ActivityObservation {
      let focus = FocusContext(
        timestamp: time,
        pid: 42,
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        windowTitle: "main.swift",
        windowFrame: window
      )
      let frame = FrameInfo(
        hash: PerceptualHash(words: [1, 2, 3, 4]),
        width: 1280,
        height: 800,
        displayID: 1,
        screenRect: window,
        jpeg: nil
      )
      let blocks = text.split(separator: "\n").enumerated().map { index, line in
        TextBlock(
          text: String(line),
          confidence: 0.9,
          imageRect: CGRect(x: 10, y: 20 * CGFloat(index), width: 100, height: 12),
          screenRect: CGRect(x: 20, y: 40 * CGFloat(index), width: 200, height: 24)
        )
      }
      return ActivityObservation(
        id: id,
        timestamp: time,
        focus: focus,
        frame: frame,
        textBlocks: blocks,
        reason: .inputSettled
      )
    }
  }

  /// What the fake screen shows the callout's checks.
  fileprivate struct Screen {
    var pid: Int32? = 42
    var focus: FocusContext? = Sample.observation(1).focus
    var displays = [Sample.display]
    /// What a change of display configuration is told to.
    var changed: (@MainActor @Sendable () -> Void)?
  }

  /// A change to the screen that takes a drawn callout down at its next
  /// check, and why.
  enum CalloutScreenChange: CaseIterable, CustomTestStringConvertible {
    case windowMoved
    case anotherWindowInFront
    case anotherAppInFront
    case noAppInFront
    case windowFrameUnreadable
    case displayResized

    var rejection: CalloutRejection {
      switch self {
      case .windowMoved: .windowMoved
      case .anotherWindowInFront: .windowChanged
      case .anotherAppInFront, .noAppInFront: .windowNotFrontmost
      case .windowFrameUnreadable: .noWindowFrame
      case .displayResized: .displayChanged
      }
    }

    var testDescription: String { "\(self)" }

    fileprivate func apply(to screen: inout Screen) {
      switch self {
      case .windowMoved:
        screen.focus?.windowFrame = Sample.window.offsetBy(dx: 10, dy: 0)
      case .anotherWindowInFront:
        screen.focus?.windowTitle = "other.swift"
      case .anotherAppInFront:
        screen.pid = 7
      case .noAppInFront:
        screen.focus = nil
      case .windowFrameUnreadable:
        screen.focus?.windowFrame = nil
      case .displayResized:
        screen.displays = [
          DisplayBounds(id: 1, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        ]
      }
    }
  }
}

extension StoreTests {
  /// The callout's watch on the test clock over a fake screen: when it is
  /// drawn, every reason it is not drawn or comes down, what keeps it up, and
  /// what it asks of its parent.
  @MainActor
  @Suite(.timeLimit(.minutes(1)))
  struct CalloutFeatureTests {
    private let clock = AdjustableClock(startingAt: Sample.start)
    private let screen = LockIsolated(Screen())
    private let first = CalloutFeatureTests.suggestion(1)
    private let seen = Sample.observation(1)

    private static func suggestion(
      _ id: Int64,
      observationID: Int64? = 1,
      region: CalloutRegion? = Sample.region,
      calloutShown: Bool = false
    ) -> Suggestion {
      Suggestion(
        id: id,
        timestamp: Sample.start,
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        windowTitle: "main.swift",
        category: .shortcut,
        title: "Title \(id)",
        body: "Body \(id).",
        explanation: "Explanation \(id).",
        confidence: 0.9,
        observationID: observationID,
        model: "model",
        promptVersion: 1,
        region: region,
        calloutShown: calloutShown
      )
    }

    private func makeStore(
      _ state: CalloutFeature.State = CalloutFeature.State()
    ) -> TestStoreOf<CalloutFeature> {
      TestStore(
        initialState: state,
        reducer: {
          CalloutFeature()
        },
        withDependencies: { [clock, screen] in
          Self.fake(&$0, clock: clock, screen: screen)
        }
      )
    }

    /// The test clock and the fake screen, as every store here has them.
    private nonisolated static func fake(
      _ dependencies: inout DependencyValues,
      clock: AdjustableClock,
      screen: LockIsolated<Screen>
    ) {
      dependencies.athinaClock = clock
      dependencies.frontmost.processID = { screen.value.pid }
      dependencies.frontmost.focus = {
        // Over to the accessibility actor and back, a turn, as the live read goes.
        await Task.yield()
        return screen.value.focus
      }
      dependencies.screens.displays = { screen.value.displays }
      dependencies.screens.observe = { changed in
        screen.withValue { $0.changed = changed }
        return { screen.withValue { $0.changed = nil } }
      }
    }

    /// The toast shows `suggestion` over a screen whose newest kept frame is
    /// `latest`, as the parent tells the callout before it shows one.
    private func showing(
      _ suggestion: Suggestion,
      latest: ActivityObservation? = Sample.observation(1)
    ) -> CalloutFeature.State {
      var state = CalloutFeature.State()
      state.latestObservation = latest
      state.toastSuggestionID = suggestion.id
      state.toastRegion = suggestion.region
      return state
    }

    private func record(
      _ status: CalloutRecord.Status,
      _ reason: String? = nil,
      at date: Date = Sample.start,
      for suggestion: Suggestion? = nil
    ) -> CalloutRecord {
      CalloutRecord(
        at: date,
        suggestionID: (suggestion ?? first).id,
        region: Sample.region,
        placement: status == .shown ? Sample.placement : nil,
        status: status,
        reason: reason
      )
    }

    /// Shows the first suggestion: its watch begins a turn later on the
    /// latest frame, checks, draws it and asks for it to be noted.
    private func drawFirst(in store: TestStoreOf<CalloutFeature>) async {
      await store.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: first, region: Sample.region)
      }
      await store.receive(\.watchBegan) {
        $0.witness = CalloutWitness(region: Sample.region.rect, original: seen)
        $0.watch?.observation = seen
      }
      await store.receive(\.checked) {
        $0.drawing = CalloutFeature.Drawing(placement: Sample.placement, kind: .fasterWay)
        $0.panel.drawn = 1
        $0.lastCallout = record(.shown)
        $0.watch?.shown = true
      }
      await store.receive(\.delegate, .drawn)
      await store.receive(\.delegate, .firstDrawn(suggestionID: 1, watch: 1))
      #expect(clock.sleeperCount == 0, "it waits for the note before the next second")
      await store.send(.shownNoted(watch: 1))
      await clock.waitForSleepers()
    }

    /// One more second, and the check it brings.
    private func nextCheck(
      in store: TestStoreOf<CalloutFeature>,
      after seconds: Int = 1,
      _ update: ((inout CalloutFeature.State) -> Void)? = nil
    ) async {
      clock.advance(by: .seconds(seconds))
      await store.receive(\.secondPassed)
      await store.receive(\.checked, assert: update)
    }

    /// What taking a drawn callout down leaves, with `record` for the debug
    /// panel.
    private func takenDown(_ state: inout CalloutFeature.State, _ record: CalloutRecord) {
      state.drawing = nil
      state.panel.dismissed += 1
      state.lastCallout = record
      state.witness = nil
      state.watch = nil
    }

    // MARK: Drawing

    @Test func aSpotThatChecksOutIsDrawnAndCheckedEverySecond() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      // Nothing changed, so nothing is drawn again.
      await nextCheck(in: store)
      await clock.waitForSleepers()
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      #expect(clock.sleeperCount == 0)
      await store.finish()
    }

    @Test func aCalloutAlreadyNotedGoesOnWithoutAskingAgain() async {
      let noted = Self.suggestion(1, calloutShown: true)
      let store = makeStore(showing(noted))
      await store.send(.suggestionShown(noted, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: noted, region: Sample.region)
      }
      await store.receive(\.watchBegan) {
        $0.witness = CalloutWitness(region: Sample.region.rect, original: seen)
        $0.watch?.observation = seen
      }
      await store.receive(\.checked) {
        $0.drawing = CalloutFeature.Drawing(placement: Sample.placement, kind: .fasterWay)
        $0.panel.drawn = 1
        $0.lastCallout = record(.shown)
        $0.watch?.shown = true
      }
      await store.receive(\.delegate, .drawn)
      await clock.waitForSleepers()
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      await store.finish()
    }

    @Test func aWindowWithinTwoPointsOfWhereItWasStaysDrawn() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      // Two points off is still where it was: drawn as it is, nothing asked.
      screen.withValue { $0.focus?.windowFrame = Sample.window.offsetBy(dx: 2, dy: 0) }
      await nextCheck(in: store)
      await clock.waitForSleepers()
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      await store.finish()
    }

    @Test func aToastBroughtBackKeepsTheCalloutItHas() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      await store.send(.suggestionShown(first, reshown: true, Sample.drawsCallouts))
      #expect(clock.sleeperCount == 1)
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      await store.finish()
    }

    @Test func theJournalsCopyOfTheFrameIsAskedForWhenItIsNotTheLatest() async {
      let store = makeStore(showing(first, latest: nil))
      await store.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: first, region: Sample.region)
      }
      let watch = store.state.watch!
      await store.receive(\.watchBegan)
      await store.receive(\.delegate, .observationNeeded(id: 1, for: watch))
      await store.send(.observationFound(seen, for: watch)) {
        $0.witness = CalloutWitness(region: Sample.region.rect, original: seen)
        $0.watch?.observation = seen
      }
      await store.receive(\.checked) {
        $0.drawing = CalloutFeature.Drawing(placement: Sample.placement, kind: .fasterWay)
        $0.panel.drawn = 1
        $0.lastCallout = record(.shown)
        $0.watch?.shown = true
      }
      await store.receive(\.delegate, .drawn)
      await store.receive(\.delegate, .firstDrawn(suggestionID: 1, watch: 1))
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      await store.finish()
    }

    // MARK: Not drawn

    @Test func calloutsOffInSettingsAreNotDrawn() async {
      let store = makeStore(showing(first))
      let off = CalloutFeature.Readiness(showsCallouts: false, isHermetic: false)
      await store.send(.suggestionShown(first, reshown: false, off)) {
        $0.panel.dismissed = 1
        $0.lastCallout = record(.notShown, "callouts are off in Settings")
      }
      await store.finish()
    }

    @Test func aHermeticRunDrawsNoCallout() async {
      let store = makeStore(showing(first))
      let hermetic = CalloutFeature.Readiness(showsCallouts: true, isHermetic: true)
      await store.send(.suggestionShown(first, reshown: false, hermetic)) {
        $0.panel.dismissed = 1
        $0.lastCallout = record(.notShown, "a hermetic run draws no callout")
      }
      await store.finish()
    }

    @Test func aSuggestionWithNoSpotDrawsNothingAndRecordsNothing() async {
      let plain = Self.suggestion(1, region: nil)
      let store = makeStore(showing(plain))
      await store.send(.suggestionShown(plain, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
      }
      await store.finish()
    }

    @Test func aFrameNoLongerInTheJournalIsNotDrawn() async {
      let store = makeStore(showing(first, latest: nil))
      await store.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: first, region: Sample.region)
      }
      let watch = store.state.watch!
      await store.receive(\.watchBegan)
      await store.receive(\.delegate, .observationNeeded(id: 1, for: watch))
      await store.send(.observationFound(nil, for: watch)) {
        $0.lastCallout = record(.notShown, "the frame is no longer in the journal")
      }
      await store.finish()
    }

    @Test func textThatMovedSinceTheSuggestionIsNotDrawn() async {
      let later = Sample.observation(2, text: "zero\none\ntwo")
      let store = makeStore(showing(first, latest: later))
      await store.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: first, region: Sample.region)
      }
      let watch = store.state.watch!
      await store.receive(\.watchBegan)
      await store.receive(\.delegate, .observationNeeded(id: 1, for: watch))
      await store.send(.observationFound(seen, for: watch)) {
        $0.lastCallout = record(.notShown, CalloutRejection.contentChanged.label)
      }
      await store.finish()
    }

    @Test(arguments: CalloutScreenChange.allCases)
    func aSpotThatFailsItsFirstCheckIsNotDrawn(_ change: CalloutScreenChange) async {
      screen.withValue { change.apply(to: &$0) }
      let store = makeStore(showing(first))
      await store.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: first, region: Sample.region)
      }
      await store.receive(\.watchBegan) {
        $0.witness = CalloutWitness(region: Sample.region.rect, original: seen)
        $0.watch?.observation = seen
      }
      await store.receive(\.checked) {
        $0.panel.dismissed = 2
        $0.lastCallout = record(.notShown, change.rejection.label)
        $0.witness = nil
        $0.watch = nil
      }
      await store.finish()
    }

    // MARK: Taken down

    @Test(arguments: CalloutScreenChange.allCases)
    func aChangedScreenTakesTheCalloutDownAtTheNextCheck(_ change: CalloutScreenChange) async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      screen.withValue { change.apply(to: &$0) }
      await nextCheck(in: store) {
        takenDown(&$0, record(.takenDown, change.rejection.label, at: Sample.start + 1))
      }
      #expect(clock.sleeperCount == 0)
      await store.finish()
    }

    @Test func aScreenNothingConfirmsForTwoMinutesTakesTheCalloutDown() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      let age = CalloutAnchor.maxFrameAge + 1
      await nextCheck(in: store, after: Int(age)) {
        let stale = CalloutRejection.stale(age: age).label
        takenDown(&$0, record(.takenDown, stale, at: Sample.start + age))
      }
      await store.finish()
    }

    @Test func aNearDuplicateOfAWitnessKeepsTheCalloutUpPastTwoMinutes() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      await nextCheck(in: store, after: 100)
      await clock.waitForSleepers()
      // The pipeline dropped a capture as unchanged, which confirms the screen.
      let dropped = CadenceStatus(lastCaptureAt: Sample.start + 100, droppedCount: 3)
      await store.send(.cadenceChanged(dropped)) {
        $0.lastDroppedCount = 3
        $0.lastNearDuplicateAt = Sample.start + 100
        $0.witness?.noteDroppedCapture(at: Sample.start + 100)
      }
      #expect(store.state.witness?.confirmedAt == Sample.start + 100)
      // Two hundred seconds after the frame, a hundred after it was confirmed.
      await nextCheck(in: store, after: 100)
      await clock.waitForSleepers()
      #expect(store.state.isDrawn)
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      await store.finish()
    }

    @Test func aKeptFrameEndsTheLastNearDuplicate() async {
      let store = makeStore(showing(first))
      // A drop the pipeline gave no time for counts as now.
      clock.advance(by: .seconds(5))
      await store.send(.cadenceChanged(CadenceStatus(droppedCount: 2))) {
        $0.lastDroppedCount = 2
        $0.lastNearDuplicateAt = Sample.start + 5
      }
      // The same count again is no new drop.
      await store.send(.cadenceChanged(CadenceStatus(lastCaptureAt: Sample.start, droppedCount: 2)))
      let kept = Sample.observation(2, at: Sample.start + 5)
      await store.send(.observationKept(kept)) {
        $0.latestObservation = kept
        $0.lastNearDuplicateAt = nil
      }
      await store.finish()
    }

    @Test func aKeptFrameWithTheTextGoneTakesTheCalloutDown() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      let changed = Sample.observation(2, at: Sample.start, text: "two\nthree\nfour")
      await store.send(.observationKept(changed)) {
        $0.latestObservation = changed
        takenDown(&$0, record(.takenDown, CalloutRejection.contentChanged.label))
      }
      #expect(clock.sleeperCount == 0)
      await store.finish()
    }

    @Test func aKeptFrameStillShowingTheTextConfirmsTheScreen() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      let same = Sample.observation(2, at: Sample.start + 30)
      await store.send(.observationKept(same)) {
        $0.latestObservation = same
        _ = $0.witness?.observe(same)
      }
      #expect(store.state.witness?.confirmedAt == Sample.start + 30)
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      await store.finish()
    }

    @Test func aDisplayChangeTakesADrawnCalloutDownAtOnce() async {
      let store = makeStore(showing(first))
      await store.send(.start)
      await drawFirst(in: store)
      screen.value.changed?()
      await store.receive(\.displaysChanged) {
        takenDown(&$0, record(.takenDown, CalloutRejection.displayChanged.label))
      }
      #expect(clock.sleeperCount == 0)
      await store.send(.stop) {
        $0.panel.dismissed = 3
      }
      #expect(screen.value.changed == nil, "it hears of display changes no longer")
      await store.finish()
    }

    @Test func aDisplayChangeWithNothingDrawnChangesNothing() async {
      let store = makeStore(showing(first))
      await store.send(.start)
      await drawFirst(in: store)
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      screen.value.changed?()
      await store.receive(\.displaysChanged)
      #expect(store.state.lastCallout == record(.shown), "the record of the callout stays")
      await store.send(.stop) {
        $0.panel.dismissed = 3
      }
      await store.finish()
    }

    @Test func aNewerSuggestionTakesTheCalloutDownBeforeItsOwn() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      let second = Self.suggestion(2, region: nil)
      await store.send(.suggestionShown(second, reshown: false, Sample.drawsCallouts)) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      #expect(clock.sleeperCount == 0)
      await store.finish()
    }

    // MARK: The record

    @Test func clearingTheJournalKeepsTheRecordOfACalloutStillUp() async {
      let store = makeStore(showing(first))
      await drawFirst(in: store)
      await store.send(.journalCleared) {
        $0.latestObservation = nil
      }
      await store.send(.toastTakenDown) {
        $0.drawing = nil
        $0.panel.dismissed = 2
        $0.witness = nil
        $0.watch = nil
      }
      await store.send(.journalCleared) {
        $0.lastCallout = nil
      }
      await store.finish()
    }

    /// A watch the toast took down while its frame was read from the journal
    /// still records what the read found, as the watch always has; it checks
    /// nothing more.
    @Test func aWatchStoppedWhileItsFrameIsReadStillRecordsWhatItFound() async {
      let store = makeStore(showing(first, latest: nil))
      await store.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: first, region: Sample.region)
      }
      let watch = store.state.watch!
      await store.receive(\.watchBegan)
      await store.receive(\.delegate, .observationNeeded(id: 1, for: watch))
      await store.send(.toastTakenDown) {
        $0.panel.dismissed = 2
        $0.watch = nil
      }
      await store.send(.observationFound(nil, for: watch)) {
        $0.lastCallout = record(.notShown, "the frame is no longer in the journal")
      }
      await store.finish()
    }

    /// One whose read found the frame keeps the witness it made of it, as the
    /// watch always has, and checks nothing.
    @Test func aWatchStoppedWhileItsFrameIsReadKeepsItsWitnessAndChecksNothing() async {
      let store = makeStore(showing(first, latest: nil))
      await store.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts)) {
        $0.panel.dismissed = 1
        $0.watches = 1
        $0.watch = CalloutFeature.Watch(id: 1, suggestion: first, region: Sample.region)
      }
      let watch = store.state.watch!
      await store.receive(\.watchBegan)
      await store.receive(\.delegate, .observationNeeded(id: 1, for: watch))
      await store.send(.toastTakenDown) {
        $0.panel.dismissed = 2
        $0.watch = nil
      }
      await store.send(.observationFound(seen, for: watch)) {
        $0.witness = CalloutWitness(region: Sample.region.rect, original: seen)
      }
      await store.finish()
    }

    // MARK: The turn each step is taken in

    /// The callout under a parent, as the app's root has it, each second's
    /// end and each check counted as it comes in.
    @Reducer
    struct Root {
      @ObservableState
      struct State: Equatable {
        var callout = CalloutFeature.State()
      }

      enum Action {
        case callout(CalloutFeature.Action)
      }

      let parent: HostedParent<CalloutFeature.Action.Delegate>
      let seconds: LockIsolated<Int>
      let checks: LockIsolated<Int>

      var body: some ReducerOf<Self> {
        Scope(\.callout, action: \.callout) {
          CalloutFeature()
        }
        Reduce { _, action in
          switch action {
          case .callout(.delegate(let delegate)):
            return parent.forward(delegate)
          case .callout(.secondPassed):
            seconds.withValue { $0 += 1 }
            return .none
          case .callout(.checked):
            checks.withValue { $0 += 1 }
            return .none
          case .callout:
            return .none
          }
        }
      }
    }

    /// As much of the app as the callout's steps reach: a parent that notes a
    /// first drawing at once, as one with no mentor attached does.
    @MainActor
    private final class App {
      let callout: HostedStoreOf<CalloutFeature>
      let seconds = LockIsolated(0)
      let checks = LockIsolated(0)

      init(_ dependencies: @escaping (inout DependencyValues) -> Void) {
        let parent = HostedParent<CalloutFeature.Action.Delegate>()
        let root = HostedStore(
          initialState: Root.State(),
          parent: parent,
          reducer: { [seconds, checks] in
            Root(parent: parent, seconds: seconds, checks: checks)
          },
          withDependencies: dependencies
        )
        callout = root.scope(\.callout, action: \.callout)
        parent.receive = { [weak self] delegate in
          if case .firstDrawn(_, let watch) = delegate {
            self?.callout.send(.shownNoted(watch: watch))
          }
        }
      }
    }

    private func makeApp() -> App {
      App { [clock, screen] in Self.fake(&$0, clock: clock, screen: screen) }
    }

    /// Draws the first suggestion's callout and waits for its next second.
    private func drawFirst(in app: App) async {
      app.callout.send(.toastChanged(first))
      app.callout.send(.observationKept(seen))
      app.callout.send(.suggestionShown(first, reshown: false, Sample.drawsCallouts))
      await yield(until: { app.callout.isDrawn && clock.sleeperCount == 1 })
    }

    /// Does `act` from a job that stands in the main queue behind whatever
    /// the store has queued, in the first turn `begun` is true, within a bound;
    /// false when it never was.
    private func behind(
      once begun: @escaping @MainActor @Sendable () -> Bool,
      do act: @escaping @MainActor @Sendable () -> Void
    ) async -> Bool {
      await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
        @Sendable func look(turnsLeft: Int) {
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              if begun() {
                act()
                done.resume(returning: true)
              } else if turnsLeft == 0 {
                done.resume(returning: false)
              } else {
                look(turnsLeft: turnsLeft - 1)
              }
            }
          }
        }
        look(turnsLeft: 1_000)
      }
    }

    private func yield(
      until done: () -> Bool,
      sourceLocation: SourceLocation = #_sourceLocation
    ) async {
      for _ in 0..<10_000 {
        if done() { return }
        await Task.yield()
      }
      Issue.record("it never happened", sourceLocation: sourceLocation)
    }

    /// The app in front is read as the check begins, in the turn its second
    /// ends, before anything queued behind that turn runs.
    @Test func aCheckReadsTheAppInFrontBeforeWorkQueuedBehindItsSecond() async {
      await withMainSerialExecutor {
        let app = makeApp()
        await drawFirst(in: app)
        clock.advance(by: .seconds(1))
        // Behind the second's end, another app comes to the front.
        let changed = await behind(once: { app.seconds.value == 1 }) { [screen] in
          screen.withValue { $0.pid = 7 }
        }
        #expect(changed)
        await yield(until: { app.checks.value == 2 })
        #expect(app.callout.isDrawn, "the check read the app in front a turn late")
        app.callout.send(.toastTakenDown)
      }
    }

    /// A check judges the screen as it was confirmed when the check began: a
    /// near duplicate that comes while it reads the window counts from the
    /// next one.
    @Test func aCheckJudgesTheScreenAsConfirmedWhenItBegan() async {
      await withMainSerialExecutor {
        let app = makeApp()
        await drawFirst(in: app)
        let age = CalloutAnchor.maxFrameAge + 1
        clock.advance(by: .seconds(age))
        // Behind the second's end, the pipeline drops a capture as unchanged.
        let confirmed = await behind(once: { app.seconds.value == 1 }) { [clock] in
          app.callout.send(
            .cadenceChanged(CadenceStatus(lastCaptureAt: clock.date, droppedCount: 1))
          )
        }
        #expect(confirmed)
        await yield(until: { app.checks.value == 2 })
        #expect(!app.callout.isDrawn)
        #expect(app.callout.lastCallout?.reason == CalloutRejection.stale(age: age).label)
      }
    }

    /// The watch's first step reads its frame a turn after the show, even
    /// when the toast came down in that turn, and records what it found.
    @Test func aWatchStoppedBeforeItBeginsStillRecordsWhatItFound() async {
      await withMainSerialExecutor {
        let app = makeApp()
        let unjournaled = Self.suggestion(1, observationID: nil)
        app.callout.send(.toastChanged(unjournaled))
        app.callout.send(.suggestionShown(unjournaled, reshown: false, Sample.drawsCallouts))
        app.callout.send(.toastTakenDown)
        await yield(until: { app.callout.lastCallout != nil })
        let found = record(.notShown, "the frame is no longer in the journal")
        #expect(app.callout.lastCallout == found)
      }
    }

    /// A display change takes the callout down in the turn macOS reports it.
    @Test func aDisplayChangeIsActedOnInTheTurnItIsReported() async {
      await withMainSerialExecutor {
        let app = makeApp()
        app.callout.send(.start)
        await drawFirst(in: app)
        screen.value.changed?()
        #expect(!app.callout.isDrawn)
        app.callout.send(.stop)
      }
    }
  }
}
