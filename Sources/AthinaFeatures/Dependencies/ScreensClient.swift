import AthinaCore
import Combine
import ComposableArchitecture

/// The displays connected to the Mac, and word each time they change.
///
/// The app's live value reads `NSScreen` and hears the system's notice of a
/// change in the display configuration. A test gives its own, and one that
/// gives none fails on the first use.
@DependencyClient
public struct ScreensClient: Sendable {
  /// Every display connected right now, its bounds in global display points.
  public var displays: @MainActor @Sendable () -> [DisplayBounds] = { [] }

  /// Has `changed` called each time the display configuration changes, in
  /// the turn macOS reports it, until the call it returns is made.
  ///
  /// It is a call rather than a stream, which would hand each change over
  /// some turns later, after work queued behind it.
  public var observe:
    @MainActor @Sendable (_ changed: @escaping @MainActor @Sendable () -> Void) ->
      @MainActor @Sendable () -> Void = { _ in {} }
}

extension ScreensClient {
  /// An effect that lasts until it is cancelled and sends `action` each time
  /// the display configuration changes, in the turn macOS reports it.
  ///
  /// - Parameters:
  ///   - action: What is sent for each change.
  ///   - sendReturned: Called straight after each send, so it is followed as
  ///     a view's is (`HostedParent`).
  /// - Returns: The effect, which stops hearing changes once cancelled.
  func changes<Action: Sendable>(
    _ action: Action,
    sendReturned: @escaping @MainActor @Sendable () -> Void
  ) -> Effect<Action> {
    .publisher {
      Deferred {
        let changes = PassthroughSubject<Action, Never>()
        // A Combine subject may be sent on from any thread.
        nonisolated(unsafe) let subject = changes
        // A store starts and cancels its effects on the main actor.
        let stop = MainActor.assumeIsolated {
          observe {
            subject.send(action)
            sendReturned()
          }
        }
        return changes.handleEvents(receiveCancel: {
          MainActor.assumeIsolated { stop() }
        })
      }
    }
  }
}

extension ScreensClient: TestDependencyKey {
  /// Fails the test on the first use.
  public static let testValue = ScreensClient()
}

extension DependencyValues {
  /// The displays connected to the Mac (`ScreensClient`).
  public var screens: ScreensClient {
    get { self[ScreensClient.self] }
    set { self[ScreensClient.self] = newValue }
  }
}
