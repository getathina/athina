import Combine
import ComposableArchitecture

/// Hears the person while they talk back: one recording at a time, its
/// transcript so far as it grows and the whole of it once it finishes.
///
/// The app's live value is the on-device recognizer over the microphone, and a
/// hermetic run's hears only the words the control API gives it. A test gives
/// its own, and one that gives none fails on the first use.
@DependencyClient
public struct SpeechClient: Sendable {
  /// Starts a recording; throws when none can start.
  ///
  /// `heard` is called with the transcript as it grows, in the turn the
  /// recognizer reports it and never while `start` runs. It is a call rather
  /// than a stream, which would hand the last words over some turns later,
  /// after the transcript they finish.
  public var start:
    @MainActor @Sendable (_ heard: @escaping @MainActor @Sendable (String) -> Void) throws -> Void

  /// Stops capturing once the last word has had time to end and returns what
  /// was said; nil when nothing was, or when there is nothing to finish.
  public var finish: @MainActor @Sendable () async -> String? = { nil }

  /// Stops capturing and drops whatever was heard.
  public var cancel: @MainActor @Sendable () -> Void

  /// Whether a recording is capturing: from its start until its audio stops,
  /// once the last word has had time to end, or it is cancelled.
  public var isCapturing: @MainActor @Sendable () -> Bool = { false }
}

extension SpeechClient {
  /// An effect that starts a recording as it starts, before the send that
  /// returned it returns, so whatever follows that send finds it listening,
  /// and that stays to pass on what it hears.
  ///
  /// - Parameters:
  ///   - started: The action for how it went, a recording or why there is
  ///     none, which is sent before that send returns too.
  ///   - heard: The action for the transcript so far, sent in the turn it is
  ///     reported.
  ///   - sendReturned: Called straight after each send of what is heard, so
  ///     it is followed as a view's is (`HostedParent`).
  /// - Returns: The effect, which lasts until it is cancelled when a recording
  ///   started.
  func starting<Action: Sendable>(
    _ started: @escaping @Sendable (Result<Void, any Error>) -> Action,
    heard: @escaping @Sendable (String) -> Action,
    sendReturned: @escaping @MainActor @Sendable () -> Void
  ) -> Effect<Action> {
    .publisher {
      Deferred {
        let words = PassthroughSubject<Action, Never>()
        // A Combine subject may be sent on from any thread.
        nonisolated(unsafe) let subject = words
        // A store starts its effects on the main actor.
        let first = MainActor.assumeIsolated {
          let result = Result<Void, any Error> {
            try start { text in
              subject.send(heard(text))
              sendReturned()
            }
          }
          if case .failure = result { subject.send(completion: .finished) }
          return started(result)
        }
        return Just(first).append(words)
      }
    }
  }

  /// An effect that drops the recording as it starts, before the send that
  /// returned it returns, so the microphone is closed by then.
  ///
  /// - Returns: The effect, which sends no action.
  func cancelling<Action>() -> Effect<Action> {
    .publisher {
      Deferred {
        MainActor.assumeIsolated { cancel() }
        return Empty<Action, Never>()
      }
    }
  }

  /// An effect that, as it starts, drops a recording that is still capturing,
  /// before the send that returned it returns, and leaves any other alone.
  ///
  /// - Returns: The effect, which sends no action.
  func endingCapture<Action>() -> Effect<Action> {
    .publisher {
      Deferred {
        MainActor.assumeIsolated {
          if isCapturing() { cancel() }
        }
        return Empty<Action, Never>()
      }
    }
  }
}

extension SpeechClient: TestDependencyKey {
  /// Fails the test on the first use.
  public static let testValue = SpeechClient()
}

extension DependencyValues {
  /// What hears the person talk back (`SpeechClient`).
  public var speech: SpeechClient {
    get { self[SpeechClient.self] }
    set { self[SpeechClient.self] = newValue }
  }
}
