import AppKit
import Testing
@testable import Maccy

@MainActor
final class ClipboardImageFileURLTests {
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let pasteboardName = NSPasteboard.Name(UUID().uuidString)
  private lazy var pasteboard = NSPasteboard(name: pasteboardName)
  private let original: Data
  private let edited: Data

  init() throws {
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
      samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    var red = [255, 0, 0]
    var blue = [0, 0, 255]
    bitmap.setPixel(&red, atX: 0, y: 0)
    original = try #require(bitmap.representation(using: .png, properties: [:]))
    bitmap.setPixel(&blue, atX: 0, y: 0)
    edited = try #require(bitmap.representation(using: .png, properties: [:]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  }

  deinit {
    NSPasteboard(name: pasteboardName).releaseGlobally()
    try? FileManager.default.removeItem(at: directory)
  }

  @Test("Overwriting the file leaves the stored image usable on every restore")
  func overwrittenImage() async throws {
    let url = directory.appending(path: "screen shot.png")
    try original.write(to: url)
    let item = snapshot(url)
    // Put both timestamps in the same second, regardless of when the test starts.
    item.firstCopiedAt = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.up))
    item.lastCopiedAt = item.firstCopiedAt
    let modified = try overwrite(url, after: item.firstCopiedAt)
    #expect(original != edited)

    await restore(item)
    #expect(pasteboard.data(forType: .png) == original)
    #expect(pasteboard.data(forType: .fileURL) == nil)
    #expect(pasteboard.string(forType: .source) == item.application)
    #expect(pasteboard.string(forType: .fromMaccy) == "")

    let restored = HistoryItem(contents: (pasteboard.pasteboardItems ?? []).flatMap { entry in
      entry.types.map { content($0, entry.data(forType: $0)) }
    })
    #expect(item.supersedes(restored))
    #expect(!snapshot(url, image: edited).supersedes(restored))
    #expect(item.fileURLs == [url])

    item.lastCopiedAt = modified.addingTimeInterval(1)
    await restore(item)
    #expect(pasteboard.data(forType: .png) == original)
    #expect(pasteboard.data(forType: .fileURL) == nil)
  }

  @Test("An unchanged image keeps both representations")
  func unchangedImage() async throws {
    let url = directory.appending(path: "original.png")
    try original.write(to: url)
    await restore(snapshot(url))
    #expect(pasteboard.data(forType: .png) == original)
    #expect(pasteboard.data(forType: .fileURL) == url.dataRepresentation)
  }

  @Test("Finder icons never replace the copied file", arguments: ["notes.txt", "report.pdf", "photo.png", "photo.tiff"])
  func finderFile(_ name: String) async throws {
    let url = directory.appending(path: name)
    try (name == "photo.png" ? original : Data("before".utf8)).write(to: url)
    let icon = try #require(NSImage(data: original)?.tiffRepresentation)
    let item = HistoryItem(contents: [
      content(.string, Data(name.utf8)), content(.tiff, icon), content(.fileURL, url.dataRepresentation)
    ])
    item.application = "com.apple.finder"
    try (name == "photo.png" ? edited : Data("after".utf8)).write(to: url)
    try markModified(url, after: item.firstCopiedAt)
    await restore(item)
    #expect(pasteboard.data(forType: .fileURL) == url.dataRepresentation)
    #expect(pasteboard.data(forType: .tiff) == icon)

    // On re-copy, attribution can change to the app receiving the paste.
    item.application = "org.example.receiver"
    await restore(item)
    #expect(pasteboard.data(forType: .fileURL) == url.dataRepresentation)
  }

  @Test("Image data accompanying a non-image file cannot replace the file")
  func nonImageFile() async throws {
    let url = directory.appending(path: "notes.txt")
    let item = snapshot(url)
    try Data("text".utf8).write(to: url)
    try markModified(url, after: item.firstCopiedAt)
    await restore(item)
    #expect(pasteboard.data(forType: .fileURL) == url.dataRepresentation)
  }

  @Test("A TIFF snapshot without a Finder filename is restored as an image")
  func tiffSnapshot() async throws {
    let url = directory.appending(path: "scan.tiff")
    let tiff = try #require(NSImage(data: original)?.tiffRepresentation)
    try tiff.write(to: url)
    let item = HistoryItem(contents: [content(.tiff, tiff), content(.fileURL, url.dataRepresentation)])
    let replacement = try #require(NSImage(data: edited)?.tiffRepresentation)
    try replacement.write(to: url, options: .atomic)
    try markModified(url, after: item.firstCopiedAt)
    await restore(item)
    #expect(pasteboard.data(forType: .tiff) == tiff)
    #expect(pasteboard.data(forType: .fileURL) == nil)
  }

  @Test("Several copied files keep their individual URLs")
  func multipleFiles() async throws {
    let urls = ["first.png", "second.png"].map { directory.appending(path: $0) }
    let item = snapshot(urls[0])
    item.contents.append(content(.fileURL, urls[1].dataRepresentation))
    try overwrite(urls[0], after: item.firstCopiedAt)
    await restore(item)
    let files = pasteboard.pasteboardItems?.compactMap { $0.data(forType: .fileURL) }
    #expect(files == urls.map(\.dataRepresentation))
  }

  @Test("Missing files and non-local URLs are preserved")
  func missingFile() async throws {
    let missing = directory.appending(path: "missing.png")
    await restore(snapshot(missing))
    #expect(pasteboard.data(forType: .fileURL) == missing.dataRepresentation)

    let remote = Data("file://foo.bar".utf8)
    let item = HistoryItem(contents: [
      content(.string, Data("foo".utf8)), content(.tiff, NSImage(data: original)?.tiffRepresentation),
      content(.fileURL, remote)
    ])
    await restore(item)
    #expect(pasteboard.data(forType: .fileURL) == remote)
  }

  @Test("Universal Clipboard and empty image data still need the file")
  func noInlineImage() async throws {
    let url = directory.appending(path: "remote.jpeg")
    let item = HistoryItem(contents: [content(.fileURL, url.dataRepresentation), content(.universalClipboard, Data())])
    try overwrite(url, after: item.firstCopiedAt)
    await restore(item)
    #expect(pasteboard.data(forType: .fileURL) == url.dataRepresentation)
    await restore(snapshot(url, image: Data()))
    #expect(pasteboard.data(forType: .fileURL) == url.dataRepresentation)
  }

  @Test("Removing formatting preserves files with text and checks images without text")
  func withoutFormatting() async throws {
    let url = directory.appending(path: "capture.png")
    let item = snapshot(url)
    try overwrite(url, after: item.firstCopiedAt)
    await restore(item, removeFormatting: true)
    #expect(pasteboard.data(forType: .png) == original)
    #expect(pasteboard.data(forType: .fileURL) == nil)

    item.contents.append(content(.string, Data("caption".utf8)))
    await restore(item)
    #expect(pasteboard.string(forType: .string) == "caption")
    #expect(pasteboard.data(forType: .png) == original)
    #expect(pasteboard.data(forType: .fileURL) == nil)

    await restore(item, removeFormatting: true)
    #expect(pasteboard.string(forType: .string) == "caption")
    #expect(pasteboard.data(forType: .png) == nil)
    #expect(pasteboard.data(forType: .fileURL) == url.dataRepresentation)
  }

  @Test("A slow lookup cannot append a URL or trigger paste after a newer copy")
  func interruptedWrite() async throws {
    let url = directory.appending(path: "snapshot.png")
    try original.write(to: url)
    let writer = ClipboardWriter(pasteboard: pasteboard)
    writer.write(snapshot(url), removeFormatting: false) { Issue.record("Superseded write completed") }
    writer.afterWrite { Issue.record("Pasted a superseded selection") }
    #expect(writer.isWriting(pasteboard.changeCount))
    #expect(pasteboard.data(forType: .png) == original)

    writer.write(snapshot(url), removeFormatting: false) { Issue.record("External copy was overwritten") }
    writer.afterWrite { Issue.record("Pasted an external copy") }
    pasteboard.clearContents()
    pasteboard.setString("newer copy", forType: .string)
    #expect(!writer.isWriting(pasteboard.changeCount))
    try await Task.sleep(for: .milliseconds(150))
    #expect(pasteboard.string(forType: .string) == "newer copy")
    #expect(pasteboard.data(forType: .fileURL) == nil)
  }

  private func snapshot(_ url: URL, image: Data? = nil) -> HistoryItem {
    let item = HistoryItem(contents: [content(.png, image ?? original), content(.fileURL, url.dataRepresentation)])
    item.application = "org.example.capture"
    return item
  }

  private func content(_ type: NSPasteboard.PasteboardType, _ data: Data?) -> HistoryItemContent {
    HistoryItemContent(type: type.rawValue, value: data)
  }

  @discardableResult
  private func overwrite(_ url: URL, after date: Date) throws -> Date {
    try edited.write(to: url)
    return try markModified(url, after: date)
  }

  @discardableResult
  private func markModified(_ url: URL, after date: Date) throws -> Date {
    let modified = date.addingTimeInterval(0.25)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    return modified
  }

  private func restore(_ item: HistoryItem, removeFormatting: Bool = false) async {
    let writer = ClipboardWriter(pasteboard: pasteboard)
    await withCheckedContinuation { continuation in
      var written = false
      writer.write(item, removeFormatting: removeFormatting) { written = true }
      writer.afterWrite {
        #expect(written)
        continuation.resume()
      }
    }
  }
}
