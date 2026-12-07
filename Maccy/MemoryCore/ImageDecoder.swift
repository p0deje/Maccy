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

  /// Payload file, or the inline bytes kept when a payload write failed.
  enum Source: Sendable {
    case file(URL)
    case data(Data)
  }

  static func dimensions(of source: Source) -> NSSize? {
    guard let imageSource = makeSource(source),
          let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
          let size = pixelSize(properties) else { return nil }
    return size
  }

  static func dimensions(at url: URL) -> NSSize? { dimensions(of: .file(url)) }

  static func loadThumbnail(from source: Source, fitting size: NSSize, scale: CGFloat) async -> DecodedImage? {
    let cancellation = WorkCancellation()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        queue.async {
          guard !cancellation.isCancelled else {
            continuation.resume(returning: nil)
            return
          }
          let result = decode(source, fitting: size, scale: scale)
          continuation.resume(returning: cancellation.isCancelled ? nil : result)
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  static func thumbnail(from source: Source, fitting size: NSSize, scale: CGFloat = 1) -> NSImage? {
    decode(source, fitting: size, scale: scale)?.makeImage()
  }

  static func thumbnail(at url: URL, fitting size: NSSize, scale: CGFloat = 1) -> NSImage? {
    thumbnail(from: .file(url), fitting: size, scale: scale)
  }

  private static func makeSource(_ source: Source) -> CGImageSource? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    switch source {
    case .file(let url): return CGImageSourceCreateWithURL(url as CFURL, options)
    case .data(let data): return CGImageSourceCreateWithData(data as CFData, options)
    }
  }

  private static func pixelSize(_ properties: [CFString: Any]) -> NSSize? {
    guard let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
          let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
          width.doubleValue > 0, height.doubleValue > 0 else { return nil }
    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    return (5...8).contains(orientation)
      ? NSSize(width: height.doubleValue, height: width.doubleValue)
      : NSSize(width: width.doubleValue, height: height.doubleValue)
  }

  /// Points per pixel, matching how `NSImage` sizes a representation from its DPI metadata.
  /// A 32x32 page written at 144 DPI is a 16x16 point image, as macOS stores @2x pasteboard TIFFs.
  private static func pointScale(_ properties: [CFString: Any]) -> CGFloat {
    guard let dpi = properties[kCGImagePropertyDPIWidth] as? NSNumber, dpi.doubleValue > 0 else { return 1 }
    return max(1, CGFloat(dpi.doubleValue) / 72)
  }

  private static func decode(_ source: Source, fitting size: NSSize, scale: CGFloat) -> DecodedImage? {
    autoreleasepool {
      guard size.width > 0, size.height > 0, scale > 0,
            let imageSource = makeSource(source),
            let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
            let pixels = pixelSize(properties) else { return nil }
      let points = pointScale(properties)
      let logical = NSSize(width: pixels.width / points, height: pixels.height / points)
      guard logical.width > 0, logical.height > 0 else { return nil }
      // Fit in points, like the previous `NSImage.resized(to:)`, then decode enough pixels for the screen.
      let fit = min(1, size.width / logical.width, size.height / logical.height)
      let displaySize = NSSize(width: logical.width * fit, height: logical.height * fit)
      let pixelRatio = min(
        1, displaySize.width * scale / pixels.width, displaySize.height * scale / pixels.height
      )
      let targetWidth = max(1, Int(ceil(pixels.width * pixelRatio)))
      let targetHeight = max(1, Int(ceil(pixels.height * pixelRatio)))
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(targetWidth, targetHeight),
        kCGImageSourceShouldCacheImmediately: true
      ]
      guard var image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
        return nil
      }
      // Some ImageIO decoders round to a native subsampling level. Enforce the final pixel budget.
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
      return DecodedImage(image: image, size: displaySize)
    }
  }
}
