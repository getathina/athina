import Foundation
import Testing

@testable import AthinaCore

/// Each tier whose reply is made from the screen.
private enum Tier: CaseIterable {
  case triage
  case mentor
  case understanding
  case followUp
}

/// The sign triage's reply on the network picks, worth a look.
private let triageSign = MentorPrompts.triageSigns.first { $0.worthALook }!

/// What only the reply on the network says: Jev answers in probabilities,
/// so a triage reply says only its sign's phrase.
private func replyWords(_ tier: Tier) -> String {
  tier == .triage ? triageSign.phrase : "quarterly figures"
}

private let suggestion =
  #"""
  {"reason": "Saw it", "suggestion": {"title": "Use --filter", "body": "Run one suite.", \#
  "explanation": "swift test --filter Name", "category": "shortcut", "confidence": 0.9}}
  """#

/// Queues a reply to `tier` that says `replyWords(tier)` in everything it can.
private func enqueueReply(to tier: Tier, on client: ScriptedClaudeClient) async {
  guard tier != .triage else {
    await client.enqueueTriage(worthALook: true, sign: triageSign.key)
    return
  }
  await client.enqueue(json: reply(to: tier))
}

/// A Messages reply to each tier but triage that says `replyWords` in
/// everything it can.
private func reply(to tier: Tier) -> String {
  let replyWords = replyWords(tier)
  let understanding = """
    {"goals": [{"goal": "\(replyWords)", "evidence": "\(replyWords)", "confidence": 0.8}], \
    "timeline": ["\(replyWords)"], "mentor_history": ["\(replyWords)"], \
    "open_concerns": ["\(replyWords)"]}
    """
  return switch tier {
  case .triage:
    preconditionFailure("triage asks TypeSafe, whose reply is not text")
  case .mentor:
    #"""
    {"reason": "\#(replyWords)", "suggestion": {"title": "\#(replyWords)", \#
    "body": "\#(replyWords)", "explanation": "\#(replyWords)", "category": "shortcut", \#
    "confidence": 0.9}, "updated_understanding": \#(understanding)}
    """#
  case .understanding:
    #"{"reason": "\#(replyWords)", "understanding": \#(understanding)}"#
  case .followUp:
    #"{"answer": "\#(replyWords)"}"#
  }
}

private let callTime = Duration.seconds(1)

/// One call on the network, and what waits on it.
private struct CallOnNetwork {
  let h: MentorLoopTests.Harness
  let tier: Tier
  /// What the hour had cost before it.
  let spentBefore: Double
  private let asking: Task<FollowUp?, Never>?

  init(_ tier: Tier) async throws {
    var settings = MentorSettings()
    var record: UnderstandingRecord?
    if tier == .understanding {
      settings.understandingRefreshInterval = MentorSettings.refreshIntervalRange.lowerBound
      record = UnderstandingRecord.first(
        content: Understanding(
          goals: [
            Understanding.Goal(goal: "ship the app", evidence: "the same files", confidence: 0.8)
          ],
          timeline: ["opened the editor"]
        ),
        at: MentorLoopTests.Harness.start.addingTimeInterval(-400),
        model: "claude-opus-5",
        source: .periodic,
        cost: 0.02,
        promptVersion: MentorPrompts.version
      )
    }
    let h = try await MentorLoopTests.Harness(
      settings: settings,
      understanding: record,
      activeUse: record.map { _ in 400 }
    )
    self.h = h
    self.tier = tier
    await h.client.setDelay(callTime)
    if tier == .mentor { await h.client.enqueueTriage(worthALook: true) }
    if tier == .understanding { await h.client.enqueueTriage(worthALook: false) }
    await enqueueReply(to: tier, on: h.client)

    if tier == .followUp {
      let asked = try await h.journaledSuggestion()
      asking = Task { await h.askFollowUp(about: asked, question: "why this one") }
      await h.clock.waitForSleepers()
      await h.waitUntil { $0.inFlight == .followUp }
    } else {
      asking = nil
      h.send(.observation(try await h.journal.record(Fixtures.observation(at: h.clock.date))))
      await h.clock.waitForSleepers()
      if tier != .triage {
        h.clock.advance(by: callTime)
        let next: ModelTier = tier == .mentor ? .mentor : .understanding
        await h.waitUntil { $0.inFlight == next }
        await h.clock.waitForSleepers()
      }
    }
    spentBefore = await h.currentStatus().spendThisHour
  }

  /// Lets the call return and the loop finish with it.
  func finish() async -> FollowUp? {
    await h.client.setDelay(.zero)
    h.clock.advance(by: callTime)
    let answer = await asking?.value
    await h.settle()
    return answer
  }
}

extension MentorHarness where Client == ScriptedClaudeClient {
  /// Does Delete Everything as the app does it to the loop.
  fileprivate func deleteEverything() async throws {
    await journalWillClear()
    try await journal.clear(at: clock.date)
    await journalCleared()
  }

  /// Returns once the loop has finished with everything sent to it so far.
  fileprivate func settle() async {
    send(.modeChanged(.idle))
    await waitUntil { $0.mode == .idle }
    send(.modeChanged(.watching))
    await waitUntil { $0.mode == .watching }
  }

  fileprivate func journaledSuggestion(title: String = "Use --filter") async throws -> Suggestion {
    try await journal.record(
      Suggestion(
        timestamp: clock.date,
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        windowTitle: "main.swift",
        category: .shortcut,
        title: title,
        body: "Run one suite.",
        explanation: "swift test --filter Name",
        confidence: 0.9,
        observationID: nil,
        model: "claude-opus-5",
        promptVersion: MentorPrompts.version
      )
    )
  }

  /// Returns with a mentor call on the network that will suggest something.
  fileprivate func startSuggesting() async {
    await client.setDelay(callTime)
    await client.enqueueTriage(worthALook: true)
    await client.enqueue(json: suggestion)
    send(.observation(Fixtures.observation(at: clock.date)))
    await clock.waitForSleepers()
    clock.advance(by: callTime)
    await waitUntil { $0.inFlight == .mentor }
    await clock.waitForSleepers()
  }

  /// Everything the loop published, once it has stopped.
  fileprivate func published() async -> [MentorEvent] {
    await drain { _ in false }
  }
}

extension MentorLoop {
  /// Begins recording an answer, and returns with it at its first await.
  fileprivate func beginDismissing(_ id: Int64) -> Task<Suggestion?, Never> {
    Task.immediate { await self.recordFeedback(suggestionID: id, feedback: .dismissed) }
  }
}

extension Journal {
  /// Every value in every table, joined.
  fileprivate func allText() throws -> String {
    try [
      "observations", "events", "suggestions", "follow_ups", "model_calls", "understanding",
      "refresh_period",
    ].flatMap { try readOnlyRows("SELECT * FROM \($0)") }
      .map { $0.joined(separator: "\t") }
      .joined(separator: "\n")
  }
}

private func showsASuggestion(_ event: MentorEvent) -> Bool {
  if case .suggestion = event { return true }
  return false
}

extension StopGuaranteeTests {
  /// Model calls and what comes of them at Pause, a withdrawal and Delete
  /// Everything.
  struct Requests {
    @Test(arguments: Tier.allCases)
    fileprivate func aCallUnderWayAtDeleteLeavesOnlyWhatItCost(tier: Tier) async throws {
      let call = try await CallOnNetwork(tier)
      let h = call.h
      try await h.deleteEverything()
      let cleared = await h.currentStatus()
      let answer = await call.finish()

      #expect(answer == nil)
      #expect(try await !h.journal.allText().contains(replyWords(tier)))
      #expect(try await h.journal.recentSuggestions(limit: 5).isEmpty)
      #expect(try await h.journal.recentFollowUps(limit: 5).isEmpty)
      #expect(try await h.journal.recentEvents(limit: 5).map(\.kind) == [.journalCleared])
      #expect(try await h.journal.latestUnderstanding() == nil)
      #expect(await h.currentUnderstanding() == nil)

      let rows = try await h.journal.recentModelCalls(limit: 5)
      #expect(rows.count == 1)
      let row = try #require(rows.first)
      #expect(row.cost > 0)
      #expect(row.usage.outputTokens > 0)
      #expect(row.outcome == .error)
      #expect(row.detail == "the journal was cleared during the call")
      #expect(row.promptCharacters == 0)
      #expect(row.imageBytes == 0)

      let status = await h.currentStatus()
      #expect(abs(status.spendThisHour - call.spentBefore - row.cost) < 1e-9)
      #expect(status.lastTriage == nil)
      #expect(status.lastMentor == nil)
      #expect(status.lastRefresh == nil)
      #expect(status.lastMentorHold == nil)
      #expect(status.lastContext == cleared.lastContext)
      await h.stop()
      let published = await h.published()
      #expect(!String(describing: published).contains(replyWords(tier)))
      #expect(!published.contains(where: showsASuggestion))

      let relaunched = await h.relaunched()
      #expect(abs(await relaunched.currentStatus().spendThisHour - row.cost) < 1e-9)
      await relaunched.stop()
    }

    /// The reply is in and its first write waits on the journal.
    @Test(arguments: Tier.allCases)
    fileprivate func aReplyBeingJournaledAtDeleteIsNotWritten(tier: Tier) async throws {
      let call = try await CallOnNetwork(tier)
      let h = call.h
      let other = try await h.journaledSuggestion(title: "Another one")
      let waiting = Task { await h.askFollowUp(about: other, question: "and this") }
      await h.waitUntil { $0.pendingFollowUp != nil }
      let blocked = await h.journal.holdStill()
      await h.client.setDelay(.zero)
      h.clock.advance(by: callTime)
      // The question's turn comes as the reply is handled, before its first write.
      while !Task.isCancelled, await h.currentStatus().pendingFollowUp != nil {
        await Task.yield()
      }

      await h.journalWillClear()
      blocked.release()
      _ = await waiting.value
      _ = await call.finish()
      #expect(try await !h.journal.allText().contains(replyWords(tier)))
      await h.stop()
      #expect(await !String(describing: h.published()).contains(replyWords(tier)))
    }

    @Test func testConnectionUnderWayAtDeleteIsJournaledAsUsual() async throws {
      let h = try await MentorLoopTests.Harness()
      await h.client.setDelay(callTime)
      await h.client.enqueue(json: "OK", model: "scripted")
      let testing = Task { await h.testConnection() }
      await h.clock.waitForSleepers()
      try await h.deleteEverything()
      h.clock.advance(by: callTime)
      #expect(await testing.value == .success("scripted"))
      let row = try #require(try await h.journal.recentModelCalls(limit: 1).first)
      #expect(row.outcome == .ok)
      #expect(row.detail == "scripted")
      await h.stop()
    }

    @Test func deleteDropsAHeldSuggestion() async throws {
      let h = try await MentorLoopTests.Harness()
      await h.setTalkingBack(true)
      await h.client.enqueueTriage(worthALook: true)
      await h.client.enqueue(json: suggestion)
      await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 2)
      await h.waitUntil { $0.holdsSuggestionsAfter != nil }

      await h.journalWillClear()
      #expect(await h.currentStatus().holdsSuggestionsAfter == nil)
      #expect(h.suggestionFloor.value == nil)
      try await h.journal.clear(at: h.clock.date)
      await h.journalCleared()
      await h.setTalkingBack(false)

      await h.stop()
      let published = await h.published()
      #expect(!published.contains(where: showsASuggestion))
      #expect(try await h.journal.recentEvents(limit: 5).map(\.kind) == [.journalCleared])
    }

    @Test func deleteDropsAWaitingQuestionAtOnce() async throws {
      let h = try await MentorLoopTests.Harness()
      let asked = try await h.journaledSuggestion()
      await h.client.setDelay(callTime)
      await h.client.enqueueTriage(worthALook: false)
      h.send(.observation(try await h.journal.record(Fixtures.observation(at: h.clock.date))))
      await h.clock.waitForSleepers()
      let waiting = Task { await h.askFollowUp(about: asked, question: "why this one") }
      await h.waitUntil { $0.pendingFollowUp != nil }

      await h.journalWillClear()
      #expect(await h.currentStatus().pendingFollowUp == nil)
      try await h.journal.clear(at: h.clock.date)
      await h.journalCleared()
      h.clock.advance(by: callTime)
      #expect(await waiting.value == nil)
      await h.settle()
      #expect(await h.client.calls.map(\.kind) == ["triage"])
      #expect(try await h.journal.recentFollowUps(limit: 5).isEmpty)
      await h.stop()
    }

    /// `finished` is false for a question asked while the deletion is under way.
    @Test(arguments: [false, true])
    func aDeletedSuggestionIsNeverSent(finished: Bool) async throws {
      let h = try await MentorLoopTests.Harness()
      let deleted = try await h.journaledSuggestion(title: "Deleted title")
      h.clock.advance(by: .milliseconds(1))
      if finished {
        try await h.deleteEverything()
      } else {
        await h.journalWillClear()
      }
      h.clock.advance(by: .milliseconds(1))
      await h.client.enqueue(json: #"{"answer": "An answer"}"#)

      #expect(await h.askFollowUp(about: deleted, question: "why this one") == nil)
      #expect(await h.client.calls.isEmpty)
      #expect(try await h.journal.recentFollowUps(limit: 5).isEmpty)
      #expect(try await !h.journal.recentEvents(limit: 5).contains { $0.kind == .talkBack })
      await h.stop()
    }

    @Test func aSuggestionMadeAfterDeleteCanBeAskedAbout() async throws {
      let h = try await MentorLoopTests.Harness()
      let deleted = try await h.journaledSuggestion(title: "Deleted title")
      try await h.deleteEverything()
      h.clock.advance(by: .milliseconds(1))
      let fresh = try await h.journaledSuggestion(title: "Fresh title")
      // The ids start over, so the id alone does not tell the two apart.
      #expect(fresh.id == deleted.id)
      await h.client.enqueue(json: #"{"answer": "An answer"}"#)

      #expect(await h.askFollowUp(about: fresh, question: "why")?.answer == "An answer")
      #expect(await !h.sentText.contains("Deleted title"))
      await h.stop()
    }

    @Test func anAnswerBeingJournaledAtDeleteAddsNoEvent() async throws {
      let h = try await MentorLoopTests.Harness()
      let shown = try await h.journaledSuggestion(title: "Deleted title")
      await h.stop()
      // A loop in reach, so the answer is at the journal before the deletion.
      let loop = MentorLoop(
        settings: MentorSettings(),
        journal: h.journal,
        client: h.client,
        keyStore: h.keyStore,
        events: AsyncStream { $0.finish() },
        consented: true,
        clock: h.clock
      )
      let events = await loop.events()
      let blocked = await h.journal.holdStill()
      let answering = await loop.beginDismissing(shown.id)

      await loop.journalWillClear()
      blocked.release()
      _ = await answering.value
      #expect(try await h.journal.recentEvents(limit: 5).isEmpty)
      await loop.stop()
      var published: [MentorEvent] = []
      for await event in events { published.append(event) }
      #expect(!String(describing: published).contains("Deleted title"))
    }

    @Test(arguments: [false, true], [1, 2])
    func aSuggestionSentBeforeAWithdrawalIsNeverShown(
      talkingBack: Bool,
      withdrawals: Int
    ) async throws {
      let h = try await MentorLoopTests.Harness()
      if talkingBack { await h.setTalkingBack(true) }
      await h.startSuggesting()
      for _ in 0..<withdrawals {
        await h.setConsented(false)
        await h.setConsented(true)
      }
      h.clock.advance(by: callTime)
      await h.settle()
      await h.setTalkingBack(false)

      #expect(try await h.journal.recentSuggestions(limit: 1).first?.feedback == .expiredUnseen)
      await h.stop()
      let published = await h.published()
      #expect(!published.contains(where: showsASuggestion))
    }

    /// The withdrawal and the Allow both come as the reply waits to be journaled.
    @Test func aSuggestionBeingJournaledAtAWithdrawalIsNeverShown() async throws {
      let h = try await MentorLoopTests.Harness()
      let other = try await h.journaledSuggestion(title: "Another one")
      await h.startSuggesting()
      let waiting = Task { await h.askFollowUp(about: other, question: "and this") }
      await h.waitUntil { $0.pendingFollowUp != nil }
      let blocked = await h.journal.holdStill()
      await h.client.setDelay(.zero)
      h.clock.advance(by: callTime)
      while !Task.isCancelled, await h.currentStatus().pendingFollowUp != nil {
        await Task.yield()
      }

      await h.setConsented(false)
      await h.setConsented(true)
      blocked.release()
      _ = await waiting.value
      await h.settle()
      await h.stop()
      let published = await h.published()
      #expect(!published.contains(where: showsASuggestion))
    }

    @Test func aSuggestionSentAfterAllowIsShown() async throws {
      let h = try await MentorLoopTests.Harness()
      await h.setConsented(false)
      await h.setConsented(true)
      h.clock.advance(by: .milliseconds(1))
      await h.startSuggesting()
      h.clock.advance(by: callTime)
      #expect(await h.nextSuggestion()?.title == "Use --filter")
      await h.stop()
    }

    @Test func theGatesShowAndSendNothingWithdrawnOrDeleted() {
      let scheduler = MentorScheduler(settings: MentorSettings())
      let now = MentorLoopTests.Harness.start
      var conditions = MentorScheduler.Conditions(
        mode: .watching,
        consented: true,
        hasAPIKey: true,
        withdrawnSince: true,
        nextHourStart: now + 3600
      )
      for talkingBack in [false, true] {
        conditions.talkingBack = talkingBack
        #expect(scheduler.publishGate(madeAt: now, conditions: conditions, now: now) == .withdrawn)
      }

      conditions.clearedSince = true
      for consented in [false, true] {
        conditions.consented = consented
        #expect(scheduler.publishGate(madeAt: now, conditions: conditions, now: now) == .cleared)
        #expect(scheduler.followUpGate(conditions: conditions) == .drop)
      }
      for tier in ModelTier.allCases {
        #expect(
          MentorScheduler.callGate(for: tier, conditions: conditions)
            == (tier == .test ? nil : .interrupted)
        )
      }
    }

    @Test func aPublishedSuggestionGoesOnScreenOnlyWhileAllowedAndNotPaused() {
      #expect(MentorScheduler.mayStillShow(consented: true, paused: false))
      #expect(!MentorScheduler.mayStillShow(consented: true, paused: true))
      #expect(!MentorScheduler.mayStillShow(consented: false, paused: false))
      #expect(!MentorScheduler.mayStillShow(consented: false, paused: true))
    }

    @Test func aQuestionAskedWhilePausedIsInNoLaterExchange() async throws {
      let h = try await MentorLoopTests.Harness()
      let asked = try await h.journaledSuggestion()
      await h.setPaused(true)
      _ = await h.askFollowUp(about: asked, question: "asked while paused")
      await h.setPaused(false)
      h.clock.advance(by: .milliseconds(1))
      await h.client.enqueue(json: #"{"answer": "An answer"}"#)

      #expect(await h.askFollowUp(about: asked, question: "asked since")?.answer == "An answer")
      let sent = await h.sentText
      #expect(sent.contains("asked since"))
      #expect(!sent.contains("asked while paused"))
      await h.stop()
    }

    /// The journal as each kind of pause leaves it, oldest first.
    @Test(arguments: [
      [JournalEvent.Kind.windowSwitch, .paused, .talkBack, .resumed, .feedback],
      [.windowSwitch, .paused, .talkBack, .stopped, .started, .feedback],
      [.talkBack, .resumed, .feedback],
      [.windowSwitch, .paused, .talkBack, .resumed, .paused, .talkBack, .resumed, .feedback],
    ])
    func whatIsJournaledDuringAPauseIsInNoLaterRequest(kinds: [JournalEvent.Kind]) async throws {
      let h = try await MentorLoopTests.Harness()
      for kind in kinds {
        h.clock.advance(by: .seconds(1))
        let detail: String? =
          switch kind {
          case .windowSwitch: "before the pause"
          case .talkBack: "during the pause"
          case .feedback: "after the pause"
          default: nil
          }
        try await h.journal.record(
          JournalEvent(timestamp: h.clock.date, kind: kind, detail: detail)
        )
      }
      h.clock.advance(by: .seconds(1))
      await h.client.enqueueTriage(worthALook: false)
      await h.observe(Fixtures.observation(at: h.clock.date), expectCalls: 1)

      let sent = await h.sentText
      #expect(!sent.contains("during the pause"))
      #expect(sent.contains("after the pause"))
      #expect(sent.contains("before the pause") == kinds.contains(.windowSwitch))
      await h.stop()
    }
  }
}
