import AppKit.NSPasteboard
import Foundation
import Logging
import SQLite3
import SwiftData

@MainActor
class Storage {
  static let shared = Storage()

  private static let logger = Logger(label: "org.p0deje.Maccy")
  private static let compactionCheckInterval = 20
  // Compact mid-session once unallocated free pages reach ~8 MiB (2,048 x 4 KiB pages)
  // so long-running sessions with large images cannot bloat Storage.sqlite indefinitely.
  private static let autoCompactionFreePageThreshold = 2_048
  private static let busyTimeoutMilliseconds: Int32 = 5_000

  var container: ModelContainer
  var context: ModelContext { container.mainContext }
  var size: String {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          let size = attributes[.size] as? Int64,
          size > 1 else {
      return ""
    }

    return ByteCountFormatter().string(fromByteCount: size)
  }

  private let url: URL
  private let isInMemory: Bool
  private var needsCompaction = false
  private var deletionsSinceLastCheck = 0

  convenience init() {
    let url = URL.applicationSupportDirectory.appending(path: "Maccy/Storage.sqlite")
    #if DEBUG
    self.init(url: url, isStoredInMemoryOnly: AppDelegate.isTesting)
    #else
    self.init(url: url, isStoredInMemoryOnly: false)
    #endif
  }

  init(url: URL, isStoredInMemoryOnly: Bool = false) {
    self.url = url
    self.isInMemory = isStoredInMemoryOnly
    let config = isStoredInMemoryOnly
      ? ModelConfiguration(isStoredInMemoryOnly: true)
      : ModelConfiguration(url: url)

    if !isStoredInMemoryOnly && Self.freePageCount(at: url) > 0 {
      _ = Self.compactStore(at: url)
    }

    do {
      container = try ModelContainer(for: HistoryItem.self, configurations: config)
    } catch let error {
      fatalError("Cannot load database: \(error.localizedDescription).")
    }
  }

  func cleanupOrphanedContents() throws -> Int {
    let descriptor = FetchDescriptor<HistoryItemContent>(
      predicate: #Predicate { $0.item == nil }
    )
    let count = try context.fetchCount(descriptor)
    guard count > 0 else {
      return 0
    }

    try context.delete(
      model: HistoryItemContent.self,
      where: #Predicate { $0.item == nil }
    )
    context.processPendingChanges()
    try context.save()
    compact()

    return count
  }

  func removeUnpersistableContents() throws -> Int {
    let contents = try context.fetch(FetchDescriptor<HistoryItemContent>())
    let unwanted = contents.filter {
      !Clipboard.shared.isPersistable(NSPasteboard.PasteboardType($0.type))
    }

    guard !unwanted.isEmpty else {
      return 0
    }

    unwanted.forEach(context.delete)
    context.processPendingChanges()
    try context.save()
    compact()

    return unwanted.count
  }

  // Rebuilds the SQLite store (`VACUUM`) and truncates the WAL so deleted or
  // evicted clipboard payloads do not remain readable in free pages or WAL
  // frames, and unused disk space is returned to the filesystem.
  // See https://github.com/p0deje/Maccy/issues/1603.
  @discardableResult
  func compact() -> Bool {
    guard !isInMemory else {
      return false
    }

    let compacted = Self.compactStore(at: url)
    if compacted {
      needsCompaction = false
      deletionsSinceLastCheck = 0
    }
    return compacted
  }

  func markNeedsCompaction() {
    guard !isInMemory else {
      return
    }

    needsCompaction = true
  }

  func recordDeletion() {
    guard !isInMemory else {
      return
    }

    needsCompaction = true
    deletionsSinceLastCheck += 1
    guard deletionsSinceLastCheck >= Self.compactionCheckInterval else {
      return
    }

    deletionsSinceLastCheck = 0
    if Self.freePageCount(at: url) >= Self.autoCompactionFreePageThreshold {
      compact()
    }
  }

  @discardableResult
  func compactIfNeeded() -> Bool {
    guard !isInMemory else {
      return false
    }

    if needsCompaction || Self.freePageCount(at: url) > 0 {
      return compact()
    }

    return false
  }

  static func freePageCount(at url: URL) -> Int {
    guard FileManager.default.fileExists(atPath: url.path) else {
      return 0
    }

    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let database else {
      if let database {
        sqlite3_close(database)
      }
      return 0
    }
    defer { sqlite3_close(database) }

    sqlite3_busy_timeout(database, busyTimeoutMilliseconds)

    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(database, "PRAGMA freelist_count;", -1, &statement, nil) == SQLITE_OK,
          let statement else {
      return 0
    }
    defer { sqlite3_finalize(statement) }

    return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int(statement, 0)) : 0
  }

  private static func compactStore(at url: URL) -> Bool {
    guard FileManager.default.fileExists(atPath: url.path) else {
      return false
    }

    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let database else {
      if let database {
        sqlite3_close(database)
      }
      return false
    }
    defer { sqlite3_close(database) }

    sqlite3_busy_timeout(database, busyTimeoutMilliseconds)
    sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)

    for statement in ["PRAGMA secure_delete = ON;", "VACUUM;"] {
      var errorMessage: UnsafeMutablePointer<CChar>?
      let result = sqlite3_exec(database, statement, nil, nil, &errorMessage)
      if result != SQLITE_OK {
        let details = errorMessage.map { String(cString: $0) } ?? "SQLite error \(result)"
        sqlite3_free(errorMessage)
        logger.error("Failed to compact storage (\(statement)): \(details)")
        return false
      }
    }

    sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
    return true
  }

  // Titles stored before the sanitization in `HistoryItem.generateTitle()` may
  // contain scalars that hang CoreText on macOS 26. Such an item makes Maccy
  // spin at 100% CPU on every launch without ever drawing its window, so the
  // store has to be healed before the history is first rendered.
  // See https://github.com/p0deje/Maccy/issues/1520.
  func sanitizeTitles() throws -> Int {
    let items = try context.fetch(FetchDescriptor<HistoryItem>())
    var count = 0

    for item in items where item.title.containsScalarsUnsafeForTitleLayout {
      item.title = item.title.removingScalarsUnsafeForTitleLayout()
      count += 1
    }

    guard count > 0 else {
      return 0
    }

    context.processPendingChanges()
    try context.save()

    return count
  }
}
