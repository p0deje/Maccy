import AppKit
import Defaults
import Observation

/// User-selected, read-only, session-specific permission and capture.
@MainActor
@Observable
final class ScreenshotCaptureSession {
  static let shared = ScreenshotCaptureSession()
  private(set) var status = "Off"
  private(set) var isActive = false
  @ObservationIgnored private var folder: URL?
  @ObservationIgnored private var hasScope = false
  @ObservationIgnored private var scanner: ScreenshotImportScanner?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var privacyTask: Task<Void, Never>?
  @ObservationIgnored private var imageTask: Task<Void, Never>?

  func chooseFolder() {
    guard !Defaults[.ignoreEvents], Defaults[.enabledPasteboardTypes].contains(.png) else {
      status = "Enable normal image capture before selecting a folder."
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.message = "Choose a dedicated screenshot folder. New PNGs may contain private information."
    guard panel.runModal() == .OK, let selected = panel.url else { return }
    stop()
    folder = selected
    hasScope = selected.startAccessingSecurityScopedResource()
    scanner = ScreenshotImportScanner(folder: selected)
    do {
      _ = try scanner?.scan()
    } catch {
      stop()
      status = "Unable to read selected folder."
      return
    }
    status = "Capturing new PNGs in selected folder."
    isActive = true
    privacyTask = Task {
      for await paused in Defaults.updates(.ignoreEvents, initial: false) {
        if Task.isCancelled { return }
        if paused { stop(); return }
      }
    }
    imageTask = Task {
      for await types in Defaults.updates(.enabledPasteboardTypes, initial: false) {
        if Task.isCancelled { return }
        if !types.contains(.png) { stop(); return }
      }
    }
    task = Task {
      try? await History.shared.load()
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        guard !Defaults[.ignoreEvents], Defaults[.enabledPasteboardTypes].contains(.png) else {
          stop()
          return
        }
        do {
          for png in try scanner?.scan() ?? [] {
            let item = HistoryItem(contents: [HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue,
                                                                 value: png)])
            if #unavailable(macOS 15.0) {
              try History.shared.insertIntoStorage(item)
            }
            item.title = item.generateTitle()
            History.shared.add(item, fromScreenshot: true)
          }
        } catch {
          stop()
          status = "Capture stopped: selected folder unavailable."
          return
        }
      }
    }
  }

  func stop() {
    task?.cancel()
    privacyTask?.cancel()
    imageTask?.cancel()
    task = nil
    privacyTask = nil
    imageTask = nil
    scanner = nil
    if hasScope { folder?.stopAccessingSecurityScopedResource() }
    hasScope = false
    folder = nil
    isActive = false
    status = "Off. Select a folder to start again."
  }
}
