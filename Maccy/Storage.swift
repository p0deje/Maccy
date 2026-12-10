import AppKit.NSPasteboard
import Foundation
import Logging
import SQLite3
import SwiftData

private nonisolated final class CompactionTracker: @unchecked Sendable {
  var completedGeneration: UInt64 = 0
}

private nonisolated enum CompactionOutcome: Sendable {
  case compacted, skipped, failed
}

private nonisolated struct PageStats: Sendable {
  let freePages: Int
  let totalPages: Int
}

private nonisolated enum SQLiteCompactor {
  static let logger = Logger(label: "org.p0deje.Maccy")
  static let backgroundBusyTimeoutMs: Int32 = 1_000
  static let terminateBusyTimeoutMs: Int32 = 5_000
  // Compact mid-session once dead free pages reach at least ~8 MiB (2,048 x 4 KiB
  // pages) AND represent >= 25% of the store (avoiding heavy write amplification
  // when live history is large), or unconditionally once dead space hits ~64 MiB.
  static let autoCompactionMinFreePages = 2_048
  static let autoCompactionMaxFreePages = 16_384
  static let autoCompactionFreePercentThreshold = 25

  static func shouldAutoCompact(freePages: Int, totalPages: Int) -> Bool {
    guard freePages >= autoCompactionMinFreePages else { return false }
    if freePages >= autoCompactionMaxFreePages { return true }
    return freePages * 100 >= totalPages * autoCompactionFreePercentThreshold
  }

  static func freePageCount(at url: URL, busyTimeoutMs: Int32 = backgroundBusyTimeoutMs) -> Int {
    pageStats(at: url, busyTimeoutMs: busyTimeoutMs).freePages
  }

  static func pageStats(at url: URL, busyTimeoutMs: Int32 = backgroundBusyTimeoutMs) -> PageStats {
    withDatabase(at: url, busyTimeoutMs: busyTimeoutMs) { database in
      PageStats(
        freePages: pragmaInt("PRAGMA freelist_count;", on: database),
        totalPages: pragmaInt("PRAGMA page_count;", on: database)
      )
    } ?? PageStats(freePages: 0, totalPages: 0)
  }

  static func compactInBackground(at url: URL, onlyIfThresholdExceeded: Bool) -> CompactionOutcome {
    if onlyIfThresholdExceeded {
      let stats = pageStats(at: url, busyTimeoutMs: backgroundBusyTimeoutMs)
      guard shouldAutoCompact(freePages: stats.freePages, totalPages: stats.totalPages) else {
        return .skipped
      }
    }
    return compactStore(at: url, busyTimeoutMs: backgroundBusyTimeoutMs) ? .compacted : .failed
  }

  static func compactStore(at url: URL, busyTimeoutMs: Int32 = terminateBusyTimeoutMs) -> Bool {
    withDatabase(at: url, busyTimeoutMs: busyTimeoutMs) { database in
      // Reading schema_version initializes the SQLite pager so the pre-VACUUM WAL
      // checkpoint engages immediately instead of returning a no-op on a fresh handle.
      for statement in ["PRAGMA schema_version;", "PRAGMA secure_delete = ON;"] {
        guard execute(statement, on: database) else { return false }
      }

      guard truncateWAL(on: database, stage: "pre-vacuum"),
            execute("VACUUM;", on: database) else { return false }

      return truncateWAL(on: database, stage: "post-vacuum")
    } ?? false
  }

  private static func withDatabase<T>(at url: URL, busyTimeoutMs: Int32, _ body: (OpaquePointer) -> T) -> T? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }

    var database: OpaquePointer?
    guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let database else {
      if let database { sqlite3_close(database) }
      return nil
    }
    defer { sqlite3_close(database) }

    sqlite3_busy_timeout(database, busyTimeoutMs)
    return body(database)
  }

  private static func pragmaInt(_ pragma: String, on database: OpaquePointer) -> Int {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(database, pragma, -1, &statement, nil) == SQLITE_OK,
          let statement else { return 0 }
    defer { sqlite3_finalize(statement) }

    return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int(statement, 0)) : 0
  }

  private static func execute(_ statement: String, on database: OpaquePointer) -> Bool {
    var errorMessage: UnsafeMutablePointer<CChar>?
    let result = sqlite3_exec(database, statement, nil, nil, &errorMessage)
    if result != SQLITE_OK {
      let details = errorMessage.map { String(cString: $0) } ?? "SQLite error \(result)"
      sqlite3_free(errorMessage)
      logger.error("Failed to compact storage (\(statement)): \(details)")
      return false
    }
    return true
  }

  private static func truncateWAL(on database: OpaquePointer, stage: String) -> Bool {
    var logFrames: Int32 = 0
    var checkpointedFrames: Int32 = 0
    let result = sqlite3_wal_checkpoint_v2(
      database, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointedFrames
    )
    // On SQLITE_CHECKPOINT_TRUNCATE, SQLite returns SQLITE_OK with logFrames == 0
    // (WAL truncated) or logFrames == -1 (non-WAL journal mode). A busy reader
    // returns SQLITE_BUSY and leaves frames in the WAL un-truncated.
    guard result == SQLITE_OK, logFrames <= 0, checkpointedFrames == logFrames else {
      logger.error(
        "Failed to truncate WAL (\(stage)): code=\(result), log=\(logFrames), ckpt=\(checkpointedFrames)"
      )
      return false
    }
    return true
  }
}

@MainActor
class Storage {
  static let shared = Storage()

  private static let compactionCheckInterval = 20

  var container: ModelContainer
  var context: ModelContext { container.mainContext }
  var needsCompaction: Bool { mutationGeneration > compactedGeneration }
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
  private let compactionQueue = DispatchQueue(label: "org.p0deje.Maccy.storageCompaction", qos: .utility)
  private let compactionTracker = CompactionTracker()
  private var mutationGeneration: UInt64 = 0
  private var compactedGeneration: UInt64 = 0
  private var deletionsSinceLastCheck = 0
  private var isBackgroundCompactionActive = false
  private var pendingBackgroundCompaction = false
  private var pendingCompactionChecksThreshold = true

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
      if !SQLiteCompactor.compactStore(at: url, busyTimeoutMs: SQLiteCompactor.terminateBusyTimeoutMs) {
        mutationGeneration = 1
      }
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
    guard count > 0 else { return 0 }

    try context.delete(
      model: HistoryItemContent.self,
      where: #Predicate { $0.item == nil }
    )
    context.processPendingChanges()
    try context.save()
    scheduleCompaction()

    return count
  }

  func removeUnpersistableContents() throws -> Int {
    let contents = try context.fetch(FetchDescriptor<HistoryItemContent>())
    let unwanted = contents.filter {
      !Clipboard.shared.isPersistable(NSPasteboard.PasteboardType($0.type))
    }

    guard !unwanted.isEmpty else { return 0 }

    unwanted.forEach(context.delete)
    context.processPendingChanges()
    try context.save()
    scheduleCompaction()

    return unwanted.count
  }

  // Schedules an off-main-actor SQLite `VACUUM` + WAL truncation so interactive
  // clears and mid-session cleanups do not block the UI thread.
  //
  // Note: SwiftData's `ModelConfiguration` does not expose SQLite pragma options,
  // so `PRAGMA secure_delete = ON` applies only to the compaction connection
  // during `VACUUM`. Deleted payloads from SwiftData writes remain recoverable
  // in free pages, slack space, or WAL frames until compaction completes (after
  // clear/clearAll, when dead space passes the auto-compaction threshold, on
  // quit, or on next launch). See https://github.com/p0deje/Maccy/issues/1603.
  func scheduleCompaction() {
    guard !isInMemory else { return }
    markNeedsCompaction()
    enqueueBackgroundCompaction(onlyIfThresholdExceeded: false)
  }

  // Runs `VACUUM` + WAL truncation synchronously on the serial compaction queue.
  // Primarily intended for app termination and deterministic tests; runtime
  // call sites should prefer `scheduleCompaction()`.
  @discardableResult
  func compact(busyTimeoutMs: Int32 = SQLiteCompactor.terminateBusyTimeoutMs) -> Bool {
    performSyncCompaction(onlyIfNeeded: false, busyTimeoutMs: busyTimeoutMs)
  }

  func markNeedsCompaction() {
    guard !isInMemory else { return }
    mutationGeneration &+= 1
  }

  func recordDeletion() {
    guard !isInMemory else { return }
    markNeedsCompaction()
    deletionsSinceLastCheck += 1
    guard deletionsSinceLastCheck >= Self.compactionCheckInterval else { return }

    deletionsSinceLastCheck = 0
    enqueueBackgroundCompaction(onlyIfThresholdExceeded: true)
  }

  // Waits for any in-flight background compaction to finish and runs a final
  // synchronous compaction if mutations occurred since the last successful
  // compaction or unallocated free pages remain. Safe to call from
  // `applicationWillTerminate(_:)`.
  @discardableResult
  func compactIfNeeded(busyTimeoutMs: Int32 = SQLiteCompactor.terminateBusyTimeoutMs) -> Bool {
    performSyncCompaction(onlyIfNeeded: true, busyTimeoutMs: busyTimeoutMs)
  }

  func waitForPendingCompaction() async {
    guard !isInMemory else { return }

    repeat {
      let tracker = self.compactionTracker
      let queue = self.compactionQueue
      let completed: UInt64 = await withCheckedContinuation { continuation in
        queue.async { continuation.resume(returning: tracker.completedGeneration) }
      }
      compactedGeneration = max(compactedGeneration, completed)
      await Task.yield()
    } while isBackgroundCompactionActive
  }

  nonisolated static func freePageCount(at url: URL) -> Int {
    SQLiteCompactor.freePageCount(at: url)
  }

  nonisolated static func shouldAutoCompact(freePages: Int, totalPages: Int) -> Bool {
    SQLiteCompactor.shouldAutoCompact(freePages: freePages, totalPages: totalPages)
  }

  private func performSyncCompaction(onlyIfNeeded: Bool, busyTimeoutMs: Int32) -> Bool {
    guard !isInMemory else { return false }

    let targetGeneration = mutationGeneration
    let url = self.url
    let tracker = self.compactionTracker
    let (compacted, completedGeneration): (Bool, UInt64) = compactionQueue.sync {
      if onlyIfNeeded {
        let stillNeedsCompaction = targetGeneration > tracker.completedGeneration
        guard stillNeedsCompaction
                || SQLiteCompactor.freePageCount(at: url, busyTimeoutMs: busyTimeoutMs) > 0 else {
          return (false, tracker.completedGeneration)
        }
      }

      let success = SQLiteCompactor.compactStore(at: url, busyTimeoutMs: busyTimeoutMs)
      if success {
        tracker.completedGeneration = max(tracker.completedGeneration, targetGeneration)
      }
      return (success, tracker.completedGeneration)
    }

    compactedGeneration = max(compactedGeneration, completedGeneration)
    if compacted { deletionsSinceLastCheck = 0 }
    return compacted
  }

  private func enqueueBackgroundCompaction(onlyIfThresholdExceeded: Bool) {
    if isBackgroundCompactionActive {
      pendingBackgroundCompaction = true
      if !onlyIfThresholdExceeded { pendingCompactionChecksThreshold = false }
      return
    }

    isBackgroundCompactionActive = true
    let targetGeneration = mutationGeneration
    let url = self.url
    let tracker = self.compactionTracker

    compactionQueue.async { [weak self] in
      let outcome = SQLiteCompactor.compactInBackground(
        at: url, onlyIfThresholdExceeded: onlyIfThresholdExceeded
      )
      if outcome == .compacted {
        tracker.completedGeneration = max(tracker.completedGeneration, targetGeneration)
      }

      let completedGeneration = tracker.completedGeneration
      Task { @MainActor in
        self?.finishBackgroundCompaction(outcome: outcome, completedGeneration: completedGeneration)
      }
    }
  }

  private func finishBackgroundCompaction(outcome: CompactionOutcome, completedGeneration: UInt64) {
    isBackgroundCompactionActive = false
    compactedGeneration = max(compactedGeneration, completedGeneration)

    guard pendingBackgroundCompaction else { return }

    let checksThreshold = pendingCompactionChecksThreshold
    pendingBackgroundCompaction = false
    pendingCompactionChecksThreshold = true

    if outcome != .failed && (needsCompaction || !checksThreshold) {
      enqueueBackgroundCompaction(onlyIfThresholdExceeded: checksThreshold)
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

    for item in items where item.title.containsScalarsUnsafeForTitleLayout {
      item.title = item.title.removingScalarsUnsafeForTitleLayout()
      count += 1
    }

    guard count > 0 else { return 0 }

    context.processPendingChanges()
    try context.save()

    return count
  }
}
