import AppKit
import Defaults
import Testing
@testable import Maccy

extension SharedStateTests {
  @MainActor
  final class BatchCopyTests {
    private let fixture = TestClipboard()
    private var clipboard: Clipboard { fixture.clipboard }
    private var pasteboard: NSPasteboard { fixture.pasteboard }

    @Test("Finishing captures an unpolled final copy and excludes an unpolled pre-session copy")
    func captureAtSessionBoundaries() {
      var historyTitles = [String]()
      clipboard.onNewCopy { historyTitles.append($0.title) }

      write("Before batch")
      performWithoutPasting()
      #expect(clipboard.batch.phase == .collecting)
      #expect(clipboard.batch.count == 0)
      #expect(pasteboard.string(forType: .string) == "Before batch")

      write("First")
      clipboard.checkForChangesInPasteboard()
      write("Last")
      performWithoutPasting()

      #expect(historyTitles == ["Before batch", "First", "Last"])
      #expect(clipboard.batch.phase == .ready)
      #expect(clipboard.batch.count == 2)
      #expect(pasteboard.string(forType: .string) == "First")

      clipboard.copyNextBatchItem()
      #expect(pasteboard.string(forType: .string) == "First")
      clipboard.copyNextBatchItem()
      #expect(pasteboard.string(forType: .string) == "Last")
      #expect(clipboard.batch.phase == .idle)
    }

    @Test("Each explicit paste leaves its value available for a delayed native reader")
    func delayedNativePaste() async throws {
      collectTwoItems()
      let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
      var dispatchCount = 0
      var pendingRead: Task<Bool, Error>?

      func dispatchPaste() -> Bool {
        dispatchCount += 1
        pendingRead = Task { @MainActor [pasteboard] in
          try await Task.sleep(for: .milliseconds(100))
          return editor.readSelection(from: pasteboard)
        }
        return true
      }

      clipboard.performBatchAction(paste: dispatchPaste)
      let firstRead = try #require(pendingRead)
      let didReadFirst = try await firstRead.value
      #expect(didReadFirst)
      #expect(editor.string == "A")
      #expect(dispatchCount == 1)
      #expect(clipboard.batch.phase == .ready)
      #expect(clipboard.batch.count == 1)

      pendingRead = nil
      clipboard.performBatchAction(paste: dispatchPaste)
      let finalRead = try #require(pendingRead)
      let didReadLast = try await finalRead.value
      #expect(didReadLast)
      #expect(editor.string == "AB")
      #expect(dispatchCount == 2)
      #expect(clipboard.batch.phase == .idle)
      #expect(pasteboard.string(forType: .string) == "B")
    }

    @Test("Collecting preserves duplicates, ignores transient and Maccy writes, and permits ordinary paste")
    func captureOnlyEligibleExternalCopies() {
      performWithoutPasting()
      write("A")
      clipboard.checkForChangesInPasteboard()
      write("A")
      clipboard.checkForChangesInPasteboard()

      let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
      #expect(editor.readSelection(from: pasteboard))
      #expect(editor.string == "A")
      clipboard.checkForChangesInPasteboard()
      #expect(clipboard.batch.phase == .collecting)
      #expect(clipboard.batch.count == 2)

      write("Transient", extraType: .transient)
      clipboard.checkForChangesInPasteboard()
      clipboard.copyInMaccy("Written by Maccy")
      clipboard.checkForChangesInPasteboard()
      #expect(clipboard.batch.phase == .collecting)
      #expect(clipboard.batch.count == 2)

      performWithoutPasting()
      clipboard.copyNextBatchItem()
      #expect(pasteboard.string(forType: .string) == "A")
      clipboard.copyNextBatchItem()
      #expect(pasteboard.string(forType: .string) == "A")
      #expect(clipboard.batch.phase == .idle)
    }

    @Test("The batch preserves accepted formats after history changes the captured item")
    func captureSurvivesHistoryMutation() {
      var historyTitles = [String]()
      clipboard.onNewCopy { item in
        historyTitles.append(item.title)
        item.contents = []
      }

      performWithoutPasting()
      pasteboard.declareTypes([.string, .html], owner: nil)
      #expect(pasteboard.setString("Formatted", forType: .string))
      #expect(pasteboard.setString("<b>Formatted</b>", forType: .html))
      clipboard.checkForChangesInPasteboard()

      performWithoutPasting()
      clipboard.copyNextBatchItem()
      clipboard.checkForChangesInPasteboard()

      #expect(historyTitles == ["Formatted"])
      #expect(pasteboard.string(forType: .string) == "Formatted")
      #expect(pasteboard.string(forType: .html) == "<b>Formatted</b>")
    }

    @Test("An unpolled external copy cancels a ready batch without dispatching a paste")
    func externalCopyBeforeNextPaste() {
      collectTwoItems()
      clipboard.performBatchAction { true }
      #expect(clipboard.batch.count == 1)

      write("Outside the batch")
      performWithoutPasting()

      #expect(clipboard.batch.phase == .idle)
      #expect(pasteboard.string(forType: .string) == "Outside the batch")
    }

    @Test("A failed paste leaves the current item pending for manual copy")
    func deniedPasteKeepsCurrentItem() {
      collectTwoItems()
      var attempts = 0
      clipboard.performBatchAction {
        attempts += 1
        return false
      }

      #expect(attempts == 1)
      #expect(clipboard.batch.phase == .ready)
      #expect(clipboard.batch.count == 2)
      #expect(clipboard.batch.needsPastePermission)
      #expect(pasteboard.string(forType: .string) == "A")

      clipboard.copyNextBatchItem()
      #expect(pasteboard.string(forType: .string) == "A")
      #expect(clipboard.batch.count == 1)
      clipboard.copyNextBatchItem()
      #expect(pasteboard.string(forType: .string) == "B")
      #expect(clipboard.batch.phase == .idle)
    }

    @Test("Cancellation clears the queue and the permission state")
    func cancelBatch() {
      collectTwoItems()
      clipboard.performBatchAction { false }
      clipboard.batch.cancel()

      #expect(clipboard.batch.phase == .idle)
      #expect(clipboard.batch.count == 0)
      #expect(!clipboard.batch.needsPastePermission)
      #expect(pasteboard.string(forType: .string) == "A")
    }

    @Test("Clearing history cancels a batch even when keeping the system clipboard")
    func clearBatch() {
      collectTwoItems()
      clipboard.clear()

      #expect(clipboard.batch.phase == .idle)
      #expect(clipboard.batch.count == 0)
      #expect(pasteboard.string(forType: .string) == "A")
    }

    @Test("An empty batch finishes without replacing the clipboard")
    func finishEmptyBatch() {
      write("Existing clipboard")
      performWithoutPasting()
      performWithoutPasting()

      #expect(clipboard.batch.phase == .idle)
      #expect(pasteboard.string(forType: .string) == "Existing clipboard")
    }

    @Test("Ignore Next skips one copy and disabling recording cancels playback")
    func ignoreNextAndDisableRecording() {
      let oldIgnore = Defaults[.ignoreEvents]
      let oldIgnoreNext = Defaults[.ignoreOnlyNextEvent]
      defer {
        Defaults[.ignoreEvents] = oldIgnore
        Defaults[.ignoreOnlyNextEvent] = oldIgnoreNext
      }

      performWithoutPasting()
      Defaults[.ignoreEvents] = true
      Defaults[.ignoreOnlyNextEvent] = true
      clipboard.cancelBatchIfDisabled()
      write("Skipped")
      clipboard.checkForChangesInPasteboard()
      #expect(clipboard.batch.phase == .collecting)
      #expect(clipboard.batch.count == 0)

      write("Included")
      performWithoutPasting()
      #expect(clipboard.batch.count == 1)
      Defaults[.ignoreEvents] = true
      performWithoutPasting()
      #expect(clipboard.batch.phase == .idle)
      #expect(clipboard.batch.count == 0)
    }

    private func collectTwoItems() {
      performWithoutPasting()
      write("A")
      clipboard.checkForChangesInPasteboard()
      write("B")
      clipboard.checkForChangesInPasteboard()
      performWithoutPasting()
    }

    private func performWithoutPasting() {
      clipboard.performBatchAction {
        Issue.record("This batch action should leave the target application untouched")
        return false
      }
    }

    private func write(_ text: String, extraType: NSPasteboard.PasteboardType? = nil) {
      let types: [NSPasteboard.PasteboardType] = [.string] + (extraType.map { [$0] } ?? [])
      pasteboard.declareTypes(types, owner: nil)
      #expect(pasteboard.setString(text, forType: .string))
      if let extraType {
        #expect(pasteboard.setString("", forType: extraType))
      }
    }
  }
}
