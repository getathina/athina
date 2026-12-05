#if E2EAPI
  import Foundation
  import Testing

  extension Scenarios {
    /// A replay started from a home that holds only Athina's folder reads that folder's settings:
    /// the app the owner excluded stays excluded, Athina's settings file is unchanged byte for
    /// byte, and the replay creates no Owlside settings file.
    ///
    /// Until the first live launch moves the data folder, a replay reads `athina/settings.json`
    /// and writes nothing there (docs/replay.md), so a replay can start from the settings the
    /// owner chose and leave his folder alone. The seeded settings exclude `com.apple.MobileSMS`.
    /// A replay never moves the data folder (`LaunchDataMove`), so the folders it finds stay as
    /// they were.
    @Test func `replay-reads-athina-settings`() async {
      await Run.scenario("replay-reads-athina-settings", onlyAthinaFolder: true) { run in
        let home = run.evidence.appendingPathComponent("home/Library/Application Support")
        let athina = home.appendingPathComponent("athina")
        let owlside = home.appendingPathComponent("owlside/settings.json")
        let seeded = try Data(contentsOf: run.configuration.settings)

        run.check(
          "the excluded app is still excluded in the replay",
          true,
          try await run.control.setting("excludedBundleIDs").array?
            .compactMap(\.string).contains("com.apple.MobileSMS") ?? false
        )
        let expectedSettings: Data? = seeded
        run.check(
          "athina/settings.json is byte for byte what the replay started from",
          expectedSettings,
          try? Data(contentsOf: athina.appendingPathComponent("settings.json"))
        )
        let expectedListing: [String]? = ["settings.json"]
        run.check(
          "athina holds only its settings file",
          expectedListing,
          (try? FileManager.default.contentsOfDirectory(atPath: athina.path))?.sorted()
        )
        run.check(
          "no owlside settings file is created by the replay",
          false,
          FileManager.default.fileExists(atPath: owlside.path)
        )
      }
    }
  }
#endif
