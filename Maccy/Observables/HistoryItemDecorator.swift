import AppKit.NSWorkspace
import Defaults
import Foundation
import Observation
import Sauce

@Observable
class HistoryItemDecorator: Identifiable, Hashable, HasVisibility {
  private static let previewMaxParagraphSize = 10_000

  static func == (lhs: HistoryItemDecorator, rhs: HistoryItemDecorator) -> Bool {
    return lhs.id == rhs.id
  }

  static var previewImageSize: NSSize { NSScreen.forPopup?.visibleFrame.size ?? NSSize(width: 2048, height: 1536) }
  static var thumbnailImageSize: NSSize { NSSize(width: 340, height: Defaults[.imageMaxHeight]) }

  let id = UUID()

  var title: String = ""
  var attributedTitle: AttributedString?

  var isVisible: Bool = true
  var selectionIndex: Int = -1
  var isSelected: Bool {
    return selectionIndex != -1
  }
  var shortcuts: [KeyShortcut] = []

  var application: String? {
    if item.universalClipboard {
      return "iCloud"
    }

    guard let bundle = item.application,
      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
    else {
      return nil
    }

    return url.deletingPathExtension().lastPathComponent
  }

  var hasImage: Bool { item.hasImage }
  var hasFileURLs: Bool { !item.fileURLs.isEmpty }
  var hasPlainText: Bool { item.containsContent([.string]) }
  var hasRichText: Bool { item.containsContent([.rtf, .html]) }

  var previewImageGenerationTask: Task<(), Error>?
  var thumbnailImageGenerationTask: Task<(), Error>?
  var previewImage: NSImage?
  // Only a selected preview/editor asks for text. Constructing the history list never reads bodies.
  // Cached once read: a preview body, the editor and the menu bar title all ask repeatedly,
  // and every miss is a payload read plus a full String copy on the main thread.
  var previewText: SizedString {
    let version = contentsVersion
    if let cachedPreviewText, cachedPreviewText.version == version {
      return cachedPreviewText.text
    }
    let text = SizedString(item.previewableText, maxParagraphBytes: Self.previewMaxParagraphSize)
    cachedPreviewText = (version, text)
    return text
  }

  @ObservationIgnored
  private var cachedPreviewText: (version: Int, text: SizedString)?

  /// Changes whenever a content is added, removed, edited or externalized. Reads no payload bytes.
  private var contentsVersion: Int {
    var hasher = Hasher()
    for content in item.contents {
      hasher.combine(content.type)
      hasher.combine(content.payloadKey)
      hasher.combine(content.payloadSize)
    }
    return hasher.finalize()
  }

  var thumbnailImage: NSImage?
  var applicationImage: ApplicationImage

  var imageSize: String? {
    item.imageByteCount.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
  }

  // 10k characters seems to be more than enough on large displays
  var text: String { previewText.string.shortened(to: 10_000) }

  var isPinned: Bool { item.pin != nil }
  var isUnpinned: Bool { item.pin == nil }

  func hash(into hasher: inout Hasher) {
    // We need to hash title and attributedTitle, so SwiftUI knows it needs to update the view if they chage
    hasher.combine(id)
    hasher.combine(title)
    hasher.combine(attributedTitle)
  }

  private(set) var item: HistoryItem

  var multiSelectionIndex: Int? {
    guard selectionIndex >= 0, AppState.shared.navigator.isMultiSelectInProgress else {
      return nil
    }
    return selectionIndex
  }

  // Describe the complete item independently of its potentially truncated visual content.
  var accessibilityLabel: String {
    var parts: [String] = []
    if hasImage, let size = item.imageDimensions {
      parts.append(
        String(
          format: NSLocalizedString("history_item_image_accessibility_label_no_app", comment: ""),
          Int(size.width),
          Int(size.height)
        )
      )
    } else {
      parts.append(title)
    }
    if let application = application {
      parts.append(application)
    }
    if isPinned {
      parts.append(NSLocalizedString("history_item_pinned_accessibility_value", comment: ""))
    }
    if let index = multiSelectionIndex {
      parts.append(
        String(
          format: NSLocalizedString("history_item_selected_accessibility_value", comment: ""),
          index + 1,
          AppState.shared.navigator.selection.count
        )
      )
    }
    return parts.joined(separator: ", ")
  }

  init(_ item: HistoryItem, shortcuts: [KeyShortcut] = []) {
    self.item = item
    self.shortcuts = shortcuts
    self.title = item.title
    self.applicationImage = ApplicationImageCache.shared.getImage(item: item)

    synchronizeItemPin()
    synchronizeItemTitle()
  }

  @MainActor
  func ensureThumbnailImage() {
    guard thumbnailImage == nil, thumbnailImageGenerationTask == nil,
          let source = item.imageSource else { return }
    thumbnailImageGenerationTask = Task { [weak self] in
      let decoded = await ImageDecoder.loadThumbnail(
        from: source, fitting: Self.thumbnailImageSize, scale: NSScreen.forPopup?.backingScaleFactor ?? 1
      )
      guard !Task.isCancelled, let self else { return }
      thumbnailImage = decoded?.makeImage()
      thumbnailImageGenerationTask = nil
    }
  }

  @MainActor
  func ensurePreviewImage() {
    guard previewImage == nil, previewImageGenerationTask == nil,
          let source = item.imageSource else { return }
    previewImageGenerationTask = Task { [weak self] in
      let decoded = await ImageDecoder.loadThumbnail(
        from: source, fitting: Self.previewImageSize, scale: NSScreen.forPopup?.backingScaleFactor ?? 1
      )
      guard !Task.isCancelled, let self else { return }
      previewImage = decoded?.makeImage()
      previewImageGenerationTask = nil
    }
  }

  @MainActor
  func asyncGetPreviewImage() async -> NSImage? {
    if let image = previewImage { return image }
    ensurePreviewImage()
    _ = await previewImageGenerationTask?.result
    return previewImage
  }

  @MainActor
  func cleanupThumbnail() {
    thumbnailImageGenerationTask?.cancel()
    thumbnailImageGenerationTask = nil
    thumbnailImage = nil
  }

  @MainActor
  func cleanupPreview() {
    previewImageGenerationTask?.cancel()
    previewImageGenerationTask = nil
    previewImage = nil
  }

  @MainActor
  func cleanupImages() {
    cleanupThumbnail()
    cleanupPreview()
  }

  @MainActor
  func sizeImages() {
    guard let source = item.imageSource else { return }
    previewImage = ImageDecoder.thumbnail(from: source, fitting: Self.previewImageSize)
    thumbnailImage = ImageDecoder.thumbnail(from: source, fitting: Self.thumbnailImageSize)
  }

  func highlight(_ query: String, _ ranges: [Range<String.Index>]) {
    guard !query.isEmpty, !title.isEmpty else {
      attributedTitle = nil
      return
    }

    var attributedString = AttributedString(title.shortened(to: 500))
    for range in ranges {
      if let lowerBound = AttributedString.Index(range.lowerBound, within: attributedString),
         let upperBound = AttributedString.Index(range.upperBound, within: attributedString) {
        switch Defaults[.highlightMatch] {
        case .bold:
          attributedString[lowerBound..<upperBound].font = .bold(.body)()
        case .italic:
          attributedString[lowerBound..<upperBound].font = .italic(.body)()
        case .underline:
          attributedString[lowerBound..<upperBound].underlineStyle = .single
        default:
          attributedString[lowerBound..<upperBound].backgroundColor = .findHighlightColor
          attributedString[lowerBound..<upperBound].foregroundColor = .black
        }
      }
    }

    attributedTitle = attributedString
  }

  private func synchronizeItemPin() {
    _ = withObservationTracking {
      item.pin
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        if let pin = self.item.pin {
          self.shortcuts = KeyShortcut.create(character: pin)
        }
        // History assigns numeric shortcuts when unpinning. Preserve them when
        // this observation callback runs after the history has been updated.
        self.synchronizeItemPin()
      }
    }
  }

  private func synchronizeItemTitle() {
    _ = withObservationTracking {
      item.title
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        self.title = self.item.title
        self.synchronizeItemTitle()
      }
    }
  }

}
