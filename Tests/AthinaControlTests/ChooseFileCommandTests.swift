import AthinaControlProtocol
import Foundation
import Testing

@testable import AthinaControl

/// The control API's `choose-file` picks a file in the file chooser a hermetic
/// run has up in place of the system's, as a person's pick in it does.
@MainActor
@Suite struct ChooseFileCommandTests {
  @Test func theFileIsPickedInTheChooserThatIsUp() async {
    let host = ControlTestHost()
    host.fileChooserIsUp = true
    let reply = await host.handle("choose-file", ["path": .string("/Applications/Notes.app")])
    #expect(reply.ok)
    #expect(reply["chosen"] == .string("/Applications/Notes.app"))
    #expect(host.chosenFiles == [URL(filePath: "/Applications/Notes.app")])
    #expect(!host.fileChooserIsUp)
  }

  @Test func itWaitsForAChooserToComeUp() async {
    let host = ControlTestHost()
    host.fileChooserComesUpAfter = 2
    let reply = await host.handle(
      "choose-file",
      ["path": .string("/Applications/Notes.app"), "timeout": .number(60)]
    )
    #expect(reply.ok)
    #expect(host.fileChooserLooks == 3)
    #expect(host.chosenFiles == [URL(filePath: "/Applications/Notes.app")])
  }

  @Test func noChooserComingUpIsRefusedAsMissing() async {
    let host = ControlTestHost()
    let reply = await host.handle(
      "choose-file",
      ["path": .string("/Applications/Notes.app"), "timeout": .number(0.1)]
    )
    #expect(reply.refused == "missing")
    #expect(reply["error"] == .string("no file chooser came up"))
    #expect(host.chosenFiles.isEmpty)
  }

  @Test func theFileIsNamedByItsWholePath() async {
    let host = ControlTestHost()
    host.fileChooserIsUp = true
    for arguments: [String: ControlValue] in [[:], ["path": .string("Notes.app")]] {
      let reply = await host.handle("choose-file", arguments)
      #expect(!reply.ok)
      #expect(reply["error"] == .string("choose-file needs path=<the whole path of the file>"))
    }
    #expect(host.chosenFiles.isEmpty)
    #expect(ControlCommands.commands.contains("choose-file"))
  }
}
