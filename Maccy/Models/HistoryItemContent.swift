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

  var payloadURL: URL? {
    payloadKey.flatMap { try? PayloadStore.shared.url(for: $0) }
  }

  /// Migrate legacy bytes one content at a time, then release them from the SwiftData object graph.
  func externalize() throws {
    guard let data = inlineValue else { return }
    let key = try PayloadStore.shared.write(data)
    payloadKey = key
    payloadSize = data.count
    inlineValue = nil
  }

  static func externalizeLegacyPayloads(in container: ModelContainer) throws {
    while try autoreleasepool(invoking: { () throws -> Bool in
      let context = ModelContext(container)
      context.autosaveEnabled = false
      var descriptor = FetchDescriptor(predicate: legacyPredicate)
      descriptor.fetchLimit = 1
      guard let content = try context.fetch(descriptor).first else { return false }
      try content.externalize()
      try context.save()
      return true
    }) {}
  }

  static var legacyPredicate: Predicate<HistoryItemContent> {
    #Predicate { $0.inlineValue != nil }
  }
}
