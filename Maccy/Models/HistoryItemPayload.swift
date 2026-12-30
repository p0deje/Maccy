import CryptoKit
import Foundation
import SwiftData

/// Bytes of a large clipboard content, kept apart from `HistoryItemContent` so that
/// listing, sorting and comparing the history never loads them.
///
/// Payloads are only accessed through short-lived contexts: the main context lives as long
/// as the app does and would keep every loaded payload in memory.
@Model
nonisolated final class HistoryItemPayload {
  var digest: String
  var value: Data

  init(digest: String, value: Data) {
    self.digest = digest
    self.value = value
  }

  /// Saves the bytes, unless they are already stored, and returns the digest to load them with.
  static func store(_ value: Data, in container: ModelContainer) throws -> String {
    try autoreleasepool {
      let digest = SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined()
      let context = ModelContext(container)
      let existing = FetchDescriptor<HistoryItemPayload>(predicate: #Predicate { $0.digest == digest })
      if try context.fetchCount(existing) == 0 {
        context.insert(HistoryItemPayload(digest: digest, value: value))
        try context.save()
      }
      return digest
    }
  }

  static func load(_ digest: String, from container: ModelContainer) throws -> Data? {
    try autoreleasepool {
      let descriptor = FetchDescriptor<HistoryItemPayload>(predicate: #Predicate { $0.digest == digest })
      return try ModelContext(container).fetch(descriptor).first?.value
    }
  }

  static func deleteAll(except digests: Set<String>, in container: ModelContainer) throws {
    let context = ModelContext(container)
    try context.delete(model: HistoryItemPayload.self, where: #Predicate { !digests.contains($0.digest) })
    try context.save()
  }
}
