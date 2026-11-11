import Foundation

/// Text recognition effort for the on-device OCR pass.
public enum OCRLevel: String, Codable, Sendable, CaseIterable, Identifiable {
  case fast
  case accurate

  /// The raw value, which is also what settings.json stores.
  public var id: String { rawValue }

  /// The level's name in the Settings picker, "Fast" or "Accurate".
  public var label: String {
    switch self {
    case .fast: "Fast"
    case .accurate: "Accurate"
    }
  }
}

/// Every threshold and cadence the sensing pipeline uses, in one place.
///
/// Read with `init(json:)`, so a settings file an older build wrote keeps
/// working when new fields are added: a missing field takes its default.
public struct SensingSettings: SettingsSection, Equatable, Sendable {
  // MARK: Cadence

  /// Delay after an app or window switch before capturing, so the new
  /// window has finished drawing.
  public var focusSettleDelay: TimeInterval = 0.35
  /// Quiet time after a burst of typing or mouse activity before capturing.
  public var inputSettleDelay: TimeInterval = 1.5
  /// Slow floor cadence while the user is active.
  public var floorInterval: TimeInterval = 5
  /// Hard lower bound between two captures, whatever triggered them.
  public var minCaptureInterval: TimeInterval = 0.75
  /// Seconds without any input after which sensing stops until input resumes.
  public var idleThreshold: TimeInterval = 60
  /// How often the pipeline polls input activity while the user is active.
  public var inputPollInterval: TimeInterval = 0.5
  /// How often the pipeline polls input activity while idle.
  public var idlePollInterval: TimeInterval = 2

  // MARK: Frames

  /// Captured frames are downscaled so their longest edge is at most this.
  public var maxFrameDimension: Int = 1280
  /// Frames whose perceptual hash is within this Hamming distance of the
  /// previous kept frame are dropped (unless the focus or text changed).
  public var hashDistanceThreshold: Int = 4
  /// JPEG quality for stored thumbnails, 0...1.
  public var thumbnailJPEGQuality: Double = 0.5
  /// Vision text recognition level.
  ///
  /// Accurate by default: the fast level finds no text at all in light-on-dark
  /// UI such as terminals and dark mode editors, at any frame size.
  public var ocrLevel: OCRLevel = .accurate

  // MARK: Journal

  /// Thumbnails are deleted after this long.
  public var thumbnailRetention: TimeInterval = 6 * 3600
  /// Observations and events are deleted after this long.
  public var textRetention: TimeInterval = 7 * 86400
  /// When the journal grows past this, the oldest thumbnails and then the
  /// oldest observations are deleted until it fits.
  public var journalSizeCapBytes: Int64 = 500 * 1024 * 1024
  /// How often retention runs while the app is running.
  public var retentionInterval: TimeInterval = 600

  // MARK: Privacy

  /// Bundle identifiers under which no capture, OCR, or journaling happens.
  public var excludedBundleIDs: [String] = ExcludedApps.defaults
  /// The version of `ExcludedApps.defaults` the excluded apps were last brought up to
  /// (`migrated(_:)`), which a file written before there were versions lacks; a later build's
  /// version is kept as it is.
  var excludedDefaultsVersion = ExcludedApps.defaultsVersion
  /// The keyboard shortcut that pauses and resumes watching from any app;
  /// nil once the person clears it.
  public var pauseShortcut: HotKey? {
    get { pauseHotKeyCleared ? nil : pauseHotKey }
    set {
      if let newValue { pauseHotKey = newValue }
      pauseHotKeyCleared = newValue == nil
    }
  }
  /// The last pause combination, kept even after it is cleared, since every
  /// earlier build reads this key as a combination that is always set: one
  /// of those keeps it rather than failing to read the file.
  private var pauseHotKey = HotKey.defaultPause
  /// Whether the person cleared the pause shortcut, which earlier builds do
  /// not read.
  private var pauseHotKeyCleared = false
  /// The answer to the consent page for Anthropic, or nil when it was
  /// never given.
  ///
  /// Nil on every install until the person answers, including one from before
  /// the window existed, so nothing is sensed or sent before Allow. Every
  /// earlier build reads this key, and knows only Anthropic, so another
  /// provider's answer is never kept here.
  public var consent: Consent?
  /// The answers for every other provider, keyed by `ModelProvider.rawValue`.
  ///
  /// Each provider sends to a different company, so each needs its own Allow.
  public var providerConsents: [String: Consent] = [:]

  /// The answer given for `provider`, or nil when none was.
  public func consent(for provider: ModelProvider) -> Consent? {
    provider == .anthropic ? consent : providerConsents[provider.rawValue]
  }

  /// Records `answer` as the answer for `provider`.
  public mutating func setConsent(_ answer: Consent, for provider: ModelProvider) {
    if provider == .anthropic {
      consent = answer
    } else {
      providerConsents[provider.rawValue] = answer
    }
  }

  /// Records a withdrawal for every provider a person can choose, so
  /// switching providers never resumes under an Allow given before it.
  public mutating func withdrawConsent(at date: Date) {
    for provider in ModelProvider.chatProviders {
      setConsent(Consent(answer: .declined, at: date), for: provider)
    }
  }

  /// Whether the person has allowed Athina to watch and send to the provider
  /// in force (`Consent.grants`).
  public var hasConsent: Bool { Consent.grants(consent(for: mentor.provider)) }

  // MARK: Mentor loop

  /// The mentor loop's own section, stored under `mentor` in the same file.
  public var mentor = MentorSettings()

  // MARK: Advanced

  /// Settings > Advanced > Enable debug panel: whether that pane and the menu
  /// bar menu offer the debug panel.
  ///
  /// Off until the person turns it on, including on an install from before it
  /// existed; a replay or recording opens the panel with `--open debug`
  /// whatever this says (`DebugPanelAccess`).
  public var showDebugPanel = false

  // MARK: Initializers

  /// Creates the default settings.
  public init() {}

  // MARK: Settable ranges

  /// Settable range for `focusSettleDelay`.
  public static let focusSettleDelayRange: ClosedRange<TimeInterval> = 0...5
  /// Settable range for `inputSettleDelay`.
  public static let inputSettleDelayRange: ClosedRange<TimeInterval> = 0.1...30
  /// Settable range for `floorInterval`.
  public static let floorIntervalRange: ClosedRange<TimeInterval> = 1...600
  /// Settable range for `minCaptureInterval`.
  public static let minCaptureIntervalRange: ClosedRange<TimeInterval> = 0.1...60
  /// Settable range for `idleThreshold`.
  public static let idleThresholdRange: ClosedRange<TimeInterval> = 5...3600
  /// Settable range for `inputPollInterval`.
  public static let inputPollIntervalRange: ClosedRange<TimeInterval> = 0.1...5
  /// Settable range for `idlePollInterval`.
  public static let idlePollIntervalRange: ClosedRange<TimeInterval> = 0.5...30
  /// Settable range for `maxFrameDimension`.
  public static let maxFrameDimensionRange: ClosedRange<Int> = 320...4096
  /// Settable range for `hashDistanceThreshold`: none to every bit differing.
  public static let hashDistanceThresholdRange: ClosedRange<Int> = 0...PerceptualHash.bitCount
  /// Settable range for `thumbnailJPEGQuality`.
  public static let thumbnailJPEGQualityRange: ClosedRange<Double> = 0.1...1
  /// Settable range for `thumbnailRetention` and `textRetention`: a minute to
  /// a year.
  public static let retentionRange: ClosedRange<TimeInterval> = 60...(365 * 86400)
  /// Settable range for `journalSizeCapBytes`: 10 MiB to 100 GiB.
  public static let journalSizeCapBytesRange: ClosedRange<Int64> =
    (10 * 1024 * 1024)...(100 * 1024 * 1024 * 1024)
  /// Settable range for `retentionInterval`.
  public static let retentionIntervalRange: ClosedRange<TimeInterval> = 30...86400

  /// Clamps every value into a range the pipeline can operate with.
  public func validated() -> SensingSettings {
    var s = self
    s.focusSettleDelay = s.focusSettleDelay.clamped(to: Self.focusSettleDelayRange)
    s.inputSettleDelay = s.inputSettleDelay.clamped(to: Self.inputSettleDelayRange)
    s.floorInterval = s.floorInterval.clamped(to: Self.floorIntervalRange)
    s.minCaptureInterval = s.minCaptureInterval.clamped(to: Self.minCaptureIntervalRange)
    s.idleThreshold = s.idleThreshold.clamped(to: Self.idleThresholdRange)
    s.inputPollInterval = s.inputPollInterval.clamped(to: Self.inputPollIntervalRange)
    s.idlePollInterval = s.idlePollInterval.clamped(to: Self.idlePollIntervalRange)
    s.maxFrameDimension = s.maxFrameDimension.clamped(to: Self.maxFrameDimensionRange)
    s.hashDistanceThreshold = s.hashDistanceThreshold.clamped(to: Self.hashDistanceThresholdRange)
    s.thumbnailJPEGQuality = s.thumbnailJPEGQuality.clamped(to: Self.thumbnailJPEGQualityRange)
    s.thumbnailRetention = s.thumbnailRetention.clamped(to: Self.retentionRange)
    s.textRetention = max(s.textRetention.clamped(to: Self.retentionRange), s.thumbnailRetention)
    s.journalSizeCapBytes = s.journalSizeCapBytes.clamped(to: Self.journalSizeCapBytesRange)
    s.retentionInterval = s.retentionInterval.clamped(to: Self.retentionIntervalRange)
    s.excludedBundleIDs = ExcludedApps.normalized(s.excludedBundleIDs)
    s.mentor = s.mentor.validated()
    // One combination cannot both pause and listen; the pause key wins.
    if s.mentor.pushToTalkHotKey == s.pauseShortcut { s.mentor.pushToTalkHotKey = nil }
    return s
  }

  /// `file` with excluded apps saved under an earlier version of the defaults brought up to the
  /// current one: each app the defaults added since is excluded too, after the person's own
  /// entries, and nothing they chose is removed or changed.
  ///
  /// The file then records the current version, so this happens once, and an app the person
  /// removes afterwards stays removed.
  ///
  /// Its mentor section is migrated too (`MentorSettings.migrated(_:)`).
  public static func migrated(_ file: JSONValue) -> JSONValue {
    guard case .object(var fields) = file else { return file }
    if let mentor = fields["mentor"] { fields["mentor"] = MentorSettings.migrated(mentor) }
    guard case .array(let saved)? = fields["excludedBundleIDs"],
      let version = savedDefaultsVersion(fields["excludedDefaultsVersion"]),
      version < ExcludedApps.defaultsVersion
    else { return .object(fields) }
    let ids = saved.compactMap { value -> String? in
      guard case .string(let id) = value else { return nil }
      return id
    }
    let added = ExcludedApps.defaultsAdded(since: version, missingFrom: ids)
    fields["excludedBundleIDs"] = .array(saved + added.map(JSONValue.string))
    fields["excludedDefaultsVersion"] = .number(Double(ExcludedApps.defaultsVersion))
    return .object(fields)
  }

  /// The version of the defaults a file's excluded apps were saved under: 0 when the file has
  /// none, and nil when it is not a whole number, which reading the file then refuses.
  private static func savedDefaultsVersion(_ value: JSONValue?) -> Int? {
    switch value {
    case nil, .null?: 0
    case .number(let number)?: Int(exactly: number)
    default: nil
    }
  }

  /// The excluded bundle identifiers as a lowercase set for matching.
  public var excludedBundleIDSet: Set<String> {
    Set(excludedBundleIDs.map { $0.lowercased() })
  }

  /// Whether the app with `bundleID` is excluded, matched ignoring case; an
  /// app without a bundle identifier never is.
  public func isExcluded(bundleID: String?) -> Bool {
    ExcludedApps.matches(bundleID: bundleID, excluded: excludedBundleIDSet)
  }
}

extension Comparable {
  /// This value moved to the nearer end of `range` when it lies outside it.
  public func clamped(to range: ClosedRange<Self>) -> Self {
    min(max(self, range.lowerBound), range.upperBound)
  }
}
