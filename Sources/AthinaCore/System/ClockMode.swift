import Foundation

/// Which clock the app runs on, chosen once at launch from the command line.
///
/// Every launch runs on real time (`SystemClock`) except a replay, which runs
/// on an `AdjustableClock` over real time so a scripted check can compress the
/// waits the product is built around:
///
/// - `--time-scale <n>`: the replay's clock runs n times faster than real
///   time, from 1 to `scaleRange.upperBound`
/// - `--advance-clock <interval>`: the replay's clock starts that far ahead,
///   for example `90s`, `15m`, `2h`, or `1d12h`
///
/// and the debug panel moves it ahead on demand. A command line that asked for
/// a replay it could not start keeps the replay's files, so it gets the
/// replay's clock too. Either flag on a live or recording launch is refused:
/// the app runs on real time and says why, so a live or recording run can
/// never use a controlled clock. A replay's flag with a value that cannot be
/// used is refused and said the same way, but the replay keeps its own clock
/// at real time with nothing added ahead, so the debug panel and the control
/// API's `advance` still move it.
public enum ClockMode: Equatable, Sendable {
  /// Real time.
  case system
  /// A replay's clock, `scale` times real time and started `ahead` seconds
  /// ahead, and why a clock flag was not accepted when one was not.
  case replay(scale: Double, ahead: TimeInterval, refusal: String? = nil)
  /// A clock flag outside a replay, which was not accepted; the app runs on real time.
  case refused(String)

  /// The flag that runs a replay's clock faster than real time.
  public static let scaleFlag = "--time-scale"
  /// The flag that starts a replay's clock ahead of real time.
  public static let advanceFlag = "--advance-clock"
  /// A replay's clock runs at most this many times real time: past it the
  /// sensing loop's polls come faster than a capture can finish.
  public static let scaleRange: ClosedRange<Double> = 1...100
  /// The furthest one step moves a replay's clock ahead.
  public static let maxAdvance: TimeInterval = 30 * 86400

  /// Reads the clock flags from the launch's command-line arguments.
  ///
  /// - Parameters:
  ///   - arguments: The launch's command-line arguments.
  ///   - clientMode: The launch's model client mode; the flags are honored
  ///     only in a replay, including one that could not start.
  public init(arguments: [String], clientMode: ModelClientMode) {
    let scaleArgument = LaunchArgument(ClockMode.scaleFlag, in: arguments)
    let advanceArgument = LaunchArgument(ClockMode.advanceFlag, in: arguments)
    guard clientMode.isOffline else {
      let given = [
        scaleArgument.isPresent ? ClockMode.scaleFlag : nil,
        advanceArgument.isPresent ? ClockMode.advanceFlag : nil,
      ].compactMap { $0 }
      self =
        given.isEmpty
        ? .system
        : .refused(
          """
          \(given.joined(separator: " and ")) \(given.count == 1 ? "applies" : "apply") only \
          to \(ModelClientMode.replayFlag)
          """
        )
      return
    }
    var scale = 1.0
    if scaleArgument.isPresent {
      guard let text = scaleArgument.value, let parsed = Double(text),
        ClockMode.scaleRange.contains(parsed)
      else {
        self = .replay(
          scale: 1,
          ahead: 0,
          refusal:
            """
            \(ClockMode.scaleFlag) needs a number from \
            \(Int(ClockMode.scaleRange.lowerBound)) to \(Int(ClockMode.scaleRange.upperBound))
            """
        )
        return
      }
      scale = parsed
    }
    var ahead: TimeInterval = 0
    if advanceArgument.isPresent {
      guard let text = advanceArgument.value,
        let parsed = ClockInterval.seconds(from: text),
        ClockMode.accepts(advance: parsed)
      else {
        self = .replay(
          scale: 1,
          ahead: 0,
          refusal:
            """
            \(ClockMode.advanceFlag) needs an interval such as 15m, 2h, or 1d, up to \
            \(ClockInterval.description(of: ClockMode.maxAdvance))
            """
        )
        return
      }
      ahead = parsed
    }
    self = .replay(scale: scale, ahead: ahead)
  }

  /// Why a clock flag was not accepted, or nil when none was refused.
  public var refusal: String? {
    switch self {
    case .system: nil
    case .replay(_, _, let refusal): refusal
    case .refused(let reason): reason
    }
  }

  /// Whether one step may move a replay's clock ahead by `seconds`.
  public static func accepts(advance seconds: TimeInterval) -> Bool {
    seconds > 0 && seconds <= maxAdvance
  }

  /// The clock for this mode, and the handle that moves it, which only a replay
  /// has.
  ///
  /// A replay's clock starts at real time; `startReplay` moves it to where the
  /// replay starts.
  public func makeClock(
    base: some AthinaClock = SystemClock()
  ) -> (clock: any AthinaClock, control: AdjustableClock?) {
    switch self {
    case .system, .refused:
      return (base, nil)
    case .replay(let scale, _, _):
      let clock = AdjustableClock(running: base, scale: scale)
      return (clock, clock)
    }
  }

  /// Moves a replay's clock to where the replay starts, which is
  /// `--advance-clock` ahead of real time.
  ///
  /// Every replay makes a directory of its own and so opens an empty journal,
  /// so there is never anything to carry on from.
  public func startReplay(_ clock: AdjustableClock) {
    guard case .replay(_, let ahead, _) = self, ahead > 0 else { return }
    clock.advance(by: .seconds(ahead))
  }
}

/// Intervals as a person types them for the clock: a number and a unit, `s`,
/// `m`, `h`, or `d`, as many as needed (`1h30m`), or a bare number of seconds.
public enum ClockInterval {
  private static let units: [Character: TimeInterval] = ["s": 1, "m": 60, "h": 3600, "d": 86400]

  /// The interval in seconds, or nil when the text is not one.
  public static func seconds(from text: String) -> TimeInterval? {
    let compact = text.lowercased().filter { !$0.isWhitespace }
    guard !compact.isEmpty else { return nil }
    if let plain = TimeInterval(compact) { return plain.isFinite ? plain : nil }
    var total: TimeInterval = 0
    var number = ""
    for character in compact {
      if character.isNumber || character == "." {
        number.append(character)
      } else if let unit = units[character], let value = TimeInterval(number) {
        total += value * unit
        number = ""
      } else {
        return nil
      }
    }
    return number.isEmpty && total.isFinite ? total : nil
  }

  /// Whole days, hours, minutes, and seconds, largest first, leaving out
  /// the ones that are zero: "1d 2h", "15m", and 3630 seconds as "1h 30s".
  public static func description(of seconds: TimeInterval) -> String {
    var remaining = Int(seconds.rounded())
    guard remaining > 0 else { return "0s" }
    var parts: [String] = []
    for (unit, size) in [("d", 86400), ("h", 3600), ("m", 60), ("s", 1)] where remaining >= size {
      parts.append("\(remaining / size)\(unit)")
      remaining %= size
    }
    return parts.joined(separator: " ")
  }
}
