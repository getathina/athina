import CoreGraphics
import Foundation
import Testing

@testable import AthinaCore

/// How the journal reads its rows back: every field of every record by its
/// column's name, and a row whose value only a newer build knows left out
/// rather than read as a plausible guess.
@Suite struct JournalRowTests {
  private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
  /// A value no build of this one knows, as a newer build might write it.
  private static let newer = "fromANewerBuild"

  /// A journal on disk, so a test can change a row behind its back.
  private func journalOnDisk() throws -> (Journal, URL) {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("athina-rows-\(UUID().uuidString)")
      .appendingPathComponent("journal.sqlite")
    return (try Journal(url: url), url)
  }

  private func observation(at time: Date) -> ActivityObservation {
    ActivityObservation(
      timestamp: time,
      focus: FocusContext(
        timestamp: time,
        pid: 42,
        bundleID: "com.apple.dt.Xcode",
        appName: "Xcode",
        windowTitle: "main.swift",
        focusedRole: "AXTextArea",
        focusedValue: "let x = 1",
        focusedValueLength: 9
      ),
      frame: FrameInfo(
        hash: PerceptualHash(words: [1, 2, 3, 4]),
        width: 1280,
        height: 800,
        displayID: 7,
        screenRect: CGRect(x: 11, y: 22, width: 2560, height: 1600),
        jpeg: nil
      ),
      textBlocks: [
        TextBlock(
          text: "hello",
          confidence: 0.9,
          imageRect: CGRect(x: 10, y: 20, width: 100, height: 12),
          screenRect: CGRect(x: 20, y: 40, width: 200, height: 24)
        ),
        TextBlock(
          text: "world",
          confidence: 0.8,
          imageRect: CGRect(x: 10, y: 40, width: 90, height: 12),
          screenRect: CGRect(x: 20, y: 80, width: 180, height: 24)
        ),
      ],
      reason: .inputSettled
    )
  }

  private func suggestion(observationID: Int64?) -> Suggestion {
    Suggestion(
      timestamp: t0 + 1,
      bundleID: "com.apple.dt.Xcode",
      appName: "Xcode",
      windowTitle: "main.swift",
      category: .shortcut,
      title: "Use the shortcut",
      body: "Press Command-Shift-O.",
      explanation: "You opened files by hand three times.",
      confidence: 0.82,
      judgedGoal: "find the file",
      observationID: observationID,
      model: "claude-opus-5-5",
      promptVersion: 9,
      region: CalloutRegion(rect: CGRect(x: 1, y: 2, width: 3, height: 4), note: "here")
    )
  }

  private func call(tier: ModelTier = .mentor, cost: Double = 0.03) -> ModelCallRecord {
    ModelCallRecord(
      timestamp: t0 + 2,
      tier: tier,
      model: "claude-opus-5-5",
      promptVersion: 9,
      promptCharacters: 1234,
      imageBytes: 5678,
      usage: Usage(
        inputTokens: 101,
        outputTokens: 102,
        cacheCreationInputTokens: 103,
        cacheReadInputTokens: 104
      ),
      cost: cost,
      latency: 2.5,
      outcome: .suggested,
      detail: "a detail",
      replayed: true,
      provider: .openAI
    )
  }

  private func understanding(observationID: Int64) -> UnderstandingRecord {
    UnderstandingRecord(
      updatedAt: t0 + 4,
      startedAt: t0 + 3,
      revision: 2,
      promptVersion: 9,
      model: "claude-opus-5-5",
      source: .mentorCall,
      cost: 0.01,
      cumulativeCost: 0.04,
      content: Understanding(goals: [
        Understanding.Goal(goal: "ship the release", evidence: "e", confidence: 0.9)
      ]),
      coveredThroughObservationID: observationID
    )
  }

  // MARK: Every field comes back

  @Test func everyRecordReadsBackFieldForField() async throws {
    let journal = try Journal.inMemory()
    var observation = try await journal.record(observation(at: t0))
    observation.frame.jpeg = nil
    #expect(try await journal.observation(id: observation.id) == observation)
    #expect(try await journal.recentObservations(limit: 1) == [observation])
    #expect(
      try await journal.recentWindowObservations(since: t0, limit: 1)
        == [WindowObservation(observation)]
    )

    let event = try await journal.record(
      JournalEvent(
        timestamp: t0 + 5,
        kind: .appSwitch,
        bundleID: "com.apple.Safari",
        appName: "Safari",
        detail: "from Xcode"
      )
    )
    #expect(try await journal.recentEvents(limit: 1) == [event])
    #expect(
      try await journal.recentEntries(limit: 2) == [
        .event(event),
        .observation(
          ObservationSummary(
            id: observation.id,
            timestamp: t0,
            appName: "Xcode",
            windowTitle: "main.swift",
            reason: .inputSettled,
            textBlockCount: 2
          )
        ),
      ]
    )

    let suggestion = try await journal.record(suggestion(observationID: observation.id))
    #expect(try await journal.suggestion(id: suggestion.id) == suggestion)

    let followUp = try await journal.record(
      FollowUp(
        suggestionID: suggestion.id,
        timestamp: t0 + 6,
        question: "why",
        answer: "Because.",
        error: "late",
        model: "claude-opus-5-5",
        promptVersion: 9
      )
    )
    #expect(try await journal.followUps(suggestionID: suggestion.id) == [followUp])

    let call = try await journal.record(call())
    #expect(try await journal.recentModelCalls(limit: 1) == [call])

    let record = try await journal.record(understanding(observationID: observation.id))
    #expect(try await journal.latestUnderstanding() == record)

    let period = RefreshPeriod(startedAt: t0 + 7, activeUse: 42, countedAt: t0 + 8)
    try await journal.storeRefreshPeriod(period)
    #expect(try await journal.refreshPeriod() == period)
  }

  // MARK: A value only a newer build knows

  @Test func anObservationWithAnUnknownReasonIsLeftOut() async throws {
    let (journal, url) = try journalOnDisk()
    let kept = try await journal.record(observation(at: t0))
    let newer = try await journal.record(observation(at: t0 + 1))
    try runSQL(at: url, "UPDATE observations SET reason = '\(Self.newer)' WHERE id = \(newer.id)")

    #expect(try await journal.observation(id: newer.id) == nil)
    #expect(try await journal.recentObservations(limit: 5).map(\.id) == [kept.id])
    #expect(try await journal.observations(since: t0, limit: 5).map(\.id) == [kept.id])
    #expect(
      try await journal.recentWindowObservations(since: t0, limit: 5).map(\.id) == [kept.id]
    )
    #expect(try await journal.recentEntries(limit: 5).map(\.timestamp) == [t0])
  }

  @Test func anObservationWithAnUnreadableHashIsLeftOut() async throws {
    let (journal, url) = try journalOnDisk()
    let kept = try await journal.record(observation(at: t0))
    let broken = try await journal.record(observation(at: t0 + 1))
    try runSQL(at: url, "UPDATE observations SET frame_hash = 'zz' WHERE id = \(broken.id)")

    #expect(try await journal.observation(id: broken.id) == nil)
    #expect(try await journal.recentObservations(limit: 5).map(\.id) == [kept.id])
  }

  @Test func anEventWithAnUnknownKindIsLeftOut() async throws {
    let (journal, url) = try journalOnDisk()
    try await journal.record(JournalEvent(timestamp: t0, kind: .paused))
    let newer = try await journal.record(JournalEvent(timestamp: t0 + 1, kind: .resumed))
    try runSQL(at: url, "UPDATE events SET kind = '\(Self.newer)' WHERE id = \(newer.id)")

    #expect(try await journal.recentEvents(limit: 5).map(\.kind) == [.paused])
    #expect(try await journal.recentEntries(limit: 5).map(\.timestamp) == [t0])
  }

  @Test func aSuggestionWithAnUnknownCategoryIsLeftOut() async throws {
    let (journal, url) = try journalOnDisk()
    let kept = try await journal.record(suggestion(observationID: nil))
    let newer = try await journal.record(suggestion(observationID: nil))
    try runSQL(at: url, "UPDATE suggestions SET category = '\(Self.newer)' WHERE id = \(newer.id)")

    #expect(try await journal.suggestion(id: newer.id) == nil)
    #expect(try await journal.recentSuggestions(limit: 5).map(\.id) == [kept.id])
  }

  @Test(arguments: ["tier", "outcome", "provider"])
  func aModelCallWithAnUnknownValueIsLeftOut(column: String) async throws {
    let (journal, url) = try journalOnDisk()
    let kept = try await journal.record(call())
    let newer = try await journal.record(call())
    try runSQL(
      at: url,
      "UPDATE model_calls SET \(column) = '\(Self.newer)' WHERE id = \(newer.id)"
    )

    #expect(try await journal.recentModelCalls(limit: 5).map(\.id) == [kept.id])
    #expect(try await journal.modelCalls(since: t0).map(\.id) == [kept.id])
  }

  /// Leaving a call out of the call log never leaves its cost out of the
  /// hour's spend, so the cap can never be passed after a relaunch.
  @Test func aModelCallWithAnUnknownTierStillCountsTowardTheHoursSpend() async throws {
    let (journal, url) = try journalOnDisk()
    try await journal.record(call(cost: 0.02))
    let newer = try await journal.record(call(cost: 0.05))
    try runSQL(at: url, "UPDATE model_calls SET tier = '\(Self.newer)' WHERE id = \(newer.id)")

    let costs = try await journal.modelCallCosts(since: t0)
    #expect(costs.map(\.cost) == [0.02, 0.05])
    #expect(costs.map(\.timestamp) == [t0 + 2, t0 + 2])
    #expect(try await journal.modelCallCosts(since: t0 + 3).isEmpty)
  }

  @Test func anUnderstandingWithAnUnknownSourceIsLeftOut() async throws {
    let (journal, url) = try journalOnDisk()
    let record = try await journal.record(understanding(observationID: 1))
    try runSQL(at: url, "UPDATE understanding SET source = '\(Self.newer)' WHERE id = \(record.id)")

    #expect(try await journal.latestUnderstanding() == nil)
  }
}
