import Foundation
import Testing

@testable import AthinaCore

/// Answers a URLSession's requests for the Jev tests alone, so they never
/// share an answer with another suite's stub, and keeps each request as it
/// would have gone out.
final class JevStubURLProtocol: URLProtocol, @unchecked Sendable {
  struct Captured: Sendable {
    var url: URL?
    var headers: [String: String]
    var body: Data
  }

  /// What every request is answered with: a status and body, or a redirect
  /// to a URL.
  enum Answer {
    case reply(Int, Data)
    case redirect(to: URL)
  }

  nonisolated(unsafe) private static var answer = Answer.reply(200, Data())
  nonisolated(unsafe) private static var captured: [Captured] = []
  private static let lock = NSLock()

  /// A session whose every request this protocol answers with `answer`.
  static func session(_ answer: Answer) -> URLSession {
    lock.withLock {
      self.answer = answer
      captured = []
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [JevStubURLProtocol.self]
    return URLSession(configuration: configuration)
  }

  /// A session answering every request with `status` and `body`.
  static func session(answering status: Int, body: Data) -> URLSession {
    session(.reply(status, body))
  }

  /// Every request answered since the last `session(_:)`.
  static var requests: [Captured] { lock.withLock { captured } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    var body = request.httpBody ?? Data()
    if body.isEmpty, let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 65536)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        guard count > 0 else { break }
        body.append(contentsOf: buffer[0..<count])
      }
      stream.close()
    }
    let answer = JevStubURLProtocol.lock.withLock {
      JevStubURLProtocol.captured.append(
        Captured(url: request.url, headers: request.allHTTPHeaderFields ?? [:], body: body)
      )
      return JevStubURLProtocol.answer
    }
    switch answer {
    case .reply(let status, let reply):
      let response = HTTPURLResponse(
        url: request.url!,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: ["content-type": "application/json"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: reply)
      client?.urlProtocolDidFinishLoading(self)
    case .redirect(let target):
      let response = HTTPURLResponse(
        url: request.url!,
        statusCode: 307,
        httpVersion: "HTTP/1.1",
        headerFields: ["location": target.absoluteString]
      )!
      var next = request
      next.url = target
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data())
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

/// Triage on Jev, TypeSafe's decision model: the request it sends, how
/// answers are checked, and the verdict they add up to.
///
/// Nothing here reaches the network: requests go to a stubbed transport.
@Suite(.serialized, .timeLimit(.minutes(1))) struct JevTests {
  private static let key = "ts-test-key-0123456789abcdef"
  private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

  private var contexts: [MentorshipContext] {
    [
      MentorshipContext(name: "shell scripting", detail: "bash and zsh scripts"),
      MentorshipContext(name: "writing"),
    ]
  }

  private func request(contexts: [MentorshipContext] = []) -> JevRequest {
    JevRequest(
      model: ModelCatalog.jev.id,
      state: PromptBuilder.triageState(
        observation: Fixtures.observation(at: t0, text: "rm -rf $BUILD_ROOT/*"),
        recentEvents: [],
        now: t0
      ),
      questions: MentorPrompts.triageQuestions(contexts: contexts)
    )
  }

  /// A choice answer over `options` with `picked` at `probability` and the
  /// rest spread evenly.
  private static func choice(
    _ options: [String],
    picked: String,
    probability: Double
  ) -> JSONValue {
    let rest = (1 - probability) / Double(max(options.count - 1, 1))
    var probabilities: [String: JSONValue] = [:]
    for option in options {
      probabilities[option] = .number(option == picked ? probability : rest)
    }
    return [
      "type": "choice",
      "choice": .string(picked),
      "confidence": .number(probability),
      "probabilities": .object(probabilities),
    ]
  }

  private static var signKeys: [String] { MentorPrompts.triageSigns.map(\.key) }

  /// A response body answering the triage questions.
  private static func body(
    yes: Double,
    sign: String,
    signProbability: Double = 0.8,
    context: (options: [String], picked: String, probability: Double)? = nil,
    model: String = "jev-1.14.0"
  ) throws -> Data {
    var answers: [String: JSONValue] = [
      "worth_a_look": ["type": "noul", "noul": .number(yes)],
      "sign": choice(signKeys, picked: sign, probability: signProbability),
    ]
    if let context {
      answers["context"] = choice(
        context.options,
        picked: context.picked,
        probability: context.probability
      )
    }
    let value: JSONValue = [
      "model": .string(model),
      "answers": .object(answers),
      "usage": ["input_tokens": 1200, "output_tokens": 30],
    ]
    return try JSONEncoder().encode(value)
  }

  private func response(_ body: Data, answering request: JevRequest) throws -> JevResponse {
    try JevClient.decode(status: 200, body: body, answering: request)
  }

  // MARK: The request

  @Test func theRequestGoesToTypeSafeWithTheKeyOnlyAsABearerToken() async throws {
    let request = request()
    let session = JevStubURLProtocol.session(
      answering: 200,
      body: try Self.body(yes: 0.9, sign: "risky_step")
    )
    let response = try await JevClient(session: session).send(
      request,
      key: Self.key,
      timeout: 5
    )
    #expect(response.model == "jev-1.14.0")
    #expect(response.usage.inputTokens == 1200)

    let sent = try #require(JevStubURLProtocol.requests.first)
    #expect(JevStubURLProtocol.requests.count == 1)
    #expect(sent.url == URL(string: "https://api.typesafe.ai/v1/systemone"))
    #expect(sent.headers["Authorization"] == "Bearer \(Self.key)")
    #expect(sent.headers["Content-Type"] == "application/json")
    let text = String(decoding: sent.body, as: UTF8.self)
    #expect(!text.contains(Self.key))

    let json = try JSONDecoder().decode(JSONValue.self, from: sent.body)
    guard case .object(let fields) = json, case .object(let questions)? = fields["questions"],
      case .object(let worth)? = questions["worth_a_look"],
      case .object(let criteria)? = worth["criteria"],
      case .object(let sign)? = questions["sign"],
      case .object(let options)? = sign["criteria"]
    else {
      Issue.record("the request is not in the System One shape: \(text)")
      return
    }
    #expect(fields["model"] == "jev-1.14.0")
    #expect(Set(fields.keys) == ["model", "state", "questions"])
    #expect(Set(questions.keys) == ["worth_a_look", "sign"])
    #expect(worth["type"] == "noul")
    #expect(Set(criteria.keys) == ["true", "false"])
    #expect(sign["type"] == "choice")
    #expect(Set(options.keys) == Set(Self.signKeys))
    // The same request always encodes to the same bytes.
    #expect(try JevClient.encoder.encode(request) == sent.body)
  }

  @Test func theStateNamesWhatTheQuestionsPointAt() throws {
    let observation = Fixtures.observation(
      at: t0,
      app: "Terminal",
      bundleID: "com.apple.Terminal",
      window: "build.sh",
      text: String(repeating: "x", count: PromptBuilder.triageTextLimit + 10)
    )
    let state = PromptBuilder.triageState(observation: observation, recentEvents: [], now: t0)
    guard case .object(let fields) = state else {
      Issue.record("the state is not an object")
      return
    }
    #expect(fields["app"] == "Terminal (com.apple.Terminal)")
    #expect(fields["window"] == "build.sh")
    #expect(fields["standing_understanding"] == "none yet, so judge this snapshot on its own")
    #expect(fields["focused_element"] == .string(observation.focus.summary))
    guard case .string(let screen)? = fields["screen_text"] else {
      Issue.record("no screen text")
      return
    }
    #expect(screen.count == PromptBuilder.triageTextLimit)
    #expect(fields["screen_text_note"] != nil)

    let short = PromptBuilder.triageState(
      observation: Fixtures.observation(at: t0),
      recentEvents: [],
      now: t0
    )
    guard case .object(let shortFields) = short else { return }
    #expect(shortFields["screen_text_note"] == nil)
    // Every field a question names is in the state.
    for field in ["screen_text", "focused_element", "recent_events", "standing_understanding"] {
      #expect(shortFields[field] != nil, "missing \(field)")
    }
  }

  @Test func theContextQuestionIsAskedOnlyWhileContextsAreEnforced() {
    #expect(MentorPrompts.triageQuestions(contexts: []).keys.sorted() == ["sign", "worth_a_look"])
    let questions = MentorPrompts.triageQuestions(contexts: contexts)
    #expect(questions.keys.sorted() == ["context", "sign", "worth_a_look"])
    guard case .choice(_, let criteria)? = questions["context"] else {
      Issue.record("the context question is not a choice")
      return
    }
    #expect(
      Set(criteria.keys) == ["shell scripting", "writing", "none of these"]
    )
    #expect(criteria["shell scripting"] == "bash and zsh scripts")
    #expect(criteria["writing"] == "writing")
  }

  @Test func theNoneOptionNeverTakesADeclaredName() {
    let taken = [
      MentorshipContext(name: "None of These"),
      MentorshipContext(name: "none of the above"),
    ]
    let key = MentorPrompts.triageNoContextKey(taken)
    #expect(!taken.contains { $0.name.lowercased() == key.lowercased() })
    guard case .choice(_, let criteria) = MentorPrompts.triageContextQuestion(taken) else {
      Issue.record("the context question is not a choice")
      return
    }
    #expect(criteria.count == 3)
  }

  @Test func everySignIsNamedOnceAndBothSidesHaveOne() {
    let keys = MentorPrompts.triageSigns.map(\.key)
    #expect(Set(keys).count == keys.count)
    #expect(MentorPrompts.triageSigns.contains { $0.worthALook })
    #expect(MentorPrompts.triageSigns.contains { !$0.worthALook })
    for sign in MentorPrompts.triageSigns {
      #expect(!sign.phrase.isEmpty && !sign.criterion.isEmpty)
    }
  }

  @Test func anOversizeRequestIsNeverSent() async throws {
    var request = request()
    request.state = .string(String(repeating: "a", count: JevClient.maxRequestBytes))
    let session = JevStubURLProtocol.session(
      answering: 200,
      body: try Self.body(yes: 0.9, sign: "risky_step")
    )
    await #expect(throws: ClaudeClientError.self) {
      _ = try await JevClient(session: session).send(request, key: Self.key, timeout: 5)
    }
    #expect(JevStubURLProtocol.requests.isEmpty)
  }

  @Test func aRedirectIsRefusedAndTheKeyGoesNowhereElse() async throws {
    let session = JevStubURLProtocol.session(
      .redirect(to: URL(string: "https://elsewhere.example/v1/systemone")!)
    )
    do {
      _ = try await JevClient(session: session).send(request(), key: Self.key, timeout: 5)
      Issue.record("a redirect was followed")
    } catch let error as ClaudeClientError {
      guard case .api(let status, let type, _) = error else {
        Issue.record("unexpected error \(error)")
        return
      }
      #expect(status == 307)
      #expect(type == "redirect_refused")
    }
    #expect(JevStubURLProtocol.requests.map(\.url?.host) == ["api.typesafe.ai"])
  }

  // MARK: Errors are never a judgment

  @Test func errorStatusesCarryTypeSafesDetail() throws {
    let request = request()
    func error(_ status: Int, _ body: String) -> ClaudeClientError? {
      do {
        _ = try JevClient.decode(status: status, body: Data(body.utf8), answering: request)
        return nil
      } catch {
        return error as? ClaudeClientError
      }
    }
    #expect(
      error(401, #"{"detail": "Invalid API key"}"#)
        == .api(status: 401, type: "authentication_error", message: "Invalid API key")
    )
    #expect(
      error(402, #"{"detail": "Payment required"}"#)
        == .api(status: 402, type: "billing_error", message: "Payment required")
    )
    #expect(
      error(429, "") == .api(status: 429, type: "rate_limit_error", message: "empty body")
    )
    #expect(
      error(529, #"{"detail": "Overloaded"}"#)
        == .api(status: 529, type: "overloaded_error", message: "Overloaded")
    )
    #expect(
      error(400, #"{"detail": {"code": "max_tokens_exceeded"}}"#)
        == .api(
          status: 400,
          type: "request_too_large",
          message: #"{"code":"max_tokens_exceeded"}"#
        )
    )
    #expect(
      error(422, #"{"detail": [{"loc": ["body", "state"], "msg": "Field required"}]}"#)
        == .api(
          status: 422,
          type: "invalid_request_error",
          message: #"[{"loc":["body","state"],"msg":"Field required"}]"#
        )
    )
  }

  @Test func aMalformedAnswerIsABadResponseNeverAVerdict() throws {
    let request = request()
    func rejects(_ answers: JSONValue) throws -> Bool {
      let value: JSONValue = [
        "model": "jev-1.14.0",
        "answers": answers,
        "usage": ["input_tokens": 10, "output_tokens": 1],
      ]
      do {
        _ = try JevClient.decode(
          status: 200,
          body: try JSONEncoder().encode(value),
          answering: request
        )
        return false
      } catch ClaudeClientError.badResponse {
        return true
      }
    }
    let sign = Self.choice(Self.signKeys, picked: "routine", probability: 0.7)
    // A question with no answer.
    #expect(try rejects(["sign": sign]))
    // A yes outside 0...1.
    #expect(try rejects(["worth_a_look": ["type": "noul", "noul": 1.5], "sign": sign]))
    // An answer of the wrong type.
    #expect(try rejects(["worth_a_look": sign, "sign": sign]))
    // A pick that is not one of the options.
    #expect(
      try rejects([
        "worth_a_look": ["type": "noul", "noul": 0.2],
        "sign": Self.choice(Self.signKeys + ["made_up"], picked: "made_up", probability: 0.9),
      ])
    )
    // Probabilities that do not add up.
    guard case .object(var lopsided) = sign else { return }
    lopsided["probabilities"] = .object(
      Dictionary(uniqueKeysWithValues: Self.signKeys.map { ($0, JSONValue.number(0.5)) })
    )
    #expect(
      try rejects(["worth_a_look": ["type": "noul", "noul": 0.2], "sign": .object(lopsided)])
    )
    // A pick that is not the most probable option.
    guard case .object(var misnamed) = sign else { return }
    misnamed["choice"] = "consuming"
    #expect(
      try rejects(["worth_a_look": ["type": "noul", "noul": 0.2], "sign": .object(misnamed)])
    )
    // A response that is not JSON at all.
    #expect(throws: ClaudeClientError.self) {
      _ = try JevClient.decode(status: 200, body: Data("<html>".utf8), answering: request)
    }
  }

  @Test func aCreditErrorTellsThePersonToAddCredit() {
    let sentence = UserFacing.sentence(
      for: .api(status: 402, type: "billing_error", message: "Payment required"),
      provider: .anthropic
    )
    #expect(sentence.contains("run out of credit"))
  }

  // MARK: The verdict

  @Test func worthALookOnlyAtTheThresholdAndTheReasonAgreesWithTheVerdict() throws {
    let request = request()
    let yes = try #require(
      TriageVerdict(
        jev: try response(Self.body(yes: 0.84, sign: "error_or_warning"), answering: request),
        contexts: []
      )
    )
    #expect(yes.worthALook)
    #expect(yes.reason == "an error, warning or failing check (84% worth a look)")
    #expect(yes.context == nil)

    let below = try #require(
      TriageVerdict(
        jev: try response(
          Self.body(yes: MentorPrompts.worthALookThreshold - 0.01, sign: "consuming"),
          answering: request
        ),
        contexts: []
      )
    )
    #expect(!below.worthALook)
    #expect(below.reason == "reading, watching or browsing (69% worth a look)")

    // The pick disagrees with the yes-or-no answer: the reason names the
    // most probable sign on the side that decided instead.
    let disagreeing = try #require(
      TriageVerdict(
        jev: try response(Self.body(yes: 0.1, sign: "risky_step"), answering: request),
        contexts: []
      )
    )
    #expect(!disagreeing.worthALook)
    #expect(
      MentorPrompts.triageSigns.contains {
        !$0.worthALook && disagreeing.reason.hasPrefix($0.phrase)
      }
    )
  }

  @Test func aContextCountsOnlyWhenJevIsSureOfIt() throws {
    let request = request(contexts: contexts)
    let options = ["shell scripting", "writing", "none of these"]
    func placed(_ picked: String, _ probability: Double) throws -> String? {
      let verdict = try #require(
        TriageVerdict(
          jev: try response(
            Self.body(
              yes: 0.9,
              sign: "risky_step",
              context: (options, picked, probability)
            ),
            answering: request
          ),
          contexts: contexts
        )
      )
      return verdict.context
    }
    #expect(try placed("shell scripting", 0.9) == "shell scripting")
    #expect(try placed("shell scripting", MentorPrompts.contextThreshold - 0.05) == nil)
    #expect(try placed("none of these", 0.95) == nil)

    let verdict = try #require(
      TriageVerdict(
        jev: try response(
          Self.body(yes: 0.9, sign: "risky_step", context: (options, "writing", 0.8)),
          answering: request
        ),
        contexts: contexts
      )
    )
    #expect(
      ContextRules.placement(triage: verdict, contexts: contexts).isOutside == false
    )
  }

  @Test func aVerdictNeedsEveryAnswerItReads() throws {
    let noContext = try response(Self.body(yes: 0.9, sign: "risky_step"), answering: request())
    // Asked without contexts, the answers say nothing about where it belongs.
    #expect(TriageVerdict(jev: noContext, contexts: contexts) == nil)
    var missing = noContext
    missing.answers["sign"] = nil
    #expect(TriageVerdict(jev: missing, contexts: []) == nil)
  }

  @Test func aResponseRoundTripsThroughItsEncoding() throws {
    let request = request(contexts: contexts)
    let decoded = try response(
      Self.body(
        yes: 0.3,
        sign: "routine",
        context: (["shell scripting", "writing", "none of these"], "writing", 0.7)
      ),
      answering: request
    )
    let again = try JSONDecoder().decode(
      JevResponse.self,
      from: JSONEncoder().encode(decoded)
    )
    #expect(again == decoded)
    let requestAgain = try JSONDecoder().decode(
      JevRequest.self,
      from: JevClient.encoder.encode(request)
    )
    #expect(requestAgain == request)
  }
}
