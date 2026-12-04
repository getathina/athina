#if E2EAPI
  import AthinaControlProtocol
  import Foundation
  import Testing

  extension Scenarios {
    /// A context, a Never for This rule or an excluded app removed in Settings comes back with
    /// Undo, VoiceOver hears each, and Restore Defaults keeps the apps the person excluded.
    ///
    /// Settings > Little Owl: a context is added through the New Context sheet, its Remove button
    /// removes it, a row under the list offers Undo, and Undo puts it back as it was. A rule made
    /// with Never for This on a suggestion is removed and put back the same way. Settings >
    /// Privacy: Keychain Access's Remove button takes it off the excluded apps, and Undo puts it
    /// back at its own place in the list, ahead of the rest. Removed once more, it comes back with
    /// Restore Defaults, which keeps every app the seeded settings exclude beyond the defaults,
    /// as a person's own, and is then disabled. Each removal and each Undo is announced. A Remove
    /// button is destructive, so it is pressed through accessibility rather than clicked, as
    /// AppKit keeps a click into a window that is not in front from destroying anything
    /// (docs/e2e.md "The control API").
    @Test func `settings-undo`() async {
      await Run.scenario("settings-undo", arguments: ["--open", "settings:mentoring"]) { run in
        let control = run.control
        let name = Target.identifier("contextEditor.name", in: "Little Owl")
        let contextNames = {
          try await control.setting("mentor.contexts").array?.compactMap {
            $0[path: "name"]?.string
          }
            ?? []
        }
        let excluded = {
          try await control.setting("excludedBundleIDs").array?.compactMap(\.string) ?? []
        }
        let announced = { (text: String) in
          try await control.waitEvent("announcement", matching: ["text": text]) != nil
        }

        guard try await control.waitWindow("Little Owl", timeout: 20) else {
          throw AppProcess.Failure("Settings never opened on the Little Owl pane")
        }
        guard try await control.click(.identifier("contexts.addContext", in: "Little Owl")).ok,
          try await control.click(name).ok,
          try await control.type("deep work\r", in: "Little Owl").ok
        else { throw AppProcess.Failure("no context could be added") }
        run.check(
          "a context is added to remove",
          ["deep work"],
          try await run.settled(["deep work"], contextNames)
        )

        run.check(
          "the context's Remove button is pressed",
          true,
          try await control.press(.label("Remove deep work", in: "Little Owl")).ok
        )
        run.check("the context is removed", [], try await run.settled([], contextNames))
        run.check("VoiceOver hears the removal", true, try await announced("Removed deep work"))
        try await run.picture("Little Owl", "context-removed")
        let undoContext = Target.identifier("contexts.undoRemove", in: "Little Owl")
        run.check("a row offers Undo", true, try await control.first(undoContext) != nil)
        run.check("a click on Undo lands", true, try await control.click(undoContext).ok)
        run.check(
          "Undo puts the context back",
          ["deep work"],
          try await run.settled(["deep work"], contextNames)
        )
        run.check("VoiceOver hears it come back", true, try await announced("Restored deep work"))
        run.check(
          "the Undo row goes once it is used",
          true,
          try await run.settled(true) { try await control.first(undoContext) == nil }
        )

        // A rule is made the one way a person makes one, with Never for This on a suggestion.
        let rules = { try await control.setting("mentor.neverRules").array?.count ?? 0 }
        _ = try await run.scriptedToast()
        run.check(
          "a click on Never for This lands",
          true,
          try await control.click(.identifier("toast.never", in: "Athina suggestion")).ok
        )
        run.check("Never for This makes a rule", 1, try await run.settled(1, rules))
        let ruleRemoveLabel = {
          try await control.find(.everything(in: "Little Owl")).first {
            $0.label.hasPrefix("Remove ") && $0.label.hasSuffix(" in TextEdit")
          }?
          .label ?? ""
        }
        guard try await run.settled(true, { try await !ruleRemoveLabel().isEmpty }) else {
          throw AppProcess.Failure("the rule never showed in Settings > Little Owl")
        }
        let removeRuleLabel = try await ruleRemoveLabel()
        let ruleName = String(removeRuleLabel.dropFirst("Remove ".count))
        let removeRule = Target.label(removeRuleLabel, in: "Little Owl")
        _ = try await control.scroll(removeRule)
        run.check(
          "the rule's Remove button is pressed",
          true,
          try await control.press(removeRule).ok
        )
        run.check("the rule is removed", 0, try await run.settled(0, rules))
        run.check(
          "VoiceOver hears the rule's removal",
          true,
          try await announced("Removed \(ruleName)")
        )
        let undoRule = Target.identifier("mentoring.undoRemoveRule", in: "Little Owl")
        _ = try await control.scroll(undoRule)
        run.check("a row offers Undo for the rule", true, try await control.first(undoRule) != nil)
        run.check("a click on the rule's Undo lands", true, try await control.click(undoRule).ok)
        run.check("Undo puts the rule back", 1, try await run.settled(1, rules))
        run.check(
          "VoiceOver hears the rule come back",
          true,
          try await announced("Restored \(ruleName)")
        )

        guard try await control.click(.label("Privacy", in: "Little Owl")).ok,
          try await control.waitWindow("Privacy", timeout: 5)
        else { throw AppProcess.Failure("the Privacy pane never showed") }
        let before = try await excluded()
        run.check(
          "Keychain Access is excluded first",
          "com.apple.keychainaccess",
          before.first
        )
        let remove = Target.label("Remove Keychain Access", in: "Privacy")
        _ = try await control.scroll(remove)
        run.check(
          "Keychain Access's Remove button is pressed",
          true,
          try await control.press(remove).ok
        )
        run.check(
          "Keychain Access is no longer excluded",
          false,
          try await run.settled(false) { try await excluded().contains("com.apple.keychainaccess") }
        )
        run.check(
          "VoiceOver hears the removal",
          true,
          try await announced("Removed Keychain Access")
        )
        let undoApp = Target.identifier("privacy.undoRemoveApp", in: "Privacy")
        _ = try await control.scroll(undoApp)
        try await run.picture("Privacy", "app-removed")
        run.check("a click on Undo lands", true, try await control.click(undoApp).ok)
        run.check(
          "Undo puts Keychain Access back at its place",
          before,
          try await run.settled(before, excluded)
        )

        run.check(
          "Keychain Access's Remove button is pressed again",
          true,
          try await control.press(remove).ok
        )
        run.check(
          "Keychain Access is off the excluded apps again",
          false,
          try await run.settled(false) { try await excluded().contains("com.apple.keychainaccess") }
        )
        let restore = Target.identifier("privacy.restoreDefaults", in: "Privacy")
        _ = try await control.scroll(restore)
        run.check("a click on Restore Defaults lands", true, try await control.click(restore).ok)
        let restored = Array(before.dropFirst()) + ["com.apple.keychainaccess"]
        run.check(
          "Restore Defaults puts Keychain Access back and keeps every app the person excluded",
          restored,
          try await run.settled(restored, excluded)
        )
        run.check(
          "Restore Defaults is disabled with no default missing",
          false,
          try await run.settled(false) { try await control.first(restore)?.enabled ?? true }
        )
      }
    }

    /// A number typed outside a Settings row's range is set to the nearest allowed one as the
    /// edit ends, and the row says so; a replayed Test Connection's result is announced.
    ///
    /// Settings > Models' Spend at most takes $5,000 typed and ended with Tab: the setting
    /// becomes $1,000.00, the most it can be, and the row and VoiceOver both say it was set to
    /// that and what the range is, where before the number changed out of sight. $0 settles at
    /// $0.05 the same way, and an amount inside the range is taken as typed, with no correction.
    /// The row's help names the range from the start. Test Connection, which a replay answers
    /// from its recording, says what it found in the row and to VoiceOver.
    @Test func `settings-corrections`() async {
      await Run.scenario("settings-corrections", arguments: ["--open", "settings:models"]) { run in
        let control = run.control
        let field = Target.identifier("models.spendCap", in: "Models")
        let cap = { try await control.setting("mentor.hourlySpendCap").number }
        let texts = {
          try await control.find(.everything(in: "Models")).flatMap(\.texts).joined(separator: "\n")
        }
        // Clicks into the field, selects what it holds, and types over it, ending the edit with
        // Tab the way a person moves on.
        let typeAmount = { (typed: String) in
          guard try await control.scroll(field).ok, try await control.click(field).ok,
            try await control.type("a", holding: [.command], in: "Models").ok
          else { return false }
          return try await control.type(typed + "\t", in: "Models").ok
        }
        let correction = { (to: String) in
          "Set to \(to), since it can be from $0.05 to $1,000.00."
        }

        guard try await control.waitWindow("Models", timeout: 20) else {
          throw AppProcess.Failure("Settings never opened on the Models pane")
        }
        run.check(
          "the row's help names its range",
          true,
          try await texts().contains("From $0.05 to $1,000.00.")
        )

        run.check("$5,000 is typed into Spend at most", true, try await typeAmount("5000"))
        run.check("the setting is the most it can be", 1000, try await run.settled(1000, cap))
        run.check(
          "the row says what it was set to and the range",
          true,
          try await run.settled(true) { try await texts().contains(correction("$1,000.00")) }
        )
        run.check(
          "VoiceOver hears the correction",
          true,
          try await control.waitEvent("announcement", matching: ["text": correction("$1,000.00")])
            != nil
        )
        try await run.picture("Models", "corrected")

        run.check("$0 is typed into Spend at most", true, try await typeAmount("0"))
        run.check("the setting is the least it can be", 0.05, try await run.settled(0.05, cap))
        run.check(
          "the row says what it was set to",
          true,
          try await run.settled(true) { try await texts().contains(correction("$0.05")) }
        )
        let lastCorrection = try await control.waitEvent(
          "announcement",
          matching: ["text": correction("$0.05")]
        )

        run.check("$3 is typed into Spend at most", true, try await typeAmount("3"))
        run.check("an amount in range is taken as typed", 3, try await run.settled(3, cap))
        run.check(
          "no correction is shown for it",
          false,
          try await run.settled(false) { try await texts().contains("Set to ") }
        )

        let test = Target.role("AXButton", label: "Test Connection", in: "Models")
        _ = try await control.scroll(test)
        run.check("a click on Test Connection lands", true, try await control.click(test).ok)
        let result = try await control.waitEvent(
          "announcement",
          after: lastCorrection?.sequence,
          matching: ["priority": "medium"]
        )
        run.check(
          "VoiceOver hears what the test found",
          true,
          result?.event["text"]?.hasPrefix("Replayed: ") == true
            || result?.event["text"]?.contains("recorded") == true
        )
      }
    }
  }
#endif
