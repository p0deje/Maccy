import AppKit
import UniformTypeIdentifiers

@MainActor
final class ClipboardWriter {
  private struct PendingWrite {
    let changeCount: Int
    let files: [NSPasteboardItem]
    let completion: () -> Void
    var paste: (() -> Void)?
  }

  private let pasteboard: NSPasteboard
  private var pendingWrite: PendingWrite?

  init(pasteboard: NSPasteboard) {
    self.pasteboard = pasteboard
  }

  func isWriting(_ changeCount: Int) -> Bool {
    pendingWrite?.changeCount == changeCount
  }

  func write(_ item: HistoryItem, removeFormatting: Bool, completion: @escaping () -> Void) {
    pendingWrite = nil
    let contents = removeFormatting ? clearFormatting(item.contents) : item.contents

    // Publish the snapshot immediately so even a manual paste during the lookup gets the stored image.
    let changeCount = pasteboard.clearContents()
    for content in contents {
      guard content.type != NSPasteboard.PasteboardType.fileURL.rawValue else { continue }
      pasteboard.setData(content.value, forType: NSPasteboard.PasteboardType(content.type))
    }

    // Only files need separate items. Writing other representations as objects can duplicate formatted text.
    let fileContents = contents.filter { $0.type == NSPasteboard.PasteboardType.fileURL.rawValue }
    let imageURL = fileContents.count == 1 ? imageFileURL(in: contents, item: item) : nil
    let files: [NSPasteboardItem] = fileContents.compactMap { content in
      guard let value = content.value else { return nil }
      let file = NSPasteboardItem()
      file.setData(value, forType: .fileURL)
      return file
    }
    if imageURL == nil {
      pasteboard.writeObjects(files)
    }

    pasteboard.setString("", forType: .fromMaccy)
    pasteboard.setString(item.application ?? "", forType: .source)

    guard let imageURL else {
      completion()
      return
    }

    pendingWrite = PendingWrite(changeCount: changeCount, files: files, completion: completion)
    // Re-copying updates lastCopiedAt, but the bytes still belong to the original snapshot.
    let copiedAt = item.firstCopiedAt
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let changed = Self.hasChanged(imageURL, since: copiedAt)
      DispatchQueue.main.async { self?.finish(changeCount, changed: changed) }
    }

    // A disconnected volume must not hold up automatic paste indefinitely.
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) {
      self.finish(changeCount, changed: false)
    }
  }

  func afterWrite(_ paste: @escaping () -> Void) {
    if pendingWrite != nil {
      pendingWrite?.paste = paste
    } else {
      paste()
    }
  }

  private func finish(_ changeCount: Int, changed: Bool) {
    // Never append a URL or trigger paste after a newer selection or external copy.
    guard let pendingWrite, pendingWrite.changeCount == changeCount else { return }
    self.pendingWrite = nil
    guard pasteboard.changeCount == changeCount else { return }

    if !changed {
      pasteboard.writeObjects(pendingWrite.files)
    }
    pendingWrite.completion()
    pendingWrite.paste?()
  }

  private func imageFileURL(in contents: [HistoryItemContent], item: HistoryItem) -> URL? {
    // Finder can supply a TIFF icon alongside a filename, even for an image file.
    let hasString = contents.contains { $0.type == NSPasteboard.PasteboardType.string.rawValue }
    let hasImage = contents.contains { content in
      let type = NSPasteboard.PasteboardType(content.type)
      guard StorageType.images.types.contains(type), content.value?.isEmpty == false else { return false }
      return type != .tiff || (!hasString && item.application != "com.apple.finder")
    }
    guard hasImage, !item.universalClipboard, let url = item.fileURLs.first, url.isFileURL,
          item.text != url.lastPathComponent else { return nil }

    let host = url.host() ?? ""
    return host.isEmpty || host == "localhost" ? url : nil
  }

  nonisolated private static func hasChanged(_ url: URL, since copiedAt: Date) -> Bool {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .creationDateKey]
    guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
          let values = try? url.resourceValues(forKeys: keys),
          values.isRegularFile == true else { return false }

    return [values.contentModificationDate, values.creationDate].compactMap { $0 }.contains { $0 > copiedAt }
  }

  private func clearFormatting(_ contents: [HistoryItemContent]) -> [HistoryItemContent] {
    guard contents.contains(where: { $0.type == NSPasteboard.PasteboardType.string.rawValue }) else {
      return contents
    }

    // Preserve file URLs alongside plain text (https://github.com/p0deje/Maccy/issues/962).
    return contents.filter { [.string, .fileURL].contains(NSPasteboard.PasteboardType($0.type)) }
  }
}
