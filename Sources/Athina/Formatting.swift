import AthinaCore
import CoreGraphics
import Foundation
import KeyboardShortcuts
import SwiftUI

enum Formatting {
  static func bytes(_ count: UInt64) -> String {
    bytes(Int64(count))
  }

  static func bytes(_ count: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .memory
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    return formatter.string(fromByteCount: count)
  }

  static func clockTime(_ date: Date) -> String {
    ClockFormat.time(date)
  }

  /// "2:31 PM", or "14:31", in the person's own clock and locale.
  static func hourAndMinute(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
  }

  static func age(_ date: Date, now: Date) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "\(Int(max(0, seconds)))s ago" }
    if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
    return "\(Int(seconds / 3600))h \(Int(seconds.truncatingRemainder(dividingBy: 3600) / 60))m ago"
  }

  /// "in 45s", "in 8m 31s": a wait of minutes reads in minutes, not as a count of seconds.
  static func countdown(to date: Date, now: Date) -> String {
    let seconds = date.timeIntervalSince(now)
    return seconds <= 0 ? "now" : "in \(ClockInterval.description(of: seconds.rounded(.up)))"
  }

  static func duration(_ interval: TimeInterval) -> String {
    if interval < 60 { return "\(Int(interval))s" }
    if interval < 3600 { return "\(Int(interval / 60))m" }
    if interval < 86400 { return "\(Int(interval / 3600))h" }
    return "\(Int(interval / 86400))d"
  }

  /// A duration in words, in its largest whole unit: "6 hours", "7 days".
  static func spelledDuration(_ interval: TimeInterval) -> String {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .full
    formatter.allowedUnits = [.minute, .hour, .day]
    formatter.maximumUnitCount = 1
    return formatter.string(from: interval) ?? duration(interval)
  }

  /// The text with its spaces made non-breaking, so a wrapping label never
  /// splits a number from its unit or a short phrase in two.
  static func unbroken(_ text: String) -> String {
    text.replacingOccurrences(of: " ", with: "\u{00A0}")
  }

  /// A path with the home directory shown as a tilde.
  static func path(_ url: URL) -> String {
    (url.path as NSString).abbreviatingWithTildeInPath
  }

  static func rect(_ rect: CGRect) -> String {
    String(format: "%.0f, %.0f  %.0f × %.0f", rect.origin.x, rect.origin.y, rect.width, rect.height)
  }

  /// "Sep 15, 2026 at 2:31 PM", in the person's own clock and locale, as
  /// Settings > Privacy writes when consent was given.
  static func dayAndTime(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .shortened)
  }

  /// Dollars with a tenth of a cent under a dollar, so calls that differ by less than a
  /// cent still read apart: $0.0042, $0.130, $1.00, $1,000.00, written as the
  /// person's locale writes US dollars.
  static func dollars(_ amount: Double) -> String {
    let places =
      if amount == 0 { 2 } else if amount < 0.01 { 4 } else if amount < 1 { 3 } else { 2 }
    return amount.formatted(.currency(code: "USD").precision(.fractionLength(places)))
  }

  /// Model prose cut to fit a menu item, on a word boundary when there is one.
  static func clipped(_ text: String, to limit: Int) -> String {
    guard text.count > limit else { return text }
    let cut = text.prefix(limit)
    let head = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
    return head.trimmingCharacters(in: .whitespaces) + "…"
  }

  static func multiplier(_ value: Double) -> String {
    value < 10 ? String(format: "%.1fx", value) : String(format: "%.0fx", value)
  }

  static func tokens(_ count: Int) -> String {
    count.formatted(.number.grouping(.automatic))
  }

  /// An amount of text a person can picture: "About 4,000 words" for 6,000 tokens.
  static func words(forTokens count: Int) -> String {
    let words = TokenEstimate.approximateWords(inTokens: count)
    return "About \(words.formatted(.number.grouping(.automatic))) \(words == 1 ? "word" : "words")"
  }

  static func seconds(_ interval: TimeInterval) -> String {
    interval < 10 ? String(format: "%.2fs", interval) : String(format: "%.1fs", interval)
  }

  /// A SwiftUI shortcut mirroring the global one, so the menu shows it; nil
  /// for a key a menu cannot show, such as one on the keypad.
  @MainActor
  static func keyboardShortcut(for hotKey: HotKey) -> KeyboardShortcut? {
    hotKey.shortcut.toSwiftUI
  }
}

extension View {
  /// Applies a shortcut when one is available.
  @ViewBuilder
  func optionalKeyboardShortcut(_ shortcut: KeyboardShortcut?) -> some View {
    if let shortcut {
      self.keyboardShortcut(shortcut)
    } else {
      self
    }
  }
}
