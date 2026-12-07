import AppKit.NSPasteboard
import Foundation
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

    return ByteCountFormatter().string(fromByteCount: size + PayloadStore.shared.diskSize)
  }

  private let url = URL.applicationSupportDirectory.appending(path: "Maccy/Storage-v3.sqlite")

  init() {
    var config = ModelConfiguration(url: url)

    #if DEBUG
    if AppDelegate.isTesting {
      config = ModelConfiguration(isStoredInMemoryOnly: true)
    }
    #endif

    do {
      let legacyURL = URL.applicationSupportDirectory.appending(path: "Maccy/Storage.sqlite")
      #if DEBUG
      let shouldImport = !AppDelegate.isTesting
      #else
      let shouldImport = true
      #endif
      if shouldImport, !FileManager.default.fileExists(atPath: url.path),
         FileManager.default.fileExists(atPath: legacyURL.path) {
        try DatabaseSnapshot.copy(from: legacyURL, to: url)
      }
      container = try ModelContainer(for: HistoryItem.self, configurations: config)
      try externalizeLegacyPayloads()
      schedulePayloadCollection()
    } catch let error {
      fatalError("Cannot load database: \(error.localizedDescription).")
    }
  }

  /// Separate short-lived contexts prevent the migration itself from retaining all legacy blobs.
  private func externalizeLegacyPayloads() throws {
    try HistoryItemContent.externalizeLegacyPayloads(in: container)
  }

  private var garbageCollectionTask: Task<Void, Never>?

  func schedulePayloadCollection() {
    garbageCollectionTask?.cancel()
    garbageCollectionTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(5)) } catch { return }
      guard let self else { return }
      do {
        try context.save()
        let keys = Set(try context.fetch(FetchDescriptor<HistoryItemContent>()).compactMap(\.payloadKey))
        try PayloadStore.shared.collectGarbage(keeping: keys)
      } catch {
        NSLog("Cannot collect clipboard payloads: %@", String(describing: error))
      }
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
