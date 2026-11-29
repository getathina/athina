import Foundation
import Testing

@testable import AthinaCore

/// When a change to the settings reaches their file, and what is said when it
/// cannot.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SettingsSaverTests {
  private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("athina-tests-\(UUID().uuidString)", isDirectory: true)
  }

  /// Returns once the settings file holds what `holds` looks for.
  private func waitUntil(_ store: SettingsStore, _ holds: (SensingSettings) -> Bool) async {
    while !holds(store.load()) { await Task.yield() }
  }

  /// A withdrawal is on disk before anything else happens, so it holds at the
  /// next launch even if Athina quits a moment later; any other change waits
  /// until changes pause.
  @Test func aConsentAnswerIsWrittenAtOnceAndOtherChangesOnceTheyPause() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
    let clock = AdjustableClock(startingAt: t0)
    var settings = SensingSettings()
    settings.setConsent(Consent(answer: .allowed, at: t0), for: .anthropic)
    let saver = SettingsSaver(store: store, clock: clock, startingFrom: settings)

    settings.floorInterval = 9
    saver.save(settings)
    await clock.waitForSleepers()
    #expect(!FileManager.default.fileExists(atPath: store.url.path))
    clock.advance(by: SettingsSaver.pause)
    await waitUntil(store) { $0.floorInterval == 9 }
    #expect(store.load().hasConsent)

    settings.withdrawConsent(at: t0)
    saver.save(settings)
    #expect(!store.load().hasConsent)
  }

  /// A settings file that cannot be written is reported with the reason, and
  /// the next write that succeeds is reported too, so what is said about it
  /// can end.
  @Test func aWriteThatFailsIsReportedAndSoIsTheNextThatSucceeds() async throws {
    let directory = temporaryDirectory()
    let manager = FileManager.default
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    defer {
      try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try? manager.removeItem(at: directory)
    }
    let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
    var settings = SensingSettings()
    settings.setConsent(Consent(answer: .allowed, at: t0), for: .anthropic)
    let saver = SettingsSaver(
      store: store,
      clock: AdjustableClock(startingAt: t0),
      startingFrom: settings
    )
    var outcomes: [String?] = []
    saver.onWrite = { error in outcomes.append(error.map { String(describing: $0) }) }

    settings.withdrawConsent(at: t0)
    saver.save(settings)
    #expect(outcomes.count == 1)
    let failure = try #require(outcomes.first ?? nil)
    #expect(!failure.isEmpty)
    #expect(!manager.fileExists(atPath: store.url.path))

    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    saver.saveNow(settings)
    #expect(outcomes.count == 2)
    #expect(outcomes.last == .some(nil))
    #expect(!store.load().hasConsent)
  }
}
