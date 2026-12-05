import Foundation
import GRDB
import Testing

@testable import AthinaCore

/// A file manager whose listing of one folder is empty.
///
/// It stands in for a stale check made before a second live copy wrote into
/// the folder. Everything else is real.
private final class StaleListing: FileManager {
  let staleFolder: String

  init(staleFolder: String) {
    self.staleFolder = staleFolder
    super.init()
  }

  override func contentsOfDirectory(atPath path: String) throws -> [String] {
    path == staleFolder ? [] : try super.contentsOfDirectory(atPath: path)
  }
}

/// The move of the data folder Athina kept to the one Owlside keeps.
///
/// This is a person's real journal, settings and recorded calls, so every case
/// is checked on a fake Athina install: a fresh install, the move, a launch
/// after it, a folder Owlside made first, both folders holding data, and a
/// journal or a replay still in use. Every case runs in a throwaway folder,
/// never the real Application Support.
@Suite struct DataFolderMoveTests {
  private let manager = FileManager.default

  /// A throwaway Application Support stand-in, with where Athina kept its
  /// data and where Owlside keeps it.
  private func support() throws -> (root: URL, old: URL, new: URL) {
    let root = manager.temporaryDirectory.appendingPathComponent(
      "owlside-data-move-\(UUID().uuidString)",
      isDirectory: true
    )
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    return (
      root,
      root.appendingPathComponent(AppPaths.athinaDirectoryName, isDirectory: true),
      root.appendingPathComponent(AppPaths.directoryName, isDirectory: true)
    )
  }

  /// A real write-ahead-log journal holding `notes`, as the app writes one.
  private func writeJournal(at url: URL, notes: [String]) throws {
    try DatabaseQueue(path: url.path).writeWithoutTransaction { journal in
      try journal.execute(sql: "PRAGMA journal_mode = WAL")
      try journal.execute(
        sql: "CREATE TABLE IF NOT EXISTS note (id INTEGER PRIMARY KEY, body TEXT NOT NULL)"
      )
      for note in notes {
        try journal.execute(sql: "INSERT INTO note (body) VALUES (?)", arguments: [note])
      }
    }
  }

  private func notes(in url: URL) throws -> [String] {
    try #require(manager.fileExists(atPath: url.path))
    return try DatabaseQueue(path: url.path).read { db in
      try String.fetchAll(db, sql: "SELECT body FROM note ORDER BY id")
    }
  }

  /// What someone who used Athina has: a journal, settings with their consent
  /// in them, recorded calls, and a finished replay's folder.
  private func writeAthinaData(at old: URL) throws {
    try manager.createDirectory(
      at: old.appendingPathComponent("recordings"),
      withIntermediateDirectories: true
    )
    try writeJournal(
      at: old.appendingPathComponent("journal.sqlite"),
      notes: ["a morning's work", "an afternoon's"]
    )
    try Data(#"{"consent": {"answer": "allowed"}, "floorInterval": 9}"#.utf8)
      .write(to: old.appendingPathComponent("settings.json"))
    try Data("a recorded call".utf8).write(
      to: old.appendingPathComponent("recordings/20261129T105203.315Z-mentor-287bd145.json")
    )
    let finished = AppPaths.replayRoot(in: old).appendingPathComponent("launch-41-0a1b2c3d")
    try manager.createDirectory(at: finished, withIntermediateDirectories: true)
  }

  /// Every file under `folder` but the journal with its bytes, to say a
  /// folder holds exactly what another did.
  ///
  /// The journal is compared by its rows instead (`notes(in:)`): the check for
  /// a journal still open elsewhere opens it, and closing it folds its
  /// write-ahead log into it, as a clean quit does.
  private func everyByteButTheJournal(in folder: URL) throws -> [String: Data] {
    try everyByte(in: folder).filter { !$0.key.hasPrefix("journal.sqlite") }
  }

  /// Every file under `folder` with its bytes.
  private func everyByte(in folder: URL) throws -> [String: Data] {
    var found: [String: Data] = [:]
    guard let paths = manager.enumerator(atPath: folder.path) else { return found }
    for case let path as String in paths {
      var isDirectory: ObjCBool = false
      let url = folder.appendingPathComponent(path)
      guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue
      else { continue }
      found[path] = try Data(contentsOf: url)
    }
    return found
  }

  @Test func theFolderAndItsNamesAreOwlsidesWithAthinasBesideThem() {
    #expect(AppPaths.directoryName == "owlside")
    #expect(AppPaths.athinaDirectoryName == "athina")
    #expect(AppPaths.supportDirectory().lastPathComponent == "owlside")
    #expect(AppPaths.athinaSupportDirectory().lastPathComponent == "athina")
    #expect(
      AppPaths.supportDirectory().deletingLastPathComponent()
        == AppPaths.athinaSupportDirectory().deletingLastPathComponent()
    )
  }

  @Test func aFreshInstallHasNothingToMove() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    let outcome = DataFolderMove.run(from: files.old, to: files.new)
    #expect(outcome == .nothingToMove)
    #expect(outcome.note == nil)
    #expect(!outcome.stopsLaunch)
    #expect(!manager.fileExists(atPath: files.new.path))
  }

  /// The first launch renames the folder: every byte arrives, the journal
  /// still reads, and nothing is left under the old name.
  @Test func theFirstLaunchRenamesTheFolderWithEveryByteInIt() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    let before = try everyByteButTheJournal(in: files.old)
    #expect(before.keys.contains("settings.json"))

    let outcome = DataFolderMove.run(from: files.old, to: files.new)
    guard case .moved(let from, let to) = outcome else {
      Issue.record("expected the move, got \(outcome)")
      return
    }
    #expect(from == files.old.path)
    #expect(to == files.new.path)
    #expect(outcome.note == "Moved your data from \(from) to \(to).")
    #expect(!outcome.needsAttention)
    #expect(!outcome.stopsLaunch)
    #expect(!manager.fileExists(atPath: files.old.path))
    #expect(try everyByteButTheJournal(in: files.new) == before)
    #expect(
      try notes(in: files.new.appendingPathComponent("journal.sqlite")) == [
        "a morning's work", "an afternoon's",
      ]
    )
    #expect(manager.fileExists(atPath: AppPaths.replayRoot(in: files.new).path))
  }

  /// The moved journal opens as Owlside's own, with its rows.
  @Test func theMovedJournalOpensAsAJournal() async throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    var athina: Journal? = try Journal(url: Journal.defaultURL(in: files.old))
    try await athina?.record(
      JournalEvent(timestamp: Date(timeIntervalSince1970: 1_790_000_000), kind: .started)
    )
    athina = nil
    guard case .moved = DataFolderMove.run(from: files.old, to: files.new) else {
      Issue.record("Athina's own journal, closed, must move")
      return
    }
    let journal = try Journal(url: Journal.defaultURL(in: files.new))
    #expect(try await journal.stats().eventCount == 1)
  }

  @Test func aLaterLaunchHasNothingToMove() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    _ = DataFolderMove.run(from: files.old, to: files.new)
    let after = try everyByte(in: files.new)
    #expect(DataFolderMove.run(from: files.old, to: files.new) == .nothingToMove)
    #expect(try everyByte(in: files.new) == after)
  }

  /// A folder Owlside made before the move, holding only a finished replay,
  /// a lock file and Finder's file, is nobody's data and does not stand in the way.
  @Test func whatOwlsideMadeOnItsOwnFirstDoesNotStandInTheWay() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    let before = try everyByteButTheJournal(in: files.old)
    let replay = AppPaths.replayRoot(in: files.new).appendingPathComponent("launch-7-89abcdef")
    try manager.createDirectory(at: replay, withIntermediateDirectories: true)
    try Data().write(to: replay.appendingPathComponent(DataDirectoryLock.fileName))
    try Data().write(to: files.new.appendingPathComponent(".DS_Store"))

    guard case .moved = DataFolderMove.run(from: files.old, to: files.new) else {
      Issue.record("a folder holding only what the app made on its own must not stop the move")
      return
    }
    #expect(try everyByteButTheJournal(in: files.new) == before)
    #expect(try notes(in: files.new.appendingPathComponent("journal.sqlite")).count == 2)
    #expect(!manager.fileExists(atPath: files.old.path))
  }

  /// Only the person can say which of two sets of real data to keep, so
  /// neither is touched, and the launch goes on in Owlside's folder.
  @Test func bothFoldersHoldingDataIsRefusedAndSaidOutLoud() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    try manager.createDirectory(at: files.new, withIntermediateDirectories: true)
    try writeJournal(at: files.new.appendingPathComponent("journal.sqlite"), notes: ["owlside's"])
    let old = try everyByte(in: files.old)
    let new = try everyByte(in: files.new)

    let outcome = DataFolderMove.run(from: files.old, to: files.new)
    guard case .refused(let reason) = outcome else {
      Issue.record("both folders holding data must be refused, got \(outcome)")
      return
    }
    #expect(reason.contains(files.old.path))
    #expect(reason.contains(files.new.path))
    #expect(outcome.needsAttention)
    #expect(!outcome.stopsLaunch)
    #expect(try everyByte(in: files.old) == old)
    #expect(try everyByte(in: files.new) == new)
  }

  /// Athina still holding its journal stops the launch with nothing changed,
  /// and what Athina writes meanwhile is moved by the next launch.
  @Test func aJournalStillOpenElsewhereStopsTheLaunchAndTheNextOneMoves() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    var athina: DatabaseQueue? = try DatabaseQueue(
      path: files.old.appendingPathComponent("journal.sqlite").path
    )
    #expect(try athina?.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM note") } == 2)

    let outcome = DataFolderMove.run(from: files.old, to: files.new)
    guard case .inUse(let reason) = outcome else {
      Issue.record("a journal open elsewhere must stop the move, got \(outcome)")
      return
    }
    #expect(reason.contains("Quit Athina, then open Owlside again"))
    #expect(outcome.stopsLaunch)
    #expect(outcome.needsAttention)
    #expect(manager.fileExists(atPath: files.old.path))
    #expect(!manager.fileExists(atPath: files.new.path))

    try athina?.write { db in
      try db.execute(
        sql: "INSERT INTO note (body) VALUES (?)",
        arguments: ["written while Owlside waited"]
      )
    }
    athina = nil
    guard case .moved = DataFolderMove.run(from: files.old, to: files.new) else {
      Issue.record("the next launch, with the journal closed, must move it")
      return
    }
    #expect(
      try notes(in: files.new.appendingPathComponent("journal.sqlite")).last
        == "written while Owlside waited"
    )
  }

  /// A replay running in either folder would lose its files to the rename, so
  /// the launch stops with nothing changed and names it.
  @Test(arguments: [false, true])
  func aRunningReplayInEitherFolderStopsTheLaunch(inOwlsidesFolder: Bool) throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    let folder = AppPaths.replayRoot(in: inOwlsidesFolder ? files.new : files.old)
      .appendingPathComponent("launch-4242-0123abcd", isDirectory: true)
    let before = try everyByte(in: files.old)
    let replay = try DataDirectoryLock.acquire(in: folder, pid: 4242)

    let outcome = DataFolderMove.run(from: files.old, to: files.new)
    guard case .inUse(let reason) = outcome else {
      Issue.record("a running replay must stop the move, got \(outcome)")
      return
    }
    #expect(reason.contains("A replay (pid 4242) is using \(folder.path)"))
    #expect(outcome.stopsLaunch)
    #expect(manager.fileExists(atPath: files.old.appendingPathComponent("journal.sqlite").path))
    #expect(
      try everyByte(in: files.old).filter { $0.key.hasPrefix("replay/") == false }
        == before.filter { $0.key.hasPrefix("replay/") == false }
    )

    withExtendedLifetime(replay) {}
  }

  /// A rename that fails, here onto a folder that is a file, changes nothing
  /// and stops the launch, so it is tried again rather than run on nothing.
  @Test func aRenameThatFailsChangesNothingAndStopsTheLaunch() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    let before = try everyByteButTheJournal(in: files.old)
    let parent = files.root.appendingPathComponent("blocked", isDirectory: true)
    try Data().write(to: parent)
    let unreachable = parent.appendingPathComponent(AppPaths.directoryName, isDirectory: true)

    let outcome = DataFolderMove.run(from: files.old, to: unreachable)
    guard case .failed(let reason) = outcome else {
      Issue.record("a rename that cannot happen must fail, got \(outcome)")
      return
    }
    #expect(reason.hasPrefix("Owlside could not move your data from"))
    #expect(
      reason.hasSuffix("Nothing was changed, and Owlside tries again the next time it opens.")
    )
    #expect(outcome.stopsLaunch)
    #expect(try everyByteButTheJournal(in: files.old) == before)
    #expect(try notes(in: files.old.appendingPathComponent("journal.sqlite")).count == 2)
  }

  /// An old folder holding only what the app made there on its own, such as
  /// a replay left behind, is nothing to move.
  @Test func anOldFolderHoldingNoDataHasNothingToMove() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try manager.createDirectory(
      at: AppPaths.replayRoot(in: files.old).appendingPathComponent("launch-9-00000000"),
      withIntermediateDirectories: true
    )
    #expect(DataFolderMove.run(from: files.old, to: files.new) == .nothingToMove)
    #expect(manager.fileExists(atPath: files.old.path))
  }

  /// A folder under the home folder is written with `~`, as people read it in
  /// Settings; the throwaway folders above sit outside it, so only this case
  /// covers the abbreviation.
  @Test func aFolderUnderTheHomeFolderIsWrittenWithATilde() {
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let folder = home.appendingPathComponent("Library/Application Support/owlside")
    #expect(DataFolderMove.readable(folder) == "~/Library/Application Support/owlside")
  }

  /// A second live copy writes its journal into the folder after the first
  /// check found it empty.
  ///
  /// The move must refuse it, never delete it.
  @Test func aFolderThatFilledAfterTheCheckIsNeverDeleted() throws {
    let files = try support()
    defer { try? manager.removeItem(at: files.root) }
    try writeAthinaData(at: files.old)
    try manager.createDirectory(at: files.new, withIntermediateDirectories: true)
    try writeJournal(at: files.new.appendingPathComponent("journal.sqlite"), notes: ["kept"])

    let stale = StaleListing(staleFolder: files.new.path)
    let outcome = DataFolderMove.run(from: files.old, to: files.new, fileManager: stale)
    guard case .failed = outcome else {
      Issue.record("a folder that filled after the check must refuse the move, got \(outcome)")
      return
    }
    #expect(try notes(in: files.new.appendingPathComponent("journal.sqlite")) == ["kept"])
    #expect(manager.fileExists(atPath: files.old.appendingPathComponent("journal.sqlite").path))
  }
}
