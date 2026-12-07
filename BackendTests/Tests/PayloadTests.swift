import AppKit
import Foundation
import SQLite3
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import MaccyBackend

@Suite(.serialized)
@MainActor
struct PayloadTests {
  @Test func roundTripAndDeduplication() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PayloadStore(directory: root)
    let bytes = Data(repeating: 0x42, count: 2_000_000)
    let key = try store.write(bytes)
    #expect(try store.write(bytes) == key)
    #expect(try store.read(key) == bytes)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    #expect(try store.collectGarbage(keeping: [key]) == 0)
    #expect(try store.collectGarbage(keeping: []) == 1)
  }

  @Test func rejectsPathTraversal() throws {
    let store = PayloadStore(directory: FileManager.default.temporaryDirectory)
    #expect(throws: PayloadStore.Failure.self) { try store.url(for: "../clipboard") }
  }

  @Test func missingPayloadAndWriteFailureAreReported() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("file blocking directory creation".utf8).write(to: root)
    let store = PayloadStore(directory: root)
    #expect(throws: (any Error).self) { try store.write(Data([1, 2, 3])) }
    #expect(throws: (any Error).self) { try store.read(String(repeating: "0", count: 64)) }
  }

  @Test func snapshotIncludesWALAndDoesNotModifySource() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source.sqlite")
    let destination = root.appending(path: "destination.sqlite")
    var database: OpaquePointer?
    #expect(sqlite3_open(source.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    #expect(sqlite3_exec(database, "PRAGMA journal_mode=WAL; CREATE TABLE clips (id INTEGER); INSERT INTO clips VALUES (42);", nil, nil, nil) == SQLITE_OK)
    try DatabaseSnapshot.copy(from: source, to: destination)
    var copied: OpaquePointer?
    #expect(sqlite3_open_v2(destination.path, &copied, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
    defer { sqlite3_close(copied) }
    var statement: OpaquePointer?
    #expect(sqlite3_prepare_v2(copied, "SELECT id FROM clips", -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    #expect(sqlite3_step(statement) == SQLITE_ROW)
    #expect(sqlite3_column_int(statement, 0) == 42)
    #expect(sqlite3_exec(database, "INSERT INTO clips VALUES (43)", nil, nil, nil) == SQLITE_OK)
    #expect(throws: (any Error).self) { try DatabaseSnapshot.copy(from: source, to: destination) }
  }

  @Test func thumbnailIsIndependentAndFitsBothDimensions() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
    defer { try? FileManager.default.removeItem(at: root) }
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 3000, pixelsHigh: 2000,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: root)
    #expect(ImageDecoder.dimensions(at: root) == NSSize(width: 3000, height: 2000))
    let image = try #require(ImageDecoder.thumbnail(at: root, fitting: NSSize(width: 340, height: 40), scale: 2))
    let rep = try #require(image.representations.first)
    #expect(rep.pixelsWide <= 120)
    #expect(rep.pixelsHigh <= 80)
    #expect(image.size.height == 40)
    #expect(!image.representations.contains { $0 is NSCustomImageRep })
  }

  @Test func rotatedImageKeepsAspectRatio() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(bitmap.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    #expect(ImageDecoder.dimensions(at: url) == NSSize(width: 100, height: 200))
    let image = try #require(ImageDecoder.thumbnail(at: url, fitting: NSSize(width: 80, height: 40)))
    #expect(image.size == NSSize(width: 20, height: 40))
    let representation = try #require(image.representations.first)
    #expect(representation.pixelsWide <= 20)
    #expect(representation.pixelsHigh <= 40)
    let cancelled = Task {
      await ImageDecoder.loadThumbnail(from: .file(url), fitting: NSSize(width: 80, height: 40), scale: 1)
    }
    cancelled.cancel()
    #expect(await cancelled.value == nil)
  }

  /// macOS writes a Retina screenshot's pasteboard TIFF as a 2x page tagged 144 DPI. `dimensions` keeps
  /// reporting pixels, as the preview's "Dimensions" row always did, but fitting happens in points so a
  /// 32-point image is not scaled up to 64.
  @Test func highDPIImageIsFittedInPoints() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).tiff")
    defer { try? FileManager.default.removeItem(at: url) }
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    bitmap.size = NSSize(width: 32, height: 32)
    let image = NSImage(size: NSSize(width: 32, height: 32))
    image.addRepresentation(bitmap)
    try #require(image.tiffRepresentation).write(to: url)
    #expect(ImageDecoder.dimensions(at: url) == NSSize(width: 64, height: 64))
    // 32 points fits inside the 340x40 point thumbnail box, so the image keeps its own size.
    let thumbnail = try #require(ImageDecoder.thumbnail(at: url, fitting: NSSize(width: 340, height: 40)))
    #expect(thumbnail.size == NSSize(width: 32, height: 32))
    #expect(try #require(thumbnail.representations.first).pixelsWide <= 32)
  }

  /// A failed payload write keeps the bytes inline; decoding has to work without a file.
  @Test func decodesFromInlineData() throws {
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(ImageDecoder.dimensions(of: .data(png)) == NSSize(width: 200, height: 100))
    let image = try #require(ImageDecoder.thumbnail(from: .data(png), fitting: NSSize(width: 80, height: 40)))
    #expect(image.size == NSSize(width: 80, height: 40))
  }
}
