import Foundation

/// Pure decision logic for when each tier runs.
///
/// Three gates, each a single function: `triageGate` decides whether an
/// observation is a change moment worth a triage call, `mentorGate` is the
/// yes-or-no between triage's verdict and the mentor tier, and `refreshGate`
/// decides whether the understanding needs a refresh call of its own. The
/// declared mentorship contexts are enforced in these three functions and
/// nowhere else: an enforced but empty list holds triage, and an
/// out-of-context placement holds the mentor tier and the refresh. Three smaller
/// ones follow the calls: `deliveryGate` decides whether the suggestion a mentor
/// reply carries is worth showing at all, `publishGate` whether a finished
/// suggestion may be shown now, and `followUpGate` whether a question the user
/// asked may be sent. `callGate` is the last word before anything reaches the
/// network.
///
/// Consent (`Consent`) outranks everything: until the person allows Athina to
/// watch and send, every gate holds, whatever the mode, the key, or the
/// settings say, and a suggestion whose call was sent before a withdrawal is
/// never shown, whether or not Allow came again.
/// Pause holds everything that carries the screen the moment it is chosen,
/// ahead of the mode, and work begun before a pause, a withdrawal or Delete
/// Everything sends nothing more. Nothing of what Delete Everything deleted is
/// sent or shown.
public struct MentorScheduler: Equatable, Sendable {
  /// What the loop knows about the world when it asks a gate.
  public struct Conditions: Equatable, Sendable {
    /// The sensing mode the loop last heard.
    public var mode: SensingMode
    /// The person has allowed Athina to watch and send (`Consent.grants`).
    public var consented: Bool
    /// Whether the loop holds a key for the chosen provider.
    public var hasAPIKey: Bool
    /// Whether the loop holds a TypeSafe key, which triage needs.
    public var hasTriageKey: Bool
    /// Whether a model call is in progress.
    public var callInFlight: Bool
    /// A toast the user has talked to is up: from the key going down until
    /// that toast is closed, so its answer can be read.
    public var talkingBack: Bool
    /// The person has paused Athina, which the loop hears from the app ahead
    /// of the mode.
    public var paused: Bool
    /// The work being gated began, or its screen was captured, before the
    /// last pause, withdrawal or Delete Everything.
    public var interrupted: Bool
    /// Consent was withdrawn after the work being gated began, whether or not
    /// it was allowed again.
    public var withdrawnSince: Bool
    /// Delete Everything came after the work being gated began, or deleted
    /// what it is about.
    public var clearedSince: Bool
    /// Spend this hour as a fraction of the cap (1 or more means capped).
    public var spendFraction: Double
    /// How much slower the cadences currently run because of spend.
    public var cadenceMultiplier: Double
    /// When the spend bucket rolls over.
    public var nextHourStart: Date

    /// Creates conditions; by default nothing is in flight, nobody is
    /// talking back, nothing is paused, interrupted, withdrawn or cleared,
    /// nothing is spent, and cadences run at their settings.
    public init(
      mode: SensingMode,
      consented: Bool,
      hasAPIKey: Bool,
      hasTriageKey: Bool = true,
      callInFlight: Bool = false,
      talkingBack: Bool = false,
      paused: Bool = false,
      interrupted: Bool = false,
      withdrawnSince: Bool = false,
      clearedSince: Bool = false,
      spendFraction: Double = 0,
      cadenceMultiplier: Double = 1,
      nextHourStart: Date
    ) {
      self.mode = mode
      self.consented = consented
      self.hasAPIKey = hasAPIKey
      self.hasTriageKey = hasTriageKey
      self.callInFlight = callInFlight
      self.talkingBack = talkingBack
      self.paused = paused
      self.interrupted = interrupted
      self.withdrawnSince = withdrawnSince
      self.clearedSince = clearedSince
      self.spendFraction = spendFraction
      self.cadenceMultiplier = cadenceMultiplier
      self.nextHourStart = nextHourStart
    }
  }

  /// Why triage did not run for an observation.
  public enum Hold: Codable, Equatable, Sendable {
    /// The person has not allowed Athina to watch and send, or withdrew it.
    case noConsent
    case disabled
    case noAPIKey
    /// No TypeSafe key is saved, so nothing can be triaged.
    case noTriageKey
    case paused
    /// It began before the last pause, withdrawal or Delete Everything.
    case interrupted
    case idle
    case excludedApp
    case waitingForPermissions
    case notSensing
    case callInFlight
    case spendCapReached(until: Date)
    case notAChangeMoment(CaptureReason)
    /// Contexts are enforced and none is declared, so nowhere is inside.
    case noContextsDeclared
    /// The observation waited in the queue behind a long call and no longer shows the present.
    case stale(age: TimeInterval)
    case tooSoon(until: Date)
    case nearIdentical(similarity: Double)

    /// A short lowercase phrase for the hold, as the debug panel shows it; a
    /// held follow-up journals it as its error.
    ///
    /// Rows journaled under an earlier phrase are still read back by it
    /// (`UserFacing`), so changing one keeps the old phrase there.
    public var label: String {
      switch self {
      case .noConsent: "not allowed to watch and send"
      case .disabled: "suggestions are off in Settings"
      case .noAPIKey: "no API key"
      case .noTriageKey: "no TypeSafe key"
      case .paused: "paused"
      case .interrupted: "from before a pause, a withdrawal or Delete Everything"
      case .idle: "idle"
      case .excludedApp: "excluded app"
      case .waitingForPermissions: "waiting for permissions"
      case .notSensing: "not sensing"
      case .callInFlight: "a call is in flight"
      case .spendCapReached(let until):
        "spend cap reached until \(until.formatted(date: .omitted, time: .shortened))"
      case .notAChangeMoment(let reason): "not a change moment (\(reason.label))"
      case .noContextsDeclared: "only mentoring inside declared contexts, and none is declared"
      case .stale(let age): "observation is \(Int(age))s old"
      case .tooSoon(let until):
        "too soon, next at \(until.formatted(date: .omitted, time: .standard))"
      case .nearIdentical(let similarity):
        "screen text \(Int((similarity * 100).rounded()))% the same as last triaged"
      }
    }
  }

  /// Observations older than this when they reach the gate are dropped:
  /// they queued behind a long mentor call and describe a screen that is gone.
  public static let maxObservationAge: TimeInterval = 30

  /// The triage gate's answer: run triage on the observation, or hold it
  /// and why.
  public enum TriageGate: Equatable, Sendable {
    case run
    case hold(Hold)
  }

  /// Why the mentor tier did not run after triage.
  public enum MentorHold: Equatable, Sendable {
    /// Consent was withdrawn while triage ran.
    case noConsent
    /// Suggestions were turned off or Athina was paused while triage ran, or
    /// what triage read came before a pause, a withdrawal or Delete
    /// Everything.
    case unavailable(Hold)
    /// Triage placed the activity outside every declared context.
    case outOfContext(ContextExclusion)
    case triageSaidNo(reason: String)
    case tooSoon(until: Date)
    case spendCapReached(until: Date)

    /// A short phrase for the hold, as the debug panel shows it.
    public var label: String {
      switch self {
      case .noConsent: Hold.noConsent.label
      case .unavailable(let hold): hold.label
      case .outOfContext(let exclusion): "outside every declared context (\(exclusion.label))"
      case .triageSaidNo(let reason): "first look passed: \(reason)"
      case .tooSoon(let until):
        "too soon, next at \(until.formatted(date: .omitted, time: .standard))"
      case .spendCapReached(let until):
        "spend cap reached until \(until.formatted(date: .omitted, time: .shortened))"
      }
    }
  }

  /// The mentor gate's answer: run the mentor tier, or hold it and why.
  public enum MentorGate: Equatable, Sendable {
    case run
    case hold(MentorHold)
  }

  /// Why the suggestion a mentor reply carries is dropped rather than
  /// delivered.
  public enum DeliveryHold: Equatable, Sendable {
    /// Its title or body has no words: structured output guarantees the fields
    /// exist, not that they say anything, and a toast with no words is noise.
    case blank(SuggestionCategory)
    /// The model's confidence is under `MentorSettings.minimumConfidence`.
    case belowConfidence(Double)
    /// Not Now or Never for This keeps its category quiet for the app.
    case suppressed(SuppressionRules.Reason)
    /// Its category judges the approach against a goal, and no goal stands to
    /// judge it against.
    case noGoalToJudgeAgainst

    /// The outcome the mentor call is journaled with.
    public var outcome: ModelCallOutcome {
      switch self {
      case .blank: .error
      case .belowConfidence: .belowConfidence
      case .suppressed, .noGoalToJudgeAgainst: .suppressed
      }
    }

    /// The call log's detail for a dropped suggestion titled `title`.
    public func detail(title: String) -> String {
      switch self {
      case .blank(let category):
        "Owlside's reply had a \(category.rawValue) suggestion with an empty title or body"
      case .belowConfidence(let confidence):
        "\(title) (confidence \(Int((confidence * 100).rounded()))%)"
      case .suppressed(let reason): "\(title) (\(reason.label))"
      case .noGoalToJudgeAgainst: "\(title) (no goal to judge against)"
      }
    }
  }

  /// The delivery gate's answer: deliver the suggestion, or drop it and why.
  public enum DeliveryGate: Equatable, Sendable {
    case deliver
    case drop(DeliveryHold)
  }

  /// Whether a suggestion the mentor tier has just made may be shown.
  public enum PublishGate: Equatable, Sendable {
    case show
    /// The user is talking back to the toast that is up; another toast
    /// would cut the exchange off, so this one waits for it to end.
    case hold
    /// It waited out an exchange and describes a screen that is gone.
    case expired(age: TimeInterval)
    /// Consent was withdrawn after its work began, so it is never shown,
    /// whether or not Allow came again.
    case withdrawn
    /// Athina is paused as it finishes, so it is never shown.
    case paused
    /// Suggestions are off in Settings as it finishes, so it is never shown.
    case disabled
    /// Delete Everything came after its work began, so nothing is left of it
    /// to show or to journal.
    case cleared
  }

  /// Whether a follow-up question may go to the mentor tier.
  ///
  /// A held question is journaled with the reason and never sent; a waiting one
  /// is asked once the call in flight returns. A dropped one is neither sent
  /// nor journaled.
  public enum FollowUpGate: Equatable, Sendable {
    case run
    case wait
    /// Delete Everything deleted what it is about.
    case drop
    case hold(Hold)
  }

  /// The settings every gate reads; the loop replaces them when they change.
  public var settings: MentorSettings
  /// When the last triage call started, or nil before the first; the triage
  /// cadence counts from it.
  public private(set) var lastTriageAt: Date?
  /// The window signature of the last observation sent to triage, or nil
  /// before the first.
  public private(set) var lastTriagedWindow: String?
  /// The OCR text of the last observation sent to triage, which a new one of
  /// the same window must differ from enough to be triaged.
  public private(set) var lastTriagedText: String?
  /// When the last mentor call started, or nil before the first; the mentor
  /// cadence counts from it.
  public private(set) var lastMentorAt: Date?

  /// Creates a scheduler that has seen no calls yet.
  public init(settings: MentorSettings) {
    self.settings = settings
  }

  // MARK: Triage gate

  /// Whether this observation is a change moment worth a triage call.
  public func triageGate(
    for observation: ActivityObservation,
    conditions: Conditions,
    now: Date
  ) -> TriageGate {
    if let hold = availabilityHold(conditions: conditions) { return .hold(hold) }
    if let hold = triageKeyHold(conditions: conditions) { return .hold(hold) }
    if let hold = contextHold() { return .hold(hold) }
    if conditions.callInFlight { return .hold(.callInFlight) }
    guard observation.reason.isChangeMoment else {
      return .hold(.notAChangeMoment(observation.reason))
    }
    let age = now.timeIntervalSince(observation.timestamp)
    if age > MentorScheduler.maxObservationAge { return .hold(.stale(age: age)) }
    if let next = nextTriageAllowed(multiplier: conditions.cadenceMultiplier), next > now {
      return .hold(.tooSoon(until: next))
    }
    if let lastTriagedWindow,
      let lastTriagedText,
      lastTriagedWindow == observation.focus.windowSignature
    {
      let similarity = TextSimilarity.lineJaccard(lastTriagedText, observation.ocrText)
      if similarity >= settings.triageSimilarityThreshold {
        return .hold(.nearIdentical(similarity: similarity))
      }
    }
    return .run
  }

  /// Everything that blocks every tier regardless of the observation.
  ///
  /// Consent is checked first, on its own, so a mode that has not yet
  /// caught up with a withdrawal cannot let a call through.
  public func availabilityHold(conditions: Conditions) -> Hold? {
    if let hold = MentorScheduler.callGate(consented: conditions.consented) { return hold }
    guard settings.enabled else { return .disabled }
    if let hold = MentorScheduler.screenHold(conditions: conditions) { return hold }
    switch conditions.mode {
    case .paused: return .paused
    case .idle: return .idle
    case .excluded: return .excludedApp
    case .waitingForPermissions: return .waitingForPermissions
    case .waitingForConsent: return .noConsent
    case .stopped: return .notSensing
    case .watching, .accessibilityOnly, .screenOnly: break
    }
    guard conditions.hasAPIKey else { return .noAPIKey }
    if conditions.spendFraction >= 1 { return .spendCapReached(until: conditions.nextHourStart) }
    return nil
  }

  /// What a missing TypeSafe key decides: nothing can be triaged.
  ///
  /// Neither triage nor the understanding's own refresh runs, and Athina
  /// waits for the key. A question about a suggestion already made still
  /// goes to the chosen provider.
  public func triageKeyHold(conditions: Conditions) -> Hold? {
    conditions.hasTriageKey ? nil : .noTriageKey
  }

  /// What the declared contexts decide before any call: enforcing an empty
  /// list means no activity can ever be inside, so no tier should spend
  /// anything.
  public func contextHold() -> Hold? {
    guard settings.onlyMentorInsideContexts, settings.contexts.isEmpty else { return nil }
    return .noContextsDeclared
  }

  /// Records that a triage call started on `observation` at `now`, for the
  /// triage cadence and the near-identical check.
  public mutating func noteTriageStarted(observation: ActivityObservation, now: Date) {
    lastTriageAt = now
    lastTriagedWindow = observation.focus.windowSignature
    lastTriagedText = observation.ocrText
  }

  /// When the next triage call may start, or nil when none has run yet.
  public func nextTriageAllowed(multiplier: Double) -> Date? {
    lastTriageAt?.addingTimeInterval(settings.triageMinInterval * max(1, multiplier))
  }

  // MARK: Mentor gate

  /// The single yes-or-no between triage and the mentor tier.
  ///
  /// Consent, suggestions being on, and the screen holds are asked again, as
  /// every tier asks them, since any can change while triage runs. The
  /// context placement is checked next: while the user enforces contexts, an
  /// activity outside them can never produce a suggestion, whatever else
  /// triage thought of it.
  public func mentorGate(
    triage: TriageVerdict,
    context: ContextPlacement,
    conditions: Conditions,
    now: Date
  ) -> MentorGate {
    if MentorScheduler.callGate(consented: conditions.consented) != nil { return .hold(.noConsent) }
    guard settings.enabled else { return .hold(.unavailable(.disabled)) }
    if let hold = MentorScheduler.screenHold(conditions: conditions) {
      return .hold(.unavailable(hold))
    }
    if case .outside(let exclusion) = context { return .hold(.outOfContext(exclusion)) }
    guard triage.worthALook else { return .hold(.triageSaidNo(reason: triage.reason)) }
    if conditions.spendFraction >= 1 {
      return .hold(.spendCapReached(until: conditions.nextHourStart))
    }
    if let next = nextMentorAllowed(multiplier: conditions.cadenceMultiplier), next > now {
      return .hold(.tooSoon(until: next))
    }
    return .run
  }

  /// Records that a mentor call started at `now`, which the mentor cadence
  /// counts from.
  public mutating func noteMentorStarted(now: Date) {
    lastMentorAt = now
  }

  // MARK: Delivery gate

  /// Whether the suggestion a mentor reply carries is worth delivering: it has
  /// words, it is confident enough, its category is not kept quiet for the
  /// app, and a goal category has a goal to judge against.
  ///
  /// A suggestion that fails several checks is dropped for the first, in that
  /// order. `strongestGoal` is the goal the mentor call was shown, and `now` is
  /// when its request was built, which a snooze is measured against.
  public func deliveryGate(
    for payload: MentorVerdict.Payload,
    bundleID: String?,
    strongestGoal: String?,
    now: Date
  ) -> DeliveryGate {
    if payload.isBlank { return .drop(.blank(payload.category)) }
    if payload.confidence < settings.minimumConfidence {
      return .drop(.belowConfidence(payload.confidence))
    }
    if let reason = settings.suppression(for: payload.category, bundleID: bundleID, now: now) {
      return .drop(.suppressed(reason))
    }
    if payload.category.judgesAgainstGoal, strongestGoal == nil {
      return .drop(.noGoalToJudgeAgainst)
    }
    return .deliver
  }

  // MARK: Publish gate

  /// The yes-or-no between a finished mentor call and the toast.
  ///
  /// A suggestion made while a talked-to toast is up is held so that toast, the
  /// recording, the pending answer, and the answer on screen stay as they are;
  /// when that toast closes it is shown, unless it waited longer than
  /// `maxObservationAge`, in which case it expires unseen. One finished while
  /// Athina is paused or its suggestions are off is never shown, nor is one
  /// whose work began before a withdrawal or Delete Everything.
  public func publishGate(madeAt: Date, conditions: Conditions, now: Date) -> PublishGate {
    if conditions.clearedSince { return .cleared }
    if MentorScheduler.callGate(consented: conditions.consented) != nil { return .withdrawn }
    if conditions.withdrawnSince { return .withdrawn }
    if conditions.paused { return .paused }
    guard settings.enabled else { return .disabled }
    if conditions.talkingBack { return .hold }
    let age = now.timeIntervalSince(madeAt)
    if age > MentorScheduler.maxObservationAge { return .expired(age: age) }
    return .show
  }

  /// Whether a published suggestion may still go on screen as it reaches the
  /// app, which can have withdrawn consent or paused since it was published.
  public static func mayStillShow(consented: Bool, paused: Bool) -> Bool {
    callGate(consented: consented) == nil && !paused
  }

  // MARK: Follow-up gate

  /// The user asked, so there is no debounce and no context question: only
  /// what blocks every tier (off, paused, idle, excluded, no key, the spend
  /// cap) holds it, and a call already in flight makes it wait its turn.
  ///
  /// One about what Delete Everything deleted is dropped.
  public func followUpGate(conditions: Conditions) -> FollowUpGate {
    if conditions.clearedSince { return .drop }
    if let hold = availabilityHold(conditions: conditions) { return .hold(hold) }
    if conditions.callInFlight { return .wait }
    return .run
  }

  // MARK: Call gate

  /// Whether any call at all may be made: nil when one may, otherwise why
  /// not.
  ///
  /// It is made on every call whichever path it came by, Test Connection
  /// included, and every other gate asks it first.
  public static func callGate(consented: Bool) -> Hold? {
    consented ? nil : .noConsent
  }

  /// The last check before a request of one tier reaches the network: nil
  /// when it may go, otherwise why not.
  ///
  /// Test Connection carries no screen, so consent alone decides it. Every
  /// other request is also held while paused, when it was begun before the
  /// last pause, withdrawal or Delete Everything, and when it is about what
  /// Delete Everything deleted.
  public static func callGate(for tier: ModelTier, conditions: Conditions) -> Hold? {
    if let hold = callGate(consented: conditions.consented) { return hold }
    return tier == .test ? nil : screenHold(conditions: conditions)
  }

  /// What holds anything that carries the screen, whatever the mode has
  /// caught up with.
  private static func screenHold(conditions: Conditions) -> Hold? {
    if conditions.paused { return .paused }
    if conditions.interrupted || conditions.clearedSince { return .interrupted }
    return nil
  }

  /// Returns when the next mentor call may start, its interval stretched by
  /// the spend multiplier, or nil when none has run yet.
  public func nextMentorAllowed(multiplier: Double) -> Date? {
    lastMentorAt?.addingTimeInterval(settings.mentorMinInterval * max(1, multiplier))
  }

  // MARK: What a request may carry

  /// The recent events a request may carry, of `newestFirst` as the journal
  /// reads them: none journaled during a pause, which runs from its event to
  /// the resume or to the next launch.
  static func eventsToSend(_ newestFirst: [JournalEvent]) -> [JournalEvent] {
    let oldestFirst = Array(newestFirst.reversed())
    // A resume with no pause before it ends one that began earlier.
    var paused = oldestFirst.first { $0.kind == .paused || $0.kind == .resumed }?.kind == .resumed
    var sendable: [JournalEvent] = []
    for event in oldestFirst {
      if event.kind == .resumed || event.kind == .started { paused = false }
      if !paused { sendable.append(event) }
      if event.kind == .paused { paused = true }
    }
    return sendable.reversed()
  }

  /// The exchange a follow-up may carry, of `exchange`: no question that was
  /// held for a pause.
  static func exchangeToSend(_ exchange: [FollowUp]) -> [FollowUp] {
    exchange.filter { $0.error != Hold.paused.label }
  }

  // MARK: Refresh gate

  /// Why the understanding was not refreshed by a call of its own.
  public enum RefreshHold: Equatable, Sendable {
    /// Something holds every tier: off, paused, idle, an excluded app,
    /// missing permissions, no key, the spend cap, or contexts enforced
    /// with none declared.
    case unavailable(Hold)
    /// Contexts are enforced and triage placed the frontmost app outside
    /// every declared one.
    case outOfContext(ContextExclusion)
    /// Contexts are enforced and triage has not placed the frontmost app
    /// since it came to the front, so nothing says the work is inside one.
    case notPlacedInAContext
    case callInFlight
    /// A mentor call or an earlier refresh already rewrote the record
    /// recently enough; `until` is when it comes due if use carries on.
    case notDue(until: Date)
    /// Nothing has been observed yet, so there is nothing to fold in.
    case noNewActivity

    /// A short lowercase phrase for the hold, as the debug panel and the
    /// understanding card show it.
    public var label: String {
      switch self {
      case .unavailable(let hold): hold.label
      case .outOfContext(let exclusion): "outside every declared context (\(exclusion.label))"
      case .notPlacedInAContext: "not yet placed in a declared context"
      case .callInFlight: "a call is in flight"
      case .notDue(let until):
        "not due, next at \(until.formatted(date: .omitted, time: .standard))"
      case .noNewActivity: "nothing observed yet"
      }
    }
  }

  /// The refresh gate's answer: refresh now, or hold and why.
  public enum RefreshGate: Equatable, Sendable {
    /// Refresh now, folding in everything since the period began.
    case run(since: Date)
    case hold(RefreshHold)
  }

  /// Whether the understanding needs a refresh call of its own right now.
  ///
  /// Every mentor call rewrites the record on the way past, so this only
  /// fires after a whole refresh interval of active use with no mentor call
  /// in it. `period` counts that use (`RefreshPeriod`), as the loop last
  /// counted it through `now`: it begins at the record's last write, or at
  /// the first activity seen when there is no record, so the very first
  /// observation of a session never buys a call of its own, and no period at
  /// all means nothing is due. A break, a pause, a sleeping Mac, or a closed
  /// app counts for nothing, so returning from one never buys a call over the
  /// few screens since. A refresh attempt starts the count over
  /// whatever came of it (`RefreshPeriod.restarted(at:)`), like the other
  /// tiers' minimum intervals, so a failed call is not retried on every
  /// observation.
  ///
  /// `context` is triage's latest placement of the frontmost app, or nil
  /// when it has not placed that app. While contexts are enforced the record
  /// is only ever written from inside one: the mentor tier never runs
  /// outside, and this gate waits until the frontmost app is placed inside.
  public func refreshGate(
    conditions: Conditions,
    context: ContextPlacement?,
    period: RefreshPeriod?,
    lastActivityAt: Date?,
    now: Date
  ) -> RefreshGate {
    if let hold = availabilityHold(conditions: conditions) { return .hold(.unavailable(hold)) }
    if let hold = triageKeyHold(conditions: conditions) { return .hold(.unavailable(hold)) }
    if let hold = contextHold() { return .hold(.unavailable(hold)) }
    if let hold = placementHold(context) { return .hold(hold) }
    if conditions.callInFlight { return .hold(.callInFlight) }
    guard let period, lastActivityAt != nil else { return .hold(.noNewActivity) }
    if let next = nextRefreshAllowed(
      after: period,
      mode: conditions.mode,
      multiplier: conditions.cadenceMultiplier
    ),
      next > now
    {
      return .hold(.notDue(until: next))
    }
    return .run(since: period.startedAt)
  }

  /// What the latest placement decides for the refresh while contexts are
  /// enforced.
  ///
  /// No verdict for the frontmost app, or one reached while the switch was off,
  /// counts as outside: enforcement fails closed here as it does at the mentor
  /// gate.
  private func placementHold(_ context: ContextPlacement?) -> RefreshHold? {
    guard settings.onlyMentorInsideContexts else { return nil }
    switch context {
    case .inside: return nil
    case .outside(let exclusion): return .outOfContext(exclusion)
    case .notEnforced, nil: return .notPlacedInAContext
    }
  }

  /// When the next refresh call may start if use carries on unbroken: once the
  /// period has counted a whole interval of active use.
  ///
  /// Nil before any period has begun, and while `mode` counts none, since
  /// nothing comes due until the user is back. `period` must have been counted
  /// whenever the mode last changed, as the loop does.
  public func nextRefreshAllowed(
    after period: RefreshPeriod?,
    mode: SensingMode,
    multiplier: Double
  ) -> Date? {
    guard let period, mode.capturesFrames else { return nil }
    let interval = settings.understandingRefreshInterval * max(1, multiplier)
    return period.countedAt.addingTimeInterval(interval - period.activeUse)
  }
}

/// How far the understanding's refresh interval has run.
///
/// Only active use counts: time the Mac is awake in a mode that captures the
/// screen, and so leaves screens for a refresh to read; never paused, idle, on
/// an excluded app, waiting for permissions, asleep, or with the app closed.
/// The loop keeps it in the journal, so a relaunch carries on counting.
public struct RefreshPeriod: Equatable, Sendable {
  /// When the period began: the record's last write, or the first activity seen
  /// with no record.
  ///
  /// A refresh reads the screens since then.
  public var startedAt: Date
  /// Active use counted toward the next refresh since the period began, or
  /// since the last refresh attempt when one came after that.
  public var activeUse: TimeInterval
  /// When `activeUse` was last brought up to date.
  public var countedAt: Date

  /// Creates a period begun at `startedAt`, counted through `countedAt`,
  /// which defaults to the start.
  public init(startedAt: Date, activeUse: TimeInterval = 0, countedAt: Date? = nil) {
    self.startedAt = startedAt
    self.activeUse = activeUse
    self.countedAt = countedAt ?? startedAt
  }

  /// The period counted through `now`, with all the time since the last count
  /// spent in `mode`.
  ///
  /// `awake` is how long the Mac was awake since that count, on a clock that
  /// stops while it sleeps, or nil when that is unknown, as right after a
  /// launch. Only the smaller of it and the wall-clock gap counts, so a closed
  /// lid counts for nothing even when the mode never left one that captures the
  /// screen.
  public func counted(
    through now: Date,
    awake: TimeInterval?,
    in mode: SensingMode
  ) -> RefreshPeriod {
    var counted = self
    if mode.capturesFrames, let awake {
      counted.activeUse += max(0, min(now.timeIntervalSince(countedAt), awake))
    }
    counted.countedAt = max(countedAt, now)
    return counted
  }

  /// The same period with its count started over at `now`, as a refresh attempt
  /// leaves it.
  ///
  /// Its screens still reach back to `startedAt`.
  public func restarted(at now: Date) -> RefreshPeriod {
    RefreshPeriod(startedAt: startedAt, activeUse: 0, countedAt: now)
  }
}

extension CaptureReason {
  /// Focus changes, input settling, and manual captures are change moments;
  /// the floor cadence is not.
  public var isChangeMoment: Bool {
    switch self {
    case .focusChange, .inputSettled, .manual: true
    case .floor: false
    }
  }
}

/// Cheap text comparison for the near-identical rule.
public enum TextSimilarity {
  /// Non-empty trimmed lines, lowercased.
  public static func lines(_ text: String) -> Set<String> {
    var result = Set<String>()
    for line in text.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces).lowercased()
      if !trimmed.isEmpty { result.insert(trimmed) }
    }
    return result
  }

  /// Jaccard similarity of the two texts' line sets: 1 when identical, 0 when disjoint.
  public static func lineJaccard(_ a: String, _ b: String) -> Double {
    let left = lines(a)
    let right = lines(b)
    let union = left.union(right)
    guard !union.isEmpty else { return 1 }
    return Double(left.intersection(right).count) / Double(union.count)
  }
}
