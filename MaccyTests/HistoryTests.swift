// swiftlint:disable file_length
import AppKit
import Defaults
import SQLite3
import SwiftData
import Testing
@testable import Maccy

extension SharedStateTests {
  @MainActor
  final class HistoryTests { // swiftlint:disable:this type_body_length
    let savedSize = Defaults[.size]
    let savedSortBy = Defaults[.sortBy]
    let savedPinOrder = Defaults[.pinOrder]
    let savedPinTo = Defaults[.pinTo]
    let history = History.shared

    init() {
      History.shared.clearAll()
      Defaults[.size] = 10
      Defaults[.sortBy] = .firstCopiedAt
      Defaults[.pinOrder] = PinOrder()
      Defaults[.pinTo] = .bottom
    }

    deinit {
      Defaults[.size] = savedSize
      Defaults[.sortBy] = savedSortBy
      Defaults[.pinOrder] = savedPinOrder
      Defaults[.pinTo] = savedPinTo
    }

    @Test("Default is empty")
    func defaultIsEmpty() {
      #expect(history.items.toArray() == [])
    }

    @Test("Adding")
    func adding() {
      let first = history.add(historyItem("foo"))
      let second = history.add(historyItem("bar"))
      #expect(history.items.toArray() == [second, first])
    }

    @Test("Adding persisted duplicate")
    func addingPersistedDuplicate() throws {
      let first = historyItem("foo")
      first.title = "xyz"
      first.application = "iTerm.app"
      history.add(first)
      first.pin = "f"

      let third = historyItem("foo")
      third.application = "Xcode.app"
      let transferredContents = first.contents
      let merged = history.add(third)

      #expect(history.items.toArray() == [merged])
      #expect(Set(merged.item.contents) == Set(transferredContents))
      #expect(merged.item.lastCopiedAt > merged.item.firstCopiedAt)
      #expect(merged.item.numberOfCopies == 2)
      #expect(merged.item.pin == "f")
      #expect(merged.item.title == "xyz")
      #expect(merged.item.application == "iTerm.app")
      try assertStorageCounts(items: 1, contents: 1)
    }

    @Test("Adding unsaved duplicate")
    @available(macOS 15.0, *)
    func addingUnsavedDuplicate() throws {
      let first = historyItem("foo")
      first.title = "xyz"
      first.application = "iTerm.app"
      history.add(first)
      first.pin = "f"

      let second = historyItem("foo", persisted: false)
      second.application = "Xcode.app"
      let transferredContents = first.contents
      let merged = history.add(second)

      #expect(history.items.toArray() == [merged])
      #expect(Set(merged.item.contents) == Set(transferredContents))
      #expect(merged.item.lastCopiedAt > merged.item.firstCopiedAt)
      #expect(merged.item.numberOfCopies == 2)
      #expect(merged.item.pin == "f")
      #expect(merged.item.title == "xyz")
      #expect(merged.item.application == "iTerm.app")
      try assertStorageCounts(items: 1, contents: 1)
    }

    @Test("Adding item that is superseded by existing")
    func addingItemThatIsSupersededByExisting() throws {
      let firstContents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: "one".data(using: .utf8)!
        ),
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.rtf.rawValue,
          value: "two".data(using: .utf8)!
        )
      ]
      let firstItem = HistoryItem()
      Storage.shared.context.insert(firstItem)
      firstItem.application = "Maccy.app"
      firstItem.contents = firstContents
      firstItem.title = firstItem.generateTitle()
      history.add(firstItem)

      let secondContents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: "one".data(using: .utf8)!
        )
      ]
      let secondItem = HistoryItem()
      Storage.shared.context.insert(secondItem)
      secondItem.application = "Maccy.app"
      secondItem.contents = secondContents
      secondItem.title = secondItem.generateTitle()
      let second = history.add(secondItem)

      #expect(history.items.toArray() == [second])
      #expect(Set(history.items[0].item.contents) == Set(firstContents))
      try assertStorageCounts(items: 1, contents: firstContents.count)
    }

    @Test("Adding item with different modified type")
    func addingItemWithDifferentModifiedType() {
      let firstContents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: "one".data(using: .utf8)!
        ),
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.modified.rawValue,
          value: "1".data(using: .utf8)!
        )
      ]
      let firstItem = HistoryItem()
      Storage.shared.context.insert(firstItem)
      firstItem.contents = firstContents
      history.add(firstItem)

      let secondContents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: "one".data(using: .utf8)!
        ),
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.modified.rawValue,
          value: "2".data(using: .utf8)!
        )
      ]
      let secondItem = HistoryItem()
      Storage.shared.context.insert(secondItem)
      secondItem.contents = secondContents
      let second = history.add(secondItem)

      #expect(history.items.toArray() == [second])
      #expect(Set(history.items[0].item.contents) == Set(firstContents))
    }

    @Test("Adding item from Maccy")
    func addingItemFromMaccy() {
      let firstContents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: "one".data(using: .utf8)
        )
      ]
      let first = HistoryItem()
      Storage.shared.context.insert(first)
      first.application = "Xcode.app"
      first.contents = firstContents
      history.add(first)

      let secondContents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: "one".data(using: .utf8)
        ),
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.fromMaccy.rawValue,
          value: "".data(using: .utf8)
        )
      ]
      let second = HistoryItem()
      Storage.shared.context.insert(second)
      second.application = "Maccy.app"
      second.contents = secondContents
      let secondDecorator = history.add(second)

      #expect(history.items.toArray() == [secondDecorator])
      #expect(history.items[0].item.application == "Xcode.app")
      #expect(Set(history.items[0].item.contents) == Set(firstContents))
    }

    @Test("Modified after copying")
    func modifiedAfterCopying() {
      history.add(historyItem("foo"))

      let modifiedItem = historyItem("bar")
      modifiedItem.contents.append(HistoryItemContent(
        type: NSPasteboard.PasteboardType.modified.rawValue,
        value: String(Clipboard.shared.changeCount).data(using: .utf8)
      ))
      let modifiedItemDecorator = history.add(modifiedItem)

      #expect(history.items.toArray() == [modifiedItemDecorator])
      #expect(history.items[0].text == "bar")
    }

    @Test("Clearing unpinned")
    func clearingUnpinned() throws {
      let pinned = history.add(historyItem("foo"))
      history.togglePin(pinned)
      history.add(historyItem("bar"))
      let orphan = HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "orphan".data(using: .utf8)
      )
      Storage.shared.context.insert(orphan)
      try Storage.shared.context.save()

      history.clear()

      #expect(history.items.toArray() == [pinned])
      try assertStorageCounts(items: 1, contents: 1)
    }

    @Test("Clearing all")
    func clearingAll() throws {
      history.add(historyItem("foo"))
      let pinned = history.add(historyItem("bar"))
      history.togglePin(pinned)
      Storage.shared.context.insert(HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "orphan".data(using: .utf8)
      ))
      try Storage.shared.context.save()

      history.clearAll()

      #expect(history.items.toArray() == [])
      try assertStorageCounts(items: 0, contents: 0)
    }

    @Test("Max size")
    func maxSize() throws {
      var items: [HistoryItemDecorator] = []
      for index in 0...10 {
        items.append(history.add(historyItem(String(index))))
      }

      #expect(history.items.count == 10)
      #expect(history.items.contains(items[10]))
      #expect(!history.items.contains(items[0]))
      try assertStorageCounts(items: 10, contents: 10)
    }

    @Test("Max size ignores pinned")
    func maxSizeIgnoresPinned() {
      var items: [HistoryItemDecorator] = []

      let item = history.add(historyItem("0"))
      items.append(item)
      history.togglePin(item)

      for index in 1...11 {
        items.append(history.add(historyItem(String(index))))
      }

      #expect(history.items.count == 11)
      #expect(history.items.contains(items[10]))
      #expect(history.items.contains(items[0]))
      #expect(!history.items.contains(items[1]))
    }

    @Test("Pinning updates pin order")
    func pinningUpdatesPinOrder() {
      let item = history.add(historyItem("foo"))
      history.togglePin(item)

      #expect(history.pinnedItems == [item])
      #expect(Defaults[.pinOrder].pins == [item.item.pin].compactMap { $0 })
    }

    @Test("Pins without a free key get no shortcuts")
    func noShortcutsForPinWithoutKey() {
      #expect(KeyShortcut.create(character: "").isEmpty)
      #expect(KeyShortcut.create(character: "b").count == 3)
    }

    @Test("Pinning after all shortcuts are assigned")
    func pinningAfterAllShortcutsAreAssigned() async throws {
      let supportedPins = HistoryItem.supportedPins
      for index in 0..<supportedPins.count {
        let item = history.add(historyItem("keyed \(index)"))
        history.togglePin(item)
      }

      #expect(history.availablePins.isEmpty)
      #expect(Set(history.pinnedItems.compactMap(\.item.pin)) == supportedPins)

      let first = history.add(historyItem("first without shortcut"))
      history.togglePin(first)
      let second = history.add(historyItem("second without shortcut"))
      history.togglePin(second)

      #expect(first.item.pin == "")
      #expect(second.item.pin == "")
      #expect(history.pinnedItems.suffix(2) == [first, second])
      #expect(history.unpinnedItems.isEmpty)

      for index in 0...Defaults[.size] {
        history.add(historyItem("unpinned \(index)"))
      }

      let expectedCount = supportedPins.count + 2
      #expect(history.pinnedItems.count == expectedCount)
      try assertStorageCounts(
        items: expectedCount + Defaults[.size],
        contents: expectedCount + Defaults[.size]
      )

      try await history.load()
      #expect(history.pinnedItems.count == expectedCount)
      #expect(
        Set(history.pinnedItems.filter { $0.item.pin == "" }.map(\.title)) ==
        ["first without shortcut", "second without shortcut"]
      )
    }

    @Test("Unpinning updates pin order")
    func unpinningUpdatesPinOrder() {
      let item = history.add(historyItem("foo"))
      history.togglePin(item)
      history.togglePin(item)

      #expect(history.pinnedItems == [])
      #expect(Defaults[.pinOrder].pins == [])
    }

    @Test("Moving pins updates pin order")
    func movingPinsUpdatesPinOrder() {
      let first = history.add(historyItem("foo"))
      let second = history.add(historyItem("bar"))
      history.togglePin(first)
      history.togglePin(second)

      history.movePin(from: IndexSet(integer: 0), to: 2)

      #expect(history.pinnedItems == [second, first])
      #expect(Defaults[.pinOrder].pins == [second.item.pin, first.item.pin].compactMap { $0 })
    }

    @Test("Max size is changed")
    func maxSizeIsChanged() {
      var items: [HistoryItemDecorator] = []
      for index in 0...10 {
        items.append(history.add(historyItem(String(index))))
      }
      Defaults[.size] = 5
      history.add(historyItem("11"))

      #expect(history.items.count == 5)
      #expect(history.items.contains(items[10]))
      #expect(!history.items.contains(items[5]))
    }

    @Test("Re-adding bottom-most pinned item at full capacity")
    func readdingBottomMostPinnedItemAtFullCapacity() {
      // Regression test for a crash when re-copying (invoking) the bottom-most
      // pinned item while history is at full capacity and pins are sorted to the
      // bottom. The stale insert index used to trap with an out-of-bounds insert.
      // Issue link: https://github.com/p0deje/Maccy/issues/1466
      // `pinTo` is restored to its default value(.top) in `deinit`.
      Defaults[.pinTo] = .bottom

      // Pin an item; `history.togglePin` re-sorts `all`, so with `.bottom` the
      // pinned item ends up as the last element.
      let pinned = history.add(historyItem("pinned"))
      history.togglePin(pinned)

      // Fill unpinned history to full capacity.
      for index in 0..<Defaults[.size] {
        history.add(historyItem(String(index)))
      }

      #expect(history.items.last == pinned)

      // Re-copy the pinned item. It is detected as a duplicate, removed and
      // re-inserted while `limitHistorySize` trims an exceeding unpinned item.
      // Before the fix this inserted at a stale, out-of-bounds index and crashed.
      let readded = history.add(historyItem("pinned"))

      #expect(history.items.contains(readded))
      #expect(history.items.filter(\.isPinned).count == 1)
    }

    @Test("Removing")
    func removing() throws {
      let foo = history.add(historyItem("foo"))
      let bar = history.add(historyItem("bar"))
      history.delete(foo)
      #expect(history.items.toArray() == [bar])
      try assertStorageCounts(items: 1, contents: 1)
    }

    @Test("Cleaning up orphaned contents")
    func cleaningUpOrphanedContents() throws {
      let live = history.add(historyItem("live"))
      let liveContent = live.item.contents[0]
      for value in ["orphan-1", "orphan-2"] {
        Storage.shared.context.insert(HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value.data(using: .utf8)
        ))
      }
      try Storage.shared.context.save()

      #expect(try Storage.shared.cleanupOrphanedContents() == 2)
      #expect(try Storage.shared.cleanupOrphanedContents() == 0)
      #expect(live.item.contents == [liveContent])
      try assertStorageCounts(items: 1, contents: 1)
    }

    @Test("Removing unpersistable contents")
    func removingUnpersistableContents() throws {
      let live = history.add(historyItem("live"))
      live.item.contents.append(HistoryItemContent(
        type: NSPasteboard.PasteboardType.safariWebArchve.rawValue,
        value: Data(repeating: 0x61, count: 1024)
      ))
      try Storage.shared.context.save()

      #expect(try Storage.shared.removeUnpersistableContents() == 1)
      #expect(try Storage.shared.removeUnpersistableContents() == 0)
      #expect(live.item.contents.map(\.type) == [NSPasteboard.PasteboardType.string.rawValue])
      try assertStorageCounts(items: 1, contents: 1)
    }

    @Test("Compacting storage scrubs deleted entries and reclaims disk space")
    func compactingStorageScrubsDeletedEntries() throws {
      let tempDir = try makeTempStoreDirectory(prefix: "maccy-compact")
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let storeURL = tempDir.appending(path: "Storage.sqlite")
      let storage = Storage(url: storeURL, isStoredInMemoryOnly: false)
      let secret = "maccy-leak-test-1603"
      let padding = Data(repeating: 0x41, count: 1_024 * 1_024)

      insertItem("live-entry", payload: Data("live-entry".utf8), into: storage.context)
      for index in 0..<5 {
        var payload = Data("\(secret)-\(index)-".utf8)
        payload.append(padding)
        insertItem("evicted-\(index)", payload: payload, into: storage.context)
      }
      try storage.context.save()

      try deleteItems(where: { $0.title != "live-entry" }, from: storage.context)

      let sizeBefore = try fileSize(at: storeURL)
      #expect(Storage.freePageCount(at: storeURL) > 0)
      #expect(storeFiles(in: tempDir, contain: secret))

      #expect(storage.compact())

      let sizeAfter = try fileSize(at: storeURL)
      #expect(Storage.freePageCount(at: storeURL) == 0)
      #expect(sizeAfter < sizeBefore / 2)
      #expect(!storeFiles(in: tempDir, contain: secret))
      #expect(storage.size == ByteCountFormatter().string(fromByteCount: sizeAfter))

      // Verify the live ModelContext remains usable after live compaction.
      let surviving = try storage.context.fetch(FetchDescriptor<HistoryItem>())
      #expect(surviving.count == 1)
      #expect(surviving.first?.text == "live-entry")

      insertItem("after-compact", payload: Data("after-compact".utf8), into: storage.context)
      try storage.context.save()
      #expect(try storage.context.fetchCount(FetchDescriptor<HistoryItem>()) == 2)
    }

    @Test("Compacting on launch reclaims pre-existing free pages")
    func compactingOnLaunchReclaimsFreePages() throws {
      let tempDir = try makeTempStoreDirectory(prefix: "maccy-launch")
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let storeURL = tempDir.appending(path: "Storage.sqlite")
      let secret = "maccy-launch-scrub-1603"
      let padding = Data(repeating: 0x42, count: 1_024 * 1_024)

      do {
        let initial = Storage(url: storeURL, isStoredInMemoryOnly: false)
        for index in 0..<5 {
          var payload = Data("\(secret)-\(index)-".utf8)
          payload.append(padding)
          insertItem("evicted-\(index)", payload: payload, into: initial.context)
        }
        try initial.context.save()
        try deleteItems(where: { _ in true }, from: initial.context)
      }

      #expect(Storage.freePageCount(at: storeURL) > 0)

      let reopened = Storage(url: storeURL, isStoredInMemoryOnly: false)
      #expect(Storage.freePageCount(at: storeURL) == 0)
      #expect(!storeFiles(in: tempDir, contain: secret))
      #expect(try reopened.context.fetchCount(FetchDescriptor<HistoryItem>()) == 0)
    }

    @Test("CompactIfNeeded skips clean store and scrubs after small-entry deletion")
    func compactIfNeededTracksSmallDeletions() throws {
      let tempDir = try makeTempStoreDirectory(prefix: "maccy-small")
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let storeURL = tempDir.appending(path: "Storage.sqlite")
      let storage = Storage(url: storeURL, isStoredInMemoryOnly: false)
      let secret = "maccy-small-secret-1603"

      insertItem("kept", payload: Data("kept".utf8), into: storage.context)
      insertItem("deleted", payload: Data(secret.utf8), into: storage.context)
      try storage.context.save()

      #expect(!storage.compactIfNeeded())

      try deleteItems(where: { $0.title == "deleted" }, from: storage.context)
      storage.markNeedsCompaction()

      #expect(storage.compactIfNeeded())
      #expect(!storeFiles(in: tempDir, contain: secret))
      #expect(!storage.compactIfNeeded())
    }

    @Test("Compaction reports failure and retains needsCompaction when WAL is busy")
    func compactionRetainsFlagWhenWALIsBusy() throws {
      let tempDir = try makeTempStoreDirectory(prefix: "maccy-busy")
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let storeURL = tempDir.appending(path: "Storage.sqlite")
      let storage = Storage(url: storeURL, isStoredInMemoryOnly: false)
      let secret = "maccy-busy-wal-1603"
      let padding = Data(repeating: 0x43, count: 1_024 * 1_024)

      insertItem("live-entry", payload: Data("live-entry".utf8), into: storage.context)
      var payload = Data("\(secret)-".utf8)
      payload.append(padding)
      insertItem("deleted-secret", payload: payload, into: storage.context)
      try storage.context.save()

      // Hold an open read transaction on a second connection so WAL truncation
      // hits SQLITE_BUSY while SwiftData's container remains open.
      var reader: OpaquePointer?
      #expect(sqlite3_open_v2(storeURL.path, &reader, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
      defer {
        if let reader {
          _ = sqlite3_exec(reader, "ROLLBACK;", nil, nil, nil)
          sqlite3_close(reader)
        }
      }
      #expect(sqlite3_exec(reader, "BEGIN;", nil, nil, nil) == SQLITE_OK)
      var statement: OpaquePointer?
      #expect(sqlite3_prepare_v2(reader, "SELECT count(*) FROM sqlite_master;", -1, &statement, nil) == SQLITE_OK)
      #expect(sqlite3_step(statement) == SQLITE_ROW)
      sqlite3_finalize(statement)

      try deleteItems(where: { $0.title == "deleted-secret" }, from: storage.context)
      storage.markNeedsCompaction()

      #expect(!storage.compact(busyTimeoutMs: 100))
      #expect(storage.needsCompaction)
      #expect(storeFiles(in: tempDir, contain: secret))

      // Releasing the reader allows the retry to truncate the WAL and scrub data.
      _ = sqlite3_exec(reader, "COMMIT;", nil, nil, nil)
      sqlite3_close(reader)
      reader = nil

      #expect(storage.compactIfNeeded(busyTimeoutMs: 1_000))
      #expect(!storage.needsCompaction)
      #expect(Storage.freePageCount(at: storeURL) == 0)
      #expect(!storeFiles(in: tempDir, contain: secret))
      #expect(!storage.compactIfNeeded(busyTimeoutMs: 1_000))
    }

    @Test("Scheduled compaction scrubs deleted entries off the main thread")
    func scheduledCompactionScrubsInBackground() async throws {
      let tempDir = try makeTempStoreDirectory(prefix: "maccy-bg")
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let storeURL = tempDir.appending(path: "Storage.sqlite")
      let storage = Storage(url: storeURL, isStoredInMemoryOnly: false)
      let secret = "maccy-bg-compact-1603"
      let padding = Data(repeating: 0x44, count: 1_024 * 1_024)

      insertItem("live-entry", payload: Data("live-entry".utf8), into: storage.context)
      for index in 0..<5 {
        var payload = Data("\(secret)-\(index)-".utf8)
        payload.append(padding)
        insertItem("evicted-\(index)", payload: payload, into: storage.context)
      }
      try storage.context.save()

      try deleteItems(where: { $0.title != "live-entry" }, from: storage.context)
      storage.scheduleCompaction()
      await storage.waitForPendingCompaction()

      #expect(!storage.needsCompaction)
      #expect(Storage.freePageCount(at: storeURL) == 0)
      #expect(!storeFiles(in: tempDir, contain: secret))
      #expect(!storage.compactIfNeeded())
    }

    @Test("Auto-compaction threshold avoids excessive write amplification")
    func autoCompactionThresholdChecksRatioAndCap() {
      #expect(!Storage.shouldAutoCompact(freePages: 1_000, totalPages: 1_500))
      #expect(!Storage.shouldAutoCompact(freePages: 2_500, totalPages: 130_000))
      #expect(Storage.shouldAutoCompact(freePages: 2_500, totalPages: 3_000))
      #expect(Storage.shouldAutoCompact(freePages: 16_384, totalPages: 200_000))
    }

    private func makeTempStoreDirectory(prefix: String) throws -> URL {
      let tempDir = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      return tempDir
    }

    private func insertItem(_ title: String, payload: Data, into context: ModelContext) {
      let item = HistoryItem()
      context.insert(item)
      item.contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: payload
        )
      ]
      item.title = title
    }

    private func deleteItems(where predicate: (HistoryItem) -> Bool, from context: ModelContext) throws {
      let allItems = try context.fetch(FetchDescriptor<HistoryItem>())
      for item in allItems where predicate(item) {
        item.contents.forEach(context.delete)
        context.delete(item)
      }
      context.processPendingChanges()
      try context.save()
    }

    private func fileSize(at url: URL) throws -> Int64 {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      return attributes[.size] as? Int64 ?? 0
    }

    private func storeFiles(in directory: URL, contain needle: String) -> Bool {
      let needleData = Data(needle.utf8)
      return ["Storage.sqlite", "Storage.sqlite-wal", "Storage.sqlite-shm"].contains { name in
        let fileURL = directory.appending(path: name)
        guard let data = try? Data(contentsOf: fileURL) else {
          return false
        }
        return data.range(of: needleData) != nil
      }
    }

    private func assertStorageCounts(
      items: Int,
      contents: Int,
      orphaned: Int = 0,
      fileID: String = #fileID,
      filePath: String = #filePath,
      line: Int = #line,
      column: Int = #column
    ) throws {
      let sourceLocation = SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
      let context = Storage.shared.context
      context.processPendingChanges()
      try context.save()
      #expect(
        try context.fetchCount(FetchDescriptor<HistoryItem>()) == items,
        sourceLocation: sourceLocation
      )
      #expect(
        try context.fetchCount(FetchDescriptor<HistoryItemContent>()) == contents,
        sourceLocation: sourceLocation
      )
      #expect(
        try context.fetchCount(FetchDescriptor<HistoryItemContent>(
          predicate: #Predicate { $0.item == nil }
        )) == orphaned,
        sourceLocation: sourceLocation
      )
    }

    private func historyItem(_ value: String, persisted: Bool = true) -> HistoryItem {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value.data(using: .utf8)
        )
      ]
      let item = HistoryItem()
      if persisted {
        Storage.shared.context.insert(item)
      }
      item.contents = contents
      item.numberOfCopies = 1
      item.title = item.generateTitle()

      return item
    }
  }
}
