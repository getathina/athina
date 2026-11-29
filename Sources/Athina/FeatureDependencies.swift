import AppKit
import AthinaCore
import AthinaFeatures
import ComposableArchitecture

/// The live values of the features' dependencies (AthinaFeatures) that only
/// the app can give.
enum FeatureDependencies {
  /// Gives the features the app's own clock, the one `ClockMode` made, so a
  /// replay's faster clock moves them too, this launch's keyboard shortcuts
  /// and speech: the system's, or a hermetic run's scripted ones, and what
  /// reads the window in front.
  ///
  /// Called once, at launch, before any feature reads a dependency.
  static func prepare(
    clock: any AthinaClock,
    hotKeys: HotKeysClient,
    speech: SpeechClient,
    frontmost: FrontmostClient
  ) {
    prepareDependencies {
      $0.athinaClock = clock
      $0.hotKeys = hotKeys
      $0.speech = speech
      $0.frontmost = frontmost
    }
  }
}

extension FrontmostClient {
  /// The live value: the workspace's frontmost app, and a fresh read of its
  /// window by `tracker`, which reads none until it is started.
  static func reading(_ tracker: FocusTracker) -> FrontmostClient {
    FrontmostClient(
      processID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
      focus: { await tracker.peekCurrent() }
    )
  }
}

extension ScreensClient: DependencyKey {
  /// The displays `NSScreen` lists, and the system's notice of a change in
  /// their configuration, heard on the main queue.
  public static let liveValue = ScreensClient(
    displays: { NSScreen.currentDisplays },
    observe: { changed in
      // The token is only handed back to the notification center.
      nonisolated(unsafe) let observer = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification,
        object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { changed() }
      }
      return { NotificationCenter.default.removeObserver(observer) }
    }
  )
}

extension HotKeysClient {
  /// The live value that registers with the system, through a `HotKeyCenter`
  /// of its own.
  @MainActor
  static func system() -> HotKeysClient {
    let center = HotKeyCenter()
    return HotKeysClient(
      onEvent: { handle in
        center.onPress = { handle(.pressed($0)) }
        center.onRelease = { handle(.released($0)) }
      },
      register: { center.register($0, for: $1) },
      unregisterAll: { center.unregisterAll() }
    )
  }
}

extension SpeechClient {
  /// The live value over `listener`, which hears the microphone, or in a
  /// hermetic run only its script.
  static func listening(with listener: SpeechListener) -> SpeechClient {
    SpeechClient(
      start: { heard in try listener.start(onPartial: heard) },
      finish: { await listener.finish() },
      cancel: { listener.cancel() },
      isCapturing: { listener.isListening }
    )
  }
}

extension AnnouncerClient: DependencyKey {
  /// Posts through `Announce`, where every announcement goes, so a run serving
  /// the control API logs it too.
  public static let liveValue = AnnouncerClient { text, priority in
    Announce.post(text, priority: priority)
  }
}
