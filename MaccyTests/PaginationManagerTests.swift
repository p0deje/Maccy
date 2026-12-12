import Testing
@testable import Maccy

/// Synthetic source serving a large list of numbers in small pages,
/// so pagination can be tested independently of history and SwiftData.
private final class NumberSource: PaginatedItemSource {
  struct SourceError: Error {}

  var values: [Int]
  var tall: [Int] = []
  var failCounts = false
  var failFetches = false
  private(set) var fetchCalls = 0

  init(count: Int) {
    values = Array(0..<count)
  }

  func count() throws -> Int {
    if failCounts { throw SourceError() }
    return values.count
  }

  func fetch(offset: Int, limit: Int) throws -> [Int] {
    if failFetches { throw SourceError() }
    fetchCalls += 1
    guard offset < values.count else { return [] }
    return Array(values[offset ..< min(values.count, offset + limit)])
  }

  func tallRowIndices() throws -> [Int] {
    tall
  }
}

@MainActor
struct PaginationManagerTests {
  private let source: NumberSource
  private let manager: PaginationManager<NumberSource>

  init() {
    let source = NumberSource(count: 10_000)
    self.source = source
    manager = PaginationManager(source: source, pageSize: 20)
  }

  @Test("Initial load")
  func initialLoad() throws {
    try manager.load()

    #expect(manager.totalCount == 10_000)
    #expect(manager.pageCount == 500)
    // First page plus one page of lookahead.
    #expect(manager.loadedRange == 0..<40)
    #expect(manager.loadedItems == Array(0..<40))
  }

  @Test("Scrolling extends window")
  func scrollingExtendsWindow() throws {
    try manager.load()
    try manager.ensureRowsLoaded(15..<35)

    // Rows 15..<35 span pages 0-1; with lookahead pages 0-2 are loaded.
    #expect(manager.loadedRange == 0..<60)
    #expect(manager.loadedItems == Array(0..<60))
  }

  @Test("Jump far ahead loads exact window")
  func jumpFarAheadLoadsExactWindow() throws {
    try manager.load()
    // Simulates a fast scroll far beyond the loaded window: the target
    // window must be loaded directly, not reached page by page.
    try manager.ensureRowsLoaded(5000..<5030)

    #expect(manager.loadedRange == 4980..<5060)
    #expect(manager.loadedItems.first == 4980)
    #expect(manager.loadedItems.last == 5059)
    // Pages outside the window were dropped.
    #expect(manager.pages.count == 4)
  }

  @Test("Unchanged window does not refetch")
  func unchangedWindowDoesNotRefetch() throws {
    try manager.load()
    try manager.ensureRowsLoaded(15..<35)

    let fetchesBefore = source.fetchCalls
    try manager.ensureRowsLoaded(20..<30)

    #expect(source.fetchCalls == fetchesBefore)
  }

  @Test("Overlapping pages are reused")
  func overlappingPagesAreReused() throws {
    try manager.load()
    try manager.ensureRowsLoaded(0..<30) // pages 0-2

    let fetchesBefore = source.fetchCalls
    try manager.ensureRowsLoaded(30..<50) // pages 0-3, reusing 0-2

    #expect(source.fetchCalls == fetchesBefore + 1)
    #expect(manager.loadedRange == 0..<80)
  }

  @Test("Short last page")
  func shortLastPage() throws {
    source.values = Array(0..<45)
    try manager.load()
    try manager.ensureRowsLoaded(40..<45)

    #expect(manager.pageCount == 3)
    #expect(manager.loadedRange == 20..<45)
    #expect(manager.loadedItems.last == 44)
  }

  @Test("Refresh clamps window after removal")
  func refreshClampsWindowAfterRemoval() throws {
    try manager.load()
    try manager.ensureRowsLoaded(9_990..<10_000)
    #expect(manager.loadedRange == 9_960..<10_000)

    source.values.removeLast(35)
    try manager.refresh()

    #expect(manager.totalCount == 9_965)
    #expect(manager.loadedRange.upperBound == 9_965)
    #expect(manager.loadedItems.last == 9_964)
  }

  @Test("Refresh after insertion shifts content")
  func refreshAfterInsertionShiftsContent() throws {
    try manager.load()
    source.values.insert(-1, at: 0)
    try manager.refresh()

    #expect(manager.totalCount == 10_001)
    #expect(manager.loadedItems.first == -1)
  }

  @Test("Empty source")
  func emptySource() throws {
    source.values = []
    try manager.load()

    #expect(manager.totalCount == 0)
    #expect(manager.loadedRange == 0..<0)
    #expect(manager.loadedItems.isEmpty)

    try manager.ensureRowsLoaded(0..<10)
    #expect(manager.loadedItems.isEmpty)
  }

  @Test("Cleared source drops pages")
  func clearedSourceDropsPages() throws {
    try manager.load()
    source.values = []
    try manager.refresh()

    #expect(manager.totalCount == 0)
    #expect(manager.loadedItems.isEmpty)
  }

  /// A failing recount must leave the manager untouched: the view sizes the
  /// list from `totalCount` while rendering only loaded rows, so a partial
  /// update would show a huge empty list.
  @Test("Failed refresh leaves state unchanged")
  func failedRefreshLeavesStateUnchanged() throws {
    try manager.load()
    let rangeBefore = manager.loadedRange

    source.values.append(10_000)
    source.failCounts = true
    #expect(throws: NumberSource.SourceError.self) {
      try manager.refresh()
    }

    #expect(manager.totalCount == 10_000)
    #expect(manager.loadedRange == rangeBefore)
  }

  @Test("Refresh with failing page fetch changes nothing")
  func refreshWithFailingPageFetchChangesNothing() throws {
    try manager.load()
    let rangeBefore = manager.loadedRange

    source.values.append(10_000)
    source.failFetches = true
    #expect(throws: NumberSource.SourceError.self) {
      try manager.refresh()
    }

    #expect(manager.totalCount == 10_000)
    #expect(manager.loadedRange == rangeBefore)

    // Once the source recovers, refresh picks up the new state.
    source.failFetches = false
    try manager.refresh()
    #expect(manager.totalCount == 10_001)
  }

  @Test("Tall row indices are passed through")
  func tallRowIndicesArePassedThrough() throws {
    source.tall = [3, 7, 42]
    try manager.load()

    #expect(manager.tallRowIndices == [3, 7, 42])
  }

  @Test("Out of bounds request is clamped")
  func outOfBoundsRequestIsClamped() throws {
    try manager.load()
    try manager.ensureRowsLoaded(20_000..<20_010)

    // Clamped to the last pages of the list.
    #expect(manager.loadedRange.upperBound == 10_000)
    #expect(manager.loadedItems.last == 9_999)
  }
}
