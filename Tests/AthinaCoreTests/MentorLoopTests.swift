import Foundation
import TestSupport
import Testing

@testable import AthinaCore

/// Drives the mentor loop end to end with a scripted client, through
/// `MentorHarness`: sensing events in, model calls out, suggestions and journal
/// rows as the result.
///
/// Everything runs on a test clock, so nothing here waits on real time: a
/// behavior that takes minutes or hours is proven by advancing the clock, and
/// every wait for the loop is a wait for an event it publishes.
@Suite(.timeLimit(.minutes(1)))
struct MentorLoopTests {
  typealias Harness = MentorLoopHarness<ScriptedClaudeClient>

  private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

  /// The calendar every harness loop decides a new day on.
  static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
  }

  /// The reason a scripted pass (`ScriptedClaudeClient.enqueueTriage`) reads
  /// as: the first sign to pass on, with its probability of a look.
  static let passReason = "reading, watching or browsing (8% worth a look)"

  private static func suggestion(
    category: String = "shortcut",
    confidence: Double = 0.9,
    judgedGoal: String? = nil,
    understanding: String = Self.understandingJSON
  ) -> String {
    let goal = judgedGoal.map { "\"\($0)\"" } ?? "null"
    return
      #"""
      {"reason": "Saw it", "suggestion": {"title": "Use --filter", "body": "Run one suite.", \#
      "explanation": "swift test --filter Name", "category": "\#(category)", "confidence": \#
      \#(confidence), "judged_goal": \#(goal)}, "updated_understanding": \#(understanding)}
      """#
  }

  private static let understandingJSON = """
    {"goals": [{"goal": "ship the mentor loop", "evidence": "two hours in the same files", \
    "confidence": 0.8}], \
    "timeline": ["opened the editor"], "mentor_history": ["said use --filter"], \
    "open_concerns": ["no tests yet"]}
    """

  private static let silence =
    #"""
    {"reason": "Nothing stands out", "suggestion": null, "updated_understanding": \#
    \#(Self.understandingJSON)}
    """#

  /// A mentor reply that carries no understanding at all, as an older prompt
  /// version or a stubborn model might.
  private static let silenceWithoutUnderstanding =
    #"{"reason": "Nothing stands out", "suggestion": null}"#

  private static let refresh =
    #"{"reason": "Goal firmed up", "understanding": \#(Self.understandingJSON)}"#

  /// A record already in the journal, `age` seconds old, as a relaunch or an
  /// earlier mentor call would have left it, covering the observations
  /// through `coveredThrough`.
  private static func existing(
    age: TimeInterval,
    goal: String = "ship the mentor loop",
    coveredThrough: Int64? = nil
  ) -> UnderstandingRecord {
    UnderstandingRecord.first(
      content: Understanding(
        goals: [
          Understanding.Goal(goal: goal, evidence: "two hours in the same files", confidence: 0.8)
        ],
        timeline: ["opened the editor"]
      ),
      at: Harness.start.addingTimeInterval(-age),
      model: "claude-opus-5",
      source: .periodic,
      cost: 0.02,
      promptVersion: MentorPrompts.version,
      coveredThroughObservationID: coveredThrough
    )
  }

  @Test func triageRunsOnChangeMomentsOnlyAndReceivesTextOnly() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: false)
    let jpeg = Data(repeating: 0xFF, count: 100)
    await h.observe(
      Fixtures.observation(id: 1, at: h.clock.date, reason: .floor, jpeg: jpeg),
      expectCalls: 0
    )
    #expect(await h.client.sent.isEmpty)
    let status = await h.currentStatus()
    #expect(status.lastGate?.hold == .notAChangeMoment(.floor))

    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, reason: .focusChange, jpeg: jpeg),
      expectCalls: 1
    )
    #expect(await h.client.sent.isEmpty)
    let judged = await h.client.judged
    #expect(judged.count == 1)
    let request = try #require(judged.first?.request)
    #expect(request.model == "jev-1.14.0")
    #expect(request.questions == MentorPrompts.triageQuestions(contexts: []))
    // Text only: nothing in the state is an image.
    let body = String(decoding: try JevClient.encoder.encode(request), as: UTF8.self)
    #expect(!body.contains("/9j/") && !body.contains("image"))
    #expect(judged.first?.route == CallRoute(.typeSafe, key: "ts-test-key"))
    let after = await h.currentStatus()
    #expect(after.lastTriage?.outcome == .quiet)
    #expect(after.lastTriage?.provider == .typeSafe)
    #expect(after.lastMentorHold?.hold == .triageSaidNo(reason: Self.passReason))
    #expect(after.callsThisHour == 1)
    #expect(after.spendThisHour > 0)
    let calls = try await h.journal.recentModelCalls(limit: 10)
    #expect(calls.count == 1)
    #expect(calls.first?.tier == .triage)
  }

  @Test func candidateTriggersMentorWithWindowAndThumbnail() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json: Self.suggestion(),
      model: "claude-opus-5",
      usage: Usage(
        inputTokens: 2000,
        outputTokens: 300,
        cacheCreationInputTokens: 700,
        cacheReadInputTokens: 0
      )
    )
    let older = try await h.journal.record(
      Fixtures.observation(
        at: h.clock.date.addingTimeInterval(-60),
        window: "old.swift",
        text: "older screen"
      )
    )
    _ = older
    let jpeg = Data(repeating: 0xFF, count: 100)
    let latest = try await h.journal.record(
      Fixtures.observation(at: h.clock.date, text: "latest screen", jpeg: jpeg)
    )
    await h.observe(latest, expectCalls: 2)

    let sent = await h.client.sent
    #expect(sent.count == 1)
    #expect(await h.client.judged.count == 1)
    let mentor = try #require(sent.last?.request)
    #expect(mentor.model == "claude-opus-5-5")
    #expect(mentor.outputConfig?.effort == .medium)
    #expect(mentor.system.first?.text == MentorPrompts.mentorSystem)
    #expect(mentor.imageByteCount == 100)
    guard case .image(let mediaType, _) = mentor.messages[0].content[0] else {
      Issue.record("expected the image first")
      return
    }
    #expect(mediaType == "image/jpeg")
    guard case .text(let text) = mentor.messages[0].content[1] else {
      Issue.record("expected the text after the image")
      return
    }
    #expect(text.contains("older screen"))
    #expect(text.contains("latest screen"))
    #expect(text.contains("| latest"))

    let events = await h.drain { if case .suggestion = $0 { return true } else { return false } }
    guard case .suggestion(let suggestion)? = events.last else {
      Issue.record("expected a suggestion event")
      return
    }
    #expect(suggestion.id > 0)
    #expect(suggestion.title == "Use --filter")
    #expect(suggestion.category == .shortcut)
    #expect(suggestion.model == "claude-opus-5")
    #expect(suggestion.observationID == latest.id)
    #expect(try await h.journal.recentSuggestions(limit: 5).first?.id == suggestion.id)
    let journaled = try await h.journal.recentEvents(limit: 5)
    #expect(journaled.first?.kind == .suggested)
    let status = await h.currentStatus()
    #expect(status.lastMentor?.outcome == .suggested)
    #expect(status.callsThisHour == 2)
    let expectedCost = PriceTable.defaults.cost(
      of: Usage(
        inputTokens: 2000,
        outputTokens: 300,
        cacheCreationInputTokens: 700,
        cacheReadInputTokens: 0
      ),
      model: "claude-opus-5-5"
    )!
    #expect(abs((status.lastMentor?.cost ?? 0) - expectedCost) < 1e-9)
  }

  // MARK: Mentorship contexts

  private static func enforcing(
    contexts: [MentorshipContext] = [MentorshipContext(name: "writing Swift")]
  ) -> MentorSettings {
    var settings = MentorSettings()
    settings.onlyMentorInsideContexts = true
    settings.contexts = contexts
    return settings
  }

  @Test func declaredContextsRideAlongWithTriageAndOpenTheMentorTier() async throws {
    let contexts = [
      MentorshipContext(name: "writing Swift", detail: "the Athina app itself"),
      MentorshipContext(name: "drafting documents"),
    ]
    let h = try await Harness(settings: Self.enforcing(contexts: contexts))
    await h.client.enqueueTriage(worthALook: true, contexts: contexts, placedIn: "writing Swift")
    await h.client.enqueue(json: Self.suggestion())
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 2)

    // No extra call: the same triage request carries the question.
    #expect(await h.client.judged.count == 1)
    #expect(await h.client.sent.count == 1)
    let triage = try #require(await h.client.judged.first?.request)
    #expect(triage.questions == MentorPrompts.triageQuestions(contexts: contexts))
    guard case .choice(_, let options)? = triage.questions["context"] else {
      Issue.record("the triage request does not ask for the context")
      return
    }
    #expect(options["drafting documents"] != nil)

    guard case .text(let mentorText) = (await h.client.sent.last?.request.messages[0].content.last)
    else {
      Issue.record("expected text in the mentor message")
      return
    }
    #expect(mentorText.contains("mentored while writing Swift"))

    let status = await h.currentStatus()
    #expect(status.lastTriage?.outcome == .candidate)
    #expect(status.lastContext?.placement.contextName == "writing Swift")
    #expect(status.lastMentor?.outcome == .suggested)
  }

  @Test func outOfContextStopsAtTriageAndIsRecordedAsSuch() async throws {
    let settings = Self.enforcing()
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(worthALook: true, contexts: settings.contexts)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)

    // Triage ran, the mentor tier never did, and nothing was shown.
    #expect(await h.client.judged.count == 1)
    #expect(await h.client.sent.isEmpty)
    let status = await h.currentStatus()
    #expect(status.lastTriage?.outcome == .outOfContext)
    #expect(status.lastMentorHold?.hold == .outOfContext(.noMatch(reason: "")))
    #expect(status.lastMentor == nil)
    #expect(try await h.journal.recentSuggestions(limit: 5).isEmpty)
    let calls = try await h.journal.recentModelCalls(limit: 5)
    #expect(calls.count == 1)
    #expect(calls.first?.outcome == .outOfContext)
  }

  /// An answer naming a context the question never offered, or a yes with
  /// no answer to read, is an error, never a verdict, so the mentor tier
  /// never runs on it.
  @Test func anAnswerOutsideTheQuestionsOptionsIsNeverAVerdict() async throws {
    let settings = Self.enforcing()
    let h = try await Harness(settings: settings)
    var answers = ScriptedClaudeClient.triageAnswers(worthALook: true, contexts: settings.contexts)
    answers["context"] = .choice(
      JevChoice(choice: "cooking", confidence: 0.9, probabilities: ["cooking": 1])
    )
    await h.client.enqueue(
      jev: .success(JevResponse(model: "jev-1.14.0", answers: answers, usage: Usage()))
    )
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    #expect(await h.client.sent.isEmpty)
    var status = await h.currentStatus()
    #expect(status.lastTriage?.outcome == .error)
    #expect(status.lastTriage?.detail?.hasPrefix("could not read the triage answers") == true)
    #expect(status.lastMentor == nil)

    // A missing answer is the same.
    h.clock.advance(by: .seconds(settings.triageMinInterval + 1))
    var missing = ScriptedClaudeClient.triageAnswers(worthALook: true, contexts: settings.contexts)
    missing["worth_a_look"] = nil
    await h.client.enqueue(
      jev: .success(JevResponse(model: "jev-1.14.0", answers: missing, usage: Usage()))
    )
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "other.swift"),
      expectCalls: 2
    )
    #expect(await h.client.sent.isEmpty)
    status = await h.currentStatus()
    #expect(status.lastTriage?.outcome == .error)
    #expect(status.lastMentor == nil)
  }

  @Test func enforcingWithNoContextDeclaredMakesNoModelCallAtAll() async throws {
    let h = try await Harness(settings: Self.enforcing(contexts: []))
    await h.client.enqueueTriage(worthALook: true)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.client.sent.isEmpty)
    #expect(await h.client.judged.isEmpty)
    let status = await h.currentStatus()
    #expect(status.lastGate?.hold == .noContextsDeclared)
    #expect(status.lastContext?.placement == .outside(.noContextsDeclared))
    #expect(status.lastRefreshHold?.hold == .unavailable(.noContextsDeclared))
  }

  @Test func beingInsideAContextStillLeavesTriagesOwnJudgementInCharge() async throws {
    let settings = Self.enforcing()
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(
      worthALook: false,
      contexts: settings.contexts,
      placedIn: "writing Swift"
    )
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    let status = await h.currentStatus()
    #expect(status.lastTriage?.outcome == .quiet)
    #expect(status.lastContext?.placement.contextName == "writing Swift")
    #expect(status.lastMentorHold?.hold == .triageSaidNo(reason: Self.passReason))
  }

  @Test func withTheSwitchOffNothingAboutContextsReachesTheRequestOrTheRecord() async throws {
    var settings = MentorSettings()
    settings.contexts = [MentorshipContext(name: "writing Swift")]
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    let triage = try #require(await h.client.judged.first?.request)
    #expect(triage.questions["context"] == nil)
    let body = String(decoding: try JevClient.encoder.encode(triage), as: UTF8.self)
    #expect(!body.contains("writing Swift"))
    let status = await h.currentStatus()
    #expect(status.lastContext?.placement == .notEnforced)
    // Nor the refresh gate, which is held only as not yet due.
    guard case .notDue = status.lastRefreshHold?.hold ?? .callInFlight else {
      Issue.record("expected the refresh to be held as not due, not by the contexts")
      return
    }
  }

  /// The understanding stands behind the context boundary as well: a due
  /// refresh waits while the last verdict put the frontmost app outside.
  @Test func anOutOfContextMomentNeverBuysARefresh() async throws {
    var settings = Self.enforcing()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    await h.client.enqueueTriage(worthALook: true, contexts: settings.contexts)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)

    // Triage ran and nothing else did: not the mentor tier, not a refresh.
    #expect(await h.client.judged.count == 1)
    #expect(await h.client.sent.isEmpty)
    let status = await h.currentStatus()
    #expect(status.lastMentorHold?.hold == .outOfContext(.noMatch(reason: "")))
    #expect(status.lastRefreshHold?.hold == .outOfContext(.noMatch(reason: "")))
    #expect(status.lastRefresh == nil)
    #expect(await h.currentUnderstanding()?.revision == 1)
  }

  @Test func aDueRefreshRunsInsideAContextAndWaitsForAnAppTriageHasNotPlaced() async throws {
    var settings = Self.enforcing()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    // Inside, with triage passing: no mentor call carries the record, so
    // the refresh of its own runs as it would with the switch off.
    await h.client.enqueueTriage(
      worthALook: false,
      contexts: settings.contexts,
      placedIn: "writing Swift"
    )
    await h.client.enqueue(json: Self.refresh, model: "claude-opus-5")
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 2)
    #expect(await h.client.sent.count == 1)
    #expect(await h.currentStatus().lastRefreshHold == nil)
    let record = try #require(await h.currentUnderstanding())
    #expect(record.revision == 2)
    #expect(record.source == .periodic)

    // Another app comes to the front before triage can place it: the
    // refresh waits for that verdict rather than trusting the last app's.
    await h.observe(
      Fixtures.observation(
        id: 2,
        at: h.clock.date,
        app: "Safari",
        bundleID: "com.apple.Safari",
        window: "Docs"
      ),
      expectCalls: 2
    )
    #expect(await h.client.sent.count == 1)
    #expect(await h.currentStatus().lastRefreshHold?.hold == .notPlacedInAContext)
  }

  @Test func editingTheContextListDropsTheRecordedVerdict() async throws {
    let settings = Self.enforcing()
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(
      worthALook: false,
      contexts: settings.contexts,
      placedIn: "writing Swift"
    )
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    #expect(await h.currentStatus().lastContext?.placement.contextName == "writing Swift")

    var unrelated = settings
    unrelated.toastTimeout = 90
    await h.updateSettings(unrelated)
    #expect(await h.currentStatus().lastContext?.placement.contextName == "writing Swift")

    var edited = unrelated
    edited.contexts = [MentorshipContext(name: "drafting documents")]
    await h.updateSettings(edited)
    #expect(await h.currentStatus().lastContext == nil)
  }

  @Test func theMentorTiersModelAndEffortReachItsRequestAndTriageAsksJev() async throws {
    var settings = MentorSettings()
    settings.mentorModel = "claude-fable-5-1"
    settings.mentorEffort = .xhigh
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-fable-5-1")
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 2)
    #expect(await h.client.judged.first?.request.model == ModelCatalog.jev.id)
    let sent = await h.client.sent
    #expect(sent.count == 1)
    #expect(sent[0].request.model == "claude-fable-5-1")
    #expect(sent[0].request.outputConfig?.effort == .xhigh)
    let json = String(decoding: try AnthropicClient.encoder.encode(sent[0].request), as: UTF8.self)
    #expect(json.contains(#""effort":"xhigh""#))
  }

  @Test func thumbnailIsWithheldWhenTheSettingIsOff() async throws {
    var settings = MentorSettings()
    settings.sendThumbnail = false
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence)
    await h.observe(
      Fixtures.observation(id: 1, at: h.clock.date, jpeg: Data(repeating: 1, count: 50)),
      expectCalls: 2
    )
    let mentor = try #require(await h.client.sent.last?.request)
    #expect(mentor.imageByteCount == 0)
    #expect(mentor.messages[0].content.count == 1)
    let status = await h.currentStatus()
    #expect(status.lastMentor?.outcome == .nothingToSay)
    #expect(try await h.journal.recentSuggestions(limit: 5).isEmpty)
  }

  @Test func lowConfidenceSuggestionsAreLoggedNotShown() async throws {
    var settings = MentorSettings()
    settings.minimumConfidence = 0.7
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.suggestion(confidence: 0.5))
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date, text: "one"), expectCalls: 2)
    let status = await h.currentStatus()
    #expect(status.lastMentor?.outcome == .belowConfidence)
    #expect(status.lastMentor?.detail == "Use --filter (confidence 50%)")
    #expect(try await h.journal.recentSuggestions(limit: 5).isEmpty)
  }

  @Test func suppressedCategoriesAreToldToTheModelAndDroppedIfRaisedAnyway() async throws {
    var settings = MentorSettings()
    settings.neverRules = [
      NeverRule(
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        category: .tool,
        createdAt: Harness.start
      )
    ]
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.suggestion(category: "tool", confidence: 0.95))
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date, text: "one"), expectCalls: 2)
    let status = await h.currentStatus()
    #expect(status.lastMentor?.outcome == .suppressed)
    let mentorRequest = try #require(await h.client.sent.last?.request)
    guard case .text(let text) = mentorRequest.messages[0].content.last else {
      Issue.record("expected text")
      return
    }
    #expect(text.contains("do not raise these): tool."))
    #expect(try await h.journal.recentSuggestions(limit: 5).isEmpty)
  }

  /// Off means off: suggestions turned off while triage is on the network
  /// stop the mentor call it would have led to.
  @Test func turningSuggestionsOffDuringTriageStopsTheMentorCall() async throws {
    let h = try await Harness()
    await h.client.setDelay(.milliseconds(400))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.suggestion())
    h.send(.observation(Fixtures.observation(id: 1, at: h.clock.date)))
    await h.clock.waitForSleepers()
    #expect(await h.currentStatus().inFlight == .triage)

    var off = MentorSettings()
    off.enabled = false
    await h.updateSettings(off)
    // A mentor call made regardless answers at once rather than on the clock.
    await h.client.setDelay(.zero)
    h.clock.advance(by: .milliseconds(400))
    // The refresh gate runs last for an observation, whatever the tiers did.
    await h.waitUntil { $0.inFlight == nil && $0.lastRefreshHold != nil }
    #expect(await h.currentStatus().lastMentorHold?.hold == .unavailable(.disabled))
    #expect(await h.client.judged.map(\.call.kind) == ["triage"])
    #expect(await h.client.sent.isEmpty)
  }

  @Test func nothingIsSentWithoutAKeyAndKeyChangesAreNoticed() async throws {
    let h = try await Harness(key: nil)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.callCount() == 0)
    let status = await h.currentStatus()
    #expect(status.availability == .noAPIKey)
    #expect(status.lastGate?.hold == .noAPIKey)

    try h.keyStore.save("sk-ant-new", for: .anthropic)
    await h.apiKeyChanged()
    #expect(await h.currentStatus().availability == .ready)
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "b", text: "b"),
      expectCalls: 2
    )
    #expect(await h.client.sent.first?.route == CallRoute(.anthropic, key: "sk-ant-new"))
  }

  /// Without a TypeSafe key nothing is triaged, and so nothing reaches the
  /// mentor tier or refreshes the understanding; Athina says it is waiting
  /// for the key, and a saved one is noticed.
  @Test func nothingIsTriagedWithoutATypeSafeKey() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      typeSafeKey: nil,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.callCount() == 0)
    var status = await h.currentStatus()
    #expect(status.availability == .noTriageKey)
    #expect(status.lastGate?.hold == .noTriageKey)
    #expect(status.lastRefreshHold?.hold == .unavailable(.noTriageKey))
    #expect(await h.hasAPIKey)
    #expect(await h.hasTriageKey == false)
    #expect(
      await h.testTriageConnection() == .failure(.transport("no TypeSafe key saved"))
    )

    try h.keyStore.save("ts-new", for: .typeSafe)
    await h.apiKeyChanged()
    status = await h.currentStatus()
    #expect(status.availability == .ready)
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "b", text: "b"),
      expectCalls: 1
    )
    #expect(await h.client.judged.first?.route == CallRoute(.typeSafe, key: "ts-new"))
  }

  /// Test Connection asks the provider in force on its cheapest model, and
  /// TypeSafe's Jev a question of its own, each with its own key.
  @Test func eachKeyHasItsOwnTestConnection() async throws {
    let h = try await Harness()
    await h.client.enqueue(json: "OK", model: "claude-haiku-4-5-20251001")
    #expect(await h.testConnection() == .success("claude-haiku-4-5-20251001"))
    let sent = try #require(await h.client.sent.first)
    #expect(sent.request.model == ModelCatalog.haiku45.id)
    #expect(sent.route == CallRoute(.anthropic, key: "sk-ant-test"))

    await h.client.enqueue(
      jev: .success(
        JevResponse(model: "jev-1.14.0", answers: ["greeting": .noul(0.97)], usage: Usage())
      )
    )
    #expect(await h.testTriageConnection() == .success("jev-1.14.0"))
    let judged = try #require(await h.client.judged.first)
    #expect(judged.route == CallRoute(.typeSafe, key: "ts-test-key"))
    #expect(judged.call.kind == ModelTier.test.rawValue)
    let calls = try await h.journal.recentModelCalls(limit: 2)
    #expect(calls.map(\.provider) == [.typeSafe, .anthropic])
    #expect(calls.allSatisfy { $0.tier == .test && $0.outcome == .ok })

    // An answer that does not answer the question is a failure.
    await h.client.enqueue(
      jev: .success(JevResponse(model: "jev-1.14.0", answers: [:], usage: Usage()))
    )
    #expect(
      await h.testTriageConnection()
        == .failure(.badResponse("no answer to greeting"))
    )
  }

  /// A harness whose journal already holds `spent` dollars of calls this
  /// hour, as a relaunch finds them, on a clock started at `start`.
  private func harness(spent: Double, cap: Double, at start: Date) async throws -> Harness {
    var settings = MentorSettings()
    settings.hourlySpendCap = cap
    let journal = try Journal.inMemory()
    let clock = AdjustableClock(startingAt: start)
    try await journal.record(
      ModelCallRecord(
        timestamp: start,
        tier: .mentor,
        model: "claude-fable-5-1",
        promptVersion: 1,
        promptCharacters: 10,
        imageBytes: 0,
        usage: Usage(),
        cost: spent,
        latency: 1,
        outcome: .suggested,
        detail: nil
      )
    )
    return await Harness(
      settings: settings,
      journal: journal,
      client: ScriptedClaudeClient(clock: clock),
      clock: clock
    )
  }

  @Test func spendCapStopsCallsAndSeedsFromTheJournal() async throws {
    let h = try await harness(spent: 0.06, cap: 0.05, at: Harness.start)
    let status = await h.currentStatus()
    #expect(status.spendThisHour == 0.06)
    if case .capReached = status.availability {
    } else {
      Issue.record("expected the cap to be reached")
    }
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.client.sent.isEmpty)
    if case .spendCapReached = await h.currentStatus().lastGate?.hold {
    } else {
      Issue.record("expected a spend cap hold")
    }
  }

  /// A call a newer build logged with a tier this one does not know is left
  /// out of the call log, but its cost still counts toward the hour's spend.
  @Test func aCallWithAnUnknownTierStillCountsTowardTheSeededSpend() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("athina-newer-tier-\(UUID().uuidString).sqlite")
    defer {
      for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: url.path + suffix)
      }
    }
    let journal = try Journal(url: url)
    try await journal.record(
      ModelCallRecord(
        timestamp: Harness.start,
        tier: .mentor,
        model: "claude-fable-5-1",
        promptVersion: 1,
        promptCharacters: 10,
        imageBytes: 0,
        usage: Usage(),
        cost: 0.06,
        latency: 1,
        outcome: .suggested,
        detail: nil
      )
    )
    try runSQL(at: url, "UPDATE model_calls SET tier = 'fromANewerBuild'")
    var settings = MentorSettings()
    settings.hourlySpendCap = 0.05
    let clock = AdjustableClock(startingAt: Harness.start)
    let h = await Harness(
      settings: settings,
      journal: journal,
      client: ScriptedClaudeClient(clock: clock),
      clock: clock
    )
    #expect(try await journal.recentModelCalls(limit: 5).isEmpty)
    #expect(await h.currentStatus().spendThisHour == 0.06)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.client.sent.isEmpty)
  }

  /// The cap holds every call until the clock hour turns, not an hour after
  /// the spend, and then releases at once.
  @Test func theSpendCapReleasesAtTheTopOfTheHour() async throws {
    let nextHour = SpendMeter.nextHourStart(after: Harness.start)
    // Ten minutes before the hour turns, with this hour already over the cap.
    let h = try await harness(spent: 0.06, cap: 0.05, at: nextHour.addingTimeInterval(-600))
    #expect(await h.currentStatus().availability == .capReached(until: nextHour))
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.currentStatus().lastGate?.hold == .spendCapReached(until: nextHour))

    h.clock.advance(toDate: nextHour.addingTimeInterval(-1))
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "b", text: "b"),
      expectCalls: 0
    )
    #expect(await h.client.sent.isEmpty)
    #expect(await h.currentStatus().lastGate?.hold == .spendCapReached(until: nextHour))

    h.clock.advance(toDate: nextHour)
    await h.observe(
      Fixtures.observation(id: 3, at: h.clock.date, window: "c", text: "c"),
      expectCalls: 1
    )
    #expect(await h.callCount() == 1)
    let status = await h.currentStatus()
    #expect(status.lastGate?.hold == nil)
    #expect(status.availability == .ready)
    // Only the call just made counts toward the new hour.
    #expect(status.callsThisHour == 1)
    #expect(status.spendThisHour < 0.05)
  }

  /// A launch that cannot read this hour's calls does not know what they
  /// cost, so the cap holds every call until the hour turns rather than
  /// counting from zero.
  @Test func anHourWhoseSpendCannotBeReadAtLaunchHoldsCallsUntilItEnds() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("athina-unreadable-\(UUID().uuidString).sqlite")
    defer {
      for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: url.path + suffix)
      }
    }
    let journal = try Journal(url: url)
    try runSQL(at: url, "DROP TABLE model_calls")
    let nextHour = SpendMeter.nextHourStart(after: Harness.start)
    // Ten minutes before the hour turns, short of a refresh interval of use.
    let clock = AdjustableClock(startingAt: nextHour.addingTimeInterval(-600))
    let h = await Harness(
      journal: journal,
      client: ScriptedClaudeClient(clock: clock),
      clock: clock
    )
    #expect(await h.currentStatus().availability == .capReached(until: nextHour))
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.callCount() == 0)
    #expect(await h.currentStatus().lastGate?.hold == .spendCapReached(until: nextHour))

    h.clock.advance(toDate: nextHour)
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "b", text: "b"),
      expectCalls: 1
    )
    #expect(await h.client.judged.map(\.call.kind) == ["triage"])
    #expect(await h.client.sent.isEmpty)
    #expect(await h.currentStatus().availability == .ready)
  }

  @Test(arguments: [
    (
      Result<JevResponse, ClaudeClientError>.failure(
        .api(status: 529, type: "overloaded_error", message: "Overloaded")
      ),
      "overloaded_error (HTTP 529): Overloaded"
    ),
    (
      .failure(.api(status: 402, type: "billing_error", message: "Payment required")),
      "billing_error (HTTP 402): Payment required"
    ),
    (
      .success(JevResponse(model: "m", answers: [:], usage: Usage())),
      "could not read the triage answers: bad response: no answer to sign"
    ),
    (
      .success(
        JevResponse(
          model: "m",
          answers: ["worth_a_look": .noul(1.5), "sign": .noul(0.5)],
          usage: Usage()
        )
      ),
      "could not read the triage answers: bad response: sign was answered as noul, asked as choice"
    ),
  ])
  func errorsAndUnreadableAnswersAreRecordedNeverShown(
    response: Result<JevResponse, ClaudeClientError>,
    detail: String
  ) async throws {
    let h = try await Harness()
    await h.client.enqueue(jev: response)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date, text: "one"), expectCalls: 1)
    let status = await h.currentStatus()
    #expect(status.lastTriage?.outcome == .error)
    #expect(status.lastTriage?.detail == detail)
    #expect(status.lastMentor == nil)
    let calls = try await h.journal.recentModelCalls(limit: 10)
    #expect(calls.count == 1)
    #expect(calls.first?.outcome == .error)
  }

  /// A mentor reply that does not match its schema is journaled with the
  /// field the decoder stopped at, named by its path in the reply's JSON,
  /// and never with what the reply said there.
  @Test(arguments: [
    (
      #"""
      {"reason": "Saw it", "suggestion": {"title": "Use --filter", "body": "b", \#
      "explanation": "e", "category": "shortcut", "confidence": "high"}}
      """#,
      "suggestion.confidence: expected Double"
    ),
    (
      #"""
      {"reason": "Saw it", "suggestion": {"body": "b", "explanation": "e", \#
      "category": "shortcut", "confidence": 0.9}}
      """#,
      "suggestion.title: missing"
    ),
    (
      #"""
      {"reason": "Saw it", "suggestion": {"title": "Use --filter", "body": "b", \#
      "explanation": "e", "category": "hotkey", "confidence": 0.9}}
      """#,
      "suggestion.category: invalid value"
    ),
    (#"{"reason": null, "suggestion": null}"#, "reason: null, expected String"),
  ])
  func aMentorReplyThatDoesNotMatchItsSchemaNamesTheFieldItFailedAt(
    reply: String,
    reason: String
  ) async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: reply)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date, text: "one"), expectCalls: 2)
    let detail = "could not parse the Little Owl reply (\(reason))"
    let status = await h.currentStatus()
    #expect(status.lastMentor?.outcome == .error)
    #expect(status.lastMentor?.detail == detail)
    #expect(try await h.journal.recentModelCalls(limit: 1).first?.detail == detail)
    #expect(try await h.journal.recentSuggestions(limit: 5).isEmpty)
  }

  @Test func feedbackIsJournaledAndPublished() async throws {
    let h = try await Harness()
    let stored = try await h.journal.record(
      Suggestion(
        timestamp: h.clock.date,
        bundleID: "com.a",
        appName: "A",
        windowTitle: nil,
        category: .workflow,
        title: "T",
        body: "B",
        explanation: "E",
        confidence: 0.8,
        observationID: nil,
        model: "m",
        promptVersion: 1
      )
    )
    let updated = await h.recordFeedback(suggestionID: stored.id, feedback: .never)
    #expect(updated?.feedback == .never)
    #expect(updated?.feedbackAt != nil)
    #expect(try await h.journal.suggestion(id: stored.id)?.feedback == .never)
    let events = try await h.journal.recentEvents(limit: 3)
    #expect(events.first?.kind == .feedback)
    #expect(events.first?.detail == "Never for this: T")
    #expect(await h.recordFeedback(suggestionID: 9999, feedback: .notNow) == nil)

    // A non-answer after it, a toast closed from the History window's copy
    // before the list had the answer back, keeps the answer and journals
    // nothing more.
    #expect(await h.recordFeedback(suggestionID: stored.id, feedback: .dismissed) == nil)
    #expect(try await h.journal.suggestion(id: stored.id)?.feedback == .never)
    #expect(try await h.journal.recentEvents(limit: 3) == events)
  }

  /// The history a relaunched app loads must carry the expiry recorded for a
  /// toast that was still up at quit, not a nil that reads as still showing.
  @Test(.temporaryDirectory) func expiryRecordedAtQuitIsInHistoryAfterRelaunch() async throws {
    let url = TemporaryDirectory.url.appendingPathComponent("journal.sqlite")
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let id: Int64
    do {
      let journal = try Journal(url: url)
      let loop = await Harness(
        unstartedWith: MentorSettings(),
        journal: journal,
        client: ScriptedClaudeClient(),
        keyStore: InMemoryKeyStore(key: "sk-ant-test"),
        clock: AdjustableClock(startingAt: now),
        consented: true
      )
      let stored = try await journal.record(
        Suggestion(
          timestamp: now,
          bundleID: "com.a",
          appName: "A",
          windowTitle: nil,
          category: .workflow,
          title: "T",
          body: "B",
          explanation: "E",
          confidence: 0.8,
          observationID: nil,
          model: "m",
          promptVersion: 1
        )
      )
      id = stored.id
      #expect(
        await loop.recordFeedback(suggestionID: id, feedback: .expired, at: now + 30)?.feedback
          == .expired
      )
      await loop.stop()
    }
    let relaunched = try Journal(url: url)
    let history = try await relaunched.recentSuggestions(limit: 10)
    #expect(history.map(\.id) == [id])
    #expect(history.first?.feedback == .expired)
    #expect(history.first?.feedbackAt == now + 30)
    #expect(try await relaunched.recentEvents(limit: 1).first?.detail == "Expired: T")
  }

  @Test func testConnectionReportsModelOrError() async throws {
    let h = try await Harness()
    await h.client.enqueue(json: "OK", model: "claude-haiku-4-5-20251001")
    #expect(await h.testConnection() == .success("claude-haiku-4-5-20251001"))
    await h.client.enqueue(
      .failure(.api(status: 401, type: "authentication_error", message: "invalid x-api-key"))
    )
    #expect(
      await h.testConnection()
        == .failure(.api(status: 401, type: "authentication_error", message: "invalid x-api-key"))
    )
    let request = try #require(await h.client.sent.first?.request)
    #expect(request.maxTokens == 16)
    #expect(request.system.isEmpty)
    let calls = try await h.journal.recentModelCalls(limit: 5)
    #expect(calls.map(\.outcome) == [.error, .ok])
    #expect(calls.allSatisfy { $0.tier == .test })
    let keyless = try await Harness(key: nil)
    #expect(await keyless.testConnection() == .failure(.transport("no API key saved")))
  }

  // MARK: Understanding

  @Test func aMentorCallCarriesTheUnderstandingForwardForFree() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )

    let record = try #require(await h.currentUnderstanding())
    #expect(record.revision == 1)
    #expect(record.source == .mentorCall)
    // The mentor call was already paid for, so the refresh rode along free.
    #expect(record.cost == 0)
    #expect(record.cumulativeCost == 0)
    #expect(record.content.primaryGoal?.goal == "ship the mentor loop")
    #expect(record.promptVersion == MentorPrompts.version)

    // And it is in the journal, so a relaunch finds it.
    let stored = try #require(try await h.journal.latestUnderstanding())
    #expect(stored.content == record.content)
    #expect(stored.revision == 1)

    // No call of the understanding tier was made: the refresh was free.
    let calls = try await h.journal.recentModelCalls(limit: 10)
    #expect(!calls.contains { $0.tier == .understanding })
    #expect(await h.currentStatus().understanding?.revision == 1)
  }

  @Test func anExistingUnderstandingGoesToMentorAsItsOwnUncachedSystemBlock() async throws {
    let h = try await Harness(understanding: Self.existing(age: 60))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )

    let sent = await h.client.sent
    let mentor = try #require(sent.last?.request)
    #expect(mentor.system.count == 2)
    #expect(mentor.system[0].text == MentorPrompts.mentorSystem)
    // The prompt keeps its cache marker; the block after it changes on
    // every mentor call, so it carries none.
    #expect(mentor.system[0].cacheControl == .ephemeral)
    #expect(mentor.system[1].cacheControl == nil)
    #expect(mentor.system[1].text.contains("ship the mentor loop"))
    #expect(mentor.system[1].text.contains("revision 1"))
    guard case .text(let mentorText) = mentor.messages[0].content.last else {
      Issue.record("expected the mentor message text")
      return
    }
    #expect(mentorText.contains("standing understanding is the block above"))

    // Triage got the compact paragraph in its state, not the record.
    let triage = try #require(await h.client.judged.first?.request)
    guard case .object(let state) = triage.state,
      case .string(let standing)? = state["standing_understanding"]
    else {
      Issue.record("expected triage's state to carry the understanding")
      return
    }
    #expect(standing.hasPrefix("The user appears to be working toward: ship the mentor loop"))
  }

  @Test func thereIsNoUnderstandingBlockOrParagraphBeforeOneExists() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )

    let sent = await h.client.sent
    let triage = try #require(await h.client.judged.first?.request)
    guard case .object(let state) = triage.state,
      case .string(let standing)? = state["standing_understanding"]
    else {
      Issue.record("expected triage's state to say there is no understanding")
      return
    }
    #expect(standing.hasPrefix("none yet"))

    let mentor = try #require(sent.last?.request)
    #expect(mentor.system.count == 1)
    guard case .text(let mentorText) = mentor.messages[0].content.last else {
      Issue.record("expected the mentor message text")
      return
    }
    #expect(mentorText.contains("no standing understanding yet"))
    #expect(mentorText.contains("do not raise the three goal categories"))
  }

  @Test func aMentorReplyWithoutAnUnderstandingLeavesTheRecordAlone() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silenceWithoutUnderstanding, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )
    #expect(await h.currentUnderstanding() == nil)
    #expect(await h.currentStatus().lastMentor?.outcome == .nothingToSay)
  }

  /// The suggestion is what the user came for, so a malformed understanding
  /// must not take it down with it.
  @Test func aMalformedUnderstandingStillDeliversTheSuggestion() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json:
        #"""
        {"reason": "r", "suggestion": {"title": "Use --filter", "body": "b", "explanation": \#
        "e", "category": "shortcut", "confidence": 0.9, "judged_goal": null}, \#
        "updated_understanding": "not an object"}
        """#,
      model: "claude-opus-5"
    )
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )
    #expect(await h.currentStatus().lastMentor?.outcome == .suggested)
    #expect(await h.currentUnderstanding() == nil)
  }

  @Test func aPeriodicRefreshRunsWhenNoMentorCallHasAndCountsAgainstSpend() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    // A record older than the interval, with work all the way since, so
    // this stretch has had no mentor call to carry it and a refresh of its
    // own is due.
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    await h.client.enqueueTriage(worthALook: false)
    await h.client.enqueue(
      json: Self.refresh,
      model: "claude-opus-5",
      usage: Usage(inputTokens: 3000, outputTokens: 500)
    )
    await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 2)

    let record = try #require(await h.currentUnderstanding())
    #expect(record.source == .periodic)
    #expect(record.revision == 2)
    #expect(record.cost > 0)
    // The earlier revision's cost carries forward into the running total.
    #expect(record.cumulativeCost == 0.02 + record.cost)

    let refreshCall = try #require(
      try await h.journal.recentModelCalls(limit: 10).first { $0.tier == .understanding }
    )
    #expect(refreshCall.outcome == .refreshed)
    #expect(refreshCall.detail == "Goal firmed up")
    #expect(refreshCall.imageBytes == 0)
    #expect(refreshCall.cost > 0)

    // It is priced into the hour like every other call.
    let status = await h.currentStatus()
    #expect(status.spendThisHour >= refreshCall.cost)
    #expect(status.callsThisHour == 2)
    #expect(status.lastRefresh?.tier == .understanding)
    #expect(status.understanding?.revision == 2)

    // A refresh is text only, on its own prompt and schema.
    let sent = try #require(await h.client.sent.last?.request)
    #expect(sent.system.first?.text == MentorPrompts.understandingSystem)
    #expect(sent.outputConfig?.format?.schema == MentorPrompts.understandingRefreshSchema)
    #expect(sent.outputConfig?.effort == .low)
    #expect(sent.imageByteCount == 0)
    // And it is given as long as a reply of that size can take.
    #expect(await h.client.sent.last?.timeout == MentorLoop.timeout(forReplyOf: sent.maxTokens))
  }

  /// Work before a break longer than the interval but shorter than the idle
  /// gap is still folded in: a refresh reads everything since the record was
  /// written, not a window around the present.
  @Test func aRefreshAfterABreakStillReadsTheWorkBeforeIt() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    // Written 72 minutes ago; twelve minutes of work followed, then an hour away.
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 72 * 60),
      activeUse: 12 * 60
    )
    for minute in 1...12 {
      try await h.journal.record(
        Fixtures.observation(
          at: h.clock.date.addingTimeInterval(Double(-72 * 60 + minute * 60)),
          window: "prebreak-\(minute).swift",
          text: "prebreak work screen \(minute)"
        )
      )
    }
    await h.client.enqueueTriage(worthALook: false)
    await h.client.enqueue(json: Self.refresh, model: "claude-opus-5")
    await h.observe(
      Fixtures.observation(at: h.clock.date, text: "back at the desk"),
      expectCalls: 2
    )
    guard case .text(let message)? = await h.client.sent.last?.request.messages[0].content.last
    else {
      Issue.record("expected a text refresh message")
      return
    }
    #expect(
      message.contains("prebreak work screen 1\n") || message.contains("prebreak work screen 1 ")
    )
    #expect(message.contains("prebreak work screen 12"))
    #expect(!message.contains("left out"))
  }

  /// A mentor call rewrites the record, so its window takes every screen
  /// journaled after the ones the record's last write read, rather than
  /// stopping at the mentor window.
  @Test func aMentorCallReadsEveryScreenSinceTheRecordWasWritten() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.upperBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 14 * 60, coveredThrough: 0)
    )
    try await h.journal.record(
      Fixtures.observation(
        at: h.clock.date.addingTimeInterval(-13 * 60),
        window: "early.swift",
        text: "work just after the record was written"
      )
    )
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date, text: "the screen now")),
      expectCalls: 2
    )
    guard case .text(let message)? = await h.client.sent.last?.request.messages[0].content.last
    else {
      Issue.record("expected a text mentor message")
      return
    }
    #expect(message.contains("work just after the record was written"))
    #expect(message.contains("the screen now"))
    #expect(!message.contains("left out"))
    #expect(await h.currentUnderstanding()?.revision == 2)
  }

  /// The mentor window also holds screens the record's last write already read.
  ///
  /// When the budget leaves some of those out they are still in the record, so
  /// only the ones journaled after them are counted as left out.
  @Test func aMentorCallCountsOnlyTheScreensTheRecordDoesNotCoverAsLeftOut() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.upperBound
    settings.mentorWindowTokenBudget = 500
    let dense = String(repeating: "word ", count: 200)
    let covered = (0..<5).map { i in
      Fixtures.observation(
        at: Harness.start.addingTimeInterval(-300 + Double(i) * 20),
        window: "before\(i).swift",
        text: "before \(i) \(dense)"
      )
    }
    let h = try await Harness(
      settings: settings,
      screens: covered,
      understanding: Self.existing(age: 120, coveredThrough: 5)
    )
    for i in 0..<5 {
      try await h.journal.record(
        Fixtures.observation(
          at: h.clock.date.addingTimeInterval(-100 + Double(i) * 15),
          window: "after\(i).swift",
          text: "after \(i) \(dense)"
        )
      )
    }
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date, text: "the screen now")),
      expectCalls: 2
    )
    guard case .text(let message)? = await h.client.sent.last?.request.messages[0].content.last
    else {
      Issue.record("expected a text mentor message")
      return
    }
    // The screen now and the newest before it fit; of the nine older
    // screens left out, the record's last write already read five.
    #expect(message.contains("after 4 word"))
    #expect(!message.contains("after 3 word"))
    #expect(message.contains("4 older screens from this period"))
  }

  /// Relaunches over the same journal and client and runs one mentor call,
  /// returning the text of its message.
  private func mentorMessageAfterRelaunch(_ h: Harness) async throws -> String? {
    await h.stop()
    let relaunched = await h.relaunched()
    await h.client.setDelay(.zero)
    let sentBefore = await h.callCount()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await relaunched.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date, text: "the screen now")),
      expectCalls: sentBefore + 2
    )
    guard case .text(let message)? = await h.client.sent.last?.request.messages[0].content.last
    else { return nil }
    return message
  }

  /// A screen whose capture started before a mentor call read the journal, but
  /// that was journaled after it, is not in that call's window.
  ///
  /// The cursor the call stores stops at what it read, so the next window, here
  /// after a relaunch, takes the screen however old its timestamp.
  @Test func aScreenJournaledAfterAMentorCallReadTheJournalIsInTheNextWindow() async throws {
    let h = try await Harness(understanding: Self.existing(age: 60, coveredThrough: 0))
    await h.client.setDelay(.milliseconds(300))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    let read = try await h.journal.record(Fixtures.observation(at: h.clock.date))
    h.send(.observation(read))
    // Each call is held in flight until the clock moves past its delay.
    await h.clock.waitForSleepers()
    h.clock.advance(by: .milliseconds(300))
    await h.clock.waitForSleepers()
    #expect(await h.currentStatus().inFlight == .mentor)
    let late = try await h.journal.record(
      Fixtures.observation(
        at: h.clock.date.addingTimeInterval(-3600),
        window: "late.swift",
        text: "captured early, journaled late"
      )
    )
    h.clock.advance(by: .milliseconds(300))
    await h.waitUntil { $0.lastMentor != nil && $0.inFlight == nil }

    let record = try #require(await h.currentUnderstanding())
    #expect(record.revision == 2)
    #expect(record.coveredThroughObservationID == read.id)
    #expect(late.id > read.id)
    let message = try #require(try await mentorMessageAfterRelaunch(h))
    #expect(message.contains("captured early, journaled late"))
  }

  /// The same for a periodic refresh.
  @Test func aScreenJournaledAfterARefreshReadTheJournalIsInTheNextWindow() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400, coveredThrough: 0),
      activeUse: 400
    )
    await h.client.setDelay(.milliseconds(300))
    await h.client.enqueueTriage(worthALook: false)
    await h.client.enqueue(json: Self.refresh, model: "claude-opus-5")
    let read = try await h.journal.record(Fixtures.observation(at: h.clock.date))
    h.send(.observation(read))
    await h.clock.waitForSleepers()
    h.clock.advance(by: .milliseconds(300))
    await h.clock.waitForSleepers()
    #expect(await h.currentStatus().inFlight == .understanding)
    let late = try await h.journal.record(
      Fixtures.observation(
        at: h.clock.date.addingTimeInterval(-3600),
        window: "late.swift",
        text: "captured early, journaled late"
      )
    )
    h.clock.advance(by: .milliseconds(300))
    await h.waitUntil { $0.lastRefresh != nil && $0.inFlight == nil }

    let record = try #require(await h.currentUnderstanding())
    #expect(record.revision == 2)
    #expect(record.source == .periodic)
    #expect(record.coveredThroughObservationID == read.id)
    #expect(late.id > read.id)
    let message = try #require(try await mentorMessageAfterRelaunch(h))
    #expect(message.contains("captured early, journaled late"))
  }

  /// A period with more screens than one journal read returns still tells
  /// the model how many were left out in all.
  @Test func aRefreshCountsTheScreensBeyondTheLookbackAsLeftOut() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    let total = MentorLoop.windowLookback + 5
    for i in 0..<total {
      try await h.journal.record(
        Fixtures.observation(
          at: h.clock.date.addingTimeInterval(-390 + Double(i)),
          window: "w\(i).swift",
          text: "screen \(i)"
        )
      )
    }
    await h.client.enqueueTriage(worthALook: false)
    await h.client.enqueue(json: Self.refresh, model: "claude-opus-5")
    await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 2)
    guard case .text(let message)? = await h.client.sent.last?.request.messages[0].content.last
    else {
      Issue.record("expected a text refresh message")
      return
    }
    // Forty entries fit; everything older, read or not, is counted.
    #expect(message.contains("\(total - 40) older screens"))
  }

  /// A refresh that fails is not tried again on the next observation: the
  /// attempt starts the interval over, as the other tiers' calls do.
  @Test func aFailedRefreshWaitsAWholeIntervalBeforeTryingAgain() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    await h.client.enqueueTriage(worthALook: false)
    await h.client.enqueue(
      .failure(.api(status: 529, type: "overloaded_error", message: "Overloaded"))
    )
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 2)
    #expect(await h.currentStatus().lastRefresh?.outcome == .error)
    #expect(await h.currentUnderstanding()?.revision == 1)

    // The record is as overdue as before, but the attempt was just made.
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "other.swift"),
      expectCalls: 2
    )
    #expect(await h.callCount() == 2)
    guard case .notDue = await h.currentStatus().lastRefreshHold?.hold ?? .callInFlight else {
      Issue.record("expected the failed refresh to hold the gate for a whole interval")
      return
    }
  }

  @Test func aRefreshReplyWithNoUnderstandingIsAnErrorAndChangesNothing() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    await h.client.enqueueTriage(worthALook: false)
    await h.client.enqueue(
      json:
        #"""
        {"reason": "Nothing known", "understanding": {"goals": [], "timeline": [], \#
        "mentor_history": [], "open_concerns": []}}
        """#,
      model: "claude-opus-5"
    )
    await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 2)
    let status = await h.currentStatus()
    #expect(status.lastRefresh?.outcome == .error)
    #expect(status.lastRefresh?.detail == "the refresh reply carried no understanding")
    #expect(await h.currentUnderstanding()?.revision == 1)
  }

  @Test func noRefreshCallIsMadeBeforeTheIntervalHasPassed() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 1)
    #expect(await h.callCount() == 1)
    guard case .notDue = await h.currentStatus().lastRefreshHold?.hold ?? .callInFlight else {
      Issue.record("expected the refresh to be held as not due")
      return
    }
    #expect(await h.currentUnderstanding() == nil)
  }

  @Test func aDueRefreshStillDoesNotRunWhilePausedOrIdle() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    // Due, exactly as in the test above, but the session is not available.
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    h.send(.modeChanged(.paused))
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 0)
    #expect(await h.client.sent.isEmpty)
    #expect(await h.currentStatus().lastRefreshHold?.hold == .unavailable(.paused))

    h.send(.modeChanged(.idle))
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "other.swift"),
      expectCalls: 0
    )
    #expect(await h.client.sent.isEmpty)
    #expect(await h.currentStatus().lastRefreshHold?.hold == .unavailable(.idle))
    // Nothing was spent and the record is untouched.
    #expect(await h.currentUnderstanding()?.revision == 1)
  }

  /// The record was written an hour ago, the user worked five minutes, then was
  /// at lunch until now.
  ///
  /// The hour away is not use, so the first observation back triages and buys
  /// no refresh over the few screens since; it comes due after ten more minutes
  /// of work.
  @Test func comingBackFromLunchBuysNoRefreshOverTheScreensSince() async throws {
    let h = try await Harness(understanding: Self.existing(age: 3600), activeUse: 300)
    await h.client.enqueueTriage(worthALook: false)
    let back = h.clock.date
    await h.observe(Fixtures.observation(id: 1, at: back), expectCalls: 1)

    #expect(await h.callCount() == 1)
    #expect(
      !(try await h.journal.recentModelCalls(limit: 10)).contains { $0.tier == .understanding }
    )
    #expect(await h.currentUnderstanding()?.revision == 1)
    let status = await h.currentStatus()
    guard case .notDue(let until) = status.lastRefreshHold?.hold ?? .callInFlight else {
      Issue.record("expected the refresh to be held as not due")
      return
    }
    // The observation arrived a millisecond after `back`, which counts.
    // The triage call's spend stretches it by a fraction of a second too.
    #expect(abs(until.timeIntervalSince(back) - 600) < 1)
    #expect(status.nextRefreshAt == until)
    let kept = try #require(try await h.journal.refreshPeriod())
    #expect(abs(kept.activeUse - 300) < 0.01)
  }

  /// While the loop runs, the count stands still from the moment the user
  /// goes idle until they are back, and the next refresh moves later by
  /// exactly as long as they were away.
  @Test func timeSpentIdleWhileRunningIsNotCounted() async throws {
    let h = try await Harness(understanding: Self.existing(age: 60), activeUse: 60)
    await h.waitUntil { $0.nextRefreshAt != nil }
    let before = try #require(await h.currentStatus().nextRefreshAt)

    h.send(.modeChanged(.idle))
    await h.waitUntil { $0.nextRefreshAt == nil }
    #expect(await h.currentStatus().nextRefreshAt == nil)
    let wentIdle = try #require(try await h.journal.refreshPeriod())

    // Ten minutes away from the keyboard.
    h.clock.advance(by: .seconds(600))
    h.send(.modeChanged(.watching))
    await h.waitUntil { $0.nextRefreshAt != nil }
    let cameBack = try #require(try await h.journal.refreshPeriod())
    #expect(cameBack.activeUse == wentIdle.activeUse)
    #expect(cameBack.countedAt.timeIntervalSince(wentIdle.countedAt) == 600)
    let after = try #require(await h.currentStatus().nextRefreshAt)
    #expect(after.timeIntervalSince(before) == 600)
  }

  /// A relaunch carries the count on: what was counted before the quit still
  /// counts, and the hour the app was closed does not.
  @Test func aRelaunchCarriesTheCountOnWithoutTheTimeTheAppWasClosed() async throws {
    let h = try await Harness(understanding: Self.existing(age: 3600), activeUse: 840)
    await h.waitUntil { $0.nextRefreshAt != nil }
    await h.stop()
    let atQuit = try #require(try await h.journal.refreshPeriod())
    #expect(atQuit.activeUse == 840)

    let relaunched = await h.relaunched(after: .seconds(3600))
    await h.client.enqueueTriage(worthALook: false)
    let back = h.clock.date
    await relaunched.observe(Fixtures.observation(id: 1, at: back), expectCalls: 1)
    #expect(await h.callCount() == 1)
    guard
      case .notDue(let until) = await relaunched.currentStatus().lastRefreshHold?.hold
        ?? .callInFlight
    else {
      Issue.record("expected the refresh to be held as not due")
      return
    }
    // One more minute of the fifteen, not a whole interval again, give
    // or take what the triage call's spend stretches it by.
    #expect(abs(until.timeIntervalSince(back) - 60) < 1)
    #expect(try await h.journal.refreshPeriod()?.startedAt == atQuit.startedAt)
  }

  /// The gate's last hold is dropped when the mode changes and on Reset
  /// Understanding, since it was reached under a state that no longer holds,
  /// so the standing a readout shows never names a refresh that is not coming.
  @Test func pausingOrResettingDropsTheLastRefreshHold() async throws {
    let h = try await Harness(understanding: Self.existing(age: 60), activeUse: 60)
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    let held = await h.currentStatus()
    guard case .notDue(let until) = held.lastRefreshHold?.hold ?? .callInFlight else {
      Issue.record("expected the refresh to be held as not due")
      return
    }
    #expect(
      held.refreshStanding(mode: .watching) == .counting(next: until, hold: held.lastRefreshHold)
    )

    h.send(.modeChanged(.paused))
    await h.waitUntil { $0.nextRefreshAt == nil }
    let paused = await h.currentStatus()
    #expect(paused.lastRefreshHold == nil)
    #expect(paused.refreshStanding(mode: .paused) == .notCounting(.paused))

    h.send(.modeChanged(.watching))
    await h.waitUntil { $0.nextRefreshAt != nil }
    guard case .counting(_, nil) = await h.currentStatus().refreshStanding(mode: .watching)
    else {
      Issue.record("expected the count to resume with no hold until the next observation gates")
      return
    }
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "other.swift"),
      expectCalls: 1
    )
    #expect(await h.currentStatus().lastRefreshHold != nil)

    await h.resetUnderstanding()
    let reset = await h.currentStatus()
    #expect(reset.lastRefreshHold == nil)
    #expect(reset.understanding == nil)
    #expect(reset.refreshStanding(mode: .watching) == .notStarted)
  }

  /// Runs one mentor call against an existing understanding and returns the
  /// suggestion it produced, for the per-kind cases below.
  private func suggest(category: String, judgedGoal: String?) async throws -> Suggestion? {
    let h = try await Harness(understanding: Self.existing(age: 60))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json: Self.suggestion(category: category, judgedGoal: judgedGoal),
      model: "claude-opus-5"
    )
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )
    let events = await h.drain { if case .suggestion = $0 { return true } else { return false } }
    guard case .suggestion(let suggestion)? = events.last else { return nil }
    // Everything shown is journaled with it.
    #expect(try await h.journal.suggestion(id: suggestion.id)?.judgedGoal == suggestion.judgedGoal)
    return suggestion
  }

  @Test(arguments: [
    ("wont_achieve_goal", SuggestionCategory.wontAchieveGoal),
    ("less_efficient", .lessEfficient),
    ("unwanted_side_effect", .unwantedSideEffect),
  ])
  func eachGoalKindArrivesWithTheGoalItWasJudgedAgainst(
    raw: String,
    category: SuggestionCategory
  ) async throws {
    let suggestion = try #require(
      try await suggest(category: raw, judgedGoal: "ship the mentor loop")
    )
    #expect(suggestion.category == category)
    #expect(suggestion.category.judgesAgainstGoal)
    #expect(suggestion.judgedGoal == "ship the mentor loop")
  }

  @Test func aGoalKindWithNoNamedGoalFallsBackToTheStrongestOne() async throws {
    let suggestion = try #require(try await suggest(category: "less_efficient", judgedGoal: nil))
    #expect(suggestion.judgedGoal == "ship the mentor loop")
  }

  /// The fallback is the goal the model was shown, not the one it put first
  /// in the record it wrote back in the same reply.
  @Test func theFallbackGoalIsTheOneTheModelWasShownNotTheOneItRewrote() async throws {
    let rewritten = """
      {"goals": [{"goal": "rewrite the sensing pipeline", "evidence": "new", "confidence": 0.9}, \
      {"goal": "ship the mentor loop", "evidence": "old", "confidence": 0.6}], \
      "timeline": [], "mentor_history": [], "open_concerns": []}
      """
    let h = try await Harness(understanding: Self.existing(age: 60))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json: Self.suggestion(category: "less_efficient", judgedGoal: nil, understanding: rewritten),
      model: "claude-opus-5"
    )
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )
    let events = await h.drain { if case .suggestion = $0 { return true } else { return false } }
    guard case .suggestion(let suggestion)? = events.last else {
      Issue.record("expected a suggestion")
      return
    }
    #expect(suggestion.judgedGoal == "ship the mentor loop")
    #expect(
      await h.currentUnderstanding()?.content.primaryGoal?.goal
        == "rewrite the sensing pipeline"
    )
  }

  @Test func anOrdinaryCategoryRecordsNoJudgedGoalEvenWhenTheModelNamesOne() async throws {
    let suggestion = try #require(
      try await suggest(category: "shortcut", judgedGoal: "ship the mentor loop")
    )
    #expect(suggestion.category == .shortcut)
    #expect(suggestion.judgedGoal == nil)
  }

  @Test func neverForThisSuppressesTheOneGoalKindItWasSetFor() async throws {
    var settings = MentorSettings()
    settings.neverRules = [
      NeverRule(
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        category: .wontAchieveGoal,
        createdAt: Harness.start
      )
    ]
    let h = try await Harness(settings: settings, understanding: Self.existing(age: 60))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json: Self.suggestion(category: "wont_achieve_goal", judgedGoal: "g"),
      model: "claude-opus-5"
    )
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )
    #expect(await h.currentStatus().lastMentor?.outcome == .suppressed)
    // And the model was told not to raise it in the first place.
    guard case .text(let mentorText)? = await h.client.sent.last?.request.messages[0].content.last
    else {
      Issue.record("expected the mentor message text")
      return
    }
    #expect(mentorText.contains("wont_achieve_goal"))
  }

  @Test func neverForOneGoalKindLeavesItsSiblingsAlone() async throws {
    var settings = MentorSettings()
    settings.neverRules = [
      NeverRule(
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        category: .wontAchieveGoal,
        createdAt: Harness.start
      )
    ]
    let h = try await Harness(settings: settings, understanding: Self.existing(age: 60))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json: Self.suggestion(category: "less_efficient", judgedGoal: "g"),
      model: "claude-opus-5"
    )
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )
    #expect(await h.currentStatus().lastMentor?.outcome == .suggested)
  }

  /// A goal kind needs a goal to be judged against, so one raised on a
  /// request that carried no understanding, or one with no goal in it, is
  /// dropped like a suppressed category and journaled with why.
  @Test(arguments: [false, true])
  func aGoalKindRaisedWithNoGoalToJudgeAgainstIsDroppedAndJournaled(
    recordWithoutGoals: Bool
  ) async throws {
    let goalless = UnderstandingRecord.first(
      content: Understanding(timeline: ["opened the editor"]),
      at: Harness.start.addingTimeInterval(-60),
      model: "claude-opus-5",
      source: .periodic,
      cost: 0,
      promptVersion: MentorPrompts.version
    )
    let h = try await Harness(understanding: recordWithoutGoals ? goalless : nil)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json: Self.suggestion(category: "wont_achieve_goal", judgedGoal: "get the release out"),
      model: "claude-opus-5"
    )
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )

    #expect(await h.currentStatus().lastMentor?.outcome == .suppressed)
    let call = try #require(
      try await h.journal.recentModelCalls(limit: 5).first { $0.tier == .mentor }
    )
    #expect(call.outcome == .suppressed)
    #expect(call.detail == "Use --filter (no goal to judge against)")
    #expect(try await h.journal.recentSuggestions(limit: 5).isEmpty)
    #expect(!(try await h.journal.recentEvents(limit: 10)).contains { $0.kind == .suggested })
  }

  /// The menu's goal line is hidden while nothing can work a goal out: with
  /// Athina off or without a key.
  ///
  /// A reached spend cap only delays it.
  @Test func onlyAMentorThatIsOnAndHasAKeyFormsAnUnderstanding() async throws {
    #expect(await (try Harness()).currentStatus().availability.formsUnderstanding)
    #expect(await !(try Harness(key: nil)).currentStatus().availability.formsUnderstanding)
    var off = MentorSettings()
    off.enabled = false
    #expect(
      await !(try Harness(settings: off)).currentStatus().availability.formsUnderstanding
    )
    #expect(MentorStatus.Availability.capReached(until: Harness.start).formsUnderstanding)
  }

  /// Reset pressed while a mentor call is in flight: the reply's rewritten
  /// record describes what was just forgotten, so it is not stored.
  @Test func aResetDuringAMentorCallIsNotUndoneByItsReply() async throws {
    let h = try await Harness(understanding: Self.existing(age: 60))
    await h.client.setDelay(.milliseconds(400))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    h.send(.observation(Fixtures.observation(at: h.clock.date)))
    await h.clock.waitForSleepers()
    h.clock.advance(by: .milliseconds(400))
    await h.clock.waitForSleepers()
    #expect(await h.currentStatus().inFlight == .mentor)

    await h.resetUnderstanding()
    h.clock.advance(by: .milliseconds(400))
    await h.waitUntil { $0.lastMentor != nil && $0.inFlight == nil }
    #expect(await h.currentStatus().lastMentor?.outcome == .nothingToSay)
    #expect(await h.currentUnderstanding() == nil)
    #expect(try await h.journal.latestUnderstanding() == nil)
  }

  @Test func resetForgetsTheUnderstandingAndJournalsIt() async throws {
    let h = try await Harness()
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )
    #expect(await h.currentUnderstanding() != nil)

    await h.resetUnderstanding()
    #expect(await h.currentUnderstanding() == nil)
    #expect(await h.currentStatus().understanding == nil)
    #expect(try await h.journal.latestUnderstanding() == nil)
    let events = try await h.journal.recentEvents(limit: 10)
    #expect(events.contains { $0.kind == .understanding && ($0.detail ?? "").contains("reset") })
  }

  /// Delete Everything forgets the understanding only once the journal is
  /// cleared, so a deletion that fails leaves it beside everything still kept.
  @Test func theUnderstandingIsForgottenOnceTheJournalIsCleared() async throws {
    let h = try await Harness(understanding: Self.existing(age: 60))
    #expect(await h.currentUnderstanding() != nil)

    await h.journalWillClear()
    #expect(await h.currentUnderstanding() != nil)

    try await h.journal.clear(at: h.clock.date)
    await h.journalCleared()
    #expect(await h.currentUnderstanding() == nil)
    #expect(await h.currentStatus().understanding == nil)
    #expect(try await h.journal.refreshPeriod() == nil)
    #expect(try await h.journal.recentEvents(limit: 5).map(\.kind) == [.journalCleared])
  }

  /// Clearing the journal leaves no status record of a deleted row.
  ///
  /// Delete Everything deletes every observation and model call, so the status no
  /// longer describes any of them: not the triage gate's observation, the last
  /// call of each tier, or the mentor gate's hold on a deleted verdict. What
  /// holds now stays.
  @Test func clearingTheJournalForgetsEveryRecordOfWhatItDeleted() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    // A quiet triage and a periodic refresh, then a mentor call, then a
    // triage that holds the mentor gate, so every record is set at once.
    await h.client.enqueueTriage(worthALook: false)
    await h.client.enqueue(json: Self.refresh, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date, text: "one")),
      expectCalls: 2
    )
    h.clock.advance(by: .seconds(30))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.silence, model: "claude-opus-5")
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date, text: "two")),
      expectCalls: 4
    )
    h.clock.advance(by: .seconds(30))
    await h.client.enqueueTriage(worthALook: false)
    let last = try await h.journal.record(Fixtures.observation(at: h.clock.date, text: "three"))
    await h.observe(last, expectCalls: 5)
    let before = await h.currentStatus()
    #expect(before.lastGate?.observationID == last.id)
    #expect(before.lastTriage?.outcome == .quiet)
    #expect(before.lastMentorHold?.hold == .triageSaidNo(reason: Self.passReason))
    #expect(before.lastMentor?.outcome == .nothingToSay)
    #expect(before.lastRefresh?.outcome == .refreshed)
    #expect(before.lastContext != nil)

    await h.journalCleared()
    let after = await h.currentStatus()
    #expect(after.lastGate == nil)
    #expect(after.lastTriage == nil)
    #expect(after.lastMentorHold == nil)
    #expect(after.lastMentor == nil)
    #expect(after.lastRefresh == nil)
    #expect(after.mode == before.mode)
    #expect(after.availability == before.availability)
    #expect(after.lastContext == before.lastContext)
    #expect(after.spendThisHour == before.spendThisHour)
    #expect(after.callsThisHour == before.callsThisHour)
    #expect(after.nextTriageAt == before.nextTriageAt)
    #expect(after.nextMentorAt == before.nextMentorAt)
  }

  /// After a reset the next stretch gets a whole interval for a mentor call
  /// to write the record for free, rather than buying a refresh at once.
  @Test func resetStartsAFreshRefreshPeriodInsteadOfSpendingImmediately() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 400),
      activeUse: 400
    )
    await h.resetUnderstanding()
    #expect(try await h.journal.refreshPeriod() == nil)
    #expect(await h.currentUnderstanding() == nil)

    // The record was long overdue, but the reset cleared the period with it,
    // so the next observation triages and nothing refreshes.
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 1)
    #expect(await h.callCount() == 1)
    #expect(
      !(try await h.journal.recentModelCalls(limit: 10)).contains { $0.tier == .understanding }
    )
    guard case .notDue = await h.currentStatus().lastRefreshHold?.hold ?? .callInFlight else {
      Issue.record("expected a fresh period after the reset, not an immediate refresh")
      return
    }
  }

  /// The record expires on an observation, not at launch, and the stretch
  /// after it still gets a whole interval before any refresh of its own.
  @Test func anExpiryOnAnObservationStartsAFreshRefreshPeriodInsteadOfSpendingImmediately()
    async throws
  {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
    // Current at launch: well inside the default idle gap.
    let h = try await Harness(
      settings: settings,
      understanding: Self.existing(age: 1200),
      activeUse: 1200
    )
    #expect(await h.currentUnderstanding() != nil)
    // Shrinking the gap below the record's age makes the next observation expire it.
    settings.understandingIdleGap = 600
    await h.updateSettings(settings)

    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 1)
    #expect(await h.currentUnderstanding() == nil)
    let events = try await h.journal.recentEvents(limit: 10)
    #expect(events.contains { $0.kind == .understanding && ($0.detail ?? "").contains("expired") })
    // Long overdue by the old record's clock, but that record is gone and
    // this observation started a new period, so nothing refreshes.
    #expect(await h.callCount() == 1)
    #expect(
      !(try await h.journal.recentModelCalls(limit: 10)).contains { $0.tier == .understanding }
    )
    guard case .notDue = await h.currentStatus().lastRefreshHold?.hold ?? .callInFlight else {
      Issue.record("expected a fresh period after the expiry, not an immediate refresh")
      return
    }
  }

  /// A record that expired from the idle gap while running stays expired
  /// after a relaunch, even though the activity that expired it is now the
  /// journal's newest observation and would otherwise make it look current.
  @Test func anIdleExpiryWhileRunningIsNotUndoneByARelaunch() async throws {
    var settings = MentorSettings()
    let h = try await Harness(settings: settings, understanding: Self.existing(age: 1200))
    settings.understandingIdleGap = 600
    await h.updateSettings(settings)
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 1
    )
    #expect(await h.currentUnderstanding() == nil)

    await h.stop()
    let relaunched = await h.relaunched(settings: settings)
    #expect(await relaunched.currentUnderstanding() == nil)
    #expect(await relaunched.currentStatus().understanding == nil)
    let expiries = try await h.journal.recentEvents(limit: 20).filter {
      $0.kind == .understanding && ($0.detail ?? "").contains("expired")
    }
    #expect(expiries.count == 1)
  }

  /// The idle gap runs from the user's last activity, not from the record's
  /// last write, so steady work with no mentor call keeps the record alive.
  @Test func steadyActivityKeepsTheUnderstandingPastTheIdleGapSinceItsLastWrite() async throws {
    var settings = MentorSettings()
    settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.upperBound
    let h = try await Harness(settings: settings, understanding: Self.existing(age: 1200))
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    // The record is now older than the gap, but the user was active a moment ago.
    settings.understandingIdleGap = 600
    await h.updateSettings(settings)
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "other.swift"),
      expectCalls: 1
    )
    #expect(await h.currentUnderstanding()?.revision == 1)
    #expect(!(try await h.journal.recentEvents(limit: 10)).contains { $0.kind == .understanding })
  }

  /// At launch the journal's newest observation stands in for the activity
  /// this run has not seen, so a record older than the gap survives when
  /// the user was active recently and expires when they were not.
  @Test(arguments: [(60.0, true), (5000.0, false)])
  func atLaunchTheIdleGapRunsFromTheJournalsNewestObservation(
    observationAge: Double,
    kept: Bool
  ) async throws {
    var settings = MentorSettings()
    settings.understandingIdleGap = 600
    let h = try await Harness(settings: settings)
    try await h.journal.record(
      UnderstandingRecord.first(
        content: Understanding(goals: [
          Understanding.Goal(goal: "carried over", evidence: "e", confidence: 0.9)
        ]),
        at: h.clock.date.addingTimeInterval(-7200),
        model: "claude-opus-5",
        source: .periodic,
        cost: 0.01,
        promptVersion: MentorPrompts.version
      )
    )
    try await h.journal.record(
      Fixtures.observation(at: h.clock.date.addingTimeInterval(-observationAge))
    )
    let loop = await Harness(
      unstartedWith: settings,
      journal: h.journal,
      client: h.client,
      keyStore: h.keyStore,
      clock: h.clock,
      consented: true
    )
    await loop.start()
    loop.send(.modeChanged(.watching))
    #expect((await loop.currentUnderstanding() != nil) == kept)
    let events = try await h.journal.recentEvents(limit: 10)
    #expect(
      events.contains { $0.kind == .understanding && ($0.detail ?? "").contains("expired") }
        == !kept
    )
    await loop.stop()
  }

  @Test func anExpiredUnderstandingIsDroppedAndJournaledAtLaunch() async throws {
    var settings = MentorSettings()
    settings.understandingIdleGap = 600
    let h = try await Harness(settings: settings)
    // Store a record last written well beyond the idle gap.
    try await h.journal.record(
      UnderstandingRecord.first(
        content: Understanding(goals: [
          Understanding.Goal(goal: "stale goal", evidence: "e", confidence: 0.9)
        ]),
        at: h.clock.date.addingTimeInterval(-7200),
        model: "claude-opus-5",
        source: .periodic,
        cost: 0.01,
        promptVersion: MentorPrompts.version
      )
    )
    // A fresh loop over the same journal seeds from it and expires it.
    let loop = await Harness(
      unstartedWith: settings,
      journal: h.journal,
      client: h.client,
      keyStore: h.keyStore,
      clock: h.clock,
      consented: true
    )
    await loop.start()
    loop.send(.modeChanged(.watching))
    #expect(await loop.currentUnderstanding() == nil)
    let events = try await h.journal.recentEvents(limit: 10)
    #expect(events.contains { $0.kind == .understanding && ($0.detail ?? "").contains("expired") })
    await loop.stop()
  }

  @Test func anUnexpiredUnderstandingSurvivesARelaunch() async throws {
    let h = try await Harness()
    let content = Understanding(goals: [
      Understanding.Goal(goal: "carried over", evidence: "e", confidence: 0.9)
    ])
    try await h.journal.record(
      UnderstandingRecord.first(
        content: content,
        at: h.clock.date.addingTimeInterval(-60),
        model: "claude-opus-5",
        source: .periodic,
        cost: 0.01,
        promptVersion: MentorPrompts.version
      )
    )
    let loop = await Harness(
      unstartedWith: MentorSettings(),
      journal: h.journal,
      client: h.client,
      keyStore: h.keyStore,
      clock: h.clock,
      consented: true
    )
    await loop.start()
    loop.send(.modeChanged(.watching))
    let record = try #require(await loop.currentUnderstanding())
    #expect(record.content.primaryGoal?.goal == "carried over")
    #expect(record.cumulativeCost == 0.01)
    await loop.stop()
  }

  // MARK: Time on the clock

  /// The refresh interval has to be spent in use: a pause and a stretch with
  /// the lid closed count for nothing in between, and the refresh comes due
  /// the moment the last of the fifteen minutes is used.
  @Test func aRefreshComesDueAfterAnIntervalOfActiveUseAcrossAPauseAndASleep() async throws {
    let interval = MentorSettings().understandingRefreshInterval
    let h = try await Harness(understanding: Self.existing(age: 0), activeUse: 0)
    // A triage call that costs nothing, so no spend stretches the interval.
    await h.client.enqueueTriage(worthALook: false, usage: Usage())

    // Five minutes of work.
    h.clock.advance(by: .seconds(300))
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    let worked = try #require(try await h.journal.refreshPeriod())
    #expect(abs(worked.activeUse - 300) < 0.01)

    // Half an hour paused counts nothing.
    h.send(.modeChanged(.paused))
    await h.waitUntil { $0.nextRefreshAt == nil }
    h.clock.advance(by: .seconds(1800))
    h.send(.modeChanged(.watching))
    await h.waitUntil { $0.nextRefreshAt != nil }
    let resumed = try #require(try await h.journal.refreshPeriod())
    #expect(resumed.activeUse == worked.activeUse)
    let dueAfterPause = try #require(await h.currentStatus().nextRefreshAt)
    #expect(
      abs(dueAfterPause.timeIntervalSince(h.clock.date) - (interval - worked.activeUse)) < 0.01
    )

    // An hour with the lid closed, never paused, counts nothing either.
    h.clock.advance(by: .seconds(3600), awake: false)
    await h.observe(Fixtures.observation(id: 2, at: h.clock.date), expectCalls: 1)
    let woke = try #require(try await h.journal.refreshPeriod())
    #expect(abs(woke.activeUse - 300) < 0.01)

    // Nine minutes and fifty-nine seconds more of work: not yet.
    h.clock.advance(by: .seconds(599))
    await h.observe(Fixtures.observation(id: 3, at: h.clock.date), expectCalls: 1)
    guard
      case .notDue(let until) = await h.currentStatus().lastRefreshHold?.hold ?? .callInFlight
    else {
      Issue.record("expected the refresh to be held as not due")
      return
    }
    #expect(until.timeIntervalSince(h.clock.date) < 1)

    // The last second of use makes it due.
    h.clock.advance(by: .seconds(1))
    await h.client.enqueue(json: Self.refresh, model: "claude-opus-5")
    await h.observe(Fixtures.observation(id: 4, at: h.clock.date), expectCalls: 2)
    #expect(await h.client.sent.last?.call.kind == ModelTier.understanding.rawValue)
    #expect(await h.currentStatus().lastRefresh?.outcome == .refreshed)
    let record = try #require(await h.currentUnderstanding())
    #expect(record.revision == 2)
    #expect(record.source == .periodic)
  }

  /// Not now keeps that category quiet in that app until the snooze runs
  /// out, and the same suggestion is shown once it has.
  @Test func aNotNowSnoozeReleasesWhenItRunsOut() async throws {
    var settings = MentorSettings()
    // Not now pressed just now on a shortcut in Xcode, as the app records it.
    let until = Harness.start.addingTimeInterval(settings.notNowSnooze)
    settings.snoozes = [
      Snooze(bundleID: "com.apple.dt.Xcode", appName: "Xcode", category: .shortcut, until: until)
    ]
    let h = try await Harness(settings: settings)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.suggestion(category: "shortcut"), model: "claude-opus-5")
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 2)
    #expect(
      await h.currentStatus().lastMentor?.detail
        == "Use --filter (snoozed until \(until.formatted(date: .omitted, time: .shortened)))"
    )

    // Three minutes before it runs out it still holds.
    h.clock.advance(toDate: until.addingTimeInterval(-180))
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.suggestion(category: "shortcut"), model: "claude-opus-5")
    await h.observe(
      Fixtures.observation(id: 2, at: h.clock.date, window: "b.swift", text: "b"),
      expectCalls: 4
    )
    #expect(await h.currentStatus().lastMentor?.outcome == .suppressed)

    // Once it has run out the suggestion is shown.
    h.clock.advance(toDate: until)
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(json: Self.suggestion(category: "shortcut"), model: "claude-opus-5")
    await h.observe(
      Fixtures.observation(id: 3, at: h.clock.date, window: "c.swift", text: "c"),
      expectCalls: 6
    )
    #expect(await h.currentStatus().lastMentor?.outcome == .suggested)
    #expect(try await h.journal.recentSuggestions(limit: 5).map(\.title) == ["Use --filter"])
  }

  /// A record written late in the evening expires at the first activity
  /// after midnight, however recently the user was active.
  @Test func theUnderstandingExpiresAtTheFirstActivityOfANewDay() async throws {
    let midnight = Self.calendar.startOfDay(for: Harness.start).addingTimeInterval(86400)
    let evening = midnight.addingTimeInterval(-600)
    let written = UnderstandingRecord.first(
      content: Understanding(goals: [
        Understanding.Goal(goal: "ship the release", evidence: "e", confidence: 0.9)
      ]),
      at: evening,
      model: "claude-opus-5",
      source: .mentorCall,
      cost: 0,
      promptVersion: MentorPrompts.version
    )
    let h = try await Harness(understanding: written, activeUse: 0, start: evening)
    await h.client.enqueueTriage(worthALook: false)

    h.clock.advance(toDate: midnight.addingTimeInterval(-60))
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)
    #expect(await h.currentUnderstanding()?.revision == 1)

    h.clock.advance(toDate: midnight.addingTimeInterval(60))
    await h.observe(Fixtures.observation(id: 2, at: h.clock.date), expectCalls: 1)
    #expect(await h.currentUnderstanding() == nil)
    #expect(await h.currentStatus().understanding == nil)
    let expiries = try await h.journal.recentEvents(limit: 10).filter { $0.kind == .understanding }
    #expect(expiries.map(\.detail) == ["expired after revision 1: a new day started"])
    #expect(try await h.journal.latestUnderstanding() == nil)
  }

  /// Away for longer than the idle gap, the record expires at the first
  /// activity back; away for just under it, it survives.
  @Test func theUnderstandingExpiresAfterTheIdleGapWithNoActivity() async throws {
    let gap = MentorSettings().understandingIdleGap
    let h = try await Harness(understanding: Self.existing(age: 0), activeUse: 0)
    await h.client.enqueueTriage(worthALook: false)
    await h.observe(Fixtures.observation(id: 1, at: h.clock.date), expectCalls: 1)

    h.send(.modeChanged(.idle))
    await h.waitUntil { $0.nextRefreshAt == nil }
    h.clock.advance(by: .seconds(gap - 1))
    h.send(.modeChanged(.watching))
    await h.observe(Fixtures.observation(id: 2, at: h.clock.date), expectCalls: 1)
    #expect(await h.currentUnderstanding()?.revision == 1)

    h.send(.modeChanged(.idle))
    await h.waitUntil { $0.nextRefreshAt == nil }
    h.clock.advance(by: .seconds(gap + 1))
    h.send(.modeChanged(.watching))
    await h.observe(Fixtures.observation(id: 3, at: h.clock.date), expectCalls: 1)
    #expect(await h.currentUnderstanding() == nil)
    let expiry = try await h.journal.recentEvents(limit: 10).first { $0.kind == .understanding }
    #expect(expiry?.detail == "expired after revision 1: no activity for 4h")
  }

  @Test func anOversizedUnderstandingIsTrimmedToTheBudgetBeforeItIsStored() async throws {
    var settings = MentorSettings()
    settings.understandingTokenBudget = 200
    let h = try await Harness(settings: settings)
    let long = (0..<60).map {
      "\"a fairly long sentence about step \($0) of the work in progress\""
    }.joined(separator: ", ")
    let big = """
      {"goals": [{"goal": "the one goal", "evidence": "e", "confidence": 0.9}], \
      "timeline": [\(long)], "mentor_history": [], "open_concerns": []}
      """
    await h.client.enqueueTriage(worthALook: true)
    await h.client.enqueue(
      json: #"{"reason": "r", "suggestion": null, "updated_understanding": \#(big)}"#,
      model: "claude-opus-5"
    )
    await h.observe(
      try await h.journal.record(Fixtures.observation(at: h.clock.date)),
      expectCalls: 2
    )

    let record = try #require(await h.currentUnderstanding())
    #expect(record.content.estimatedTokens <= 200)
    #expect(record.content.primaryGoal?.goal == "the one goal")
    #expect(record.content.timeline.count < 60)
  }

}

@Suite struct JournalMentorTests {
  @Test func suggestionsAndCallsRoundTripAndClear() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let stored = try await journal.record(
      Suggestion(
        timestamp: now,
        bundleID: "com.a",
        appName: "A",
        windowTitle: "W",
        category: .risk,
        title: "T",
        body: "B",
        explanation: "E",
        confidence: 0.75,
        observationID: 12,
        model: "claude-opus-5",
        promptVersion: 3
      )
    )
    let fetched = try #require(try await journal.suggestion(id: stored.id))
    #expect(fetched == stored)
    #expect(fetched.feedback == nil)
    let updated = try await journal.updateFeedback(
      suggestionID: stored.id,
      feedback: .tellMeMore,
      at: now + 5
    )
    #expect(updated?.feedback == .tellMeMore)
    #expect(updated?.feedbackAt == now + 5)
    #expect(try await journal.updateFeedback(suggestionID: 404, feedback: .notNow, at: now) == nil)

    let call = try await journal.record(
      ModelCallRecord(
        timestamp: now,
        tier: .mentor,
        model: "claude-opus-5",
        promptVersion: 3,
        promptCharacters: 1234,
        imageBytes: 55,
        usage: Usage(
          inputTokens: 1,
          outputTokens: 2,
          cacheCreationInputTokens: 3,
          cacheReadInputTokens: 4
        ),
        cost: 0.0123,
        latency: 4.5,
        outcome: .nothingToSay,
        detail: "quiet"
      )
    )
    #expect(try await journal.recentModelCalls(limit: 5) == [call])
    #expect(try await journal.modelCalls(since: now + 1).isEmpty)
    #expect(try await journal.modelCalls(since: now) == [call])

    try await journal.clear(at: now + 1000)
    #expect(try await journal.recentSuggestions(limit: 5).isEmpty)
    #expect(try await journal.recentModelCalls(limit: 5).isEmpty)
  }

  @Test func understandingRevisionsRoundTripAndAreClearedWithTheJournal() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let content = Understanding(
      goals: [Understanding.Goal(goal: "ship it", evidence: "hours in one file", confidence: 0.8)],
      timeline: ["opened the editor"],
      mentorHistory: ["said use --filter"],
      openConcerns: ["no tests"]
    )
    let first = try await journal.record(
      UnderstandingRecord.first(
        content: content,
        at: now,
        model: "claude-opus-5",
        source: .periodic,
        cost: 0.03,
        promptVersion: 4
      )
    )
    #expect(first.id > 0)
    #expect(try await journal.latestUnderstanding() == first)

    // A second revision becomes the current one, with the cursor its call
    // read through; the first stays as trail.
    let second = try await journal.record(
      first.next(
        content: content,
        at: now + 900,
        model: "claude-opus-5",
        source: .mentorCall,
        cost: 0,
        promptVersion: 4,
        coveredThroughObservationID: 57
      )
    )
    #expect(try await journal.latestUnderstanding() == second)
    #expect(try await journal.latestUnderstanding()?.revision == 2)
    // Retention that reaches only the first revision still finds it there.
    let trimmed = try await journal.applyRetention(
      RetentionPolicy(thumbnailMaxAge: 600, textMaxAge: 600, sizeCapBytes: 1 << 30),
      now: now + 901
    )
    #expect(trimmed.understandingDeleted == 1)
    #expect(try await journal.latestUnderstanding() == second)

    try await journal.clear(at: now + 1000)
    #expect(try await journal.latestUnderstanding() == nil)
  }

  @Test func resetForgetsEveryRevisionWithoutTouchingTheRestOfTheJournal() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    try await journal.record(
      UnderstandingRecord.first(
        content: Understanding(goals: [Understanding.Goal(goal: "g", evidence: "e", confidence: 1)]
        ),
        at: now,
        model: "m",
        source: .periodic,
        cost: 0,
        promptVersion: 4
      )
    )
    try await journal.record(
      Suggestion(
        timestamp: now,
        bundleID: nil,
        appName: "A",
        windowTitle: nil,
        category: .shortcut,
        title: "kept",
        body: "",
        explanation: "",
        confidence: 1,
        observationID: nil,
        model: "m",
        promptVersion: 4
      )
    )
    try await journal.clearUnderstanding()
    #expect(try await journal.latestUnderstanding() == nil)
    #expect(try await journal.recentSuggestions(limit: 5).count == 1)
  }

  /// An expiry journaled after a revision keeps that revision from being
  /// current, and a revision written after the expiry is current again.
  @Test func aRevisionIsNotCurrentOnceAnExpiryFollowsIt() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let content = Understanding(goals: [Understanding.Goal(goal: "g", evidence: "e", confidence: 1)]
    )
    let earlier = try await journal.record(
      UnderstandingRecord.first(
        content: content,
        at: now - 900,
        model: "m",
        source: .periodic,
        cost: 0,
        promptVersion: 4
      )
    )
    let expired = try await journal.record(
      earlier.next(
        content: content,
        at: now,
        model: "m",
        source: .mentorCall,
        cost: 0,
        promptVersion: 4
      )
    )
    // Unrelated events do not end it.
    try await journal.record(JournalEvent(timestamp: now + 5, kind: .appSwitch))
    #expect(try await journal.latestUnderstanding() == expired)
    try await journal.record(
      JournalEvent(
        timestamp: now + 10,
        kind: .understanding,
        detail: "expired after revision 1: no activity for 10m"
      )
    )
    // Neither it nor the revision before it comes back.
    #expect(try await journal.latestUnderstanding() == nil)

    let fresh = try await journal.record(
      UnderstandingRecord.first(
        content: content,
        at: now + 20,
        model: "m",
        source: .mentorCall,
        cost: 0,
        promptVersion: 4
      )
    )
    #expect(try await journal.latestUnderstanding() == fresh)
  }

  @Test func understandingExpiresWithTextRetention() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let content = Understanding(goals: [Understanding.Goal(goal: "g", evidence: "e", confidence: 1)]
    )
    try await journal.record(
      UnderstandingRecord.first(
        content: content,
        at: now - 10 * 86400,
        model: "m",
        source: .periodic,
        cost: 0,
        promptVersion: 4
      )
    )
    let recent = try await journal.record(
      UnderstandingRecord.first(
        content: content,
        at: now - 60,
        model: "m",
        source: .periodic,
        cost: 0,
        promptVersion: 4
      )
    )
    let result = try await journal.applyRetention(
      RetentionPolicy(thumbnailMaxAge: 3600, textMaxAge: 7 * 86400, sizeCapBytes: 1 << 30),
      now: now
    )
    #expect(result.understandingDeleted == 1)
    #expect(result.deletedAnything)
    #expect(try await journal.latestUnderstanding() == recent)
  }

  /// A journal written by the previous build has a `suggestions` table with
  /// no `judged_goal` column, and `CREATE TABLE IF NOT EXISTS` leaves it
  /// alone, so opening it must add the column rather than fail every read.
  @Test(.temporaryDirectory)
  func opensAJournalWrittenBeforeTheJudgedGoalColumnExisted() async throws {
    let url = TemporaryDirectory.url.appendingPathComponent("journal.sqlite")

    // The phase-two schema, without judged_goal and without understanding.
    try runSQL(
      at: url,
      """
      CREATE TABLE suggestions (
          id INTEGER PRIMARY KEY, timestamp REAL NOT NULL, bundle_id TEXT, app_name TEXT NOT NULL,
          window_title TEXT, category TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
          explanation TEXT NOT NULL, confidence REAL NOT NULL, observation_id INTEGER,
          model TEXT NOT NULL, prompt_version INTEGER NOT NULL, feedback TEXT, feedback_at REAL
      );
      INSERT INTO suggestions (timestamp, app_name, category, title, body, explanation,
          confidence, model, prompt_version)
      VALUES (1700000000, 'Xcode', 'shortcut', 'old one', 'b', 'e', 0.9, 'm', 3);
      """
    )

    let journal = try Journal(url: url)
    // The row from the old schema still reads, with no goal.
    let existing = try await journal.recentSuggestions(limit: 5)
    #expect(existing.count == 1)
    #expect(existing.first?.title == "old one")
    #expect(existing.first?.judgedGoal == nil)

    // And new rows can use the column that was just added.
    let stored = try await journal.record(
      Suggestion(
        timestamp: Date(timeIntervalSince1970: 1_700_000_000),
        bundleID: nil,
        appName: "Xcode",
        windowTitle: nil,
        category: .lessEfficient,
        title: "new one",
        body: "b",
        explanation: "e",
        confidence: 0.8,
        judgedGoal: "the goal",
        observationID: nil,
        model: "m",
        promptVersion: MentorPrompts.version
      )
    )
    #expect(try await journal.suggestion(id: stored.id)?.judgedGoal == "the goal")
    // The understanding table was created on the same open.
    #expect(try await journal.latestUnderstanding() == nil)

    // Opening it a second time must not try to add the column again.
    let reopened = try Journal(url: url)
    #expect(try await reopened.recentSuggestions(limit: 5).count == 2)
  }

  /// Earlier builds of the understanding wrote a `schema_version` column, NOT
  /// NULL with no default, that this build no longer fills in.
  ///
  /// Opening such a journal drops it, so its revisions still read and new ones
  /// store.
  @Test(.temporaryDirectory)
  func opensAJournalWhoseUnderstandingTableStillHasASchemaVersion() async throws {
    let url = TemporaryDirectory.url.appendingPathComponent("journal.sqlite")

    try runSQL(
      at: url,
      """
      CREATE TABLE understanding (
          id INTEGER PRIMARY KEY, updated_at REAL NOT NULL, started_at REAL NOT NULL,
          revision INTEGER NOT NULL, schema_version INTEGER NOT NULL,
          prompt_version INTEGER NOT NULL, model TEXT NOT NULL, source TEXT NOT NULL,
          cost REAL NOT NULL, cumulative_cost REAL NOT NULL,
          content_json TEXT NOT NULL, covered_through_observation_id INTEGER
      );
      CREATE INDEX understanding_updated_at ON understanding(updated_at);
      INSERT INTO understanding (updated_at, started_at, revision, schema_version,
          prompt_version, model, source, cost, cumulative_cost, content_json,
          covered_through_observation_id)
      VALUES (1700000000, 1700000000, 1, 1, 8, 'm', 'periodic', 0.02, 0.02,
          '{"goals": [], "timeline": ["old"]}', 7);
      """
    )

    let journal = try Journal(url: url)
    let existing = try #require(try await journal.latestUnderstanding())
    #expect(existing.content.timeline == ["old"])
    #expect(existing.coveredThroughObservationID == 7)

    let next = try await journal.record(
      existing.next(
        content: existing.content,
        at: existing.updatedAt + 60,
        model: "m",
        source: .mentorCall,
        cost: 0,
        promptVersion: MentorPrompts.version,
        coveredThroughObservationID: 42
      )
    )
    #expect(next.cumulativeCost == 0.02)
    // Opening it again finds the column already gone and the new revision current.
    #expect(try await Journal(url: url).latestUnderstanding() == next)
  }

  /// The size-cap sweep removes the oldest events, which can include the one
  /// that expired a revision.
  ///
  /// The revision goes with it, so an expired record is never current again
  /// after a relaunch.
  @Test func aSizeCapSweepNeverBringsAnExpiredRevisionBack() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let content = Understanding(goals: [Understanding.Goal(goal: "g", evidence: "e", confidence: 1)]
    )
    try await journal.record(
      UnderstandingRecord.first(
        content: content,
        at: now - 6 * 3600,
        model: "m",
        source: .mentorCall,
        cost: 0,
        promptVersion: 4
      )
    )
    try await journal.record(
      JournalEvent(
        timestamp: now - 90 * 60,
        kind: .understanding,
        detail: "expired after revision 1: no activity for 4h"
      )
    )
    for minute in 0..<30 {
      try await journal.record(
        Fixtures.observation(at: now - Double(89 - minute) * 60, text: "screen \(minute)")
      )
    }
    #expect(try await journal.latestUnderstanding() == nil)

    let swept = try await journal.applyRetention(
      RetentionPolicy(thumbnailMaxAge: 86400, textMaxAge: 86400, sizeCapBytes: 1),
      now: now
    )
    #expect(swept.eventsDeleted == 1)
    #expect(swept.understandingDeleted == 1)
    #expect(try await journal.latestUnderstanding() == nil)
  }

  @Test func theRefreshPeriodIsKeptReplacedAndCleared() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(try await journal.refreshPeriod() == nil)
    let counted = RefreshPeriod(startedAt: now - 600, activeUse: 300, countedAt: now - 60)
    try await journal.storeRefreshPeriod(counted)
    #expect(try await journal.refreshPeriod() == counted)
    // There is one period at a time: storing another replaces it.
    let restarted = counted.restarted(at: now)
    try await journal.storeRefreshPeriod(restarted)
    #expect(try await journal.refreshPeriod() == restarted)
    try await journal.storeRefreshPeriod(nil)
    #expect(try await journal.refreshPeriod() == nil)

    try await journal.storeRefreshPeriod(counted)
    try await journal.clear(at: now + 1000)
    #expect(try await journal.refreshPeriod() == nil)

    // Text retention takes one that began before its cutoff.
    try await journal.storeRefreshPeriod(counted)
    _ = try await journal.applyRetention(
      RetentionPolicy(thumbnailMaxAge: 60, textMaxAge: 300, sizeCapBytes: 1 << 30),
      now: now
    )
    #expect(try await journal.refreshPeriod() == nil)
  }

  @Test func aSuggestionsJudgedGoalSurvivesTheJournal() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let stored = try await journal.record(
      Suggestion(
        timestamp: now,
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        windowTitle: nil,
        category: .unwantedSideEffect,
        title: "t",
        body: "b",
        explanation: "e",
        confidence: 0.8,
        judgedGoal: "ship the release",
        observationID: nil,
        model: "m",
        promptVersion: 4
      )
    )
    #expect(try await journal.suggestion(id: stored.id)?.judgedGoal == "ship the release")
    #expect(try await journal.suggestion(id: stored.id)?.category == .unwantedSideEffect)
    // A suggestion from before the column existed reads back as nil.
    let plain = try await journal.record(
      Suggestion(
        timestamp: now,
        bundleID: nil,
        appName: "A",
        windowTitle: nil,
        category: .shortcut,
        title: "t",
        body: "b",
        explanation: "e",
        confidence: 1,
        observationID: nil,
        model: "m",
        promptVersion: 4
      )
    )
    #expect(try await journal.suggestion(id: plain.id)?.judgedGoal == nil)
  }

  @Test func retentionExpiresSuggestionsAndCallsWithText() async throws {
    let journal = try Journal.inMemory()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    try await journal.record(
      Suggestion(
        timestamp: now - 10 * 86400,
        bundleID: nil,
        appName: "A",
        windowTitle: nil,
        category: .other,
        title: "old",
        body: "",
        explanation: "",
        confidence: 1,
        observationID: nil,
        model: "m",
        promptVersion: 1
      )
    )
    try await journal.record(
      ModelCallRecord(
        timestamp: now - 60,
        tier: .triage,
        model: "m",
        promptVersion: 1,
        promptCharacters: 1,
        imageBytes: 0,
        usage: Usage(),
        cost: 0,
        latency: 0,
        outcome: .quiet,
        detail: nil
      )
    )
    let result = try await journal.applyRetention(
      RetentionPolicy(thumbnailMaxAge: 3600, textMaxAge: 7 * 86400, sizeCapBytes: 1 << 30),
      now: now
    )
    #expect(result.suggestionsDeleted == 1)
    #expect(result.modelCallsDeleted == 0)
    #expect(result.deletedAnything)
  }
}
