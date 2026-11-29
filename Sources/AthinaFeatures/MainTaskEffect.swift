import Combine
import ComposableArchitecture

extension Effect where Action: Sendable {
  /// An effect that is a task on the main actor from the moment it is
  /// returned, so it begins in the main queue's next turn and cancelling
  /// reaches it at once, and whose every send is followed as it returns.
  ///
  /// `Effect.run` begins its operation some turns later, and can be cancelled
  /// only once it has. After each send this calls `\.sendReturned`, as it was
  /// when the effect was made, so the windows, VoiceOver and the parent catch
  /// up with that send as they do with a view's (`HostedParent`), and no
  /// effect can leave that out.
  ///
  /// - Parameter operation: The work, given what sends an action. Each send is
  ///   over, and followed, when it returns, and none is made once the task is
  ///   cancelled.
  /// - Returns: The effect.
  static func mainTask(
    _ operation:
      @escaping @MainActor @Sendable (_ send: @MainActor (Action) -> Void) async -> Void
  ) -> Self {
    @Dependency(\.sendReturned) var sendReturned
    return .publisher { [sendReturned] in
      Deferred {
        let actions = PassthroughSubject<Action, Never>()
        // A Combine subject may be sent on from any thread.
        nonisolated(unsafe) let subject = actions
        let task = Task { @MainActor in
          await operation { action in
            guard !Task.isCancelled else { return }
            subject.send(action)
            sendReturned()
          }
          subject.send(completion: .finished)
        }
        return actions.handleEvents(receiveCancel: { task.cancel() })
      }
    }
  }

  /// An effect that is a task on the main actor begun as it is returned, in
  /// the turn of the send that returned it, and run there until it first
  /// suspends: what a loop's next step does in the turn it is decided.
  ///
  /// Otherwise it is `mainTask`: cancelling reaches it at once, and each send
  /// it makes once it has suspended is followed as it returns. One it makes
  /// before is part of the send under way, which is followed as that returns.
  ///
  /// - Parameter operation: The work, given what sends an action. None is
  ///   made once the task is cancelled.
  /// - Returns: The effect.
  static func mainTaskNow(
    _ operation:
      @escaping @MainActor @Sendable (_ send: @MainActor (Action) -> Void) async -> Void
  ) -> Self {
    @Dependency(\.sendReturned) var sendReturned
    return .publisher { [sendReturned] in
      Deferred {
        let actions = PassthroughSubject<Action, Never>()
        // A Combine subject may be sent on from any thread.
        nonisolated(unsafe) let subject = actions
        // A store starts its effects on the main actor.
        let (task, start) = MainActor.assumeIsolated {
          let start = StartOfTask<Action>()
          let task = Task.immediate { @MainActor in
            await operation { action in
              guard !Task.isCancelled else { return }
              // Nothing has subscribed to the subject yet.
              if start.isStarting {
                start.sent.append(action)
                return
              }
              subject.send(action)
              sendReturned()
            }
            if start.isStarting {
              start.finished = true
            } else {
              subject.send(completion: .finished)
            }
          }
          start.isStarting = false
          return (task, start.outcome)
        }
        let sent = Publishers.Sequence<[Action], Never>(sequence: start.sent)
        guard !start.finished else { return sent.eraseToAnyPublisher() }
        return sent.append(actions)
          .handleEvents(receiveCancel: { task.cancel() })
          .eraseToAnyPublisher()
      }
    }
  }
}

/// What a `mainTaskNow` did before it first suspended.
@MainActor
private final class StartOfTask<Action: Sendable> {
  /// Whether it has not suspended yet.
  var isStarting = true
  /// What it sent meanwhile, in order.
  var sent: [Action] = []
  /// Whether it ended meanwhile.
  var finished = false

  /// What it sent and whether it ended, as it first suspended.
  var outcome: (sent: [Action], finished: Bool) { (sent, finished) }
}
