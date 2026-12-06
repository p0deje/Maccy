import CryptoKit
import Defaults
import Foundation
import Logging
import os
import Security

// Optional encryption of history at rest.
//
// When `Defaults[.encryptHistory]` is on, `HistoryItem.title` and
// `HistoryItemContent.value` are stored as AES-GCM sealed boxes. The key is
// a random 256-bit key generated on first use and kept in the user's login
// keychain, so encryption needs no password and no user interaction.
//
// Values are tagged with a short header, which lets plain and encrypted
// values live side by side: reading never depends on the current setting,
// only writing does. This keeps the database schema unchanged.
//
// Only CryptoKit and Security frameworks are used (encryption built into
// the operating system), so the app stays exempt from export compliance
// documentation.
nonisolated final class HistoryEncryption: Sendable {
  static let shared: HistoryEncryption = {
    #if DEBUG
    // Keep unit tests away from the user's keychain.
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
      return HistoryEncryption(keyStore: InMemoryKeyStore())
    }
    #endif
    return HistoryEncryption()
  }()

  // A NUL byte never starts plain text, the only kind of content
  // that could otherwise begin with these bytes.
  static let dataHeader = Data([0x00]) + Data("MCE1".utf8)
  // Titles can't use NUL, SQLite strings end at it. U+FDD0 is a Unicode
  // noncharacter, reserved for internal use and never found in copied text.
  static let titleHeader = String(Character(Unicode.Scalar(0xFDD0)!)) + "MCE1:"

  private let keychainService = "org.p0deje.Maccy"
  private let keychainAccount = "history-encryption-key"
  private let logger = Logger(label: "org.p0deje.Maccy")
  private let cachedKey = OSAllocatedUnfairLock<SymmetricKey?>(initialState: nil)
  private let keyStore: KeyStore

  var isEnabled: Bool { Defaults[.encryptHistory] }

  init(keyStore: KeyStore? = nil) {
    self.keyStore = keyStore ?? KeychainKeyStore(service: keychainService, account: keychainAccount)
  }

  static func isSealed(_ data: Data?) -> Bool {
    data?.starts(with: dataHeader) ?? false
  }

  static func isSealed(_ title: String) -> Bool {
    title.hasPrefix(titleHeader)
  }

  // MARK: - Data

  func seal(_ data: Data?) -> Data? {
    guard let data, isEnabled, !Self.isSealed(data) else {
      return data
    }

    guard let key = key(createIfMissing: true) else {
      logger.error("History encryption key is unavailable, storing data unencrypted")
      return data
    }

    do {
      guard let combined = try AES.GCM.seal(data, using: key).combined else {
        return data
      }
      return Self.dataHeader + combined
    } catch {
      logger.error("Failed to encrypt history data: \(error)")
      return data
    }
  }

  func open(_ data: Data?) -> Data? {
    guard let data, Self.isSealed(data) else {
      return data
    }

    guard let key = key(createIfMissing: false) else {
      logger.error("History encryption key is unavailable, cannot decrypt data")
      return nil
    }

    do {
      let box = try AES.GCM.SealedBox(combined: data.dropFirst(Self.dataHeader.count))
      return try AES.GCM.open(box, using: key)
    } catch {
      logger.error("Failed to decrypt history data: \(error)")
      return nil
    }
  }

  // MARK: - Title

  func seal(_ title: String) -> String {
    guard isEnabled, !title.isEmpty, !Self.isSealed(title) else {
      return title
    }

    guard let sealed = seal(Data(title.utf8)), Self.isSealed(sealed) else {
      return title
    }

    return Self.titleHeader + sealed.dropFirst(Self.dataHeader.count).base64EncodedString()
  }

  func open(_ title: String) -> String {
    guard Self.isSealed(title) else {
      return title
    }

    guard let combined = Data(base64Encoded: String(title.dropFirst(Self.titleHeader.count))),
          let data = open(Self.dataHeader + combined) else {
      return ""
    }

    return String(decoding: data, as: UTF8.self)
  }

  // MARK: - Key

  private func key(createIfMissing: Bool) -> SymmetricKey? {
    cachedKey.withLock { cached in
      if let cached {
        return cached
      }

      if let data = keyStore.read() {
        cached = SymmetricKey(data: data)
        return cached
      }

      guard createIfMissing else {
        return nil
      }

      let key = SymmetricKey(size: .bits256)
      let data = key.withUnsafeBytes { Data($0) }
      guard keyStore.write(data) else {
        logger.error("Failed to save history encryption key to keychain")
        return nil
      }

      cached = key
      return key
    }
  }
}

nonisolated protocol KeyStore: Sendable {
  func read() -> Data?
  func write(_ data: Data) -> Bool
}

nonisolated struct KeychainKeyStore: KeyStore {
  let service: String
  let account: String

  private var query: [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account
    ]
  }

  func read() -> Data? {
    var query = query
    query[kSecReturnData] = true
    query[kSecMatchLimit] = kSecMatchLimitOne

    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else {
      return nil
    }

    return result as? Data
  }

  func write(_ data: Data) -> Bool {
    var attributes = query
    attributes[kSecValueData] = data
    attributes[kSecAttrLabel] = "Maccy history encryption key"
    attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    attributes[kSecAttrSynchronizable] = false

    return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
  }
}

#if DEBUG
nonisolated final class InMemoryKeyStore: KeyStore, Sendable {
  private let storage = OSAllocatedUnfairLock<Data?>(initialState: nil)

  func read() -> Data? { storage.withLock { $0 } }

  func write(_ data: Data) -> Bool {
    storage.withLock { $0 = data }
    return true
  }

  func remove() { storage.withLock { $0 = nil } }
}
#endif
