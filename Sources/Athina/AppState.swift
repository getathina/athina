import AppKit
import AthinaCore
import CoreGraphics
import Foundation
import OSLog
import Observation

/// The last callout decision, for the debug panel.
struct CalloutRecord: Equatable {
  enum Status: String {
    case shown
    case notShown = "not shown"
    case takenDown = "taken down"
  }

  var at: Date
  var suggestionID: Int64
  var region: CalloutRegion
  /// Where it was drawn, or nil when it was not.
  var placement: CalloutPlacement?
  var status: Status
  /// Why it was not shown or was taken down.
  var reason: String?

  /// "taken down: window moved", for the log.
  var summary: String {
    reason.map { "\(status.rawValue): \($0)" } ?? status.rawValue
  }
}

/// The last thing heard over push-to-talk, for the debug panel.
struct TranscriptRecord: Equatable {
  var at: Date
  var text: String
  var handling: String
}

/// Main-actor view of everything the pipeline and the mentor loop publish,
/// plus app-level actions.
@MainActor
@Observable
final class AppState {
  static let shared = AppState()

  static let timelineLimit = 300
  static let callLogLimit = 200
  static let historyLimit = 500
  static let followUpLimit = 2000
  static let log = Logger(subsystem: "com.ahcarpenter.athina", category: "app")

  var settings: SensingSettings {
    didSet {
      guard settings != oldValue else { return }
      let validated = settings.validated()
      if settings != validated {
        settings = validated
        return
      }
      saver.save(settings)
      let pipeline = pipeline
      let mentor = mentor
      let settings = settings
      let consentChanged = settings.hasConsent != oldValue.hasConsent
      if consentChanged {
        consentDidChange(to: settings.hasConsent)
      }
      Task {
        // A withdrawal reaches the loop, then the pipeline, before anything
        // else; a grant reaches the loop only once it has the provider it
        // was given for.
        if consentChanged, !settings.hasConsent {
          await mentor?.setConsented(false)
          await pipeline?.updateSettings(settings)
          await mentor?.updateSettings(settings.mentor)
        } else {
          await mentor?.updateSettings(settings.mentor)
          if consentChanged { await mentor?.setConsented(true) }
          await pipeline?.updateSettings(settings)
        }
      }
      if settings.pauseShortcut != oldValue.pauseShortcut {
        registerPauseHotKey()
      }
      if settings.mentor.pushToTalkHotKey != oldValue.mentor.pushToTalkHotKey {
        registerPushToTalkHotKey()
      }
      if settings.mentor.provider != oldValue.mentor.provider {
        // Each provider has its own key, and sends to its own company, so
        // one never allowed asks first.
        apiKeyHint = nil
        apiKeyError = nil
        apiKeyErrorDetail = nil
        reloadKeyHint()
        if !settings.hasConsent, !isSample { perform(.openConsent) }
      }
      toast.setTalkBackKey(talkBackKey)
    }
  }

  /// False when no pause hotkey is set or it could not be registered.
  private(set) var hotKeyRegistered = false
  /// False when no talk-back hotkey is set or it could not be registered.
  private(set) var pushToTalkRegistered = false

  var mode: SensingMode = .stopped {
    didSet { toast.sensingMode = mode }
  }
  var permissions: PermissionStatus
  /// Permissions the system has never asked about, so asking shows its alert.
  private(set) var undeterminedPermissions: Set<Permission>
  var focus: FocusContext?
  var latestObservation: ActivityObservation?
  var latestImage: NSImage?
  /// Delete Everything took the latest frame away and no capture has replaced it yet.
  var latestFrameCleared = false
  var cadence = CadenceStatus()
  /// The debug panel's timeline: the journal's newest rows of both kinds, newest
  /// first, kept live while the panel is open (`followTimeline`).
  var timeline: [JournalEntry] = []
  var resources: ProcessResourceUsage?
  var journalStats: JournalStats?
  private(set) var journalError: String?
  private(set) var isPaused = false
  private(set) var isRunning = false

  // MARK: Mentor loop state

  var mentorStatus = MentorStatus()
  // The lists below are what the journal holds, kept live from launch
  // (`followLiveLists`), so a row is listed once it is journaled and never
  // written here by hand.

  /// Newest first.
  var callLog: [ModelCallRecord] = []
  /// Newest first, the one held for a talked-to toast included.
  var journaledSuggestions: [Suggestion] = []
  /// Newest first, across every suggestion.
  var followUps: [FollowUp] = []
  /// The suggestion currently shown as a toast, if any.
  var activeSuggestion: Suggestion?
  /// The suggestions the History window lists, newest first: the journaled
  /// ones but the one the loop holds while a talked-to toast is up.
  var suggestionHistory: [Suggestion] {
    mentorStatus.shown(journaledSuggestions, floor: mentor?.suggestionFloor)
  }
  /// Last four characters of the provider in force's saved key, or nil when
  /// there is none.
  private(set) var apiKeyHint: String?
  /// What went wrong with the saved key, in Athina's words, or nil.
  private(set) var apiKeyError: String?
  /// The code's own text for `apiKeyError`, kept for its tooltip and the log.
  private(set) var apiKeyErrorDetail: String?
  /// The code's own text for why the settings could not be saved, kept for
  /// the tooltip of what Settings and the menu say about it; nil once a save
  /// succeeds.
  private(set) var settingsSaveFailure: String?
  /// Last four characters of the saved TypeSafe key, which triage needs, or
  /// nil when there is none.
  private(set) var typeSafeKeyHint: String?
  /// What went wrong with the saved TypeSafe key, in Athina's words, or nil.
  private(set) var typeSafeKeyError: String?
  /// The code's own text for `typeSafeKeyError`, kept for its tooltip and
  /// the log.
  private(set) var typeSafeKeyErrorDetail: String?

  // MARK: Callouts and voice state

  private(set) var talkBack: TalkBackState = .idle
  var lastCallout: CalloutRecord?
  var lastTranscript: TranscriptRecord?
  /// Whether the system recognizer can transcribe the current locale on this Mac, or
  /// `hermeticSpeechAvailability` in a hermetic run.
  let speechAvailability: SpeechListener.Availability

  /// Whether the Setup window's permissions page should open at launch.
  let needsPermissionsOnboarding: Bool
  /// The live files, or a replay's own (`LaunchFiles`).
  let journalURL: URL
  let settingsURL: URL
  /// Where this launch keeps its files, the settings it started from, and
  /// any flag that was refused.
  let launchFiles: LaunchFiles
  /// Keeps a replay's data directory its own while the app runs.
  private let dataDirectoryLock: DataDirectoryLock?
  /// Why this launch must not start: a replay was given a `--settings` file
  /// that is not settings or could not hold its data directory.
  ///
  /// The app says so and exits rather than running on settings nobody asked
  /// for.
  let startupRefusal: String?

  // MARK: Model client mode

  /// Live, recording, or replaying, from the launch arguments.
  let clientMode: ModelClientMode
  /// What a replay is serving from, once the loop has started.
  var replaySummary: ReplaySummary?
  /// Why a recording cannot be written, once the loop has started; every
  /// call is refused while it is set.
  var recordingUnavailableReason: String?
  /// How long a replayed call takes, from the launch arguments.
  private let replayLatency: ReplayLatencyMode

  // MARK: Clock

  /// Real time, or a replay's clock, from the launch arguments.
  let clockMode: ClockMode
  /// The one time source everything in the app reads.
  let clock: any AthinaClock
  /// Moves a replay's clock ahead.
  ///
  /// Nil outside a replay, so nothing else can.
  let clockControl: AdjustableClock?
  /// How far a replay's clock has been moved ahead, for the menu and the
  /// debug panel; the clock itself is not observable.
  private(set) var clockMovedAhead: TimeInterval = 0

  // MARK: Control API

  /// Whether this launch serves the end-to-end harness's control API, from
  /// `--control` (`ControlMode`).
  let controlMode: ControlMode
  /// Why the control API could not start listening although it was allowed,
  /// set once at launch.
  var controlFailure: String?
  /// The events handled so far, for the control API's `wait-event`; kept
  /// only while it is served.
  @ObservationIgnored private(set) var controlEvents = ControlEventLog()
  /// What to do with the file picked in the file chooser a hermetic run has
  /// up in place of the system's, until the control API's `choose-file`
  /// picks one; nil while none is up.
  @ObservationIgnored private var scriptedFileChoice: ((URL) -> Void)?

  private let saver: SettingsSaver
  private let keyStore: any KeyStore
  private let isSample: Bool
  private let hotKeys = HotKeyCenter()
  private var journal: Journal?
  private var pipeline: SensingPipeline?
  private var tracker: FocusTracker?
  private var mentor: MentorLoop?
  private var eventTask: Task<Void, Never>?
  private var mentorTask: Task<Void, Never>?
  private var liveListTasks: [Task<Void, Never>] = []
  private var resourceTask: Task<Void, Never>?
  private var toastTask: Task<Void, Never>?
  private var toastCountdown = ToastCountdown()
  /// Whether the pointer is over the toast, kept through an exchange so a
  /// countdown given back afterwards does not run under it.
  private var toastHovered = false
  /// The toast the user has talked to: a transcript was matched to an answer or
  /// a question was asked.
  ///
  /// A press that heard nothing does not count.
  private var talkedToSuggestionID: Int64?
  let toast: ToastController
  private let callouts = CalloutController()
  private var calloutTask: Task<Void, Never>?
  /// What says the screen under the callout is unchanged, and since when.
  private var calloutWitness: CalloutWitness?
  /// The pipeline's dropped-capture count when last seen, to notice new near duplicates.
  private var lastDroppedCount = 0
  /// When the pipeline last dropped a capture as a near duplicate of the
  /// newest kept frame; nil once a newer frame is kept.
  private var lastNearDuplicateAt: Date?
  private var screenObserver: (any NSObjectProtocol)?
  private let listener: SpeechListener
  private var listeningLimitTask: Task<Void, Never>?
  /// Finishes the transcript after the key comes up; cancelled with the exchange.
  private var transcriptTask: Task<Void, Never>?
  /// Counts the presses that started a recording, so what a press starts
  /// acts on that press alone.
  private var presses = 0
  /// The last press whose key came up: each press is released once.
  private var releasedPress = 0

  private init() {
    clientMode = ModelClientMode(arguments: CommandLine.arguments)
    clockMode = ClockMode(arguments: CommandLine.arguments, clientMode: clientMode)
    replayLatency = ReplayLatencyMode(arguments: CommandLine.arguments, clientMode: clientMode)
    controlMode = ControlMode(
      arguments: CommandLine.arguments,
      clientMode: clientMode,
      compiledIn: ControlAvailability.compiledIn
    )
    (clock, clockControl) = clockMode.makeClock()
    // A hermetic run listens to no click outside its own windows and to
    // no microphone; the control API stands in for both.
    toast = ToastController(clock: clock, watchesOtherApps: !controlMode.isHermetic)
    listener = SpeechListener(clock: clock, hears: controlMode.isHermetic ? .script : .microphone)
    var files = LaunchFiles(arguments: CommandLine.arguments, clientMode: clientMode)
    // The settings first, so that a --settings file that is there but is
    // not settings is one of the reasons `claim` refuses the launch.
    let launchSettings = files.loadSettings()
    switch files.claim(clientMode: clientMode) {
    case .notNeeded:
      dataDirectoryLock = nil
      startupRefusal = nil
    case .held(let lock):
      dataDirectoryLock = lock
      startupRefusal = nil
    case .refusedToStart(let reason):
      dataDirectoryLock = nil
      startupRefusal = reason
    }
    launchFiles = files
    journalURL = Journal.defaultURL(in: files.dataDirectory)
    saver = SettingsSaver(store: files.store, clock: clock, startingFrom: launchSettings)
    settingsURL = files.store.url
    // Neither a replay nor a snapshot render needs a key, so neither reads
    // the keychain, and its per-build access prompt never blocks them.
    keyStore = clientMode.isOffline || Snapshots.isActive ? InMemoryKeyStore() : KeychainKeyStore()
    isSample = false
    settings = launchSettings
    // A hermetic run asks macOS about no permission, since even asking
    // leaves a record for an app it has not seen; it has them all, as a
    // person's copy normally does, and senses nothing real with them.
    let status = controlMode.isHermetic ? AppState.hermeticPermissions : PermissionProbe.current()
    permissions = status
    undeterminedPermissions =
      controlMode.isHermetic
      ? [] : Set(Permission.allCases.filter(PermissionProbe.isUndetermined))
    needsPermissionsOnboarding = !status.allGranted
    // Nor whether the Mac understands speech, which would make its pictures
    // differ by machine (a virtual machine understands none): it hears only
    // a script.
    speechAvailability =
      controlMode.isHermetic
      ? AppState.hermeticSpeechAvailability : SpeechListener.availability()
    // A live launch has not read its key yet (`start` does, off the main
    // thread), so its walk through has the model page, and keeps it even
    // once a saved key is found: the walk's pages are fixed at its start.
    setup = SetupFlow.atLaunch(
      requested: LaunchArguments.windowToOpen.flatMap(SetupPage.init(rawValue:)),
      hasConsent: settings.hasConsent,
      needsKey: !clientMode.isOffline
    )
  }

  /// A detached state for snapshots, previews and tests: never starts the
  /// pipeline, and keeps its toast off screen.
  ///
  /// Talking back records from `speechInput`, which a test replaces with a
  /// stand-in that opens no microphone.
  init(
    sampleWithSettings settings: SensingSettings,
    clientMode: ModelClientMode = .live,
    clockMode: ClockMode = .system,
    speechAvailability: SpeechListener.Availability = .available(locale: "English (US)"),
    speechInput: any SpeechInput = Microphone()
  ) {
    self.clientMode = clientMode
    self.clockMode = clockMode
    replayLatency = ReplayLatencyMode()
    controlMode = .off
    // A sample's time stands still at one fixed moment, so a render reads
    // the same however long it takes and whenever it runs.
    (clock, clockControl) = clockMode.makeClock(
      base: AdjustableClock(startingAt: Snapshots.referenceDate)
    )
    saver = SettingsSaver(
      store: SettingsStore(
        url: FileManager.default.temporaryDirectory.appendingPathComponent(
          "athina-sample-settings.json"
        )
      ),
      clock: clock,
      startingFrom: settings
    )
    toast = ToastController(clock: clock, watchesOtherApps: false, showsPanel: false)
    listener = SpeechListener(clock: clock, input: speechInput)
    // A fixed per-launch name, so a replay render reads the same every time.
    launchFiles = LaunchFiles(
      arguments: [],
      clientMode: clientMode,
      launchName: "launch-4242-5a1e0c9d"
    )
    dataDirectoryLock = nil
    startupRefusal = nil
    journalURL = Journal.defaultURL(in: launchFiles.dataDirectory)
    settingsURL = launchFiles.store.url
    keyStore =
      clientMode.isOffline
      ? InMemoryKeyStore()
      : InMemoryKeyStore(keys: [
        .anthropic: "sk-ant-sample-key-0000-7Q2x",
        .openAI: "sk-proj-sample-key-0000-Vn3c",
        .openCode: "sk-sample-zen-key-0000-Qp8d",
        .typeSafe: "ts-sample-key-0000-Jv4k",
      ])
    isSample = true
    self.settings = settings
    permissions = PermissionStatus(screenRecording: true, accessibility: true)
    undeterminedPermissions = Set(Permission.optional)
    needsPermissionsOnboarding = false
    self.speechAvailability = speechAvailability
    reloadKeyHint()
  }

  // MARK: Lifecycle

  func start() {
    guard !isRunning else { return }
    isRunning = true
    // The keychain may put up its prompt on the first read after a
    // rebuild; off the main thread it never freezes the app behind it.
    reloadKeyHint()
    hotKeys.onPress = { [weak self] slot in self?.hotKeyPressed(slot) }
    hotKeys.onRelease = { [weak self] slot in self?.hotKeyReleased(slot) }
    saver.onWrite = { [weak self] error in self?.settingsWritten(error) }
    registerPauseHotKey()
    registerPushToTalkHotKey()

    let journal: Journal
    do {
      journal = try Journal(url: journalURL)
    } catch {
      journalError = "Could not open the journal at \(journalURL.path): \(error)"
      AppState.log.error("journal unavailable: \(String(describing: error), privacy: .public)")
      return
    }
    AppState.log.notice("journal open at \(self.journalURL.path, privacy: .public)")
    self.journal = journal
    // Live before anything this launch journals, though a live list misses no
    // row whenever it starts.
    followLiveLists(in: journal)
    let clock = clock
    let tracker = FocusTracker(clock: clock)
    self.tracker = tracker
    let pipeline = SensingPipeline(
      settings: settings,
      journal: journal,
      tracker: tracker,
      clock: clock,
      source: controlMode.isHermetic ? .hermetic : .system
    )
    self.pipeline = pipeline
    let mentorSettings = settings.mentor
    let consented = settings.hasConsent
    let keyStore = keyStore
    let clientSetup = clientMode.makeClient(
      prices: settings.mentor.prices,
      clock: clock,
      latency: replayLatency.latency
    )
    replaySummary = clientSetup.replay
    recordingUnavailableReason = clientSetup.recordingUnavailableReason
    AppState.log.notice("model calls: \(self.clientModeLog, privacy: .public)")
    AppState.log.notice("clock: \(self.clockLog, privacy: .public)")
    AppState.log.notice("files: \(self.launchFilesLog, privacy: .public)")
    if let refusal = controlMode.refusal {
      AppState.log.error("control API refused: \(refusal, privacy: .public)")
    }
    if case .on = controlMode {
      Announce.recorder = { [weak self] text, priority in
        self?.controlEvents.appendAnnouncement(text, priority: priority.name)
      }
    }
    toast.onAction = { [weak self] id, feedback in
      self?.respond(to: id, with: feedback)
    }
    toast.onHover = { [weak self] hovering in
      self?.toastHoverChanged(hovering)
    }
    callouts.onChange = { [weak self] outlined in
      self?.toast.showOutlined(outlined)
    }
    toast.setTalkBackKey(talkBackKey)
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.displayConfigurationChanged() }
    }
    // Where a replay's clock starts, before anything runs on it and before
    // the line that says this lane is up.
    startReplayClock()
    eventTask = Task { [weak self] in
      let stream = await pipeline.events()
      let mentorStream = await pipeline.events()
      let mentor = MentorLoop(
        settings: mentorSettings,
        journal: journal,
        client: clientSetup.client,
        keyStore: keyStore,
        events: mentorStream,
        consented: consented,
        clock: clock
      )
      // Sensing starts before the loop attaches: the loop's first key
      // read can wait on the keychain prompt, and its stream buffers.
      await pipeline.start()
      await self?.attach(mentor: mentor)
      await self?.refreshJournalStats()
      for await event in stream {
        guard let self else { return }
        self.handle(event)
      }
    }
    resourceTask = Task { [weak self] in
      var previous = ProcessResources.sample()
      while !Task.isCancelled {
        try? await Task.sleep(until: .now + .seconds(2), clock: .continuous)
        let current = ProcessResources.sample()
        if let usage = ProcessResourceUsage.between(previous, current) {
          self?.resources = usage
        }
        previous = current
      }
    }
  }

  private func startReplayClock() {
    guard let clockControl else { return }
    clockMode.startReplay(clockControl)
    clockMovedAhead = clockControl.movedAhead.timeInterval
    AppState.log.notice("clock: \(self.clockLog, privacy: .public)")
  }

  private func attach(mentor: MentorLoop) async {
    self.mentor = mentor
    // An answer given, or a pause chosen, while the loop was being made
    // reached no loop.
    await mentor.setConsented(settings.hasConsent)
    await mentor.setPaused(isPaused)
    let mentorEvents = await mentor.events()
    await mentor.start()
    mentorTask = Task { [weak self] in
      for await event in mentorEvents {
        guard let self else { return }
        self.handle(event)
      }
    }
  }

  /// Keeps the History window's suggestions and their follow-ups and the call
  /// log to what the journal holds, until `stop()`.
  ///
  /// Each is a live query: it lists what is journaled when it starts and every
  /// row written after, so none is missed however soon after launch it came,
  /// and a row is listed once however many ways the app hears of it.
  private func followLiveLists(in journal: Journal) {
    liveListTasks = [
      Task { [weak self] in
        await self?.follow(
          { journal.liveSuggestions(limit: AppState.historyLimit) },
          into: \.journaledSuggestions
        )
      },
      Task { [weak self] in
        await self?.follow(
          { journal.liveFollowUps(limit: AppState.followUpLimit) },
          into: \.followUps
        )
      },
      Task { [weak self] in
        await self?.follow(
          { journal.liveModelCalls(limit: AppState.callLogLimit) },
          into: \.callLog
        )
      },
    ]
  }

  /// Whether the journal is open, for a view that follows it once it is.
  var isJournalOpen: Bool { journal != nil }

  /// Keeps `timeline` to what the journal holds while the calling task runs:
  /// the debug panel's, the one place it is shown.
  ///
  /// Its query reads the text of every observation it lists, so it runs
  /// only while someone is looking, and lists every row from the moment the
  /// panel opens. Nothing happens before the journal is open.
  func followTimeline() async {
    guard let journal else { return }
    await follow({ journal.liveEntries(limit: AppState.timelineLimit) }, into: \.timeline)
  }

  /// How long a list waits after a failed fetch before it follows the
  /// journal again.
  private static let liveListBackOff: Duration = .seconds(5)

  /// Sets `list` to each value the query from `rows` delivers, when it
  /// differs, until the calling task is cancelled, following a fresh query
  /// after a failure.
  private func follow<Rows: AsyncSequence>(
    _ rows: () -> Rows,
    into list: ReferenceWritableKeyPath<AppState, Rows.Element>
  ) async where Rows.Element: Equatable {
    await followLiveList(
      rows,
      clock: clock,
      backOff: AppState.liveListBackOff,
      restarting: { error in
        AppState.log.error(
          "a list failed to follow the journal and restarts: \(String(describing: error), privacy: .public)"
        )
      },
      deliver: { value in
        if value != self[keyPath: list] { self[keyPath: list] = value }
      }
    )
  }

  func stop() async {
    resourceTask?.cancel()
    cancelTalkBack()
    if let active = activeSuggestion {
      await respond(to: active.id, with: .expired)?.value
    }
    callouts.dismiss()
    stopCalloutWatch()
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
    }
    saver.saveNow(settings)
    await mentor?.stop()
    mentorTask?.cancel()
    await pipeline?.stop()
    eventTask?.cancel()
    for task in liveListTasks { task.cancel() }
    hotKeys.unregisterAll()
    isRunning = false
  }

  /// A hermetic run registers no hot key with the system, where it would
  /// take the combination from every other app; the control API's `hotkey`
  /// presses it instead (`hotKeyPressed`), so it counts as registered.
  private func registerPauseHotKey() {
    let key = settings.pauseShortcut
    hotKeyRegistered =
      controlMode.isHermetic
      ? key?.isUsable == true : hotKeys.register(key, for: .pause)
    AppState.log.notice(
      """
      pause hotkey \(key?.displayString ?? "unset", privacy: .public) registered: \
      \(self.hotKeyRegistered)
      """
    )
  }

  private func registerPushToTalkHotKey() {
    let key = settings.mentor.pushToTalkHotKey
    pushToTalkRegistered =
      controlMode.isHermetic
      ? key?.isUsable == true : hotKeys.register(key, for: .pushToTalk)
    AppState.log.notice(
      """
      talk-back hotkey \(key?.displayString ?? "unset", privacy: .public) registered: \
      \(self.pushToTalkRegistered)
      """
    )
  }

  /// What a hermetic run has instead of asking macOS: every permission.
  static let hermeticPermissions = PermissionStatus(
    screenRecording: true,
    accessibility: true,
    microphone: true,
    speechRecognition: true
  )

  /// What a hermetic run has instead of asking macOS about speech: the US
  /// English its checkpoints are drawn in, named as macOS names that locale.
  static let hermeticSpeechAvailability = SpeechListener.Availability.available(
    locale: "English (United States)"
  )

  // MARK: Actions

  /// A hot key went down: from the system, or in a hermetic run from the control
  /// API's `hotkey`, which takes the same path.
  func hotKeyPressed(_ slot: HotKeyCenter.Slot) {
    switch slot {
    case .pause: togglePause()
    case .pushToTalk: pushToTalkPressed()
    }
  }

  /// A hot key came up, as `hotKeyPressed` has it.
  func hotKeyReleased(_ slot: HotKeyCenter.Slot) {
    if slot == .pushToTalk { pushToTalkReleased() }
  }

  /// A click outside Athina's windows, at a point on screen, handed to the
  /// suggestion toast as its global monitor would hand it one; false when no
  /// toast was up.
  ///
  /// How a hermetic run, which has no such monitor, is clicked outside of (the
  /// control API's `outside-click`).
  func clickOutside(at location: CGPoint) -> Bool {
    toast.outsideClick(at: location)
  }

  /// What talking back hears while its key is down in a hermetic run,
  /// which opens no microphone; false when it is not listening.
  func hear(_ words: String) -> Bool {
    listener.hear(words)
  }

  /// Puts up a hermetic run's file chooser, which shows nothing in place of
  /// the system's: `choose` gets the file picked in it (`chooseFile`).
  func openScriptedFileChooser(_ choose: @escaping (URL) -> Void) {
    scriptedFileChoice = choose
  }

  /// Whether a hermetic run's file chooser is up, waiting for a pick.
  var scriptedFileChooserIsUp: Bool { scriptedFileChoice != nil }

  /// Picks `url` in the file chooser a hermetic run has up, which closes it
  /// (the control API's `choose-file`); false when none is up.
  func chooseFile(_ url: URL) -> Bool {
    guard let choose = scriptedFileChoice else { return false }
    scriptedFileChoice = nil
    choose(url)
    return true
  }

  /// What a hermetic run's sensing is shown next, in place of the screen
  /// (the control API's `observe`).
  func observe(_ scripted: ScriptedObservation) async -> ScriptedOutcome {
    guard let pipeline else {
      return .notKept("sensing has not started: \(journalError ?? "the journal is not open yet")")
    }
    return await pipeline.observe(scripted)
  }

  /// Input going idle, or coming back, in a hermetic run; false when the
  /// run senses the real Mac or sensing has not started.
  func setScriptedIdle(_ idle: Bool) async -> Bool {
    await pipeline?.setScriptedIdle(idle) ?? false
  }

  /// The rows of a query that changes nothing, from this launch's journal.
  func journalRows(_ sql: String) async throws -> [[String]] {
    guard let journal else {
      throw JournalUnavailable(reason: journalError ?? "the journal is not open yet")
    }
    return try await journal.readOnlyRows(sql)
  }

  func togglePause() {
    isPaused.toggle()
    let paused = isPaused
    AppState.log.notice("pause toggled: \(paused)")
    cancelTalkBack()
    // Straight to each, so neither waits on the other: the loop's stream can
    // be behind a call when the mode change arrives in it.
    Task { await mentor?.setPaused(paused) }
    Task { await pipeline?.setPaused(paused) }
  }

  func captureNow() {
    Task { await pipeline?.captureNow() }
  }

  // MARK: Setup

  /// The Setup window's page, and whether it walks through the pages after it.
  var setup = SetupState(page: .consent, walksThrough: false)

  /// Whether the Setup window is open, so a page opened into it keeps a first
  /// launch's walk through going: choosing another provider on the model page
  /// asks for consent to it without leaving the walk.
  var setupIsOpen = false

  /// Whether the model page is still needed: a live run missing the
  /// provider's key or the TypeSafe key.
  var needsAPIKey: Bool { !clientMode.isOffline && (!hasAPIKey || !hasTypeSafeKey) }

  /// Opens the Setup window on a page, on its own unless a walk through is
  /// already open, or brings forward an unanswered consent page it shows
  /// (`SetupFlow.opening`).
  func openSetup(on page: SetupPage) {
    setup = SetupFlow.opening(
      page,
      from: setup,
      isOpen: setupIsOpen,
      hasConsent: settings.hasConsent
    )
    windows.open(WindowID.setup)
  }

  // MARK: Consent

  /// Whether the Setup window opens at launch on its consent page: whenever
  /// the person has not allowed Athina to watch and send to the current
  /// disclosure.
  ///
  /// It is the first thing a launch shows, ahead of any permission
  /// (`opensPermissionsAtLaunch`).
  var needsConsentAtLaunch: Bool { !settings.hasConsent }

  /// Whether the Setup window opens at launch on its permissions page: only
  /// once consent is given, so no permission is asked about before it.
  ///
  /// Allow moves on to that page when a permission is missing.
  var opensPermissionsAtLaunch: Bool { settings.hasConsent && needsPermissionsOnboarding }

  /// The consent page's Allow: Athina may watch and send to the provider in
  /// force from now on.
  func allowConsent() {
    let provider = settings.mentor.provider
    AppState.log.notice("consent allowed for \(provider.rawValue, privacy: .public)")
    settings.setConsent(Consent(answer: .allowed, at: clock.date), for: provider)
  }

  /// The consent page's Not Now: nothing is sensed or sent to the provider in
  /// force.
  func declineConsent() {
    let provider = settings.mentor.provider
    AppState.log.notice("consent declined for \(provider.rawValue, privacy: .public)")
    settings.setConsent(Consent(answer: .declined, at: clock.date), for: provider)
  }

  /// Settings > Privacy's Withdraw Consent: nothing is sensed or sent from
  /// now on, whichever provider is chosen later.
  func withdrawConsent() {
    AppState.log.notice("consent withdrawn")
    settings.withdrawConsent(at: clock.date)
  }

  /// What a withdrawal stops on screen at once: listening, the toast and
  /// its callout.
  ///
  /// The pipeline and the loop hear it through the settings.
  private func consentDidChange(to granted: Bool) {
    guard !granted else { return }
    cancelTalkBack()
    if let active = activeSuggestion {
      respond(to: active.id, with: .expired)
    }
  }

  func refreshPermissions() {
    guard !isSample, !controlMode.isHermetic else { return }
    let undetermined = Set(Permission.allCases.filter(PermissionProbe.isUndetermined))
    if undetermined != undeterminedPermissions { undeterminedPermissions = undetermined }
    let fresh = PermissionProbe.current()
    guard fresh != permissions else { return }
    permissions = fresh
    toast.setTalkBackKey(talkBackKey)
    Task { await pipeline?.permissionsMayHaveChanged() }
  }

  func requestPermission(_ permission: Permission) {
    guard !isSample, !controlMode.isHermetic else { return }
    AppState.log.notice("requesting permission \(permission.rawValue, privacy: .public)")
    PermissionProbe.request(permission)
    Task {
      try? await Task.sleep(until: .now + .seconds(1), clock: .continuous)
      refreshPermissions()
    }
  }

  /// What the permissions page offers for a permission right now.
  func permissionAction(for permission: Permission) -> PermissionAction {
    PermissionAction.for(
      permission,
      granted: permissions.isGranted(permission),
      undetermined: undeterminedPermissions.contains(permission)
    )
  }

  /// The permissions page's button: the system's request when it has not
  /// asked yet, otherwise the matching System Settings pane.
  ///
  /// For the two permissions granted there, Athina is registered in the pane's
  /// list first, so it is there to switch on; the system may also show its own
  /// note pointing at the same pane.
  func perform(_ action: PermissionAction, for permission: Permission) {
    guard !isSample, !controlMode.isHermetic else { return }
    switch action {
    case .none:
      return
    case .request:
      requestPermission(permission)
    case .openSystemSettings:
      AppState.log.notice("opening System Settings for \(permission.rawValue, privacy: .public)")
      if permission.isGrantedInSystemSettings {
        PermissionProbe.request(permission)
      }
      PermissionProbe.openSystemSettings(for: permission)
      Task {
        try? await Task.sleep(until: .now + .seconds(1), clock: .continuous)
        refreshPermissions()
      }
    }
  }

  /// Runs one of the menu's commands: chosen from the menu bar extra's menu,
  /// or through the control API.
  func perform(_ command: MenuModel.Command) {
    switch command {
    case .togglePause: togglePause()
    case .captureNow: captureNow()
    case .showLastSuggestion: showLastSuggestion()
    case .answer(let feedback): answerActiveSuggestion(feedback)
    case .openSuggestions: windows.open(WindowID.history)
    case .openPermissions: openSetup(on: .permissions)
    case .openConsent: openSetup(on: .consent)
    case .openSettings(let pane):
      pane.flatMap(SettingsPane.init(rawValue:))?.select()
      windows.openSettings()
    case .openDebugPanel: windows.open(WindowID.debug)
    case .about:
      AppActivation.request()
      // The panel names the app as people know it; the bundle keeps its old name until the
      // app itself is renamed.
      NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Owlside"])
    case .quit: NSApp.terminate(nil)
    }
  }

  /// Delete Everything, returning what it did for Settings > Privacy to say.
  ///
  /// With no journal open nothing can be deleted, so that is said too. The
  /// understanding is forgotten only once the journal is cleared, so a
  /// deletion that fails leaves it beside everything still kept.
  @discardableResult
  func clearJournal() async -> JournalClearOutcome {
    takeDownDeleted()
    await mentor?.journalWillClear()
    guard let pipeline else {
      let outcome = JournalClearOutcome.notOpen(journalError ?? "the journal is not open")
      AppState.log.error("journal not cleared: \(outcome.detail ?? "", privacy: .public)")
      return outcome
    }
    do {
      // The live lists empty themselves as the journal does.
      try await pipeline.clearJournal()
    } catch {
      AppState.log.error("journal not cleared: \(String(describing: error), privacy: .public)")
      return .failed(String(describing: error))
    }
    await mentor?.journalCleared()
    // Again, for what came up while the deletion was under way.
    takeDownDeleted()
    latestObservation = nil
    latestImage = nil
    latestFrameCleared = true
    lastCallout = nil
    lastTranscript = nil
    await refreshJournalStats()
    return .cleared
  }

  /// Forgets what Athina has worked out so far.
  ///
  /// The next call starts a new understanding from what is actually happening.
  func resetUnderstanding() async {
    await mentor?.resetUnderstanding()
    AppState.log.notice("understanding reset")
  }

  func refreshJournalStats() async {
    guard let journal else { return }
    journalStats = try? await journal.stats()
  }

  /// Loads a journaled observation with its thumbnail, for timeline browsing.
  func loadObservation(id: Int64) async -> (ActivityObservation, NSImage?)? {
    guard let journal else { return nil }
    guard let observation = try? await journal.observation(id: id) else { return nil }
    let jpeg = try? await journal.thumbnail(observationID: id)
    return (observation, jpeg.flatMap(NSImage.init(data:)))
  }

  // MARK: API key

  var hasAPIKey: Bool { apiKeyHint != nil }
  /// Whether a TypeSafe key is saved, which triage needs.
  var hasTypeSafeKey: Bool { typeSafeKeyHint != nil }

  /// The last four characters of the saved key for `provider`, the provider
  /// in force or TypeSafe.
  func keyHint(for provider: ModelProvider) -> String? {
    provider == .typeSafe ? typeSafeKeyHint : apiKeyHint
  }

  /// Why the key for `provider` could not be saved, read or removed, in
  /// Athina's words, if it could not.
  func keyError(for provider: ModelProvider) -> String? {
    provider == .typeSafe ? typeSafeKeyError : apiKeyError
  }

  /// The code's own text for `keyError(for:)`, kept for its tooltip.
  func keyErrorDetail(for provider: ModelProvider) -> String? {
    provider == .typeSafe ? typeSafeKeyErrorDetail : apiKeyErrorDetail
  }

  private func setKeyError(_ message: String?, detail: Error? = nil, for provider: ModelProvider) {
    let detail = detail.map { String(describing: $0) }
    if provider == .typeSafe {
      typeSafeKeyError = message
      typeSafeKeyErrorDetail = detail
    } else {
      apiKeyError = message
      apiKeyErrorDetail = detail
    }
  }

  /// Saves a new key for `provider`, the provider in force or TypeSafe, to
  /// the Keychain.
  ///
  /// Returns false when the text is not usable as a key, or when the
  /// Keychain save fails, which `keyError(for:)` then says.
  @discardableResult
  func saveAPIKey(_ raw: String, for provider: ModelProvider) -> Bool {
    guard let key = APIKey.normalized(raw) else { return false }
    do {
      try keyStore.save(key, for: provider)
      setKeyError(nil, for: provider)
      AppState.log.notice(
        """
        \(provider.rawValue, privacy: .public) api key saved \
        (ends in \(APIKey.lastFour(key), privacy: .public))
        """
      )
    } catch {
      setKeyError(
        "The key could not be saved on this Mac. Try again.",
        detail: error,
        for: provider
      )
      AppState.log.error("api key save failed: \(String(describing: error), privacy: .public)")
      Announce.post(keyError(for: provider) ?? "")
    }
    reloadKeyHint()
    Task { await mentor?.apiKeyChanged() }
    return keyError(for: provider) == nil
  }

  /// Deletes the key for `provider`, the provider in force or TypeSafe, from
  /// the Keychain.
  func removeAPIKey(for provider: ModelProvider) {
    do {
      try keyStore.delete(for: provider)
      setKeyError(nil, for: provider)
      AppState.log.notice("\(provider.rawValue, privacy: .public) api key removed")
      Announce.post("Saved \(provider.name) API key removed")
    } catch {
      setKeyError("The saved key could not be removed. Try again.", detail: error, for: provider)
      AppState.log.error("api key removal failed: \(String(describing: error), privacy: .public)")
      Announce.post(keyError(for: provider) ?? "")
    }
    reloadKeyHint()
    Task { await mentor?.apiKeyChanged() }
  }

  /// One tiny request to `provider`, the provider in force or TypeSafe; the
  /// result is the answering model's id or the API's error text.
  func testConnection(for provider: ModelProvider) async -> Result<String, ClaudeClientError> {
    guard let mentor else { return .failure(.transport("Owlside is not running")) }
    return provider == .typeSafe
      ? await mentor.testTriageConnection() : await mentor.testConnection()
  }

  /// Reads the last four characters of the provider in force's key and of
  /// the TypeSafe key off the main thread: the keychain can block on its own
  /// prompt, and the rest of the app must not wait.
  private func reloadKeyHint() {
    let keyStore = keyStore
    let provider = settings.mentor.provider
    Task { [weak self] in
      let outcome = await AppState.hint(for: provider, in: keyStore)
      let typeSafe = await AppState.hint(for: .typeSafe, in: keyStore)
      guard let self else { return }
      switch typeSafe {
      case .success(let hint):
        self.typeSafeKeyHint = hint
      case .failure(let error):
        self.typeSafeKeyHint = nil
        self.setKeyError(
          "The saved key could not be read. Paste it again.",
          detail: error,
          for: .typeSafe
        )
        AppState.log.error(
          "typesafe key read failed: \(String(describing: error), privacy: .public)"
        )
      }
      // A switch while the keychain was read reads again for the new one.
      guard self.settings.mentor.provider == provider else { return }
      switch outcome {
      case .success(let hint):
        self.apiKeyHint = hint
      case .failure(let error):
        self.apiKeyHint = nil
        self.setKeyError(
          "The saved key could not be read. Paste it again.",
          detail: error,
          for: provider
        )
        AppState.log.error("api key read failed: \(String(describing: error), privacy: .public)")
      }
    }
  }

  /// The last four characters of the key for `provider` in `keyStore`, read
  /// off the main thread.
  private static func hint(
    for provider: ModelProvider,
    in keyStore: any KeyStore
  ) async -> Result<String?, Error> {
    do {
      return .success(try await keyStore.loadInBackground(for: provider).map(APIKey.lastFour))
    } catch {
      return .failure(error)
    }
  }

  // MARK: Suggestions

  /// Records feedback for a suggestion, whether it came from the toast, the
  /// history window, or a transcript.
  ///
  /// A non-answer (expiry or closing the toast) is recorded once and never
  /// overwrites anything: closing a re-shown toast just closes it. Tell me more
  /// is recorded once too; re-expanding a folded toast is only a view change
  /// (`SuggestionFeedback.replaces(_:)`, which the journal holds to as well).
  /// Returns the task that journals the feedback, or nil when nothing was
  /// recorded.
  @discardableResult
  func respond(to suggestionID: Int64, with feedback: SuggestionFeedback) -> Task<Void, Never>? {
    let listed = suggestionHistory.first { $0.id == suggestionID }
    // The toast's own copy for one the live list has not had back from the
    // journal yet.
    let suggestion = listed ?? activeSuggestion.flatMap { $0.id == suggestionID ? $0 : nil }
    let onToast = activeSuggestion?.id == suggestionID
    if onToast {
      cancelToastExpiry()
      if feedback != .tellMeMore {
        takeDown()
      }
    }
    guard feedback.replaces(listed?.feedback) else { return nil }
    switch feedback {
    case .notNow:
      if let suggestion {
        let snooze = Snooze(
          bundleID: suggestion.bundleID,
          appName: suggestion.appName,
          category: suggestion.category,
          until: clock.date.addingTimeInterval(settings.mentor.notNowSnooze)
        )
        settings.mentor.snoozes = SuppressionRules.adding(
          snooze,
          to: settings.mentor.snoozes,
          now: clock.date
        )
      }
    case .never:
      if let suggestion {
        let rule = NeverRule(
          bundleID: suggestion.bundleID,
          appName: suggestion.appName,
          category: suggestion.category,
          createdAt: clock.date
        )
        settings.mentor.neverRules = SuppressionRules.adding(rule, to: settings.mentor.neverRules)
      }
    case .tellMeMore, .expired, .expiredUnseen, .dismissed:
      break
    }
    // The toast is gone, so a note in its place says what the answer did;
    // the Suggestions window says it beside the suggestion instead.
    if onToast, let suggestion, let line = consequence(of: feedback, for: suggestion) {
      toast.showNote(line)
    }
    AppState.log.notice(
      "suggestion \(suggestionID) feedback \(feedback.rawValue, privacy: .public)"
    )
    return Task { await mentor?.recordFeedback(suggestionID: suggestionID, feedback: feedback) }
  }

  /// What Not Now or Never for This did to suggestions like this one, and
  /// until when, as the note after the answer and the Suggestions window say
  /// it; nil for any other answer, and once the snooze or the rule it made is
  /// gone.
  func consequence(of feedback: SuggestionFeedback, for suggestion: Suggestion) -> String? {
    // One snooze and one rule per app and category, keyed as their `id`s key them.
    let key = NeverRule(
      bundleID: suggestion.bundleID,
      appName: suggestion.appName,
      category: suggestion.category,
      createdAt: clock.date
    ).id
    var until: String?
    switch feedback {
    case .notNow:
      guard let snooze = settings.mentor.snoozes.first(where: { $0.id == key }),
        snooze.until > clock.date
      else { return nil }
      until =
        Calendar.current.isDate(snooze.until, inSameDayAs: clock.date)
        ? snooze.until.formatted(date: .omitted, time: .shortened)
        : snooze.until.formatted(date: .abbreviated, time: .shortened)
    case .never:
      guard settings.mentor.neverRules.contains(where: { $0.id == key }) else { return nil }
    case .tellMeMore, .expired, .expiredUnseen, .dismissed:
      return nil
    }
    return UserFacing.confirmation(
      of: feedback,
      category: suggestion.category,
      appName: suggestion.appName,
      until: until
    )
  }

  /// The most recent suggestion that was ever on screen.
  ///
  /// One that expired unseen while another toast was talked to stays in the
  /// history but is not the last suggestion: the user never saw it and its
  /// screen is gone.
  var lastShownSuggestion: Suggestion? {
    suggestionHistory.first { $0.feedback != .expiredUnseen }
  }

  /// Answers the suggestion on screen from the menu, the way its buttons
  /// do: the keyboard and VoiceOver reach the menu, never the toast.
  func answerActiveSuggestion(_ feedback: SuggestionFeedback) {
    guard let active = activeSuggestion else { return }
    if feedback == .tellMeMore {
      toast.expand()
      toast.bringToFront()
    }
    respond(to: active.id, with: feedback)
  }

  /// Brings the most recent suggestion back as a toast, for one that was
  /// missed.
  ///
  /// A toast the user asked for stays until answered or closed; its callout
  /// comes back only when the spot still checks out.
  func showLastSuggestion() {
    guard let latest = lastShownSuggestion else { return }
    show(latest, autoExpires: false)
  }

  private func show(_ suggestion: Suggestion, autoExpires: Bool) {
    if let active = activeSuggestion, active.id == suggestion.id {
      cancelToastExpiry()
      toast.bringToFront()
      if !callouts.isVisible {
        placeCallout(for: suggestion)
      }
      return
    }
    if let active = activeSuggestion {
      respond(to: active.id, with: .expired)
    }
    cancelToastExpiry()
    toastHovered = false
    cancelTalkBack()
    activeSuggestion = suggestion
    toast.show(
      suggestion,
      expanded: false,
      exchange: exchange(for: suggestion.id),
      asked: !autoExpires
    )
    // With VoiceOver or Switch Control on, a suggestion waits to be
    // answered or closed instead of timing out while it is being reached.
    if autoExpires, !AppState.assistiveTechnologyIsRunning {
      scheduleToastExpiry(for: suggestion.id, after: settings.mentor.toastTimeout)
    }
    placeCallout(for: suggestion)
  }

  /// Everything that goes with the toast goes with it: the callout and a
  /// recording in progress.
  ///
  /// If the toast was talked to, this is where the exchange ends and a
  /// suggestion held meanwhile may be shown.
  private func takeDown() {
    toast.dismiss()
    callouts.dismiss()
    stopCalloutWatch()
    activeSuggestion = nil
    talkedToSuggestionID = nil
    cancelTalkBack()
    endHold()
  }

  /// Takes the toast down for Delete Everything, journaling nothing about
  /// the suggestion it deletes.
  private func takeDownDeleted() {
    cancelToastExpiry()
    takeDown()
  }

  /// Tells the loop no talked-to toast is up, so a suggestion held for it
  /// is shown if still fresh; while pausing it expires instead.
  private func endHold() {
    let pausing = isPaused
    Task {
      if pausing { await mentor?.expireHeldSuggestion() }
      await mentor?.setTalkingBack(false)
    }
  }

  /// Settles a press that has ended, by `TalkBackPress`: a talked-to toast
  /// keeps the hold and no countdown; otherwise the hold ends and the
  /// countdown the press interrupted resumes.
  private func settlePress(_ match: TranscriptMatcher.Match?, for suggestion: Suggestion) {
    let outcome = TalkBackPress.outcome(
      match: match,
      toastTalkedTo: talkedToSuggestionID == suggestion.id,
      countdownRemaining: toastCountdown.held
    )
    toastCountdown.cancel()
    switch outcome {
    case .talkedTo:
      talkedToSuggestionID = suggestion.id
    case .notAnExchange(let countdown):
      endHold()
      guard let countdown, activeSuggestion?.id == suggestion.id else { return }
      if toastHovered {
        // Held again under the pointer, with what it had.
        toastCountdown.run(for: countdown, from: clock.date)
        toastCountdown.hold(at: clock.date)
      } else {
        scheduleToastExpiry(for: suggestion.id, after: countdown)
      }
    }
  }

  /// The countdown pauses while the pointer is over the toast and resumes
  /// with the remaining time when it leaves.
  private func toastHoverChanged(_ hovering: Bool) {
    toastHovered = hovering
    guard let active = activeSuggestion, !talkBack.keepsToastUp else { return }
    if hovering {
      guard toastCountdown.deadline != nil else { return }
      toastTask?.cancel()
      toastCountdown.hold(at: clock.date)
    } else if let remaining = toastCountdown.held {
      scheduleToastExpiry(for: active.id, after: remaining)
    }
  }

  private func scheduleToastExpiry(for suggestionID: Int64, after timeout: TimeInterval) {
    // An exchange in progress keeps the toast up; nothing schedules its end.
    guard !talkBack.keepsToastUp else { return }
    toastTask?.cancel()
    toastCountdown.run(for: timeout, from: clock.date)
    guard let deadline = toastCountdown.deadline else { return }
    let clock = clock
    toastTask = Task { [weak self] in
      try? await clock.sleep(untilDate: deadline)
      // Still this countdown: not held, cancelled, or run again meanwhile.
      guard !Task.isCancelled,
        let self,
        self.activeSuggestion?.id == suggestionID,
        self.toastCountdown.deadline == deadline
      else { return }
      self.respond(to: suggestionID, with: .expired)
    }
  }

  private func cancelToastExpiry() {
    toastTask?.cancel()
    toastTask = nil
    toastCountdown.cancel()
  }

  // MARK: Callouts

  /// Draws the callout when the suggestion points at a spot and the spot
  /// still checks out, then re-checks once a second while it is up so a
  /// window that moves, loses focus, or changes takes it down. Every
  /// decision is `CalloutAnchor`'s; this gathers the live readings.
  private func placeCallout(for suggestion: Suggestion) {
    callouts.dismiss()
    stopCalloutWatch()
    guard let region = suggestion.region else { return }
    guard settings.mentor.showCallouts else {
      lastCallout = CalloutRecord(
        at: clock.date,
        suggestionID: suggestion.id,
        region: region,
        status: .notShown,
        reason: "callouts are off in Settings"
      )
      return
    }
    // A hermetic run's windows are scripted (`ScriptedObservation`), so
    // there is no real window on screen for a callout to point at.
    guard !controlMode.isHermetic else {
      lastCallout = CalloutRecord(
        at: clock.date,
        suggestionID: suggestion.id,
        region: region,
        status: .notShown,
        reason: "a hermetic run draws no callout"
      )
      return
    }
    calloutTask = Task { [weak self] in
      guard let self else { return }
      let found = await self.observationForCallout(suggestion)
      guard !Task.isCancelled else { return }
      guard let observation = found else {
        self.lastCallout = CalloutRecord(
          at: self.clock.date,
          suggestionID: suggestion.id,
          region: region,
          status: .notShown,
          reason: "the frame is no longer in the journal"
        )
        return
      }
      var witness = CalloutWitness(region: region.rect, original: observation)
      // A frame kept since the suggestion was made already says whether the text is still there.
      if let latest = self.latestObservation, latest.id != observation.id {
        guard witness.observe(latest) else {
          self.lastCallout = CalloutRecord(
            at: self.clock.date,
            suggestionID: suggestion.id,
            region: region,
            status: .notShown,
            reason: CalloutRejection.contentChanged.label
          )
          return
        }
      }
      // Near duplicates of that frame since it was kept confirm the screen too,
      // so a suggestion brought back on an untouched screen gets its callout.
      if let lastNearDuplicateAt = self.lastNearDuplicateAt {
        witness.noteDroppedCapture(at: lastNearDuplicateAt)
      }
      self.calloutWitness = witness
      var shown = false
      while !Task.isCancelled {
        let result = await self.resolveAnchor(
          region,
          observation: observation,
          confirmedAt: self.calloutWitness?.confirmedAt
        )
        guard !Task.isCancelled, self.activeSuggestion?.id == suggestion.id else { return }
        switch result {
        case .success(let placement):
          if !shown || self.callouts.placement != placement {
            self.callouts.show(placement, kind: NoteKind(suggestion.category))
            self.toast.bringToFront()
          }
          if self.lastCallout?.status != .shown || self.lastCallout?.suggestionID != suggestion.id
            || self.lastCallout?.placement != placement
          {
            self.lastCallout = CalloutRecord(
              at: self.clock.date,
              suggestionID: suggestion.id,
              region: region,
              placement: placement,
              status: .shown
            )
          }
          if !shown {
            shown = true
            AppState.log.notice(
              """
              callout shown for suggestion \(suggestion.id) at \
              \(Formatting.rect(placement.screenRect), privacy: .public)
              """
            )
            if !suggestion.calloutShown {
              await self.noteCalloutShown(suggestionID: suggestion.id)
            }
          }
        case .failure(let rejection):
          self.callouts.dismiss()
          let record = CalloutRecord(
            at: self.clock.date,
            suggestionID: suggestion.id,
            region: region,
            status: shown ? .takenDown : .notShown,
            reason: rejection.label
          )
          self.lastCallout = record
          self.calloutWitness = nil
          AppState.log.notice(
            "callout for suggestion \(suggestion.id) \(record.summary, privacy: .public)"
          )
          return
        }
        try? await self.clock.sleep(for: .seconds(1))
      }
    }
  }

  private func stopCalloutWatch() {
    calloutTask?.cancel()
    calloutTask = nil
    calloutWitness = nil
  }

  /// Every kept frame goes to the witness: one of the same window that no
  /// longer shows the framed text in place takes the callout down.
  private func checkCalloutContent(against latest: ActivityObservation) {
    guard var witness = calloutWitness, let active = activeSuggestion, let region = active.region
    else { return }
    if witness.observe(latest) {
      calloutWitness = witness
      return
    }
    callouts.dismiss()
    stopCalloutWatch()
    let record = CalloutRecord(
      at: clock.date,
      suggestionID: active.id,
      region: region,
      status: .takenDown,
      reason: CalloutRejection.contentChanged.label
    )
    lastCallout = record
    AppState.log.notice("callout for suggestion \(active.id) \(record.summary, privacy: .public)")
  }

  /// A capture the pipeline dropped as a near duplicate confirms the screen
  /// under the callout is unchanged, when the frame it duplicates is a witness.
  private func noteCadence(_ status: CadenceStatus) {
    defer { lastDroppedCount = status.droppedCount }
    guard status.droppedCount > lastDroppedCount else { return }
    let at = status.lastCaptureAt ?? clock.date
    lastNearDuplicateAt = at
    guard var witness = calloutWitness else { return }
    witness.noteDroppedCapture(at: at)
    calloutWitness = witness
  }

  /// The observation the suggestion was made from: the latest one when it
  /// still is, otherwise the journal's copy.
  private func observationForCallout(_ suggestion: Suggestion) async -> ActivityObservation? {
    guard let id = suggestion.observationID else { return nil }
    if let latest = latestObservation, latest.id == id { return latest }
    return try? await journal?.observation(id: id)
  }

  private func resolveAnchor(
    _ region: CalloutRegion,
    observation: ActivityObservation,
    confirmedAt: Date?
  ) async -> Result<CalloutPlacement, CalloutRejection> {
    // A pause holds from the moment it is asked for, before the mode it
    // brings arrives.
    let sensing = isPaused ? SensingMode.paused : mode
    if let refusal = CalloutAnchor.refusal(in: sensing) { return .failure(refusal) }
    let live = CalloutAnchor.Live(
      frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
      focus: await tracker?.peekWindow(),
      displays: NSScreen.currentDisplays,
      now: clock.date
    )
    return CalloutAnchor.resolve(region, for: observation, live: live, confirmedAt: confirmedAt)
  }

  private func displayConfigurationChanged() {
    guard callouts.isVisible, let record = lastCallout else { return }
    callouts.dismiss()
    stopCalloutWatch()
    lastCallout = CalloutRecord(
      at: clock.date,
      suggestionID: record.suggestionID,
      region: record.region,
      status: .takenDown,
      reason: CalloutRejection.displayChanged.label
    )
  }

  /// Persists that the callout was drawn, which the history's live list
  /// picks up, and marks the toast's copy.
  private func noteCalloutShown(suggestionID: Int64) async {
    guard let mentor else { return }
    guard let updated = await mentor.noteCalloutShown(suggestionID: suggestionID) else { return }
    if activeSuggestion?.id == suggestionID {
      activeSuggestion?.calloutShown = updated.calloutShown
    }
  }

  // MARK: Talking back

  /// The exchange about one suggestion, oldest first, with `latest` in it
  /// when the live list has not had it back from the journal yet.
  func exchange(for suggestionID: Int64, including latest: FollowUp? = nil) -> [FollowUp] {
    var exchange = followUps.filter { $0.suggestionID == suggestionID && $0.id != latest?.id }
    if let latest, latest.suggestionID == suggestionID { exchange.append(latest) }
    return exchange.sorted {
      $0.timestamp != $1.timestamp ? $0.timestamp < $1.timestamp : $0.id < $1.id
    }
  }

  /// The talk-back hotkey for the toast's hint, once everything it needs is in place.
  var talkBackKey: String? {
    guard let key = settings.mentor.pushToTalkHotKey,
      speechAvailability.isAvailable,
      permissions.voiceGranted
    else { return nil }
    return key.displayString
  }

  /// Whether an assistive technology that moves through the interface
  /// element by element is on, so nothing should time out under it.
  static var assistiveTechnologyIsRunning: Bool {
    NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
  }

  /// The menu command that sets talking back up, when it is not yet usable
  /// for a reason the person can fix.
  var talkBackAction: MenuModel.StatusAction? {
    // Nothing is set up, and no permission asked about, before consent.
    guard settings.hasConsent, speechAvailability.isAvailable else { return nil }
    if settings.mentor.pushToTalkHotKey == nil {
      return MenuModel.StatusAction(
        title: "Set Up Talk Back…",
        command: .openSettings(pane: SettingsPane.general.rawValue)
      )
    }
    if !permissions.voiceGranted {
      return MenuModel.StatusAction(title: "Set Up Talk Back…", command: .openPermissions)
    }
    return nil
  }

  /// The menu command that lets Athina watch, before the person has allowed
  /// it, or that lets the mentor loop run, when a missing key holds it.
  var menuStatusAction: MenuModel.StatusAction? {
    if !settings.hasConsent {
      return MenuModel.StatusAction(title: "Allow Watching…", command: .openConsent)
    }
    guard !clientMode.isOffline else { return nil }
    switch mentorStatus.availability {
    case .noAPIKey:
      return MenuModel.StatusAction(
        title: "Add API Key…",
        command: .openSettings(pane: SettingsPane.models.rawValue)
      )
    case .noTriageKey:
      return MenuModel.StatusAction(
        title: "Add TypeSafe Key…",
        command: .openSettings(pane: SettingsPane.models.rawValue)
      )
    case .noConsent, .ready, .disabled, .capReached:
      return nil
    }
  }

  /// The menu bar item's menu, which the menu bar extra draws and the
  /// control API reads.
  var menuModel: MenuModel {
    MenuModel(
      MenuModel.State(
        statusLines: [
          statusLine, settingsSaveLine, clientModeLine, clockLine, launchRefusalsLine, controlLine,
        ]
        .compactMap { $0 },
        mentor: menuStatusAction.map { .action($0) } ?? .line(mentorLine),
        answerLine: MenuModel.answerLine(calls: callLog, now: clock.date),
        mentorContextLine: mentorContextLine,
        understandingLine: understandingLine,
        talkBack: talkBackAction.map { .action($0) } ?? .line(talkBackLine),
        isPaused: isPaused,
        pauseShortcut: settings.pauseShortcut,
        capturesFrames: mode.capturesFrames,
        hasLastSuggestion: lastShownSuggestion != nil,
        hasActiveSuggestion: activeSuggestion != nil,
        showsDebugPanel: settings.showDebugPanel
      )
    )
  }

  /// Opens Athina's windows for code outside any view: the menu's commands,
  /// which a hermetic run's control API runs with no menu bar extra up.
  /// `AthinaApp` hands it the app's own actions as it builds its scenes.
  let windows = WindowOpener()

  /// One line for the menu on talking back: how to do it, or what it needs.
  var talkBackLine: String {
    guard settings.hasConsent else { return "Talk back: off until you allow watching" }
    if case .unavailable = speechAvailability {
      return "Talk back: speech is not understood in this language"
    }
    guard let key = settings.mentor.pushToTalkHotKey else { return "Talk back: no shortcut set" }
    if !permissions.voiceGranted { return "Talk back: needs Microphone and Speech Recognition" }
    if isRunning, !pushToTalkRegistered {
      return "Talk back: another app uses \(key.displayString)"
    }
    switch talkBack {
    case .listening: return "Talk back: listening…"
    case .waiting: return "Talk back: waiting for Owlside to finish…"
    case .thinking: return "Talk back: Owlside is thinking…"
    case .idle: return "Talk back: hold \(key.displayString)"
    }
  }

  /// The loop hears when an exchange begins, so a suggestion that arrives
  /// before the talked-to toast is closed (`takeDown`) waits instead of
  /// replacing it.
  ///
  /// The microphone records only while talk-back shows listening: leaving
  /// listening ends a recording that is still capturing.
  private func setTalkBack(_ state: TalkBackState) {
    let listening = if case .listening = state { true } else { false }
    if !listening, listener.isListening {
      listener.cancel()
    }
    let begins = talkBack == .idle && state != .idle
    talkBack = state
    toast.setTalkBack(state)
    if begins {
      Task { await mentor?.setTalkingBack(true) }
    }
  }

  /// The toast says when the question is waiting for the mentor's current
  /// call to return, and when it has been asked.
  private func syncTalkBack(with status: MentorStatus) {
    switch talkBack {
    case .thinking(let question) where status.pendingFollowUp?.question == question:
      setTalkBack(.waiting(question: question))
    case .waiting(let question) where status.pendingFollowUp == nil:
      setTalkBack(.thinking(question: question))
    case .idle, .listening, .waiting, .thinking:
      break
    }
  }

  /// The key went down: bring up the suggestion to talk to, and listen.
  ///
  /// A question still waiting its turn is withdrawn; the new one takes its
  /// place.
  private func pushToTalkPressed() {
    guard talkBack.acceptsAQuestion else { return }
    guard settings.hasConsent else {
      toast.showNote(AppState.notListeningNote(for: .waitingForConsent), untilClicked: true)
      return
    }
    guard activeSuggestion != nil || lastShownSuggestion != nil else {
      toast.showNote("Nothing to reply to yet: Owlside has not made a suggestion.")
      return
    }
    if case .unavailable(let reason) = speechAvailability {
      toast.showNote(reason)
      return
    }
    refreshPermissions()
    guard permissions.voiceGranted else {
      let missing = Permission.optional.filter { !permissions.isGranted($0) }
      let asking = missing.contains { undeterminedPermissions.contains($0) }
      for permission in missing {
        requestPermission(permission)
      }
      // The system shows its own request only for a permission it has
      // never asked about; otherwise the answer is in System Settings.
      toast.showNote(
        asking
          ? """
          Owlside needs Microphone and Speech Recognition to hear you. Answer the system's \
          request, then hold the shortcut again.
          """
          : """
          Owlside needs Microphone and Speech Recognition to hear you. Choose Set Up Talk \
          Back in the Owlside menu to allow them.
          """,
        untilClicked: true
      )
      return
    }
    guard mode.isActive, !isPaused else {
      // A pause holds from the moment it is asked for, before the mode it
      // brings arrives.
      toast.showNote(
        AppState.notListeningNote(for: isPaused ? .paused : mode),
        untilClicked: true
      )
      return
    }
    guard let suggestion = suggestionToTalkTo() else { return }
    do {
      try listener.start { [weak self] partial in
        guard let self, case .listening = self.talkBack else { return }
        self.setTalkBack(.listening(partial: partial))
      }
    } catch {
      AppState.log.error(
        "listening failed to start: \(String(describing: error), privacy: .public)"
      )
      toast.showNote(
        "Owlside could not start listening. Hold the shortcut to try again.",
        untilClicked: true
      )
      return
    }
    presses += 1
    AppState.log.notice("listening for suggestion \(suggestion.id)")
    if case .waiting = talkBack {
      Task { await mentor?.withdrawFollowUp() }
    }
    setTalkBack(.listening(partial: ""))
    let clock = clock
    listeningLimitTask = Task { [weak self] in
      try? await clock.sleep(for: .seconds(SpeechListener.maxDuration))
      guard !Task.isCancelled, let self, case .listening = self.talkBack else { return }
      self.pushToTalkReleased()
    }
  }

  /// Why a press is not listening while sensing does not run, and what lets
  /// it listen.
  private static func notListeningNote(for mode: SensingMode) -> String {
    switch mode {
    case .paused:
      """
      Owlside is paused, so it is not listening. Choose Resume Watching in the Owlside menu, then \
      hold the shortcut again.
      """
    case .excluded:
      """
      Owlside is not watching the app in front, so it is not listening. Switch to another app, \
      then hold the shortcut again.
      """
    case .waitingForPermissions:
      """
      Owlside is waiting for permissions, so it is not listening. Choose Permissions in the \
      Owlside menu.
      """
    case .waitingForConsent:
      """
      Owlside is not listening: it is not allowed to watch. Choose Allow Watching in the Owlside \
      menu.
      """
    case .idle:
      "Owlside is idle, so it is not listening. Hold the shortcut again in a moment."
    case .stopped, .watching, .accessibilityOnly, .screenOnly:
      """
      Owlside is not watching right now, so it is not listening. Hold the shortcut again in a \
      moment.
      """
    }
  }

  /// The suggestion a reply is about: the toast that is up, or the most recent
  /// suggestion brought back as a toast that stays until it is closed.
  ///
  /// An exchange keeps the toast up, like expanding it, so its countdown stops;
  /// what was left of it is kept in case nothing is heard. Nil, with a note,
  /// when Athina has not made a suggestion yet.
  private func suggestionToTalkTo() -> Suggestion? {
    let suggestion: Suggestion
    if let active = activeSuggestion {
      suggestion = active
    } else if let latest = lastShownSuggestion {
      suggestion = latest
      show(latest, autoExpires: false)
    } else {
      toast.showNote("Nothing to reply to yet: Owlside has not made a suggestion.")
      return nil
    }
    toastTask?.cancel()
    toastCountdown.hold(at: clock.date)
    return suggestion
  }

  /// Whether the debug panel's Talk back field may send now.
  var canTalkBackTyped: Bool {
    settings.hasConsent && talkBack.acceptsAQuestion
      && (activeSuggestion != nil || lastShownSuggestion != nil)
  }

  /// The debug panel's Talk back field: typed words take the path a released
  /// key does, from transcript matching to the follow-up call, the answer in
  /// the toast.
  ///
  /// It is how the follow-up path is checked, and a follow-up fixture recorded,
  /// on a Mac without a microphone grant.
  func talkBack(typed text: String) {
    guard canTalkBackTyped, let suggestion = suggestionToTalkTo() else { return }
    AppState.log.notice("typed talk-back for suggestion \(suggestion.id)")
    if case .waiting = talkBack {
      Task { await mentor?.withdrawFollowUp() }
    }
    // A press before the reply is taken takes its place.
    let press = presses
    Task {
      guard presses == press else { return }
      await act(on: text, for: suggestion, press: press)
    }
  }

  /// The key came up: finish the transcript and act on it.
  ///
  /// A press is released once: while its transcript is finished, another
  /// release, or the time limit, does nothing to it.
  private func pushToTalkReleased() {
    guard case .listening = talkBack, releasedPress != presses else { return }
    releasedPress = presses
    listeningLimitTask?.cancel()
    listeningLimitTask = nil
    let suggestion = activeSuggestion
    let press = presses
    transcriptTask = Task { [weak self] in
      guard let self else { return }
      let text = await self.listener.finish()
      guard !Task.isCancelled, self.presses == press else { return }
      self.transcriptTask = nil
      await self.handleTranscript(text, for: suggestion, press: press)
    }
  }

  /// Ends the exchange: the recording is dropped, a transcript still being
  /// finalized is ignored, and a question waiting its turn is withdrawn.
  ///
  /// A follow-up call already in flight completes and its answer is journaled,
  /// unless Delete Everything came meanwhile.
  /// A recording cut short counts as nothing heard.
  private func cancelTalkBack() {
    listeningLimitTask?.cancel()
    listeningLimitTask = nil
    transcriptTask?.cancel()
    transcriptTask = nil
    listener.cancel()
    let state = talkBack
    if state != .idle {
      setTalkBack(.idle)
    }
    switch state {
    case .listening:
      if let active = activeSuggestion {
        settlePress(nil, for: active)
      } else {
        endHold()
      }
    case .waiting, .thinking:
      Task { await mentor?.withdrawFollowUp() }
    case .idle:
      break
    }
  }

  private func handleTranscript(
    _ text: String?,
    for suggestion: Suggestion?,
    press: Int
  ) async {
    guard case .listening = talkBack else { return }
    guard let suggestion, activeSuggestion?.id == suggestion.id else {
      setTalkBack(.idle)
      return
    }
    await act(on: text, for: suggestion, press: press)
  }

  /// What a transcript, heard or typed, does: one of the toast's answers, or
  /// one follow-up question whose answer lands in the toast.
  ///
  /// Either makes the toast a talked-to one that stays up, and holds new
  /// suggestions, until it is closed. A press that heard nothing is not an
  /// exchange: the toast gets back whatever countdown it had, and nothing is
  /// held for it.
  ///
  /// `press` is the press it began with: once a newer one has started, an
  /// answer that comes back does nothing.
  private func act(on text: String?, for suggestion: Suggestion, press: Int) async {
    let match = text.flatMap(TranscriptMatcher.match)
    setTalkBack(.idle)
    settlePress(match, for: suggestion)
    guard let text, let match else {
      lastTranscript = TranscriptRecord(at: clock.date, text: text ?? "", handling: "nothing heard")
      toast.showNote(
        "Owlside did not catch that. Hold the shortcut and speak again.",
        untilClicked: true
      )
      return
    }
    switch match {
    case .answer(let feedback):
      lastTranscript = TranscriptRecord(
        at: clock.date,
        text: text,
        handling: "answered: \(feedback.label)"
      )
      AppState.log.notice("transcript answered \(feedback.rawValue, privacy: .public)")
      if feedback == .tellMeMore { toast.expand() }
      respond(to: suggestion.id, with: feedback)
      if activeSuggestion?.id == suggestion.id {
        Task { await mentor?.setTalkingBack(true) }
      }
    case .question(let question):
      lastTranscript = TranscriptRecord(at: clock.date, text: text, handling: "asked Owlside")
      AppState.log.notice("transcript asked the mentor")
      setTalkBack(.thinking(question: question))
      guard let mentor else {
        setTalkBack(.idle)
        return
      }
      guard let followUp = await mentor.askFollowUp(about: suggestion, question: question) else {
        // Dropped unasked, as a question about a deleted suggestion is.
        if talkBack == .thinking(question: question) { setTalkBack(.idle) }
        return
      }
      guard presses == press, activeSuggestion?.id == suggestion.id,
        talkBack == .thinking(question: question) || talkBack == .waiting(question: question)
      else { return }
      setTalkBack(.idle)
      toast.setExchange(
        exchange(for: suggestion.id, including: followUp),
        provider: settings.mentor.provider
      )
    }
  }

  // MARK: Presentation helpers

  /// Which variant of the mark the menu bar draws.
  ///
  /// The decision itself is a pure function in `MenuBarMark`, so it is covered
  /// by tests and so choosing a different set later changes one table rather
  /// than the app.
  var menuBarMark: MenuBarMark {
    MenuBarMark.resolve(
      mode: mode,
      availability: mentorStatus.availability,
      offline: clientMode.isOffline
    )
  }

  var statusLine: String {
    switch mode {
    case .watching, .screenOnly, .accessibilityOnly:
      if let focus { return "Watching \(focus.appName)" }
      return "Watching"
    case .idle: return "Idle, waiting for input"
    case .paused: return "Paused"
    case .excluded: return "Not watching \(focus?.appName ?? "excluded app")"
    case .waitingForPermissions: return "Waiting for permissions"
    case .waitingForConsent: return "Not watching until you allow it"
    case .stopped: return journalError == nil ? "Starting…" : "Stopped: cannot save what it sees"
    }
  }

  /// One line for the menu while the settings cannot be saved, or nil.
  var settingsSaveLine: String? {
    settingsSaveFailure == nil ? nil : "Settings not saved: Owlside reopens with the earlier ones"
  }

  /// A short word beside the menu bar icon while calls are not plain live
  /// ones, so a replay is never mistaken for the real thing, with how fast
  /// its clock runs when that is not real time.
  var clientModeBadge: String? {
    switch clientMode {
    case .live: nil
    case .record: "Recording"
    case .replay, .invalid: clockScale.map { "Replay \(Formatting.multiplier($0))" } ?? "Replay"
    }
  }

  // MARK: Clock control

  /// How many times real time a replay's clock runs, or nil at real time.
  var clockScale: Double? {
    guard let clockControl, clockControl.scale != 1 else { return nil }
    return clockControl.scale
  }

  /// One line for the menu on the clock, or nil while it is plain real time.
  var clockLine: String? {
    var parts: [String] = []
    if let scale = clockScale {
      parts.append("\(Formatting.multiplier(scale)) real time")
    } else if clockMode.refusal != nil {
      parts.append("real time")
    }
    if clockMovedAhead > 0 {
      parts.append("moved ahead \(ClockInterval.description(of: clockMovedAhead))")
    }
    if let refusal = clockMode.refusal { parts.append(refusal) }
    return parts.isEmpty ? nil : "Clock: \(parts.joined(separator: ", "))"
  }

  /// For the log at launch.
  private var clockLog: String {
    switch clockMode {
    case .system: "real time"
    case .refused(let reason): "real time, refused: \(reason)"
    case .replay(let scale, _, let refusal):
      """
      replay clock at \(Formatting.multiplier(scale)) real time, moved ahead \
      \(ClockInterval.description(of: clockMovedAhead)), now \
      \(ClockFormat.dayAndTime(clock.date))
      """
        + (refusal.map { ", refused: \($0)" } ?? "")
    }
  }

  /// Moves a replay's clock ahead by `seconds`, as if that much time went by at
  /// once with the Mac awake in whatever mode Athina is in: a wait due in it
  /// ends, and while watching it counts as active use.
  ///
  /// False, changing nothing, outside a replay or for an interval `ClockMode`
  /// does not accept.
  @discardableResult
  func advanceClock(by seconds: TimeInterval) -> Bool {
    guard let clockControl, ClockMode.accepts(advance: seconds) else { return false }
    clockControl.advance(by: .seconds(seconds))
    clockMovedAhead = clockControl.movedAhead.timeInterval
    AppState.log.notice(
      """
      clock moved ahead \(ClockInterval.description(of: seconds), privacy: .public): \
      \(self.clockLog, privacy: .public)
      """
    )
    return true
  }

  /// Why `advanceClock(by:)` would change nothing, or nil when it would move
  /// the clock.
  func advanceRefusal(by seconds: TimeInterval) -> String? {
    guard clockControl != nil else { return "this launch has no replay clock" }
    guard ClockMode.accepts(advance: seconds) else {
      return
        "the clock moves ahead by more than nothing and up to \(ClockInterval.description(of: ClockMode.maxAdvance))"
    }
    return nil
  }

  // MARK: Control API

  /// One line for the menu when `--control` was refused or could not
  /// listen, or nil.
  var controlLine: String? {
    if let refusal = controlMode.refusal { return "Control API refused: \(refusal)" }
    return controlFailure.map { "Control API failed: \($0)" }
  }

  // MARK: Launch files

  /// Every launch flag that was refused and has no line of its own, in the
  /// order they were found: the file flags, then the replay latency.
  ///
  /// A refused clock flag is on the Clock line instead.
  var launchRefusals: [String] {
    launchFiles.refusals + [replayLatency.refusal].compactMap { $0 }
  }

  /// One line for the menu when a launch flag was refused, or nil.
  var launchRefusalsLine: String? {
    launchRefusals.isEmpty ? nil : "Refused: \(launchRefusals.joined(separator: "; "))"
  }

  /// For the log at launch.
  private var launchFilesLog: String {
    var line =
      """
      data in \
      \(launchFiles.dataDirectory.path)\(clientMode.isOffline ? " (this launch only)" : ""), \
      settings from \(launchFiles.settingsSource.path)
      """
    if !launchFiles.refusals.isEmpty {
      line += ", refused: \(launchFiles.refusals.joined(separator: "; "))"
    }
    return line
  }

  /// One line for the menu saying where calls go, or nil when they are live.
  var clientModeLine: String? {
    switch clientMode {
    case .live:
      return nil
    case .record(let directory):
      if let reason = recordingUnavailableReason { return "Recording unavailable: \(reason)" }
      return "Recording model calls to \(Formatting.path(directory))"
    case .invalid(let reason):
      return "Calls refused: \(reason)"
    case .replay:
      guard let summary = replaySummary else { return "Replay mode" }
      if let reason = summary.unavailableReason { return "Replay unavailable: \(reason)" }
      let folder = summary.directory.pathComponents.suffix(2).joined(separator: "/")
      var line =
        "Replaying \(Plural.count(summary.total, "recorded call", "recorded calls")) from \(folder)"
      if summary.staleCount > 0 {
        line +=
          summary.allowStale
          ? ", \(summary.staleCount) stale allowed" : ", \(summary.staleCount) stale refused"
      }
      return line
    }
  }

  /// For the log at launch.
  private var clientModeLog: String {
    var line =
      switch clientMode {
      case .live: "live"
      case .record(let directory):
        recordingUnavailableReason.map { "refused: \($0)" }
          ?? "live, recording to \(directory.path)"
      case .replay(let directory, let allowStale):
        """
        replaying from \(directory.path)\(allowStale ? ", stale fixtures allowed" : ""), \
        \(replayLatency.latency.rawValue) latency
        """
      case .invalid(let reason): "refused: \(reason)"
      }
    if let refusal = replayLatency.refusal { line += ", refused: \(refusal)" }
    return line
  }

  /// One line for the menu: spend this hour against the cap, or why the loop is off.
  var mentorLine: String {
    if clientMode.isOffline {
      return settings.mentor.enabled ? "Owlside: replay mode, nothing billed" : "Owlside: off"
    }
    switch mentorStatus.availability {
    case .ready, .capReached:
      let spend = Formatting.dollars(mentorStatus.spendThisHour)
      let cap = Formatting.dollars(settings.mentor.hourlySpendCap)
      let line =
        "Owlside: \(spend) of \(cap) this hour via \(settings.mentor.provider.name) and TypeSafe"
      if case .capReached = mentorStatus.availability {
        return "\(line), limit reached"
      }
      if mentorStatus.isCadenceSlowed {
        let longer = Formatting.multiplier(mentorStatus.cadenceMultiplier)
        return "\(line), waiting \(longer) longer to stay under the limit"
      }
      return line
    case .disabled: return "Owlside: off"
    case .noConsent: return "Owlside: not allowed to send"
    case .noAPIKey: return "Owlside: no \(settings.mentor.provider.name) API key"
    case .noTriageKey: return "Owlside: no TypeSafe API key"
    }
  }

  /// One line for the menu saying where the declared contexts put the current
  /// activity, or nil when contexts have nothing to say: they are not being
  /// enforced.
  ///
  /// A verdict is only shown while it is still about the frontmost app and was
  /// reached under enforcement, because the record is rewritten only when
  /// triage runs and most observations hold before that.
  var mentorContextLine: String? {
    let mentor = settings.mentor
    guard mentor.onlyMentorInsideContexts else { return nil }
    var notJudgedYet: String {
      if mentor.contexts.isEmpty { return "Context: none declared, so Owlside stays quiet" }
      guard let appName = focus?.appName else { return "Context: not judged yet" }
      return "Context: not yet judged in \(appName)"
    }
    guard let record = mentorStatus.lastContext, record.appName == focus?.appName else {
      return notJudgedYet
    }
    switch record.placement {
    case .notEnforced:
      return notJudgedYet
    case .inside(let match):
      return "Context: \(match.label)"
    case .outside(let exclusion):
      return "Context: out, \(exclusion.label)"
    }
  }

  /// One line for the menu: what Athina currently thinks the user is working
  /// toward, so the inference is visible without opening anything.
  ///
  /// A goal sentence can run long and a menu item widens to fit it, so it is
  /// cut here; the debug panel shows the whole thing. Nil, so the menu shows no
  /// goal line, while Athina is off or has no key and nothing works one out.
  var understandingLine: String? {
    guard mentorStatus.availability.formsUnderstanding else { return nil }
    guard let goal = mentorStatus.understanding?.content.primaryGoal else {
      return "Goal: not worked out yet"
    }
    return "Goal: \(Formatting.clipped(goal.goal, to: 64))"
  }

  // MARK: Private

  private func handle(_ event: SensingEvent) {
    switch event {
    case .observation(let observation):
      latestObservation = observation
      latestImage = observation.frame.jpeg.flatMap(NSImage.init(data:))
      latestFrameCleared = false
      lastNearDuplicateAt = nil
      checkCalloutContent(against: observation)
    case .focusChanged(let context):
      focus = context
    case .modeChanged(let newMode):
      mode = newMode
      AppState.log.notice("mode: \(newMode.rawValue, privacy: .public)")
      if !newMode.isActive {
        cancelTalkBack()
      }
      refreshPermissions()
    case .event:
      // The timeline's live list has it from the journal.
      break
    case .cadence(let status):
      noteCadence(status)
      if status != cadence { cadence = status }
    }
    if case .on = controlMode { controlEvents.append(event) }
  }

  /// What the mentor loop publishes, handled as it arrives.
  func handle(_ event: MentorEvent) {
    switch event {
    case .status(let status):
      if status != mentorStatus { mentorStatus = status }
      syncTalkBack(with: status)
    case .suggestion(let suggestion):
      if MentorScheduler.mayStillShow(consented: settings.hasConsent, paused: isPaused) {
        show(suggestion, autoExpires: true)
      } else {
        respond(to: suggestion.id, with: .expiredUnseen)
      }
    case .followUp(let followUp):
      if activeSuggestion?.id == followUp.suggestionID {
        toast.setExchange(
          exchange(for: followUp.suggestionID, including: followUp),
          provider: settings.mentor.provider
        )
      }
    case .feedback, .call, .event:
      // The live lists have these from the journal.
      break
    }
    if case .on = controlMode { controlEvents.append(event) }
  }

  /// Keeps how the latest settings save went: one that failed is said in
  /// Settings and in the menu until a later one succeeds.
  private func settingsWritten(_ error: (any Error)?) {
    guard let error else {
      if settingsSaveFailure != nil { AppState.log.notice("settings saved again") }
      settingsSaveFailure = nil
      return
    }
    AppState.log.error("settings not saved: \(String(describing: error), privacy: .public)")
    if settingsSaveFailure == nil { Announce.post(SettingsSaveFailureSection.sentence) }
    settingsSaveFailure = String(describing: error)
  }
}

/// The journal could not be read, since it never opened.
struct JournalUnavailable: Error, CustomStringConvertible {
  let reason: String
  var description: String { reason }
}
