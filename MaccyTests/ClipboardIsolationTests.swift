import AppKit
import Defaults
import Testing
@testable import Maccy

extension SharedStateTests {
  @MainActor
  struct ClipboardIsolationTests {
    private let fixture = ClipboardTestFixture()

    @Test(arguments: [false, true])
    func ignoredApplication(allowlist: Bool) {
      Defaults[.ignoreAllAppsExceptListed] = allowlist
      Defaults[.ignoredApps] = [allowlist ? "com.example.Other" : "com.adobe.InDesign"]
      fixture.externalCopy()
      fixture.clipboard.checkForChangesInPasteboard()
      fixture.clipboard.checkForChangesInPasteboard()
      fixture.expectSkipped(interruptions: 1)
    }

    @Test(arguments: [false, true])
    func pausedMonitoring(onlyNext: Bool) {
      Defaults[.ignoreEvents] = true
      Defaults[.ignoreOnlyNextEvent] = onlyNext
      fixture.clipboard.checkForChangesInPasteboard()
      #expect(Defaults[.ignoreEvents])
      #expect(Defaults[.ignoreOnlyNextEvent] == onlyNext)
      fixture.externalCopy()
      fixture.clipboard.checkForChangesInPasteboard()
      fixture.expectSkipped(interruptions: 1)
      #expect(Defaults[.ignoreEvents] == !onlyNext)
      #expect(!Defaults[.ignoreOnlyNextEvent])
    }

    @Test func copyInMaccyInterruptsPasteStack() {
      Defaults[.ignoredApps] = ["com.adobe.InDesign"]
      fixture.clipboard.copyInMaccy("internal")
      fixture.expectSkipped(interruptions: 1)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func historyCopyWhileIgnored(externalCopyBeforeCheck: Bool) async {
      Defaults[.ignoredApps] = ["com.adobe.InDesign"]
      let text = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("history".utf8))
      fixture.clipboard.copy(HistoryItem(contents: [text]))
      if externalCopyBeforeCheck {
        fixture.externalCopy()
      }
      await fixture.waitForCopyCheck()
      fixture.expectSkipped(interruptions: externalCopyBeforeCheck ? 1 : 0)
    }

    @Test(arguments: [false, true])
    func unavailableData(hasText: Bool) throws {
      Defaults[.ignoreAllAppsExceptListed] = true
      Defaults[.ignoredApps] = ["com.adobe.InDesign"]
      fixture.board.clearContents()
      fixture.board.item.unavailableTypes = [.fileURL, .html]
      if hasText { fixture.board.item.setString("available", forType: .string) }
      fixture.clipboard.checkForChangesInPasteboard()
      #expect(fixture.interruptions == 1)
      #expect(fixture.board.item.dataReads > 0)
      #expect(fixture.copies.count == (hasText ? 1 : 0))
      if hasText {
        let copy = try #require(fixture.copies.first)
        #expect(copy.text == "available")
        #expect(copy.application == "com.adobe.InDesign")
        #expect(copy.contents.contains { $0.type == NSPasteboard.PasteboardType.fileURL.rawValue && $0.value == nil })
      }
    }
  }
}

private final class TestApplication: NSRunningApplication, @unchecked Sendable {
  override var bundleIdentifier: String? { "com.adobe.InDesign" }
  override var bundleURL: URL? { nil }
  override var localizedName: String? { nil }
}

private final class TestPasteboardItem: NSPasteboardItem {
  var unavailableTypes: [NSPasteboard.PasteboardType] = []
  private(set) var dataReads = 0

  override var types: [NSPasteboard.PasteboardType] { super.types + unavailableTypes }

  override func data(forType type: NSPasteboard.PasteboardType) -> Data? {
    dataReads += 1
    return super.data(forType: type)
  }
}

@MainActor
private final class TestPasteboard: ClipboardPasteboard {
  private(set) var changeCount = 0
  private(set) var itemReads = 0
  private(set) var typeReads = 0
  private(set) var item = TestPasteboardItem()
  private var additionalItems: [NSPasteboardItem] = []

  var pasteboardItems: [NSPasteboardItem]? {
    itemReads += 1
    return [item] + additionalItems
  }

  var types: [NSPasteboard.PasteboardType]? {
    typeReads += 1
    return item.types + additionalItems.flatMap(\.types)
  }

  @discardableResult
  func clearContents() -> Int {
    changeCount += 1
    item = TestPasteboardItem()
    additionalItems = []
    return changeCount
  }

  func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
    item.setString(string, forType: type)
  }

  func setData(_ data: Data?, forType type: NSPasteboard.PasteboardType) -> Bool {
    guard let data else { return false }
    return item.setData(data, forType: type)
  }

  func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
    guard let items = objects as? [NSPasteboardItem] else { return false }
    additionalItems.append(contentsOf: items)
    return true
  }
}

@MainActor
private final class ClipboardTestFixture {
  let board = TestPasteboard()
  private(set) var interruptions = 0
  private(set) var copies: [HistoryItem] = []
  private let notifications = AsyncStream<Void>.makeStream()

  private let savedIgnoreEvents = Defaults[.ignoreEvents]
  private let savedIgnoreOnlyNextEvent = Defaults[.ignoreOnlyNextEvent]
  private let savedIgnoredApps = Defaults[.ignoredApps]
  private let savedIgnoreAllAppsExceptListed = Defaults[.ignoreAllAppsExceptListed]
  private let savedEnabledTypes = Defaults[.enabledPasteboardTypes]
  private let savedIgnoredPasteboardTypes = Defaults[.ignoredPasteboardTypes]
  private let savedIgnoreRegexp = Defaults[.ignoreRegexp]

  lazy var clipboard: Clipboard = {
    let clipboard = Clipboard(
      pasteboard: board,
      frontmostApplication: { TestApplication() },
      interruptPasteStack: { [weak self] in self?.interruptions += 1 },
      notifyCopy: { [notifications] _ in notifications.continuation.yield(()) }
    )
    clipboard.onNewCopy { [weak self] in self?.copies.append($0) }
    return clipboard
  }()

  init() {
    Defaults[.ignoreEvents] = false
    Defaults[.ignoreOnlyNextEvent] = false
    Defaults[.ignoredApps] = []
    Defaults[.ignoreAllAppsExceptListed] = false
    Defaults[.enabledPasteboardTypes] = [.string, .fileURL, .html]
    Defaults[.ignoredPasteboardTypes] = []
    Defaults[.ignoreRegexp] = []
    _ = clipboard
  }

  deinit {
    Defaults[.ignoreEvents] = savedIgnoreEvents
    Defaults[.ignoreOnlyNextEvent] = savedIgnoreOnlyNextEvent
    Defaults[.ignoredApps] = savedIgnoredApps
    Defaults[.ignoreAllAppsExceptListed] = savedIgnoreAllAppsExceptListed
    Defaults[.enabledPasteboardTypes] = savedEnabledTypes
    Defaults[.ignoredPasteboardTypes] = savedIgnoredPasteboardTypes
    Defaults[.ignoreRegexp] = savedIgnoreRegexp
  }

  func externalCopy() {
    board.clearContents()
    board.item.setString("external", forType: .string)
  }

  func waitForCopyCheck() async {
    var iterator = notifications.stream.makeAsyncIterator()
    await iterator.next()
  }

  func expectSkipped(interruptions expected: Int, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(clipboard.changeCount == board.changeCount, sourceLocation: sourceLocation)
    #expect(interruptions == expected, sourceLocation: sourceLocation)
    #expect(board.itemReads == 0, sourceLocation: sourceLocation)
    #expect(board.typeReads == 0, sourceLocation: sourceLocation)
    #expect(board.item.dataReads == 0, sourceLocation: sourceLocation)
    #expect(copies.isEmpty, sourceLocation: sourceLocation)
  }
}
