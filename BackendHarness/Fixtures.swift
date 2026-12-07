import Foundation
import SwiftData

// Minimal owner model used to exercise the production content model without the app or third-party UI packages.
@Model
class HistoryItem {
  var title: String = ""
  @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
  var contents: [HistoryItemContent] = []
  init() {}
}

// A real pre-refactor schema; the migration test opens a separate snapshot with the production model.
enum LegacySchema {
  @Model
  class HistoryItem {
    var title: String = ""
    @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
    var contents: [HistoryItemContent] = []
    init() {}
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
