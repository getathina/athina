import AthinaCore
import AthinaFeatures
import ComposableArchitecture
import Foundation
import Testing

extension StoreTests {
  /// A press of the talk-back key on the test clock, over speech that is only
  /// a fake: what it decides, what it delegates, and when it listens and stops.
  @MainActor
  @Suite(.timeLimit(.minutes(1)))
  struct TalkBackFeatureTests {
    /// Speech that opens no microphone: a test says what is heard and when the
    /// transcript is finished.
    @MainActor
    private final class FakeSpeech {
      enum Call: Equatable {
        case start
        case finish
        case cancel
      }

      struct Failure: Error, CustomStringConvertible {
        let description = "no microphone input is available"
      }

      private(set) var calls: [Call] = []
      var fails = false
      private var recording = false
      private var heard: (@MainActor @Sendable (String) -> Void)?
      private var transcript: CheckedContinuation<String?, Never>?

      var client: SpeechClient {
        SpeechClient(
          start: { heard in try self.start(heard) },
          finish: { await self.finish() },
          cancel: { self.cancel() },
          isCapturing: { self.recording }
        )
      }

      func hears(_ words: String) {
        heard?(words)
      }

      /// The transcript is finished, its audio long ended.
      func finishes(with words: String?) {
        recording = false
        transcript?.resume(returning: words)
        transcript = nil
      }

      private func start(_ heard: @escaping @MainActor @Sendable (String) -> Void) throws {
        calls.append(.start)
        if fails { throw Failure() }
        recording = true
        self.heard = heard
      }

      private func finish() async -> String? {
        calls.append(.finish)
        guard recording else { return nil }
        return await withCheckedContinuation { transcript = $0 }
      }

      private func cancel() {
        calls.append(.cancel)
        recording = false
        finishes(with: nil)
      }
    }

    /// Talk-back under a parent, as the app's root has it.
    @Reducer
    struct Root {
      @ObservableState
      struct State: Equatable {
        var talkBack = TalkBackFeature.State()
      }

      enum Action {
        case talkBack(TalkBackFeature.Action)
      }

      let parent: HostedParent<TalkBackFeature.Action.Delegate>

      var body: some ReducerOf<Self> {
        Scope(\.talkBack, action: \.talkBack) {
          TalkBackFeature()
        }
        Reduce { _, action in
          switch action {
          case .talkBack(.delegate(let delegate)):
            return parent.forward(delegate)
          case .talkBack:
            return .none
          }
        }
      }
    }

    /// As much of the app as follows a send: a window that follows talk-back
    /// and a parent that hears what it delegates.
    @MainActor
    private final class App {
      let talkBack: HostedStoreOf<TalkBackFeature>
      private let parent: HostedParent<TalkBackFeature.Action.Delegate>
      var shown: TalkBackFeature.State?
      var delegated: [TalkBackFeature.Action.Delegate] = []

      init(clock: AdjustableClock, speech: SpeechClient) {
        let parent = HostedParent<TalkBackFeature.Action.Delegate>()
        let root = HostedStore(
          initialState: Root.State(),
          parent: parent,
          reducer: {
            Root(parent: parent)
          },
          withDependencies: {
            $0.athinaClock = clock
            $0.speech = speech
          }
        )
        self.parent = parent
        talkBack = root.scope(\.talkBack, action: \.talkBack)
        parent.receive = { [weak self] delegate in self?.delegated.append(delegate) }
        talkBack.follow { [weak self] in self?.shown = self?.talkBack.state }
      }
    }

    private static let start = Date(timeIntervalSince1970: 1_789_473_600)

    private let clock = AdjustableClock(startingAt: TalkBackFeatureTests.start)
    private let speech = FakeSpeech()
    private let first = TalkBackFeatureTests.suggestion(1)

    private static func suggestion(_ id: Int64) -> Suggestion {
      Suggestion(
        id: id,
        timestamp: start,
        bundleID: "com.apple.TextEdit",
        appName: "TextEdit",
        windowTitle: "notes.txt",
        category: .shortcut,
        title: "Title \(id)",
        body: "Body \(id).",
        explanation: "Explanation \(id).",
        confidence: 0.9,
        observationID: nil,
        model: "model",
        promptVersion: 1
      )
    }

    private static func readiness(
      consented: Bool = true,
      hasSuggestion: Bool = true,
      speechUnavailable: String? = nil,
      microphone: Bool = true,
      speechRecognition: Bool = true,
      undetermined: Set<Permission> = [],
      mode: SensingMode = .watching,
      paused: Bool = false
    ) -> TalkBackFeature.Readiness {
      TalkBackFeature.Readiness(
        consented: consented,
        hasSuggestion: hasSuggestion,
        speechUnavailable: speechUnavailable,
        permissions: PermissionStatus(
          screenRecording: true,
          accessibility: true,
          microphone: microphone,
          speechRecognition: speechRecognition
        ),
        undetermined: undetermined,
        sensingMode: mode,
        isPaused: paused
      )
    }

    private func makeStore(
      _ state: TalkBackFeature.State = TalkBackFeature.State()
    ) -> TestStoreOf<TalkBackFeature> {
      let client = speech.client
      return TestStore(
        initialState: state,
        reducer: {
          TalkBackFeature()
        },
        withDependencies: { [clock] in
          $0.athinaClock = clock
          $0.speech = client
        }
      )
    }

    /// The suggestion is up, so the recording starts, as a test that is not
    /// about the decision before it begins.
    private func listen(in store: TestStoreOf<TalkBackFeature>) async {
      await store.send(.suggestionReady(first, .spoken))
      await store.receive(\.listeningStarted) {
        $0.talkBack = .listening(partial: "")
        $0.listeningTo = first
        $0.presses += 1
        $0.cancellableLimit = $0.presses
      }
      await store.receive(
        \.delegate,
        .talkBackChanged(from: .idle, to: .listening(partial: ""))
      )
      await clock.waitForSleepers()
    }

    /// Gives up turns of the main queue until `done`, failing rather than
    /// spinning when it never is.
    private func yield(
      until done: () -> Bool,
      sourceLocation: SourceLocation = #_sourceLocation
    ) async {
      for _ in 0..<10_000 {
        if done() { return }
        await Task.yield()
      }
      Issue.record("it never happened", sourceLocation: sourceLocation)
    }

    /// Reads `value` from a job that stands in the main queue behind whatever
    /// an effect has queued, again each turn until `isDue`, within a bound.
    private func readBehind<Value: Sendable>(
      until isDue: @escaping @MainActor @Sendable () -> Bool,
      _ value: @escaping @MainActor @Sendable () -> Value
    ) async -> Value? {
      await withCheckedContinuation { (done: CheckedContinuation<Value?, Never>) in
        @Sendable func look(turnsLeft: Int) {
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              if isDue() {
                done.resume(returning: value())
              } else if turnsLeft == 0 {
                done.resume(returning: nil)
              } else {
                look(turnsLeft: turnsLeft - 1)
              }
            }
          }
        }
        look(turnsLeft: 1_000)
      }
    }

    /// What cancelling leaves.
    private func cancelled(_ state: inout TalkBackFeature.State) {
      state.talkBack = .idle
      state.listeningTo = nil
      state.cancellableLimit = nil
      state.cancellableTranscript = nil
    }

    // MARK: Press timing

    @Test func aPressListensOnceTheSuggestionIsUpAndUntilTheKeyComesUp() async {
      let store = makeStore()
      let readiness = Self.readiness()
      clock.advance(by: .seconds(12))
      await store.send(.pushToTalkPressed(readiness))
      await store.receive(\.delegate, .permissionsNeeded)
      await store.send(.permissionsRefreshed(readiness))
      await store.receive(\.delegate, .suggestionNeeded(.spoken))
      #expect(speech.calls.isEmpty, "nothing is heard before the suggestion is up")

      await listen(in: store)
      #expect(clock.sleeperCount == 1, "the limit runs")
      #expect(speech.calls == [.start])

      speech.hears("does that")
      await store.receive(\.partialHeard, "does that") {
        $0.talkBack = .listening(partial: "does that")
      }
      await store.receive(
        \.delegate,
        .talkBackChanged(from: .listening(partial: ""), to: .listening(partial: "does that"))
      )

      await store.send(.pushToTalkReleased) {
        $0.cancellableLimit = nil
        $0.releasedPress = 1
        $0.cancellableTranscript = 1
      }
      #expect(clock.sleeperCount == 0, "a release ends the limit")
      #expect(speech.calls == [.start, .finish])

      // The last word is still being heard, and shows.
      speech.hears("does that work")
      await store.receive(\.partialHeard, "does that work") {
        $0.talkBack = .listening(partial: "does that work")
      }
      await store.receive(
        \.delegate,
        .talkBackChanged(
          from: .listening(partial: "does that"),
          to: .listening(partial: "does that work")
        )
      )

      speech.finishes(with: "does that work")
      await store.receive(\.transcriptFinished) {
        $0.cancellableTranscript = nil
      }
      await store.receive(\.delegate, .transcribed("does that work", about: first, press: 1))
      await store.send(.talkBackChanged(.thinking(question: "does that work"))) {
        $0.talkBack = .thinking(question: "does that work")
      }
      await store.finish()
    }

    @Test(
      arguments: [
        TalkBackState.idle,
        .waiting(question: "does it"),
        .thinking(question: "does it"),
      ]
    )
    func aKeyComingUpWithNothingRecordingDoesNothing(talkBack: TalkBackState) async {
      var state = TalkBackFeature.State()
      state.talkBack = talkBack
      let store = makeStore(state)
      await store.send(.pushToTalkReleased)
      await store.finish()
      #expect(speech.calls.isEmpty)
    }

    /// The control API's `hotkey heard=` speaks as soon as the press returns,
    /// and pausing must have closed the microphone by the time it returns.
    @Test func listeningAndStoppingAreDoneByTheTimeEachSendReturns() {
      let client = speech.client
      let store = Store(
        initialState: TalkBackFeature.State(),
        reducer: {
          TalkBackFeature()
        },
        withDependencies: { [clock] in
          $0.athinaClock = clock
          $0.speech = client
        }
      )
      store.send(.suggestionReady(first, .spoken))
      #expect(speech.calls == [.start])
      #expect(store.talkBack == .listening(partial: ""))
      store.send(.cancel)
      #expect(speech.calls == [.start, .cancel])
      #expect(store.talkBack == .idle)
    }

    @Test func theLastWordsShowBeforeTheTranscriptTheyFinish() async {
      let store = makeStore()
      await listen(in: store)
      await store.send(.pushToTalkReleased) {
        $0.cancellableLimit = nil
        $0.releasedPress = 1
        $0.cancellableTranscript = 1
      }
      // The recognizer's final result: the words, then the end of the wait.
      speech.hears("close it")
      speech.finishes(with: "close it")
      await store.receive(\.partialHeard, "close it") {
        $0.talkBack = .listening(partial: "close it")
      }
      await store.receive(
        \.delegate,
        .talkBackChanged(from: .listening(partial: ""), to: .listening(partial: "close it"))
      )
      await store.receive(\.transcriptFinished) {
        $0.cancellableTranscript = nil
      }
      await store.receive(\.delegate, .transcribed("close it", about: first, press: 1))
      await store.send(.talkBackChanged(.idle)) {
        $0.talkBack = .idle
      }
      await store.finish()
    }

    // MARK: The listening limit

    @Test func stoppingInTheTurnItStartedLeavesNothingWaiting() async {
      let client = speech.client
      let store = Store(
        initialState: TalkBackFeature.State(),
        reducer: {
          TalkBackFeature()
        },
        withDependencies: { [clock] in
          $0.athinaClock = clock
          $0.speech = client
        }
      )
      store.send(.suggestionReady(first, .spoken))
      store.send(.cancel)
      await Task.megaYield()
      #expect(clock.sleeperCount == 0, "the limit went with the recording")
    }

    @Test func theLimitReleasesARecordingWhoseKeyNeverCameUp() async {
      let store = makeStore()
      await listen(in: store)
      clock.advance(by: .seconds(29))
      #expect(clock.sleeperCount == 1)
      #expect(speech.calls == [.start])
      clock.advance(by: .seconds(1))
      await store.receive(\.listeningLimitReached) {
        $0.cancellableLimit = nil
        $0.releasedPress = 1
        $0.cancellableTranscript = 1
      }
      speech.finishes(with: nil)
      await store.receive(\.transcriptFinished) {
        $0.cancellableTranscript = nil
      }
      await store.receive(\.delegate, .transcribed(nil, about: first, press: 1))
      await store.send(.talkBackChanged(.idle)) {
        $0.talkBack = .idle
      }
      await store.finish()
      #expect(speech.calls == [.start, .finish])
    }

    /// The limit's wait is already over as the key comes up, and it still
    /// must not release as well.
    @Test func aReleaseAsTheLimitIsReachedReleasesOnce() async {
      await withMainSerialExecutor {
        let app = App(clock: clock, speech: speech.client)
        app.talkBack.send(.suggestionReady(first, .spoken))
        await clock.waitForSleepers()
        clock.advance(by: .seconds(TalkBackFeature.listeningLimit))
        app.talkBack.send(.pushToTalkReleased)
        await yield(until: { speech.calls.contains(.finish) })
        await Task.megaYield()
        #expect(app.talkBack.releasedPress == 1)
        app.talkBack.send(.cancel)
      }
    }

    @Test func eachRecordingHasALimitOfItsOwn() async {
      let store = makeStore()
      await listen(in: store)
      clock.advance(by: .seconds(20))
      await store.send(.cancel) {
        cancelled(&$0)
      }
      await listen(in: store)
      // The first one's time comes and goes; only the second's counts.
      clock.advance(by: .seconds(10))
      #expect(clock.sleeperCount == 1)
      clock.advance(by: .seconds(20))
      await store.receive(\.listeningLimitReached) {
        $0.cancellableLimit = nil
        $0.releasedPress = 2
        $0.cancellableTranscript = 2
      }
      await store.send(.cancel) {
        cancelled(&$0)
      }
      await store.finish()
    }

    @Test func whatIsHeardIsFollowedBeforeTheCallThatReportsItReturns() {
      let app = App(clock: clock, speech: speech.client)
      app.talkBack.send(.suggestionReady(first, .spoken))
      speech.hears("close it")
      let windowHasFollowed = app.shown == app.talkBack.state
      #expect(windowHasFollowed, "the window has yet to follow")
      let words = TalkBackFeature.Action.Delegate.talkBackChanged(
        from: .listening(partial: ""),
        to: .listening(partial: "close it")
      )
      #expect(app.delegated.last == words, "the parent has yet to act")
    }

    /// The job behind the transcript is already queued as the transcript's
    /// send runs, so it comes before anything a later turn would do.
    @Test func aTranscriptIsFollowedBeforeWorkQueuedBehindIt() async {
      await withMainSerialExecutor {
        let app = App(clock: clock, speech: speech.client)
        app.talkBack.send(.suggestionReady(first, .spoken))
        app.talkBack.send(.pushToTalkReleased)
        await yield(until: { speech.calls == [.start, .finish] })
        speech.finishes(with: "close it")
        let found = await readBehind(
          until: { app.talkBack.cancellableTranscript == nil },
          { (windowHasFollowed: app.shown == app.talkBack.state, last: app.delegated.last) }
        )
        #expect(found?.windowHasFollowed == true, "the window has yet to follow")
        #expect(
          found?.last == .transcribed("close it", about: first, press: 1),
          "the parent has yet to act"
        )
      }
    }

    @Test func theLimitIsFollowedBeforeWorkQueuedBehindIt() async {
      await withMainSerialExecutor {
        let app = App(clock: clock, speech: speech.client)
        app.talkBack.send(.suggestionReady(first, .spoken))
        await clock.waitForSleepers()
        clock.advance(by: .seconds(TalkBackFeature.listeningLimit))
        let found = await readBehind(
          until: { app.talkBack.cancellableLimit == nil },
          { app.shown == app.talkBack.state }
        )
        #expect(found == true, "the window has yet to follow")
        app.talkBack.send(.cancel)
      }
    }

    @Test func stoppingInTheTurnOfTheReleaseDelegatesNoTranscript() async {
      let client = speech.client
      let transcripts = LockIsolated<[String?]>([])
      let store = Store(
        initialState: TalkBackFeature.State(),
        reducer: {
          CombineReducers {
            TalkBackFeature()
            Reduce<TalkBackFeature.State, TalkBackFeature.Action> { _, action in
              if case .delegate(.transcribed(let text, _, _)) = action {
                transcripts.withValue { $0.append(text) }
              }
              return .none
            }
          }
        },
        withDependencies: { [clock] in
          $0.athinaClock = clock
          $0.speech = client
        }
      )
      store.send(.suggestionReady(first, .spoken))
      store.send(.pushToTalkReleased)
      store.send(.cancel)
      await yield(until: { speech.calls == [.start, .cancel, .finish] })
      await Task.megaYield()
      #expect(transcripts.value.isEmpty, "the transcript went with the recording")
    }

    // MARK: One press at a time

    /// The key coming up again, or the limit after it, while the transcript
    /// is finished does nothing to the press.
    @Test(arguments: [false, true])
    func aPressIsReleasedOnce(firstByTheLimit: Bool) async {
      let store = makeStore()
      await listen(in: store)
      let released: (inout TalkBackFeature.State) -> Void = {
        $0.cancellableLimit = nil
        $0.releasedPress = 1
        $0.cancellableTranscript = 1
      }
      if firstByTheLimit {
        clock.advance(by: .seconds(TalkBackFeature.listeningLimit))
        await store.receive(\.listeningLimitReached, assert: released)
      } else {
        await store.send(.pushToTalkReleased, assert: released)
      }
      await store.send(.pushToTalkReleased)
      #expect(speech.calls == [.start, .finish])
      speech.finishes(with: nil)
      await store.receive(\.transcriptFinished) {
        $0.cancellableTranscript = nil
      }
      await store.receive(\.delegate, .transcribed(nil, about: first, press: 1))
      await store.send(.talkBackChanged(.idle)) {
        $0.talkBack = .idle
      }
      await store.finish()
      #expect(speech.calls == [.start, .finish])
    }

    /// An earlier press's transcript, finished after a newer press began,
    /// neither settles nor ends anything of the newer one.
    @Test func aTranscriptActsOnlyOnThePressItBeganWith() async {
      var state = TalkBackFeature.State()
      state.talkBack = .listening(partial: "")
      state.listeningTo = first
      state.presses = 2
      state.releasedPress = 2
      state.cancellableTranscript = 2
      let store = makeStore(state)
      await store.send(.transcriptFinished("close it", about: first, press: 1))
      await store.finish()
      #expect(speech.calls.isEmpty)
    }

    /// Typed words carry the press they follow, so the parent can tell when
    /// a press has taken their place.
    @Test func typedWordsCarryThePressTheyFollow() async {
      var state = TalkBackFeature.State()
      state.presses = 3
      state.releasedPress = 3
      let store = makeStore(state)
      await store.send(.suggestionReady(first, .typed("not now")))
      await store.receive(\.delegate, .typed("not now", about: first, press: 3))
      await store.finish()
    }

    /// The microphone records only while talk-back shows listening: whatever
    /// moves talk-back on from listening ends a recording still capturing.
    @Test func leavingListeningEndsARecordingStillCapturing() async {
      let store = makeStore()
      await listen(in: store)
      await store.send(.talkBackChanged(.idle)) {
        $0.talkBack = .idle
      }
      #expect(speech.calls == [.start, .cancel])
      await store.send(.cancel) {
        cancelled(&$0)
      }
      await store.finish()
    }

    // MARK: What a press leaves the toast

    /// The toast gives back the countdown a press that came to nothing interrupted
    /// (ToastFeature); talk-back says whether it came to nothing.
    @Test func aPressThatHeardNothingComesToNothing() async {
      let store = makeStore()
      await listen(in: store)
      clock.advance(by: .seconds(5))
      await store.send(.pushToTalkReleased) {
        $0.cancellableLimit = nil
        $0.releasedPress = 1
        $0.cancellableTranscript = 1
      }
      speech.finishes(with: nil)
      await store.receive(\.transcriptFinished) {
        $0.cancellableTranscript = nil
      }
      await store.receive(\.delegate, .transcribed(nil, about: first, press: 1))
      #expect(!store.state.isExchange(nil, about: 1), "nothing heard, and the toast not talked to")
      await store.send(.talkBackChanged(.idle)) {
        $0.talkBack = .idle
      }
      await store.send(.pressEnded(suggestionID: 1, cameToNothing: true))
      await store.finish()
    }

    @Test func aToastTalkedToGetsNoCountdownBackUntilItIsTakenDown() async {
      let store = makeStore()
      let heard = TranscriptMatcher.Match.answer(.tellMeMore)
      #expect(store.state.isExchange(heard, about: 1))
      await store.send(.pressEnded(suggestionID: 1, cameToNothing: false)) {
        $0.talkedToSuggestionID = 1
      }
      #expect(store.state.isExchange(nil, about: 1))
      #expect(!store.state.isExchange(nil, about: 2))
      await store.send(.toastTakenDown) {
        $0.talkedToSuggestionID = nil
      }
      #expect(!store.state.isExchange(nil, about: 1))
      await store.finish()
    }

    // MARK: Consent withdrawn and watching paused

    @Test func withdrawingConsentWhileListeningStopsAndSettlesThePress() async {
      let store = makeStore()
      await listen(in: store)
      #expect(store.state.interruption(about: 1) == .press(suggestionID: 1, cameToNothing: true))
      await store.send(.cancel) {
        cancelled(&$0)
      }
      #expect(speech.calls == [.start, .cancel])
      #expect(clock.sleeperCount == 0)
      await store.send(.pressEnded(suggestionID: 1, cameToNothing: true))
      await store.send(.toastTakenDown)
      #expect(store.state.interruption(about: nil) == nil)

      await store.send(.pushToTalkReleased)
      await store.send(.pushToTalkPressed(Self.readiness(consented: false)))
      await store.receive(\.delegate.note)
      await store.finish()
      #expect(speech.calls == [.start, .cancel])
    }

    @Test(arguments: [false, true])
    func pausingWhileListeningStopsAndSettlesThePress(talkedTo: Bool) async {
      var state = TalkBackFeature.State()
      if talkedTo { state.talkedToSuggestionID = 1 }
      let store = makeStore(state)
      await listen(in: store)
      #expect(
        store.state.interruption(about: 1) == .press(suggestionID: 1, cameToNothing: !talkedTo)
      )
      await store.send(.cancel) {
        cancelled(&$0)
      }
      #expect(speech.calls == [.start, .cancel])
      #expect(clock.sleeperCount == 0)
      await store.send(.pressEnded(suggestionID: 1, cameToNothing: !talkedTo))

      let paused = Self.readiness(mode: .paused)
      await store.send(.pushToTalkPressed(paused))
      await store.receive(\.delegate, .permissionsNeeded)
      await store.send(.permissionsRefreshed(paused))
      let note = ToastFeature.Note("Athina is paused, so it is not listening.")
      await store.receive(\.delegate, .note(note))
      await store.finish()
      #expect(speech.calls == [.start, .cancel])
    }

    @Test func stoppingDropsATranscriptStillBeingFinished() async {
      let store = makeStore()
      await listen(in: store)
      await store.send(.pushToTalkReleased) {
        $0.cancellableLimit = nil
        $0.releasedPress = 1
        $0.cancellableTranscript = 1
      }
      await store.send(.cancel) {
        cancelled(&$0)
      }
      speech.finishes(with: "does that work")
      await store.finish()
      #expect(speech.calls == [.start, .finish, .cancel])
    }

    @Test func cancellingWithNoToastLeftOnlyEndsTheHold() async {
      let store = makeStore()
      await listen(in: store)
      #expect(store.state.interruption(about: nil) == .hold)
      await store.send(.cancel) {
        cancelled(&$0)
      }
      await store.finish()
    }

    @Test(
      arguments: [
        TalkBackState.waiting(question: "does it"),
        .thinking(question: "does it"),
      ]
    )
    func cancellingAQuestionWithdrawsIt(talkBack: TalkBackState) async {
      var state = TalkBackFeature.State()
      state.talkBack = talkBack
      let store = makeStore(state)
      #expect(store.state.interruption(about: 1) == .question)
      await store.send(.cancel) {
        cancelled(&$0)
      }
      await store.finish()
    }

    // MARK: What a press finds

    @Test func withoutConsentAPressSaysHowToAllowWatching() async {
      let store = makeStore()
      // It is the first thing decided, whatever else is missing.
      let readiness = Self.readiness(
        consented: false,
        hasSuggestion: false,
        speechUnavailable: "Speech is not understood."
      )
      await store.send(.pushToTalkPressed(readiness))
      let text = """
        Athina is not listening: it is not allowed to watch. Choose Allow Watching in the \
        Athina menu.
        """
      await store.receive(\.delegate, .note(ToastFeature.Note(text, untilClicked: true)))
      await store.finish()
      #expect(speech.calls.isEmpty)
    }

    @Test func withNoSuggestionAPressSaysThereIsNothingToReplyTo() async {
      let store = makeStore()
      let readiness = Self.readiness(
        hasSuggestion: false,
        speechUnavailable: "Speech is not understood."
      )
      await store.send(.pushToTalkPressed(readiness))
      let note = ToastFeature.Note("Nothing to reply to yet: Athina has not made a suggestion.")
      await store.receive(\.delegate, .note(note))
      await store.finish()
    }

    @Test func whereSpeechIsUnavailableAPressSaysWhyAndAsksForNoPermission() async {
      let store = makeStore()
      let reason = "Speech in English is not understood, so talking back is off."
      await store.send(.pushToTalkPressed(Self.readiness(speechUnavailable: reason)))
      await store.receive(\.delegate, .note(ToastFeature.Note(reason)))
      await store.finish()
    }

    @Test(arguments: [false, true])
    func aPressWithoutVoicePermissionsAsksAndSaysWhatToDo(neverAsked: Bool) async {
      let store = makeStore()
      let readiness = Self.readiness(
        microphone: false,
        speechRecognition: false,
        undetermined: neverAsked ? [.microphone] : []
      )
      await store.send(.permissionsRefreshed(readiness))
      await store.receive(\.delegate, .requestPermissions([.microphone, .speechRecognition]))
      let text =
        neverAsked
        ? """
        Athina needs Microphone and Speech Recognition to hear you. Answer the system's \
        request, then hold the shortcut again.
        """
        : """
        Athina needs Microphone and Speech Recognition to hear you. Choose Set Up Talk \
        Back in the Athina menu to allow them.
        """
      await store.receive(\.delegate, .note(ToastFeature.Note(text, untilClicked: true)))
      await store.finish()
      #expect(speech.calls.isEmpty)
    }

    @Test(
      arguments: [
        (SensingMode.excluded, "not watching the app in front"),
        (.idle, "idle"),
        (.waitingForPermissions, "waiting for permissions"),
      ]
    )
    func aPressWhileNotWatchingSaysWhyItIsNotListening(mode: SensingMode, why: String) async {
      let store = makeStore()
      await store.send(.permissionsRefreshed(Self.readiness(mode: mode)))
      let note = ToastFeature.Note("Athina is \(why), so it is not listening.")
      await store.receive(\.delegate, .note(note))
      await store.finish()
      #expect(speech.calls.isEmpty)
    }

    /// A pause holds from the moment Pause is chosen, before the paused mode
    /// arrives, whatever the mode still says.
    @Test(arguments: [SensingMode.watching, .excluded, .idle])
    func aPressAfterPauseIsChosenIsRefusedAsPaused(mode: SensingMode) async {
      let store = makeStore()
      await store.send(.permissionsRefreshed(Self.readiness(mode: mode, paused: true)))
      let note = ToastFeature.Note("Athina is paused, so it is not listening.")
      await store.receive(\.delegate, .note(note))
      await store.finish()
      #expect(speech.calls.isEmpty)
    }

    @Test(arguments: [SensingMode.watching, .accessibilityOnly, .screenOnly])
    func aPressInAnyWatchingModeMayListen(mode: SensingMode) async {
      let store = makeStore()
      await store.send(.permissionsRefreshed(Self.readiness(mode: mode)))
      await store.receive(\.delegate, .suggestionNeeded(.spoken))
      await store.finish()
    }

    @Test(
      arguments: [
        TalkBackState.listening(partial: ""),
        .thinking(question: "does it"),
      ]
    )
    func aPressDuringAnExchangeDoesNothing(talkBack: TalkBackState) async {
      var state = TalkBackFeature.State()
      state.talkBack = talkBack
      let store = makeStore(state)
      await store.send(.pushToTalkPressed(Self.readiness()))
      await store.finish()
    }

    @Test func aRecordingThatCannotStartSaysWhy() async {
      speech.fails = true
      let store = makeStore()
      await store.send(.suggestionReady(first, .spoken))
      await store.receive(\.listeningFailed)
      let text = "Could not start listening: no microphone input is available."
      await store.receive(\.delegate, .note(ToastFeature.Note(text)))
      await store.finish()
      #expect(clock.sleeperCount == 0)
    }

    @Test func aNewPressTakesAWaitingQuestionsPlace() async {
      let waiting = TalkBackState.waiting(question: "does it")
      var state = TalkBackFeature.State()
      state.talkBack = waiting
      let store = makeStore(state)
      await store.send(.pushToTalkPressed(Self.readiness()))
      await store.receive(\.delegate, .permissionsNeeded)
      await store.send(.suggestionReady(first, .spoken))
      await store.receive(\.listeningStarted) {
        $0.talkBack = .listening(partial: "")
        $0.listeningTo = first
        $0.presses = 1
        $0.cancellableLimit = 1
      }
      await store.receive(\.delegate, .questionWithdrawn)
      await store.receive(\.delegate, .talkBackChanged(from: waiting, to: .listening(partial: "")))
      await store.send(.cancel) {
        cancelled(&$0)
      }
      await store.finish()
    }

    // MARK: Typed talk-back

    @Test func typedWordsGoTheWayAReleasedKeysDoWithNoMicrophone() async {
      let store = makeStore()
      // Neither the permissions nor the sensing mode matter to typed words.
      let readiness = Self.readiness(
        speechUnavailable: "Speech is not understood.",
        microphone: false,
        speechRecognition: false,
        mode: .paused
      )
      await store.send(.typedReplySent("tell me more", readiness))
      await store.receive(\.delegate, .suggestionNeeded(.typed("tell me more")))
      await store.send(.suggestionReady(first, .typed("tell me more")))
      await store.receive(\.delegate, .typed("tell me more", about: first, press: 0))
      await store.finish()
      #expect(speech.calls.isEmpty)
    }

    @Test func typedWordsTakeAWaitingQuestionsPlace() async {
      var state = TalkBackFeature.State()
      state.talkBack = .waiting(question: "does it")
      let store = makeStore(state)
      await store.send(.suggestionReady(first, .typed("not now")))
      await store.receive(\.delegate, .questionWithdrawn)
      await store.receive(\.delegate, .typed("not now", about: first, press: 0))
      await store.finish()
    }

    @Test(arguments: [(false, true), (true, false)])
    func typedWordsNeedConsentAndASuggestion(consented: Bool, hasSuggestion: Bool) async {
      let store = makeStore()
      let readiness = Self.readiness(consented: consented, hasSuggestion: hasSuggestion)
      #expect(!store.state.canTalkBackTyped(readiness))
      await store.send(.typedReplySent("not now", readiness))
      await store.finish()
    }

    @Test(
      arguments: [
        TalkBackState.listening(partial: ""),
        .thinking(question: "does it"),
      ]
    )
    func typedWordsWaitForTheExchangeToEnd(talkBack: TalkBackState) async {
      var state = TalkBackFeature.State()
      state.talkBack = talkBack
      let store = makeStore(state)
      let readiness = Self.readiness()
      #expect(!store.state.canTalkBackTyped(readiness))
      await store.send(.typedReplySent("not now", readiness))
      await store.finish()
    }

    @Test func speechATestDidNotGiveFails() {
      withKnownIssue {
        SpeechClient.testValue.cancel()
      }
    }
  }
}
