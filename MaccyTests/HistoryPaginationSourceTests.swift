import AppKit
import Defaults
import SwiftData
import Testing
@testable import Maccy

extension SharedStateTests {
  /// Exercises the SwiftData-backed pagination source against the in-memory
  /// test store, with the item mix of a real history: text, images, and pins.
  @MainActor
  final class HistoryPaginationSourceTests {
    let savedSortBy = Defaults[.sortBy]
    let savedIgnoreEvents = Defaults[.ignoreEvents]
    let source = HistoryPaginationSource()

    // A valid 1x1 transparent PNG.
    static let pngData = Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    )

    init() throws {
      Defaults[.sortBy] = .lastCopiedAt
      // Clipboard polling started by other suites keeps inserting captured
      // items into the shared store, which shifts the positions these tests
      // assert on. Ignore clipboard events while this suite runs.
      Defaults[.ignoreEvents] = true
      try Self.clearStore()
    }

    deinit {
      Defaults[.sortBy] = savedSortBy
      Defaults[.ignoreEvents] = savedIgnoreEvents
    }

    @Test("Counts only unpinned items")
    func countsOnlyUnpinnedItems() throws {
      for index in 0..<20 {
        insertItem(title: "item \(index)", ago: TimeInterval(index))
      }
      insertItem(title: "pinned", ago: 100, pin: "a")

      #expect(try source.count() == 20)
    }

    @Test("Fetch returns pages in sort order")
    func fetchReturnsPagesInSortOrder() throws {
      for index in 0..<250 {
        insertItem(title: "item \(index)", ago: TimeInterval(index * 60))
      }
      #expect(try source.count() == 250)

      let firstPage = try source.fetch(offset: 0, limit: 100)
      #expect(firstPage.count == 100)
      #expect(firstPage.first?.title == "item 0")
      #expect(firstPage.last?.title == "item 99")

      let lastPage = try source.fetch(offset: 200, limit: 100)
      #expect(lastPage.count == 50)
      #expect(lastPage.last?.title == "item 249")
    }

    /// Regression test: paging must not rely on SwiftData's `fetchOffset`,
    /// which can be ignored and then returns the first rows for every page.
    @Test("Consecutive pages do not repeat")
    func consecutivePagesDoNotRepeat() throws {
      for index in 0..<250 {
        insertItem(title: "item \(index)", ago: TimeInterval(index * 60))
      }
      _ = try source.count()

      let firstPage = try source.fetch(offset: 0, limit: 100)
      let secondPage = try source.fetch(offset: 100, limit: 100)
      #expect(secondPage.first?.title == "item 100")
      #expect(secondPage.last?.title == "item 199")
      #expect(Set(firstPage.map(\.id)).isDisjoint(with: secondPage.map(\.id)))
    }

    @Test("Fetch excludes pinned items")
    func fetchExcludesPinnedItems() throws {
      for index in 0..<10 {
        insertItem(title: "item \(index)", ago: TimeInterval(index * 60))
      }
      insertItem(title: "pinned", ago: 150, pin: "a")
      #expect(try source.count() == 10)

      let page = try source.fetch(offset: 0, limit: 100)
      #expect(page.count == 10)
      #expect(!page.contains { $0.title == "pinned" })
    }

    @Test("Tall row indices for image items")
    func tallRowIndicesForImageItems() throws {
      for index in 0..<30 {
        insertItem(title: "item \(index)", ago: TimeInterval(index * 60), image: index == 5 || index == 17)
      }
      _ = try source.count()

      #expect(try source.tallRowIndices() == [5, 17])
    }

    @Test("Tall row indices without images")
    func tallRowIndicesWithoutImages() throws {
      for index in 0..<10 {
        insertItem(title: "item \(index)", ago: TimeInterval(index * 60))
      }
      _ = try source.count()

      #expect(try source.tallRowIndices() == [])
    }

    @Test("Snapshot is kept until invalidated")
    func snapshotIsKeptUntilInvalidated() throws {
      for index in 0..<10 {
        insertItem(title: "item \(index)", ago: TimeInterval(index * 60))
      }
      #expect(try source.count() == 10)

      insertItem(title: "unseen", ago: 0)
      #expect(try source.count() == 10)

      source.invalidate()
      #expect(try source.count() == 11)
    }

    @Test("Insert keeps sort order")
    func insertKeepsSortOrder() throws {
      Defaults[.sortBy] = .numberOfCopies
      for index in 0..<10 {
        let item = insertItem(title: "item \(index)", ago: 0)
        item.numberOfCopies = 10 - index
      }
      _ = try source.count()

      let item = insertItem(title: "new", ago: 0, image: true)
      item.numberOfCopies = 5
      let decorator = HistoryItemDecorator(item)
      source.insert(decorator)

      let page = try source.fetch(offset: 0, limit: 100)
      #expect(page.map(\.title) == [
        "item 0", "item 1", "item 2", "item 3", "item 4", "new",
        "item 5", "item 6", "item 7", "item 8", "item 9"
      ])
      #expect(page[5] === decorator)
      #expect(try source.tallRowIndices() == [5])
    }

    @Test("Remove drops item")
    func removeDropsItem() throws {
      let items = (0..<10).map { insertItem(title: "item \($0)", ago: TimeInterval($0 * 60)) }
      _ = try source.count()

      source.remove(items[3])

      #expect(try source.count() == 9)
      let page = try source.fetch(offset: 0, limit: 100)
      #expect(!page.contains { $0.title == "item 3" })
    }

    @Test("Items where stops at limit")
    func itemsWhereStopsAtLimit() throws {
      for index in 0..<10 {
        insertItem(
          title: index.isMultiple(of: 2) ? "even \(index)" : "odd \(index)",
          ago: TimeInterval(index * 60)
        )
      }

      let matches = try source.items(where: { $0.title.hasPrefix("even") }, limit: 3)

      #expect(matches.map(\.title) == ["even 0", "even 2", "even 4"])
    }

    @Test("Manager loads large history")
    func managerLoadsLargeHistory() throws {
      for index in 0..<650 {
        insertItem(title: "item \(index)", ago: TimeInterval(index * 60), image: index % 100 == 7)
      }
      insertItem(title: "pinned", ago: 30, pin: "a")

      let manager = PaginationManager(source: source)
      try manager.load()

      #expect(manager.totalCount == 650)
      #expect(manager.loadedRange == 0..<200)
      #expect(manager.loadedItems.first?.title == "item 0")
      #expect(manager.tallRowIndices == [7, 107, 207, 307, 407, 507, 607])

      try manager.ensureRowsLoaded(600..<650)
      // Rows 600..<650 need page 6; with one page of lookahead the window
      // covers pages 5-6, i.e. rows 500..<650.
      #expect(manager.loadedRange == 500..<650)
      #expect(manager.loadedItems.last?.title == "item 649")
    }

    /// Delete row by row: the batch `delete(model:)` can fail on items with
    /// relationships left behind by other suites.
    private static func clearStore() throws {
      let context = Storage.shared.context
      try context.fetch(FetchDescriptor<HistoryItem>()).forEach(context.delete)
      try context.fetch(FetchDescriptor<HistoryItemContent>()).forEach(context.delete)
      context.processPendingChanges()
      try context.save()
    }

    @discardableResult
    private func insertItem(
      title: String, ago: TimeInterval, pin: String? = nil, image: Bool = false
    ) -> HistoryItem {
      let content = image
        ? HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Self.pngData)
        : HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: title.data(using: .utf8))

      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = [content]
      item.numberOfCopies = 1
      item.title = title
      item.pin = pin
      item.firstCopiedAt = Date(timeIntervalSinceNow: -ago)
      item.lastCopiedAt = Date(timeIntervalSinceNow: -ago)
      return item
    }
  }
}
