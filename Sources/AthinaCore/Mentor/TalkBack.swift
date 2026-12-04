import CoreGraphics
import Foundation

/// Reads a push-to-talk transcript as one of the toast's answers, a request
/// to close it, or a question for the mentor tier.
///
/// Matching is whole-utterance: after lowercasing, dropping punctuation, and
/// trimming filler words such as "please" from the ends, the rest must equal
/// a known phrase. "Tell me more about the flag" is therefore a question,
/// not the Tell me more answer, which is what the user meant.
public enum TranscriptMatcher {
  /// What a transcript was read as.
  public enum Match: Equatable, Sendable {
    /// The utterance is one of the toast's buttons, or "close it".
    case answer(SuggestionFeedback)
    /// Anything else, cleaned up for the follow-up prompt.
    case question(String)
  }

  /// The names a person may call the app by, which the recognizer is told
  /// to listen for, since none is in its vocabulary.
  public static let appNames = ["Owlside"]

  /// Words that may surround an answer without changing it.
  ///
  /// The app's name is here, and both names it had before: someone who used it
  /// as Mentor or Athina still says those. "outside" is how recognition often
  /// hears "Owlside", so it is a filler on the left only, like "now".
  static let fillers: Set<String> = [
    "please",
    "owlside",
    "outside",
    "athina",
    "mentor",
    "hey",
    "ok",
    "okay",
    "thanks",
    "thank",
    "you",
    "um",
    "uh",
    "so",
    "just",
    "yeah",
    "right",
    "now",
  ]

  /// Fillers that make sense on the left of an answer only ("now" would
  /// eat the end of "not now", and someone asking about "outside" means it).
  static let leadingOnlyFillers: Set<String> = ["now", "outside"]

  /// Names recognition can split into two words, joined back into the one
  /// the fillers list.
  static let splitNames: [(parts: [String], name: String)] = [(["owl", "side"], "owlside")]

  static let phrases: [(SuggestionFeedback, [String])] = [
    (
      .tellMeMore,
      [
        "tell me more",
        "more",
        "say more",
        "go on",
        "expand",
        "elaborate",
        "explain",
        "explain that",
        "explain more",
        "show me more",
        "more details",
        "tell me more about this",
        "tell me more about that",
        "tell me more about it",
        "more about that",
        "more about this",
        "tell me",
      ]
    ),
    (
      .notNow,
      [
        "not now",
        "no",
        "nope",
        "later",
        "not right now",
        "maybe later",
        "remind me later",
        "not at the moment",
        "snooze",
        "snooze it",
        "not today",
        "some other time",
        "another time",
        "leave it",
        "skip",
        "skip it",
        "skip this",
        "not this time",
        "no not now",
      ]
    ),
    (
      .never,
      [
        "never",
        "never for this",
        "never for this one",
        "never for this app",
        "never again",
        "never show this",
        "never show this again",
        "never show me this again",
        "do not show this again",
        "don't show this again",
        "stop suggesting this",
        "stop suggesting that",
        "stop this",
        "never for these",
        "never do this",
      ]
    ),
    (
      .dismissed,
      [
        "never mind",
        "nevermind",
        "forget it",
        "close",
        "close it",
        "close this",
        "dismiss",
        "dismiss it",
        "go away",
        "got it",
        "understood",
        "done",
      ]
    ),
  ]

  /// Nil when nothing usable was heard.
  public static func match(_ transcript: String) -> Match? {
    let words = joiningSplitNames(normalized(transcript))
    guard !words.isEmpty else { return nil }
    let core = trimmed(words)
    guard !core.isEmpty else { return nil }
    let phrase = core.joined(separator: " ")
    for (feedback, forms) in phrases where forms.contains(phrase) {
      return .answer(feedback)
    }
    return .question(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Lowercase words with punctuation removed, apostrophes kept.
  static func normalized(_ text: String) -> [String] {
    let lowered = text.lowercased()
      .replacingOccurrences(of: "\u{2019}", with: "'")
    var scalars = String.UnicodeScalarView()
    for scalar in lowered.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" {
        scalars.append(scalar)
      } else {
        scalars.append(" ")
      }
    }
    return String(scalars).split(separator: " ").map(String.init)
  }

  /// `words` with each name recognition split in two ("owl side") joined
  /// back into one word ("owlside").
  static func joiningSplitNames(_ words: [String]) -> [String] {
    var joined: [String] = []
    var index = words.startIndex
    while index < words.endIndex {
      if let split = splitNames.first(where: { words[index...].starts(with: $0.parts) }) {
        joined.append(split.name)
        index += split.parts.count
      } else {
        joined.append(words[index])
        index += 1
      }
    }
    return joined
  }

  /// Drops filler words from both ends, never from the middle.
  static func trimmed(_ words: [String]) -> [String] {
    var result = words[...]
    while let first = result.first, fillers.contains(first) {
      result = result.dropFirst()
    }
    while let last = result.last, fillers.contains(last), !leadingOnlyFillers.contains(last) {
      result = result.dropLast()
    }
    return Array(result)
  }
}

/// What a press of the talk-back key means for the toast it was about,
/// once the recording has ended: by a transcript, by nothing being heard, or
/// by being cut short (pausing, or bringing a toast back mid-recording).
///
/// A toast counts as talked to only once a transcript was matched to an
/// answer or a question was asked; from then on it stays up, holding new
/// suggestions, until it is closed. A press that comes to nothing on a toast
/// not yet talked to is not an exchange: the hold ends and the toast gets
/// back whatever countdown the press interrupted.
public enum TalkBackPress {
  /// What the press leaves the toast doing.
  public enum Outcome: Equatable, Sendable {
    /// The toast is talked to: it stays up until closed and new suggestions wait.
    case talkedTo
    /// The hold on new suggestions ends, and the toast's countdown, if it
    /// had one, resumes with this much left.
    case notAnExchange(countdown: TimeInterval?)
  }

  /// `match` is nil when nothing usable was heard or the recording was cut
  /// short; `countdownRemaining` is what was left of the toast's countdown
  /// when the key went down, nil when it had none.
  public static func outcome(
    match: TranscriptMatcher.Match?,
    toastTalkedTo: Bool,
    countdownRemaining: TimeInterval?
  ) -> Outcome {
    if match != nil || toastTalkedTo { return .talkedTo }
    return .notAnExchange(countdown: countdownRemaining)
  }
}

/// What push-to-talk is doing, shown in the toast.
public enum TalkBackState: Equatable, Sendable {
  case idle
  /// The key is held; the partial transcript grows as the user speaks.
  case listening(partial: String)
  /// The key was released while a call was in flight; the question is
  /// asked when that call returns.
  case waiting(question: String)
  /// The key was released and the question is with the mentor model.
  case thinking(question: String)

  /// True while the user is talking back: the key is held, or the transcript or
  /// the answer is in progress.
  ///
  /// The toast then stays visible whatever else happens: it is not dismissed by
  /// a click elsewhere, does not expire, is kept in front, and a new suggestion
  /// waits for the exchange to end rather than replacing it.
  public var keepsToastUp: Bool {
    switch self {
    case .idle: false
    case .listening, .waiting, .thinking: true
    }
  }

  /// True when the key may start a question: nothing is in progress, or
  /// one is waiting its turn and the new one takes its place.
  public var acceptsAQuestion: Bool {
    switch self {
    case .idle, .waiting: true
    case .listening, .thinking: false
    }
  }
}

/// Where a mouse-down landed while a toast is up, and whether that closes it.
///
/// A click elsewhere closes the toast, the way a notification banner goes away
/// when you click elsewhere. A click on the toast works its buttons, and a
/// click on Athina's own menu bar item opens the menu whose Answer Suggestion
/// submenu answers the toast, so neither is a click elsewhere.
public enum ToastClick: Equatable, Sendable {
  case onToast
  case onMenuBarItem
  /// Any other window, Athina's or another app's, or the desktop.
  case elsewhere

  /// Classifies a mouse-down from its location in screen coordinates.
  ///
  /// The menu bar item is found by where the click fell, not by the window the
  /// event names: on macOS 27 the system's menu bar window takes the
  /// mouse-down, so it reaches Athina with no window at all. Cocoa puts the
  /// pointer at the top edge of the point it is over, so a click on the
  /// screen's top row is at an item frame's `maxY` and still opens the menu,
  /// and one at its `minY` is just under the bar.
  public init(onToast: Bool, location: CGPoint, menuBarItems: [CGRect]) {
    self =
      if onToast {
        .onToast
      } else if menuBarItems.contains(where: { item in
        (item.minX..<item.maxX).contains(location.x) && location.y > item.minY
          && location.y <= item.maxY
      }) {
        .onMenuBarItem
      } else {
        .elsewhere
      }
  }

  /// Returns whether this click closes the toast, given what push-to-talk is
  /// doing.
  public func dismissesToast(talkBack: TalkBackState) -> Bool {
    switch self {
    case .onToast, .onMenuBarItem: false
    case .elsewhere: !talkBack.keepsToastUp
    }
  }
}

/// One thing the user said about a suggestion while holding the talk-back key,
/// and what the mentor tier answered.
///
/// The question is the transcript. It leaves this Mac in the follow-up call
/// that carried it and in later follow-ups on the same suggestion, and, as a
/// talk-back event, for up to ten minutes in the recent events that triage,
/// mentor and understanding calls are sent.
public struct FollowUp: Codable, Equatable, Sendable, Identifiable {
  /// The exchange's journal id, or 0 before it is journaled.
  public var id: Int64
  /// The journal id of the suggestion it is about.
  public var suggestionID: Int64
  /// When the user asked.
  public var timestamp: Date
  /// What the user said, as transcribed, or what was typed into the debug
  /// panel's Talk back field.
  public var question: String
  /// Nil when the call did not produce one; `error` then says why.
  public var answer: String?
  /// Why there is no answer: the hold that kept the question from being sent,
  /// or how the call failed; nil when it was answered. It is `failure`'s text,
  /// and it reaches the model's history of the exchange.
  public var error: String?
  /// Why there is no answer, as data `UserFacing` reads: nil when it was
  /// answered, or on a row journaled before the kind was kept, which only
  /// `error` explains.
  public var failure: Failure?
  /// The model id that answered, or the one the settings named when no reply
  /// came.
  public var model: String
  /// `MentorPrompts.version` when the question was asked.
  public var promptVersion: Int
  /// The provider the question was for, which its failure names; nil on a
  /// row journaled before it was kept.
  public var provider: ModelProvider?

  /// Creates an exchange, with an id of 0 until the journal stores it.
  public init(
    id: Int64 = 0,
    suggestionID: Int64,
    timestamp: Date,
    question: String,
    answer: String? = nil,
    error: String? = nil,
    failure: Failure? = nil,
    model: String,
    promptVersion: Int,
    provider: ModelProvider? = nil
  ) {
    self.id = id
    self.suggestionID = suggestionID
    self.timestamp = timestamp
    self.question = question
    self.answer = answer
    self.error = error
    self.failure = failure
    self.model = model
    self.promptVersion = promptVersion
    self.provider = provider
  }

  /// Why a follow-up has no answer.
  ///
  /// The journal stores it as JSON in the form its case names give, so a
  /// renamed case or associated value is a change to stored data.
  public enum Failure: Codable, Equatable, Sendable {
    /// A hold kept the question from being sent.
    case held(MentorScheduler.Hold)
    /// The call failed, in the client's own words.
    case failed(ClaudeClientError)
    /// The API declined to answer.
    case declined
    /// The reply decoded with nothing in its answer.
    case emptyAnswer
    /// The reply did not decode.
    case unparseable

    /// What the follow-up journals as its `error`.
    public var text: String {
      switch self {
      case .held(let hold): hold.label
      case .failed(let error): error.description
      case .declined: ErrorText.declined
      case .emptyAnswer: ErrorText.emptyAnswer
      case .unparseable: ErrorText.unparseable
      }
    }
  }

  /// Marks the exchange unanswered for `failure`, with its text as `error`.
  public mutating func fail(_ failure: Failure) {
    self.failure = failure
    error = failure.text
  }
}

extension FollowUp {
  /// What the loop journals as `error` when a follow-up's call left no
  /// answer, which `UserFacing.followUpError` reads back.
  ///
  /// The stored text also reaches the model's history of the exchange, so it
  /// never changes.
  enum ErrorText {
    /// What the call log calls a follow-up's reply.
    static let reply = "follow-up"
    /// The API declined to answer.
    static let declined = NoVerdict.declined
    /// The reply decoded with nothing in its answer.
    static let emptyAnswer = "the follow-up reply had an empty answer"
    /// The reply did not decode.
    static let unparseable = NoVerdict.unparseable(reply: reply)
  }
}

extension FollowUp.Failure {
  /// What left a follow-up's call no answer, whose text is the call's summary.
  init(_ none: NoVerdict) {
    switch none.cause {
    case .failed(let error): self = .failed(error)
    case .declined: self = .declined
    case .unparseable: self = .unparseable
    }
  }
}
