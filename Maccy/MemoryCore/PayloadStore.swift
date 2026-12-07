import CryptoKit
import Foundation

/// Immutable, content-addressed payloads. No raw clipboard bytes are cached here.
nonisolated final class PayloadStore: Sendable {
  static let shared: PayloadStore = {
    let testing = CommandLine.arguments.contains("enable-testing") ||
      ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #if BACKEND_TESTING
    let directory = FileManager.default.temporaryDirectory.appending(path: "Maccy-backend-\(UUID())")
    #else
    let directory = testing
      ? FileManager.default.temporaryDirectory.appending(path: "Maccy-tests-\(UUID())")
      : URL.applicationSupportDirectory.appending(path: "Maccy/Payloads")
    #endif
    return PayloadStore(directory: directory)
  }()

  enum Failure: Error { case invalidKey, missingPayload(String) }
  let directory: URL

  init(directory: URL) { self.directory = directory }

  static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  func url(for key: String) throws -> URL {
    guard key.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
      throw Failure.invalidKey
    }
    return directory.appending(path: key)
  }

  @discardableResult
  func write(_ data: Data) throws -> String {
    let key = Self.digest(data)
    let target = try url(for: key)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    if !FileManager.default.fileExists(atPath: target.path) {
      // The database reference is saved only after the atomic payload write succeeds.
      try data.write(to: target, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }
    return key
  }

  func read(_ key: String) throws -> Data {
    try Data(contentsOf: url(for: key))
  }

  func size(of key: String) throws -> Int {
    try url(for: key).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
  }

  /// Run only after database changes have been saved. Shared payloads stay until their last reference disappears.
  @discardableResult
  func collectGarbage(keeping keys: Set<String>) throws -> Int {
    guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    var removed = 0
    for file in files where !keys.contains(file.lastPathComponent) {
      // Ignore temporary files and anything not owned by this store.
      guard (try? url(for: file.lastPathComponent)) != nil else { continue }
      try FileManager.default.removeItem(at: file)
      removed += 1
    }
    return removed
  }

  var diskSize: Int64 {
    guard let files = try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.fileSizeKey]
    ) else { return 0 }
    return files.reduce(0) { total, file in
      total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
  }
}
