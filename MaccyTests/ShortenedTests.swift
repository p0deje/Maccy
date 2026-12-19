import AppKit
import Testing
@testable import Maccy

@MainActor
struct ShortenedTests {
  @Test("Shortened returns at most max length")
  func shortenedReturnsAtMostMaxLength() {
    #expect("abcdef".shortened(to: 3) == "abc")
  }

  @Test("Shortened is a no-op within the limit", arguments: ["abc", ""])
  func shortenedNoOpWhenWithinLimit(input: String) {
    #expect(input.shortened(to: 3) == input)
  }

  @Test("Shortened with a large cap is a no-op")
  func shortenedLargeCapIsNoOp() {
    #expect("abcdefghij".shortened(to: 1_000) == "abcdefghij")
  }

  @Test("Shortened result never exceeds max length", arguments: 0...8)
  func shortenedResultNeverExceedsMaxLength(length: Int) {
    let input = "abcdef"
    let result = input.shortened(to: length)
    #expect(result.count <= length)
    #expect(result.count == min(length, input.count))
  }

  @Test("Shortened to width is a no-op when the string fits")
  func shortenedToWidthNoOpWhenFits() {
    let font = NSFont.menuBarFont(ofSize: 0)
    #expect("Short text".shortened(toWidth: 150, font: font) == "Short text")
  }

  @Test("Shortened to width cuts wide strings and adds an ellipsis", arguments: [
    String(repeating: "这是很长的文本", count: 3),
    String(repeating: "👨‍👩‍👧‍👦", count: 20),
    String(repeating: "W", count: 20)
  ])
  func shortenedToWidthCutsWideStrings(input: String) {
    let font = NSFont.menuBarFont(ofSize: 0)
    let result = input.shortened(toWidth: 150, font: font)
    #expect(result.hasSuffix("…"))
    #expect(result.count < input.count)
    #expect((result as NSString).size(withAttributes: [.font: font]).width <= 150)
  }
}
