import AppKit
import Defaults
import Foundation
import SwiftUI

enum HighlightMatch: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable {
  case color
  case bold
  case italic
  case underline

  var id: Self { self }

  var description: String {
    switch self {
    case .bold:
      return NSLocalizedString("HighlightMatchBold", tableName: "AppearanceSettings", comment: "")
    case .color:
      return NSLocalizedString("HighlightMatchColor", tableName: "AppearanceSettings", comment: "")
    case .italic:
      return NSLocalizedString("HighlightMatchItalic", tableName: "AppearanceSettings", comment: "")
    case .underline:
      return NSLocalizedString("HighlightMatchUnderline", tableName: "AppearanceSettings", comment: "")
    }
  }

  func apply(to attributedString: inout AttributedString, ranges: [Range<String.Index>]) {
    for range in ranges {
      if let lowerBound = AttributedString.Index(range.lowerBound, within: attributedString),
         let upperBound = AttributedString.Index(range.upperBound, within: attributedString) {
        switch self {
        case .bold:
          attributedString[lowerBound..<upperBound].font = .bold(.body)()
        case .italic:
          attributedString[lowerBound..<upperBound].font = .italic(.body)()
        case .underline:
          attributedString[lowerBound..<upperBound].underlineStyle = .single
        case .color:
          attributedString[lowerBound..<upperBound].backgroundColor = .findHighlightColor
          attributedString[lowerBound..<upperBound].foregroundColor = .black
        }
      }
    }
  }

  func apply(
    to attributedString: NSMutableAttributedString,
    in text: String,
    ranges: [Range<String.Index>],
    baseFont: NSFont
  ) {
    for range in ranges {
      let nsRange = NSRange(range, in: text)
      guard nsRange.location != NSNotFound, nsRange.length > 0 else { continue }
      switch self {
      case .bold:
        let boldFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
        attributedString.addAttribute(.font, value: boldFont, range: nsRange)
      case .italic:
        let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
        attributedString.addAttribute(.font, value: italicFont, range: nsRange)
      case .underline:
        attributedString.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: nsRange)
      case .color:
        attributedString.addAttribute(.backgroundColor, value: NSColor.findHighlightColor, range: nsRange)
        attributedString.addAttribute(.foregroundColor, value: NSColor.black, range: nsRange)
      }
    }
  }
}
