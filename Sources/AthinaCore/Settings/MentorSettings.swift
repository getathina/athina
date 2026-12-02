import Foundation

/// Everything the mentor loop can be tuned with.
///
/// Persisted inside `settings.json` under the `mentor` key; missing fields take
/// their defaults (`SettingsSection`).
public struct MentorSettings: SettingsSection, Equatable, Sendable {
  // MARK: Provider

  /// Whose API answers every call but triage, with the person's own key for
  /// it: Anthropic unless the person picks another of
  /// `ModelProvider.chatProviders` in Settings > Models.
  ///
  /// Each provider sends to a different company, so each needs its own Allow
  /// on the consent page (`SensingSettings.hasConsent`). Triage always goes
  /// to TypeSafe (`ModelCatalog.jev`).
  public var provider: ModelProvider = .anthropic
  /// The models and efforts OpenAI answers with.
  public var openAIModels = TierModels.openAIDefaults
  /// The models and efforts OpenCode answers with.
  public var openCodeModels = TierModels.openCodeDefaults

  // MARK: Models

  /// Master switch.
  ///
  /// Off means no model call of any kind, but for a Test Connection the user
  /// asks for.
  public var enabled = true
  /// The id of the Anthropic model that makes mentor and follow-up calls,
  /// one of `ModelCatalog.mentorChoices`; each other provider keeps its own
  /// (`TierModels`).
  public var mentorModel = ModelCatalog.opus55.id
  /// The model that rewrites the understanding on a periodic refresh.
  ///
  /// A mentor call refreshes it for free, so this one runs only in the gaps.
  public var understandingModel = ModelCatalog.opus5.id
  /// The reasoning depth sent with mentor and follow-up calls, only to
  /// models that accept it.
  public var mentorEffort: Effort = .medium
  /// The reasoning depth sent with the understanding's refresh calls.
  public var understandingEffort: Effort = .low

  // MARK: Cadence

  /// At most one triage call per this many seconds (before spend slowing).
  public var triageMinInterval: TimeInterval = 20
  /// At most one mentor call per this many seconds (before spend slowing).
  public var mentorMinInterval: TimeInterval = 120
  /// Triage is skipped when the screen text's line overlap with the last
  /// triaged screen of the same window is at least this (0 to 1).
  public var triageSimilarityThreshold: Double = 0.9

  // MARK: Mentorship contexts

  /// Hard boundary: when on, only activity the triage tier places in one of the
  /// declared contexts may reach the mentor tier.
  ///
  /// On with no context declared means nowhere is inside, so no triage,
  /// mentor or refresh call runs; a question asked of a toast still does.
  public var onlyMentorInsideContexts = false
  /// The kinds of work the user wants mentoring in, in their own words.
  public var contexts: [MentorshipContext] = []

  // MARK: Context window

  /// How far back the mentor tier's rolling window reaches.
  public var mentorWindowDuration: TimeInterval = 600
  /// Rough token budget for the rolling window's text.
  public var mentorWindowTokenBudget = 6000
  /// Whether the latest kept thumbnail is sent to the mentor tier as an image.
  public var sendThumbnail = true

  // MARK: Understanding

  /// How much active use the understanding may go unrefreshed before a refresh
  /// call of its own is made.
  ///
  /// Mentor calls refresh it on the way past, so this only fires in a stretch
  /// with no mentor call. Raise it to spend less.
  public var understandingRefreshInterval: TimeInterval = 900
  /// Rough token budget for the whole understanding.
  ///
  /// It is trimmed to fit, oldest first, so it can never grow without bound.
  /// Its range keeps the record inside both tiers' replies
  /// (`understandingTokenBudgetRange`).
  public var understandingTokenBudget = 1200
  /// The understanding expires after this long with no activity, and always
  /// at a new day, so a new session starts from what is actually happening.
  public var understandingIdleGap: TimeInterval = 4 * 3600

  // MARK: Delivery

  /// Suggestions under this confidence are logged but not shown.
  public var minimumConfidence = 0.6
  /// Seconds a toast stays up without interaction.
  ///
  /// The countdown pauses while the pointer is over the toast, and a suggestion
  /// brought back with Show Last Suggestion does not expire at all.
  public var toastTimeout: TimeInterval = 60
  /// How long "Not now" keeps that category quiet for that app.
  public var notNowSnooze: TimeInterval = 3600

  // MARK: Moves

  /// Whether a mentor model still on Claude Opus 5, the default before
  /// Claude Opus 5.5, has been moved to it.
  ///
  /// A file written before the move lacks this key, and reading it makes the
  /// move once (`MentorSettings.migrated(_:)`); every file written since
  /// holds it, so a person who picks Opus 5 afterwards keeps it. An OpenAI
  /// mentor model is never moved: GPT-6 Astra, the new default there, costs
  /// more than GPT-6 Sol.
  public var movedMentorToOpus55 = true

  // MARK: Callouts and talking back

  /// Draw a callout on screen when a suggestion points at one spot.
  public var showCallouts = true
  /// Held to talk back to the current suggestion.
  ///
  /// Nil until one is recorded.
  public var pushToTalkHotKey: HotKey?

  // MARK: Spend

  /// Dollars per clock hour, across every provider.
  ///
  /// Cadence slows as spend approaches it; calls stop at it, but for a Test
  /// Connection the user asks for.
  public var hourlySpendCap = 1.0
  /// Dollars per million tokens for each model, which every call's usage is
  /// priced with toward the spend cap; edited in Settings > Models.
  public var prices = PriceTable.defaults

  // MARK: Feedback rules

  /// The Never for This rules: a category never raised again for an app.
  public var neverRules: [NeverRule] = []
  /// The Not Now snoozes: a category kept quiet for an app until a deadline.
  ///
  /// One whose deadline has passed no longer counts.
  public var snoozes: [Snooze] = []

  // MARK: Initializers

  /// Creates the default settings.
  public init() {}

  /// Clamps every value into a range the loop can operate with.
  public func validated() -> MentorSettings {
    var s = self
    if !ModelProvider.chatProviders.contains(s.provider) { s.provider = .anthropic }
    if !ModelCatalog.mentorChoices.contains(where: { $0.id == s.mentorModel }) {
      s.mentorModel = ModelSettingsDefaults.mentorModel
    }
    if !ModelCatalog.understandingChoices.contains(where: { $0.id == s.understandingModel }) {
      s.understandingModel = ModelSettingsDefaults.understandingModel
    }
    s.triageMinInterval = s.triageMinInterval.clamped(to: Self.triageMinIntervalRange)
    s.mentorMinInterval = s.mentorMinInterval.clamped(to: Self.mentorMinIntervalRange)
    s.triageSimilarityThreshold = s.triageSimilarityThreshold.clamped(
      to: Self.triageSimilarityThresholdRange
    )
    s.contexts = ContextRules.normalized(s.contexts)
    s.mentorWindowDuration = s.mentorWindowDuration.clamped(to: Self.mentorWindowDurationRange)
    s.mentorWindowTokenBudget = s.mentorWindowTokenBudget.clamped(
      to: Self.mentorWindowTokenBudgetRange
    )
    s.understandingRefreshInterval = s.understandingRefreshInterval.clamped(
      to: MentorSettings.refreshIntervalRange
    )
    s.understandingTokenBudget = s.understandingTokenBudget.clamped(
      to: MentorSettings.understandingTokenBudgetRange
    )
    s.understandingIdleGap = s.understandingIdleGap.clamped(to: MentorSettings.idleGapRange)
    s.minimumConfidence = s.minimumConfidence.clamped(to: Self.minimumConfidenceRange)
    s.toastTimeout = s.toastTimeout.clamped(to: Self.toastTimeoutRange)
    s.notNowSnooze = s.notNowSnooze.clamped(to: Self.notNowSnoozeRange)
    if let key = s.pushToTalkHotKey, !key.isUsable { s.pushToTalkHotKey = nil }
    s.hourlySpendCap = s.hourlySpendCap.clamped(to: Self.hourlySpendCapRange)
    s.openAIModels = s.openAIModels.validated(for: .openAI)
    s.openCodeModels = s.openCodeModels.validated(for: .openCode)
    s.prices = s.prices.validated()
    var seen = Set<String>()
    s.neverRules = s.neverRules.reversed().filter { seen.insert($0.id).inserted }.reversed()
    return s
  }

  /// A mentor section an older build wrote, with an Anthropic mentor model
  /// still on Claude Opus 5, the default before, moved to Claude Opus 5.5,
  /// and the move marked so it is made only once.
  public static func migrated(_ file: JSONValue) -> JSONValue {
    guard case .object(var fields) = file, fields[movedMentorKey] == nil else { return file }
    if fields["mentorModel"] == .string(ModelCatalog.opus5.id) {
      fields["mentorModel"] = .string(ModelCatalog.opus55.id)
    }
    fields[movedMentorKey] = .bool(true)
    return .object(fields)
  }

  private static let movedMentorKey = "movedMentorToOpus55"

  // MARK: Convenience

  /// The provider in force's models and efforts: Anthropic's in the fields
  /// above, every other provider's in its own `TierModels`.
  ///
  /// TypeSafe is never in force (`validated()`), and reads as Anthropic.
  public var tierModels: TierModels {
    get {
      switch provider {
      case .anthropic, .typeSafe:
        TierModels(
          mentor: mentorModel,
          understanding: understandingModel,
          mentorEffort: mentorEffort,
          understandingEffort: understandingEffort
        )
      case .openAI: openAIModels
      case .openCode: openCodeModels
      }
    }
    set {
      switch provider {
      case .anthropic, .typeSafe:
        mentorModel = newValue.mentor
        understandingModel = newValue.understanding
        mentorEffort = newValue.mentorEffort
        understandingEffort = newValue.understandingEffort
      case .openAI: openAIModels = newValue
      case .openCode: openCodeModels = newValue
      }
    }
  }

  /// The model that answers triage: Jev, whichever provider is in force.
  public var triageModelInfo: ClaudeModel { model(for: .triage) }
  /// The catalog entry for the provider in force's mentor model, which also
  /// answers follow-ups.
  public var mentorModelInfo: ClaudeModel { model(for: .mentor) }
  /// The catalog entry for the provider in force's understanding model.
  public var understandingModelInfo: ClaudeModel { model(for: .understanding) }

  /// The catalog entry for the model that makes the calls of `tier`: Jev
  /// for triage, the provider in force's cheapest model for Test Connection,
  /// and otherwise the provider in force's choice, or its default when the id
  /// is not in the catalog.
  public func model(for tier: ModelTier) -> ClaudeModel {
    let models = tierModels
    let id: String
    switch tier {
    case .triage: return ModelCatalog.jev
    case .test: return ModelCatalog.connectionTestModel(for: provider)
    case .mentor, .followUp: id = models.mentor
    case .understanding: id = models.understanding
    }
    return ModelCatalog.model(id: id, provider: provider)
      ?? ModelCatalog.choices(for: tier, provider: provider)[0]
  }

  /// Settable range for the refresh interval.
  public static let refreshIntervalRange: ClosedRange<TimeInterval> = 300...43200

  /// Settable range for how long a record survives with no activity.
  public static let idleGapRange: ClosedRange<TimeInterval> = 600...(7 * 86400)

  /// Settable range for the token budget.
  ///
  /// The top leaves a mentor reply room for its thinking and a suggestion
  /// beside the record it carries.
  public static let understandingTokenBudgetRange: ClosedRange<Int> = 200...3000

  /// Settable range for `triageMinInterval`.
  public static let triageMinIntervalRange: ClosedRange<TimeInterval> = 5...3600
  /// Settable range for `mentorMinInterval`.
  public static let mentorMinIntervalRange: ClosedRange<TimeInterval> = 10...7200
  /// Settable range for `triageSimilarityThreshold`.
  public static let triageSimilarityThresholdRange: ClosedRange<Double> = 0.5...1
  /// Settable range for `mentorWindowDuration`.
  public static let mentorWindowDurationRange: ClosedRange<TimeInterval> = 30...7200
  /// Settable range for `mentorWindowTokenBudget`.
  public static let mentorWindowTokenBudgetRange: ClosedRange<Int> = 500...60000
  /// Settable range for `minimumConfidence`.
  public static let minimumConfidenceRange: ClosedRange<Double> = 0...1
  /// Settable range for `toastTimeout`.
  public static let toastTimeoutRange: ClosedRange<TimeInterval> = 5...600
  /// Settable range for `notNowSnooze`: a minute to a week.
  public static let notNowSnoozeRange: ClosedRange<TimeInterval> = 60...(7 * 86400)
  /// Settable range for `hourlySpendCap`, in dollars.
  public static let hourlySpendCapRange: ClosedRange<Double> = 0.05...1000

  /// The effort to send for a tier: nil when its model rejects the parameter.
  public func effort(for tier: ModelTier) -> Effort? {
    let models = tierModels
    switch tier {
    case .triage: return nil
    case .mentor, .followUp: return mentorModelInfo.supportsEffort ? models.mentorEffort : nil
    case .understanding:
      return understandingModelInfo.supportsEffort ? models.understandingEffort : nil
    case .test: return nil
    }
  }

  // MARK: Mentorship contexts

  /// Where an activity sits relative to the declared contexts, given what
  /// triage answered. `.notEnforced` whenever the switch is off.
  public func contextPlacement(triage: TriageVerdict) -> ContextPlacement {
    guard onlyMentorInsideContexts else { return .notEnforced }
    return ContextRules.placement(triage: triage, contexts: contexts)
  }

  /// Why a category must not be raised for an app right now, if it must not.
  public func suppression(
    for category: SuggestionCategory,
    bundleID: String?,
    now: Date
  ) -> SuppressionRules.Reason? {
    SuppressionRules.reason(
      for: category,
      bundleID: bundleID,
      neverRules: neverRules,
      snoozes: snoozes,
      now: now
    )
  }

  /// Every category a Never for This rule or a live snooze keeps quiet for
  /// the app at `now`, which the mentor prompt tells the model not to raise.
  public func suppressedCategories(bundleID: String?, now: Date) -> [SuggestionCategory] {
    SuppressionRules.suppressedCategories(
      bundleID: bundleID,
      neverRules: neverRules,
      snoozes: snoozes,
      now: now
    )
  }
}

private enum ModelSettingsDefaults {
  static let mentorModel = MentorSettings().mentorModel
  static let understandingModel = MentorSettings().understandingModel
}

/// One provider's model and effort for each tier it answers, every tier but
/// triage, which Jev answers.
///
/// Anthropic's live in `MentorSettings`' own fields, where every earlier build
/// reads them; each other provider keeps one of these.
public struct TierModels: Codable, Equatable, Sendable {
  /// The id of the model that makes mentor and follow-up calls.
  public var mentor: String
  /// The id of the model that makes the understanding's refresh calls.
  public var understanding: String
  /// The reasoning depth sent with mentor and follow-up calls.
  public var mentorEffort: Effort
  /// The reasoning depth sent with refresh calls.
  public var understandingEffort: Effort

  /// Creates a set of tier models.
  public init(
    mentor: String,
    understanding: String,
    mentorEffort: Effort = .medium,
    understandingEffort: Effort = .low
  ) {
    self.mentor = mentor
    self.understanding = understanding
    self.mentorEffort = mentorEffort
    self.understandingEffort = understandingEffort
  }

  /// OpenAI's: GPT-6 Astra mentors, GPT-6 Sol refreshes.
  public static let openAIDefaults = TierModels(
    mentor: ModelCatalog.gpt6Astra.id,
    understanding: ModelCatalog.gpt6Sol.id
  )
  /// OpenCode's: Claude Opus 5 mentors and refreshes.
  public static let openCodeDefaults = TierModels(
    mentor: ModelCatalog.zenOpus5.id,
    understanding: ModelCatalog.zenOpus5.id
  )

  /// Each id that `provider` does not offer for its tier replaced with the
  /// provider's default.
  public func validated(for provider: ModelProvider) -> TierModels {
    let defaults = provider == .openCode ? TierModels.openCodeDefaults : .openAIDefaults
    var models = self
    func offered(_ id: String, _ tier: ModelTier) -> Bool {
      ModelCatalog.choices(for: tier, provider: provider).contains { $0.id == id }
    }
    if !offered(models.mentor, .mentor) { models.mentor = defaults.mentor }
    if !offered(models.understanding, .understanding) {
      models.understanding = defaults.understanding
    }
    return models
  }
}
