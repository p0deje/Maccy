import Foundation
import SwiftData

@Model
class HistoryItemContent {
  /// Larger values are moved to `HistoryItemPayload`.
  static let maxInlineSize = 16 * 1024

  /// Contents saved before payloads were introduced.
  static var legacy: FetchDescriptor<HistoryItemContent> {
    FetchDescriptor(predicate: #Predicate { $0.byteCount == nil && $0.inlineValue != nil })
  }

  var type: String = ""
  @Attribute(originalName: "value") private var inlineValue: Data?
  private(set) var payloadDigest: String?
  private(set) var byteCount: Int?

  @Relationship
  var item: HistoryItem?

  var hasValue: Bool { payloadDigest != nil || inlineValue != nil }

  /// Large values are read from the storage on every access.
  var value: Data? {
    get { source?.load() }
    set {
      inlineValue = newValue
      payloadDigest = nil
      byteCount = newValue?.count
    }
  }

  var source: ContentSource? {
    if let payloadDigest, let modelContext {
      return .payload(digest: payloadDigest, container: modelContext.container)
    }
    return inlineValue.map { .data($0) }
  }

  init(type: String, value: Data? = nil) {
    self.type = type
    self.inlineValue = value
    self.byteCount = value?.count
  }

  func hasSameValue(as other: HistoryItemContent) -> Bool {
    // The size of legacy contents is unknown until they are moved to payloads.
    if let byteCount, let otherByteCount = other.byteCount, byteCount != otherByteCount {
      return false
    }

    if let payloadDigest, let otherDigest = other.payloadDigest {
      return payloadDigest == otherDigest
    }

    return value == other.value
  }

  /// The value stays inline when this throws, so the only copy is never lost.
  func moveLargeValueToPayload(in container: ModelContainer) throws {
    guard let inlineValue else { return }

    if inlineValue.count > Self.maxInlineSize {
      payloadDigest = try HistoryItemPayload.store(inlineValue, in: container)
      self.inlineValue = nil
    }
    byteCount = inlineValue.count
  }
}
