import CoreGraphics
import Foundation
import Testing

@testable import AthinaCore

enum Fixtures {
  static func observation(
    id: Int64 = 1,
    at time: Date,
    app: String = "Xcode",
    bundleID: String? = "com.apple.dt.Xcode",
    window: String? = "main.swift",
    text: String = "let x = 1\nprint(x)",
    reason: CaptureReason = .focusChange,
    jpeg: Data? = nil
  ) -> ActivityObservation {
    let focus = FocusContext(
      timestamp: time,
      pid: 42,
      bundleID: bundleID,
      appName: app,
      windowTitle: window,
      focusedRole: "AXTextArea",
      focusedValue: "let x = 1",
      focusedValueLength: 9
    )
    let frame = FrameInfo(
      hash: PerceptualHash(words: [1, 2, 3, 4]),
      width: 1280,
      height: 800,
      displayID: 1,
      screenRect: CGRect(x: 0, y: 0, width: 2560, height: 1600),
      jpeg: jpeg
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
      reason: reason
    )
  }

  static func data(_ name: String) throws -> Data {
    let url = try #require(
      Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
    )
    return try Data(contentsOf: url)
  }
}

@Suite struct MentorSchedulerTests {
  private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

  private var settings: MentorSettings {
    var s = MentorSettings()
    s.triageMinInterval = 20
    s.mentorMinInterval = 120
    s.triageSimilarityThreshold = 0.9
    return s
  }

  private func conditions(
    mode: SensingMode = .watching,
    key: Bool = true,
    inFlight: Bool = false,
    talkingBack: Bool = false,
    spend: Double = 0,
    multiplier: Double = 1
  ) -> MentorScheduler.Conditions {
    MentorScheduler.Conditions(
      mode: mode,
      consented: true,
      hasAPIKey: key,
      callInFlight: inFlight,
      talkingBack: talkingBack,
      spendFraction: spend,
      cadenceMultiplier: multiplier,
      nextHourStart: t0 + 3600
    )
  }

  @Test func changeMomentsRunAndFloorFramesDoNot() {
    let scheduler = MentorScheduler(settings: settings)
    #expect(
      scheduler.triageGate(
        for: Fixtures.observation(at: t0, reason: .focusChange),
        conditions: conditions(),
        now: t0
      ) == .run
    )
    #expect(
      scheduler.triageGate(
        for: Fixtures.observation(at: t0, reason: .inputSettled),
        conditions: conditions(),
        now: t0
      ) == .run
    )
    #expect(
      scheduler.triageGate(
        for: Fixtures.observation(at: t0, reason: .manual),
        conditions: conditions(),
        now: t0
      ) == .run
    )
    #expect(
      scheduler.triageGate(
        for: Fixtures.observation(at: t0, reason: .floor),
        conditions: conditions(),
        now: t0
      ) == .hold(.notAChangeMoment(.floor))
    )
  }

  @Test func nothingRunsWhilePausedIdleExcludedUnpermittedOrKeyless() {
    var disabled = settings
    disabled.enabled = false
    let off = MentorScheduler(settings: disabled)
    let observation = Fixtures.observation(at: t0)
    #expect(off.triageGate(for: observation, conditions: conditions(), now: t0) == .hold(.disabled))

    let scheduler = MentorScheduler(settings: settings)
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(mode: .paused), now: t0)
        == .hold(.paused)
    )
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(mode: .idle), now: t0)
        == .hold(.idle)
    )
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(mode: .excluded), now: t0)
        == .hold(.excludedApp)
    )
    #expect(
      scheduler.triageGate(
        for: observation,
        conditions: conditions(mode: .waitingForPermissions),
        now: t0
      ) == .hold(.waitingForPermissions)
    )
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(mode: .stopped), now: t0)
        == .hold(.notSensing)
    )
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(key: false), now: t0)
        == .hold(.noAPIKey)
    )
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(inFlight: true), now: t0)
        == .hold(.callInFlight)
    )
    #expect(
      scheduler.triageGate(
        for: observation,
        conditions: conditions(mode: .accessibilityOnly),
        now: t0
      ) == .run
    )
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(mode: .screenOnly), now: t0)
        == .run
    )
  }

  @Test func triageIsDebouncedToTheMinimumInterval() {
    var scheduler = MentorScheduler(settings: settings)
    let first = Fixtures.observation(id: 1, at: t0, text: "alpha\nbeta")
    #expect(scheduler.triageGate(for: first, conditions: conditions(), now: t0) == .run)
    scheduler.noteTriageStarted(observation: first, now: t0)

    let second = Fixtures.observation(
      id: 2,
      at: t0 + 5,
      window: "other.swift",
      text: "gamma\ndelta"
    )
    #expect(
      scheduler.triageGate(for: second, conditions: conditions(), now: t0 + 5)
        == .hold(.tooSoon(until: t0 + 20))
    )
    #expect(scheduler.triageGate(for: second, conditions: conditions(), now: t0 + 20) == .run)
  }

  @Test func spendMultiplierStretchesBothIntervals() {
    var scheduler = MentorScheduler(settings: settings)
    let observation = Fixtures.observation(at: t0)
    scheduler.noteTriageStarted(observation: observation, now: t0)
    scheduler.noteMentorStarted(now: t0)
    let slowed = conditions(multiplier: 2)
    let later = Fixtures.observation(id: 2, at: t0 + 25, window: "b.swift", text: "different\ntext")
    #expect(
      scheduler.triageGate(for: later, conditions: slowed, now: t0 + 25)
        == .hold(.tooSoon(until: t0 + 40))
    )
    #expect(scheduler.triageGate(for: later, conditions: slowed, now: t0 + 40) == .run)
    let yes = TriageVerdict(worthALook: true, reason: "x")
    #expect(
      scheduler.mentorGate(triage: yes, context: .notEnforced, conditions: slowed, now: t0 + 130)
        == .hold(.tooSoon(until: t0 + 240))
    )
    #expect(
      scheduler.mentorGate(triage: yes, context: .notEnforced, conditions: slowed, now: t0 + 240)
        == .run
    )
    #expect(scheduler.nextTriageAllowed(multiplier: 0.5) == t0 + 20)
  }

  @Test func nearIdenticalTextInTheSameWindowIsSkipped() {
    var scheduler = MentorScheduler(settings: settings)
    let lines = (1...20).map { "line \($0)" }.joined(separator: "\n")
    let first = Fixtures.observation(id: 1, at: t0, text: lines)
    scheduler.noteTriageStarted(observation: first, now: t0)

    let almostSame = Fixtures.observation(id: 2, at: t0 + 30, text: lines + "\nline 21")
    if case .hold(.nearIdentical(let similarity)) = scheduler.triageGate(
      for: almostSame,
      conditions: conditions(),
      now: t0 + 30
    ) {
      #expect(similarity > 0.9)
    } else {
      Issue.record("expected a near-identical hold")
    }

    let changed = Fixtures.observation(
      id: 3,
      at: t0 + 30,
      text: (1...20).map { "other \($0)" }.joined(separator: "\n")
    )
    #expect(scheduler.triageGate(for: changed, conditions: conditions(), now: t0 + 30) == .run)

    // The same text in a different window is a change moment again.
    let otherWindow = Fixtures.observation(id: 4, at: t0 + 30, window: "b.swift", text: lines)
    #expect(scheduler.triageGate(for: otherWindow, conditions: conditions(), now: t0 + 30) == .run)
  }

  @Test func mentorGateIsASingleDecision() {
    var scheduler = MentorScheduler(settings: settings)
    let no = TriageVerdict(worthALook: false, reason: "reading docs")
    let yes = TriageVerdict(worthALook: true, reason: "repeated manual steps")
    #expect(
      scheduler.mentorGate(triage: no, context: .notEnforced, conditions: conditions(), now: t0)
        == .hold(.triageSaidNo(reason: "reading docs"))
    )
    #expect(
      scheduler.mentorGate(triage: yes, context: .notEnforced, conditions: conditions(), now: t0)
        == .run
    )
    scheduler.noteMentorStarted(now: t0)
    #expect(
      scheduler.mentorGate(
        triage: yes,
        context: .notEnforced,
        conditions: conditions(),
        now: t0 + 60
      ) == .hold(.tooSoon(until: t0 + 120))
    )
    #expect(
      scheduler.mentorGate(
        triage: yes,
        context: .notEnforced,
        conditions: conditions(),
        now: t0 + 120
      ) == .run
    )
    #expect(
      scheduler.mentorGate(
        triage: yes,
        context: .notEnforced,
        conditions: conditions(spend: 1),
        now: t0 + 120
      ) == .hold(.spendCapReached(until: t0 + 3600))
    )
  }

  /// Off means off: suggestions turned off while triage was on the network
  /// hold the mentor tier, however keen triage was, and one turned off while
  /// the mentor tier was on the network keeps its suggestion off the screen,
  /// held for a talked-to toast or not.
  @Test func suggestionsTurnedOffHoldTheMentorTierAndTheSuggestionItMade() {
    var disabled = settings
    disabled.enabled = false
    let off = MentorScheduler(settings: disabled)
    let yes = TriageVerdict(worthALook: true, reason: "repeated manual steps")
    #expect(
      off.mentorGate(triage: yes, context: .notEnforced, conditions: conditions(), now: t0)
        == .hold(.unavailable(.disabled))
    )
    #expect(off.publishGate(madeAt: t0, conditions: conditions(), now: t0) == .disabled)
    #expect(
      off.publishGate(madeAt: t0, conditions: conditions(talkingBack: true), now: t0) == .disabled
    )
  }

  // MARK: Mentorship contexts

  private var contexts: [MentorshipContext] {
    [
      MentorshipContext(name: "writing Swift"),
      MentorshipContext(name: "reading API documentation"),
    ]
  }

  /// The gate's settings for one combination of the switch and the list.
  private func contextSettings(enforcing: Bool, declared: Bool = true) -> MentorSettings {
    var s = settings
    s.onlyMentorInsideContexts = enforcing
    s.contexts = declared ? contexts : []
    return s.validated()
  }

  private func inside(_ name: String) -> ContextPlacement {
    .inside(ContextMatch(contextID: UUID(), name: name))
  }

  @Test func enforcingWithNoContextDeclaredHoldsTriageSoNothingIsSpent() {
    let scheduler = MentorScheduler(settings: contextSettings(enforcing: true, declared: false))
    #expect(
      scheduler.triageGate(for: Fixtures.observation(at: t0), conditions: conditions(), now: t0)
        == .hold(.noContextsDeclared)
    )

    let off = MentorScheduler(settings: contextSettings(enforcing: false, declared: false))
    #expect(
      off.triageGate(for: Fixtures.observation(at: t0), conditions: conditions(), now: t0) == .run
    )
  }

  @Test func enforcingWithAContextDeclaredStillRunsTriage() {
    let scheduler = MentorScheduler(settings: contextSettings(enforcing: true))
    #expect(
      scheduler.triageGate(for: Fixtures.observation(at: t0), conditions: conditions(), now: t0)
        == .run
    )
  }

  @Test func outOfContextNeverReachesTheMentorTierHoweverKeenTriageWas() {
    let scheduler = MentorScheduler(settings: contextSettings(enforcing: true))
    let yes = TriageVerdict(worthALook: true, reason: "repeated manual steps", context: nil)
    let exclusions: [ContextExclusion] = [
      .noMatch(reason: ""),
      .noMatch(reason: "triage answered \"cooking\", which is not declared"),
      .noContextsDeclared,
    ]
    for exclusion in exclusions {
      #expect(
        scheduler.mentorGate(
          triage: yes,
          context: .outside(exclusion),
          conditions: conditions(),
          now: t0
        ) == .hold(.outOfContext(exclusion))
      )
    }
  }

  @Test func insideAContextStillHasToPassEveryOtherCheck() {
    var scheduler = MentorScheduler(settings: contextSettings(enforcing: true))
    let yes = TriageVerdict(
      worthALook: true,
      reason: "repeated manual steps",
      context: "writing Swift"
    )
    let no = TriageVerdict(worthALook: false, reason: "reading", context: "writing Swift")
    let placement = inside("writing Swift")
    #expect(
      scheduler.mentorGate(triage: yes, context: placement, conditions: conditions(), now: t0)
        == .run
    )
    #expect(
      scheduler.mentorGate(triage: no, context: placement, conditions: conditions(), now: t0)
        == .hold(.triageSaidNo(reason: "reading"))
    )
    #expect(
      scheduler.mentorGate(
        triage: yes,
        context: placement,
        conditions: conditions(spend: 1),
        now: t0
      ) == .hold(.spendCapReached(until: t0 + 3600))
    )
    scheduler.noteMentorStarted(now: t0)
    #expect(
      scheduler.mentorGate(triage: yes, context: placement, conditions: conditions(), now: t0 + 60)
        == .hold(.tooSoon(until: t0 + 120))
    )
  }

  @Test func theContextCheckIsMadeBeforeTriagesOwnJudgement() {
    let scheduler = MentorScheduler(settings: contextSettings(enforcing: true))
    let no = TriageVerdict(worthALook: false, reason: "reading", context: nil)
    #expect(
      scheduler.mentorGate(
        triage: no,
        context: .outside(.noMatch(reason: "")),
        conditions: conditions(),
        now: t0
      ) == .hold(.outOfContext(.noMatch(reason: "")))
    )
  }

  @Test func withTheSwitchOffTheContextNeverHoldsTheMentorTier() {
    let scheduler = MentorScheduler(settings: contextSettings(enforcing: false))
    let yes = TriageVerdict(worthALook: true, reason: "x")
    #expect(
      scheduler.mentorGate(triage: yes, context: .notEnforced, conditions: conditions(), now: t0)
        == .run
    )
  }

  @Test func observationsThatQueuedBehindALongCallAreDropped() {
    let scheduler = MentorScheduler(settings: settings)
    let observation = Fixtures.observation(at: t0)
    #expect(scheduler.triageGate(for: observation, conditions: conditions(), now: t0 + 29) == .run)
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(), now: t0 + 31)
        == .hold(.stale(age: 31))
    )
  }

  /// The captain's rule for a suggestion that arrives mid-exchange: it is
  /// held, never shown over the toast being talked to, and when the
  /// exchange ends it is shown if still fresh, otherwise it expires unseen.
  @Test func aSuggestionMadeWhileTalkingBackIsHeldThenShownOrExpired() {
    let scheduler = MentorScheduler(settings: settings)
    #expect(scheduler.publishGate(madeAt: t0, conditions: conditions(), now: t0) == .show)
    #expect(
      scheduler.publishGate(madeAt: t0, conditions: conditions(talkingBack: true), now: t0) == .hold
    )
    #expect(
      scheduler.publishGate(madeAt: t0, conditions: conditions(talkingBack: true), now: t0 + 120)
        == .hold
    )
    #expect(
      scheduler.publishGate(
        madeAt: t0,
        conditions: conditions(),
        now: t0 + MentorScheduler.maxObservationAge
      ) == .show
    )
    #expect(
      scheduler.publishGate(madeAt: t0, conditions: conditions(), now: t0 + 31) == .expired(age: 31)
    )
    // Talking back changes nothing about what is triaged or mentored.
    #expect(
      scheduler.triageGate(
        for: Fixtures.observation(at: t0),
        conditions: conditions(talkingBack: true),
        now: t0
      ) == .run
    )
  }

  // MARK: Delivery gate

  private func payload(
    title: String = "Use --filter",
    body: String = "Run one suite.",
    category: SuggestionCategory = .shortcut,
    confidence: Double = 0.9
  ) -> MentorVerdict.Payload {
    MentorVerdict.Payload(
      title: title,
      body: body,
      explanation: "swift test --filter Name",
      category: category,
      confidence: confidence
    )
  }

  /// The delivery gate's answer for `payload` about Xcode, under `settings`,
  /// with `strongestGoal` standing.
  private func deliveryGate(
    _ payload: MentorVerdict.Payload,
    settings: MentorSettings? = nil,
    strongestGoal: String? = nil
  ) -> MentorScheduler.DeliveryGate {
    MentorScheduler(settings: settings ?? self.settings).deliveryGate(
      for: payload,
      bundleID: "com.apple.dt.Xcode",
      strongestGoal: strongestGoal,
      now: t0
    )
  }

  @Test func aSuggestionWithWordsConfidenceAndNothingKeepingItQuietIsDelivered() {
    #expect(deliveryGate(payload()) == .deliver)
    #expect(deliveryGate(payload(category: .lessEfficient), strongestGoal: "ship it") == .deliver)
  }

  @Test func aSuggestionWithAnEmptyTitleOrBodyIsDroppedAsAnError() {
    #expect(deliveryGate(payload(title: " ", category: .risk)) == .drop(.blank(.risk)))
    #expect(deliveryGate(payload(body: "\n", category: .risk)) == .drop(.blank(.risk)))
    let hold = MentorScheduler.DeliveryHold.blank(.risk)
    #expect(hold.outcome == .error)
    #expect(
      hold.detail(title: " ")
        == "Little Owl's reply had a risk suggestion with an empty title or body"
    )
  }

  @Test func aSuggestionBelowTheConfidenceThresholdIsDropped() {
    var strict = settings
    strict.minimumConfidence = 0.7
    #expect(
      deliveryGate(payload(confidence: 0.5), settings: strict) == .drop(.belowConfidence(0.5))
    )
    #expect(deliveryGate(payload(confidence: 0.7), settings: strict) == .deliver)
    let hold = MentorScheduler.DeliveryHold.belowConfidence(0.5)
    #expect(hold.outcome == .belowConfidence)
    #expect(hold.detail(title: "Use --filter") == "Use --filter (confidence 50%)")
  }

  @Test func aCategoryKeptQuietForTheAppIsDroppedAsSuppressed() {
    let never = NeverRule(
      bundleID: "com.apple.dt.Xcode",
      appName: "Xcode",
      category: .tool,
      createdAt: t0
    )
    var quiet = settings
    quiet.neverRules = [never]
    quiet.snoozes = [
      Snooze(bundleID: "com.apple.dt.Xcode", appName: "Xcode", category: .workflow, until: t0 + 60)
    ]
    #expect(
      deliveryGate(payload(category: .tool), settings: quiet) == .drop(.suppressed(.never(never)))
    )
    #expect(
      deliveryGate(payload(category: .workflow), settings: quiet)
        == .drop(.suppressed(.snoozed(until: t0 + 60)))
    )
    #expect(deliveryGate(payload(category: .shortcut), settings: quiet) == .deliver)
    let hold = MentorScheduler.DeliveryHold.suppressed(.never(never))
    #expect(hold.outcome == .suppressed)
    #expect(hold.detail(title: "Use --filter") == "Use --filter (never for this app)")
  }

  @Test func aGoalKindWithNoGoalToJudgeAgainstIsDroppedAsSuppressed() {
    #expect(deliveryGate(payload(category: .wontAchieveGoal)) == .drop(.noGoalToJudgeAgainst))
    #expect(
      deliveryGate(payload(category: .wontAchieveGoal), strongestGoal: "ship it") == .deliver
    )
    let hold = MentorScheduler.DeliveryHold.noGoalToJudgeAgainst
    #expect(hold.outcome == .suppressed)
    #expect(hold.detail(title: "Use --filter") == "Use --filter (no goal to judge against)")
  }

  /// A reply that fails several checks is journaled with the first it fails:
  /// words, then confidence, then the rules, then the goal.
  @Test func aSuggestionIsDroppedForTheFirstCheckItFails() {
    let never = NeverRule(
      bundleID: "com.apple.dt.Xcode",
      appName: "Xcode",
      category: .wontAchieveGoal,
      createdAt: t0
    )
    var strict = settings
    strict.minimumConfidence = 0.7
    strict.neverRules = [never]
    #expect(
      deliveryGate(
        payload(title: "", category: .wontAchieveGoal, confidence: 0.1),
        settings: strict
      )
        == .drop(.blank(.wontAchieveGoal))
    )
    #expect(
      deliveryGate(payload(category: .wontAchieveGoal, confidence: 0.1), settings: strict)
        == .drop(.belowConfidence(0.1))
    )
    #expect(
      deliveryGate(payload(category: .wontAchieveGoal), settings: strict)
        == .drop(.suppressed(.never(never)))
    )
  }

  @Test func spendCapStopsTriageUntilTheHourRollsOver() {
    let scheduler = MentorScheduler(settings: settings)
    let observation = Fixtures.observation(at: t0)
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(spend: 1.0), now: t0)
        == .hold(.spendCapReached(until: t0 + 3600))
    )
    #expect(
      scheduler.triageGate(for: observation, conditions: conditions(spend: 0.99), now: t0) == .run
    )
  }

  @Test func lineSimilarityIgnoresCaseWhitespaceAndOrder() {
    #expect(TextSimilarity.lineJaccard("A\nB\nC", "c\n b \na") == 1)
    #expect(TextSimilarity.lineJaccard("a\nb", "c\nd") == 0)
    #expect(TextSimilarity.lineJaccard("", "") == 1)
    #expect(TextSimilarity.lineJaccard("a\nb\nc\nd", "a\nb\nc\ne") == 0.6)
  }
}
