import Foundation
import ImageIO
import Darwin

/// Session-only import of new PNGs from an explicitly selected, dedicated folder.
/// Never accesses the pasteboard, writes a file, or follows a symlink.
struct ScreenshotImportScanner {
  struct Candidate: Equatable {
    let size: Int
    let modified: Date
  }

  static let maximumBytes = 25 * 1024 * 1024
  static let maximumPixels = 40_000_000
  let folder: URL
  private var known: Set<String> = []
  private var pending: [String: Candidate] = [:]
  private var needsBaseline = true
  private var failures: [String: Int] = [:]

  mutating func scan(paused: Bool = false) throws -> [Data] {
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles])
    let names = Set(files.map(\.lastPathComponent))
    if paused || needsBaseline {
      known = names
      pending.removeAll()
      failures.removeAll()
      needsBaseline = paused
      return []
    }
    known.formIntersection(names)
    pending = pending.filter { names.contains($0.key) }
    failures = failures.filter { names.contains($0.key) }
    var attempts = 0
    var output: [Data] = []
    for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      let name = file.lastPathComponent
      guard !known.contains(name) else { continue }
      guard file.pathExtension.lowercased() == "png",
            let meta = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                                                           .fileSizeKey, .contentModificationDateKey]),
            meta.isRegularFile == true, meta.isSymbolicLink == false,
            let bytes = meta.fileSize, bytes <= Self.maximumBytes,
            let modified = meta.contentModificationDate else {
        known.insert(name)
        pending.removeValue(forKey: name)
        continue
      }
      // A newly created, still-empty screenshot may be filled on a later tick.
      guard bytes > 0 else { continue }
      let candidate = Candidate(size: bytes, modified: modified)
      let previous = pending.updateValue(candidate, forKey: name)
      guard previous == candidate else {
        failures.removeValue(forKey: name)
        continue
      }
      // Limit work per scan. Remaining candidates stay queued.
      guard attempts < 2 else { break }
      attempts += 1
      if let data = Self.validatedPNG(file, expectedBytes: bytes) {
        output.append(data)
        known.insert(name)
        pending.removeValue(forKey: name)
        failures.removeValue(forKey: name)
      } else {
        failures[name, default: 0] += 1
        if failures[name, default: 0] >= 3 {
          known.insert(name)
          pending.removeValue(forKey: name)
          failures.removeValue(forKey: name)
        }
      }
    }
    return output
  }

  private static func validatedPNG(_ file: URL, expectedBytes: Int) -> Data? {
    // A malicious or accidental symlink cannot make this read a different file.
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
          info.st_size == expectedBytes,
          let data = try? handle.read(upToCount: maximumBytes + 1),
          data.count == expectedBytes,
          data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetStatus(source) == .statusComplete,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= maximumPixels / height,
          CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { return nil }
    return data
  }
}
