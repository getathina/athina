import AthinaCore
import ComposableArchitecture
import Foundation
import OSLog

/// A press of the talk-back key: whether it may listen, the recording and its
/// limit, and what it leaves the toast doing.
///
/// The parent gives it what it cannot see (`Readiness`) and does what it
/// delegates: the notes, the permissions, bringing up the suggestion, what
/// follows a change, and what the transcript does. Typed words start here too
/// and go the way a released key's do. What the parent starts, cancelling and
/// settling a press, it follows up itself by what the state says each leaves
/// (`State.interruption`, `State.isExchange`).
@Reducer
public struct TalkBackFeature {
  /// A recording is cut off after this long in case the release is missed.
  public static let listeningLimit: TimeInterval = 30

  /// What decides whether talking back may begin, as the parent reads it when
  /// the press comes.
  public struct Readiness: Equatable, Sendable {
    /// Whether the person allowed Athina to watch.
    public var consented: Bool
    /// Whether a suggestion is up, or was, to talk back to.
    public var hasSuggestion: Bool
    /// Why speech cannot be understood on this Mac, or nil when it can.
    public var speechUnavailable: String?
    /// What macOS grants.
    public var permissions: PermissionStatus
    /// The permissions macOS has never asked about.
    public var undetermined: Set<Permission>
    /// What Athina is sensing.
    public var sensingMode: SensingMode
    /// Whether Pause was chosen, which holds before the mode it brings arrives.
    public var isPaused: Bool

    /// Creates what one press finds.
    public init(
      consented: Bool,
      hasSuggestion: Bool,
      speechUnavailable: String?,
      permissions: PermissionStatus,
      undetermined: Set<Permission>,
      sensingMode: SensingMode,
      isPaused: Bool
    ) {
      self.consented = consented
      self.hasSuggestion = hasSuggestion
      self.speechUnavailable = speechUnavailable
      self.permissions = permissions
      self.undetermined = undetermined
      self.sensingMode = sensingMode
      self.isPaused = isPaused
    }
  }

  /// How the person talks back.
  public enum Reply: Equatable, Sendable {
    /// Aloud, while the key is held.
    case spoken
    /// In the debug panel's Talk back field.
    case typed(String)
  }

  /// What cancelling cuts short.
  public enum Interruption: Equatable, Sendable {
    /// A press, which settles as one that heard nothing: it came to nothing
    /// unless the toast was talked to before.
    case press(suggestionID: Int64, cameToNothing: Bool)
    /// A press with no toast left to settle: only the hold on new suggestions
    /// ends.
    case hold
    /// A question, which is withdrawn if it still waits its turn.
    case question
  }

  /// What talking back is doing.
  @ObservableState
  public struct State: Equatable {
    /// What push-to-talk is doing.
    public var talkBack = TalkBackState.idle
    /// The toast the person has talked to: a transcript was matched to an
    /// answer or a question was asked.
    ///
    /// A press that heard nothing does not count.
    public var talkedToSuggestionID: Int64?
    /// The suggestion the recording is about.
    public var listeningTo: Suggestion?
    /// Counts the presses that started a recording, so what a press starts
    /// acts on that press alone; its limit and its transcript go by it.
    public var presses = 0
    /// The press whose limit a release or a cancel ends; nil once one has.
    public var cancellableLimit: Int?
    /// The last press whose key came up: each press is released once.
    public var releasedPress = 0
    /// The press whose transcript cancelling ends; nil once it is finished.
    public var cancellableTranscript: Int?

    /// Creates talk-back with nothing in progress.
    public init() {}

    /// Whether typed words may be sent now.
    public func canTalkBackTyped(_ readiness: Readiness) -> Bool {
      readiness.consented && talkBack.acceptsAQuestion && readiness.hasSuggestion
    }

    /// Whether a press that has ended leaves the toast talked to, by
    /// `TalkBackPress`; one that does not came to nothing.
    ///
    /// - Parameters:
    ///   - match: What was heard, or nil for nothing.
    ///   - suggestionID: The toast the press was about.
    /// - Returns: Whether it was an exchange.
    public func isExchange(_ match: TranscriptMatcher.Match?, about suggestionID: Int64) -> Bool {
      TalkBackPress.isExchange(match: match, toastTalkedTo: talkedToSuggestionID == suggestionID)
    }

    /// What cancelling now would cut short, as pausing, withdrawing consent
    /// and taking the toast down do.
    ///
    /// - Parameter suggestionID: The toast that is left, or nil for none.
    /// - Returns: What is cut short, or nil when nothing is in progress.
    public func interruption(about suggestionID: Int64?) -> Interruption? {
      switch talkBack {
      case .idle:
        return nil
      case .waiting, .thinking:
        return .question
      case .listening:
        guard let suggestionID else { return .hold }
        let talkedTo = isExchange(nil, about: suggestionID)
        return .press(suggestionID: suggestionID, cameToNothing: !talkedTo)
      }
    }
  }

  /// What happens to talking back.
  public enum Action: Sendable {
    /// The key went down.
    case pushToTalkPressed(Readiness)
    /// The permissions were read again for the press, as asked.
    case permissionsRefreshed(Readiness)
    /// The key came up.
    case pushToTalkReleased
    /// The debug panel's Talk back field was sent.
    case typedReplySent(String, Readiness)
    /// The suggestion to talk back to is up, as asked, its countdown held.
    case suggestionReady(Suggestion, Reply)

    /// End the exchange: the recording and a transcript still being finished
    /// are dropped.
    case cancel
    /// The transcript or the question moved talking back on.
    case talkBackChanged(TalkBackState)
    /// A press about the suggestion ended; one that did not come to nothing
    /// leaves the toast talked to.
    case pressEnded(suggestionID: Int64, cameToNothing: Bool)
    /// The toast was taken down, which ends its being talked to.
    case toastTakenDown

    /// A recording started.
    case listeningStarted(Suggestion)
    /// No recording could start.
    case listeningFailed(reason: String)
    /// The transcript grew.
    case partialHeard(String)
    /// The recording reached the limit it was waited out for.
    case listeningLimitReached
    /// A released recording's transcript is finished; `press` is the press
    /// it began with.
    case transcriptFinished(String?, about: Suggestion?, press: Int)

    /// What the parent is asked to act on.
    case delegate(Delegate)

    /// What talking back tells its parent.
    @CasePathable
    public enum Delegate: Equatable, Sendable {
      /// Show a note.
      case note(ToastFeature.Note)
      /// Read the permissions again, then send `permissionsRefreshed`.
      case permissionsNeeded
      /// Ask macOS for these.
      case requestPermissions([Permission])
      /// Bring up the suggestion to talk back to and hold its countdown, then
      /// send `suggestionReady`.
      case suggestionNeeded(Reply)
      /// A press moved talking back on.
      case talkBackChanged(from: TalkBackState, to: TalkBackState)
      /// A question waiting its turn gives way to a new one.
      case questionWithdrawn
      /// A released key's transcript, for the parent to act on as the press
      /// it began with.
      case transcribed(String?, about: Suggestion?, press: Int)
      /// Typed words, for the parent to act on as it would a transcript, once
      /// no press has started since (`State.presses`).
      case typed(String, about: Suggestion, press: Int)
    }
  }

  private enum CancelID: Hashable {
    case limit(press: Int)
    case heard
    case transcript(press: Int)
  }

  private static let log = Logger(subsystem: "com.ahcarpenter.athina", category: "app")

  @Dependency(\.athinaClock) var clock
  @Dependency(\.sendReturned) var sendReturned
  @Dependency(\.speech) var speech

  /// Creates the feature.
  public init() {}

  /// What each action changes and the effects it starts.
  ///
  /// The microphone records only while talk-back shows listening: leaving
  /// listening ends a recording that is still capturing.
  public var body: some ReducerOf<Self> {
    Reduce { state, action in
      switch action {
      case .pushToTalkPressed(let readiness):
        return press(state, readiness)

      case .permissionsRefreshed(let readiness):
        return goOnWithPress(readiness)

      case .pushToTalkReleased:
        return release(&state)

      case .typedReplySent(let text, let readiness):
        guard state.canTalkBackTyped(readiness) else { return .none }
        return .send(.delegate(.suggestionNeeded(.typed(text))))

      case .suggestionReady(let suggestion, .spoken):
        return speech.starting(
          { started in
            switch started {
            case .success:
              return .listeningStarted(suggestion)
            case .failure(let error):
              return .listeningFailed(reason: String(describing: error))
            }
          },
          heard: { .partialHeard($0) },
          sendReturned: sendReturned
        )
        .cancellable(id: CancelID.heard, cancelInFlight: true)

      case .suggestionReady(let suggestion, .typed(let text)):
        Self.log.notice("typed talk-back for suggestion \(suggestion.id)")
        return .merge(
          withdrawQuestion(state),
          .send(.delegate(.typed(text, about: suggestion, press: state.presses)))
        )

      case .cancel:
        let transcript = state.cancellableTranscript
        let limit = endLimit(&state)
        state.talkBack = .idle
        state.listeningTo = nil
        state.cancellableTranscript = nil
        return .merge(
          limit,
          transcript.map { .cancel(id: CancelID.transcript(press: $0)) } ?? .none,
          .cancel(id: CancelID.heard),
          speech.cancelling()
        )

      case .talkBackChanged(let talkBack):
        state.talkBack = talkBack
        return .none

      case .pressEnded(let suggestionID, let cameToNothing):
        if !cameToNothing {
          state.talkedToSuggestionID = suggestionID
        }
        return .none

      case .toastTakenDown:
        state.talkedToSuggestionID = nil
        return .none

      case .listeningStarted(let suggestion):
        return listen(&state, to: suggestion)

      case .listeningFailed(let reason):
        Self.log.error("listening failed to start: \(reason, privacy: .public)")
        return note("Could not start listening: \(reason).")

      case .partialHeard(let words):
        guard case .listening = state.talkBack else { return .none }
        return change(&state, to: .listening(partial: words))

      case .listeningLimitReached:
        return release(&state)

      case .transcriptFinished(let text, let suggestion, let press):
        // A newer press has started since: this one's words act on nothing.
        guard press == state.presses else { return .none }
        state.cancellableTranscript = nil
        return .merge(
          .cancel(id: CancelID.heard),
          .send(.delegate(.transcribed(text, about: suggestion, press: press)))
        )

      case .delegate:
        return .none
      }
    }
    .onChange(of: \.isListening) { _, state in
      state.isListening ? .none : speech.endingCapture()
    }
  }

  // MARK: The press

  /// The key went down: what can be decided before the permissions are read
  /// again.
  private func press(_ state: State, _ readiness: Readiness) -> Effect<Action> {
    guard state.talkBack.acceptsAQuestion else { return .none }
    guard readiness.consented else {
      return note(
        """
        Athina is not listening: it is not allowed to watch. Choose Allow Watching in the \
        Athina menu.
        """,
        untilClicked: true
      )
    }
    guard readiness.hasSuggestion else {
      return note("Nothing to reply to yet: Athina has not made a suggestion.")
    }
    if let reason = readiness.speechUnavailable {
      return note(reason)
    }
    return .send(.delegate(.permissionsNeeded))
  }

  /// The rest of the press, on the permissions as they are now.
  private func goOnWithPress(_ readiness: Readiness) -> Effect<Action> {
    let permissions = readiness.permissions
    guard permissions.voiceGranted else {
      let missing = Permission.optional.filter { !permissions.isGranted($0) }
      let asking = missing.contains { readiness.undetermined.contains($0) }
      // The system shows its own request only for a permission it has
      // never asked about; otherwise the answer is in System Settings.
      let explanation = note(
        asking
          ? """
          Athina needs Microphone and Speech Recognition to hear you. Answer the system's \
          request, then hold the shortcut again.
          """
          : """
          Athina needs Microphone and Speech Recognition to hear you. Choose Set Up Talk \
          Back in the Athina menu to allow them.
          """,
        untilClicked: true
      )
      return .merge(.send(.delegate(.requestPermissions(missing))), explanation)
    }
    let mode = readiness.sensingMode
    guard mode.isActive, !readiness.isPaused else {
      // A pause holds from the moment it is asked for, before the mode it
      // brings arrives.
      let sensing = readiness.isPaused ? SensingMode.paused : mode
      let reason =
        sensing == .excluded ? "not watching the app in front" : sensing.label.lowercased()
      return note("Athina is \(reason), so it is not listening.")
    }
    return .send(.delegate(.suggestionNeeded(.spoken)))
  }

  /// A question still waiting its turn is withdrawn; the new one takes its
  /// place.
  private func listen(
    _ state: inout State,
    to suggestion: Suggestion
  ) -> Effect<Action> {
    Self.log.notice("listening for suggestion \(suggestion.id)")
    let withdrawn = withdrawQuestion(state)
    let changed = change(&state, to: .listening(partial: ""))
    state.listeningTo = suggestion
    state.presses += 1
    state.cancellableLimit = state.presses
    return .merge(
      withdrawn,
      changed,
      .mainTask { [clock] send in
        try? await clock.sleep(for: .seconds(Self.listeningLimit))
        // Asked after the wait, which can be over as a release or cancel ends it.
        guard !Task.isCancelled else { return }
        send(.listeningLimitReached)
      }
      .cancellable(id: CancelID.limit(press: state.presses))
    )
  }

  /// The key came up, or the limit was reached: finish the transcript.
  ///
  /// A press is released once: while its transcript is finished, another
  /// release, or the time limit, does nothing to it.
  private func release(_ state: inout State) -> Effect<Action> {
    guard case .listening = state.talkBack, state.releasedPress != state.presses else {
      return .none
    }
    let press = state.presses
    state.releasedPress = press
    let limit = endLimit(&state)
    state.cancellableTranscript = press
    return .merge(
      limit,
      .mainTask { [speech, suggestion = state.listeningTo] send in
        let text = await speech.finish()
        guard !Task.isCancelled else { return }
        send(.transcriptFinished(text, about: suggestion, press: press))
      }
      .cancellable(id: CancelID.transcript(press: press))
    )
  }

  private func endLimit(_ state: inout State) -> Effect<Action> {
    guard let press = state.cancellableLimit else { return .none }
    state.cancellableLimit = nil
    return .cancel(id: CancelID.limit(press: press))
  }

  private func withdrawQuestion(_ state: State) -> Effect<Action> {
    guard case .waiting = state.talkBack else { return .none }
    return .send(.delegate(.questionWithdrawn))
  }

  private func change(_ state: inout State, to talkBack: TalkBackState) -> Effect<Action> {
    let previous = state.talkBack
    state.talkBack = talkBack
    return .send(.delegate(.talkBackChanged(from: previous, to: talkBack)))
  }

  private func note(_ text: String, untilClicked: Bool = false) -> Effect<Action> {
    .send(.delegate(.note(ToastFeature.Note(text, untilClicked: untilClicked))))
  }
}

extension TalkBackFeature.State {
  /// Whether talk-back shows listening, the one state the microphone records
  /// in.
  fileprivate var isListening: Bool {
    if case .listening = talkBack { true } else { false }
  }
}
