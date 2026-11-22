import Foundation
import Testing

@testable import AthinaCore

/// What stops sensing until the person is back.
private enum Stop: CaseIterable {
  case pause
  case idle

  var mode: SensingMode {
    switch self {
    case .pause: .paused
    case .idle: .idle
    }
  }
}

/// A harness over a pipeline a test can reach.
private protocol ReachablePipeline: SensingHarness {
  var pipeline: SensingPipeline { get }
}

extension ReachablePipeline {
  func start() async { await pipeline.start() }
  func stop() async { await pipeline.stop() }
  func setPaused(_ paused: Bool) async { await pipeline.setPaused(paused) }

  func updateSettings(_ settings: SensingSettings) async {
    await pipeline.updateSettings(settings)
  }

  func captureNow() async { await pipeline.captureNow() }
  func permissionsMayHaveChanged() async { await pipeline.permissionsMayHaveChanged() }
  func clearJournal() async throws { try await pipeline.clearJournal() }
  func events() async -> AsyncStream<SensingEvent> { await pipeline.events() }
}

/// The sensing pipeline over a world of fakes, with the pipeline in reach.
private struct ReachablePipelineHarness: ReachablePipeline {
  let pipeline: SensingPipeline

  init(world: SensingWorld, settings: SensingSettings, source: SensingSource) {
    pipeline = SensingPipeline(
      settings: settings,
      journal: world.journal,
      capturer: world.screen,
      recognizer: world.recognizer,
      tracker: world.focus,
      input: world.input,
      permissions: world.permissions,
      clock: world.clock,
      source: source
    )
  }
}

/// `FakeFocus`, announcing the focus when it starts, as `FocusTracker` does.
@AXActor
private final class AnnouncingFocus: FocusTracking {
  private let focus: FakeFocus
  private var onChange: (@Sendable (FocusChange) -> Void)?
  private var isRunning = false

  nonisolated init(_ focus: FakeFocus) {
    self.focus = focus
  }

  func updateExcluded(_ bundleIDs: Set<String>) {
    focus.updateExcluded(bundleIDs)
  }

  func setOnChange(_ handler: (@Sendable (FocusChange) -> Void)?) {
    onChange = handler
    focus.setOnChange(handler)
  }

  func start() {
    focus.start()
    guard !isRunning else { return }
    isRunning = true
    guard let context = focus.readCurrent() else { return }
    onChange?(FocusChange(kind: .application, context: context))
  }

  func stop() {
    isRunning = false
    focus.stop()
  }

  func refreshObserver() {
    focus.refreshObserver()
  }

  func frontmostApplication() -> (pid: pid_t, bundleID: String?)? {
    focus.frontmostApplication()
  }

  func readCurrent() -> FocusContext? {
    focus.readCurrent()
  }
}

/// The sensing pipeline over a world of fakes whose focus announces itself.
private struct AnnouncingPipelineHarness: ReachablePipeline {
  let pipeline: SensingPipeline

  init(world: SensingWorld, settings: SensingSettings, source: SensingSource) {
    pipeline = SensingPipeline(
      settings: settings,
      journal: world.journal,
      capturer: world.screen,
      recognizer: world.recognizer,
      tracker: AnnouncingFocus(world.focus),
      input: world.input,
      permissions: world.permissions,
      clock: world.clock,
      source: source
    )
  }
}

extension SensingPipeline {
  /// Begins each change of pause in turn, and returns with each at its first
  /// await.
  fileprivate func beginPauses(_ changes: [Bool]) -> [Task<Void, Never>] {
    changes.map { paused in Task.immediate { await self.setPaused(paused) } }
  }

  /// Begins starting, and returns with it at its first await.
  fileprivate func beginStart() -> Task<Void, Never> {
    Task.immediate { await self.start() }
  }
}

extension SensingRun {
  /// A run that goes idle after five seconds without input.
  fileprivate static func quickToIdle(
    window: FakeWindow? = .editor,
    source: SensingSource = .system,
    harness: any SensingHarness.Type = ReachablePipelineHarness.self
  ) async throws -> SensingRun {
    try await SensingRun(window: window, source: source, harness: harness) {
      $0.idleThreshold = 5
    }
  }

  /// Stops sensing as `stop` does, and returns once the loop says so.
  fileprivate func begin(_ stop: Stop) async {
    switch stop {
    case .pause: await turn { await loop.setPaused(true) }
    case .idle: await advance(to: clock.seconds + settings.idleThreshold + 1)
    }
    while let mode = await nextMode(), mode != stop.mode {}
  }

  /// The person is back, and sensing with them.
  fileprivate func end(_ stop: Stop) async {
    input.type()
    switch stop {
    case .pause: await turn { await loop.setPaused(false) }
    case .idle: await advance(to: clock.seconds + settings.idlePollInterval)
    }
  }

  /// Puts `window` in front without a word to the pipeline, as a change made
  /// while nothing follows the focus is.
  fileprivate func changeUnseen(to window: FakeWindow) async {
    await focus.setReading(window)
    await focus.bringForward(window)
  }
}

private func renamed(_ window: FakeWindow, _ title: String) -> FakeWindow {
  var renamed = window
  renamed.title = title
  return renamed
}

extension StopGuaranteeTests {
  /// Sensing while paused and while idle, and on the return from each.
  struct Sensing {
    @Test(arguments: Stop.allCases)
    fileprivate func noSwitchOrTitleIsPublishedJournaledOrLaterSent(stop: Stop) async throws {
      let run = try await SensingRun.quickToIdle()
      await run.launch()
      await run.advance(to: 1)
      await run.begin(stop)

      await run.focus.activate(.browser)
      await run.focus.activate(renamed(.browser, "Private results"), as: .window)
      await run.focus.activate(.vault)
      await run.focus.activate(.editor)
      await letOtherWorkRun()
      await run.advance(to: run.clock.seconds + 1)
      await run.end(stop)

      let next = renamed(.editor, "chapter two")
      await run.turn { await run.focus.activate(next, as: .window) }
      await run.advance(to: run.clock.seconds + 2)
      let captured = try #require(try await run.observations().last)
      #expect(captured.focus.windowTitle == next.title)

      let clock = AdjustableClock(startingAt: run.clock.date)
      let mentor = await MentorLoopTests.Harness(
        journal: run.journal,
        client: ScriptedClaudeClient(clock: clock),
        clock: clock
      )
      await mentor.client.enqueue(json: #"{"worth_a_look": false, "reason": "Writing"}"#)
      await mentor.observe(captured, expectCalls: 1)
      let sent = await mentor.sentText
      #expect(sent.contains(next.title))
      for word in ["Browser", "Search", "Private results", "Vault"] {
        #expect(!sent.contains(word))
      }
      await mentor.stop()
      await run.end()

      #expect(try await run.events(.appSwitch).isEmpty)
      #expect(try await run.events(.excluded).isEmpty)
      #expect(try await run.events(.windowSwitch).map(\.detail) == [next.title])
      let focused = await run.published().compactMap { event -> String? in
        guard case .focusChanged(let context) = event else { return nil }
        return context.appName
      }
      #expect(focused.allSatisfy { $0 == FakeWindow.editor.appName })
    }

    @Test func pauseReadsNothingOfFocusInputPermissionsOrTheScreen() async throws {
      let run = try await SensingRun.quickToIdle()
      await run.launch()
      await run.advance(to: 1)
      let calls = await run.focus.calls.count
      let inputReads = run.input.readCount
      let permissionReads = run.permissions.readTimes
      let captures = run.screen.captureTimes
      let recognitions = run.recognizer.levels
      let permissionChanges = try await run.events(.permissionsChanged)

      await run.begin(.pause)
      run.permissions.grant(screenRecording: true, accessibility: false)
      run.input.type()
      await run.advance(to: 30)

      #expect(await Array(run.focus.calls.dropFirst(calls)) == [.stop])
      #expect(run.input.readCount == inputReads)
      #expect(run.permissions.readTimes == permissionReads)
      #expect(run.screen.captureTimes == captures)
      #expect(run.recognizer.levels == recognitions)
      #expect(try await run.events(.idleStart).isEmpty)
      #expect(try await run.events(.permissionsChanged) == permissionChanges)
      await run.end()
    }

    @Test func idleReadsInputAndNothingOfFocusOrTheScreen() async throws {
      let run = try await SensingRun.quickToIdle()
      await run.launch()
      await run.advance(to: 1)
      await run.begin(.idle)
      #expect(await run.focus.calls.last == .stop)
      let calls = await run.focus.calls.count
      let inputReads = run.input.readCount
      let captures = run.screen.captureTimes
      let recognitions = run.recognizer.levels

      await run.advance(to: run.clock.seconds + 30)

      #expect(await run.focus.calls.count == calls)
      #expect(run.input.readCount > inputReads)
      #expect(run.screen.captureTimes == captures)
      #expect(run.recognizer.levels == recognitions)
      await run.end()
    }

    @Test func idleStopsFollowingTheFocusWithAnExcludedAppInFront() async throws {
      let run = try await SensingRun.quickToIdle()
      await run.launch()
      await run.advance(to: 1)
      await run.turn { await run.focus.activate(.vault) }
      while let mode = await run.nextMode(), mode != .excluded {}
      await run.advance(to: 10)
      #expect(await run.focus.calls.last == .stop)

      await run.changeUnseen(to: .editor)
      run.input.type()
      await run.advance(to: 13)
      #expect(try await run.observations().last?.timestamp ?? .distantPast > run.clock.date - 3)
      await run.end()
    }

    @Test(arguments: Stop.allCases)
    fileprivate func focusIsReadAfreshOnTheReturn(stop: Stop) async throws {
      let run = try await SensingRun.quickToIdle()
      await run.launch()
      await run.advance(to: 1)
      await run.begin(stop)
      await run.changeUnseen(to: .browser)
      let calls = await run.focus.calls.count
      await run.end(stop)

      #expect(await run.focus.calls.dropFirst(calls).prefix(2) == [.start, .readCurrent])
      await run.advance(to: run.clock.seconds + 1)
      #expect(try await run.observations().last?.focus.appName == FakeWindow.browser.appName)
      #expect(try await run.events(.appSwitch).isEmpty)
      await run.end()
    }

    @Test(arguments: Stop.allCases)
    fileprivate func anExcludedAppInFrontOnTheReturnIsKnownAtOnce(stop: Stop) async throws {
      let run = try await SensingRun.quickToIdle()
      await run.launch()
      await run.advance(to: 1)
      await run.begin(stop)
      await run.changeUnseen(to: .vault)
      let captures = run.screen.captureTimes
      await run.end(stop)

      #expect(await run.nextMode() == .excluded)
      await run.advance(to: run.clock.seconds + 3)
      #expect(run.screen.captureTimes == captures)
      await run.end()
    }

    /// The return reads the focus afresh without moving any capture.
    @Test(arguments: Stop.allCases, [false, true])
    fileprivate func capturesKeepTheirTimingOnTheReturn(stop: Stop, changed: Bool) async throws {
      // Nothing is in front at launch, so its one wake is the switch below.
      let run = try await SensingRun.quickToIdle(
        window: nil,
        harness: AnnouncingPipelineHarness.self
      )
      await run.launch()
      await run.turn { await run.focus.activate(.editor) }
      await run.advance(to: 1)
      await run.begin(stop)
      if changed { await run.changeUnseen(to: .browser) }
      await run.advance(to: 10)
      await run.end(stop)
      await run.advance(to: 13)

      // The floor has long passed by the return, so it captures at the turn
      // that notices it: at Resume, or at the next poll for input.
      let back: TimeInterval
      switch stop {
      case .pause: back = 10
      case .idle: back = 11.25
      }
      let kept = try await run.kept().filter { $0.at >= 9 }
      #expect(kept == [SensingRun.Kept(at: back, reason: .floor)])
      #expect(try await run.events(.appSwitch).count == 1)
      await run.end()
    }

    /// Both come before the loop's next turn, so it never sees sensing stop.
    @Test func pauseThenResumeInQuickSuccessionFollowsTheFocusAsItIsNow() async throws {
      let run = try await SensingRun.quickToIdle()
      let pipeline = try #require(run.loop as? ReachablePipelineHarness).pipeline
      await run.launch()
      // The loop is busy with a capture, so the two wake it once between them.
      let capture = run.screen.holdNext()
      run.elapse(to: 0.25)
      await capture.waitUntilReached()
      run.elapse(to: 0.5)
      let calls = await run.focus.calls.count
      await run.changeUnseen(to: .browser)
      let begun = await pipeline.beginPauses([true, false])
      for task in begun { await task.value }
      let followed = await Array(run.focus.calls.dropFirst(calls))
      await run.turn { capture.release() }

      #expect(followed == [.stop, .start, .readCurrent])
      await run.advance(to: 2)
      #expect(try await run.kept() == [SensingRun.Kept(at: 1.25, reason: .focusChange)])
      #expect(try await run.observations().last?.focus.appName == FakeWindow.browser.appName)
      await run.end()
    }

    @Test func pauseResumeThenPauseInQuickSuccessionEndsWithNothingFollowed() async throws {
      let run = try await SensingRun.quickToIdle()
      let pipeline = try #require(run.loop as? ReachablePipelineHarness).pipeline
      await run.launch()
      await run.advance(to: 1)
      let blocked = await run.journal.holdStill()
      let begun = await pipeline.beginPauses([true, false, true])
      await run.turn { blocked.release() }
      for task in begun { await task.value }

      #expect(await run.focus.calls.last == .stop)
      await run.focus.activate(.browser)
      await letOtherWorkRun()
      await run.end()
      #expect(try await run.events(.appSwitch).isEmpty)
    }

    @Test func pausedBeforeItStartsFollowsTheFocusOnlyFromResume() async throws {
      let run = try await SensingRun.quickToIdle()
      await run.loop.setPaused(true)
      await run.launch()
      #expect(await !run.focus.calls.contains(.start))

      await run.changeUnseen(to: .browser)
      await run.advance(to: 1)
      await run.turn { await run.loop.setPaused(false) }
      #expect(await run.focus.calls.contains(.start))
      await run.advance(to: 2)
      #expect(try await run.observations().last?.focus.appName == FakeWindow.browser.appName)
      await run.end()
    }

    @Test func resumeBeforeTheTrackerHasStartedStillStartsIt() async throws {
      let run = try await SensingRun.quickToIdle()
      let pipeline = try #require(run.loop as? ReachablePipelineHarness).pipeline
      await run.loop.setPaused(true)
      let blocked = await run.journal.holdStill()
      let starting = await pipeline.beginStart()
      while !Task.isCancelled, await !run.focus.calls.contains(.setHandler(isSet: true)) {
        await Task.yield()
      }
      _ = await pipeline.settings
      #expect(await !run.focus.calls.contains(.start))

      let resuming = await pipeline.beginPauses([false])
      let fresh = await run.nextFocus { $0.appName == FakeWindow.editor.appName }
      #expect(fresh?.timestamp == SensingTestClock.start)
      await run.turn { blocked.release() }
      await starting.value
      for task in resuming { await task.value }
      #expect(await run.focus.calls.contains(.start))
      await run.end()
    }

    @Test func allowWhilePausedFollowsNothingUntilResume() async throws {
      let run = try await SensingRun.quickToIdle()
      await run.launch()
      await run.advance(to: 1)
      await run.begin(.pause)
      var withdrawn = run.settings
      withdrawn.withdrawConsent(at: run.clock.date)
      await run.turn { await run.loop.updateSettings(withdrawn) }
      let calls = await run.focus.calls.count

      await run.turn { await run.loop.updateSettings(run.settings) }
      #expect(await !run.focus.calls.dropFirst(calls).contains(.start))
      await run.turn { await run.loop.setPaused(false) }
      #expect(await run.focus.calls.dropFirst(calls).contains(.start))
      await run.end()
    }

    @Test(arguments: [[true], [true, false]])
    func aFocusChangeBeingHandledAtPauseIsNotJournaled(changes: [Bool]) async throws {
      let run = try await SensingRun.quickToIdle()
      let pipeline = try #require(run.loop as? ReachablePipelineHarness).pipeline
      await run.launch()
      await run.advance(to: 1)
      let blocked = await run.journal.holdStill()
      await run.focus.activate(.browser)
      _ = await run.nextFocus { $0.appName == FakeWindow.browser.appName }
      _ = await pipeline.settings

      let begun = await pipeline.beginPauses(changes)
      await run.turn { blocked.release() }
      for task in begun { await task.value }
      await run.end()
      #expect(try await run.events(.appSwitch).isEmpty)
    }

    @Test(arguments: Stop.allCases)
    fileprivate func aScriptedWindowIsNotSensed(stop: Stop) async throws {
      let run = try await SensingRun.quickToIdle(source: .hermetic)
      let pipeline = try #require(run.loop as? ReachablePipelineHarness).pipeline
      await run.launch()
      switch stop {
      case .pause: await run.turn { await pipeline.setPaused(true) }
      case .idle: #expect(await pipeline.setScriptedIdle(true))
      }
      let window = ScriptedObservation(appName: "Browser", bundleID: "com.example.browser")
      guard case .notKept(let why) = await pipeline.observe(window) else {
        Issue.record("a scripted window was kept")
        return
      }
      #expect(why.contains(stop.mode.rawValue))
      if stop == .pause {
        #expect(await pipeline.setScriptedIdle(true))
        #expect(try await run.events(.idleStart).isEmpty)
      }
      #expect(try await run.events(.appSwitch).isEmpty)
      await run.end()
    }
  }
}
