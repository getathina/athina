#if E2EAPI
  import AthinaControlProtocol
  import Foundation
  import Testing

  extension Scenarios {
    /// Settings > Privacy's Add App… offers Choose Application… beside the running apps, and a
    /// field whose label, Bundle identifier, is drawn above it; an identifier typed there and an
    /// app picked in the file chooser are each excluded.
    ///
    /// Add App… brings up a popover, a window of its own shown from the Settings window. Its
    /// field's label is drawn above the field and is the name VoiceOver reads for it, so it stays
    /// in view once something is typed. An identifier typed into the field and added with Add is
    /// excluded, and the popover goes. Choose Application… takes the popover down and opens the
    /// file chooser, which in a hermetic run opens nothing of the system's: the app the scenario
    /// picks in it, an app bundle in the run's own folder, is excluded by its bundle identifier.
    @Test func `settings-add-app`() async {
      await Run.scenario("settings-add-app", arguments: ["--open", "settings:privacy"]) { run in
        let control = run.control
        let addApp = Target.identifier("privacy.addApp", in: "Privacy")
        let chooseApplication = Target.identifier("addApp.chooseApplication", in: "Privacy")
        let field = Target.identifier("addApp.bundleID", in: "Privacy")
        let excluded = {
          try await control.setting("excludedBundleIDs").array?.compactMap(\.string) ?? []
        }
        let popoverIsUp = { try await control.first(chooseApplication) != nil }
        let openPopover = { (step: String) in
          _ = try await control.scroll(addApp)
          run.check("\(step): a click on Add App… lands", true, try await control.click(addApp).ok)
          let up = try await run.settled(true, popoverIsUp)
          run.check("\(step): the popover comes up", true, up)
          if !up { try await Self.logWhatIsUp(run) }
        }

        guard try await control.waitWindow("Privacy", timeout: 20) else {
          throw AppProcess.Failure("Settings never opened on the Privacy pane")
        }
        let before = try await excluded()

        try await openPopover("typing")
        let label = try await control.find(.role("AXStaticText", in: "Privacy")).first {
          $0.texts.contains("Bundle identifier")
        }
        let typed = try await control.first(field)
        run.check("the field's label is drawn", true, label != nil)
        run.check(
          "the label is above the field",
          true,
          label.flatMap { label in
            typed.map { label.frame[1] + label.frame[3] <= $0.frame[1] }
          }
        )
        run.check(
          "VoiceOver names the field by its label",
          true,
          typed.map { [$0.label, $0.title].contains("Bundle identifier") }
        )
        run.check(
          "Choose a Running App is offered too",
          true,
          try await control.first(.identifier("addApp.runningApps", in: "Privacy")) != nil
        )
        run.check("a click on the field lands", true, try await control.click(field).ok)
        run.check(
          "an identifier is typed into the field",
          true,
          try await control.type("com.example.Typed", in: "Privacy").ok
        )
        run.check(
          "the field holds it",
          "com.example.Typed",
          try await run.settled("com.example.Typed") { try await control.first(field)?.value ?? "" }
        )
        run.check(
          "a click on Add lands",
          true,
          try await control.click(.identifier("addApp.add", in: "Privacy")).ok
        )
        run.check(
          "the typed identifier is excluded",
          before + ["com.example.Typed"],
          try await run.settled(before + ["com.example.Typed"], excluded)
        )
        run.check("the popover goes", false, try await run.settled(false, popoverIsUp))

        let app = try Self.makeApp(in: run.evidence, bundleID: "com.example.Chosen")
        try await openPopover("choosing")
        run.check(
          "a click on Choose Application… lands",
          true,
          try await control.click(chooseApplication).ok
        )
        run.check(
          "the popover goes for the file chooser",
          false,
          try await run.settled(false, popoverIsUp)
        )
        run.check(
          "the app is picked in the file chooser",
          true,
          try await control.chooseFile(app).ok
        )
        run.check(
          "the picked app is excluded by its bundle identifier",
          before + ["com.example.Typed", "com.example.Chosen"],
          try await run.settled(before + ["com.example.Typed", "com.example.Chosen"], excluded)
        )
      }
    }

    /// An app bundle with `bundleID` in `folder`, for the file chooser to pick: no app on the
    /// Mac is read.
    private static func makeApp(in folder: URL, bundleID: String) throws -> URL {
      let app = folder.appendingPathComponent("Chosen.app", isDirectory: true)
      let contents = app.appendingPathComponent("Contents", isDirectory: true)
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      let info: [String: String] = [
        "CFBundleIdentifier": bundleID, "CFBundleName": "Chosen", "CFBundlePackageType": "APPL",
      ]
      try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
      return app
    }

    /// The app's windows, and every popover and control of the Add App popover in them, for a
    /// run where the popover was not found.
    private static func logWhatIsUp(_ run: Run) async throws {
      for window in try await run.control.windows() {
        run.log("window \"\(window.title)\" number \(window.number) level \(window.level)")
      }
      for element in try await run.control.find(.everything())
      where element.role == "AXPopover" || element.identifier.hasPrefix("addApp.")
        || element.identifier == "privacy.addApp"
      {
        run.log(
          "\(element.role) \"\(element.identifier)\" in \"\(element.window)\" at \(element.frame)"
        )
      }
    }
  }
#endif
