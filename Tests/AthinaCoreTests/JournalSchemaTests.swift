import Foundation
import GRDB
import Testing

@testable import AthinaCore

/// The journal's schema rules (AGENTS.md "Journal schema changes") as tests
/// rather than review: `clear(at:)` and `applyRetention` reach every table,
/// and a journal an older build created ends up with the same tables, columns
/// and indexes a new one has.
@Suite struct JournalSchemaTests {
  private func temporaryURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("athina-tests-\(UUID().uuidString)")
      .appendingPathComponent("journal.sqlite")
  }

  private func rowCounts(in journal: Journal) async throws -> [String: Int] {
    var counts: [String: Int] = [:]
    let tables = try await journal.readOnlyRows(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
    )
    for table in tables.map({ $0[0] }) {
      counts[table] = Int(try await journal.readOnlyRows("SELECT COUNT(*) FROM \(table)")[0][0])
    }
    return counts
  }

  /// Puts one row in every table sqlite_master lists, through a connection
  /// of its own, so a table added later gets one without this changing.
  ///
  /// Each column takes a value of its declared type: an INTEGER 1 and a REAL
  /// 0, so every time a row carries is at the epoch, older than any cutoff.
  private func fillEveryTable(of url: URL) throws {
    try DatabaseQueue(path: url.path).write { db in
      let tables = try String.fetchAll(
        db,
        sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
      )
      for table in tables {
        let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").map { row in
          (name: row["name"] as String, type: (row["type"] as String).uppercased())
        }
        let values: [any DatabaseValueConvertible] = columns.map { column in
          if column.type.contains("INT") { return 1 }
          if column.type.contains("REAL") { return 0.0 }
          if column.type.contains("BLOB") { return Data([0]) }
          return ""
        }
        try db.execute(
          sql: """
            INSERT INTO \(table) (\(columns.map(\.name).joined(separator: ", ")))
            VALUES (\(Array(repeating: "?", count: columns.count).joined(separator: ", ")))
            """,
          arguments: StatementArguments(values)
        )
      }
    }
  }

  /// A journal with a row in every table, each checked to be there.
  private func filledJournal() async throws -> Journal {
    let url = temporaryURL()
    let journal = try Journal(url: url)
    try fillEveryTable(of: url)
    let counts = try await rowCounts(in: journal)
    #expect(counts.count >= 8)
    #expect(counts.values.allSatisfy { $0 == 1 }, "\(counts)")
    return journal
  }

  @Test func clearEmptiesEveryTableButItsOwnEvent() async throws {
    let journal = try await filledJournal()
    try await journal.clear(at: Date(timeIntervalSince1970: 1_700_000_000))
    var counts = try await rowCounts(in: journal)
    #expect(counts.removeValue(forKey: "events") == 1)
    #expect(counts.values.allSatisfy { $0 == 0 }, "clear(at:) left rows in \(counts)")
    #expect(try await journal.recentEvents(limit: 5).map(\.kind) == [.journalCleared])
  }

  @Test func retentionWithNoAgeAllowedEmptiesEveryTable() async throws {
    let journal = try await filledJournal()
    let policy = RetentionPolicy(thumbnailMaxAge: 0, textMaxAge: 0, sizeCapBytes: 1 << 40)
    _ = try await journal.applyRetention(policy, now: Date(timeIntervalSince1970: 1_700_000_000))
    let counts = try await rowCounts(in: journal)
    #expect(counts.values.allSatisfy { $0 == 0 }, "applyRetention left rows in \(counts)")
  }

  /// Every table as the first build that had it created it: observations,
  /// thumbnails and events as the first build did (#1), suggestions and
  /// model_calls as #2 did, follow_ups as #7 did, refresh_period as #8 did,
  /// and understanding as an earlier build of #8's branch did, with the NOT
  /// NULL schema_version column `migrate` drops. `CREATE TABLE IF NOT
  /// EXISTS` never changes a table that is already there, so a journal that
  /// began this way has every column added since only through `addColumn`.
  ///
  /// A new table goes in here as it first ships, and stays that way.
  private static let oldestTables = """
    CREATE TABLE observations (
        id INTEGER PRIMARY KEY,
        timestamp REAL NOT NULL,
        bundle_id TEXT,
        app_name TEXT NOT NULL,
        window_title TEXT,
        ax_summary TEXT NOT NULL,
        focus_json TEXT NOT NULL,
        ocr_text TEXT NOT NULL,
        text_blocks_json TEXT NOT NULL,
        frame_hash TEXT NOT NULL,
        frame_width INTEGER NOT NULL,
        frame_height INTEGER NOT NULL,
        display_id INTEGER NOT NULL,
        screen_x REAL NOT NULL,
        screen_y REAL NOT NULL,
        screen_w REAL NOT NULL,
        screen_h REAL NOT NULL,
        reason TEXT NOT NULL
    );
    CREATE INDEX observations_timestamp ON observations(timestamp);
    CREATE TABLE thumbnails (
        observation_id INTEGER PRIMARY KEY REFERENCES observations(id) ON DELETE CASCADE,
        timestamp REAL NOT NULL,
        jpeg BLOB NOT NULL
    );
    CREATE INDEX thumbnails_timestamp ON thumbnails(timestamp);
    CREATE TABLE events (
        id INTEGER PRIMARY KEY,
        timestamp REAL NOT NULL,
        kind TEXT NOT NULL,
        bundle_id TEXT,
        app_name TEXT,
        detail TEXT
    );
    CREATE INDEX events_timestamp ON events(timestamp);
    CREATE TABLE suggestions (
        id INTEGER PRIMARY KEY,
        timestamp REAL NOT NULL,
        bundle_id TEXT,
        app_name TEXT NOT NULL,
        window_title TEXT,
        category TEXT NOT NULL,
        title TEXT NOT NULL,
        body TEXT NOT NULL,
        explanation TEXT NOT NULL,
        confidence REAL NOT NULL,
        observation_id INTEGER,
        model TEXT NOT NULL,
        prompt_version INTEGER NOT NULL,
        feedback TEXT,
        feedback_at REAL
    );
    CREATE INDEX suggestions_timestamp ON suggestions(timestamp);
    CREATE TABLE model_calls (
        id INTEGER PRIMARY KEY,
        timestamp REAL NOT NULL,
        tier TEXT NOT NULL,
        model TEXT NOT NULL,
        prompt_version INTEGER NOT NULL,
        prompt_chars INTEGER NOT NULL,
        image_bytes INTEGER NOT NULL,
        input_tokens INTEGER NOT NULL,
        output_tokens INTEGER NOT NULL,
        cache_write_tokens INTEGER NOT NULL,
        cache_read_tokens INTEGER NOT NULL,
        cost REAL NOT NULL,
        latency REAL NOT NULL,
        outcome TEXT NOT NULL,
        detail TEXT
    );
    CREATE INDEX model_calls_timestamp ON model_calls(timestamp);
    CREATE TABLE follow_ups (
        id INTEGER PRIMARY KEY,
        suggestion_id INTEGER NOT NULL,
        timestamp REAL NOT NULL,
        question TEXT NOT NULL,
        answer TEXT,
        error TEXT,
        model TEXT NOT NULL,
        prompt_version INTEGER NOT NULL
    );
    CREATE INDEX follow_ups_timestamp ON follow_ups(timestamp);
    CREATE INDEX follow_ups_suggestion ON follow_ups(suggestion_id);
    CREATE TABLE understanding (
        id INTEGER PRIMARY KEY,
        updated_at REAL NOT NULL,
        started_at REAL NOT NULL,
        revision INTEGER NOT NULL,
        schema_version INTEGER NOT NULL,
        prompt_version INTEGER NOT NULL,
        model TEXT NOT NULL,
        source TEXT NOT NULL,
        cost REAL NOT NULL,
        cumulative_cost REAL NOT NULL,
        content_json TEXT NOT NULL,
        covered_through_observation_id INTEGER
    );
    CREATE INDEX understanding_updated_at ON understanding(updated_at);
    CREATE TABLE refresh_period (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        started_at REAL NOT NULL,
        active_use REAL NOT NULL,
        counted_at REAL NOT NULL
    );
    """

  /// Every table's columns, each as its name, type, NOT NULL, default and
  /// primary key position, sorted by name: `addColumn` appends where a new
  /// journal's CREATE TABLE may put a column in the middle, and no query
  /// depends on the order.
  private func columns(of journal: Journal) async throws -> [[String]] {
    try await journal.readOnlyRows(
      """
      SELECT m.name, p.name, p.type, p."notnull", p.dflt_value, p.pk
      FROM sqlite_master m, pragma_table_info(m.name) p
      WHERE m.type = 'table' AND m.name NOT LIKE 'sqlite_%'
      ORDER BY m.name, p.name
      """
    )
  }

  /// Every index with its table and columns in order.
  private func indexes(of journal: Journal) async throws -> [[String]] {
    try await journal.readOnlyRows(
      """
      SELECT m.name, m.tbl_name, i.name
      FROM sqlite_master m, pragma_index_info(m.name) i
      WHERE m.type = 'index' AND m.name NOT LIKE 'sqlite_%'
      ORDER BY m.name, i.seqno
      """
    )
  }

  @Test func aJournalFromTheOldestTablesOpensWithTheNewSchema() async throws {
    let url = temporaryURL()
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let oldTables = try await DatabaseQueue(path: url.path).write { db in
      try db.execute(sql: Self.oldestTables)
      return Set(
        try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
      )
    }
    let upgraded = try Journal(url: url)
    let fresh = try Journal(url: temporaryURL())

    let freshTables = Set(try await rowCounts(in: fresh).keys)
    #expect(
      oldTables == freshTables,
      "a table goes into oldestTables as it first ships: \(freshTables.subtracting(oldTables))"
    )
    #expect(try await columns(of: upgraded) == columns(of: fresh))
    #expect(try await indexes(of: upgraded) == indexes(of: fresh))
  }

  /// Rows the first builds wrote read back by name once the journal is
  /// upgraded, though `addColumn` put the newer columns after the ones they
  /// sit between in a new journal, and a call from before the provider
  /// column reads as Anthropic.
  @Test func rowsFromTheOldestTablesReadBackAfterTheUpgrade() async throws {
    let url = temporaryURL()
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let hash = PerceptualHash(words: [1, 2, 3, 4]).hexString
    let focus = FocusContext(
      timestamp: Date(timeIntervalSince1970: 1),
      pid: 7,
      bundleID: nil,
      appName: "TextEdit"
    )
    let focusJSON = String(decoding: try JSONEncoder().encode(focus), as: UTF8.self)
    try await DatabaseQueue(path: url.path).write { db in
      try db.execute(sql: Self.oldestTables)
      try db.execute(
        sql: """
          INSERT INTO observations (timestamp, bundle_id, app_name, window_title, ax_summary,
              focus_json, ocr_text, text_blocks_json, frame_hash, frame_width, frame_height,
              display_id, screen_x, screen_y, screen_w, screen_h, reason)
          VALUES (1, 'com.apple.TextEdit', 'TextEdit', 'notes.txt', 'summary',
              ?, 'x', '[]', ?, 640, 400, 3, 5, 6, 1280, 800, 'manual')
          """,
        arguments: [focusJSON, hash]
      )
      try db.execute(
        sql: """
          INSERT INTO model_calls (timestamp, tier, model, prompt_version, prompt_chars,
              image_bytes, input_tokens, output_tokens, cache_write_tokens, cache_read_tokens,
              cost, latency, outcome, detail)
          VALUES (2, 'triage', 'claude-haiku-4-5', 3, 400, 500, 11, 12, 13, 14, 0.25, 1.5,
              'quiet', 'old')
          """
      )
    }

    let upgraded = try Journal(url: url)
    let observation = try #require(try await upgraded.recentObservations(limit: 1).first)
    #expect(observation.timestamp == Date(timeIntervalSince1970: 1))
    #expect(observation.focus == focus)
    #expect(observation.frame.hash.hexString == hash)
    #expect(observation.frame.width == 640)
    #expect(observation.frame.height == 400)
    #expect(observation.frame.displayID == 3)
    #expect(observation.frame.screenRect == CGRect(x: 5, y: 6, width: 1280, height: 800))
    #expect(observation.reason == .manual)
    #expect(
      try await upgraded.recentModelCalls(limit: 1) == [
        ModelCallRecord(
          id: 1,
          timestamp: Date(timeIntervalSince1970: 2),
          tier: .triage,
          model: "claude-haiku-4-5",
          promptVersion: 3,
          promptCharacters: 400,
          imageBytes: 500,
          usage: Usage(
            inputTokens: 11,
            outputTokens: 12,
            cacheCreationInputTokens: 13,
            cacheReadInputTokens: 14
          ),
          cost: 0.25,
          latency: 1.5,
          outcome: .quiet,
          detail: "old",
          replayed: false,
          provider: .anthropic
        )
      ]
    )
  }

  /// A follow-up an older build journaled, with its failure only as text,
  /// opens with no kind or provider and still reads as its sentence, and the
  /// same journal then keeps both for a new one.
  @Test func aFollowUpFromBeforeTheFailureKindReadsFromItsText() async throws {
    let url = temporaryURL()
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try await DatabaseQueue(path: url.path).write { db in
      try db.execute(sql: Self.oldestTables)
      try db.execute(
        sql: """
          INSERT INTO follow_ups (suggestion_id, timestamp, question, answer, error, model,
              prompt_version)
          VALUES (1, 1700000000, 'why', NULL, 'the API declined this request', 'm', 5)
          """
      )
    }
    let upgraded = try Journal(url: url)
    let old = try #require(try await upgraded.followUps(suggestionID: 1).first)
    #expect(old.error == "the API declined this request")
    #expect(old.failure == nil)
    #expect(old.provider == nil)
    #expect(
      UserFacing.followUpError(old, provider: .openAI)
        == "OpenAI declined to answer this question."
    )

    var new = FollowUp(
      suggestionID: 1,
      timestamp: Date(timeIntervalSince1970: 1_700_000_100),
      question: "again",
      model: "m",
      promptVersion: 5,
      provider: .anthropic
    )
    new.fail(.declined)
    let stored = try await upgraded.record(new)
    #expect(try await upgraded.followUps(suggestionID: 1) == [old, stored])
  }

  /// An observation as the previous release writes it, with no block count,
  /// at `time` and with `blocks` text blocks.
  private func insertAsThePreviousRelease(time: Double, blocks: Int, _ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO observations (timestamp, bundle_id, app_name, window_title, ax_summary,
            focus_json, ocr_text, text_blocks_json, frame_hash, frame_width, frame_height,
            display_id, screen_x, screen_y, screen_w, screen_h, reason)
        VALUES (?, 'com.apple.TextEdit', 'TextEdit', 'notes.txt', 'summary', '{}', 'text', ?,
            'ab', 10, 10, 1, 0, 0, 10, 10, 'focusChange')
        """,
      arguments: [
        time, "[" + Array(repeating: #"{"text":"x"}"#, count: blocks).joined(separator: ",") + "]",
      ]
    )
  }

  /// Every observation's columns but the block count, by id.
  private func observationsButTheCount(at url: URL) throws -> [[DatabaseValue]] {
    try DatabaseQueue(path: url.path).read { db in
      let columns = try String.fetchAll(
        db,
        sql: "SELECT name FROM pragma_table_info('observations') WHERE name != 'text_block_count'"
      )
      return try Row.fetchAll(
        db,
        sql: "SELECT \(columns.joined(separator: ", ")) FROM observations ORDER BY id"
      ).map { Array($0.databaseValues) }
    }
  }

  private func blockCounts(at url: URL) throws -> [Int?] {
    try DatabaseQueue(path: url.path).read { db in
      try Int?.fetchAll(db, sql: "SELECT text_block_count FROM observations ORDER BY id")
    }
  }

  /// A journal from before the block count gets every row counted.
  ///
  /// Each row is counted from its blocks once, nothing else in it changes,
  /// and the timeline index is added. Rows an older build writes into it
  /// later, without a count, are counted at the next launch, so going back to
  /// that build and forward again loses nothing.
  @Test func aJournalFromBeforeTheBlockCountGetsEveryRowCounted() async throws {
    let url = temporaryURL()
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try await DatabaseQueue(path: url.path).write { db in
      try db.execute(sql: Self.oldestTables)
      for (time, blocks) in [(1.0, 0), (2.0, 2), (3.0, 5)] {
        try insertAsThePreviousRelease(time: time, blocks: blocks, db)
      }
    }
    let before = try observationsButTheCount(at: url)

    let upgraded = try Journal(url: url)
    #expect(try blockCounts(at: url) == [0, 2, 5])
    #expect(try observationsButTheCount(at: url) == before)
    #expect(
      try await indexes(of: upgraded).contains(["observations_timeline", "observations", "reason"])
    )
    let timeline = try await upgraded.recentEntries(limit: 5).map { entry -> Int? in
      guard case .observation(let summary) = entry else { return nil }
      return summary.textBlockCount
    }
    #expect(timeline == [5, 2, 0])

    _ = try Journal(url: url)
    #expect(try blockCounts(at: url) == [0, 2, 5])
    #expect(try observationsButTheCount(at: url) == before)

    try await DatabaseQueue(path: url.path).write { db in
      try insertAsThePreviousRelease(time: 4, blocks: 3, db)
    }
    #expect(try blockCounts(at: url) == [0, 2, 5, nil])
    _ = try Journal(url: url)
    #expect(try blockCounts(at: url) == [0, 2, 5, 3])
  }
}
