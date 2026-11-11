import AppKit
import AthinaCore

/// Each model provider's mark, as the Models pane's provider picker shows it
/// beside the provider's name.
///
/// The marks are single-colour SVGs, drawn as template images so they take
/// the menu's and the button's own text colour in both appearances and when
/// highlighted. They are the monochrome marks of LobeHub's icon set
/// (`@lobehub/icons-static-svg` 1.95.1, MIT), copied here unchanged apart
/// from the size attributes; each mark is its owner's trademark and names that
/// owner's service.
enum ProviderMark {
  /// The mark for `provider`, 16 points square.
  static func image(for provider: ModelProvider) -> NSImage {
    let image = NSImage(data: Data(svg(for: provider).utf8)) ?? NSImage()
    image.size = NSSize(width: 16, height: 16)
    image.isTemplate = true
    image.accessibilityDescription = provider.name
    return image
  }

  private static func svg(for provider: ModelProvider) -> String {
    let path =
      switch provider {
      case .anthropic:
        [
          "M13.827 3.52h3.603L24 20h-3.603l-6.57-16.48zm-7.258 0h3.767L16.906 20h-3.674l-1.343-",
          "3.461H5.017l-1.344 3.46H0L6.57 3.522zm4.132 9.959L8.453 7.687 6.205 13.48H10.7z",
        ].joined()
      case .openAI:
        [
          "M9.205 8.658v-2.26c0-.19.072-.333.238-.428l4.543-2.616c.619-.357 1.356-.523 2.117-.5",
          "23 2.854 0 4.662 2.212 4.662 4.566 0 .167 0 .357-.024.547l-4.71-2.759a.797.797 0 00-",
          ".856 0l-5.97 3.473zm10.609 8.8V12.06c0-.333-.143-.57-.429-.737l-5.97-3.473 1.95-1.11",
          "8a.433.433 0 01.476 0l4.543 2.617c1.309.76 2.189 2.378 2.189 3.948 0 1.808-1.07 3.47",
          "3-2.76 4.163zM7.802 12.703l-1.95-1.142c-.167-.095-.239-.238-.239-.428V5.899c0-2.545 ",
          "1.95-4.472 4.591-4.472 1 0 1.927.333 2.712.928L8.23 5.067c-.285.166-.428.404-.428.73",
          "7v6.898zM12 15.128l-2.795-1.57v-3.33L12 8.658l2.795 1.57v3.33L12 15.128zm1.796 7.23c",
          "-1 0-1.927-.332-2.712-.927l4.686-2.712c.285-.166.428-.404.428-.737v-6.898l1.974 1.14",
          "2c.167.095.238.238.238.428v5.233c0 2.545-1.974 4.472-4.614 4.472zm-5.637-5.303l-4.54",
          "4-2.617c-1.308-.761-2.188-2.378-2.188-3.948A4.482 4.482 0 014.21 6.327v5.423c0 .333.",
          "143.571.428.738l5.947 3.449-1.95 1.118a.432.432 0 01-.476 0zm-.262 3.9c-2.688 0-4.66",
          "2-2.021-4.662-4.519 0-.19.024-.38.047-.57l4.686 2.71c.286.167.571.167.856 0l5.97-3.4",
          "48v2.26c0 .19-.07.333-.237.428l-4.543 2.616c-.619.357-1.356.523-2.117.523zm5.899 2.8",
          "3a5.947 5.947 0 005.827-4.756C22.287 18.339 24 15.84 24 13.296c0-1.665-.713-3.282-1.",
          "998-4.448.119-.5.19-.999.19-1.498 0-3.401-2.759-5.947-5.946-5.947-.642 0-1.26.095-1.",
          "88.31A5.962 5.962 0 0010.205 0a5.947 5.947 0 00-5.827 4.757C1.713 5.447 0 7.945 0 10",
          ".49c0 1.666.713 3.283 1.998 4.448-.119.5-.19 1-.19 1.499 0 3.401 2.759 5.946 5.946 5",
          ".946.642 0 1.26-.095 1.88-.309a5.96 5.96 0 004.162 1.713z",
        ].joined()
      case .openCode:
        "M16 6H8v12h8V6zm4 16H4V2h16v20z"
      // Never offered in the picker (`ModelProvider.chatProviders`), so it
      // has no mark.
      case .typeSafe:
        ""
      }
    return
      """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" \
      fill="black" fill-rule="evenodd"><path d="\(path)"/></svg>
      """
  }
}
