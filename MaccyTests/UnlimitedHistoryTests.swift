import AppKit
import Defaults
import Sauce
import SwiftData
import Testing
@testable import Maccy

extension SharedStateTests {
  /// Exercises `History` in unlimited mode, where only a window of the
  /// unpinned items is loaded and the rest stays in storage.
  @MainActor
  final class UnlimitedHistoryTests {
    let savedIgnoreEvents = Defaults[.ignoreEvents]
    let savedSearchMode = Defaults[.searchMode]
    let savedSortBy = Defaults[.sortBy]
    let savedUnlimited = Defaults[.isUnlimitedHistory]
    let history = History.shared

    // A valid 1x1 transparent PNG.
    static let pngData = Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    )

    init() async throws {
      // Clipboard polling started by other suites would insert captured items.
      Defaults[.ignoreEvents] = true
      Defaults[.searchMode] = .exact
      Defaults[.sortBy] = .lastCopiedAt
      Defaults[.isUnlimitedHistory] = true
      history.searchQuery = ""
      history.clearAll()
      try Self.clearStore()
      try await history.load()
    }

    deinit {
      Defaults[.ignoreEvents] = savedIgnoreEvents
      Defaults[.searchMode] = savedSearchMode
      Defaults[.sortBy] = savedSortBy
      Defaults[.isUnlimitedHistory] = savedUnlimited
    }

    @Test("Load pages unpinned items")
    func loadPagesUnpinnedItems() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 250)
      storeItem(title: "pinned", ago: 30, pin: "a")
      try await history.load()

      #expect(history.unpinnedTotalCount == 250)
      #expect(history.totalCount == 251)
      #expect(history.unpinnedItems.count == 200)
      #expect(history.pinnedItems.map(\.title) == ["pinned"])
    }

    @Test("Adding puts new item first")
    func addingPutsNewItemFirst() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 250)

      let added = history.add(newItem("new"))

      #expect(history.unpinnedTotalCount == 251)
      #expect(history.unpinnedItems.first === added)
      #expect(history.unpinnedItems[1].title == "item 0")
    }

    @Test("Adding duplicate of unloaded item merges it")
    func addingDuplicateOfUnloadedItemMergesIt() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 250)
      #expect(!history.unpinnedItems.contains { $0.title == "item 240" })

      let merged = history.add(newItem("item 240"))

      #expect(history.unpinnedTotalCount == 250)
      #expect(history.unpinnedItems.first === merged)
      #expect(merged.item.numberOfCopies == 2)
      let stored = try Storage.shared.context.fetch(
        FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.title == "item 240" })
      )
      #expect(stored.count == 1)
    }

    @Test("Deleting removes item from store")
    func deletingRemovesItemFromStore() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 250)

      history.delete(history.unpinnedItems.first)

      #expect(history.unpinnedTotalCount == 249)
      #expect(history.unpinnedItems.first?.title == "item 1")
    }

    @Test("Pinning moves item between pins and pages")
    func pinningMovesItemBetweenPinsAndPages() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 250)
      let item = try #require(history.unpinnedItems.first)

      history.togglePin(item)
      #expect(item.isPinned)
      #expect(history.unpinnedTotalCount == 249)
      #expect(history.pinnedItems.contains(item))
      #expect(!history.unpinnedItems.contains(item))

      history.togglePin(item)
      #expect(item.isUnpinned)
      #expect(history.unpinnedTotalCount == 250)
      #expect(history.unpinnedItems.first === item)
    }

    @Test("Search covers unloaded items")
    func searchCoversUnloadedItems() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 250)

      try await search("item 245")

      #expect(history.unpinnedItems.map(\.title) == ["item 245"])
    }

    @Test("Search results are limited")
    func searchResultsAreLimited() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 1_050)

      try await search("item")

      #expect(history.unpinnedItems.count == 1_000)
      #expect(history.unpinnedItems.first?.title == "item 0")
    }

    @Test("Numeric shortcuts only while window is at top")
    func numericShortcutsOnlyWhileWindowIsAtTop() async throws {
      defer { cleanUp() }
      let firstKey = Key(character: "1", virtualKeyCode: nil)
      try await loadHistory(count: 450)
      #expect(history.unpinnedItems.first?.shortcuts.first?.key == firstKey)

      history.ensureLoaded(rows: 300..<310)
      #expect(history.loadedRange == 200..<450)
      #expect(history.unpinnedItems.allSatisfy { $0.shortcuts.isEmpty })

      history.ensureLoaded(rows: 0..<10)
      #expect(history.unpinnedItems.first?.shortcuts.first?.key == firstKey)
    }

    @Test("Items deleted by limit counts only unpinned items")
    func itemsDeletedByLimitCountsOnlyUnpinnedItems() async throws {
      defer { cleanUp() }
      try await loadHistory(count: 250)
      storeItem(title: "pinned", ago: 30, pin: "a")
      try await history.load()

      #expect(history.itemsDeletedByLimit(200) == 50)
      #expect(history.itemsDeletedByLimit(250) == 0)
      #expect(history.itemsDeletedByLimit(999) == 0)
    }

    @Test("Image rows are tall")
    func imageRowsAreTall() async throws {
      defer { cleanUp() }
      for index in 0..<20 {
        storeItem(title: "item \(index)", ago: TimeInterval(index * 60), image: index == 5)
      }
      try await history.load()
      #expect(history.tallRowIndices == [5])

      history.add(newImageItem())

      #expect(history.tallRowIndices == [0, 6])
    }

    /// Runs at the end of each test, because `deinit` cannot call into the
    /// main actor. Later suites must not start with this suite's search query
    /// or its items.
    private func cleanUp() {
      history.searchQuery = ""
      history.clearAll()
      try? Self.clearStore()
    }

    /// Delete row by row: the batch delete in `clearAll` can fail on items
    /// with relationships left behind by other suites.
    private static func clearStore() throws {
      let context = Storage.shared.context
      try context.fetch(FetchDescriptor<HistoryItem>()).forEach(context.delete)
      try context.fetch(FetchDescriptor<HistoryItemContent>()).forEach(context.delete)
      context.processPendingChanges()
      try context.save()
    }

    private func loadHistory(count: Int) async throws {
      for index in 0..<count {
        storeItem(title: "item \(index)", ago: TimeInterval(index * 60))
      }
      try await history.load()
    }

    private func search(_ query: String) async throws {
      history.searchQuery = query
      // Search results are throttled.
      try await Task.sleep(for: .milliseconds(400))
    }

    @discardableResult
    private func storeItem(
      title: String, ago: TimeInterval, pin: String? = nil, image: Bool = false
    ) -> HistoryItem {
      let content = image
        ? HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Self.pngData)
        : HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: title.data(using: .utf8))

      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [content]
      item.title = title
      item.pin = pin
      item.firstCopiedAt = Date(timeIntervalSinceNow: -ago)
      item.lastCopiedAt = Date(timeIntervalSinceNow: -ago)
      try? Storage.shared.context.save()
      return item
    }

    private func newItem(_ value: String) -> HistoryItem {
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: value.data(using: .utf8))
      ]
      item.title = item.generateTitle()
      return item
    }

    private func newImageItem() -> HistoryItem {
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      // A different type than the stored image, so it is not merged as a duplicate.
      item.contents = [
        HistoryItemContent(type: NSPasteboard.PasteboardType.tiff.rawValue, value: Self.pngData)
      ]
      return item
    }
  }
}
