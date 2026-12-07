import AppKit
import ImageIO

/// Shared by queued media work so cancelled requests can be skipped before allocating decoder memory.
nonisolated final class WorkCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false
  func cancel() { lock.withLock { cancelled = true } }
  var isCancelled: Bool { lock.withLock { cancelled } }
}

/// Decode straight to the requested pixel size; never retain an original image in a drawing closure.
nonisolated enum ImageDecoder {
  struct DecodedImage: Sendable {
    let image: CGImage
    let size: NSSize
    func makeImage() -> NSImage {
      let bitmap = NSBitmapImageRep(cgImage: image)
      bitmap.size = size
      let result = NSImage(size: size)
      result.addRepresentation(bitmap)
      return result
    }
  }

  private static let queue = DispatchQueue(label: "org.p0deje.Maccy.imageDecoding", qos: .userInitiated)

  static func dimensions(at url: URL) -> NSSize? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
          let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
    return orientedSize(width: width.doubleValue, height: height.doubleValue, properties: properties)
  }

  static func loadThumbnail(at url: URL, fitting size: NSSize, scale: CGFloat) async -> DecodedImage? {
    let cancellation = WorkCancellation()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        queue.async {
          guard !cancellation.isCancelled else {
            continuation.resume(returning: nil)
            return
          }
          let result = decode(at: url, fitting: size, scale: scale)
          continuation.resume(returning: cancellation.isCancelled ? nil : result)
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  static func thumbnail(at url: URL, fitting size: NSSize, scale: CGFloat = 1) -> NSImage? {
    decode(at: url, fitting: size, scale: scale)?.makeImage()
  }

  private static func orientedSize(width: Double, height: Double, properties: [CFString: Any]) -> NSSize {
    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    return (5...8).contains(orientation)
      ? NSSize(width: height, height: width)
      : NSSize(width: width, height: height)
  }

  private static func decode(at url: URL, fitting size: NSSize, scale: CGFloat) -> DecodedImage? {
    autoreleasepool {
      guard size.width > 0, size.height > 0, scale > 0,
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
            let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
      let original = orientedSize(width: width.doubleValue, height: height.doubleValue, properties: properties)
      guard original.width > 0, original.height > 0 else { return nil }
      let ratio = min(1, size.width * scale / original.width, size.height * scale / original.height)
      let pixelLimit = max(1, Int(ceil(max(original.width, original.height) * ratio)))
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
        kCGImageSourceShouldCacheImmediately: true
      ]
      guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
      // Some ImageIO decoders round to a native subsampling level. Enforce the final pixel budget.
      let targetWidth = max(1, Int(ceil(original.width * ratio)))
      let targetHeight = max(1, Int(ceil(original.height * ratio)))
      if image.width > targetWidth || image.height > targetHeight {
        guard let context = CGContext(
          data: nil, width: targetWidth, height: targetHeight, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let resized = context.makeImage() else { return nil }
        image = resized
      }
      let logicalRatio = min(1, size.width / original.width, size.height / original.height)
      return DecodedImage(image: image, size: NSSize(
        width: original.width * logicalRatio, height: original.height * logicalRatio
      ))
    }
  }
}
