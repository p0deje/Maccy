import AppKit
import Defaults
import Observation

@Observable
final class BatchCopy {
  enum Phase {
    case idle, collecting, ready
  }

  private(set) var phase: Phase = .idle {
    didSet {
      if oldValue == .collecting || phase == .collecting {
        collectionDidChange()
      }
    }
  }
  private(set) var needsPastePermission = false
  var count: Int { items.count }
  var statusText: String? {
    switch phase {
    case .idle:
      return nil
    case .collecting:
      return String(format: NSLocalizedString(
        "batch_copy_collecting_status", value: "Batch Copy — collecting (%ld copied)", comment: ""
      ), count)
    case .ready:
      return String(format: NSLocalizedString(
        "batch_copy_ready_status", value: "Batch Copy — ready to paste (%ld remaining)", comment: ""
      ), count)
    }
  }

  private var items: [ClipboardSnapshot] = []
  private var nextItemIsStaged = false
  private let collectionDidChange: () -> Void

  init(collectionDidChange: @escaping () -> Void) {
    self.collectionDidChange = collectionDidChange
  }

  func append(_ item: HistoryItem) {
    guard phase == .collecting else { return }
    items.append(ClipboardSnapshot(item))
  }

  func cancel() {
    guard phase != .idle else { return }
    items.removeAll()
    nextItemIsStaged = false
    needsPastePermission = false
    phase = .idle
  }

  fileprivate func performAction(on clipboard: Clipboard, paste: () -> Bool) {
    switch phase {
    case .idle:
      phase = .collecting
    case .collecting:
      guard let first = items.first, clipboard.stageBatchItem(first) else {
        cancel()
        return
      }
      // Pop from the end during playback, releasing each snapshot as it is used.
      items.reverse()
      phase = .ready
      nextItemIsStaged = true
    case .ready:
      takeNext(on: clipboard, paste: paste)
    }
  }

  fileprivate func takeNext(on clipboard: Clipboard, paste: () -> Bool) {
    guard phase == .ready, let next = items.last else { return }
    guard nextItemIsStaged || clipboard.stageBatchItem(next) else {
      cancel()
      return
    }
    nextItemIsStaged = true
    guard paste() else {
      needsPastePermission = true
      return
    }
    // The destination may read after key-up. Release the snapshot, leaving this
    // item on the pasteboard until the user explicitly requests the next one.
    items.removeLast()
    nextItemIsStaged = false
    needsPastePermission = false
    if items.isEmpty { phase = .idle }
  }
}

extension Clipboard {
  private var batchDisabled: Bool {
    Defaults[.enabledPasteboardTypes].isEmpty || (Defaults[.ignoreEvents] && !Defaults[.ignoreOnlyNextEvent])
  }

  func cancelBatchIfDisabled() {
    if batchDisabled { batch.cancel() }
  }

  func performBatchAction() {
    performBatchAction {
      guard CGPreflightPostEventAccess() else {
        _ = CGRequestPostEventAccess()
        return false
      }
      if !AppState.shared.popup.isClosed() { AppState.shared.popup.close() }
      return paste()
    }
    if batch.needsPastePermission {
      let popup = AppState.shared.popup
      if popup.isClosed() { popup.open(height: popup.height) }
    }
  }

  func performBatchAction(paste: () -> Bool) {
    guard !batchDisabled else {
      batch.cancel()
      return
    }
    let phase = batch.phase
    // Flush before entering or leaving collection. During playback this also
    // lets a new external copy win even if the polling timer hasn't fired yet.
    checkForChangesInPasteboard()
    guard phase == batch.phase else { return }
    batch.performAction(on: self, paste: paste)
  }

  func copyNextBatchItem() {
    cancelBatchIfDisabled()
    checkForChangesInPasteboard()
    batch.takeNext(on: self) { true }
  }
}
