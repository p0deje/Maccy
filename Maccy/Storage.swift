import AppKit.NSPasteboard
import Defaults
import Foundation
import SQLite3
import SwiftData

@MainActor
class Storage {
  static let shared = Storage()

  var container: ModelContainer
  var context: ModelContext { container.mainContext }
  var size: String {
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).allValues.first?.value as? Int64, size > 1 else {
      return ""
    }

    return ByteCountFormatter().string(fromByteCount: size)
  }

  private let url = URL.applicationSupportDirectory.appending(path: "Maccy/Storage.sqlite")
  private var isStoredInMemoryOnly = false

  init() {
    var config = ModelConfiguration(url: url)

    #if DEBUG
    if AppDelegate.isTesting {
      config = ModelConfiguration(isStoredInMemoryOnly: true)
      isStoredInMemoryOnly = true
    }
    #endif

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

    return unwanted.count
  }

  // Encrypts or decrypts the stored history to match `Defaults[.encryptHistory]`,
  // then compacts the database so no copies of the previous values remain in
  // free pages or the write-ahead log.
  @discardableResult
  func applyEncryptionSetting() throws -> Int {
    let items = try context.fetch(FetchDescriptor<HistoryItem>())
    let changed = items.reduce(0) { count, item in item.reseal() ? count + 1 : count }

    if changed > 0 {
      context.processPendingChanges()
      try context.save()
      vacuum()
    }

    Defaults[.historyEncryptionApplied] = Defaults[.encryptHistory]
    return changed
  }

  private func vacuum() {
    guard !isStoredInMemoryOnly else {
      return
    }

    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      sqlite3_close(db)
      return
    }
    defer { sqlite3_close(db) }

    sqlite3_busy_timeout(db, 5_000)
    let sql = "PRAGMA wal_checkpoint(TRUNCATE); VACUUM; PRAGMA wal_checkpoint(TRUNCATE);"
    if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
      let message = String(cString: sqlite3_errmsg(db))
      History.shared.logger.error("Failed to vacuum storage: \(message)")
    }
  }

  // Titles stored before the sanitization in `HistoryItem.generateTitle()` may
  // contain scalars that hang CoreText on macOS 26. Such an item makes Maccy
  // spin at 100% CPU on every launch without ever drawing its window, so the
  // store has to be healed before the history is first rendered.
  // See https://github.com/p0deje/Maccy/issues/1520.
  func sanitizeTitles() throws -> Int {
    let items = try context.fetch(FetchDescriptor<HistoryItem>())
    var count = 0

    for item in items where item.plainTitle.containsScalarsUnsafeForTitleLayout {
      item.plainTitle = item.plainTitle.removingScalarsUnsafeForTitleLayout()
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
