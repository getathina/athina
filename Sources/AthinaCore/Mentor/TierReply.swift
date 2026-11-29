import Foundation

/// What a tier's call came to: the verdict its reply decoded to, or why there
/// is none.
///
/// Every tier reads its call this one way. A failed call is an error in the
/// client's own words, a declined one is refused, and a reply that does not
/// decode is truncated when it ran out of tokens and an error otherwise, with
/// a call-log detail naming the field the decoder stopped at. Nothing the
/// model wrote is quoted.
enum TierReply<Verdict: Decodable> {
  /// The reply decoded to the verdict; `model` is the one that answered.
  case verdict(Verdict, model: String)
  /// The call left no verdict.
  case noVerdict(NoVerdict)

  /// Reads `result` as the verdict of the tier whose reply the call log calls
  /// the `name` reply, as in "the triage reply".
  static func read(
    _ result: Result<MessagesResponse, ClaudeClientError>,
    reply name: String
  ) -> TierReply {
    switch result {
    case .failure(let error):
      return .noVerdict(NoVerdict(outcome: .error, cause: .failed(error)))
    case .success(let response) where response.isRefusal:
      return .noVerdict(NoVerdict(outcome: .refused, cause: .declined))
    case .success(let response):
      do {
        return .verdict(try decode(response), model: response.model)
      } catch {
        return .noVerdict(
          NoVerdict(
            outcome: response.isTruncated ? .truncated : .error,
            cause: .unparseable(reply: name),
            reason: reason(error)
          )
        )
      }
    }
  }

  /// The verdict the text of `response` decodes to.
  ///
  /// - Throws: `EmptyReply` when there is no text, otherwise the decoder's
  ///   `DecodingError`.
  static func decode(_ response: MessagesResponse) throws -> Verdict {
    let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw EmptyReply() }
    return try JSONDecoder().decode(Verdict.self, from: Data(text.utf8))
  }

  /// Where and why decoding stopped, naming the field by its coding path and
  /// never quoting the value the reply held.
  private static func reason(_ error: any Error) -> String {
    if error is EmptyReply { return "no text" }
    guard let error = error as? DecodingError else { return "\(type(of: error))" }
    switch error {
    case .keyNotFound(let key, let context):
      return "\(path(context.codingPath + [key])): missing"
    case .valueNotFound(let type, let context):
      return "\(path(context.codingPath)): null, expected \(type)"
    case .typeMismatch(let type, let context):
      return "\(path(context.codingPath)): expected \(type)"
    case .dataCorrupted(let context) where context.codingPath.isEmpty:
      return "not valid JSON"
    case .dataCorrupted(let context):
      return "\(path(context.codingPath)): invalid value"
    @unknown default:
      return "\(type(of: error))"
    }
  }

  /// A coding path as the reply's JSON names it, such as
  /// `understanding.goals[0].confidence`.
  private static func path(_ keys: [any CodingKey]) -> String {
    guard !keys.isEmpty else { return "top level" }
    return keys.reduce(into: "") { path, key in
      if let index = key.intValue {
        path += "[\(index)]"
      } else {
        path += path.isEmpty ? key.stringValue : ".\(key.stringValue)"
      }
    }
  }
}

/// Why a call left its tier no verdict, as the call log records it.
struct NoVerdict: Equatable, Sendable {
  /// What the summary of a call the API declined says.
  static let declined = "the API declined this request"

  /// What the summary of a reply that did not decode says, for the tier
  /// whose reply the call log calls the `name` reply.
  static func unparseable(reply name: String) -> String { "could not parse the \(name) reply" }

  /// What left the tier no verdict.
  enum Cause: Equatable, Sendable {
    /// The call failed.
    case failed(ClaudeClientError)
    /// The API declined the request.
    case declined
    /// The reply did not decode, for the tier whose reply the call log calls
    /// the `reply` reply.
    case unparseable(reply: String)
  }

  /// The call's outcome.
  var outcome: ModelCallOutcome
  /// What left the tier no verdict.
  var cause: Cause
  /// Where the reply stopped decoding, or nil when it was never decoded.
  var reason: String? = nil

  /// What went wrong, in a few words: the start of the call log's detail.
  var summary: String {
    switch cause {
    case .failed(let error): error.description
    case .declined: NoVerdict.declined
    case .unparseable(let name): NoVerdict.unparseable(reply: name)
    }
  }

  /// What the call log records: the summary, with the reason in parentheses.
  var detail: String { reason.map { "\(summary) (\($0))" } ?? summary }
}

/// A reply with no text to decode.
private struct EmptyReply: Error {}
