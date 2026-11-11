import Foundation
import TestSupport
import Testing

@testable import AthinaCore

@Suite struct KeyStoreTests {
  @Test func inMemoryStoreRoundTrips() throws {
    let store = InMemoryKeyStore()
    #expect(try store.load(for: .anthropic) == nil)
    try store.save("sk-ant-test-1234", for: .anthropic)
    #expect(try store.load(for: .anthropic) == "sk-ant-test-1234")
    try store.save("sk-ant-test-5678", for: .anthropic)
    #expect(try store.load(for: .anthropic) == "sk-ant-test-5678")
    try store.delete(for: .anthropic)
    #expect(try store.load(for: .anthropic) == nil)
    try store.delete(for: .anthropic)
  }

  @Test func keysAreNormalizedAndOnlyTheTailIsShown() {
    #expect(APIKey.normalized("  sk-ant-abc \n") == "sk-ant-abc")
    #expect(APIKey.normalized("") == nil)
    #expect(APIKey.normalized("   ") == nil)
    #expect(APIKey.normalized("sk-ant abc") == nil)
    #expect(APIKey.lastFour("sk-ant-api03-abcdefWXYZ") == "WXYZ")
    #expect(APIKey.lastFour("ab") == "ab")
  }

  @Test func keychainErrorsDescribeTheOperation() {
    let error = KeyStoreError(status: -25300, operation: "read")
    #expect(error.description.hasPrefix("keychain read: "))
  }
}

@Suite struct MentorSettingsTests {
  @Test func defaultsMatchTheSpec() {
    let s = MentorSettings()
    #expect(s.triageModelInfo == ModelCatalog.jev)
    #expect(s.triageModelInfo.id == "jev-1.14.0")
    #expect(s.mentorModel == "claude-opus-5-5")
    #expect(s.understandingModel == "claude-opus-5")
    #expect(s.mentorEffort == .medium)
    #expect(s.effort(for: .triage) == nil)
    #expect(s.effort(for: .mentor) == .medium)
    #expect(s.model(for: .test) == ModelCatalog.haiku45)
    #expect(TierModels.openAIDefaults.mentor == "gpt-6-astra")
    #expect(TierModels.openAIDefaults.understanding == "gpt-6-sol")
    #expect(TierModels.openCodeDefaults.mentor == "claude-opus-5")
    #expect(Effort.allCases.contains(.xhigh))
    #expect(s.triageMinInterval == 20)
    #expect(s.mentorMinInterval == 120)
    #expect(s.hourlySpendCap == 1)
    #expect(s.toastTimeout == 60)
    #expect(s.sendThumbnail)
    #expect(s.enabled)
    #expect(ModelCatalog.mentorChoices.map(\.id).contains("claude-fable-5-1"))
  }

  @Test func missingKeysTakeDefaultsAndBadModelsFallBack() throws {
    let data = Data(
      #"""
      {"mentor": {"mentorModel": "claude-haiku-4-5-20251001", "triageMinInterval": 1, \#
      "hourlySpendCap": 5000}}
      """#
      .utf8
    )
    let decoded = try SensingSettings(json: data)
    #expect(decoded.mentor.mentorModel == "claude-opus-5-5")
    #expect(decoded.mentor.triageMinInterval == 5)
    #expect(decoded.mentor.hourlySpendCap == 1000)
    #expect(decoded.mentor.mentorMinInterval == 120)
    #expect(decoded.floorInterval == SensingSettings().floorInterval)
  }

  @Test(.temporaryDirectory) func settingsFileRoundTripsMentorSection() throws {
    let url = TemporaryDirectory.url.appendingPathComponent("settings.json")
    let store = SettingsStore(url: url)
    var settings = SensingSettings()
    settings.mentor.mentorModel = "claude-fable-5-1"
    settings.mentor.sendThumbnail = false
    settings.mentor.neverRules = [
      NeverRule(
        bundleID: "com.a",
        appName: "A",
        category: .risk,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000)
      )
    ]
    settings.mentor.prices.prices["claude-opus-5"]?.inputPerMillion = 4
    try store.save(settings)
    let loaded = store.load()
    #expect(loaded == settings)
    #expect(loaded.mentor.prices.prices["claude-opus-5"]?.inputPerMillion == 4)
    #expect(loaded.mentor.effort(for: .triage) == nil)
  }

  /// A file written before Claude Opus 5.5 was the default moves a mentor
  /// model still on Claude Opus 5 to it once; nothing else moves, and a
  /// later choice of Opus 5 stays.
  @Test func aMentorStillOnOpus5MovesToOpus55Once() throws {
    func load(_ mentor: String) throws -> MentorSettings {
      try SensingSettings(json: Data(#"{"mentor": \#(mentor)}"#.utf8)).mentor
    }
    let moved = try load(#"{"mentorModel": "claude-opus-5", "mentorEffort": "high"}"#)
    #expect(moved.mentorModel == "claude-opus-5-5")
    #expect(moved.mentorEffort == .high)
    #expect(moved.movedMentorToOpus55)

    // Another choice is the person's own, and stays.
    #expect(try load(#"{"mentorModel": "claude-fable-5-1"}"#).mentorModel == "claude-fable-5-1")
    // Opus 5 picked after the move is kept.
    #expect(
      try load(#"{"mentorModel": "claude-opus-5", "movedMentorToOpus55": true}"#).mentorModel
        == "claude-opus-5"
    )
    // OpenAI's mentor never moves: GPT-6 Astra costs more than GPT-6 Sol.
    let openAI = try load(
      #"""
      {"provider": "openai", "mentorModel": "claude-opus-5", \#
      "openAIModels": {"mentor": "gpt-6-sol", "understanding": "gpt-6-sol"}}
      """#
    )
    #expect(openAI.openAIModels.mentor == "gpt-6-sol")
    #expect(openAI.mentorModel == "claude-opus-5-5")
    // The move survives a save, so it is made only once.
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("athina-tests-\(UUID().uuidString)")
      .appendingPathComponent("settings.json")
    var settings = SensingSettings()
    settings.mentor = moved
    settings.mentor.mentorModel = "claude-opus-5"
    try SettingsStore(url: url).save(settings)
    #expect(SettingsStore(url: url).load().mentor.mentorModel == "claude-opus-5")
    // A fresh install starts on the new default with nothing to move.
    #expect(
      SettingsStore(url: url.appendingPathExtension("none")).load().mentor == MentorSettings()
    )
  }

  /// Triage has no model or effort to choose any more: an older file's are
  /// ignored, and TypeSafe is never the provider in force.
  @Test func anOlderTriageChoiceIsIgnoredAndTypeSafeIsNeverChosen() throws {
    let decoded = try SensingSettings(
      json: Data(
        #"""
        {"mentor": {"provider": "typesafe", "triageModel": "claude-sonnet-5", \#
        "triageEffort": "xhigh", "openAIModels": {"triage": "gpt-6-astra", \#
        "mentor": "gpt-6-astra", "understanding": "gpt-6-sol"}}}
        """#
        .utf8
      )
    )
    #expect(decoded.mentor.provider == .anthropic)
    #expect(decoded.mentor.triageModelInfo == ModelCatalog.jev)
    #expect(decoded.mentor.openAIModels.mentor == "gpt-6-astra")
  }

  @Test func oldSettingsFilesWithoutMentorSectionStillLoad() throws {
    let data = Data(#"{"floorInterval": 7, "excludedBundleIDs": ["com.x"]}"#.utf8)
    let decoded = try SensingSettings(json: data)
    #expect(decoded.floorInterval == 7)
    #expect(decoded.mentor == MentorSettings())
  }
}
