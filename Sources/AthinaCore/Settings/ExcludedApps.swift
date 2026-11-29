import Foundation

/// Apps under which Athina never captures, reads text, or journals, and whose
/// windows it leaves out of every screenshot.
public enum ExcludedApps {
  /// Keychain Access, Passwords, each common password manager under the bundle identifier of
  /// every Mac app it ships, from its maker and from the App Store, and Automic Vault.
  public static let defaults: [String] = [
    "com.apple.keychainaccess",
    "com.apple.Passwords",
    "com.1password.1password",
    "com.1password.1password-launcher",
    "com.1password.safari",
    "com.agilebits.onepassword7",
    "com.agilebits.onepassword-osx",
    "com.agilebits.onepassword4",
    "com.bitwarden.desktop",
    "com.lastpass.lastpassmacdesktop",
    "com.lastpass.LastPass",
    "com.lastpass.lastpassforsafari",
    "com.dashlane.dashlanephonefinal",
    "com.dashlane.Dashlane",
    "org.keepassxc.keepassxc",
    "com.markmcguill.strongbox",
    "com.markmcguill.strongbox.pro",
    "com.markmcguill.strongbox.mac",
    "com.markmcguill.strongbox.graphene",
    "in.sinew.Enpass-Desktop",
    "com.nordsec.nordpass",
    "com.nordpass.safari.app.password.manager",
    "me.proton.pass.electron",
    "me.proton.pass.catalyst",
    "com.SiberSystems.RoboForm",
    "com.sibersystems.RoboFormMac",
    "com.automicvault",
  ]

  /// `ids` with each default it lacks put back after it.
  ///
  /// The missing defaults come in the defaults' order. Every app already in
  /// `ids`, a default or one the person added, keeps its place; a default
  /// counts as there whatever its letter case.
  public static func restoringDefaults(to ids: [String]) -> [String] {
    let present = Set(ids.lazy.map { $0.lowercased() })
    return ids + defaults.filter { !present.contains($0.lowercased()) }
  }

  /// The ids each version of `defaults` after the first added, oldest first, each in the order
  /// `defaults` lists them: version n is the list once the first n of these were added.
  static let additions: [[String]] = [
    [
      "com.1password.safari",
      "com.agilebits.onepassword4",
      "com.lastpass.lastpassmacdesktop",
      "com.lastpass.lastpassforsafari",
      "com.dashlane.dashlanephonefinal",
      "com.markmcguill.strongbox.pro",
      "com.markmcguill.strongbox.mac",
      "com.markmcguill.strongbox.graphene",
      "com.nordsec.nordpass",
      "com.nordpass.safari.app.password.manager",
      "me.proton.pass.electron",
      "me.proton.pass.catalyst",
      "com.SiberSystems.RoboForm",
      "com.sibersystems.RoboFormMac",
      "com.automicvault",
    ]
  ]

  /// The version of `defaults`, which a saved list records so that it gains only the apps added
  /// after it (`SensingSettings.migrated(_:)`).
  static var defaultsVersion: Int { additions.count }

  /// The ids added to `defaults` after `version` that `ids` lacks, matched as `normalized`
  /// matches them, in the order they were added.
  static func defaultsAdded(since version: Int, missingFrom ids: [String]) -> [String] {
    let present = Set(normalized(ids).map { $0.lowercased() })
    return additions.dropFirst(max(version, 0)).joined().filter {
      !present.contains($0.lowercased())
    }
  }

  /// Trims, drops empties and duplicates, and keeps the user's order.
  public static func normalized(_ ids: [String]) -> [String] {
    var seen = Set<String>()
    var out: [String] = []
    for raw in ids {
      let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !id.isEmpty else { continue }
      let key = id.lowercased()
      if seen.insert(key).inserted {
        out.append(id)
      }
    }
    return out
  }

  /// Case-insensitive match against a lowercase set.
  public static func matches(bundleID: String?, excluded: Set<String>) -> Bool {
    guard let bundleID, !bundleID.isEmpty else { return false }
    return excluded.contains(bundleID.lowercased())
  }
}
