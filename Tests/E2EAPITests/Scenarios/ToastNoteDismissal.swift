#if E2EAPI
  import AthinaControlProtocol
  import Testing

  extension Scenarios {
    /// A note that names a next step waits for the person rather than a timer, and before Allow
    /// comes down only on their next click, since no key is watched until Athina may watch.
    ///
    /// Started without the seeded Allow, a press of the talk-back shortcut (recorded first in
    /// Settings > General) brings up the note saying Athina is not allowed to watch and how to
    /// allow it. It is still up after the replay's clock moves a minute on, far past the reading
    /// time that takes an ordinary note down, and after a key press in one of Athina's windows,
    /// posted to Athina's own event queue as the window server delivers one (docs/e2e.md "The
    /// control API"); a click outside Athina's windows takes it down. It is launched in a
    /// locale other than US English, which the Language row would name had the run asked the Mac
    /// about speech, so that row also proves a hermetic run never asks (docs/e2e.md "Hermetic
    /// runs").
    ///
    /// Once Allow is given through the menu item that note names, and a suggestion is up, the
    /// notes talking back leaves say what to do next as well: a press that heard nothing says to
    /// hold the shortcut and speak again, and a press while paused names Resume Watching.
    @Test func `toast-note-dismissal`() async {
      await Run.scenario(
        "toast-note-dismissal",
        // The last -AppleLocale wins, so this replaces the harness's own.
        arguments: ["-AppleLocale", "en_GB", "--open", "settings:general"],
        consented: false
      ) { run in
        let control = run.control
        let note = "Athina note"
        let recorder = Target.identifier("voice.talkBackShortcut", in: "General")
        let talkBack = ControlValue.object(["keyCode": .number(17), "modifiers": .number(11)])
        let noteUp = { (present: Bool) in
          try await control.waitWindow(note, present: present, timeout: 5)
        }
        let noteText = {
          try await control.find(.everything(in: note)).flatMap(\.texts).joined(separator: "\n")
        }
        // Brings the note up with a press of the talk-back shortcut.
        let pressTalkBack = {
          guard try await control.hotKey("talk-back").ok, try await noteUp(true) else {
            throw AppProcess.Failure("a press of the talk-back shortcut brought up no note")
          }
        }

        guard try await control.waitWindow("General", timeout: 20) else {
          throw AppProcess.Failure("Settings never opened on the General pane")
        }
        let language = {
          try await control.find(.everything(in: "General")).flatMap(\.texts).first {
            $0.hasPrefix("Available for ") || $0.hasPrefix("Speech in ")
          } ?? ""
        }
        let available = "Available for English (United States)"
        run.check(
          "speech is available as English, whatever this Mac understands",
          available,
          try await run.settled(available, language)
        )
        guard try await control.click(recorder).ok,
          try await control.key(17, holding: [.control, .option, .command], in: "General").ok,
          try await control.waitSetting("mentor.pushToTalkHotKey", equals: talkBack).ok
        else { throw AppProcess.Failure("the talk-back shortcut could not be recorded") }

        try await pressTalkBack()
        run.check(
          "the note names the next step",
          true,
          try await noteText().contains("Choose Allow Watching in the Athina menu")
        )
        run.check(
          "the replay's clock moves a minute on",
          true,
          try await control.advance(seconds: 60).ok
        )
        run.check(
          "the note is still up, waiting for the person",
          false,
          try await control.waitWindow(note, present: false, timeout: 2)
        )
        // F19, a key that types nothing, pressed in one of Athina's windows.
        run.check(
          "a key is pressed",
          true,
          try await control.key(80, in: "General")["dispatched"]?.bool
        )
        run.check(
          "the key press leaves the note up, since no key is watched before Allow",
          false,
          try await control.waitWindow(note, present: false, timeout: 2)
        )
        run.check(
          "a click outside Athina's windows reaches the note",
          true,
          try await control.outsideClick(x: 40, y: 400)["heard"]?.bool
        )
        run.check("the click takes the note down", true, try await noteUp(false))

        // Allow, by the step the note named, and a suggestion to talk back to.
        _ = try await control.menu(press: "Allow Watching…")
        let consentWindow = "Athina and Your Privacy"
        guard try await control.waitWindow(consentWindow, timeout: 5),
          try await control.click(.identifier("consent.allow", in: consentWindow)).ok,
          try await control.waitSetting("consent.answer", equals: .string("allowed")).ok,
          try await control.waitWindow(consentWindow, present: false, timeout: 5)
        else { throw AppProcess.Failure("Allow could not be given from the menu") }
        _ = try await run.scriptedToast()
        // The newest announcement so far, the one before whatever a press brings.
        let newestAnnouncement = {
          var newest: Int?
          while let next = try await control.waitEvent("announcement", after: newest, timeout: 0.5)
          {
            newest = next.sequence
          }
          return newest
        }
        // The note a press brings, as the toast shows it and VoiceOver reads it word for word:
        // `line` once it is among what VoiceOver heard after `before`, else everything it heard.
        let noteAfter = { (line: String, before: Int?) in
          var heard: [String] = []
          var last = before
          while let next = try await control.waitEvent(
            "announcement",
            after: last,
            timeout: heard.isEmpty ? 5 : 1
          ) {
            last = next.sequence
            heard.append(next.event["text"] ?? "")
            if heard.last == line { return line }
          }
          return heard.isEmpty ? "no note" : heard.joined(separator: " | ")
        }

        let notCaught = "Athina did not catch that. Hold the shortcut and speak again."
        let beforeNotCaught = try await newestAnnouncement()
        run.check(
          "a press and release of the talk-back shortcut is heard",
          true,
          try await control.hotKey("talk-back").ok
        )
        run.check(
          "a press that heard nothing says to speak again",
          notCaught,
          try await noteAfter(notCaught, beforeNotCaught)
        )

        let paused = """
          Athina is paused, so it is not listening. Choose Resume Watching in the Athina menu, \
          then hold the shortcut again.
          """
        run.check(
          "a press of the pause shortcut is heard",
          true,
          try await control.hotKey("pause").ok
        )
        let beforePaused = try await newestAnnouncement()
        _ = try await control.hotKey("talk-back")
        run.check(
          "a press while paused names Resume Watching",
          paused,
          try await noteAfter(paused, beforePaused)
        )
      }
    }
  }
#endif
