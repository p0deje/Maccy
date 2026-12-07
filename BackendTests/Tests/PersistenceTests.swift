import Foundation
import SwiftData
import Testing
@testable import MaccyBackend

@Suite(.serialized)
@MainActor
struct PersistenceTests {
  @Test func keepsEmptyDistinctFromNil() throws {
    let nilContent = HistoryItemContent(type: "text", value: nil)
    let emptyContent = HistoryItemContent(type: "text", value: Data())
    #expect(nilContent.fingerprint == nil)
    #expect(emptyContent.fingerprint != nil)
    #expect(try emptyContent.readValue() == Data())
  }

  @Test func contentIsDiskBackedAcrossReopen() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let config = ModelConfiguration(url: root.appending(path: "test.sqlite"))
    let bytes = Data(repeating: 0x66, count: 4_000_000)
    try autoreleasepool {
      let container = try ModelContainer(for: HistoryItem.self, configurations: config)
      let context = ModelContext(container)
      let item = HistoryItem()
      item.contents = [HistoryItemContent(type: "image", value: bytes)]
      context.insert(item)
      try context.save()
      #expect(try context.fetchCount(FetchDescriptor(predicate: HistoryItemContent.legacyPredicate)) == 0)
      #expect(item.contents.first?.payloadSize == bytes.count)
    }
    let container = try ModelContainer(for: HistoryItem.self, configurations: config)
    let context = ModelContext(container)
    let content = try #require(context.fetch(FetchDescriptor<HistoryItemContent>()).first)
    #expect(try content.readValue() == bytes)
    content.value = Data("edited".utf8)
    try context.save()
    #expect(try content.readValue() == Data("edited".utf8))
  }

  @Test func migratesLegacySnapshotWithoutChangingOriginal() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appending(path: "original.sqlite")
    let destination = root.appending(path: "migrated.sqlite")
    let bytes = Data(repeating: 0x72, count: 4_000_000)
    try autoreleasepool {
      let container = try ModelContainer(for: LegacySchema.HistoryItem.self,
        configurations: ModelConfiguration(url: original))
      let context = ModelContext(container)
      let item = LegacySchema.HistoryItem()
      item.title = "preserve this alias"
      item.contents = [LegacySchema.HistoryItemContent(type: "image", value: bytes)]
      context.insert(item)
      try context.save()
    }
    try DatabaseSnapshot.copy(from: original, to: destination)
    try autoreleasepool {
      let container = try ModelContainer(for: HistoryItem.self,
        configurations: ModelConfiguration(url: destination))
      try HistoryItemContent.externalizeLegacyPayloads(in: container)
      // A second run is a no-op; interrupted migration resumes from remaining inline values.
      try HistoryItemContent.externalizeLegacyPayloads(in: container)
      let context = ModelContext(container)
      #expect(try context.fetchCount(FetchDescriptor(predicate: HistoryItemContent.legacyPredicate)) == 0)
      let item = try #require(context.fetch(FetchDescriptor<HistoryItem>()).first)
      #expect(item.title == "preserve this alias")
      #expect(try item.contents.first?.readValue() == bytes)
      #expect(item.contents.first?.payloadKey != nil)
    }
    let oldContainer = try ModelContainer(for: LegacySchema.HistoryItem.self,
      configurations: ModelConfiguration(url: original))
    let oldContext = ModelContext(oldContainer)
    #expect(try oldContext.fetch(FetchDescriptor<LegacySchema.HistoryItemContent>()).first?.value == bytes)
  }
}
