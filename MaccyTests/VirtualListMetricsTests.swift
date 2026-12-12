import Foundation
import Testing
@testable import Maccy

struct VirtualListMetricsTests {
  @Test("Uniform heights")
  func uniformHeights() {
    let uniform = metrics(count: 100)

    #expect(uniform.totalHeight == 1000)
    #expect(uniform.offset(ofRow: 0) == 0)
    #expect(uniform.offset(ofRow: 50) == 500)
    #expect(uniform.height(ofRow: 50) == 10)
    #expect(uniform.row(atOffset: 505) == 50)
    #expect(uniform.row(atOffset: 0) == 0)
  }

  @Test("Tall rows affect total height")
  func tallRowsAffectTotalHeight() {
    // Rows 2 and 5 are tall: 6 * 10 + 2 * 30 = 120.
    #expect(metrics(count: 8, tall: [2, 5]).totalHeight == 120)
  }

  @Test("Offsets account for tall rows")
  func offsetsAccountForTallRows() {
    let mixed = metrics(count: 8, tall: [2, 5])

    #expect(mixed.offset(ofRow: 1) == 10)
    #expect(mixed.offset(ofRow: 2) == 20)
    #expect(mixed.offset(ofRow: 3) == 50)
    #expect(mixed.offset(ofRow: 5) == 70)
    #expect(mixed.offset(ofRow: 6) == 100)
    #expect(mixed.height(ofRow: 2) == 30)
    #expect(mixed.height(ofRow: 3) == 10)
  }

  @Test("Row at offset with tall rows")
  func rowAtOffsetWithTallRows() {
    let mixed = metrics(count: 8, tall: [2, 5])

    // Row 2 spans 20..<50, row 3 starts at 50.
    #expect(mixed.row(atOffset: 49.9) == 2)
    #expect(mixed.row(atOffset: 50) == 3)
    // Offsets past the end clamp to the last row.
    #expect(mixed.row(atOffset: 10_000) == 7)
  }

  @Test("Rows in viewport")
  func rowsInViewport() {
    let mixed = metrics(count: 8, tall: [2, 5])

    // 15 is inside row 1, 65 is inside row 4 (60..<70).
    #expect(mixed.rows(in: 15...65) == 1..<5)
    #expect(mixed.rows(in: 0...119) == 0..<8)
  }

  @Test("Empty list")
  func emptyList() {
    let empty = metrics(count: 0)

    #expect(empty.totalHeight == 0)
    #expect(empty.rows(in: 0...100) == 0..<0)
  }

  @Test("Tall indices beyond count are ignored in total height")
  func tallIndicesBeyondCountAreIgnoredInTotalHeight() {
    // Stale indices past the end must not inflate the height.
    #expect(metrics(count: 2, tall: [0, 5, 9]).totalHeight == 40)
  }

  private func metrics(count: Int, tall: [Int] = []) -> VirtualListMetrics {
    VirtualListMetrics(rowHeight: 10, tallRowHeight: 30, totalCount: count, tallRowIndices: tall)
  }
}
