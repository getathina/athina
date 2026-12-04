import Foundation

/// What Athina says to a person about a failure or a hold, in its own words
/// rather than the code's.
///
/// The code's own text (`ClaudeClientError.description`, `Hold.label`) stays
/// in the call log, the debug panel and the journal, where a follow-up's
/// error also reaches the model's history of the exchange; these sentences
/// are only what Test Connection, the toast and the Suggestions window show
/// and VoiceOver reads, with the code's text kept as the tooltip. Pure, so
/// every mapping is proven on values.
public enum UserFacing {
  /// What a failed call means for the person, and what they can do about it.
  ///
  /// - Parameters:
  ///   - error: The call's failure.
  ///   - provider: Whose API the call went to, which the sentence names.
  /// - Returns: The sentence Test Connection, the toast and VoiceOver give.
  public static func sentence(for error: ClaudeClientError, provider: ModelProvider) -> String {
    let name = provider.name
    switch error {
    case .api(let status, let type, let message):
      return apiSentence(status: status, type: type, message: message, provider: provider)
    case .transport:
      return "Owlside could not reach \(name). Check the internet connection and try again."
    case .badResponse:
      return "\(name)'s answer could not be read. Try again."
    case .replay:
      return "There is no recorded answer to replay for this call."
    case .notSent(let reason):
      return holdSentence(forLabel: reason) ?? "Owlside did not ask, since \(reason)."
    }
  }

  /// Why a question was not asked, when a hold kept it from the model.
  public static func sentence(for hold: MentorScheduler.Hold) -> String {
    switch hold {
    case .noConsent:
      """
      Owlside did not ask: it is not allowed to watch and send. Choose Allow Watching in the \
      Owlside menu.
      """
    case .disabled:
      "Owlside did not ask: suggestions are off in General settings."
    case .noAPIKey:
      "Owlside did not ask: there is no API key. Add one in Models settings."
    case .noTriageKey:
      "Owlside did not ask: there is no TypeSafe API key. Add one in Models settings."
    case .paused:
      "Owlside did not ask: it is paused. Choose Resume Watching in the Owlside menu, then ask again."
    case .interrupted:
      "Owlside did not ask: watching stopped or the journal was cleared meanwhile. Ask again."
    case .idle:
      "Owlside did not ask: it is idle. Ask again in a moment."
    case .excludedApp:
      """
      Owlside did not ask: the app in front is excluded. Ask from another app, or remove this one \
      from Excluded apps in Privacy settings.
      """
    case .waitingForPermissions:
      "Owlside did not ask: it is waiting for permissions. Choose Permissions in the Owlside menu."
    case .notSensing:
      "Owlside did not ask: it is not watching right now. Ask again in a moment."
    case .callInFlight:
      "Owlside did not ask: it was still waiting for an earlier answer. Ask again in a moment."
    case .spendCapReached(let until):
      """
      Owlside did not ask: this hour's spend limit is reached. It can ask again at \
      \(until.formatted(date: .omitted, time: .shortened)).
      """
    case .noContextsDeclared:
      """
      Owlside did not ask: it works only inside your contexts, and none is declared. Add one in \
      Owlside settings.
      """
    case .notAChangeMoment, .stale, .tooSoon, .nearIdentical:
      "Owlside did not ask this time. Try again in a moment."
    }
  }

  /// Why a follow-up has no answer, as the person reads it, from its
  /// failure's kind.
  ///
  /// A row journaled before the kind and provider were kept is read from its
  /// error text instead.
  ///
  /// - Parameters:
  ///   - followUp: The unanswered exchange.
  ///   - provider: The provider in force, named when the exchange does not
  ///     say which provider its question was for.
  /// - Returns: The sentence the toast and the Suggestions window show.
  public static func followUpError(_ followUp: FollowUp, provider: ModelProvider) -> String {
    let provider = followUp.provider ?? provider
    guard let failure = followUp.failure else {
      return followUpError(followUp.error ?? "unknown error", provider: provider)
    }
    switch failure {
    case .held(let hold): return sentence(for: hold)
    case .failed(let error): return sentence(for: error, provider: provider)
    case .declined: return declinedSentence(provider: provider)
    case .emptyAnswer, .unparseable: return couldNotReadSentence
    }
  }

  /// A follow-up's journaled error, which is a hold's label or a call's
  /// error text (`MentorLoop`), as the person reads it: how a row journaled
  /// before the failure's kind was kept is read.
  ///
  /// Text this cannot place is shown as it is.
  ///
  /// - Parameters:
  ///   - raw: The journaled error.
  ///   - provider: Whose API the question went to, which the sentence names.
  /// - Returns: The sentence the toast and the Suggestions window show.
  public static func followUpError(_ raw: String, provider: ModelProvider) -> String {
    if let sentence = holdSentence(forLabel: raw) { return sentence }
    if let error = clientError(from: raw) { return sentence(for: error, provider: provider) }
    switch raw {
    case FollowUp.ErrorText.declined:
      return declinedSentence(provider: provider)
    case FollowUp.ErrorText.emptyAnswer, FollowUp.ErrorText.unparseable:
      return couldNotReadSentence
    default:
      return raw
    }
  }

  private static func declinedSentence(provider: ModelProvider) -> String {
    "\(provider.name) declined to answer this question."
  }

  private static let couldNotReadSentence = "Owlside could not read the answer. Try asking again."

  /// The line that confirms Not Now or Never for This, saying what it did and
  /// until when, so its consequence is never only in a tooltip.
  ///
  /// - Parameters:
  ///   - feedback: The answer; only Not Now and Never for This have a line.
  ///   - category: The kind of suggestion answered.
  ///   - appName: The app it was about.
  ///   - until: When Not Now's quiet ends, as the person's clock shows it.
  /// - Returns: The line, or nil for an answer that changes nothing.
  public static func confirmation(
    of feedback: SuggestionFeedback,
    category: SuggestionCategory,
    appName: String,
    until: String?
  ) -> String? {
    let kind = "\(category.label) suggestions in \(appName)"
    switch feedback {
    case .notNow:
      return until.map { "\(kind) are quiet until \($0)." } ?? "\(kind) are quiet for a while."
    case .never:
      return "\(kind) are off. Turn them back on in Owlside settings."
    case .tellMeMore, .expired, .expiredUnseen, .dismissed:
      return nil
    }
  }

  // MARK: - Reading journaled text back

  /// What `Hold.label` writes for each hold with nothing varying in it, and
  /// what earlier builds journaled for the same holds (`earlierHoldLabels`).
  private static let holdsByLabel: [String: MentorScheduler.Hold] = Dictionary(
    uniqueKeysWithValues: [
      MentorScheduler.Hold.noConsent, .disabled, .noAPIKey, .noTriageKey, .paused,
      .interrupted, .idle, .excludedApp, .waitingForPermissions, .notSensing, .callInFlight,
      .noContextsDeclared,
    ].map { ($0.label, $0) }
  ).merging(earlierHoldLabels) { current, _ in current }

  /// The phrases earlier builds' `Hold.label` wrote, which rows journaled then
  /// still carry.
  private static let earlierHoldLabels: [String: MentorScheduler.Hold] = [
    "mentor is off in Settings": .disabled
  ]

  private static let spendCapPrefix = "spend cap reached until "

  /// The sentence for the hold whose `Hold.label` is `label`, or nil when it
  /// is not one.
  private static func holdSentence(forLabel label: String) -> String? {
    if let hold = holdsByLabel[label] { return sentence(for: hold) }
    guard label.hasPrefix(spendCapPrefix) else { return nil }
    return "Owlside did not ask: this hour's spend limit is reached. It can ask again at "
      + String(label.dropFirst(spendCapPrefix.count)) + "."
  }

  /// The error `ClaudeClientError.description` wrote, read back.
  static func clientError(from raw: String) -> ClaudeClientError? {
    for (prefix, make) in [
      ("network: ", ClaudeClientError.transport),
      ("bad response: ", ClaudeClientError.badResponse),
      ("replay: ", ClaudeClientError.replay),
      ("not sent: ", ClaudeClientError.notSent),
    ] where raw.hasPrefix(prefix) {
      return make(String(raw.dropFirst(prefix.count)))
    }
    // "type (HTTP status): message"
    guard let open = raw.range(of: " (HTTP "),
      let close = raw.range(of: "): ", range: open.upperBound..<raw.endIndex),
      let status = Int(raw[open.upperBound..<close.lowerBound])
    else { return nil }
    return .api(
      status: status,
      type: String(raw[..<open.lowerBound]),
      message: String(raw[close.upperBound...])
    )
  }

  private static func apiSentence(
    status: Int,
    type: String,
    message: String,
    provider: ModelProvider
  ) -> String {
    let name = provider.name
    switch (status, type) {
    case (401, _), (_, "authentication_error"):
      return
        """
        \(name) did not accept this API key. Check it in your \(name) account and paste it \
        again.
        """
    case (403, _), (_, "permission_error"):
      return
        "This API key is not allowed to do that. Check its permissions in your \(name) account."
    case (404, _) where provider == .typeSafe, (_, "not_found_error") where provider == .typeSafe:
      return
        """
        TypeSafe does not offer \(ModelCatalog.jev.displayName) to this API key. Check the key in \
        your TypeSafe account.
        """
    case (404, _), (_, "not_found_error"):
      return
        """
        \(name) does not offer the chosen model to this API key. Choose another in Models \
        settings.
        """
    case (413, _), (_, "request_too_large"):
      return "The request was too large for \(name) to accept. Try again with less on the screen."
    case (429, _), (_, "rate_limit_error"):
      return "\(name) is limiting requests from this API key. Try again in a minute."
    case (529, _), (_, "overloaded_error"):
      return "\(name) is busy right now. Try again in a minute."
    case (400, _) where message.localizedCaseInsensitiveContains("credit balance"),
      (402, _), (_, "billing_error"):
      return "The \(name) account has run out of credit. Add credit in your \(name) account."
    case (500..., _):
      return "\(name) had a problem answering. Try again in a minute."
    default:
      return "\(name) refused the request. Try again, or choose another model in Models settings."
    }
  }
}
