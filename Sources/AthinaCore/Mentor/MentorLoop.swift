import Foundation
import OSLog

/// Subscribes to the sensing stream, runs the tiers behind
/// `MentorScheduler`'s gates, accounts spend, and publishes suggestions.
///
/// Everything that reaches the network passes through `perform`: triage to
/// TypeSafe with the TypeSafe key, every other call to the provider in force
/// with its key. Both keys are read here and nowhere else. Prompt text is
/// never journaled or logged.
///
/// With a replay client (`ClaudeClient.isReplay`) no key is read at all, every
/// call is journaled as a replay with zero cost, and none of them counts
/// toward the hour's spend or its cap.
public actor MentorLoop {
  /// How long a triage call may take, in seconds.
  public static let triageTimeout: TimeInterval = 30
  /// How long a Test Connection call may take, in seconds.
  public static let testTimeout: TimeInterval = 30
  /// Output tokens a second a reply is assumed to arrive at, under the rate
  /// measured on Opus 5 (docs/mentor-loop.md "Standing understanding"), so a
  /// reply that runs to max_tokens still finishes inside its timeout.
  public static let outputTokensPerSecond = 15.0

  /// The timeout for a call whose reply may run to `maxTokens`, never past
  /// the client's own cap on a whole call.
  public static func timeout(forReplyOf maxTokens: Int) -> TimeInterval {
    min(AnthropicClient.resourceTimeout, 30 + Double(maxTokens) / outputTokensPerSecond)
  }
  /// Mentor replies include adaptive thinking, which counts against this.
  ///
  /// They now also carry the rewritten understanding.
  public static let mentorMaxTokens = 8000
  /// A follow-up answer is a few short sentences, plus the same thinking.
  public static let followUpMaxTokens = 3000
  /// What a reply keeps for adaptive thinking, which every default model but
  /// Haiku spends and which counts against max_tokens.
  ///
  /// The budget's range is sized so a mentor reply keeps this beside the
  /// suggestion and a record at the top of the range.
  public static let thinkingAllowance = 3000
  /// The JSON around the record and the reason sentence in a refresh reply.
  public static let understandingReplyOverhead = 1000

  /// A refresh reply is the record at its budget, the JSON and reason
  /// around it, and the thinking before it.
  public static func understandingMaxTokens(for budget: Int) -> Int {
    budget + understandingReplyOverhead + thinkingAllowance
  }
  /// How many journal rows feed the event summaries.
  public static let eventLookback = 40
  /// The most recent observations read for the rolling window; any beyond
  /// it are counted as left out.
  public static let windowLookback = 200
  /// How many past suggestions a refresh call is told about.
  public static let suggestionLookback = 20

  private static let log = Logger(subsystem: "com.ahcarpenter.athina", category: "mentor")

  /// Stands in for the key while calls are replayed.
  ///
  /// It is not a secret, the replay client ignores it, and it lets every call
  /// path run unchanged without reading the keychain.
  public static let replayCredential = "replay-needs-no-key"

  /// The settings the loop runs on, as validated; `updateSettings(_:)`
  /// replaces them.
  public private(set) var settings: MentorSettings
  private let journal: Journal
  private let client: any ClaudeClient
  private let keyStore: any KeyStore
  private let source: AsyncStream<SensingEvent>
  private let broadcaster = EventBroadcaster<MentorEvent>()

  private var scheduler: MentorScheduler
  private var spend: SpendMeter
  private var status = MentorStatus()
  private var lastPublishedStatus: MentorStatus?
  private var mode: SensingMode = .stopped
  /// Whether the person has allowed Athina to watch and send (`Consent`).
  ///
  /// Set by the app, not read from the sensing stream, so a withdrawal
  /// holds every call at once rather than when the mode change arrives.
  private var consented: Bool
  /// Whether the person has paused Athina.
  ///
  /// Set by the app as consent is, since the mode change waits in the stream
  /// behind whatever call is being made.
  private var paused = false
  /// Counts each pause, withdrawal and Delete Everything, so work begun
  /// before one sends nothing after it.
  private var generation = 0
  /// When `generation` last changed: a screen captured by then leads to no
  /// call, however long it waited in the stream.
  private var workEndedAt: Date?
  /// Counts each withdrawal, so what began before one is never shown, also
  /// once allowed again.
  private var withdrawals = 0
  /// Ends at each Delete Everything, so what began before one leaves no
  /// content behind it.
  private let clears = WorkGeneration()
  /// When Delete Everything was last chosen or finished: a suggestion made by
  /// then is deleted.
  private var clearedAt: Date?
  /// When consent was last withdrawn, until the journal is cleared.
  private var withdrawnAt: Date?
  /// The screens still waiting in the stream at a withdrawal, which no later
  /// request's window reads either.
  private var withheldScreens: Set<Int64> = []
  /// The key last read and the provider it was read for, or nil when none
  /// is saved.
  private var loadedKey: CallRoute?
  /// The TypeSafe key last read, as the route triage goes by, or nil when
  /// none is saved.
  private var triageRoute: CallRoute?
  /// Tiers with a call in progress; a Test Connection can overlap a tier call.
  private var inFlight: Set<ModelTier> = []
  /// A toast the user has talked to is up (`setTalkingBack`).
  private var talkingBack = false
  /// A suggestion made while that toast was up, waiting for it to close.
  private var heldSuggestion: Suggestion?
  /// `MentorStatus.holdsSuggestionsAfter`, set before a new suggestion is
  /// journaled and kept until it and any held one are decided.
  private var holdsSuggestionsAfter: Int64? {
    didSet { suggestionFloor.set(holdsSuggestionsAfter) }
  }
  /// `holdsSuggestionsAfter` as it is now, readable without waiting for the
  /// status that carries it, which can reach a list after the held row does.
  public nonisolated let suggestionFloor = SuggestionFloor()
  /// A new suggestion is being journaled and not yet decided by `publish`.
  private var journalingSuggestion = false
  /// The one question waiting for the call in flight to return; a newer one takes its place.
  private struct PendingQuestion {
    var record: MentorStatus.PendingFollowUp
    var continuation: CheckedContinuation<Bool, Never>
  }
  private var pendingQuestion: PendingQuestion?
  private var consumeTask: Task<Void, Never>?
  /// The understanding carried between calls, nil until one forms.
  private var understanding: UnderstandingRecord?
  /// When the last observation arrived: the idle gap that expires the
  /// understanding is measured from it, and the refresh gate holds until it
  /// exists.
  ///
  /// Seeded from the journal at launch so the gap is measured from real
  /// activity rather than from the record's last write.
  private var lastActivityAt: Date?
  /// The active use counted toward the next refresh: begun at the record's last
  /// write, or at the first observation while there is no record, and cleared
  /// with the record so the next stretch gets a whole interval for a mentor
  /// call to write the record for free.
  ///
  /// Counted whenever the mode changes and kept in the journal, so a relaunch
  /// carries on from it.
  private var period: RefreshPeriod?
  /// The system uptime when `period` was last counted or replaced.
  ///
  /// Uptime stops while the Mac sleeps, so the next count measures only time
  /// awake. Nil until this run first sets the period, so nothing from before
  /// the launch is counted.
  private var uptimeAtCount: TimeInterval?
  /// Counts Reset Understanding, so a request built before one cannot
  /// store the record it was shown.
  private var resets = 0

  /// Every date, wait, and measure of time awake the loop reads.
  private let clock: any AthinaClock
  /// Decides when a day ends for expiry.
  private let calendar: Calendar

  /// Creates a loop that reads `events` and journals to `journal`; call
  /// `start()` to begin.
  ///
  /// - Parameters:
  ///   - settings: The mentor settings, validated before use.
  ///   - journal: Where every call, suggestion, and understanding is kept.
  ///   - client: The seam every model call goes through: live or replay.
  ///   - keyStore: Where each provider's API key is read from; never read in
  ///     a replay.
  ///   - events: The sensing stream.
  ///   - consented: Whether the person has allowed Athina to watch and
  ///     send (`Consent`); until then every call is held.
  ///   - clock: The clock every date, wait, and uptime is read from.
  ///   - calendar: Decides when a day ends for expiry.
  public init(
    settings: MentorSettings,
    journal: Journal,
    client: any ClaudeClient,
    keyStore: any KeyStore,
    events: AsyncStream<SensingEvent>,
    consented: Bool,
    clock: any AthinaClock,
    calendar: Calendar = .current
  ) {
    let validated = settings.validated()
    self.settings = validated
    self.consented = consented
    self.journal = journal
    self.client = client
    self.keyStore = keyStore
    self.clock = clock
    self.calendar = calendar
    source = events
    scheduler = MentorScheduler(settings: validated)
    spend = SpendMeter(cap: validated.hourlySpendCap)
  }

  // MARK: Subscription

  /// Every subscriber gets every event from the moment it subscribes.
  public func events() async -> AsyncStream<MentorEvent> {
    await broadcaster.subscribe()
  }

  // MARK: Control

  /// Reads the key, restores this hour's spend, the last calls, and the
  /// understanding from the journal, publishes the status, and starts
  /// reading the sensing stream.
  ///
  /// Does nothing when already started.
  public func start() async {
    guard consumeTask == nil else { return }
    await reloadKey()
    await seedFromJournal()
    await publishStatus()
    consumeTask = Task { [weak self] in
      guard let self else { return }
      for await event in self.source {
        await self.handle(event)
      }
    }
  }

  /// Stops reading the sensing stream, drops a question waiting on a call,
  /// counts the active use toward the next refresh, and ends every
  /// subscriber's event stream.
  public func stop() async {
    consumeTask?.cancel()
    consumeTask = nil
    dropPendingQuestion()
    await countActiveUse(now: clock.date)
    await broadcaster.finish()
  }

  /// Call as an exchange with the toast begins and ends: from the key going
  /// down until the toast that was talked to is closed, so its answer can be
  /// read.
  ///
  /// While it is on, a new suggestion is held rather than shown; when it goes
  /// off, the held one is shown if it is still fresh, otherwise it expires
  /// unseen. `now` defaults to the clock's.
  public func setTalkingBack(_ active: Bool, at now: Date? = nil) async {
    guard talkingBack != active else { return }
    talkingBack = active
    guard !active, let held = heldSuggestion else { return }
    heldSuggestion = nil
    await publish(held, begun: beginWork(), now: now ?? clock.date)
  }

  /// A held suggestion is not shown while the user is pausing Athina.
  ///
  /// The pause reaches the loop through `setPaused` and the sensing stream
  /// too, but the app calls this first when it ends a hold while pausing, so
  /// the held suggestion cannot slip out in between.
  public func expireHeldSuggestion(now: Date? = nil) async {
    guard let held = heldSuggestion else { return }
    heldSuggestion = nil
    await expireUnseen(held, now: now ?? clock.date)
    liftSuggestionFloorIfDecided()
    await publishStatus()
  }

  /// Clears `holdsSuggestionsAfter` once no suggestion is held or being
  /// journaled.
  private func liftSuggestionFloorIfDecided() {
    if heldSuggestion == nil, !journalingSuggestion { holdsSuggestionsAfter = nil }
  }

  private func expireUnseen(_ suggestion: Suggestion, now: Date) async {
    MentorLoop.log.notice("suggestion \(suggestion.id) expired unseen")
    await recordFeedback(suggestionID: suggestion.id, feedback: .expiredUnseen, at: now)
  }

  /// Drops the question waiting for the call in flight, if any: the user
  /// closed the toast, moved on, or is asking something else.
  public func withdrawFollowUp() async {
    guard dropPendingQuestion() else { return }
    await publishStatus()
  }

  /// Applies new settings, validated, to the gates and the spend cap, and
  /// publishes the status.
  ///
  /// A change to the contexts, or to whether the mentor tier runs only inside
  /// them, clears the last context verdict.
  public func updateSettings(_ newSettings: MentorSettings) async {
    let validated = newSettings.validated()
    if validated.onlyMentorInsideContexts != settings.onlyMentorInsideContexts
      || validated.contexts != settings.contexts
    {
      status.lastContext = nil
    }
    let providerChanged = validated.provider != settings.provider
    settings = validated
    scheduler.settings = validated
    spend.cap = validated.hourlySpendCap
    // Another provider calls with its own key, and none until it is read,
    // which can wait on a keychain prompt and so is not waited for here.
    if providerChanged {
      loadedKey = nil
      Task {
        await self.reloadKey()
        await self.publishStatus()
      }
    }
    await publishStatus()
  }

  /// Call when the person allows or withdraws consent.
  ///
  /// A withdrawal holds every call from here on, ends the work begun on the
  /// screen so far, which no later Allow resumes, drops the question waiting
  /// for a call in flight, and expires a suggestion held for a talked-to
  /// toast; a call already on the network cannot be taken back, but its
  /// suggestion is never shown (`MentorScheduler.publishGate`).
  public func setConsented(_ granted: Bool) async {
    guard granted != consented else { return }
    consented = granted
    MentorLoop.log.notice("consent \(granted ? "allowed" : "withdrawn", privacy: .public)")
    if !granted {
      endScreenWork()
      withdrawals += 1
      withdrawnAt = workEndedAt
      dropPendingQuestion()
      await expireHeldSuggestion()
    }
    await publishStatus()
  }

  /// Call when the person pauses or resumes, without waiting for the sensing
  /// stream to say so.
  ///
  /// A pause holds every call that carries the screen from here on, ends the
  /// work begun so far, which no resume takes up again, drops the question
  /// waiting for a call in flight, and expires a held suggestion; a call
  /// already on the network may finish, but its suggestion is not shown while
  /// paused. Test Connection still works.
  public func setPaused(_ paused: Bool) async {
    guard paused != self.paused else { return }
    self.paused = paused
    if paused {
      endScreenWork()
      dropPendingQuestion()
      await expireHeldSuggestion()
    }
    await publishStatus()
  }

  /// Call before Delete Everything deletes anything: nothing begun on the
  /// screen so far is sent, or leaves more behind than what it cost.
  ///
  /// The held suggestion and the waiting question are dropped, and no
  /// question about a suggestion made so far is sent from here on.
  public func journalWillClear() async {
    endWorkOnWhatIsDeleted()
    await publishStatus()
  }

  /// Ends the work on what Delete Everything deletes, and drops what waits
  /// to be shown or sent of it.
  private func endWorkOnWhatIsDeleted() {
    endScreenWork()
    clears.end()
    clearedAt = workEndedAt
    dropPendingQuestion()
    heldSuggestion = nil
    liftSuggestionFloorIfDecided()
  }

  /// Ends the work begun on the screen so far, the screens still waiting in
  /// the stream included.
  private func endScreenWork() {
    generation += 1
    workEndedAt = clock.date
  }

  /// Call after the provider's key or the TypeSafe key is saved or removed
  /// in Settings.
  public func apiKeyChanged() async {
    await reloadKey()
    await publishStatus()
  }

  /// Whether the loop holds a key for the provider in force: one read from
  /// the key store, or the replay stand-in when calls are replayed.
  public var hasAPIKey: Bool { route != nil }

  /// Whether the loop holds a TypeSafe key, which triage needs.
  public var hasTriageKey: Bool { triageRoute != nil }

  /// How the next call goes: to the provider in force with its key, or nil
  /// while no key is saved for it or its key has not been read yet.
  private var route: CallRoute? {
    loadedKey?.provider == settings.provider ? loadedKey : nil
  }

  /// Returns the loop's status as it stands now.
  public func currentStatus() -> MentorStatus { status }

  /// Records the user's response to a suggestion and journals it, at the
  /// clock's date unless `now` says otherwise.
  @discardableResult
  public func recordFeedback(
    suggestionID: Int64,
    feedback: SuggestionFeedback,
    at now: Date? = nil
  ) async -> Suggestion? {
    let now = now ?? clock.date
    let isKept = clears.begin()
    let updated: Suggestion?
    do {
      updated = try await journal.updateFeedback(
        suggestionID: suggestionID,
        feedback: feedback,
        at: now
      )
    } catch {
      MentorLoop.log.error("feedback not journaled: \(String(describing: error), privacy: .public)")
      return nil
    }
    guard let updated else { return nil }
    await journalEvent(
      JournalEvent(
        timestamp: now,
        kind: .feedback,
        bundleID: updated.bundleID,
        appName: updated.appName,
        detail: "\(feedback.label): \(updated.title)"
      ),
      while: isKept
    )
    _ = await broadcaster.send(.feedback(updated), while: isKept)
    return updated
  }

  /// Records that a callout was drawn for a suggestion.
  ///
  /// Returns the suggestion as journaled, or nil when it is unknown.
  @discardableResult
  public func noteCalloutShown(suggestionID: Int64) async -> Suggestion? {
    do {
      return try await journal.noteCalloutShown(suggestionID: suggestionID)
    } catch {
      MentorLoop.log.error("callout not journaled: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  /// One tiny request to the provider in force, on its cheapest model.
  ///
  /// Returns the model that answered, or the API's own error message. Counted
  /// as spend like any other call.
  public func testConnection() async -> Result<String, ClaudeClientError> {
    if let hold = MentorScheduler.callGate(consented: consented) {
      return .failure(.notSent(hold.label))
    }
    await reloadKey()
    guard route != nil else { return .failure(.transport("no API key saved")) }
    let request = MessagesRequest(
      model: settings.model(for: .test).id,
      maxTokens: 16,
      system: [],
      messages: [Message(role: .user, content: [.text("Reply with the single word OK.")])]
    )
    let call = await perform(
      tier: .test,
      request: request,
      timeout: MentorLoop.testTimeout,
      begun: nil
    )
    return await finishTest(call, model: \.model)
  }

  /// One tiny question to TypeSafe's Jev, with the TypeSafe key.
  ///
  /// Returns the model that answered, or the API's own error message. Counted
  /// as spend like any other call.
  public func testTriageConnection() async -> Result<String, ClaudeClientError> {
    if let hold = MentorScheduler.callGate(consented: consented) {
      return .failure(.notSent(hold.label))
    }
    await reloadKey()
    guard triageRoute != nil else { return .failure(.transport("no TypeSafe key saved")) }
    let request = JevRequest(
      model: ModelCatalog.jev.id,
      state: "Hello there.",
      questions: ["greeting": .noul(instructions: "Is this text a greeting?", criteria: nil)]
    )
    var call = await perform(
      tier: .test,
      request: request,
      timeout: MentorLoop.testTimeout,
      begun: nil
    )
    if case .success(let response) = call.result {
      do {
        try response.check(answering: request)
      } catch {
        call.result = .failure(
          error as? ClaudeClientError ?? .badResponse(String(describing: error))
        )
      }
    }
    return await finishTest(call, model: \.model)
  }

  /// Journals a Test Connection call and returns the model that answered or
  /// the error.
  private func finishTest<Response>(
    _ call: CallResult<Response>,
    model: (Response) -> String
  ) async -> Result<String, ClaudeClientError> {
    var record = call.record
    switch call.result {
    case .success(let response):
      record.outcome = .ok
      record.detail = model(response)
      await store(record)
      await publishStatus()
      return .success(model(response))
    case .failure(let error):
      record.outcome = .error
      record.detail = error.description
      await store(record)
      await publishStatus()
      return .failure(error)
    }
  }

  // MARK: Events

  private func handle(_ event: SensingEvent) async {
    switch event {
    case .modeChanged(let newMode):
      await countActiveUse(now: clock.date)
      mode = newMode
      status.mode = newMode
      if newMode == .paused {
        await expireHeldSuggestion()
      }
      // The refresh gate's last hold was reached in the old mode; the
      // next observation gates again in this one.
      status.lastRefreshHold = nil
      await publishStatus()
    case .observation(let observation):
      let begun = workOfCapture(observation)
      if let withdrawnAt, observation.timestamp <= withdrawnAt {
        withheldScreens.insert(observation.id)
      }
      await expireUnderstandingIfNeeded(now: clock.date)
      lastActivityAt = observation.timestamp
      if period == nil { await setPeriod(RefreshPeriod(startedAt: observation.timestamp)) }
      await consider(observation, begun: begun)
      // After the interactive path, so a mentor call that just refreshed
      // the record leaves nothing for the refresh gate to do, and the
      // context verdict triage just reached is the one the gate sees.
      await refreshUnderstandingIfDue(after: observation, begun: begun)
    case .focusChanged, .event, .cadence:
      break
    }
  }

  /// What a piece of work began in.
  private struct Work: Sendable {
    /// The `generation` then.
    var generation: Int
    /// The `withdrawals` then.
    var withdrawals: Int
    /// Whether what it works on is still kept, which Delete Everything ends:
    /// readable from any actor.
    var isKept: @Sendable () -> Bool
  }

  /// Work beginning now.
  private func beginWork() -> Work {
    Work(generation: generation, withdrawals: withdrawals, isKept: clears.begin())
  }

  /// The work `observation` begins: of an earlier generation than now when it
  /// was captured by the time work last ended.
  private func workOfCapture(_ observation: ActivityObservation) -> Work {
    var work = beginWork()
    if let workEndedAt, observation.timestamp <= workEndedAt { work.generation -= 1 }
    return work
  }

  /// What the gates are asked with now, for the work `begun`, or nil for what
  /// is no such work.
  private func conditions(now: Date, begun: Work? = nil) -> MentorScheduler.Conditions {
    spend.prune(now: now)
    return MentorScheduler.Conditions(
      mode: mode,
      consented: consented,
      hasAPIKey: route != nil,
      hasTriageKey: triageRoute != nil,
      callInFlight: !inFlight.isEmpty,
      talkingBack: talkingBack,
      paused: paused,
      interrupted: begun.map { $0.generation != generation } ?? false,
      withdrawnSince: begun.map { $0.withdrawals != withdrawals } ?? false,
      clearedSince: begun.map { !$0.isKept() } ?? false,
      spendFraction: spend.fraction(now: now),
      cadenceMultiplier: spend.cadenceMultiplier(now: now),
      nextHourStart: SpendMeter.nextHourStart(after: now)
    )
  }

  /// The whole loop for one observation: triage gate, triage call, mentor gate, mentor call.
  private func consider(_ observation: ActivityObservation, begun: Work) async {
    var now = clock.date
    switch scheduler.triageGate(
      for: observation,
      conditions: conditions(now: now, begun: begun),
      now: now
    ) {
    case .hold(let hold):
      status.lastGate = MentorStatus.GateRecord(at: now, observationID: observation.id, hold: hold)
      if case .noContextsDeclared = hold {
        noteContext(.outside(.noContextsDeclared), for: observation, at: now)
      }
      await publishStatus()
      return
    case .run:
      status.lastGate = MentorStatus.GateRecord(at: now, observationID: observation.id, hold: nil)
    }
    scheduler.noteTriageStarted(observation: observation, now: now)
    guard let triaged = await runTriage(observation, begun: begun) else {
      await publishStatus()
      return
    }
    let (verdict, placement) = triaged
    noteContext(placement, for: observation, at: clock.date)

    now = clock.date
    switch scheduler.mentorGate(
      triage: verdict,
      context: placement,
      conditions: conditions(now: now, begun: begun),
      now: now
    ) {
    case .hold(let hold):
      status.lastMentorHold = MentorStatus.MentorHoldRecord(at: now, hold: hold)
      await publishStatus()
      return
    case .run:
      status.lastMentorHold = nil
    }
    scheduler.noteMentorStarted(now: now)
    await runMentor(observation, context: placement, begun: begun)
    await publishStatus()
  }

  private func noteContext(
    _ placement: ContextPlacement,
    for observation: ActivityObservation,
    at now: Date
  ) {
    status.lastContext = MentorStatus.ContextRecord(
      at: now,
      placement: placement,
      appName: observation.focus.appName
    )
  }

  /// The latest context verdict while it is still about this observation's
  /// app, as the menu shows it: the verdict is rewritten only when triage
  /// runs, and most observations hold before that.
  private func contextPlacement(for observation: ActivityObservation) -> ContextPlacement? {
    guard let record = status.lastContext, record.appName == observation.focus.appName else {
      return nil
    }
    return record.placement
  }

  // MARK: Triage tier

  /// Jev's questions about the snapshot as text only: app and window,
  /// accessibility summary, the latest OCR text, a compact event summary and
  /// the standing understanding.
  ///
  /// While contexts are enforced the questions also ask which declared one
  /// the snapshot belongs to, so the placement costs no extra call. Returns
  /// the verdict with that placement, or nil when the call did not produce
  /// one; an error or an answer that cannot be read is never worth a look.
  private func runTriage(
    _ observation: ActivityObservation,
    begun: Work
  ) async -> (TriageVerdict, ContextPlacement)? {
    guard triageRoute != nil else { return nil }
    let now = clock.date
    let events = await recentEvents()
    let contexts = settings.onlyMentorInsideContexts ? settings.contexts : []
    let request = JevRequest(
      model: settings.triageModelInfo.id,
      state: PromptBuilder.triageState(
        observation: observation,
        recentEvents: events,
        understanding: understanding?.content,
        now: now
      ),
      questions: MentorPrompts.triageQuestions(contexts: contexts)
    )
    let call = await perform(
      tier: .triage,
      request: request,
      timeout: MentorLoop.triageTimeout,
      begun: begun
    )
    var record = call.record
    var triaged: (TriageVerdict, ContextPlacement)?
    switch call.result {
    case .failure(let error):
      record.outcome = .error
      record.detail = error.description
    case .success(let response):
      do {
        // A replayed answer has not been through the live client's check.
        try response.check(answering: request)
        guard let verdict = TriageVerdict(jev: response, contexts: contexts) else {
          throw ClaudeClientError.badResponse("an answer the verdict needs is missing")
        }
        let placement = settings.contextPlacement(triage: verdict)
        triaged = (verdict, placement)
        record.outcome =
          placement.isOutside ? .outOfContext : (verdict.worthALook ? .candidate : .quiet)
        record.detail = verdict.reason
      } catch {
        record.outcome = .error
        record.detail = "could not read the triage answers: \(error)"
      }
    }
    let stored = await store(record, while: begun.isKept)
    guard begun.isKept() else { return nil }
    status.lastTriage = stored
    return triaged
  }

  // MARK: Mentor tier

  /// The rolling window of recent observations' text plus, when enabled, the
  /// latest kept thumbnail as an image.
  ///
  /// With a record standing, the window also takes every screen journaled after
  /// the ones its last write read, since the reply rewrites it.
  private func runMentor(
    _ observation: ActivityObservation,
    context: ContextPlacement,
    begun: Work
  ) async {
    guard route != nil else { return }
    let now = clock.date
    let window = await screens(
      since: now.addingTimeInterval(-settings.mentorWindowDuration),
      after: understanding?.coveredThroughObservationID,
      now: now,
      including: observation
    )
    let events = await recentEvents()
    let suppressed = settings.suppressedCategories(bundleID: observation.focus.bundleID, now: now)
    let resetsAtRequest = resets

    var content: [ContentBlock] = []
    let jpeg = settings.sendThumbnail ? observation.frame.jpeg : nil
    if let jpeg {
      content.append(.image(mediaType: "image/jpeg", base64: jpeg.base64EncodedString()))
    }
    content.append(
      .text(
        PromptBuilder.mentorMessage(
          window: window.entries,
          latest: observation,
          recentEvents: events,
          suppressed: suppressed,
          includesImage: jpeg != nil,
          context: settings.contexts.first { $0.id == context.contextID },
          hasUnderstanding: understanding != nil,
          understandingTokenBudget: settings.understandingTokenBudget,
          screensLeftOut: window.leftOut,
          now: now
        )
      )
    )
    let model = settings.mentorModelInfo
    // The understanding is its own uncached system block after the cached
    // prompt: it changes on every mentor call, so a marker on it would only
    // pay the cache write and never be read.
    var system = [SystemBlock(text: MentorPrompts.mentorSystem)]
    if let understanding {
      system.append(MentorPrompts.understandingBlock(understanding))
    }
    let strongestGoal = understanding?.content.primaryGoal?.goal
    let request = MessagesRequest(
      model: model.id,
      maxTokens: MentorLoop.mentorMaxTokens,
      system: system,
      messages: [Message(role: .user, content: content)],
      outputConfig: OutputConfig(
        format: OutputFormat(schema: MentorPrompts.mentorSchema),
        effort: settings.effort(for: .mentor)
      )
    )
    let call = await perform(
      tier: .mentor,
      request: request,
      timeout: MentorLoop.timeout(forReplyOf: request.maxTokens),
      begun: begun
    )
    let shownAt = clock.date
    var record = call.record
    var toShow: Suggestion?
    switch TierReply<MentorVerdict>.read(call.result, reply: "Little Owl") {
    case .noVerdict(let none):
      record.outcome = none.outcome
      record.detail = none.detail
    case .verdict(let verdict, let model):
      record.detail = verdict.reason.withPlainDashes
      // Every mentor call rewrites the record, so the refresh rides
      // along and the periodic call only fires in the gaps.
      if let updated = verdict.updatedUnderstanding, resets == resetsAtRequest {
        await adopt(
          updated,
          at: shownAt,
          coveredThrough: window.readThrough,
          model: model,
          source: .mentorCall,
          cost: 0,
          begun: begun
        )
      }
      if let payload = verdict.suggestion {
        let title = payload.title.withPlainDashes
        switch scheduler.deliveryGate(
          for: payload,
          bundleID: observation.focus.bundleID,
          strongestGoal: strongestGoal,
          now: now
        ) {
        case .drop(let hold):
          record.outcome = hold.outcome
          record.detail = hold.detail(title: title)
        case .deliver:
          record.outcome = .suggested
          record.detail = title
          let region = MentorLoop.region(
            from: payload.region,
            frame: observation.frame,
            sawImage: jpeg != nil
          )
          if payload.region != nil, region == nil {
            MentorLoop.log.notice(
              """
              region dropped: \
              \(jpeg == nil ? "no image was sent" : "outside the frame", privacy: .public)
              """
            )
          }
          toShow = Suggestion(
            timestamp: shownAt,
            bundleID: observation.focus.bundleID,
            appName: observation.focus.appName,
            windowTitle: observation.focus.windowTitle,
            category: payload.category,
            title: title,
            body: payload.body.withPlainDashes,
            explanation: payload.explanation.withPlainDashes,
            confidence: payload.confidence,
            judgedGoal: judgedGoal(for: payload, strongestGoal: strongestGoal),
            observationID: observation.id == 0 ? nil : observation.id,
            model: model,
            promptVersion: MentorPrompts.version,
            region: region
          )
        }
      } else {
        record.outcome = .nothingToSay
      }
    }
    let callRow = await store(record, while: begun.isKept)
    guard begun.isKept() else { return }
    status.lastMentor = callRow

    guard let suggestion = toShow else { return }
    journalingSuggestion = true
    if holdsSuggestionsAfter == nil {
      let newest =
        await readJournal("the newest suggestion") {
          try await $0.recentSuggestions(limit: 1)
        }?.first?.id ?? 0
      if holdsSuggestionsAfter == nil { holdsSuggestionsAfter = newest }
    }
    await publishStatus()
    var stored = suggestion
    do {
      if let row = try await journal.write(while: begun.isKept, { try $0.record(suggestion) }) {
        stored = row
      }
    } catch {
      MentorLoop.log.error(
        "suggestion not journaled: \(String(describing: error), privacy: .public)"
      )
    }
    await journalEvent(
      JournalEvent(
        timestamp: shownAt,
        kind: .suggested,
        bundleID: stored.bundleID,
        appName: stored.appName,
        detail: "\(stored.category.label): \(stored.title)"
      ),
      while: begun.isKept
    )
    journalingSuggestion = false
    await publish(stored, begun: begun, now: clock.date)
  }

  /// Shows a journaled suggestion, holds it while a talked-to toast is up,
  /// expires it when it may not be shown, or drops it once it is deleted.
  private func publish(_ suggestion: Suggestion, begun: Work, now: Date) async {
    switch scheduler.publishGate(
      madeAt: suggestion.timestamp,
      conditions: conditions(now: now, begun: begun),
      now: now
    ) {
    case .show:
      _ = await broadcaster.send(.suggestion(suggestion), while: begun.isKept)
    case .hold:
      // Held before the await, so whatever ends holds ends this one too.
      let older = heldSuggestion
      heldSuggestion = suggestion
      MentorLoop.log.notice("suggestion \(suggestion.id) held while the user talks back")
      if let older { await expireUnseen(older, now: now) }
    case .expired, .withdrawn, .paused, .disabled:
      await expireUnseen(suggestion, now: now)
    case .cleared:
      break
    }
    liftSuggestionFloorIfDecided()
    await publishStatus()
  }

  /// The spot the model pointed at, kept only when it saw the image and the
  /// spot lies inside it.
  ///
  /// Anything else is a guess and is dropped here, so the journal never holds a
  /// region that cannot be placed.
  static func region(
    from raw: MentorVerdict.Payload.Region?,
    frame: FrameInfo,
    sawImage: Bool
  ) -> CalloutRegion? {
    guard let raw, sawImage, CalloutAnchor.screenRect(for: raw.rect, in: frame) != nil else {
      return nil
    }
    return CalloutRegion(
      rect: raw.rect,
      note: raw.note.withPlainDashes.trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  // MARK: Follow-up

  /// One thing the user said about a suggestion, answered by the mentor model
  /// at the mentor tier's effort.
  ///
  /// The exchange is journaled as a follow-up row and the call as a model call,
  /// counted against the hour's spend like every other call. A held question is
  /// journaled with the reason and never sent. A question asked while a call is
  /// in flight waits for it to return and is then asked; only one waits at a
  /// time, and a newer question, or `withdrawFollowUp`, drops it, in which case
  /// this returns nil and nothing is journaled, as it does for a question about
  /// what Delete Everything deleted. `now` defaults to the clock's.
  public func askFollowUp(
    about suggestion: Suggestion,
    question: String,
    at now: Date? = nil
  ) async -> FollowUp? {
    let now = now ?? clock.date
    var begun = beginWork()
    // Told by when it was made, since a clear starts the ids over.
    if let clearedAt, suggestion.timestamp <= clearedAt { begun.isKept = { false } }
    var followUp = FollowUp(
      suggestionID: suggestion.id,
      timestamp: now,
      question: question,
      model: settings.mentorModelInfo.id,
      promptVersion: MentorPrompts.version,
      provider: settings.provider
    )
    var asking = now
    var gate = scheduler.followUpGate(conditions: conditions(now: asking, begun: begun))
    while gate == .wait {
      let record = MentorStatus.PendingFollowUp(
        suggestionID: suggestion.id,
        question: question,
        since: now
      )
      let asked = await withCheckedContinuation {
        (continuation: CheckedContinuation<Bool, Never>) in
        dropPendingQuestion()
        pendingQuestion = PendingQuestion(record: record, continuation: continuation)
        status.pendingFollowUp = record
        Task { await self.publishStatus() }
      }
      guard asked else { return nil }
      asking = clock.date
      gate = scheduler.followUpGate(conditions: conditions(now: asking, begun: begun))
    }
    if gate == .drop { return nil }
    if case .hold(let hold) = gate {
      followUp.fail(.held(hold))
      return await finish(followUp, about: suggestion, begun: begun)
    }
    guard route != nil else {
      followUp.fail(.held(.noAPIKey))
      return await finish(followUp, about: suggestion, begun: begun)
    }
    let exchange = MentorScheduler.exchangeToSend(
      await readJournal("the follow-up exchange") {
        try await $0.followUps(suggestionID: suggestion.id)
      } ?? []
    )
    var screenText: String?
    if let observationID = suggestion.observationID {
      screenText =
        await readJournal("the suggestion's screen") {
          try await $0.observation(id: observationID)?.ocrText
        } ?? nil
    }
    let text = PromptBuilder.followUpMessage(
      suggestion: suggestion,
      screenText: screenText,
      exchange: exchange,
      question: question,
      now: asking
    )
    let model = settings.mentorModelInfo
    let request = MessagesRequest(
      model: model.id,
      maxTokens: MentorLoop.followUpMaxTokens,
      system: [SystemBlock(text: MentorPrompts.followUpSystem)],
      messages: [Message(role: .user, content: [.text(text)])],
      outputConfig: OutputConfig(
        format: OutputFormat(schema: MentorPrompts.followUpSchema),
        effort: settings.effort(for: .followUp)
      )
    )
    let call = await perform(
      tier: .followUp,
      request: request,
      timeout: MentorLoop.timeout(forReplyOf: request.maxTokens),
      begun: begun
    )
    var record = call.record
    if case .success(let response) = call.result { followUp.model = response.model }
    switch TierReply<FollowUpReply>.read(call.result, reply: FollowUp.ErrorText.reply) {
    case .noVerdict(let none):
      record.outcome = none.outcome
      record.detail = none.detail
      // The person reads this one, so it stays the summary alone.
      followUp.fail(FollowUp.Failure(none))
    case .verdict(let reply, _):
      let answer = reply.answer.withPlainDashes.trimmingCharacters(in: .whitespacesAndNewlines)
      if answer.isEmpty {
        record.outcome = .error
        followUp.fail(.emptyAnswer)
        record.detail = followUp.error
      } else {
        record.outcome = .answered
        record.detail = String(answer.prefix(160))
        followUp.answer = answer
      }
    }
    await store(record, while: begun.isKept)
    return await finish(followUp, about: suggestion, begun: begun)
  }

  /// Journals the exchange and its event, publishes it, and returns it with
  /// its id, or returns nil, doing none of those, once it is deleted.
  private func finish(
    _ followUp: FollowUp,
    about suggestion: Suggestion,
    begun: Work
  ) async -> FollowUp? {
    var stored = followUp
    do {
      if let row = try await journal.write(while: begun.isKept, { try $0.record(followUp) }) {
        stored = row
      }
    } catch {
      MentorLoop.log.error(
        "follow-up not journaled: \(String(describing: error), privacy: .public)"
      )
    }
    let detail =
      followUp.answer == nil
      ? "\"\(followUp.question)\" (\(followUp.error ?? "no answer"))"
      : "\"\(followUp.question)\""
    await journalEvent(
      JournalEvent(
        timestamp: followUp.timestamp,
        kind: .talkBack,
        bundleID: suggestion.bundleID,
        appName: suggestion.appName,
        detail: detail
      ),
      while: begun.isKept
    )
    let published = await broadcaster.send(.followUp(stored), while: begun.isKept)
    await publishStatus()
    return published ? stored : nil
  }

  // MARK: Understanding

  /// The goal a suggestion was judged against: what the model named, falling
  /// back to the strongest goal it was shown, and nothing at all for the
  /// categories that do not judge against one.
  private func judgedGoal(for payload: MentorVerdict.Payload, strongestGoal: String?) -> String? {
    guard payload.category.judgesAgainstGoal else { return nil }
    if let named = payload.judgedGoal?.withPlainDashes.trimmingCharacters(
      in: .whitespacesAndNewlines
    ),
      !named.isEmpty
    {
      return named
    }
    return strongestGoal
  }

  /// Takes a rewritten record as the current one: bounds it to the token
  /// budget and stores it as the next revision; the caller publishes the
  /// status that carries it.
  ///
  /// False when nothing changed: the record was empty, or Delete Everything
  /// came after the work `begun`. `coveredThrough` is the highest observation
  /// id the writing call read.
  @discardableResult
  private func adopt(
    _ content: Understanding,
    at time: Date,
    coveredThrough: Int64?,
    model: String,
    source: UnderstandingSource,
    cost: Double,
    begun: Work
  ) async -> Bool {
    let bounded = content.bounded(toTokens: settings.understandingTokenBudget)
    guard !bounded.isEmpty else { return false }
    var record: UnderstandingRecord
    if let current = understanding {
      record = current.next(
        content: bounded,
        at: time,
        model: model,
        source: source,
        cost: cost,
        promptVersion: MentorPrompts.version,
        coveredThroughObservationID: coveredThrough
      )
    } else {
      record = UnderstandingRecord.first(
        content: bounded,
        at: time,
        model: model,
        source: source,
        cost: cost,
        promptVersion: MentorPrompts.version,
        coveredThroughObservationID: coveredThrough
      )
    }
    do {
      let revision = record
      guard let row = try await journal.write(while: begun.isKept, { try $0.record(revision) })
      else { return false }
      record = row
    } catch {
      MentorLoop.log.error(
        "understanding not journaled: \(String(describing: error), privacy: .public)"
      )
    }
    guard begun.isKept() else { return false }
    understanding = record
    await setPeriod(RefreshPeriod(startedAt: record.updatedAt))
    MentorLoop.log.notice(
      """
      understanding revision \(record.revision) by \(source.rawValue, privacy: .public), \
      \(record.content.goals.count) goals, \(record.content.estimatedTokens) tokens
      """
    )
    return true
  }

  /// Drops an understanding that no longer describes the present: a long gap
  /// with no activity, or a new day.
  ///
  /// A period still counting toward the first record goes by the same rules,
  /// quietly, since nothing was formed.
  private func expireUnderstandingIfNeeded(now: Date) async {
    guard let writtenAt = understanding?.updatedAt ?? period?.startedAt,
      let expiry = UnderstandingExpiry.of(
        writtenAt: writtenAt,
        now: now,
        idleGap: settings.understandingIdleGap,
        lastActivityAt: lastActivityAt,
        calendar: calendar
      )
    else { return }
    let expired = understanding
    understanding = nil
    await setPeriod(nil)
    guard let record = expired else { return }
    MentorLoop.log.notice("understanding expired: \(expiry.label, privacy: .public)")
    await journalEvent(
      JournalEvent(
        timestamp: now,
        kind: .understanding,
        detail: "expired after revision \(record.revision): \(expiry.label)"
      )
    )
    await publishStatus()
  }

  /// Forgets the understanding entirely, from Settings or the debug panel.
  public func resetUnderstanding(at now: Date? = nil) async {
    let now = now ?? clock.date
    let previous = understanding
    await forgetUnderstanding()
    do {
      try await journal.clearUnderstanding()
    } catch {
      MentorLoop.log.error(
        "understanding not cleared: \(String(describing: error), privacy: .public)"
      )
    }
    await journalEvent(
      JournalEvent(
        timestamp: now,
        kind: .understanding,
        detail: previous.map { "reset after revision \($0.revision)" } ?? "reset"
      )
    )
    await publishStatus()
  }

  /// Ends the work begun before Delete Everything finished, as
  /// `journalWillClear()` does, and drops every status record that describes
  /// a row it deleted.
  ///
  /// Each is dropped rather than left pointing at a row that is gone: the
  /// triage gate's observation, the last call of each tier, and the mentor
  /// gate's hold on a deleted triage verdict. The understanding and its
  /// refresh period are forgotten once their rows are deleted, so a deletion
  /// that fails leaves them beside everything still kept. What describes the
  /// present stays: the mode, the context verdict, the cadence floors in
  /// force, and the spend already incurred this hour, which still counts
  /// against the cap.
  public func journalCleared() async {
    endWorkOnWhatIsDeleted()
    // The withheld rows are gone, and the ids start over.
    withdrawnAt = nil
    withheldScreens = []
    await forgetUnderstanding()
    status.lastGate = nil
    status.lastTriage = nil
    status.lastMentorHold = nil
    status.lastMentor = nil
    status.lastRefresh = nil
    await publishStatus()
  }

  /// Returns the understanding carried between calls, or nil until one forms.
  public func currentUnderstanding() -> UnderstandingRecord? { understanding }

  /// Forgets the understanding and its refresh period, so that no reply to
  /// a call begun before brings either back.
  private func forgetUnderstanding() async {
    understanding = nil
    resets += 1
    await setPeriod(nil)
    status.lastRefreshHold = nil
  }

  /// Replaces the refresh period and keeps it in the journal.
  private func setPeriod(_ newPeriod: RefreshPeriod?) async {
    period = newPeriod
    uptimeAtCount = clock.uptime
    do {
      try await journal.storeRefreshPeriod(newPeriod)
    } catch {
      MentorLoop.log.error(
        "refresh period not journaled: \(String(describing: error), privacy: .public)"
      )
    }
  }

  /// Counts the time awake since the period was last counted as active use when
  /// the current mode captures the screen.
  ///
  /// Runs before every mode change, so all of that time was spent in the
  /// current mode.
  private func countActiveUse(now: Date) async {
    guard let period else { return }
    let awake = uptimeAtCount.map { clock.uptime - $0 }
    await setPeriod(period.counted(through: now, awake: awake, in: mode))
  }

  /// Runs the periodic refresh when the gate allows it.
  ///
  /// Every mentor call refreshes the record for free, so this only fires in a
  /// stretch of active use with no mentor call in it.
  private func refreshUnderstandingIfDue(
    after observation: ActivityObservation,
    begun: Work
  ) async {
    let now = clock.date
    await countActiveUse(now: now)
    let gate = scheduler.refreshGate(
      conditions: conditions(now: now, begun: begun),
      context: contextPlacement(for: observation),
      period: period,
      lastActivityAt: lastActivityAt,
      now: now
    )
    let since: Date
    switch gate {
    case .hold(let hold):
      status.lastRefreshHold = MentorStatus.RefreshHoldRecord(at: now, hold: hold)
      await publishStatus()
      return
    case .run(let periodStart):
      status.lastRefreshHold = nil
      since = periodStart
    }
    await setPeriod(period?.restarted(at: now))
    await runRefresh(since: since, now: now, begun: begun)
    await publishStatus()
  }

  /// Text only: the record as it stands, recent suggestions and events, and
  /// the screens since it was last written: every one journaled after the
  /// ones its last write read, or those since `since` before it has read any.
  private func runRefresh(since: Date, now: Date, begun: Work) async {
    guard route != nil else { return }
    let cursor = understanding?.coveredThroughObservationID
    let window = await screens(since: cursor == nil ? since : nil, after: cursor, now: now)
    let events = await recentEvents()
    let suggestions =
      await readJournal("recent suggestions") {
        try await $0.recentSuggestions(limit: MentorLoop.suggestionLookback)
      } ?? []
    let resetsAtRequest = resets
    let text = PromptBuilder.understandingMessage(
      current: understanding,
      window: window.entries,
      recentEvents: events,
      recentSuggestions: suggestions,
      tokenBudget: settings.understandingTokenBudget,
      screensLeftOut: window.leftOut,
      now: now
    )
    let request = MessagesRequest(
      model: settings.understandingModelInfo.id,
      maxTokens: MentorLoop.understandingMaxTokens(for: settings.understandingTokenBudget),
      system: [SystemBlock(text: MentorPrompts.understandingSystem)],
      messages: [Message(role: .user, content: [.text(text)])],
      outputConfig: OutputConfig(
        format: OutputFormat(schema: MentorPrompts.understandingRefreshSchema),
        effort: settings.effort(for: .understanding)
      )
    )
    let call = await perform(
      tier: .understanding,
      request: request,
      timeout: MentorLoop.timeout(forReplyOf: request.maxTokens),
      begun: begun
    )
    var record = call.record
    switch TierReply<UnderstandingVerdict>.read(call.result, reply: "refresh") {
    case .noVerdict(let none):
      record.outcome = none.outcome
      record.detail = none.detail
    case .verdict(let verdict, let model):
      if resets != resetsAtRequest {
        record.outcome = .error
        record.detail = "the understanding was reset during the call"
      } else if await adopt(
        verdict.understanding,
        at: clock.date,
        coveredThrough: window.readThrough,
        model: model,
        source: .periodic,
        cost: record.cost,
        begun: begun
      ) {
        record.outcome = .refreshed
        record.detail = verdict.reason.withPlainDashes
      } else {
        record.outcome = .error
        record.detail = "the refresh reply carried no understanding"
      }
    }
    let stored = await store(record, while: begun.isKept)
    if begun.isKept() { status.lastRefresh = stored }
  }

  /// The recent events a request may carry (`MentorScheduler.eventsToSend`).
  private func recentEvents() async -> [JournalEvent] {
    let events =
      await readJournal("recent events") {
        try await $0.recentEvents(limit: MentorLoop.eventLookback)
      } ?? []
    return MentorScheduler.eventsToSend(events)
  }

  /// The screens a call reads: those at or after `since`, and every one
  /// journaled after `cursor`, the highest id the record's last write read.
  ///
  /// Returns the newest that fit the observation token budget; how many older
  /// ones were left out, counting the rows a capped journal read never returned
  /// and, with a cursor, only those after it, because the record already covers
  /// the rest; and the highest id read, for the next revision's cursor.
  /// `observation` is the one being considered, added when the journal has not
  /// stored it. A screen withheld at a withdrawal is read past, never returned.
  private func screens(
    since: Date?,
    after cursor: Int64?,
    now: Date,
    including observation: ActivityObservation? = nil
  ) async -> (entries: [RollingWindow.Entry], leftOut: Int, readThrough: Int64?) {
    // Observation ids are SQLite rowids, assigned at insert as one past the
    // largest in the table, so they follow the order rows were journaled
    // whatever their capture timestamps.
    var history =
      await readJournal("the window's screens") {
        try await $0.recentWindowObservations(
          since: since,
          after: cursor,
          limit: MentorLoop.windowLookback
        )
      } ?? []
    let readThrough = history.map(\.id).max().map { max($0, cursor ?? 0) } ?? cursor
    func uncovered(_ row: WindowObservation) -> Bool { cursor.map { row.id > $0 } ?? true }
    var unread = 0
    if history.count >= MentorLoop.windowLookback,
      let total = await readJournal(
        "the count of screens",
        { try await $0.observationCount(since: cursor == nil ? since : nil, after: cursor) }
      )
    {
      unread = max(0, total - history.filter(uncovered).count)
    }
    history.removeAll { withheldScreens.contains($0.id) }
    if let observation, !history.contains(where: { $0.id == observation.id }) {
      history.append(WindowObservation(observation))
    }
    let window = RollingWindow.fill(
      observations: history,
      now: now,
      duration: now.timeIntervalSince(history.map(\.timestamp).min() ?? now),
      tokenBudget: settings.mentorWindowTokenBudget,
      countingAfter: cursor
    )
    return (window.entries, window.leftOut + unread, readThrough)
  }

  // MARK: Calls

  private struct CallResult<Response> {
    var result: Result<Response, ClaudeClientError>
    var record: ModelCallRecord
  }

  /// A Messages call to the provider in force, through `perform`.
  private func perform(
    tier: ModelTier,
    request: MessagesRequest,
    timeout: TimeInterval,
    begun: Work?
  ) async -> CallResult<MessagesResponse> {
    await perform(
      tier: tier,
      provider: settings.provider,
      model: request.model,
      promptCharacters: request.promptCharacterCount,
      imageBytes: request.imageByteCount,
      begun: begun,
      usage: \.usage,
      answeredBy: \.model
    ) { client, route, identity in
      try await client.send(request, call: identity, route: route, timeout: timeout)
    }
  }

  /// A System One call to TypeSafe, through `perform`.
  private func perform(
    tier: ModelTier,
    request: JevRequest,
    timeout: TimeInterval,
    begun: Work?
  ) async -> CallResult<JevResponse> {
    await perform(
      tier: tier,
      provider: .typeSafe,
      model: request.model,
      promptCharacters: request.promptCharacterCount,
      imageBytes: 0,
      begun: begun,
      usage: \.usage,
      answeredBy: \.model
    ) { client, route, identity in
      try await client.judge(request, call: identity, route: route, timeout: timeout)
    }
  }

  /// The single path to the network.
  ///
  /// Marks the tier in flight, times the call, and prices its usage; the caller
  /// sets the outcome. `MentorScheduler.callGate` is asked again right before
  /// the send, whichever path the call came by and whatever its gate saw
  /// before an await: nothing is sent without consent, and nothing that
  /// carries the screen while paused or when the work `begun` began before
  /// the last pause, withdrawal or Delete Everything. Nothing is sent with a
  /// key other than the one read for the provider the request was built for:
  /// the TypeSafe key for TypeSafe, the chosen provider's for every other call.
  private func perform<Response: Sendable>(
    tier: ModelTier,
    provider: ModelProvider,
    model: String,
    promptCharacters: Int,
    imageBytes: Int,
    begun: Work?,
    usage: (Response) -> Usage,
    answeredBy: (Response) -> String,
    _ send: (any ClaudeClient, CallRoute, CallIdentity) async throws -> Response
  ) async -> CallResult<Response> {
    inFlight.insert(tier)
    await publishStatus()
    let started = clock.date
    let identity = CallIdentity(kind: tier.rawValue, promptVersion: MentorPrompts.version)
    let route = provider == .typeSafe ? triageRoute : self.route
    let result: Result<Response, ClaudeClientError>
    if let hold = MentorScheduler.callGate(
      for: tier,
      conditions: conditions(now: started, begun: begun)
    ) {
      result = .failure(.notSent(hold.label))
    } else if let route, route.provider == provider {
      do {
        result = .success(try await send(client, route, identity))
      } catch let error as ClaudeClientError {
        result = .failure(error)
      } catch {
        result = .failure(.transport(error.localizedDescription))
      }
    } else {
      let hold: MentorScheduler.Hold = provider == .typeSafe ? .noTriageKey : .noAPIKey
      result = .failure(.notSent(hold.label))
    }
    let used = (try? result.get()).map(usage) ?? Usage()
    let latency = clock.date.timeIntervalSince(started)
    inFlight.remove(tier)
    if inFlight.isEmpty, let pending = pendingQuestion {
      pendingQuestion = nil
      status.pendingFollowUp = nil
      pending.continuation.resume(returning: true)
    }
    let replayed = client.isReplay
    let record = ModelCallRecord(
      timestamp: started,
      tier: tier,
      // A replayed answer came from whichever model was recorded, not
      // necessarily the one the settings ask for now.
      model: replayed ? ((try? result.get()).map(answeredBy) ?? model) : model,
      promptVersion: identity.promptVersion,
      promptCharacters: promptCharacters,
      imageBytes: imageBytes,
      usage: used,
      cost: replayed
        ? 0
        : (settings.prices.cost(of: used, model: model, provider: provider) ?? 0),
      latency: latency,
      outcome: .error,
      detail: nil,
      replayed: replayed,
      provider: provider
    )
    return CallResult(result: result, record: record)
  }

  /// Journals the call, adds it to the hour's spend unless it was replayed,
  /// and publishes it.
  ///
  /// Once `isKept` no longer holds, as after Delete Everything, all that is
  /// journaled or published of it is what it cost.
  @discardableResult
  private func store(
    _ record: ModelCallRecord,
    while isKept: @Sendable () -> Bool = { true }
  ) async -> ModelCallRecord {
    var stored = record
    do {
      stored = try await journal.record(record, while: isKept)
    } catch {
      MentorLoop.log.error(
        "model call not journaled: \(String(describing: error), privacy: .public)"
      )
    }
    if !isKept() { stored = stored.withoutContent }
    if !record.replayed {
      spend.record(cost: record.cost, at: record.timestamp)
    }
    MentorLoop.log.notice(
      """
      \(record.tier.rawValue, privacy: .public) \(record.model, privacy: .public) \
      \(stored.outcome.rawValue, privacy: .public)\
      \(record.replayed ? " replayed" : "", privacy: .public) \
      in=\(record.usage.totalInputTokens) cached=\(record.usage.cacheReadInputTokens) \
      out=\(record.usage.outputTokens) cost=\(record.cost, format: .fixed(precision: 4)) \
      latency=\(record.latency, format: .fixed(precision: 2))s
      """
    )
    await broadcaster.send(.call(stored))
    return stored
  }

  /// Resumes the waiting question, if any, as dropped.
  ///
  /// True when there was one.
  @discardableResult
  private func dropPendingQuestion() -> Bool {
    guard let pending = pendingQuestion else { return false }
    pendingQuestion = nil
    status.pendingFollowUp = nil
    pending.continuation.resume(returning: false)
    return true
  }

  /// The verdict `response` decodes to, or nil when it does not.
  static func decode<T: Decodable>(_ type: T.Type, from response: MessagesResponse) -> T? {
    try? TierReply<T>.decode(response)
  }

  // MARK: Status

  private func availability(now: Date) -> MentorStatus.Availability {
    if !consented { return .noConsent }
    if !settings.enabled { return .disabled }
    if route == nil { return .noAPIKey }
    if triageRoute == nil { return .noTriageKey }
    if spend.isCapped(now: now) { return .capReached(until: SpendMeter.nextHourStart(after: now)) }
    return .ready
  }

  private func publishStatus() async {
    let now = clock.date
    spend.prune(now: now)
    let multiplier = spend.cadenceMultiplier(now: now)
    status.availability = availability(now: now)
    status.spendThisHour = spend.spent(now: now)
    status.hourStart = SpendMeter.hourStart(of: now)
    status.callsThisHour = spend.callCount(now: now)
    status.cadenceMultiplier = multiplier
    status.nextTriageAt = scheduler.nextTriageAllowed(multiplier: multiplier)
    status.nextMentorAt = scheduler.nextMentorAllowed(multiplier: multiplier)
    status.understanding = understanding
    status.nextRefreshAt = scheduler.nextRefreshAllowed(
      after: period,
      mode: mode,
      multiplier: multiplier
    )
    status.inFlight = ModelTier.allCases.first { inFlight.contains($0) }
    status.holdsSuggestionsAfter = holdsSuggestionsAfter
    guard status != lastPublishedStatus else { return }
    lastPublishedStatus = status
    await broadcaster.send(.status(status))
  }

  /// Reads the provider in force's key and the TypeSafe key.
  ///
  /// Keeps the provider's key only while the provider it was read for is
  /// still in force, so a read that finishes after a switch never pairs one
  /// provider's key with another.
  private func reloadKey() async {
    let provider = settings.provider
    guard !client.isReplay else {
      loadedKey = CallRoute(provider, key: MentorLoop.replayCredential)
      triageRoute = CallRoute(.typeSafe, key: MentorLoop.replayCredential)
      return
    }
    let key = await readKey(for: provider)
    triageRoute = await readKey(for: .typeSafe).map { CallRoute(.typeSafe, key: $0) }
    guard settings.provider == provider else { return }
    loadedKey = key.map { CallRoute(provider, key: $0) }
  }

  /// The key saved for `provider`, or nil when there is none or it cannot be
  /// read.
  private func readKey(for provider: ModelProvider) async -> String? {
    do {
      return try await keyStore.loadInBackground(for: provider)
    } catch {
      MentorLoop.log.error(
        """
        \(provider.rawValue, privacy: .public) api key unreadable: \
        \(String(describing: error), privacy: .public)
        """
      )
      return nil
    }
  }

  /// Restores this hour's spend and the last call of each tier after a relaunch.
  ///
  /// When this hour's calls cannot be read, what they cost is unknown, so the
  /// cap holds every call until the next hour rather than counting from zero.
  private func seedFromJournal() async {
    let now = clock.date
    let hourStart = SpendMeter.hourStart(of: now)
    if let calls = await readJournal(
      "this hour's calls",
      { try await $0.modelCallCosts(since: hourStart) }
    ) {
      for call in calls {
        spend.record(cost: call.cost, at: call.timestamp)
      }
    } else {
      spend.noteUnknownSpend(before: now)
      MentorLoop.log.notice("calls held until the next hour: this hour's spend is unknown")
    }
    if let recent = await readJournal(
      "the last calls",
      { try await $0.recentModelCalls(limit: 50) }
    ) {
      status.lastTriage = recent.first { $0.tier == .triage }
      status.lastMentor = recent.first { $0.tier == .mentor }
      status.lastRefresh = recent.first { $0.tier == .understanding }
    }
    // The understanding survives a relaunch, so a restart mid-task does not
    // throw away what Athina had worked out. Expiry runs here as on every
    // observation, so one that went stale while the app was closed is
    // journaled as expired rather than silently skipped. The journal's
    // newest observation is the activity this run has not seen yet. The
    // count toward the next refresh survives with it; one kept from before
    // the record's last write, or none, starts over at that write.
    understanding =
      await readJournal("the understanding") { try await $0.latestUnderstanding() } ?? nil
    lastActivityAt =
      await readJournal("the latest screen") { try await $0.recentObservations(limit: 1) }?
      .first?.timestamp
    period = await readJournal("the refresh period") { try await $0.refreshPeriod() } ?? nil
    if let record = understanding, (period?.startedAt ?? .distantPast) < record.updatedAt {
      await setPeriod(RefreshPeriod(startedAt: record.updatedAt))
    }
    await expireUnderstandingIfNeeded(now: now)
  }

  /// What `read` returns from the journal, or nil when it fails: the failure
  /// is logged under `what`, the read's name, rather than passed off as
  /// nothing.
  private func readJournal<Value: Sendable>(
    _ what: String,
    _ read: (Journal) async throws -> Value
  ) async -> Value? {
    do {
      return try await read(journal)
    } catch {
      MentorLoop.log.error(
        "\(what, privacy: .public) not read: \(String(describing: error), privacy: .public)"
      )
      return nil
    }
  }

  private func journalEvent(
    _ event: JournalEvent,
    while stands: @Sendable () -> Bool = { true }
  ) async {
    var stored = event
    do {
      guard let row = try await journal.write(while: stands, { try $0.record(event) }) else {
        return
      }
      stored = row
    } catch {
      MentorLoop.log.error("event not journaled: \(String(describing: error), privacy: .public)")
    }
    await broadcaster.send(.event(stored))
  }
}
