import Testing

@testable import AthinaControl

/// The control API's `choose` waits for the pressed pop-up button's own menu
/// to open and finds the item in it, never in the app's main menu bar.
@MainActor
@Suite struct ChooseCommandTests {
  /// An app with a main menu bar whose items are there from the start, and a
  /// pop-up button whose menu opens only after `opensAfter` looks at it.
  final class FakeTree: MenuTree {
    struct Node {
      let role: String
      var title: String?
      var children: [Int] = []
    }

    static let app = 0
    static let button = 10
    var nodes: [Int: Node]
    var buttonLooks = 0
    let opensAfter: Int

    init(popUpItems: [String], opensAfter: Int) {
      self.opensAfter = opensAfter
      nodes = [
        Self.app: Node(role: "AXApplication", children: [1, 5]),
        1: Node(role: "AXMenuBar", children: [2]),
        2: Node(role: "AXMenuBarItem", title: "Athina", children: [3]),
        3: Node(role: "AXMenu", children: [4]),
        4: Node(role: "AXMenuItem", title: "About Athina"),
        5: Node(role: "AXWindow", title: "Models", children: [Self.button]),
        Self.button: Node(role: "AXPopUpButton", title: "Provider"),
        11: Node(role: "AXMenu", children: Array(12..<(12 + popUpItems.count))),
      ]
      for (offset, title) in popUpItems.enumerated() {
        nodes[12 + offset] = Node(role: "AXMenuItem", title: title)
      }
    }

    func children(of element: Int) -> [Int] {
      guard element == Self.button else { return nodes[element]?.children ?? [] }
      buttonLooks += 1
      return buttonLooks > opensAfter ? [11] : []
    }

    func role(of element: Int) -> String? { nodes[element]?.role }

    func title(of element: Int) -> String? { nodes[element]?.title }
  }

  @Test func theMenuBarsItemsDoNotEndTheWaitForThePopUpsMenu() async throws {
    let tree = FakeTree(popUpItems: ["Anthropic", "OpenAI", "OpenCode Zen"], opensAfter: 3)
    let look = try await ControlCommands.waitForItem(
      titled: "OpenAI",
      inMenuOf: FakeTree.button,
      in: tree,
      interval: .milliseconds(1)
    )
    guard case .found(let item) = look else {
      Issue.record("expected the pop-up's OpenAI item, got \(look)")
      return
    }
    #expect(tree.title(of: item) == "OpenAI")
    #expect(tree.buttonLooks == 4)
  }

  @Test func anOpenMenuWithoutTheItemSaysWhatItHas() async throws {
    let tree = FakeTree(popUpItems: ["Anthropic", "OpenAI"], opensAfter: 1)
    let look = try await ControlCommands.waitForItem(
      titled: "Gemini",
      inMenuOf: FakeTree.button,
      in: tree,
      interval: .milliseconds(1)
    )
    guard case .lacking(let shown) = look else {
      Issue.record("expected the menu to lack Gemini, got \(look)")
      return
    }
    #expect(shown == ["Anthropic", "OpenAI"])
  }

  @Test func aMenuThatNeverOpensIsSaidToHaveNeverOpened() async throws {
    let tree = FakeTree(popUpItems: ["Anthropic"], opensAfter: .max)
    let look = try await ControlCommands.waitForItem(
      titled: "Anthropic",
      inMenuOf: FakeTree.button,
      in: tree,
      looks: 5,
      interval: .milliseconds(1)
    )
    guard case .neverOpened = look else {
      Issue.record("expected the menu never to open, got \(look)")
      return
    }
    #expect(tree.buttonLooks == 5)
  }
}
