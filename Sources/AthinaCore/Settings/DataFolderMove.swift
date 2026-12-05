import Foundation
internal import GRDB

/// Moves the data folder the app kept while it was called Athina to the one
/// Owlside keeps.
///
/// Someone who used Athina has their journal, settings and recorded calls in
/// `~/Library/Application Support/athina`. Owlside keeps them in
/// `~/Library/Application Support/owlside`. That data is the person's own, so
/// it is neither copied piecemeal, merged nor overwritten. The folder is
/// renamed in one step, which happens whole or not at all, so nothing is ever
/// half moved. No second copy is left behind for retention and Delete
/// Everything to miss.
///
/// - Nothing under the old name, or only what the app makes there on its own
///   (`disposable`): nothing to move. That is a fresh install, and every
///   launch after the move.
/// - The old folder, and no new one, or a new one holding only what the app
///   makes on its own: the move.
/// - Both holding data: refused, and said in Settings and the debug panel,
///   since only the person can say which to keep. The launch carries on in
///   the new folder and leaves the old one as it is.
///
/// Just before the rename, the old journal is opened holding SQLite's
/// exclusive lock, which cannot be had while Athina, or another copy of the
/// app, has it open (`inUse`). A replay still running in either folder is the
/// same. Either stops the launch with nothing changed, as a rename that fails
/// does (`failed`), and the next launch tries again.
///
/// A replay, and a snapshot render, never run this: their files are their
/// own, and nothing they do may reach the live ones.
public enum DataFolderMove {
  /// What the app makes in a data folder on its own, which is nobody's data:
  /// the replays' per-launch folders, a replay's lock file, and Finder's
  /// `.DS_Store`.
  public static let disposable: Set<String> = ["replay", DataDirectoryLock.fileName, ".DS_Store"]

  /// What a launch found, and did.
  public enum Outcome: Equatable, Sendable {
    /// Nothing of the person's is under the old name.
    case nothingToMove
    /// The old folder is now the new one; the two paths, as people read them.
    case moved(from: String, to: String)
    /// Both folders hold data, so the person has to say which to keep.
    case refused(String)
    /// Something still has the old folder in use; nothing was changed.
    case inUse(String)
    /// The rename was tried and failed; nothing was changed.
    case failed(String)

    /// A sentence for the log, for Settings and the debug panel, and for the
    /// alert a stopped launch shows, or nil when there is nothing to say.
    public var note: String? {
      switch self {
      case .nothingToMove: nil
      case .moved(let from, let to): "Moved your data from \(from) to \(to)."
      case .refused(let reason), .inUse(let reason), .failed(let reason): reason
      }
    }

    /// Whether the person has to do something about it.
    public var needsAttention: Bool {
      switch self {
      case .refused, .inUse, .failed: true
      case .nothingToMove, .moved: false
      }
    }

    /// Whether this launch must not go on: the person's data is still under
    /// the old name, so running would start an empty journal in its place.
    ///
    /// The next launch tries the move again.
    public var stopsLaunch: Bool {
      switch self {
      case .inUse, .failed: true
      case .nothingToMove, .moved, .refused: false
      }
    }
  }

  /// Renames `old` to `new`, once: safe to call on every launch, since it
  /// does nothing unless the old folder holds the person's data.
  public static func run(
    from old: URL = AppPaths.athinaSupportDirectory(),
    to new: URL = AppPaths.supportDirectory(),
    fileManager manager: FileManager = .default
  ) -> Outcome {
    guard old.standardizedFileURL != new.standardizedFileURL,
      !personsData(in: old, manager: manager).isEmpty
    else { return .nothingToMove }
    let from = readable(old)
    let to = readable(new)
    let unchanged = "Nothing was changed, and Owlside tries again the next time it opens."

    let found = personsData(in: new, manager: manager)
    guard found.isEmpty else {
      return .refused(
        """
        Both \(from) and \(to) hold data. Owlside is using \(to) and has left \(from) as it \
        is. Keep the folder you want, and move the other out of Application Support.
        """
      )
    }
    if let replay = runningReplay(in: [old, new], manager: manager) {
      let pid = replay.pid.map { " (pid \($0))" } ?? ""
      return .inUse(
        """
        A replay\(pid) is using \(readable(replay.folder)), so Owlside could not move your data \
        from \(from) to \(to). Quit the replay, then open Owlside again. \(unchanged)
        """
      )
    }
    let journal = Journal.defaultURL(in: old)
    if isOpenElsewhere(journal, manager: manager) {
      return .inUse(
        """
        Athina still has its journal open, so Owlside could not move your data from \(from) to \
        \(to). Quit Athina, then open Owlside again. \(unchanged)
        """
      )
    }
    do {
      // Clear only what the app made there on its own, then the folder itself.
      // `rmdir` removes it only while it is empty, so data a second copy has
      // just written there makes this fail instead of being deleted.
      for name in disposable {
        let entry = new.appendingPathComponent(name)
        if manager.fileExists(atPath: entry.path) { try manager.removeItem(at: entry) }
      }
      if rmdir(new.path) != 0, errno != ENOENT {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      try manager.moveItem(at: old, to: new)
    } catch {
      return .failed(
        """
        Owlside could not move your data from \(from) to \(to): \
        \(sentence(error.localizedDescription)) \(unchanged)
        """
      )
    }
    return .moved(from: from, to: to)
  }

  /// The names in `folder` that are somebody's data rather than what the app
  /// makes there on its own (`disposable`), sorted.
  ///
  /// Empty when the folder is not there.
  static func personsData(in folder: URL, manager: FileManager) -> [String] {
    ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? [])
      .filter { !disposable.contains($0) }
      .sorted()
  }

  /// A replay folder inside one of `folders` that a running replay holds,
  /// and that replay's pid when its lock file names one.
  ///
  /// A running replay always holds its lock file, so a folder without one is
  /// passed over, and checking creates none.
  static func runningReplay(
    in folders: [URL],
    manager: FileManager
  ) -> (folder: URL, pid: Int32?)? {
    for root in folders.map({ AppPaths.replayRoot(in: $0) }) {
      let names = (try? manager.contentsOfDirectory(atPath: root.path)) ?? []
      for name in names.sorted() where LaunchFiles.isLaunchName(name) {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        let lock = folder.appendingPathComponent(DataDirectoryLock.fileName)
        guard manager.fileExists(atPath: lock.path) else { continue }
        do {
          _ = try DataDirectoryLock.acquire(in: folder, pid: nil, create: false)
        } catch DataDirectoryLock.Failure.inUse(let pid) {
          return (folder, pid)
        } catch {
          continue
        }
      }
    }
    return nil
  }

  /// Whether another connection has `journal` open, by trying for SQLite's
  /// exclusive lock, which any other connection to a write-ahead-log journal
  /// stands in the way of, even an idle one.
  ///
  /// The lock goes with the connection, before the rename. A journal that
  /// will not open for any other reason is moved all the same: it is no less
  /// the person's, and Owlside reports it as Athina did. Opening it can fold
  /// its write-ahead log into it, as a clean quit would have.
  static func isOpenElsewhere(_ journal: URL, manager: FileManager) -> Bool {
    guard manager.fileExists(atPath: journal.path) else { return false }
    var configuration = Configuration()
    // Another copy of the app holding the journal is not about to let go, so
    // the launch says so promptly.
    configuration.busyMode = .timeout(0.5)
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA locking_mode = EXCLUSIVE")
    }
    do {
      let queue = try DatabaseQueue(path: journal.path, configuration: configuration)
      _ = try queue.inDatabase { db in
        try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master")
      }
      return false
    } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY {
      return true
    } catch {
      return false
    }
  }

  /// The path of `url` as people read it, with the home folder written `~`.
  static func readable(_ url: URL) -> String {
    (url.path as NSString).abbreviatingWithTildeInPath
  }

  /// `text` as one sentence, so an error's description reads on into the
  /// next sentence cleanly.
  static func sentence(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.hasSuffix(".") ? trimmed : trimmed + "."
  }
}
