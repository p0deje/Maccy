import Foundation
import libxml2

enum HTMLTextExtractor {
  private enum Frame {
    case enter(xmlNodePtr)
    case exit(xmlNodePtr)
  }

  nonisolated private static let maxInputBytes = Int(Int32.max)
  nonisolated private static let encodingSniffBytes = 2048
  nonisolated private static let parseOptions = Int32(
    HTML_PARSE_RECOVER.rawValue
      | HTML_PARSE_NOERROR.rawValue
      | HTML_PARSE_NOWARNING.rawValue
      | HTML_PARSE_NONET.rawValue
      | HTML_PARSE_COMPACT.rawValue
  )

  nonisolated private static let ignoredTags: Set<String> = [
    "script", "style", "head", "title", "noscript", "template"
  ]

  nonisolated private static let blockTags: Set<String> = [
    "address", "article", "aside", "blockquote", "dd", "details", "dialog",
    "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form",
    "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav",
    "ol", "p", "pre", "section", "table", "tr", "ul"
  ]

  nonisolated private static let cellTags: Set<String> = ["td", "th"]

  nonisolated static func extractText(from data: Data) -> String? {
    guard !data.isEmpty, data.count <= maxInputBytes else {
      return nil
    }

    let encoding = detectEncoding(data)
    guard let doc = parseDocument(data, encoding: encoding) else {
      return nil
    }
    defer { xmlFreeDoc(doc) }

    guard let root = xmlDocGetRootElement(doc) else {
      return ""
    }

    var output = walkTree(from: root)
    trimTrailingASCIIWhitespace(&output)
    return output
  }

  nonisolated private static func parseDocument(_ data: Data, encoding: String?) -> htmlDocPtr? {
    data.withUnsafeBytes { raw in
      guard let base = raw.bindMemory(to: CChar.self).baseAddress else {
        return nil
      }
      return htmlReadMemory(base, Int32(raw.count), nil, encoding, parseOptions)
    }
  }

  nonisolated private static func detectEncoding(_ data: Data) -> String? {
    let bom = Array(data.prefix(4))
    if bom == [0xFF, 0xFE, 0x00, 0x00] {
      return nil
    }
    if bom.count >= 2 {
      if bom[0] == 0xFF, bom[1] == 0xFE {
        return "UTF-16LE"
      }
      if bom[0] == 0xFE, bom[1] == 0xFF {
        return "UTF-16BE"
      }
    }
    if bom.count >= 3, bom[0] == 0xEF, bom[1] == 0xBB, bom[2] == 0xBF {
      return "UTF-8"
    }

    if let charset = declaredCharset(in: data), charset != "utf-8", charset != "utf8" {
      return nil
    }

    return isValidUTF8(data) ? "UTF-8" : nil
  }

  nonisolated private static func isValidUTF8(_ data: Data) -> Bool {
    var iterator = data.makeIterator()
    var decoder = UTF8()
    while true {
      switch decoder.decode(&iterator) {
      case .scalarValue:
        continue
      case .emptyInput:
        return true
      case .error:
        return false
      }
    }
  }

  nonisolated private static func declaredCharset(in data: Data) -> String? {
    let asciiBytes = data.prefix(encodingSniffBytes).map { byte in
      byte < 0x80 ? byte : 0x3F
    }
    guard let prefix = String(bytes: asciiBytes, encoding: .ascii)?.lowercased(),
          let range = prefix.range(of: "charset=") else {
      return nil
    }

    let remainder = prefix[range.upperBound...].drop { char in
      char == " " || char == "\t" || char == "\"" || char == "'"
    }
    let token = remainder.prefix { char in
      !["\"", "'", ";", ">", "/", " ", "\t", "\r", "\n"].contains(char)
    }
    return token.isEmpty ? nil : String(token)
  }

  nonisolated private static func walkTree(from root: xmlNodePtr) -> String {
    var stack: [Frame] = [.enter(root)]
    var preDepth = 0
    var output = ""

    while let frame = stack.popLast() {
      switch frame {
      case let .enter(node):
        handleEnter(node, stack: &stack, preDepth: &preDepth, output: &output)
      case let .exit(node):
        handleExit(node, preDepth: &preDepth, output: &output)
      }
    }

    return output
  }

  nonisolated private static func handleEnter(
    _ node: xmlNodePtr,
    stack: inout [Frame],
    preDepth: inout Int,
    output: inout String
  ) {
    switch node.pointee.type {
    case XML_ELEMENT_NODE:
      guard let tag = elementName(node), !ignoredTags.contains(tag) else {
        return
      }
      if tag == "br" {
        trimTrailingSpaces(from: &output)
        output.append("\n")
        return
      }
      if blockTags.contains(tag) {
        appendLineBreak(to: &output)
      }
      if tag == "pre" {
        preDepth += 1
      }
      pushChildren(of: node, onto: &stack)
    case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
      if let content = node.pointee.content {
        appendText(String(cString: content), preformatted: preDepth > 0, to: &output)
      }
    default:
      break
    }
  }

  nonisolated private static func handleExit(
    _ node: xmlNodePtr,
    preDepth: inout Int,
    output: inout String
  ) {
    guard let tag = elementName(node) else {
      return
    }
    if tag == "pre" {
      preDepth = max(0, preDepth - 1)
    }
    if blockTags.contains(tag) {
      appendLineBreak(to: &output)
    }
    if cellTags.contains(tag), hasNextCellSibling(after: node) {
      trimTrailingSpaces(from: &output)
      if let last = output.utf8.last, last != 0x0A, last != 0x09 {
        output.append("\t")
      }
    }
  }

  nonisolated private static func hasNextCellSibling(after node: xmlNodePtr) -> Bool {
    var sibling = node.pointee.next
    while let current = sibling {
      if current.pointee.type == XML_ELEMENT_NODE,
         let name = elementName(current),
         cellTags.contains(name) {
        return true
      }
      sibling = current.pointee.next
    }
    return false
  }

  nonisolated private static func pushChildren(of node: xmlNodePtr, onto stack: inout [Frame]) {
    stack.append(.exit(node))
    var children: [xmlNodePtr] = []
    var child = node.pointee.children
    while let current = child {
      children.append(current)
      child = current.pointee.next
    }
    for current in children.reversed() {
      stack.append(.enter(current))
    }
  }

  nonisolated private static func elementName(_ node: xmlNodePtr) -> String? {
    guard let rawName = node.pointee.name else {
      return nil
    }
    return String(cString: rawName).lowercased()
  }

  nonisolated private static func appendText(
    _ text: String,
    preformatted: Bool,
    to output: inout String
  ) {
    if preformatted {
      output.append(text)
      return
    }

    for scalar in text.unicodeScalars {
      if isCollapsedASCIIWhitespace(scalar) {
        if let last = output.utf8.last, last != 0x20, last != 0x0A, last != 0x09 {
          output.append(" ")
        }
      } else {
        output.unicodeScalars.append(scalar)
      }
    }
  }

  nonisolated private static func isCollapsedASCIIWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x20, 0x09, 0x0A, 0x0D, 0x0C:
      return true
    default:
      return false
    }
  }

  nonisolated private static func appendLineBreak(to output: inout String) {
    trimTrailingSpaces(from: &output)
    if let last = output.utf8.last, last != 0x0A {
      output.append("\n")
    }
  }

  nonisolated private static func trimTrailingSpaces(from output: inout String) {
    while output.utf8.last == 0x20 {
      output.removeLast()
    }
  }

  nonisolated private static func trimTrailingASCIIWhitespace(_ output: inout String) {
    while let last = output.utf8.last, last == 0x20 || last == 0x0A || last == 0x09 {
      output.removeLast()
    }
  }
}
