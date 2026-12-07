import Foundation
import SwiftData

@Model
class HistoryItemContent {
  var type: String = ""

  // Keep the original schema name so existing stores can be migrated without dropping their data.
  @Attribute(originalName: "value") private var inlineValue: Data?
  private(set) var payloadKey: String?
  private(set) var payloadSize: Int = 0

  @Relationship
  var item: HistoryItem?

  var value: Data? {
    get {
      do { return try readValue() } catch {
        NSLog("Cannot read clipboard payload: %@", String(describing: error))
        return nil
      }
    }
    set {
      inlineValue = newValue
      payloadKey = nil
      payloadSize = newValue?.count ?? 0
      // Keep inline data on write failure. Never discard the only copy.
      do { try externalize() } catch {
        NSLog("Cannot persist clipboard payload: %@", String(describing: error))
      }
    }
  }

  var hasValue: Bool { payloadKey != nil || inlineValue != nil }
  var fingerprint: String? { payloadKey ?? inlineValue.map(PayloadStore.digest) }

  init(type: String, value: Data? = nil) {
    self.type = type
    self.inlineValue = value
    self.payloadSize = value?.count ?? 0
    do { try externalize() } catch {
      NSLog("Cannot persist clipboard payload: %@", String(describing: error))
    }
  }

  func readValue() throws -> Data? {
    if let inlineValue { return inlineValue }
    guard let payloadKey else { return nil }
    return try PayloadStore.shared.read(payloadKey)
  }

  /// Prefers the payload file; falls back to the inline bytes retained when a payload write failed,
  /// so a failed write hides nothing that is still readable.
  var payloadSource: ImageDecoder.Source? {
    if let payloadKey, let url = try? PayloadStore.shared.url(for: payloadKey) { return .file(url) }
    return inlineValue.map { .data($0) }
  }

  var payloadURL: URL? {
    payloadKey.flatMap { try? PayloadStore.shared.url(for: $0) }
  }

  /// Write the inline bytes to the payload store, then release them from the SwiftData object graph.
  func externalize() throws {
    guard let data = inlineValue else { return }
    let key = try PayloadStore.shared.write(data)
    payloadKey = key
    payloadSize = data.count
    inlineValue = nil
  }

  static func externalizeLegacyPayloads(in container: ModelContainer, batchSize: Int = 50) throws {
    while try autoreleasepool(invoking: { () throws -> Bool in
      let context = ModelContext(container)
      context.autosaveEnabled = false
      var descriptor = FetchDescriptor(predicate: legacyPredicate)
      descriptor.fetchLimit = batchSize
      let contents = try context.fetch(descriptor)
      guard !contents.isEmpty else { return false }
      for content in contents {
        try content.externalize()
      }
      try context.save()
      return contents.count == batchSize
    }) {}
  }

  static var legacyPredicate: Predicate<HistoryItemContent> {
    #Predicate { $0.inlineValue != nil }
  }
}
