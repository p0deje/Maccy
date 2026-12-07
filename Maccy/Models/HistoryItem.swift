import AppKit
import Defaults
import Sauce
import SwiftData
import Vision

@Model
class HistoryItem {
  @MainActor
  static var supportedPins: Set<String> {
    // "a" reserved for select all
    // "q" reserved for quit
    // "v" reserved for paste
    // "w" reserved for close window
    // "z" reserved for undo/redo
    // "," reserved for preferences
    // "`" reserved for cycling through windows
    var keys = Set([
      "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l",
      "m", "n", "o", "p", "r", "s", "t", "u", "x", "y",
      "[", "]", ";", "'", ".", "/", "-", "=", "\\"
    ])

    if let deleteKey = KeyChord.deleteKey,
       let character = Sauce.shared.character(for: Int(deleteKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }

    if let pinKey = KeyChord.pinKey,
       let character = Sauce.shared.character(for: Int(pinKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }
    if let previewKey = KeyChord.previewKey,
       let character = Sauce.shared.character(for: Int(previewKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }

    return keys
  }

  // Letters first, then symbols.
  static func sortedPins(_ pins: some Sequence<String>) -> [String] {
    pins.sorted { lhs, rhs in
      let lhsIsLetter = lhs.first?.isLetter ?? false
      let rhsIsLetter = rhs.first?.isLetter ?? false
      return lhsIsLetter == rhsIsLetter ? lhs < rhs : lhsIsLetter
    }
  }

  @MainActor
  static var availablePins: [String] {
    History.shared.availablePins
  }

  @MainActor
  static func availablePins(in items: [HistoryItem]) -> [String] {
    let assignedPins = Set(items.compactMap(\.pin))
    return Array(supportedPins.subtracting(assignedPins))
  }

  @MainActor
  static var randomAvailablePin: String { availablePins.randomElement() ?? "" }

  private static let transientTypes: [String] = [
    NSPasteboard.PasteboardType.modified.rawValue,
    NSPasteboard.PasteboardType.fromMaccy.rawValue,
    NSPasteboard.PasteboardType.linkPresentationMetadata.rawValue,
    NSPasteboard.PasteboardType.customWebKitPasteboardData.rawValue,
    NSPasteboard.PasteboardType.source.rawValue,
    NSPasteboard.PasteboardType.customChromiumWebData.rawValue,
    NSPasteboard.PasteboardType.chromiumSourceUrl.rawValue,
    NSPasteboard.PasteboardType.chromiumSourceToken.rawValue,
    NSPasteboard.PasteboardType.notesRichText.rawValue
  ]
  private static let imageTypes: [NSPasteboard.PasteboardType] = StorageType.images.types

  var application: String?
  var firstCopiedAt: Date = Date.now
  var lastCopiedAt: Date = Date.now
  var numberOfCopies: Int = 1
  var pin: String?
  var title = ""

  @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
  var contents: [HistoryItemContent] = []

  @Transient private var recognitionTask: Task<Void, Never>?
  @Transient private var cachedImageDimensions: (key: String?, size: NSSize?)?

  func cancelRecognition() {
    recognitionTask?.cancel()
    recognitionTask = nil
  }

  init(contents: [HistoryItemContent] = []) {
    self.firstCopiedAt = firstCopiedAt
    self.lastCopiedAt = lastCopiedAt
    self.contents = contents
  }

  func supersedes(_ item: HistoryItem) -> Bool {
    return item.contents
      .filter { content in
        !Self.transientTypes.contains(content.type)
      }
      .allSatisfy { content in
        contents.contains(where: { $0.type == content.type && $0.fingerprint == content.fingerprint })
      }
  }

  @MainActor
  func generateTitle() -> String {
    if let imageSource {
      cancelRecognition()
      recognitionTask = Task { [weak self] in
        let recognizedText = await Self.recognizeText(source: imageSource)
        guard !Task.isCancelled else { return }
        if let recognizedText { self?.title = recognizedText }
        self?.recognitionTask = nil
      }
      return ""
    }

    // 1k characters is trade-off for performance
    var title = previewableText
      .shortened(to: 1_000)
      .removingScalarsUnsafeForTitleLayout()

    if Defaults[.showSpecialSymbols] {
      if let range = title.range(of: "^ +", options: .regularExpression) {
        title = title.replacingOccurrences(of: " ", with: "·", range: range)
      }
      if let range = title.range(of: " +$", options: .regularExpression) {
        title = title.replacingOccurrences(of: " ", with: "·", range: range)
      }
      title = title
        .replacingOccurrences(of: "\n", with: "⏎")
        .replacingOccurrences(of: "\t", with: "⇥")
    } else {
      title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    return title
  }

  var previewableText: String {
    if !fileURLs.isEmpty {
      fileURLs
        .compactMap { $0.absoluteString.removingPercentEncoding }
        .joined(separator: "\n")
    } else if let text = text, !text.isEmpty {
      text
    } else if let rtf = rtf, !rtf.string.isEmpty {
      rtf.string
    } else if let html = html, !html.string.isEmpty {
      html.string
    } else {
      title
    }
  }

  var fileURLs: [URL] {
    guard !universalClipboardText else {
      return []
    }

    return allContentData([.fileURL])
      .compactMap { URL(dataRepresentation: $0, relativeTo: nil, isAbsolute: true) }
  }

  var htmlData: Data? { contentData([.html]) }
  var html: NSAttributedString? {
    guard let data = htmlData else {
      return nil
    }

    return NSAttributedString(html: data, documentAttributes: nil)
  }

  var imageData: Data? {
    var data: Data?
    data = contentData(Self.imageTypes)
    if data == nil, universalClipboardImage, let url = fileURLs.first {
      data = try? Data(contentsOf: url)
    }

    return data
  }

  // Compatibility for callers requesting a full image. The model never retains it.
  var image: NSImage? {
    switch imageSource {
    case .file(let url): return NSImage(contentsOf: url)
    case .data(let data): return NSImage(data: data)
    case nil: return nil
    }
  }

  var hasImage: Bool { imageSource != nil }

  /// The image payload file, or the inline bytes still held after a failed payload write.
  var imageSource: ImageDecoder.Source? {
    if let content = imageContent { return content.payloadSource }
    guard universalClipboardImage, let url = fileURLs.first else { return nil }
    return .file(url)
  }

  var imageURL: URL? {
    if let content = imageContent { return content.payloadURL }
    return universalClipboardImage ? fileURLs.first : nil
  }

  /// Read from the file header, so cache it: list rows and accessibility ask on every view update.
  var imageDimensions: NSSize? {
    let key = imageContent?.payloadKey ?? imageURL?.path
    if let cachedImageDimensions, cachedImageDimensions.key == key {
      return cachedImageDimensions.size
    }
    let size = imageSource.flatMap(ImageDecoder.dimensions(of:))
    cachedImageDimensions = (key, size)
    return size
  }

  var imageByteCount: Int? {
    if let content = imageContent { return content.payloadSize }
    return imageURL.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
  }

  private var imageContent: HistoryItemContent? {
    contents.first {
      Self.imageTypes.contains(NSPasteboard.PasteboardType($0.type)) && $0.hasValue
    }
  }

  func containsContent(_ types: [NSPasteboard.PasteboardType]) -> Bool {
    contents.contains { types.contains(NSPasteboard.PasteboardType($0.type)) && $0.hasValue }
  }

  var rtfData: Data? { contentData([.rtf]) }
  var rtf: NSAttributedString? {
    guard let data = rtfData else {
      return nil
    }

    return NSAttributedString(rtf: data, documentAttributes: nil)
  }

  var text: String? {
    guard let data = contentData([.string]) else {
      return nil
    }

    return String(data: data, encoding: .utf8)
  }

  var modified: Int? {
    guard let data = contentData([.modified]),
          let modified = String(data: data, encoding: .utf8) else {
      return nil
    }

    return Int(modified)
  }

  var fromMaccy: Bool { containsContent([.fromMaccy]) }
  var universalClipboard: Bool { containsContent([.universalClipboard]) }

  private var universalClipboardImage: Bool { universalClipboard && fileURLs.first?.pathExtension == "jpeg" }
  private var universalClipboardText: Bool {
    universalClipboard && containsContent([.html, .tiff, .png, .jpeg, .rtf, .string, .heic])
  }

  private func contentData(_ types: [NSPasteboard.PasteboardType]) -> Data? {
    let content = contents.first(where: { content in
      return types.contains(NSPasteboard.PasteboardType(content.type))
    })

    return content?.value
  }

  private func allContentData(_ types: [NSPasteboard.PasteboardType]) -> [Data] {
    return contents
      .filter { types.contains(NSPasteboard.PasteboardType($0.type)) }
      .compactMap { $0.value }
  }

  nonisolated private static let textRecognitionQueue = DispatchQueue(
    label: "org.p0deje.Maccy.textRecognition",
    qos: .utility
  )

  /// Runs OCR on a dedicated queue so the blocking Vision call never occupies
  /// a thread of Swift's cooperative pool or the main thread.
  nonisolated private static func recognizeText(source: ImageDecoder.Source) async -> String? {
    let cancellation = WorkCancellation()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        textRecognitionQueue.async {
          guard !cancellation.isCancelled else {
            continuation.resume(returning: nil)
            return
          }
          let result = autoreleasepool { performTextRecognition(source: source) }
          continuation.resume(returning: cancellation.isCancelled ? nil : result)
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  nonisolated private static func performTextRecognition(source: ImageDecoder.Source) -> String? {
    // Queue a file reference whenever one exists; a pending OCR request then holds no clipboard bytes.
    let requestHandler: VNImageRequestHandler
    switch source {
    case .file(let url): requestHandler = VNImageRequestHandler(url: url)
    case .data(let data): requestHandler = VNImageRequestHandler(data: data)
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true

    do {
      try requestHandler.perform([request])
    } catch {
      print("Unable to perform the request: \(error).")
      return nil
    }

    guard let observations = request.results else {
      return nil
    }

    return observations
      .compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: "\n")
  }
}
