import Foundation

/// A `ClaudeClient` that answers from a queue of hand-written responses and
/// records every request, so a test can drive one exact branch of the loop:
/// an error, a refusal, a reply that does not parse, a slow call. Responses are
/// served in the order they were queued, whatever kind of call asks; a
/// Messages call served a TypeSafe answer, or the other way round, fails, so
/// a test that queued them out of order says so. Recorded responses are
/// served by `ReplayClaudeClient` instead.
public actor ScriptedClaudeClient: ClaudeClient {
  /// One Messages call the client received, with everything it was given.
  public struct Sent: Sendable {
    /// The request as the loop built it.
    public var request: MessagesRequest
    /// The identity the call was made with.
    public var call: CallIdentity
    /// The route the call was made by: the backend and, for the API, the key.
    public var route: CallRoute
    /// The call's timeout, in seconds.
    public var timeout: TimeInterval
  }

  /// One TypeSafe call the client received, with everything it was given.
  public struct Judged: Sendable {
    /// The request as the loop built it.
    public var request: JevRequest
    /// The identity the call was made with.
    public var call: CallIdentity
    /// The route the call was made by, with TypeSafe's key.
    public var route: CallRoute
    /// The call's timeout, in seconds.
    public var timeout: TimeInterval
  }

  /// One call the client received, to the provider or to TypeSafe, as the
  /// order of calls and what each carried.
  public struct Call: Sendable {
    /// The call's kind, such as triage or mentor.
    public var kind: String
    /// The text the request carried: a Messages call's text blocks, or every
    /// string in a TypeSafe call's state, one per line.
    public var text: String
  }

  /// One queued answer, to a Messages call or to a TypeSafe one.
  public enum Answer: Sendable {
    /// A Messages response or error.
    case messages(Result<MessagesResponse, ClaudeClientError>)
    /// A TypeSafe response or error.
    case systemOne(Result<JevResponse, ClaudeClientError>)
  }

  private var queue: [Answer]
  /// Every Messages call received so far, oldest first.
  public private(set) var sent: [Sent] = []
  /// Every TypeSafe call received so far, oldest first.
  public private(set) var judged: [Judged] = []
  /// Every call received so far, Messages and TypeSafe together, oldest first.
  public private(set) var calls: [Call] = []
  /// Optional delay per call, to test in-flight behavior.
  public var delay: Duration = .zero
  /// What the delay is waited out on: a test clock holds a call in flight
  /// until the test advances it.
  private let clock: any AthinaClock

  /// Creates a client that serves `responses`, Messages answers, in order.
  ///
  /// `clock` is what a delay is waited out on.
  public init(
    responses: [Result<MessagesResponse, ClaudeClientError>] = [],
    clock: any AthinaClock = SystemClock()
  ) {
    queue = responses.map(Answer.messages)
    self.clock = clock
  }

  /// Queues a Messages response or error to serve after those already
  /// queued.
  public func enqueue(_ response: Result<MessagesResponse, ClaudeClientError>) {
    queue.append(.messages(response))
  }

  /// Queues a TypeSafe response or error to serve after those already
  /// queued.
  public func enqueue(jev response: Result<JevResponse, ClaudeClientError>) {
    queue.append(.systemOne(response))
  }

  /// Queues Jev's answers to triage's questions (`triageAnswers`).
  public func enqueueTriage(
    worthALook: Bool,
    sign: String? = nil,
    contexts: [MentorshipContext] = [],
    placedIn: String? = nil,
    model: String = "scripted-jev",
    usage: Usage = Usage(inputTokens: 1000, outputTokens: 30)
  ) {
    let answers = ScriptedClaudeClient.triageAnswers(
      worthALook: worthALook,
      sign: sign,
      contexts: contexts,
      placedIn: placedIn
    )
    queue.append(.systemOne(.success(JevResponse(model: model, answers: answers, usage: usage))))
  }

  /// Jev's answers to triage's questions, adding up to a verdict of
  /// `worthALook`, the sign named `sign` (the first on that side by default)
  /// and, while `contexts` are declared, the one named `placedIn`, or none of
  /// them when that is nil.
  ///
  /// - Parameters:
  ///   - worthALook: Whether the snapshot is worth a look.
  ///   - sign: The key of the sign to pick, from `MentorPrompts.triageSigns`.
  ///   - contexts: The declared contexts the request asked about; empty when
  ///     it asked about none.
  ///   - placedIn: The name of the context to place the snapshot in.
  /// - Returns: An answer to each triage question, keyed by its name.
  public static func triageAnswers(
    worthALook: Bool,
    sign: String? = nil,
    contexts: [MentorshipContext] = [],
    placedIn: String? = nil
  ) -> [String: JevAnswer] {
    let signs = MentorPrompts.triageSigns
    let picked = sign ?? signs.first { $0.worthALook == worthALook }!.key
    var answers: [String: JevAnswer] = [
      MentorPrompts.TriageQuestionName.worthALook: .noul(worthALook ? 0.92 : 0.08),
      MentorPrompts.TriageQuestionName.sign: choice(signs.map(\.key), picked: picked),
    ]
    if !contexts.isEmpty {
      let none = MentorPrompts.triageNoContextKey(contexts)
      answers[MentorPrompts.TriageQuestionName.context] = choice(
        contexts.map(\.name) + [none],
        picked: placedIn ?? none
      )
    }
    return answers
  }

  /// A choice answer that picks `picked` with 0.9 of the probability and
  /// spreads the rest over the other options.
  private static func choice(_ options: [String], picked: String) -> JevAnswer {
    let rest = 0.1 / Double(max(options.count - 1, 1))
    return .choice(
      JevChoice(
        choice: picked,
        confidence: 0.9,
        probabilities: Dictionary(
          options.map { ($0, $0 == picked ? 0.9 : rest) },
          uniquingKeysWith: { first, _ in first }
        )
      )
    )
  }

  /// Queues a successful response whose text is `json`, as a reply that ended
  /// normally.
  ///
  /// - Parameters:
  ///   - json: The response text.
  ///   - model: The model id the response names.
  ///   - usage: The token counts it reports.
  public func enqueue(
    json: String,
    model: String = "scripted",
    usage: Usage = Usage(inputTokens: 100, outputTokens: 20)
  ) {
    queue.append(
      .messages(
        .success(
          MessagesResponse(
            id: "msg_\(queue.count)",
            model: model,
            stopReason: "end_turn",
            content: [ResponseBlock(type: "text", text: json)],
            usage: usage
          )
        )
      )
    )
  }

  /// Sets how long each later call waits before it is answered.
  public func setDelay(_ delay: Duration) {
    self.delay = delay
  }

  /// Records the call, waits out `delay`, and serves the next queued answer.
  ///
  /// - Throws: The queued error, or a transport error when nothing is queued
  ///   or the next answer is a TypeSafe one.
  public func send(
    _ request: MessagesRequest,
    call: CallIdentity,
    route: CallRoute,
    timeout: TimeInterval
  ) async throws -> MessagesResponse {
    sent.append(Sent(request: request, call: call, route: route, timeout: timeout))
    let text = request.messages.flatMap(\.content).compactMap { block -> String? in
      guard case .text(let text) = block else { return nil }
      return text
    }
    calls.append(Call(kind: call.kind, text: text.joined(separator: "\n")))
    switch try await nextAnswer() {
    case .messages(let result): return try result.get()
    case .systemOne:
      throw ClaudeClientError.transport("scripted client has a TypeSafe answer queued next")
    }
  }

  /// Records the call, waits out `delay`, and serves the next queued answer.
  ///
  /// - Throws: The queued error, or a transport error when nothing is queued
  ///   or the next answer is a Messages one.
  public func judge(
    _ request: JevRequest,
    call: CallIdentity,
    route: CallRoute,
    timeout: TimeInterval
  ) async throws -> JevResponse {
    judged.append(Judged(request: request, call: call, route: route, timeout: timeout))
    calls.append(
      Call(
        kind: call.kind,
        text: ScriptedClaudeClient.strings(in: request.state).joined(separator: "\n")
      )
    )
    switch try await nextAnswer() {
    case .systemOne(let result): return try result.get()
    case .messages:
      throw ClaudeClientError.transport("scripted client has a Messages answer queued next")
    }
  }

  /// Every string in `value`, in a stable order.
  private static func strings(in value: JSONValue) -> [String] {
    switch value {
    case .string(let text): [text]
    case .array(let items): items.flatMap(strings(in:))
    case .object(let fields): fields.keys.sorted().flatMap { strings(in: fields[$0]!) }
    case .number, .bool, .null: []
    }
  }

  private func nextAnswer() async throws -> Answer {
    if delay > .zero {
      try? await clock.sleep(for: delay)
    }
    guard !queue.isEmpty else {
      throw ClaudeClientError.transport("scripted client has no response queued")
    }
    return queue.removeFirst()
  }
}
