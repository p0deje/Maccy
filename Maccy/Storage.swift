import AppKit
import Defaults
import CoreGraphics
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

    return ByteCountFormatter().string(fromByteCount: size)
  }

  private let url = URL.applicationSupportDirectory.appending(path: "Maccy/Storage.sqlite")
  nonisolated private static let imageRenderSemaphore = DispatchSemaphore(value: 2)

  nonisolated static func contentsSnapshot(
    for itemID: PersistentIdentifier,
    container: ModelContainer
  ) -> [HistoryItemContentSnapshot] {
    autoreleasepool {
      let context = ModelContext(container)
      guard let item = context.model(for: itemID) as? HistoryItem else {
        return []
      }

      return item.contents.map {
        HistoryItemContentSnapshot(type: $0.type, value: $0.value)
      }
    }
  }


  nonisolated static func cachedThumbnail(
    for itemID: PersistentIdentifier,
    container: ModelContainer,
    maxSize: NSSize,
    scale: CGFloat
  ) -> (data: Data, size: NSSize)? {
    imageRenderSemaphore.wait()
    defer { imageRenderSemaphore.signal() }

    return autoreleasepool {
      let context = ModelContext(container)
      guard let item = context.model(for: itemID) as? HistoryItem,
            let hash = item.imageContentHash,
            let logicalSize = item.thumbnailLogicalSize,
            let outputSize = HistoryItem.thumbnailOutputSize(
              logicalSize: logicalSize,
              maxSize: maxSize
            ) else {
        return nil
      }

      let key = ThumbnailCache.key(hash: hash, maxSize: maxSize, scale: scale)
      if let data = ThumbnailCache.read(key: key) {
        return (data, outputSize)
      }

      guard let input = item.imageDataSource,
            let rendered = HistoryItem.renderedImageThumbnail(
              data: input.data,
              fileURL: input.fileURL,
              maxSize: maxSize,
              scale: scale
            ),
            let data = HistoryItem.pngData(rendered.image) else {
        return nil
      }

      ThumbnailCache.write(data, key: key)
      return (data, outputSize)
    }
  }

  nonisolated static func renderedThumbnail(
    for itemID: PersistentIdentifier,
    container: ModelContainer,
    maxSize: NSSize,
    scale: CGFloat
  ) -> (image: CGImage, size: NSSize)? {
    imageRenderSemaphore.wait()
    defer { imageRenderSemaphore.signal() }

    return autoreleasepool {
      let context = ModelContext(container)
      guard let item = context.model(for: itemID) as? HistoryItem,
            let input = item.imageDataSource else {
        return nil
      }

      return HistoryItem.renderedImageThumbnail(
        data: input.data,
        fileURL: input.fileURL,
        maxSize: maxSize,
        scale: scale
      )
    }
  }

  init() {
    var config = ModelConfiguration(url: url)

    #if DEBUG
    if AppDelegate.isTesting {
      config = ModelConfiguration(isStoredInMemoryOnly: true)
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

  func backfillContentMetadata() async throws -> Int {
    let container = self.container
    var migrated = 0

    while true {
      try Task.checkCancellation()

      let migratedRow = try await Task.detached(priority: .utility) {
        try autoreleasepool {
          let context = ModelContext(container)
          var descriptor = FetchDescriptor<HistoryItem>(
            predicate: #Predicate { $0.storedContentSignatures == nil }
          )
          descriptor.fetchLimit = 1

          guard let item = try context.fetch(descriptor).first else {
            return false
          }

          item.refreshContentMetadata()
          item.cacheThumbnail(
            maxSize: NSSize(width: 340, height: Defaults[.imageMaxHeight]),
            scale: NSScreen.main?.backingScaleFactor ?? 2
          )
          context.processPendingChanges()
          try context.save()
          return true
        }
      }.value

      guard migratedRow else {
        break
      }

      migrated += 1
      await Task.yield()
    }

    return migrated
  }

  func removeUnpersistableContents() throws -> Int {
    let contents = try context.fetch(FetchDescriptor<HistoryItemContent>())
    let unwanted = contents.filter {
      !Clipboard.shared.isPersistable(NSPasteboard.PasteboardType($0.type))
    }
    let affectedItems = Set(unwanted.compactMap(\.item))

    guard !unwanted.isEmpty else {
      return 0
    }

    unwanted.forEach(context.delete)
    context.processPendingChanges()
    try context.save()
    affectedItems.forEach { $0.refreshContentMetadata() }
    context.processPendingChanges()
    try? context.save()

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
