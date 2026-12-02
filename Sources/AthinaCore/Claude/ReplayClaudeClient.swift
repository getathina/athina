import Foundation

/// Answers calls from recorded fixtures with no network at all. Behind
/// `Athina --replay <dir>` and the loop tests that run against the committed
/// fixture set.
///
/// A call is matched on its kind and its API (a Messages call or a TypeSafe
/// one), never on its bytes, because the screen text in a request differs on
/// every run. The fixtures of a kind and API are served in order and then
/// from the start again, so a long session keeps working and the same calls
/// always get the same answers. A fixture recorded with a
/// different prompt version than the call's is stale: it is refused, naming
/// the fixture and both versions, unless stale fixtures were allowed.
public actor ReplayClaudeClient: ClaudeClient {
  /// One fixture and the name it is reported under.
  public struct Entry: Equatable, Sendable {
    /// The fixture's file name, which `served` records and a stale refusal
    /// names.
    public var name: String
    /// The recorded call.
    public var fixture: CallFixture

    /// Creates an entry.
    public init(name: String, fixture: CallFixture) {
      self.name = name
      self.fixture = fixture
    }
  }

  /// Whether a replayed call takes as long as the recorded one did.
  ///
  /// The raw values are what `--replay-latency` takes (`ReplayLatencyMode`).
  public enum Latency: String, CaseIterable, Equatable, Sendable {
    /// Answer at once, for tests and scripted checks.
    case immediate
    /// Wait the recorded latency (never past the call's timeout), so the
    /// app's in-flight states look the way they do live.
    case recorded
  }

  /// One call that was answered or refused, as tests read it.
  public struct Served: Equatable, Sendable {
    /// The identity the call was made with.
    public var call: CallIdentity
    /// A Messages call's request as the loop built it; nil for a TypeSafe
    /// call.
    public var request: MessagesRequest?
    /// A TypeSafe call's request as the loop built it; nil for a Messages
    /// call.
    public var jevRequest: JevRequest?
    /// The fixture that answered or was refused; nil when none of the kind exists.
    public var fixtureName: String?
  }

  /// Every fixture loaded, in file-name order, which is the order each kind is
  /// served in.
  public nonisolated let entries: [Entry]
  /// Whether a stale fixture is served rather than refused.
  public nonisolated let allowStale: Bool
  /// Whether an answer comes at once or after the recorded latency.
  public nonisolated let latency: Latency
  /// Set when the fixtures could not be loaded: every call is refused with it.
  public nonisolated let unavailableReason: String?
  /// What a recorded latency is waited out on, so a replay on a faster
  /// clock answers faster too.
  private let clock: any AthinaClock
  private var nextIndex: [String: Int] = [:]
  /// How many of the newest calls `served` keeps.
  ///
  /// Each holds the whole request, a mentor call's screenshot included, so a
  /// long replay keeps only the newest rather than growing for as long as it
  /// runs.
  public static let servedLimit = 64
  /// The newest calls answered or refused, oldest first.
  ///
  /// It is a window of at most `servedLimit` calls, so count calls with
  /// `servedCount`, which keeps rising past it.
  public private(set) var served: [Served] = []
  /// How many calls have been answered or refused so far, of every kind,
  /// including those that have left `served`.
  public private(set) var servedCount = 0

  /// Creates a client that serves `entries`.
  ///
  /// `clock` is what a recorded latency is waited out on.
  public init(
    entries: [Entry],
    allowStale: Bool = false,
    latency: Latency = .immediate,
    clock: any AthinaClock = SystemClock()
  ) {
    self.entries = entries
    self.allowStale = allowStale
    self.latency = latency
    self.clock = clock
    unavailableReason = nil
  }

  private init(unavailable reason: String) {
    entries = []
    allowStale = false
    latency = .immediate
    clock = SystemClock()
    unavailableReason = reason
  }

  /// A client that refuses every call with `reason`, for a replay that could
  /// not start.
  ///
  /// It still never touches the network.
  public static func unavailable(_ reason: String) -> ReplayClaudeClient {
    ReplayClaudeClient(unavailable: reason)
  }

  /// Loads every fixture in `directory`.
  ///
  /// Throws when the directory or a fixture cannot be read, or when there is
  /// nothing to replay.
  public static func load(
    from directory: URL,
    allowStale: Bool = false,
    latency: Latency = .immediate,
    clock: any AthinaClock = SystemClock()
  ) throws -> ReplayClaudeClient {
    let loaded = try CallFixtureFiles.load(from: directory)
    guard !loaded.isEmpty else { throw ReplayLoadError.empty(directory.path) }
    return ReplayClaudeClient(
      entries: loaded.map { Entry(name: $0.name, fixture: $0.fixture) },
      allowStale: allowStale,
      latency: latency,
      clock: clock
    )
  }

  /// Always true: a replayed call reaches no network, needs no key, and is not
  /// billed.
  public nonisolated var isReplay: Bool { true }

  /// Answers a Messages call with the next Messages fixture of its kind, in
  /// turn.
  ///
  /// When `latency` is `.recorded` it first waits the recorded latency, never
  /// past `timeout`. A recorded error is thrown as it was recorded.
  ///
  /// - Throws: `ClaudeClientError.replay` when the client is unavailable, when
  ///   no fixture of the call's kind exists, or when the fixture is stale and
  ///   stale fixtures are not allowed.
  public func send(
    _ request: MessagesRequest,
    call: CallIdentity,
    route: CallRoute,
    timeout: TimeInterval
  ) async throws -> MessagesResponse {
    let entry = try await next(
      for: call,
      systemOne: false,
      timeout: timeout,
      served: Served(call: call, request: request)
    )
    guard let result = entry.fixture.result else {
      throw ClaudeClientError.replay("fixture \(entry.name) is not a Messages call")
    }
    return try result.get()
  }

  /// Answers a TypeSafe call with the next TypeSafe fixture of its kind, in
  /// turn, as `send` does.
  public func judge(
    _ request: JevRequest,
    call: CallIdentity,
    route: CallRoute,
    timeout: TimeInterval
  ) async throws -> JevResponse {
    let entry = try await next(
      for: call,
      systemOne: true,
      timeout: timeout,
      served: Served(call: call, jevRequest: request)
    )
    guard let result = entry.fixture.jevResult else {
      throw ClaudeClientError.replay("fixture \(entry.name) is not a TypeSafe call")
    }
    return try result.get()
  }

  /// The next fixture of the call's kind and API, after the recorded
  /// latency when that is waited out; `pending` is recorded with its name.
  private func next(
    for call: CallIdentity,
    systemOne: Bool,
    timeout: TimeInterval,
    served pending: Served
  ) async throws -> Entry {
    var pending = pending
    if let unavailableReason {
      record(pending)
      throw ClaudeClientError.replay(unavailableReason)
    }
    let candidates = entries.filter {
      $0.fixture.identity.kind == call.kind && $0.fixture.isSystemOne == systemOne
    }
    guard !candidates.isEmpty else {
      record(pending)
      throw ClaudeClientError.replay(
        "no recorded \(call.kind) call\(systemOne ? " to TypeSafe" : "") to replay"
      )
    }
    let slot = systemOne ? "\(call.kind)/\(CallFixture.systemOneAPI)" : call.kind
    let index = nextIndex[slot, default: 0] % candidates.count
    nextIndex[slot] = index + 1
    let entry = candidates[index]
    pending.fixtureName = entry.name
    record(pending)
    let recordedVersion = entry.fixture.identity.promptVersion
    if recordedVersion != call.promptVersion, !allowStale {
      throw ClaudeClientError.replay(
        ReplayClaudeClient.staleMessage(
          fixture: entry.name,
          recorded: recordedVersion,
          current: call.promptVersion
        )
      )
    }
    if latency == .recorded, entry.fixture.latency > 0 {
      try await clock.sleep(for: .seconds(min(entry.fixture.latency, timeout)))
    }
    return entry
  }

  private func record(_ entry: Served) {
    servedCount += 1
    served.append(entry)
    if served.count > Self.servedLimit {
      served.removeFirst(served.count - Self.servedLimit)
    }
  }

  /// Returns the refusal for a stale fixture.
  ///
  /// - Parameters:
  ///   - fixture: The fixture's file name.
  ///   - recorded: The prompt version it was recorded with.
  ///   - current: The current prompt version.
  /// - Returns: A message naming the fixture and both prompt versions, and
  ///   saying how to record it again or replay it anyway.
  public static func staleMessage(fixture: String, recorded: Int, current: Int) -> String {
    """
    fixture \(fixture) is stale: recorded with prompt version \(recorded), the current \
    prompt version is \(current). Record it again live with make record SPEND=1, for the committed \
    fixtures in the same change that bumped the version. To replay it anyway while iterating \
    on prompts locally, use \(ModelClientMode.allowStaleFlag) (make run ALLOW_STALE=1).
    """
  }

  /// What the loaded set holds, for the menu and the debug panel.
  public nonisolated func summary(directory: URL, promptVersion: Int) -> ReplaySummary {
    var counts: [String: Int] = [:]
    var staleVersions = Set<Int>()
    var staleCount = 0
    for entry in entries {
      counts[entry.fixture.identity.kind, default: 0] += 1
      if entry.fixture.identity.promptVersion != promptVersion {
        staleCount += 1
        staleVersions.insert(entry.fixture.identity.promptVersion)
      }
    }
    return ReplaySummary(
      directory: directory,
      countsByKind: counts,
      staleCount: staleCount,
      staleVersions: staleVersions.sorted(),
      promptVersion: promptVersion,
      allowStale: allowStale,
      unavailableReason: unavailableReason
    )
  }
}

/// What a replay is serving from, as the app shows it.
public struct ReplaySummary: Equatable, Sendable {
  /// The directory the fixtures were loaded from.
  public var directory: URL
  /// How many fixtures there are of each call kind, keyed by kind.
  public var countsByKind: [String: Int]
  /// How many fixtures were recorded with a prompt version other than
  /// `promptVersion`.
  public var staleCount: Int
  /// The prompt versions the stale fixtures were recorded with, ascending.
  public var staleVersions: [Int]
  /// The current prompt version, which each fixture is compared against.
  public var promptVersion: Int
  /// Whether stale fixtures are served rather than refused.
  public var allowStale: Bool
  /// Why nothing can be replayed, when that is the case.
  public var unavailableReason: String?

  /// Creates a summary.
  public init(
    directory: URL,
    countsByKind: [String: Int],
    staleCount: Int = 0,
    staleVersions: [Int] = [],
    promptVersion: Int,
    allowStale: Bool = false,
    unavailableReason: String? = nil
  ) {
    self.directory = directory
    self.countsByKind = countsByKind
    self.staleCount = staleCount
    self.staleVersions = staleVersions
    self.promptVersion = promptVersion
    self.allowStale = allowStale
    self.unavailableReason = unavailableReason
  }

  /// How many fixtures there are, of every kind.
  public var total: Int { countsByKind.values.reduce(0, +) }

  /// Kinds in the loop's tier order, then any others by name, with counts:
  /// "4 triage, 3 mentor, 1 test".
  public var kindsDescription: String {
    let known = ModelTier.allCases.map(\.rawValue)
    let ordered = countsByKind.keys.sorted { lhs, rhs in
      switch (known.firstIndex(of: lhs), known.firstIndex(of: rhs)) {
      case (let l?, let r?): l < r
      case (.some, nil): true
      case (nil, .some): false
      case (nil, nil): lhs < rhs
      }
    }
    return ordered.map { "\(countsByKind[$0] ?? 0) \($0)" }.joined(separator: ", ")
  }
}
