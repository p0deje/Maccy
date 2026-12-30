import AppKit.NSPasteboard
import Foundation
import Logging
import SwiftData

@MainActor
class Storage {
  static let shared: Storage = {
    #if DEBUG
    if AppDelegate.isTesting {
      return Storage(ModelConfiguration(isStoredInMemoryOnly: true))
    }
    #endif

    return Storage(ModelConfiguration(url: URL.applicationSupportDirectory.appending(path: "Maccy/Storage.sqlite")))
  }()

  var container: ModelContainer
  var context: ModelContext { container.mainContext }
  var size: String {
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).allValues.first?.value as? Int64, size > 1 else {
      return ""
    }

    return ByteCountFormatter().string(fromByteCount: size)
  }

  private let logger = Logger(label: "org.p0deje.Maccy")
  private let url: URL
  private var payloadsCleanupTask: Task<Void, Never>?

  init(_ configuration: ModelConfiguration) {
    url = configuration.url

    do {
      container = try ModelContainer(for: HistoryItem.self, HistoryItemPayload.self, configurations: configuration)
    } catch let error {
      fatalError("Cannot load database: \(error.localizedDescription).")
    }

    moveLegacyValuesToPayloads()
    removeUnusedPayloads()
  }

  // Contents are deleted in many places, sometimes in bulk, so payloads are
  // cleaned up by checking which of them are still in use.
  func removeUnusedPayloads() {
    do {
      // Until deletions are saved, payloads might still be needed.
      try context.save()
      let contents = try context.fetch(FetchDescriptor<HistoryItemContent>())
      try HistoryItemPayload.deleteAll(except: Set(contents.compactMap(\.payloadDigest)), in: container)
    } catch {
      logger.error("Failed to remove unused payloads: \(String(reflecting: error))")
    }
  }

  // Trimming the history deletes items one by one, clean up once for all of them.
  func scheduleUnusedPayloadsRemoval() {
    guard payloadsCleanupTask == nil else { return }

    payloadsCleanupTask = Task {
      payloadsCleanupTask = nil
      removeUnusedPayloads()
    }
  }

  // Not a one-time migration: it does nothing when there are no legacy contents and
  // resumes after an interruption. Every content is saved separately, so a failure
  // leaves the remaining ones readable as they were.
  private func moveLegacyValuesToPayloads() {
    do {
      for id in try ModelContext(container).fetchIdentifiers(HistoryItemContent.legacy) {
        try autoreleasepool {
          let context = ModelContext(container)
          guard let content = context.model(for: id) as? HistoryItemContent else { return }

          try content.moveLargeValueToPayload(in: container)
          try context.save()
        }
      }
    } catch {
      logger.error("Failed to move contents to payloads: \(String(reflecting: error))")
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
