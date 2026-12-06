import Foundation
import SwiftData

@Model
class HistoryItemContent {
  var type: String = ""
  // Stored value, possibly encrypted. Use `data` to read and write it.
  private var value: Data?

  @Relationship
  var item: HistoryItem?

  var data: Data? {
    get { HistoryEncryption.shared.open(value) }
    set { value = HistoryEncryption.shared.seal(newValue) }
  }

  var isEncrypted: Bool { HistoryEncryption.isSealed(value) }

  init(type: String, value: Data? = nil) {
    self.type = type
    self.value = HistoryEncryption.shared.seal(value)
  }

  // Re-stores the value if it doesn't match the current encryption setting.
  // Returns whether it changed.
  @discardableResult
  func reseal() -> Bool {
    guard value != nil, isEncrypted != HistoryEncryption.shared.isEnabled else {
      return false
    }
    // Never overwrite a value that cannot be decrypted (e.g. keychain access denied).
    guard let plain = data else {
      return false
    }
    data = plain
    return isEncrypted == HistoryEncryption.shared.isEnabled
  }
}
