import Foundation
import Testing

@testable import AthinaCore

/// What Pause, idle, a withdrawal and Delete Everything guarantee, on fakes and
/// the test clock.
///
/// A few tests hold the journal still to stop work at one await, so the suite
/// runs one test at a time.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct StopGuaranteeTests {}

extension MentorHarness where Client == ScriptedClaudeClient {
  /// Every text the loop has sent, joined.
  var sentText: String {
    get async {
      await client.sent.flatMap { sent in
        sent.request.messages.flatMap(\.content).compactMap { block -> String? in
          guard case .text(let text) = block else { return nil }
          return text
        }
      }.joined(separator: "\n")
    }
  }
}

/// Lets work that was just handed to another task or actor get to its next
/// await.
///
/// No test's result rests on it: it only puts a race where the test means it.
func letOtherWorkRun() async {
  for _ in 0..<200 { await Task.yield() }
}
