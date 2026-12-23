import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import Maccy

@MainActor
struct ScreenshotImportScannerTests {
  @Test("Saved PNG ingestion, validation, limits, and pause")
  func scannerLifecycle() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    func png(_ name: String) throws {
      let image = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                            bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
      let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL,
                                                "public.png" as CFString, 1, nil)!
      CGImageDestinationAddImage(dest, image, nil)
      precondition(CGImageDestinationFinalize(dest))
    }
    func expect(_ condition: Bool, _ label: String) {
      #expect(condition, Comment(rawValue: label))
    }
    try png("old.png")
    var scanner = ScreenshotImportScanner(folder: folder)
    expect(try scanner.scan().isEmpty, "existing images excluded")
    try png("new.png")
    expect(try scanner.scan().isEmpty, "wait for stable file")
    expect(try scanner.scan().count == 1, "new PNG imported")
    expect(try scanner.scan().isEmpty, "already imported file not repeated")
    try png("paused.png")
    expect(try scanner.scan(paused: true).isEmpty, "paused capture suppressed")
    try png("during-pause.png")
    expect(try scanner.scan().isEmpty, "resume re-baselines without backlog")
    try png("after-resume.png")
    _ = try scanner.scan()
    expect(try scanner.scan().count == 1, "new capture after resume")
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.png"),
                                               withDestinationURL: folder.appendingPathComponent("old.png"))
    try Data("not an image".utf8).write(to: folder.appendingPathComponent("fake.png"))
    try Data("not a PNG".utf8).write(to: folder.appendingPathComponent("notes.txt"))
    _ = try scanner.scan()
    expect(try scanner.scan().isEmpty, "symlink, corrupt PNG and text rejected")
    try png("batch1.png")
    try png("batch2.png")
    try png("batch3.png")
    _ = try scanner.scan()
    expect(try scanner.scan().count == 2, "bounded per-scan imports")
    expect(try scanner.scan().count == 1, "remaining image imported next scan")
    let slow = folder.appendingPathComponent("slow.png")
    try Data().write(to: slow)
    expect(try scanner.scan().isEmpty, "empty file waits")
    try png("slow.png")
    expect(try scanner.scan().isEmpty, "completed file must settle")
    expect(try scanner.scan().count == 1, "slow-created screenshot imported")
    let oversized = folder.appendingPathComponent("oversized.png")
    try Data(count: ScreenshotImportScanner.maximumBytes + 1).write(to: oversized)
    expect(try scanner.scan().isEmpty, "oversized file excluded")
    try png("before-pause.png")
    _ = try scanner.scan()
    expect(try scanner.scan(paused: true).isEmpty, "pause discards pending screenshot")
    expect(try scanner.scan().isEmpty, "pending capture not replayed")
  }
}
