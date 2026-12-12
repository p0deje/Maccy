import AppKit
import Defaults
import ImageIO
import Sauce
import SwiftData
import Vision

enum ThumbnailCache {
  nonisolated static let cacheMaxSize = NSSize(width: 340, height: 200)
  nonisolated static let cacheScale: CGFloat = 2

  nonisolated static func key(hash: String, maxSize: NSSize, scale: CGFloat) -> String {
    let scaleString = String(format: "%.2f", scale)
    return "\(hash)-\(Int(maxSize.width))x\(Int(maxSize.height))-\(scaleString).png"
  }

  nonisolated static func masterKey(hash: String) -> String {
    "\(hash)-master.png"
  }

  nonisolated static func read(key: String) -> Data? {
    try? Data(contentsOf: url(for: key))
  }

  nonisolated static func write(_ data: Data, key: String) {
    try? FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    try? data.write(to: url(for: key), options: .atomic)
  }

  nonisolated static func sweep(validHashes: Set<String>) {
    guard let files = try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    ) else {
      return
    }

    for file in files where file.pathExtension == "png" {
      let hash = file.deletingPathExtension().lastPathComponent.components(separatedBy: "-").first ?? ""
      if !validHashes.contains(hash) {
        try? FileManager.default.removeItem(at: file)
      }
    }
  }

  nonisolated private static func url(for key: String) -> URL {
    directory.appending(path: key)
  }

  nonisolated private static var directory: URL {
    URL.cachesDirectory.appending(path: "org.p0deje.Maccy/thumbnails", directoryHint: .isDirectory)
  }
}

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
  var storedUniversalClipboard: Bool?
  var storedUniversalClipboardImage: Bool?
  var storedHasImage: Bool?
  var storedContentSignatures: String?
  var imageWidth: Double?
  var imageHeight: Double?
  var imageByteCount: Int?
  var imageLogicalWidth: Double?
  var imageLogicalHeight: Double?
  var imageContentHash: String?

  @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
  var contents: [HistoryItemContent] = []

  init(contents: [HistoryItemContent] = []) {
    self.firstCopiedAt = firstCopiedAt
    self.lastCopiedAt = lastCopiedAt
    self.contents = contents
    if !contents.isEmpty {
      refreshContentMetadata()
    }
  }


  var universalClipboard: Bool {
    if storedUniversalClipboard == nil, !contents.isEmpty {
      refreshContentMetadata()
    }

    return storedUniversalClipboard ?? false
  }

  var universalClipboardImage: Bool {
    if storedUniversalClipboardImage == nil, !contents.isEmpty {
      refreshContentMetadata()
    }

    return storedUniversalClipboardImage ?? false
  }

  var hasImage: Bool {
    if storedHasImage == nil, !contents.isEmpty {
      refreshContentMetadata()
    }

    return storedHasImage ?? false
  }

  private var contentSignatureSet: Set<String> {
    if storedContentSignatures == nil, !contents.isEmpty {
      refreshContentMetadata()
    }

    return Self.signatureSet(storedContentSignatures ?? "")
  }

  private static func signatureSet(_ rawValue: String) -> Set<String> {
    Set(rawValue.split(separator: "\n").map(String.init))
  }

  func refreshContentMetadata() {
    storedUniversalClipboard = contents.contains {
      NSPasteboard.PasteboardType($0.type) == .universalClipboard
    }

    storedContentSignatures = contents
      .filter { !Self.transientTypes.contains($0.type) }
      .map { content in
        let hash = content.valueHash ?? content.value.map(HistoryItemContent.hash) ?? ""
        return "\(content.type)\u{1f}\(hash)"
      }
      .sorted()
      .joined(separator: "\n")

    let hasPasteboardImage = contents.contains {
      Self.imageTypes.contains(NSPasteboard.PasteboardType($0.type)) && $0.value?.isEmpty == false
    }

    storedUniversalClipboardImage = false
    if universalClipboard,
       let url = fileURLs.first,
       url.pathExtension == "jpeg",
       FileManager.default.fileExists(atPath: url.path) {
      storedUniversalClipboardImage = true
    }

    storedHasImage = hasPasteboardImage || universalClipboardImage

    imageContentHash = contents.first {
      Self.imageTypes.contains(NSPasteboard.PasteboardType($0.type)) && $0.value?.isEmpty == false
    }.map {
      $0.valueHash ?? $0.value.map(HistoryItemContent.hash) ?? ""
    }

    if imageContentHash == nil,
       universalClipboardImage,
       let url = fileURLs.first,
       let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
      let key = "\(url.path)|\(values.fileSize ?? 0)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
      imageContentHash = HistoryItemContent.hash(Data(key.utf8))
    }

    if let input = imageDataSource {
      if let data = input.data {
        imageByteCount = data.count
      } else if let url = input.fileURL,
                let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
        imageByteCount = size
      } else {
        imageByteCount = nil
      }

      if let dimensions = Self.imageDimensions(data: input.data, fileURL: input.fileURL) {
        imageWidth = Double(dimensions.pixelSize.width)
        imageHeight = Double(dimensions.pixelSize.height)
        imageLogicalWidth = Double(dimensions.logicalSize.width)
        imageLogicalHeight = Double(dimensions.logicalSize.height)
      } else {
        imageWidth = nil
        imageHeight = nil
        imageLogicalWidth = nil
        imageLogicalHeight = nil
      }
    } else {
      imageWidth = nil
      imageHeight = nil
      imageLogicalWidth = nil
      imageLogicalHeight = nil
      imageByteCount = nil
      imageContentHash = nil
    }
  }

  var thumbnailLogicalSize: NSSize? {
    guard let imageLogicalWidth, let imageLogicalHeight else {
      return nil
    }

    return NSSize(width: imageLogicalWidth, height: imageLogicalHeight)
  }

  static func thumbnailOutputSize(logicalSize: NSSize, maxSize: NSSize) -> NSSize? {
    guard logicalSize.width > 0, logicalSize.height > 0 else {
      return nil
    }

    let ratio = min(maxSize.width / logicalSize.width, maxSize.height / logicalSize.height, 1)
    guard ratio.isFinite, ratio > 0 else {
      return nil
    }

    return NSSize(width: logicalSize.width * ratio, height: logicalSize.height * ratio)
  }

  func cacheThumbnail(maxSize: NSSize, scale: CGFloat) {
    guard hasImage,
          let hash = imageContentHash,
          let input = imageDataSource else {
      return
    }

    Self.cacheThumbnail(
      data: input.data,
      fileURL: input.fileURL,
      hash: hash,
      maxSize: maxSize,
      scale: scale
    )
  }

  nonisolated static func cacheThumbnail(
    data: Data?,
    fileURL: URL?,
    hash: String,
    maxSize: NSSize,
    scale: CGFloat
  ) {
    guard let masterData = masterThumbnailData(data: data, fileURL: fileURL, hash: hash),
          let displayData = renderedImageThumbnail(
            data: masterData,
            fileURL: nil,
            maxSize: maxSize,
            scale: scale
          ).flatMap({ pngData($0.image) }) else {
      return
    }

    ThumbnailCache.write(
      displayData,
      key: ThumbnailCache.key(hash: hash, maxSize: maxSize, scale: scale)
    )
  }

  nonisolated static func masterThumbnailData(data: Data?, fileURL: URL?, hash: String) -> Data? {
    let masterKey = ThumbnailCache.masterKey(hash: hash)
    if let data = ThumbnailCache.read(key: masterKey) {
      return data
    }

    guard let data = renderedImageThumbnailData(
      data: data,
      fileURL: fileURL,
      maxSize: ThumbnailCache.cacheMaxSize,
      scale: ThumbnailCache.cacheScale
    ) else {
      return nil
    }

    ThumbnailCache.write(data, key: masterKey)
    return data
  }

  nonisolated static func renderedImageThumbnailData(
    data: Data?,
    fileURL: URL?,
    maxSize: NSSize,
    scale: CGFloat
  ) -> Data? {
    func renderInProcess() -> Data? {
      renderedImageThumbnail(
        data: data,
        fileURL: fileURL,
        maxSize: maxSize,
        scale: scale
      ).flatMap { pngData($0.image) }
    }

    if AppDelegate.isTesting || AppDelegate.isMetadataMigration {
      return renderInProcess()
    }

    guard let executableURL = Bundle.main.executableURL else {
      return renderInProcess()
    }

    var inputURL = fileURL
    var temporaryInputURL: URL?
    if inputURL == nil {
      guard let data else {
        return nil
      }
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".image")
      guard (try? data.write(to: url, options: .atomic)) != nil else {
        return renderInProcess()
      }
      temporaryInputURL = url
      inputURL = url
    }

    guard let inputURL else {
      return nil
    }

    let outputURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
    let process = Process()
    process.executableURL = executableURL
    process.arguments = [
      "--render-image-thumbnail",
      inputURL.path,
      outputURL.path,
      String(Double(maxSize.width)),
      String(Double(maxSize.height)),
      String(Double(scale))
    ]

    var outputData: Data?
    do {
      try process.run()
      process.waitUntilExit()
      if process.terminationReason == .exit && process.terminationStatus == 0 {
        outputData = try? Data(contentsOf: outputURL)
      }
    } catch {
      outputData = nil
    }

    if let temporaryInputURL {
      try? FileManager.default.removeItem(at: temporaryInputURL)
    }
    try? FileManager.default.removeItem(at: outputURL)

    if let outputData, !outputData.isEmpty {
      return outputData
    }

    return renderInProcess()
  }

  nonisolated static func pngData(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      data,
      "public.png" as CFString,
      1,
      nil
    ) else {
      return nil
    }

    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }

    return data as Data
  }

  func supersedes(_ item: HistoryItem) -> Bool {
    if storedContentSignatures != nil, item.storedContentSignatures != nil {
      return item.contentSignatureSet.isSubset(of: contentSignatureSet)
    }

    return item.contents
      .filter { content in
        !Self.transientTypes.contains(content.type)
      }
      .allSatisfy { content in
        contents.contains(where: { existingContent in
          guard existingContent.type == content.type else {
            return false
          }

          if let existingHash = existingContent.valueHash,
             let newHash = content.valueHash {
            return existingHash == newHash
          }

          return existingContent.value == content.value
        })
      }
  }

  @MainActor
  func generateTitle(recognizeText: Bool = true) -> String {
    let pasteboardImageData = contentData(Self.imageTypes)
    let universalClipboardImageURL = universalClipboardImage ? fileURLs.first : nil
    guard pasteboardImageData == nil && universalClipboardImageURL == nil else {
      guard recognizeText else {
        return ""
      }

      Task {
        if let recognizedText = await Self.recognizeText(
          imageData: pasteboardImageData,
          fileURL: universalClipboardImageURL
        ) {
          self.title = recognizedText
        }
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

  var imageDataSource: (data: Data?, fileURL: URL?)? {
    if let data = contentData(Self.imageTypes) {
      return (data, nil)
    }

    if universalClipboardImage, let url = fileURLs.first {
      return (nil, url)
    }

    return nil
  }

  var imagePixelSize: NSSize? {
    if let imageWidth, let imageHeight {
      return NSSize(width: imageWidth, height: imageHeight)
    }

    guard let input = imageDataSource,
          let size = Self.imagePixelSize(data: input.data, fileURL: input.fileURL) else {
      return nil
    }

    return size
  }

  nonisolated static func imagePixelSize(data: Data?, fileURL: URL?) -> NSSize? {
    imageDimensions(data: data, fileURL: fileURL)?.pixelSize
  }

  func imageThumbnail(to maxSize: NSSize, scale: CGFloat) -> NSImage? {
    guard let input = imageDataSource,
          let thumbnail = Self.renderedImageThumbnail(
            data: input.data,
            fileURL: input.fileURL,
            maxSize: maxSize,
            scale: scale
          ) else {
      return nil
    }

    return NSImage(cgImage: thumbnail.image, size: thumbnail.size)
  }

  nonisolated static func renderedImageThumbnail(
    data: Data?,
    fileURL: URL?,
    maxSize: NSSize,
    scale: CGFloat
  ) -> (image: CGImage, size: NSSize)? {
    guard let source = createImageSource(data: data, fileURL: fileURL),
          let dimensions = imageDimensions(source: source),
          dimensions.logicalSize.width > 0,
          dimensions.logicalSize.height > 0 else {
      return nil
    }

    let logicalSize = dimensions.logicalSize
    let ratio = min(maxSize.width / logicalSize.width, maxSize.height / logicalSize.height, 1)
    guard ratio.isFinite, ratio > 0 else {
      return nil
    }

    let outputSize = NSSize(width: logicalSize.width * ratio, height: logicalSize.height * ratio)
    let outputPixelSize = max(outputSize.width, outputSize.height) * max(scale, 1)
    let sourcePixelSize = max(dimensions.pixelSize.width, dimensions.pixelSize.height)
    let maxPixelSize = max(1, min(Int(sourcePixelSize), Int(ceil(outputPixelSize))))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]

    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      return nil
    }

    return (thumbnail, outputSize)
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

  var fromMaccy: Bool { contentData([.fromMaccy]) != nil }

  private var universalClipboardText: Bool {
    universalClipboard && contentData([.html, .tiff, .png, .jpeg, .rtf, .string, .heic]) != nil
  }

  nonisolated private static func imageDimensions(
    data: Data?,
    fileURL: URL?
  ) -> (pixelSize: NSSize, logicalSize: NSSize)? {
    guard let source = createImageSource(data: data, fileURL: fileURL) else {
      return nil
    }

    return imageDimensions(source: source)
  }

  nonisolated private static func imageDimensions(
    source: CGImageSource
  ) -> (pixelSize: NSSize, logicalSize: NSSize)? {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = number(properties[kCGImagePropertyPixelWidth]),
          let height = number(properties[kCGImagePropertyPixelHeight]),
          width > 0,
          height > 0 else {
      return nil
    }

    let dpiWidth = max(number(properties[kCGImagePropertyDPIWidth]) ?? 72, 1)
    let dpiHeight = max(number(properties[kCGImagePropertyDPIHeight]) ?? 72, 1)
    let widthPoints = width * 72 / dpiWidth
    let heightPoints = height * 72 / dpiHeight

    if let orientation = number(properties[kCGImagePropertyOrientation]),
       (5...8).contains(UInt32(orientation)) {
      return (
        pixelSize: NSSize(width: height, height: width),
        logicalSize: NSSize(width: heightPoints, height: widthPoints)
      )
    }

    return (
      pixelSize: NSSize(width: width, height: height),
      logicalSize: NSSize(width: widthPoints, height: heightPoints)
    )
  }

  nonisolated private static func number(_ value: Any?) -> CGFloat? {
    if let number = value as? NSNumber {
      return CGFloat(truncating: number)
    }

    return value as? CGFloat
  }

  nonisolated private static func createImageSource(data: Data?, fileURL: URL?) -> CGImageSource? {
    if let data {
      return CGImageSourceCreateWithData(data as CFData, nil)
    }

    if let fileURL {
      return CGImageSourceCreateWithURL(fileURL as CFURL, nil)
    }

    return nil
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
  nonisolated static func recognizeText(imageData: Data?, fileURL: URL?) async -> String? {
    await withCheckedContinuation { continuation in
      textRecognitionQueue.async {
        continuation.resume(returning: performTextRecognitionInHelper(imageData: imageData, fileURL: fileURL))
      }
    }
  }

  nonisolated private static func performTextRecognitionInHelper(imageData: Data?, fileURL: URL?) -> String? {
    if AppDelegate.isTesting {
      return performTextRecognition(imageData: imageData, fileURL: fileURL)
    }

    guard let executableURL = Bundle.main.executableURL else {
      return performTextRecognition(imageData: imageData, fileURL: fileURL)
    }

    var inputURL = fileURL
    var temporaryInputURL: URL?
    if inputURL == nil {
      guard let imageData else {
        return nil
      }
      let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".image")
      guard (try? imageData.write(to: url, options: .atomic)) != nil else {
        return performTextRecognition(imageData: imageData, fileURL: fileURL)
      }
      temporaryInputURL = url
      inputURL = url
    }

    guard let inputURL else {
      return nil
    }

    let outputURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".txt")
    let process = Process()
    process.executableURL = executableURL
    process.arguments = ["--recognize-image-text", inputURL.path, outputURL.path]

    var helperResult: String??
    do {
      try process.run()
      process.waitUntilExit()
      if process.terminationReason == .exit && process.terminationStatus == 0,
         let text = try? String(contentsOf: outputURL, encoding: .utf8) {
        helperResult = text
      }
    } catch {
      helperResult = nil
    }

    if let temporaryInputURL {
      try? FileManager.default.removeItem(at: temporaryInputURL)
    }
    try? FileManager.default.removeItem(at: outputURL)

    if let helperResult {
      return helperResult
    }

    return performTextRecognition(imageData: imageData, fileURL: fileURL)
  }

  nonisolated static func performTextRecognition(imageData: Data?, fileURL: URL?) -> String? {
    let downsampled = renderedImageThumbnail(
      data: imageData,
      fileURL: fileURL,
      maxSize: NSSize(width: 2048, height: 2048),
      scale: 1
    )?.image
    guard let data = imageData ?? fileURL.flatMap({ try? Data(contentsOf: $0) }) else {
      return nil
    }

    let requestHandler = downsampled.map { VNImageRequestHandler(cgImage: $0) } ?? VNImageRequestHandler(data: data)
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
