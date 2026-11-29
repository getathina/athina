import Foundation
import Testing

@testable import Athina

/// The toast's prominent button: its label, `AthinaColor.onAccent`, on the
/// accent's fill, held to the 4.5:1 the HIG asks of text up to 17 points in
/// each of the accent's four variants, read from the asset catalog the app is
/// built with.
@Suite struct AccentLabelTests {
  /// One of the four appearances an asset-catalog colour can vary by.
  enum Variant: CaseIterable {
    case light, dark, lightHighContrast, darkHighContrast
  }

  /// The repository, found from this file rather than from the working
  /// directory, so the suite passes wherever `swift test` is run from.
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AthinaTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // the repository

  @Test func theAccentHasTheFourVariantsTheLabelIsHeldTo() throws {
    let accent = try Self.accent()
    #expect(accent.count == Variant.allCases.count)
    #expect(Set(accent.keys) == Set(Variant.allCases))
  }

  @Test(arguments: Variant.allCases)
  func theLabelClearsFourAndAHalfToOneOnTheAccent(_ variant: Variant) throws {
    let fill = try #require(try Self.accent()[variant])
    let label = Self.label(variant)
    #expect(label.alpha == 1)
    let ratio = Self.contrast(label.rgb, fill)
    #expect(ratio >= 4.5, "\(variant): \(ratio):1")
  }

  private static func label(_ variant: Variant) -> AthinaColor.Value {
    let label = AthinaColor.onAccentLabel
    switch variant {
    case .light: return label.light
    case .dark: return label.dark
    case .lightHighContrast: return label.lightHighContrast
    case .darkHighContrast: return label.darkHighContrast
    }
  }

  /// The accent's sRGB value in each variant, from
  /// `Resources/Assets.xcassets/AccentColor.colorset`.
  private static func accent() throws -> [Variant: UInt32] {
    let url = root.appendingPathComponent(
      "Resources/Assets.xcassets/AccentColor.colorset/Contents.json"
    )
    let set = try JSONDecoder().decode(ColorSet.self, from: Data(contentsOf: url))
    var accent: [Variant: UInt32] = [:]
    for entry in set.colors {
      let traits = Set((entry.appearances ?? []).map { "\($0.appearance)=\($0.value)" })
      let variant: Variant
      switch traits {
      case []: variant = .light
      case ["luminosity=dark"]: variant = .dark
      case ["contrast=high"]: variant = .lightHighContrast
      case ["luminosity=dark", "contrast=high"]: variant = .darkHighContrast
      default: throw CocoaError(.coderInvalidValue)
      }
      let channels = entry.color.components
      accent[variant] =
        try (channel(channels.red) << 16) | (channel(channels.green) << 8) | channel(channels.blue)
    }
    return accent
  }

  private static func channel(_ hex: String) throws -> UInt32 {
    guard hex.hasPrefix("0x"), let value = UInt32(hex.dropFirst(2), radix: 16), value <= 0xFF
    else { throw CocoaError(.coderInvalidValue) }
    return value
  }

  /// WCAG 2's contrast ratio between two opaque sRGB colours.
  private static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
    let (a, b) = (luminance(first), luminance(second))
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  /// WCAG 2's relative luminance of an sRGB colour.
  private static func luminance(_ rgb: UInt32) -> Double {
    func linear(_ shift: UInt32) -> Double {
      let value = Double((rgb >> shift) & 0xFF) / 255
      return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
  }

  /// The parts of an asset catalog's colour set this suite reads.
  private struct ColorSet: Decodable {
    struct Entry: Decodable {
      struct Trait: Decodable {
        let appearance: String
        let value: String
      }
      struct Color: Decodable {
        struct Components: Decodable {
          let red: String
          let green: String
          let blue: String
        }
        let components: Components
      }
      let appearances: [Trait]?
      let color: Color
    }
    let colors: [Entry]
  }
}
