import Foundation
import Testing

@testable import AthinaCore

@Suite struct UserFacingTests {
  /// Every error a call can fail with, as `ClaudeClientError` has them.
  static let errors: [ClaudeClientError] = [
    .api(status: 401, type: "authentication_error", message: "invalid x-api-key"),
    .api(status: 403, type: "permission_error", message: "not allowed"),
    .api(status: 404, type: "not_found_error", message: "model: claude-nope"),
    .api(status: 413, type: "request_too_large", message: "too large"),
    .api(status: 429, type: "rate_limit_error", message: "slow down"),
    .api(status: 529, type: "overloaded_error", message: "Overloaded"),
    .api(status: 500, type: "api_error", message: "Internal server error"),
    .api(
      status: 400,
      type: "invalid_request_error",
      message: "Your credit balance is too low to access the Anthropic API."
    ),
    .api(status: 400, type: "invalid_request_error", message: "max_tokens: too large"),
    .transport("The Internet connection appears to be offline."),
    .badResponse("no content"),
    .replay("no fixture for this request"),
    .notSent("paused"),
  ]

  @Test(arguments: ModelProvider.allCases)
  func noSentenceRepeatsTheCodesOwnWords(provider: ModelProvider) {
    for error in Self.errors {
      let sentence = UserFacing.sentence(for: error, provider: provider)
      #expect(!sentence.contains("HTTP"), "\(sentence)")
      #expect(!sentence.contains("_error"), "\(sentence)")
      #expect(sentence.hasSuffix("."), "\(sentence)")
    }
  }

  /// Every sentence about a call names the provider it went to, never
  /// another.
  @Test(arguments: ModelProvider.allCases)
  func aCallsSentenceNamesOnlyItsProvider(provider: ModelProvider) {
    let others = ModelProvider.allCases.filter { $0 != provider }
    for error in Self.errors {
      let sentence = UserFacing.sentence(for: error, provider: provider)
      if case .api = error { #expect(sentence.contains(provider.name), "\(sentence)") }
      for other in others {
        #expect(!sentence.contains(other.name), "\(sentence)")
      }
    }
  }

  @Test func eachFailureSaysWhatItMeansAndWhatToDo() {
    #expect(
      UserFacing.sentence(for: Self.errors[0], provider: .anthropic)
        == """
        Anthropic did not accept this API key. Check it in your Anthropic account and paste it \
        again.
        """
    )
    #expect(
      UserFacing.sentence(for: Self.errors[0], provider: .openAI)
        == """
        OpenAI did not accept this API key. Check it in your OpenAI account and paste it again.
        """
    )
    #expect(
      UserFacing.sentence(for: .transport("offline"), provider: .openCode)
        == "Owlside could not reach OpenCode. Check the internet connection and try again."
    )
    #expect(
      UserFacing.sentence(for: Self.errors[7], provider: .anthropic).contains("run out of credit")
    )
    #expect(UserFacing.sentence(for: Self.errors[5], provider: .openAI).contains("busy"))
  }

  /// A model the key cannot reach sends the person to Models settings only
  /// where they can choose one: triage is always Jev, so TypeSafe's says to
  /// check the key instead.
  @Test func aMissingModelSaysWhatThePersonCanChange() {
    let notFound = ClaudeClientError.api(
      status: 404,
      type: "not_found_error",
      message: "model: jev-1.14.0"
    )
    #expect(
      UserFacing.sentence(for: notFound, provider: .typeSafe)
        == """
        TypeSafe does not offer Jev 1.14 to this API key. Check the key in your TypeSafe \
        account.
        """
    )
    #expect(
      UserFacing.sentence(for: notFound, provider: .anthropic)
        == """
        Anthropic does not offer the chosen model to this API key. Choose another in Models \
        settings.
        """
    )
  }

  /// A refused or oversized request says what to try next, not only that it
  /// failed.
  @Test(arguments: [
    (
      ClaudeClientError.api(status: 413, type: "request_too_large", message: "too large"),
      "The request was too large for Anthropic to accept. Try again with less on the screen."
    ),
    (
      ClaudeClientError.api(
        status: 400,
        type: "invalid_request_error",
        message: "max_tokens: too large"
      ),
      "Anthropic refused the request. Try again, or choose another model in Models settings."
    ),
  ])
  func aRefusedRequestSaysWhatToTry(error: ClaudeClientError, sentence: String) {
    #expect(UserFacing.sentence(for: error, provider: .anthropic) == sentence)
  }

  /// A question held back says what lets Athina ask it, not only why it
  /// waited.
  @Test(arguments: [
    (
      MentorScheduler.Hold.paused,
      "Owlside did not ask: it is paused. Choose Resume Watching in the Owlside menu, then ask again."
    ),
    (.idle, "Owlside did not ask: it is idle. Ask again in a moment."),
    (
      .excludedApp,
      """
      Owlside did not ask: the app in front is excluded. Ask from another app, or remove this one \
      from Excluded apps in Privacy settings.
      """
    ),
    (
      .waitingForPermissions,
      "Owlside did not ask: it is waiting for permissions. Choose Permissions in the Owlside menu."
    ),
    (.notSensing, "Owlside did not ask: it is not watching right now. Ask again in a moment."),
    (
      .callInFlight,
      "Owlside did not ask: it was still waiting for an earlier answer. Ask again in a moment."
    ),
    (
      .noContextsDeclared,
      """
      Owlside did not ask: it works only inside your contexts, and none is declared. Add one in \
      Owlside settings.
      """
    ),
  ])
  func aHeldQuestionSaysWhatLetsItAsk(hold: MentorScheduler.Hold, sentence: String) {
    #expect(UserFacing.sentence(for: hold) == sentence)
  }

  /// A follow-up journals `description`; reading it back gives the same
  /// sentence as the error itself, so the toast and Test Connection agree.
  @Test(arguments: ModelProvider.allCases)
  func aJournaledCallErrorReadsBackAsItsSentence(provider: ModelProvider) {
    for error in Self.errors {
      #expect(UserFacing.clientError(from: error.description) == error)
      #expect(
        UserFacing.followUpError(error.description, provider: provider)
          == UserFacing.sentence(for: error, provider: provider)
      )
    }
  }

  @Test func aJournaledHoldReadsBackAsItsSentence() {
    let holds: [MentorScheduler.Hold] = [
      .noConsent, .disabled, .noAPIKey, .paused, .idle, .excludedApp, .waitingForPermissions,
      .notSensing, .callInFlight, .noContextsDeclared,
    ]
    for hold in holds {
      #expect(
        UserFacing.followUpError(hold.label, provider: .openAI) == UserFacing.sentence(for: hold)
      )
      #expect(UserFacing.sentence(for: hold).hasPrefix("Owlside did not ask"))
    }
    let until = Date(timeIntervalSince1970: 1_790_000_000)
    let capped = UserFacing.followUpError(
      MentorScheduler.Hold.spendCapReached(until: until).label,
      provider: .anthropic
    )
    #expect(capped.hasPrefix("Owlside did not ask: this hour's spend limit is reached."))
    #expect(capped.hasSuffix("\(until.formatted(date: .omitted, time: .shortened))."))
  }

  /// A follow-up held while suggestions were off, journaled by a build whose
  /// label for that hold was "mentor is off in Settings", still reads as the
  /// hold's sentence, as one journaled now does.
  @Test func aHoldJournaledUnderItsEarlierLabelReadsBackAsItsSentence() {
    let sentence = UserFacing.sentence(for: MentorScheduler.Hold.disabled)
    #expect(MentorScheduler.Hold.disabled.label == "suggestions are off in Settings")
    #expect(UserFacing.followUpError("mentor is off in Settings", provider: .anthropic) == sentence)
    #expect(
      UserFacing.sentence(for: .notSent("mentor is off in Settings"), provider: .openAI) == sentence
    )
  }

  @Test(arguments: ModelProvider.allCases)
  func aCallHeldBackSaysWhyInItsHoldsWords(provider: ModelProvider) {
    for hold in [MentorScheduler.Hold.noConsent, .noAPIKey, .paused] {
      #expect(
        UserFacing.sentence(for: .notSent(hold.label), provider: provider)
          == UserFacing.sentence(for: hold)
      )
    }
    let capped = UserFacing.sentence(
      for: .notSent("spend cap reached until 3:00 PM"),
      provider: provider
    )
    #expect(capped.contains("spend limit is reached"))
    #expect(capped.hasSuffix("3:00 PM."))
    #expect(
      UserFacing.sentence(for: .notSent("the model is unknown"), provider: provider)
        == "Owlside did not ask, since the model is unknown."
    )
  }

  @Test func theLoopsOwnFailuresAndUnknownTextReadBack() {
    #expect(
      UserFacing.followUpError("the API declined this request", provider: .anthropic)
        == "Anthropic declined to answer this question."
    )
    #expect(
      UserFacing.followUpError("the API declined this request", provider: .openCode)
        == "OpenCode declined to answer this question."
    )
    #expect(
      UserFacing.followUpError("could not parse the follow-up reply", provider: .openAI)
        == "Owlside could not read the answer. Try asking again."
    )
    #expect(UserFacing.followUpError("something new", provider: .anthropic) == "something new")
  }

  /// A follow-up that failed for `failure` when its question was for
  /// `provider`.
  private func followUp(
    failing failure: FollowUp.Failure,
    for provider: ModelProvider?
  ) -> FollowUp {
    var followUp = FollowUp(
      suggestionID: 1,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000),
      question: "why",
      model: "m",
      promptVersion: 1,
      provider: provider
    )
    followUp.fail(failure)
    return followUp
  }

  /// The kind says which sentence, and the provider the question was for is
  /// the one named, whichever is in force now.
  @Test(arguments: ModelProvider.allCases)
  func aFollowUpsFailureReadsFromItsKind(asked: ModelProvider) {
    let now: ModelProvider = asked == .anthropic ? .openAI : .anthropic
    let couldNotRead = "Owlside could not read the answer. Try asking again."
    let until = Date(timeIntervalSince1970: 1_790_000_000)
    let expected: [(FollowUp.Failure, String)] =
      Self.errors.map { (.failed($0), UserFacing.sentence(for: $0, provider: asked)) }
      + [
        (.held(.paused), UserFacing.sentence(for: MentorScheduler.Hold.paused)),
        (.held(.noAPIKey), UserFacing.sentence(for: MentorScheduler.Hold.noAPIKey)),
        (
          .held(.spendCapReached(until: until)),
          UserFacing.sentence(for: MentorScheduler.Hold.spendCapReached(until: until))
        ),
        (.declined, "\(asked.name) declined to answer this question."),
        (.emptyAnswer, couldNotRead),
        (.unparseable, couldNotRead),
      ]
    for (failure, sentence) in expected {
      let entry = followUp(failing: failure, for: asked)
      #expect(UserFacing.followUpError(entry, provider: now) == sentence)
      // A row journaled before the kind was kept reads the same from its text.
      #expect(UserFacing.followUpError(entry.error ?? "", provider: asked) == sentence)
    }
  }

  /// A row journaled before the kind and provider were kept is read from its
  /// text, naming the provider in force.
  @Test func aFollowUpWithoutAKindReadsFromItsText() {
    let old = FollowUp(
      suggestionID: 1,
      timestamp: Date(timeIntervalSince1970: 1_700_000_000),
      question: "why",
      error: "the API declined this request",
      model: "m",
      promptVersion: 1
    )
    #expect(
      UserFacing.followUpError(old, provider: .openCode)
        == "OpenCode declined to answer this question."
    )
  }

  @Test func notNowAndNeverSayWhatTheyDid() {
    #expect(
      UserFacing.confirmation(of: .notNow, category: .shortcut, appName: "Xcode", until: "3:23 PM")
        == "Shortcut suggestions in Xcode are quiet until 3:23 PM."
    )
    #expect(
      UserFacing.confirmation(of: .never, category: .risk, appName: "Xcode", until: nil)
        == "Risk suggestions in Xcode are off. Turn them back on in Owlside settings."
    )
    for other in [SuggestionFeedback.tellMeMore, .expired, .expiredUnseen, .dismissed] {
      #expect(UserFacing.confirmation(of: other, category: .risk, appName: "X", until: nil) == nil)
    }
  }
}
