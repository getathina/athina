import CoreGraphics
import Foundation
import Testing

@testable import AthinaCore

/// The rolling window's slim journal read gives the window, and every prompt
/// rendered from it, exactly what decoding the whole rows gives.
@Suite struct WindowReadTests {
  private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

  private func observation(
    at time: Date,
    app: String = "Xcode",
    window: String? = "main.swift",
    focusedValue: String? = "let x = 1",
    lines: [String]
  ) -> ActivityObservation {
    let focus = FocusContext(
      timestamp: time,
      pid: 42,
      bundleID: "com.example.\(app)",
      appName: app,
      windowTitle: window,
      focusedRole: "AXTextArea",
      focusedValue: focusedValue,
      focusedValueLength: focusedValue?.count ?? 0
    )
    let frame = FrameInfo(
      hash: PerceptualHash(words: [1, 2, 3, 4]),
      width: 1280,
      height: 800,
      displayID: 1,
      screenRect: CGRect(x: 0, y: 0, width: 2560, height: 1600),
      jpeg: nil
    )
    let blocks = lines.enumerated().map { index, line in
      TextBlock(
        text: line,
        confidence: 0.9,
        imageRect: CGRect(x: 10.25, y: 20.5 * CGFloat(index), width: 100.125, height: 12),
        screenRect: CGRect(x: 20.5, y: 41 * CGFloat(index), width: 200.25, height: 24)
      )
    }
    return ActivityObservation(
      timestamp: time,
      focus: focus,
      frame: frame,
      textBlocks: blocks,
      reason: .focusChange
    )
  }

  /// More rows than the entry cap: multi-block screens, text that is empty, has
  /// its own newlines, blank and padded lines, accents, emoji and other
  /// scripts, a NUL character, which SQLite's text would cut short, a
  /// near-duplicate run, an excluded app, and one screen over the whole budget.
  private func journal() async throws -> Journal {
    let journal = try Journal.inMemory()
    let samples: [[String]] = [
      ["func greet() {", "  print(\"héllo, wörld\")", "}"],
      [],
      [""],
      ["one block\nwith its own newline", "", "  padded  "],
      ["Café ☕️ 👩🏽‍💻 日本語 עברית", "e\u{301} combining", "tab\there"],
      ["\r\nwindows line end\r\n"],
      ["nul \u{0} inside", "and a second block"],
      ["a literal \\u0000 in the text"],
      [String(repeating: "word ", count: 3000)],
    ]
    var rows: [ActivityObservation] = []
    for i in 0..<60 {
      let time = t0 - Double(60 - i) * 20
      let lines = samples[i % samples.count] + (0..<(i % 5)).map { "row \(i) line \($0)" }
      rows.append(
        observation(
          at: time,
          app: i % 4 == 0 ? "Safari" : "Xcode",
          window: i % 6 == 0 ? nil : "window \(i % 3)",
          focusedValue: i % 3 == 0 ? nil : "value \(i) ✓",
          lines: lines
        )
      )
    }
    for i in 0..<4 {
      rows.append(
        observation(
          at: t0 - 10 + Double(i),
          window: "editing",
          lines: (0..<40).map { "a slow edit, line \($0)" } + ["the last line, edit \(i)"]
        )
      )
    }
    var excluded = observation(at: t0 - 5, app: "1Password", lines: ["hidden"])
    excluded.focus.isExcluded = true
    rows.append(excluded)
    rows.append(observation(at: t0, lines: ["the newest screen", "with two blocks"]))
    for row in rows { try await journal.record(row) }
    return journal
  }

  @Test func theWindowAndItsPromptsMatchTheFullRead() async throws {
    let journal = try await journal()
    for (since, cursor) in [(t0 - 3600, nil), (t0 - 300, nil), (nil, Int64(30))]
      as [(Date?, Int64?)]
    {
      let full = try await journal.recentObservations(since: since, after: cursor, limit: 200)
      let slim = try await journal.recentWindowObservations(since: since, after: cursor, limit: 200)
      #expect(!full.isEmpty)
      #expect(slim == full.map(WindowObservation.init))
      for budget in [200, 6000, 100_000] {
        let expected = RollingWindow.fill(
          observations: full,
          now: t0,
          duration: 3600,
          tokenBudget: budget,
          countingAfter: cursor
        )
        let actual = RollingWindow.fill(
          observations: slim,
          now: t0,
          duration: 3600,
          tokenBudget: budget,
          countingAfter: cursor
        )
        #expect(actual.entries == expected.entries)
        #expect(actual.leftOut == expected.leftOut)
        #expect(
          mentorMessage(actual.entries, latest: full[0])
            == mentorMessage(expected.entries, latest: full[0])
        )
        #expect(understandingMessage(actual.entries) == understandingMessage(expected.entries))
      }
    }
  }

  private func mentorMessage(_ window: [RollingWindow.Entry], latest: ActivityObservation) -> String
  {
    PromptBuilder.mentorMessage(
      window: window,
      latest: latest,
      recentEvents: [],
      suppressed: [],
      includesImage: false,
      screensLeftOut: 3,
      now: t0
    )
  }

  private func understandingMessage(_ window: [RollingWindow.Entry]) -> String {
    PromptBuilder.understandingMessage(
      current: nil,
      window: window,
      recentEvents: [],
      recentSuggestions: [],
      tokenBudget: 1500,
      screensLeftOut: 3,
      now: t0
    )
  }
}
