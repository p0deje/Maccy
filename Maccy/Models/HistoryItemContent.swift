import CryptoKit
import Foundation
import SwiftData

struct HistoryItemContentSnapshot {
  var type: String
  var value: Data?
}

@Model
class HistoryItemContent {
  var type: String = ""

  var value: Data?
  var valueHash: String?

  @Relationship
  var item: HistoryItem?

  init(type: String, value: Data? = nil) {
    self.type = type
    updateValue(value)
  }

  func updateValue(_ newValue: Data?) {
    value = newValue
    valueHash = newValue.map(Self.hash) ?? ""
  }

  static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
