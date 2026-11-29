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
}
