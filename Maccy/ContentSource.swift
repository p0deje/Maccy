import AppKit
import ImageIO
import Logging
import SwiftData

/// Tells where the bytes of a content are, so that they can be loaded only when needed and off the main actor.
nonisolated enum ContentSource: Sendable {
  case data(Data)
  case file(URL)
  case payload(digest: String, container: ModelContainer)

  func load() -> Data? {
    switch self {
    case .data(let data):
      return data
    case .file(let url):
      return try? Data(contentsOf: url)
    case .payload(let digest, let container):
      do {
        return try HistoryItemPayload.load(digest, from: container)
      } catch {
        Logger(label: "org.p0deje.Maccy").error("Failed to load payload: \(String(reflecting: error))")
        return nil
      }
    }
  }
}

/// Decodes one image at a time to keep the peak memory usage low.
actor ImageDownsampler {
  static let shared = ImageDownsampler()

  /// Decodes directly to the displayed size. The result doesn't reference the original bytes.
  func image(from source: ContentSource, fitting maxSize: NSSize, scale: CGFloat) -> NSImage? {
    guard !Task.isCancelled else { return nil }

    return autoreleasepool {
      guard let data = source.load(),
            let size = NSImage(data: data)?.size, size.width > 0, size.height > 0,
            let imageSource = CGImageSourceCreateWithData(
              data as CFData,
              [kCGImageSourceShouldCache: false] as CFDictionary
            ) else {
        return nil
      }

      // Don't attempt to size up.
      let ratio = min(1, maxSize.width / size.width, maxSize.height / size.height)
      let fittedSize = NSSize(width: size.width * ratio, height: size.height * ratio)
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: ceil(max(fittedSize.width, fittedSize.height) * scale)
      ]

      return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
        .map { NSImage(cgImage: $0, size: fittedSize) }
    }
  }
}
