import AthinaCore
import ComposableArchitecture
import CoreGraphics
import Foundation
import OSLog

/// The last callout decision, for the debug panel.
public struct CalloutRecord: Equatable, Sendable {
  /// What became of the callout.
  public enum Status: String, Sendable {
    /// It is drawn.
    case shown
    /// It was never drawn.
    case notShown = "not shown"
    /// It was drawn and has come down.
    case takenDown = "taken down"
  }

  /// When it was decided.
  public var at: Date
  /// The suggestion it was for.
  public var suggestionID: Int64
  /// The spot the suggestion pointed at.
  public var region: CalloutRegion
  /// Where it was drawn, or nil when it was not.
  public var placement: CalloutPlacement?
  /// What became of it.
  public var status: Status
  /// Why it was not shown or was taken down.
  public var reason: String?

  /// Creates a record of one decision.
  public init(
    at: Date,
    suggestionID: Int64,
    region: CalloutRegion,
    placement: CalloutPlacement? = nil,
    status: Status,
    reason: String? = nil
  ) {
    self.at = at
    self.suggestionID = suggestionID
    self.region = region
    self.placement = placement
    self.status = status
    self.reason = reason
  }

  /// "taken down: window moved", for the log.
  public var summary: String {
    reason.map { "\(status.rawValue): \($0)" } ?? status.rawValue
  }
}

/// The callout over the spot a suggestion points at: whether it is drawn
/// when its toast is shown, the check once a second while it is up, the
/// witnesses that keep it up, and every reason it comes down.
///
/// Every decision is `CalloutAnchor`'s and `CalloutWitness`'s; this gathers
/// what they decide on, and `CalloutController` draws what `State.drawing`
/// says. The watch is main's one loop as a chain of steps under one cancel id,
/// each taken in the turn the loop took it, since an effect cannot read the
/// state the loop read between them: it begins a turn after the show and is
/// never cancelled before it has read the observation, which it then writes
/// down whatever came meanwhile; the check reads what the screen was
/// confirmed at and the app in front before it asks for the window, and the
/// displays and the time once it has it. The journal's copy of the frame and
/// noting that the callout was drawn are the parent's to fetch and record.
@Reducer
public struct CalloutFeature {
  /// What decides whether a callout may be drawn at all, as the parent reads
  /// it when the toast is shown.
  public struct Readiness: Equatable, Sendable {
    /// Whether Settings > Mentoring shows callouts on screen.
    public var showsCallouts: Bool
    /// Whether this is a hermetic run, whose windows are scripted
    /// (`ScriptedObservation`), so there is no real window to point at.
    public var isHermetic: Bool

    /// Creates what one show finds.
    public init(showsCallouts: Bool, isHermetic: Bool) {
      self.showsCallouts = showsCallouts
      self.isHermetic = isHermetic
    }
  }

  /// What the overlay draws.
  public struct Drawing: Equatable, Sendable {
    /// Where the spot is.
    public var placement: CalloutPlacement
    /// The kind of the note it belongs to, whose tile marks it.
    public var kind: NoteKind

    /// Creates a drawing of a placement for a note of a kind.
    public init(placement: CalloutPlacement, kind: NoteKind) {
      self.placement = placement
      self.kind = kind
    }
  }

  /// What the overlay has been asked to do, each counted, since it is asked
  /// to draw a spot it already shows, and to order out when nothing is up,
  /// as the check asks.
  public struct Panel: Equatable, Sendable {
    /// Times it was asked to draw `State.drawing`.
    public var drawn = 0
    /// Times it was asked off screen.
    public var dismissed = 0

    /// Creates a panel that has been asked nothing.
    public init() {}
  }

  /// One callout's watch, from the toast that brought it until it comes down.
  public struct Watch: Equatable, Sendable {
    /// Counts the watches, so a step acts only on its own.
    public var id: Int
    /// The suggestion the callout is for, as it was when shown.
    public var suggestion: Suggestion
    /// The spot it points at.
    public var region: CalloutRegion
    /// The observation the suggestion was made from, once it has been read.
    public var observation: ActivityObservation?
    /// Whether the callout has been drawn since the watch began.
    public var shown = false

    /// Creates a watch that has read nothing yet.
    public init(id: Int, suggestion: Suggestion, region: CalloutRegion) {
      self.id = id
      self.suggestion = suggestion
      self.region = region
    }
  }

  /// What the callout shows and what it is watching.
  @ObservableState
  public struct State: Equatable {
    /// The last callout decision, for the debug panel.
    public var lastCallout: CalloutRecord?
    /// What the overlay draws, or nil when it is down.
    public var drawing: Drawing?
    /// What the overlay has been asked to do.
    public var panel = Panel()
    /// The watch under way, or nil for none.
    public var watch: Watch?
    /// How many watches have begun.
    public var watches = 0
    /// What says the screen under the callout is unchanged, and since when.
    public var witness: CalloutWitness?
    /// The newest frame the sensing pipeline kept, or nil since the journal
    /// was cleared.
    public var latestObservation: ActivityObservation?
    /// When the pipeline last dropped a capture as a near duplicate of the
    /// newest kept frame; nil once a newer frame is kept.
    public var lastNearDuplicateAt: Date?
    /// The pipeline's dropped-capture count when last seen, to notice new
    /// near duplicates.
    public var lastDroppedCount = 0
    /// The suggestion the toast shows, or nil for none, as the parent tells
    /// it (`toastChanged`).
    public var toastSuggestionID: Int64?
    /// The spot the toast's suggestion points at, if any.
    public var toastRegion: CalloutRegion?

    /// Whether the callout is drawn.
    public var isDrawn: Bool { drawing != nil }

    /// Creates a callout with nothing drawn; `lastCallout` is what the debug
    /// panel shows, for a sample.
    public init(lastCallout: CalloutRecord? = nil) {
      self.lastCallout = lastCallout
    }
  }

  /// What happens to the callout.
  public enum Action: Sendable {
    /// Begin hearing of display changes.
    case start
    /// Take the callout down and hear of display changes no longer.
    case stop
    /// The toast shows the suggestion; `reshown` when it was up already,
    /// whose callout stays as it is while drawn.
    case suggestionShown(Suggestion, reshown: Bool, Readiness)
    /// The toast was taken down, and its callout goes with it.
    case toastTakenDown
    /// The toast shows another suggestion, or none.
    case toastChanged(Suggestion?)
    /// The sensing pipeline kept a frame.
    case observationKept(ActivityObservation)
    /// The sensing pipeline's cadence changed.
    case cadenceChanged(CadenceStatus)
    /// The journal was cleared.
    case journalCleared
    /// The display configuration changed.
    case displaysChanged

    /// The watch's first step, a turn after the show.
    case watchBegan(Watch)
    /// The journal's copy of the observation the watch is about, or nil when
    /// it is gone.
    case observationFound(ActivityObservation?, for: Watch)
    /// The live readings of a check, begun with the screen confirmed at
    /// `confirmedAt`.
    case checked(CalloutAnchor.Live, confirmedAt: Date?, watch: Int)
    /// The callout's first drawing has been noted.
    case shownNoted(watch: Int)
    /// A second passed since the last check.
    case secondPassed(watch: Int)

    /// What the parent is asked to act on.
    case delegate(Delegate)

    /// What the callout tells its parent.
    @CasePathable
    public enum Delegate: Equatable, Sendable {
      /// Read the observation from the journal, then send `observationFound`
      /// with it, or with nil when it is not there.
      case observationNeeded(id: Int64, for: Watch)
      /// The callout was drawn or moved, so the toast goes above it.
      case drawn
      /// The callout was drawn for the first time for a suggestion not yet
      /// noted as having had one: note it, then send `shownNoted`.
      case firstDrawn(suggestionID: Int64, watch: Int)
    }
  }

  private enum CancelID {
    case watch
    case screens
  }

  private static let log = Logger(subsystem: "com.ahcarpenter.athina", category: "app")

  @Dependency(\.athinaClock) var clock
  @Dependency(\.frontmost) var frontmost
  @Dependency(\.screens) var screens
  @Dependency(\.sendReturned) var sendReturned

  /// Creates the feature.
  public init() {}

  /// What each action changes and the effects it starts.
  public var body: some ReducerOf<Self> {
    Reduce { state, action in
      switch action {
      case .start:
        return screens.changes(.displaysChanged, sendReturned: sendReturned)
          .cancellable(id: CancelID.screens, cancelInFlight: true)

      case .stop:
        return .merge(takeDown(&state), .cancel(id: CancelID.screens))

      case .suggestionShown(let suggestion, let reshown, let readiness):
        // A toast brought back keeps the callout it still has.
        if reshown, state.isDrawn { return .none }
        return place(&state, for: suggestion, readiness)

      case .toastTakenDown:
        return takeDown(&state)

      case .toastChanged(let suggestion):
        state.toastSuggestionID = suggestion?.id
        state.toastRegion = suggestion?.region
        return .none

      case .observationKept(let observation):
        state.latestObservation = observation
        state.lastNearDuplicateAt = nil
        return checkContent(&state, against: observation)

      case .cadenceChanged(let status):
        noteCadence(&state, status)
        return .none

      case .journalCleared:
        state.latestObservation = nil
        // A callout still up keeps its record: it is still true.
        if !state.isDrawn { state.lastCallout = nil }
        return .none

      case .displaysChanged:
        guard state.isDrawn, let record = state.lastCallout else { return .none }
        let stopped = takeDown(&state)
        state.lastCallout = CalloutRecord(
          at: clock.date,
          suggestionID: record.suggestionID,
          region: record.region,
          status: .takenDown,
          reason: CalloutRejection.displayChanged.label
        )
        return stopped

      case .watchBegan(let watch):
        // The observation the suggestion was made from: the latest one when
        // it still is, otherwise the journal's copy.
        guard let id = watch.suggestion.observationID else {
          return frameGone(&state, for: watch)
        }
        if let latest = state.latestObservation, latest.id == id {
          return begin(&state, watch, on: latest)
        }
        return .send(.delegate(.observationNeeded(id: id, for: watch)))

      case .observationFound(let observation, let watch):
        guard let observation else { return frameGone(&state, for: watch) }
        return begin(&state, watch, on: observation)

      case .checked(let live, let confirmedAt, let id):
        guard let watch = state.watch, watch.id == id, let observation = watch.observation else {
          return .none
        }
        // The toast that brought the callout is gone: the watch ends.
        guard state.toastSuggestionID == watch.suggestion.id else {
          state.watch = nil
          return .none
        }
        let result = CalloutAnchor.resolve(
          watch.region,
          for: observation,
          live: live,
          confirmedAt: confirmedAt
        )
        switch result {
        case .success(let placement):
          return draw(&state, watch, at: placement)
        case .failure(let rejection):
          refuse(&state, watch, for: rejection)
          return .none
        }

      case .shownNoted(let id):
        guard state.watch?.id == id else { return .none }
        return waitASecond(watch: id)

      case .secondPassed(let id):
        guard state.watch?.id == id else { return .none }
        return check(&state)

      case .delegate:
        return .none
      }
    }
  }

  // MARK: Placing

  /// Draws the callout when the suggestion points at a spot and the spot
  /// still checks out, then checks again once a second while it is up.
  private func place(
    _ state: inout State,
    for suggestion: Suggestion,
    _ readiness: Readiness
  ) -> Effect<Action> {
    let stopped = takeDown(&state)
    guard let region = suggestion.region else { return stopped }
    guard readiness.showsCallouts else {
      state.lastCallout = CalloutRecord(
        at: clock.date,
        suggestionID: suggestion.id,
        region: region,
        status: .notShown,
        reason: "callouts are off in Settings"
      )
      return stopped
    }
    guard !readiness.isHermetic else {
      state.lastCallout = CalloutRecord(
        at: clock.date,
        suggestionID: suggestion.id,
        region: region,
        status: .notShown,
        reason: "a hermetic run draws no callout"
      )
      return stopped
    }
    state.watches += 1
    let watch = Watch(id: state.watches, suggestion: suggestion, region: region)
    state.watch = watch
    // Never cancelled: once begun, the watch reads its observation even when
    // it has been stopped meanwhile.
    return .merge(stopped, .mainTask { send in send(.watchBegan(watch)) })
  }

  /// The watch has the observation it is about: its witness, then the check,
  /// unless the watch has been stopped meanwhile.
  private func begin(
    _ state: inout State,
    _ watch: Watch,
    on observation: ActivityObservation
  ) -> Effect<Action> {
    var witness = CalloutWitness(region: watch.region.rect, original: observation)
    // A frame kept since the suggestion was made already says whether the
    // text is still there.
    if let latest = state.latestObservation, latest.id != observation.id {
      guard witness.observe(latest) else {
        state.lastCallout = CalloutRecord(
          at: clock.date,
          suggestionID: watch.suggestion.id,
          region: watch.region,
          status: .notShown,
          reason: CalloutRejection.contentChanged.label
        )
        return .none
      }
    }
    // Near duplicates of that frame since it was kept confirm the screen too,
    // so a suggestion brought back on an untouched screen gets its callout.
    if let lastNearDuplicateAt = state.lastNearDuplicateAt {
      witness.noteDroppedCapture(at: lastNearDuplicateAt)
    }
    state.witness = witness
    guard state.watch?.id == watch.id else { return .none }
    state.watch?.observation = observation
    return check(&state)
  }

  private func frameGone(_ state: inout State, for watch: Watch) -> Effect<Action> {
    state.lastCallout = CalloutRecord(
      at: clock.date,
      suggestionID: watch.suggestion.id,
      region: watch.region,
      status: .notShown,
      reason: "the frame is no longer in the journal"
    )
    return .none
  }

  // MARK: The check

  /// Reads the screen live and sends what it found; what the screen was
  /// confirmed at is read as the check begins.
  private func check(_ state: inout State) -> Effect<Action> {
    guard let id = state.watch?.id else { return .none }
    let confirmedAt = state.witness?.confirmedAt
    return .mainTaskNow { [clock, frontmost, screens] send in
      let processID = frontmost.processID()
      let focus = await frontmost.focus()
      let live = CalloutAnchor.Live(
        frontmostPID: processID,
        focus: focus,
        displays: screens.displays(),
        now: clock.date
      )
      send(.checked(live, confirmedAt: confirmedAt, watch: id))
    }
    .cancellable(id: CancelID.watch)
  }

  private func draw(
    _ state: inout State,
    _ watch: Watch,
    at placement: CalloutPlacement
  ) -> Effect<Action> {
    var effects: [Effect<Action>] = []
    if !watch.shown || state.drawing?.placement != placement {
      state.drawing = Drawing(placement: placement, kind: NoteKind(watch.suggestion.category))
      state.panel.drawn += 1
      effects.append(.send(.delegate(.drawn)))
    }
    if state.lastCallout?.status != .shown || state.lastCallout?.suggestionID != watch.suggestion.id
      || state.lastCallout?.placement != placement
    {
      state.lastCallout = CalloutRecord(
        at: clock.date,
        suggestionID: watch.suggestion.id,
        region: watch.region,
        placement: placement,
        status: .shown
      )
    }
    guard !watch.shown else {
      effects.append(waitASecond(watch: watch.id))
      return .merge(effects)
    }
    state.watch?.shown = true
    Self.log.notice(
      """
      callout shown for suggestion \(watch.suggestion.id) at \
      \(Self.describe(placement.screenRect), privacy: .public)
      """
    )
    effects.append(
      watch.suggestion.calloutShown
        ? waitASecond(watch: watch.id)
        : .send(.delegate(.firstDrawn(suggestionID: watch.suggestion.id, watch: watch.id)))
    )
    return .merge(effects)
  }

  private func refuse(_ state: inout State, _ watch: Watch, for rejection: CalloutRejection) {
    dismiss(&state)
    let record = CalloutRecord(
      at: clock.date,
      suggestionID: watch.suggestion.id,
      region: watch.region,
      status: watch.shown ? .takenDown : .notShown,
      reason: rejection.label
    )
    state.lastCallout = record
    state.witness = nil
    state.watch = nil
    Self.log.notice(
      "callout for suggestion \(watch.suggestion.id) \(record.summary, privacy: .public)"
    )
  }

  private func waitASecond(watch id: Int) -> Effect<Action> {
    .mainTaskNow { [clock] send in
      do {
        try await clock.sleep(for: .seconds(1))
      } catch {
        // Cancelled: the callout came down.
        return
      }
      send(.secondPassed(watch: id))
    }
    .cancellable(id: CancelID.watch)
  }

  // MARK: Witnesses

  /// Every kept frame goes to the witness: one of the same window that no
  /// longer shows the framed text in place takes the toast's callout down.
  private func checkContent(
    _ state: inout State,
    against latest: ActivityObservation
  ) -> Effect<Action> {
    guard var witness = state.witness, let suggestionID = state.toastSuggestionID,
      let region = state.toastRegion
    else { return .none }
    if witness.observe(latest) {
      state.witness = witness
      return .none
    }
    let stopped = takeDown(&state)
    let record = CalloutRecord(
      at: clock.date,
      suggestionID: suggestionID,
      region: region,
      status: .takenDown,
      reason: CalloutRejection.contentChanged.label
    )
    state.lastCallout = record
    Self.log.notice("callout for suggestion \(suggestionID) \(record.summary, privacy: .public)")
    return stopped
  }

  /// A capture the pipeline dropped as a near duplicate confirms the screen
  /// under the callout is unchanged, when the frame it duplicates is a witness.
  private func noteCadence(_ state: inout State, _ status: CadenceStatus) {
    defer { state.lastDroppedCount = status.droppedCount }
    guard status.droppedCount > state.lastDroppedCount else { return }
    let at = status.lastCaptureAt ?? clock.date
    state.lastNearDuplicateAt = at
    state.witness?.noteDroppedCapture(at: at)
  }

  // MARK: Taking down

  /// The callout comes down and its watch stops.
  private func takeDown(_ state: inout State) -> Effect<Action> {
    dismiss(&state)
    state.watch = nil
    state.witness = nil
    return .cancel(id: CancelID.watch)
  }

  private func dismiss(_ state: inout State) {
    state.drawing = nil
    state.panel.dismissed += 1
  }

  /// "12, 40  300 × 18", as the debug panel writes a rect.
  private static func describe(_ rect: CGRect) -> String {
    String(format: "%.0f, %.0f  %.0f × %.0f", rect.origin.x, rect.origin.y, rect.width, rect.height)
  }
}
