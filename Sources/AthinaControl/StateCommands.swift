import AppKit
import AthinaControlProtocol
import AthinaCore
import AthinaE2E
import Foundation

// The control API's commands over the app's state rather than its windows:
// scripted sensing, the events the app has handled, its journal, its clock,
// the links in its own text, a hermetic run's file chooser, and the items of
// its pop-up buttons (docs/e2e.md "The control API").
extension ControlCommands {
  /// The names `wait-event` waits for (`ControlEventLog.Entry.name`).
  static let eventNames = [
    "observation", "focus", "mode", "event", "status", "suggestion", "feedback", "followUp", "call",
    "announcement",
  ]

  // MARK: - Scripted sensing

  /// Scripts what a hermetic run senses next.
  ///
  /// `app=` and `bundle=` in front, in `window=`, showing `text=`
  /// (`ScriptedObservation`), captured at once; or with `idle=true` or
  /// `idle=false` alone, input going idle or coming back. The answer's `after`
  /// is the newest event's sequence before this one was sensed, for a
  /// `wait-event` on what it brings. Refused as `unscripted` in a run that
  /// senses the real Mac.
  func observe(_ request: ControlRequest) async throws -> ControlReply {
    let after = ControlValue.number(Double(host.controlEvents.sequence))
    let refusal = ControlReply.refused(
      "unscripted",
      "this run senses the real Mac; observe scripts only a hermetic run's sensing"
    )
    if let idle = try request.bool("idle") {
      guard ["app", "bundle", "window", "text"].allSatisfy({ request.argument($0) == nil }) else {
        return .error("idle= goes alone, with no app=, bundle=, window= or text=")
      }
      return await host.controlSetIdle(idle) ? .ok(["after": after]) : refusal
    }
    guard let app = try request.string("app"), let bundle = try request.string("bundle") else {
      return .error(
        "observe needs app=<name> and bundle=<identifier>, with window=<title> and text=<what it shows>,"
          + " or idle=true or idle=false alone"
      )
    }
    let scripted = ScriptedObservation(
      appName: app,
      bundleID: bundle,
      windowTitle: try request.string("window"),
      text: try request.string("text") ?? ""
    )
    switch await host.controlObserve(scripted) {
    case .kept(let observation):
      return .ok([
        "after": after, "kept": .bool(true), "observation": .number(Double(observation.id)),
        "reason": .string(observation.reason.rawValue),
      ])
    case .notKept(let why):
      return .ok(["after": after, "kept": .bool(false), "why": .string(why)])
    case .notScripted:
      return refusal
    }
  }

  // MARK: - Events

  /// Waits for the first event named `name=` after the sequence `after=` (0,
  /// every event since launch, unless given), whose fields hold every other
  /// argument given: `wait-event name=event kind=understanding`.
  func waitEvent(_ request: ControlRequest) async throws -> ControlReply {
    guard let name = try request.string("name"), Self.eventNames.contains(name) else {
      return .error("wait-event needs name=, one of \(Self.eventNames.joined(separator: ", "))")
    }
    let after = Int(try request.number("after") ?? 0)
    var matching: [String: String] = [:]
    for (key, value) in request.arguments where !["name", "after", "timeout"].contains(key) {
      matching[key] = value.text
    }
    var found: ControlEventLog.Entry?
    let host = host
    let reached = try await poll(request) {
      found = host.controlEvents.first(named: name, after: after, matching: matching)
      return found != nil
    }
    guard reached, let found else {
      let wanted = ([name] + matching.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
        .joined(separator: " ")
      return .error(
        "no event \(wanted) after \(after) came in time",
        ["latest": .number(Double(host.controlEvents.sequence))]
      )
    }
    return .ok([
      "sequence": .number(Double(found.sequence)), "name": .string(found.name),
      "event": .object(found.fields.mapValues { .string($0) }),
    ])
  }

  // MARK: - The journal

  /// One of the harness's named journal queries (`JournalQueries`),
  /// `query=<name>`, answered from the app's own journal: its `columns`, and
  /// its `rows` as objects keyed by column.
  func journal(_ request: ControlRequest) async throws -> ControlReply {
    let names = JournalQueries.all.map(\.name).joined(separator: ", ")
    guard let name = try request.string("query"), let query = JournalQueries.named(name) else {
      return .error("journal needs query=, one of \(names)")
    }
    let rows = try await host.controlJournalRows(query.sql)
    return .ok([
      "columns": .array(query.columns.map { .string($0) }),
      "rows": .array(
        rows.map { row in
          .object(
            Dictionary(
              uniqueKeysWithValues: zip(query.columns, row.map { ControlValue.string($0) })
            )
          )
        }
      ),
    ])
  }

  // MARK: - The clock

  /// Moves the replay's clock `seconds=` ahead, or `interval=` as the debug
  /// panel's Advance field takes it (`15m`, `2h`, `1d12h`), as that field
  /// does, and answers with its time (`now`, ISO 8601) and how far it has
  /// been moved ahead in all.
  func advance(_ request: ControlRequest) throws -> ControlReply {
    let seconds: TimeInterval
    switch (try request.number("seconds"), try request.string("interval")) {
    case (let given?, nil):
      seconds = given
    case (nil, let interval?):
      guard let parsed = ClockInterval.seconds(from: interval) else {
        return .error("\"\(interval)\" is not an interval such as 15m, 2h, or 1d")
      }
      seconds = parsed
    case (.some, .some):
      return .error("advance takes seconds= or interval=, not both")
    case (nil, nil):
      return .error("advance needs seconds=<how far> or interval=<such as 15m, 2h, or 1d>")
    }
    if let refusal = host.controlAdvanceClock(by: seconds) { return .error(refusal) }
    let clock = host.controlClock
    return .ok([
      "now": .string(ISO8601DateFormatter().string(from: clock.now)),
      "movedAhead": .number(clock.movedAhead),
    ])
  }

  // MARK: - Links

  /// Follows a link in the app's own text through the handler a click on it runs.
  ///
  /// The link is found as `click` finds a control, and its URL is the one
  /// SwiftUI carries as its identifier. It proves where the link goes and that
  /// the app handles it, not that a click reaches it: a click the app
  /// simulates does not follow a link inside a Text. Refused as `missing` when
  /// the control is not a link, and `unhandled` when the app has no handler
  /// for its URL.
  func openLink(_ request: ControlRequest) async throws -> ControlReply {
    let node: AppAccessibility.Node
    switch try control(request) {
    case .found(let found): node = found
    case .answer(let answer): return answer
    }
    guard node.role == "AXLink" else {
      return .refused(
        "missing",
        "that control is a \(node.role), not a link",
        ["target": node.summary]
      )
    }
    guard let url = URL(string: node.identifier), url.scheme != nil else {
      return .error("the link carries no URL as its identifier", ["target": node.summary])
    }
    guard host.controlOpenLink(url) else {
      return .refused("unhandled", "the app has no handler for \(url.absoluteString)")
    }
    return .ok(["url": .string(url.absoluteString), "dispatched": .bool(await EventFlush.flush())])
  }

  // MARK: - The file chooser

  /// Picks the file at `path=`, a whole path, in the file chooser a hermetic
  /// run has up in place of the system's, as a person's pick in the system's
  /// does.
  ///
  /// A hermetic run never shows the system's file chooser, which would show
  /// the Mac's own folders (docs/e2e.md "Hermetic runs"), so this is how a
  /// scenario picks in it. It waits for one to come up as the waits do, and
  /// is refused as `missing` when none does.
  func chooseFile(_ request: ControlRequest) async throws -> ControlReply {
    guard let path = try request.string("path"), path.hasPrefix("/") else {
      return .error("choose-file needs path=<the whole path of the file>")
    }
    guard try await poll(request, until: { host.controlFileChooserIsUp }),
      host.controlChooseFile(URL(filePath: path))
    else {
      return .refused("missing", "no file chooser came up")
    }
    return .ok(["chosen": .string(path)])
  }

  // MARK: - Pop-up buttons

  /// Chooses the item titled `item=` in a pop-up button, as VoiceOver does:
  /// the button is pressed, which opens its menu, and the menu's item is
  /// pressed.
  ///
  /// The button is found as `click` finds a control. A SwiftUI pop-up button
  /// offers its items to no assistive app until its menu is open, and the
  /// menu runs its own tracking loop until an item is chosen. So the press
  /// that opens it is made from a run-loop block rather than from this
  /// command, leaving the main queue free inside that loop, and this command
  /// goes on there to wait for the button's own menu to open, find the item in
  /// it and press it, which closes the menu. Refused as `missing` when the
  /// control is not a pop-up button, its menu never opens, or its menu has no
  /// such item (the menu is then closed again), and `disabled` when it is
  /// dimmed.
  func choose(_ request: ControlRequest) async throws -> ControlReply {
    let node: AppAccessibility.Node
    switch try control(request) {
    case .found(let found): node = found
    case .answer(let answer): return answer
    }
    guard node.role == "AXPopUpButton" else {
      return .refused(
        "missing",
        "that control is a \(node.role), not a pop-up button",
        ["target": node.summary]
      )
    }
    guard let title = try request.string("item") else {
      return .error("choose needs item=<the title of the item to choose>")
    }
    guard node.enabled else {
      return .refused("disabled", "the control is dimmed", ["target": node.summary])
    }
    let button = UncheckedElement(node.element)
    RunLoop.main.perform(inModes: [.common]) {
      _ = AXUIElementPerformAction(button.element, kAXPressAction as CFString)
    }
    let tree = LiveMenuTree()
    let refusal: String
    switch try await Self.waitForItem(titled: title, inMenuOf: button.element, in: tree) {
    case .found(let item):
      AXUIElementPerformAction(item, kAXPressAction as CFString)
      return .ok([
        "target": node.summary,
        "chosen": .string(title),
        "dispatched": .bool(await EventFlush.flush()),
      ])
    case .lacking(let shown):
      refusal = "the menu has no item titled \(title); it has \(shown.joined(separator: ", "))"
    case .neverOpened:
      refusal = "the pop-up button's menu never opened"
    }
    // Close the menu again, so nothing is left open over the window.
    for menu in tree.menus(of: button.element) {
      AXUIElementPerformAction(menu, kAXCancelAction as CFString)
    }
    return .refused("missing", refusal, ["target": node.summary])
  }

  /// What a pressed pop-up button's own menu offered `waitForItem(titled:inMenuOf:in:)`.
  enum PopUpMenuLook<Element> {
    /// The menu opened with the item titled, to press.
    case found(Element)
    /// The menu opened without it, offering these titles.
    case lacking([String])
    /// The menu had no items at any look.
    case neverOpened
  }

  /// Waits for the menu of `button` to open and finds the item titled `title`.
  ///
  /// It looks every `interval`, up to `looks` times. Only the button's own
  /// menu counts: the app's main menu bar has items under the app all along,
  /// so an item anywhere under it says nothing about whether this menu has
  /// opened yet. The wait ends at the first look that finds the menu with
  /// items, which then either has the item or never will.
  static func waitForItem<Tree: MenuTree>(
    titled title: String,
    inMenuOf button: Tree.Element,
    in tree: Tree,
    looks: Int = 50,
    interval: Duration = .milliseconds(100)
  ) async throws -> PopUpMenuLook<Tree.Element> {
    for _ in 0..<looks {
      try await Task.sleep(until: .now + interval, clock: .continuous)
      let items = tree.menus(of: button).flatMap { tree.items(of: $0) }
      guard !items.isEmpty else { continue }
      if let item = items.first(where: { tree.title(of: $0) == title }) {
        return .found(item)
      }
      return .lacking(items.compactMap { tree.title(of: $0) }.filter { !$0.isEmpty })
    }
    return .neverOpened
  }
}

/// The parts of the accessibility tree `choose` reads: a pop-up button's own
/// menus and their items, so a test can stand in a tree of its own.
protocol MenuTree {
  associatedtype Element
  /// The children of `element`.
  func children(of element: Element) -> [Element]
  /// The accessibility role of `element`, such as `AXMenu`.
  func role(of element: Element) -> String?
  /// The title of `element`.
  func title(of element: Element) -> String?
}

extension MenuTree {
  /// The menus open under a pop-up button, its children with the menu role.
  func menus(of button: Element) -> [Element] {
    children(of: button).filter { role(of: $0) == kAXMenuRole as String }
  }

  /// The items of a menu, its children with the menu item role.
  func items(of menu: Element) -> [Element] {
    children(of: menu).filter { role(of: $0) == kAXMenuItemRole as String }
  }
}

/// The app's own accessibility tree, read through the AX API.
private struct LiveMenuTree: MenuTree {
  func children(of element: AXUIElement) -> [AXUIElement] {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
    return (value as? [AXUIElement]) ?? []
  }

  func role(of element: AXUIElement) -> String? { string(element, kAXRoleAttribute) }

  func title(of element: AXUIElement) -> String? { string(element, kAXTitleAttribute) }

  private func string(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return value as? String
  }
}

/// An accessibility element carried into a run-loop block on the main thread
/// it was read on.
private struct UncheckedElement: @unchecked Sendable {
  let element: AXUIElement
  init(_ element: AXUIElement) { self.element = element }
}
