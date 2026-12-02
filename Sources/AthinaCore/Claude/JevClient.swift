import Foundation

// MARK: - Request

/// What counts as yes and what counts as no for a yes-or-no question.
public struct JevNoulCriteria: Codable, Equatable, Sendable {
  /// What a yes means.
  public var yes: String
  /// What a no means.
  public var no: String

  /// Creates criteria from what a yes and a no mean.
  public init(yes: String, no: String) {
    self.yes = yes
    self.no = no
  }

  private enum CodingKeys: String, CodingKey {
    case yes = "true"
    case no = "false"
  }
}

/// One question asked of Jev about a request's state, in TypeSafe's System
/// One shape.
///
/// Only the two kinds Athina asks are modeled: a yes-or-no question (a Noul)
/// and a pick of one named option (a Choice).
public enum JevQuestion: Codable, Equatable, Sendable {
  /// A yes-or-no question, answered with the probability of yes.
  case noul(instructions: String, criteria: JevNoulCriteria?)
  /// A pick of one option, keyed by its name, each with when it applies.
  case choice(instructions: String, criteria: [String: String])

  private enum CodingKeys: String, CodingKey {
    case type, instructions, criteria
  }

  /// The question's type as the API names it.
  public var type: String {
    switch self {
    case .noul: "noul"
    case .choice: "choice"
    }
  }

  /// Decodes a Noul or a Choice, throwing on any other type.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let instructions = try container.decode(String.self, forKey: .instructions)
    switch try container.decode(String.self, forKey: .type) {
    case "noul":
      self = .noul(
        instructions: instructions,
        criteria: try container.decodeIfPresent(JevNoulCriteria.self, forKey: .criteria)
      )
    case "choice":
      self = .choice(
        instructions: instructions,
        criteria: try container.decode([String: String].self, forKey: .criteria)
      )
    case let other:
      throw DecodingError.dataCorruptedError(
        forKey: .type,
        in: container,
        debugDescription: "unsupported question type \(other)"
      )
    }
  }

  /// Encodes the question with its `type`, leaving out a Noul's criteria
  /// when it has none.
  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(type, forKey: .type)
    switch self {
    case .noul(let instructions, let criteria):
      try container.encode(instructions, forKey: .instructions)
      try container.encodeIfPresent(criteria, forKey: .criteria)
    case .choice(let instructions, let criteria):
      try container.encode(instructions, forKey: .instructions)
      try container.encode(criteria, forKey: .criteria)
    }
  }

  /// Characters of question text: the instructions and every criterion.
  var characterCount: Int {
    switch self {
    case .noul(let instructions, let criteria):
      instructions.count + (criteria.map { $0.yes.count + $0.no.count } ?? 0)
    case .choice(let instructions, let criteria):
      instructions.count + criteria.reduce(0) { $0 + $1.key.count + $1.value.count }
    }
  }
}

/// A System One request body: the state every question is about, and the
/// questions, each under a name its answer comes back under.
public struct JevRequest: Codable, Equatable, Sendable {
  /// The model id, such as `jev-1.14.0`.
  public var model: String
  /// What the questions are about: text read from the screen, as data.
  public var state: JSONValue
  /// The questions, keyed by the name each answer is returned under.
  public var questions: [String: JevQuestion]

  /// Creates a request.
  public init(model: String, state: JSONValue, questions: [String: JevQuestion]) {
    self.model = model
    self.state = state
    self.questions = questions
  }

  /// Characters of text sent, in the state and the questions, for the call
  /// log.
  public var promptCharacterCount: Int {
    JevRequest.characters(in: state) + questions.values.reduce(0) { $0 + $1.characterCount }
  }

  private static func characters(in value: JSONValue) -> Int {
    switch value {
    case .string(let text): text.count
    case .array(let values): values.reduce(0) { $0 + characters(in: $1) }
    case .object(let fields): fields.reduce(0) { $0 + $1.key.count + characters(in: $1.value) }
    case .number, .bool, .null: 0
    }
  }
}

// MARK: - Response

/// A Choice answer: the option picked, how sure Jev is of it, and the
/// probability of every option.
public struct JevChoice: Codable, Equatable, Sendable {
  /// The name of the most probable option.
  public var choice: String
  /// How sure Jev is of the pick, from 0 to 1.
  public var confidence: Double
  /// Each option's probability, keyed by its name, summing to about 1.
  public var probabilities: [String: Double]

  /// Creates a Choice answer.
  public init(choice: String, confidence: Double, probabilities: [String: Double]) {
    self.choice = choice
    self.confidence = confidence
    self.probabilities = probabilities
  }
}

/// One answer, of the same type as the question it answers.
public enum JevAnswer: Codable, Equatable, Sendable {
  /// The probability that a yes-or-no question's answer is yes.
  case noul(Double)
  /// The option a Choice picked.
  case choice(JevChoice)
  /// An answer of a type Athina never asks for, kept by its type so a
  /// response that carries one still decodes and fails the check instead.
  case other(type: String)

  private enum CodingKeys: String, CodingKey {
    case type, noul
  }

  /// Decodes an answer by its `type`.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "noul": self = .noul(try container.decode(Double.self, forKey: .noul))
    case "choice": self = .choice(try JevChoice(from: decoder))
    case let other: self = .other(type: other)
    }
  }

  /// Encodes the answer in the API's shape.
  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .noul(let probability):
      try container.encode("noul", forKey: .type)
      try container.encode(probability, forKey: .noul)
    case .choice(let choice):
      try container.encode("choice", forKey: .type)
      try choice.encode(to: encoder)
    case .other(let type):
      try container.encode(type, forKey: .type)
    }
  }

  /// The answer's type as the API names it.
  public var type: String {
    switch self {
    case .noul: "noul"
    case .choice: "choice"
    case .other(let type): type
    }
  }
}

/// A System One response: an answer under each question's name, the model
/// that answered, and the tokens it read.
public struct JevResponse: Codable, Equatable, Sendable {
  /// The versioned id of the model that answered, which may differ from an
  /// alias the request named.
  public var model: String
  /// The answers, keyed by the question names the request used.
  public var answers: [String: JevAnswer]
  /// The tokens read and written; only input tokens are billed.
  public var usage: Usage

  /// Creates a response.
  public init(model: String, answers: [String: JevAnswer], usage: Usage) {
    self.model = model
    self.answers = answers
    self.usage = usage
  }

  /// The probability of yes for the Noul named `name`, or nil when there is
  /// no such answer.
  public func noul(_ name: String) -> Double? {
    guard case .noul(let probability) = answers[name] else { return nil }
    return probability
  }

  /// The Choice answer named `name`, or nil when there is no such answer.
  public func choice(_ name: String) -> JevChoice? {
    guard case .choice(let choice) = answers[name] else { return nil }
    return choice
  }

  /// Checks that every question in `request` has a usable answer of its own
  /// type, so nothing downstream can mistake a malformed answer for a
  /// judgment.
  ///
  /// A probability must lie in 0...1; a Choice must pick one of the
  /// question's own options, give a probability for exactly those options
  /// summing to 1 within 0.01, and pick the most probable one.
  ///
  /// - Throws: `ClaudeClientError.badResponse` naming the first answer that
  ///   fails.
  public func check(answering request: JevRequest) throws {
    func isProbability(_ value: Double) -> Bool { value.isFinite && (0...1).contains(value) }
    guard usage.inputTokens >= 0, usage.outputTokens >= 0 else {
      throw ClaudeClientError.badResponse("negative token counts")
    }
    for (name, question) in request.questions.sorted(by: { $0.key < $1.key }) {
      guard let answer = answers[name] else {
        throw ClaudeClientError.badResponse("no answer to \(name)")
      }
      switch (question, answer) {
      case (.noul, .noul(let probability)):
        guard isProbability(probability) else {
          throw ClaudeClientError.badResponse("\(name) is not a probability")
        }
      case (.choice(_, let criteria), .choice(let choice)):
        let values = Array(choice.probabilities.values)
        guard Set(choice.probabilities.keys) == Set(criteria.keys),
          criteria[choice.choice] != nil,
          isProbability(choice.confidence),
          values.allSatisfy(isProbability),
          abs(values.reduce(0, +) - 1) <= 0.01,
          (choice.probabilities[choice.choice] ?? 0) >= (values.max() ?? 0)
        else {
          throw ClaudeClientError.badResponse("\(name) is not a choice among its options")
        }
      default:
        throw ClaudeClientError.badResponse(
          "\(name) was answered as \(answer.type), asked as \(question.type)"
        )
      }
    }
  }
}

// MARK: - Client

/// TypeSafe's System One API over URLSession, which Jev answers.
///
/// Requests carry the key only as a bearer token, never in the body, and a
/// redirect is refused, so the key never goes to any host but this one.
public struct JevClient: Sendable {
  /// The only URL a request goes to.
  public static let endpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!
  /// The largest request body sent, in bytes; a larger one is refused before
  /// anything leaves the Mac.
  ///
  /// Triage stays far below it by construction (`PromptBuilder.triageState`),
  /// and it stays well under Jev's own per-request context.
  public static let maxRequestBytes = 64_000
  /// The largest response body read, in bytes; a larger one is a bad
  /// response.
  public static let maxResponseBytes = 65_536

  private let session: URLSession
  private let endpoint: URL

  /// Creates a client that posts to `endpoint` over `session`.
  public init(
    endpoint: URL = JevClient.endpoint,
    session: URLSession = AnthropicClient.makeSession()
  ) {
    self.endpoint = endpoint
    self.session = session
  }

  /// Sorted keys, so the same request always encodes to the same bytes.
  public static let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }()

  /// Posts `request` with `key` as the bearer token and returns the checked
  /// response.
  ///
  /// - Throws: `ClaudeClientError.notSent` for a request over
  ///   `maxRequestBytes`, `.transport` when the request does not complete,
  ///   `.api` for any status but 200 (a refused redirect included), and
  ///   `.badResponse` for a body that does not decode or does not answer
  ///   every question (`JevResponse.check(answering:)`).
  public func send(
    _ request: JevRequest,
    key: String,
    timeout: TimeInterval
  ) async throws -> JevResponse {
    let body = try JevClient.encoder.encode(request)
    guard body.count <= JevClient.maxRequestBytes else {
      throw ClaudeClientError.notSent(
        "the request is \(body.count) bytes, over the \(JevClient.maxRequestBytes) byte limit"
      )
    }
    var urlRequest = URLRequest(url: endpoint)
    urlRequest.httpMethod = "POST"
    urlRequest.timeoutInterval = timeout
    urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
    urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
    urlRequest.httpBody = body

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: urlRequest, delegate: RefuseRedirects())
    } catch {
      throw ClaudeClientError.transport(error.localizedDescription)
    }
    guard let http = response as? HTTPURLResponse else {
      throw ClaudeClientError.badResponse("not an HTTP response")
    }
    return try JevClient.decode(status: http.statusCode, body: data, answering: request)
  }

  /// Maps a status and body to a checked response or a typed error.
  ///
  /// Shared with tests.
  public static func decode(
    status: Int,
    body: Data,
    answering request: JevRequest
  ) throws -> JevResponse {
    guard status == 200 else {
      throw ClaudeClientError.api(
        status: status,
        type: errorType(status: status, body: body),
        message: errorMessage(body)
      )
    }
    guard body.count <= maxResponseBytes else {
      throw ClaudeClientError.badResponse("the response is over \(maxResponseBytes) bytes")
    }
    let response: JevResponse
    do {
      response = try JSONDecoder().decode(JevResponse.self, from: body)
    } catch {
      throw ClaudeClientError.badResponse(String(describing: error))
    }
    try response.check(answering: request)
    return response
  }

  /// The error type for a status, in the names `UserFacing` reads, since
  /// TypeSafe's error bodies carry only a detail.
  static func errorType(status: Int, body: Data) -> String {
    switch status {
    case 400:
      String(decoding: body, as: UTF8.self).contains("max_tokens_exceeded")
        ? "request_too_large" : "invalid_request_error"
    case 401: "authentication_error"
    case 402: "billing_error"
    case 403: "permission_error"
    case 404: "not_found_error"
    case 413: "request_too_large"
    case 415, 422: "invalid_request_error"
    case 429: "rate_limit_error"
    case 529: "overloaded_error"
    case 300..<400: "redirect_refused"
    case 500...: "api_error"
    default: "http_error"
    }
  }

  /// The body's `detail` as one line: its text, or its JSON cut to 200
  /// characters; the body itself, cut, when it has none.
  static func errorMessage(_ body: Data) -> String {
    struct Envelope: Decodable { var detail: JSONValue }
    if let envelope = try? JSONDecoder().decode(Envelope.self, from: body) {
      if case .string(let text) = envelope.detail { return String(text.prefix(200)) }
      if let data = try? encoder.encode(envelope.detail) {
        return String(String(decoding: data, as: UTF8.self).prefix(200))
      }
    }
    let text = String(decoding: body.prefix(200), as: UTF8.self)
    return text.isEmpty ? "empty body" : text
  }
}

/// Refuses every redirect, so the response is the redirect itself and the
/// key is never sent on to another URL.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    nil
  }
}
