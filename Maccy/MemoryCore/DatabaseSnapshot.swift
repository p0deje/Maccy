import Foundation
import SQLite3

nonisolated enum DatabaseSnapshot {
  enum Failure: Error { case sqlite(Int32) }

  /// SQLite's backup API includes committed WAL pages and leaves the original store untouched.
  static func copy(from source: URL, to destination: URL) throws {
    let temporary = destination.deletingLastPathComponent().appending(path: ".migration-\(UUID()).sqlite")
    var sourceDB: OpaquePointer?
    var destinationDB: OpaquePointer?
    defer {
      if let sourceDB { sqlite3_close(sourceDB) }
      if let destinationDB { sqlite3_close(destinationDB) }
      try? FileManager.default.removeItem(at: temporary)
    }
    var status = sqlite3_open_v2(source.path, &sourceDB, SQLITE_OPEN_READONLY, nil)
    guard status == SQLITE_OK else { throw Failure.sqlite(status) }
    status = sqlite3_open(temporary.path, &destinationDB)
    guard status == SQLITE_OK else { throw Failure.sqlite(status) }
    guard let backup = sqlite3_backup_init(destinationDB, "main", sourceDB, "main") else {
      throw Failure.sqlite(sqlite3_errcode(destinationDB))
    }
    // A busy source is retried on the next launch, without leaving a partially migrated database.
    status = sqlite3_backup_step(backup, -1)
    let finished = sqlite3_backup_finish(backup)
    guard status == SQLITE_DONE, finished == SQLITE_OK else {
      throw Failure.sqlite(status == SQLITE_DONE ? finished : status)
    }
    // The snapshot inherits the source journal mode. Normalize it before renaming so no
    // sidecar files remain tied to the temporary pathname (including read-only reopen).
    status = sqlite3_exec(destinationDB, "PRAGMA journal_mode=DELETE", nil, nil, nil)
    guard status == SQLITE_OK else { throw Failure.sqlite(status) }
    sqlite3_close(destinationDB)
    destinationDB = nil
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
    try FileManager.default.moveItem(at: temporary, to: destination)
  }
}
