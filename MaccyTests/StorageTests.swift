import AppKit
import Defaults
import SQLite3
import SwiftData
import Testing
@testable import Maccy

/// Models as they were before `HistoryItemPayload` was introduced.
private enum LegacySchema {
  @Model
  class HistoryItem {
    var application: String?
    var firstCopiedAt: Date = Date.now
    var lastCopiedAt: Date = Date.now
    var numberOfCopies: Int = 1
    var pin: String?
    var title = ""

    @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
    var contents: [HistoryItemContent] = []

    init(title: String, pin: String?, contents: [HistoryItemContent]) {
      self.title = title
      self.pin = pin
      self.contents = contents
    }
  }

  @Model
  class HistoryItemContent {
    var type: String = ""
    var value: Data?
    @Relationship var item: HistoryItem?

    init(type: String, value: Data?) {
      self.type = type
      self.value = value
    }
  }
}

extension SharedStateTests {
  @MainActor
  final class StorageTests {
    private static let png = NSPasteboard.PasteboardType.png.rawValue
    private static let tiff = NSPasteboard.PasteboardType.tiff.rawValue
    private static let string = NSPasteboard.PasteboardType.string.rawValue

    let savedSize = Defaults[.size]
    let directory = FileManager.default.temporaryDirectory.appending(path: "MaccyStorageTests-\(UUID())")
    var url: URL { directory.appending(path: "Storage.sqlite") }

    init() throws {
      History.shared.clearAll()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
      Defaults[.size] = savedSize
      try? FileManager.default.removeItem(at: directory)
    }

    @Test("Legacy contents are moved to payloads")
    func legacyContents() throws {
      try createLegacyStorage()

      for _ in 1...2 {
        let storage = Storage(ModelConfiguration(url: url))
        try expectMigrated(storage)
        #expect(try storage.context.fetchCount(HistoryItemContent.legacy) == 0)
        #expect(try payloadsCount(storage) == 2)
      }
    }

    @Test("Failed migration keeps legacy contents and resumes")
    func failedMigration() throws {
      try createLegacyStorage()
      // Update the schema only, then let a single payload in. The error comes from an integer
      // overflow, because Core Data takes the ones from `RAISE` for conflicts and keeps retrying.
      _ = try ModelContainer(
        for: HistoryItem.self, HistoryItemPayload.self, configurations: ModelConfiguration(url: url)
      )
      try execute("""
        CREATE TRIGGER fail BEFORE INSERT ON ZHISTORYITEMPAYLOAD
        WHEN (SELECT COUNT(*) FROM ZHISTORYITEMPAYLOAD) > 0
        BEGIN SELECT abs(-9223372036854775807 - 1); END
        """)

      let failed = Storage(ModelConfiguration(url: url))
      #expect(try payloadsCount(failed) == 1)
      #expect(try failed.context.fetchCount(HistoryItemContent.legacy) > 0)
      try expectMigrated(failed)
      // Copying the image again has to be recognized as a duplicate, not added next to it.
      let image = try #require(failed.context.fetch(FetchDescriptor<HistoryItem>()).first { $0.title == "image" })
      #expect(image.supersedes(historyItem([(Self.png, bytes(1)), (Self.tiff, bytes(2))])))
      #expect(!image.supersedes(historyItem([(Self.png, bytes(3)), (Self.tiff, bytes(3))])))

      try execute("DROP TRIGGER fail")
      let resumed = Storage(ModelConfiguration(url: url))
      #expect(try payloadsCount(resumed) == 2)
      #expect(try resumed.context.fetchCount(HistoryItemContent.legacy) == 0)
      try expectMigrated(resumed)
    }

    @Test("Every format of an image keeps its original bytes")
    func imageFormats() throws {
      let png = bytes(1), tiff = bytes(2)
      let item = History.shared.add(historyItem([(Self.png, png), (Self.tiff, tiff), (Self.string, Data("foo".utf8))]))

      #expect(try payloadsCount() == 2)
      #expect(item.item.contents.filter { $0.payloadDigest != nil }.count == 2)
      #expect(value(of: item, Self.png) == png)
      #expect(value(of: item, Self.tiff) == tiff)
      #expect(item.item.text == "foo")
    }

    @Test("Duplicates share a payload until the last one is deleted")
    func duplicates() throws {
      let image = bytes(1)
      let first = History.shared.add(historyItem([(Self.png, image)]))
      History.shared.togglePin(first)
      let merged = History.shared.add(historyItem([(Self.png, image)]))
      Storage.shared.removeUnusedPayloads()

      #expect(History.shared.items.toArray() == [merged])
      #expect(merged.isPinned)
      #expect(merged.item.numberOfCopies == 2)
      #expect(try payloadsCount() == 1)
      #expect(value(of: merged, Self.png) == image)

      // Same bytes, but in a different format, so not a duplicate.
      let other = History.shared.add(historyItem([(Self.tiff, image)]))
      #expect(try payloadsCount() == 1)
      History.shared.delete(merged)
      Storage.shared.removeUnusedPayloads()
      #expect(value(of: other, Self.tiff) == image)

      History.shared.delete(other)
      Storage.shared.removeUnusedPayloads()
      #expect(try payloadsCount() == 0)
    }

    @Test("Exceeding items are deleted with their payloads")
    func exceedingItems() async throws {
      Defaults[.size] = 3
      let pinned = History.shared.add(historyItem([(Self.png, bytes(0))]))
      History.shared.togglePin(pinned)
      for index in 1...8 {
        History.shared.add(historyItem([(Self.png, bytes(UInt8(index)))]))
      }

      // Unused payloads are removed without an explicit call.
      for _ in 0..<100 where try payloadsCount() != 4 {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(try payloadsCount() == 4)
      #expect(try Storage.shared.context.fetchCount(FetchDescriptor<HistoryItemContent>()) == 4)
      #expect(History.shared.items.count == 4)
      #expect(value(of: pinned, Self.png) == bytes(0))

      // The application might quit right after clearing, so it doesn't wait.
      History.shared.clear()
      #expect(try payloadsCount() == 1)
      #expect(value(of: pinned, Self.png) == bytes(0))
      History.shared.clearAll()
      #expect(try payloadsCount() == 0)
    }

    private func bytes(_ seed: UInt8) -> Data {
      Data(repeating: seed, count: HistoryItemContent.maxInlineSize + 1)
    }

    private func historyItem(_ contents: [(String, Data)]) -> HistoryItem {
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents.map { HistoryItemContent(type: $0.0, value: $0.1) }
      return item
    }

    private func value(of item: HistoryItemDecorator, _ type: String) -> Data? {
      item.item.contents.first { $0.type == type }?.value
    }

    private func payloadsCount(_ storage: Storage = .shared) throws -> Int {
      try ModelContext(storage.container).fetchCount(FetchDescriptor<HistoryItemPayload>())
    }

    private func createLegacyStorage() throws {
      let container = try ModelContainer(
        for: LegacySchema.HistoryItem.self, configurations: ModelConfiguration(url: url)
      )
      let context = ModelContext(container)
      context.insert(LegacySchema.HistoryItem(title: "image", pin: "b", contents: [
        .init(type: Self.png, value: bytes(1)),
        .init(type: Self.tiff, value: bytes(2))
      ]))
      context.insert(LegacySchema.HistoryItem(title: "text", pin: nil, contents: [
        .init(type: Self.string, value: Data("text".utf8)),
        .init(type: Self.png, value: nil)
      ]))
      try context.save()
    }

    private func expectMigrated(_ storage: Storage) throws {
      let items = try storage.context.fetch(FetchDescriptor<HistoryItem>(sortBy: [SortDescriptor(\.title)]))
      #expect(items.map(\.title) == ["image", "text"])
      #expect(items.map(\.pin) == ["b", nil])
      let values = items.map { item in
        Dictionary(uniqueKeysWithValues: item.contents.map { ($0.type, $0.value) })
      }
      #expect(values == [[Self.png: bytes(1), Self.tiff: bytes(2)], [Self.string: Data("text".utf8), Self.png: nil]])
    }

    private func execute(_ sql: String) throws {
      var database: OpaquePointer?
      defer { sqlite3_close(database) }
      try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
      try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }
  }
}
