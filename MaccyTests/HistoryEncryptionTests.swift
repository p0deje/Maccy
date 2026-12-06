import AppKit
import Defaults
import Foundation
import SwiftData
import Testing
@testable import Maccy

extension SharedStateTests {
  @MainActor
  final class HistoryEncryptionTests {
    let savedEncryptHistory = Defaults[.encryptHistory]
    let savedEncryptionApplied = Defaults[.historyEncryptionApplied]

    init() {
      Defaults[.encryptHistory] = false
    }

    deinit {
      Defaults[.encryptHistory] = savedEncryptHistory
      Defaults[.historyEncryptionApplied] = savedEncryptionApplied
    }

    @Test("Data is stored as is while encryption is off")
    func dataUnchangedWhenDisabled() {
      let encryption = HistoryEncryption(keyStore: InMemoryKeyStore())
      let data = Data("secret".utf8)

      #expect(encryption.seal(data) == data)
      #expect(encryption.seal("secret") == "secret")
    }

    @Test("Data round-trips through encryption")
    func dataRoundTrip() throws {
      Defaults[.encryptHistory] = true
      let encryption = HistoryEncryption(keyStore: InMemoryKeyStore())
      let data = Data("secret".utf8)

      let sealed = try #require(encryption.seal(data))
      #expect(HistoryEncryption.isSealed(sealed))
      #expect(sealed.range(of: data) == nil)
      #expect(encryption.open(sealed) == data)
      #expect(encryption.seal(nil) == nil)
    }

    @Test("Title round-trips through encryption")
    func titleRoundTrip() {
      Defaults[.encryptHistory] = true
      let encryption = HistoryEncryption(keyStore: InMemoryKeyStore())

      let sealed = encryption.seal("пароль 🔑")
      #expect(HistoryEncryption.isSealed(sealed))
      #expect(!sealed.contains("пароль"))
      #expect(encryption.open(sealed) == "пароль 🔑")
      #expect(encryption.seal("") == "")
    }

    @Test("Plain values are read as is regardless of the setting")
    func plainValuesStayReadable() {
      Defaults[.encryptHistory] = true
      let encryption = HistoryEncryption(keyStore: InMemoryKeyStore())
      let data = Data("legacy".utf8)

      #expect(encryption.open(data) == data)
      #expect(encryption.open("legacy") == "legacy")
    }

    @Test("Encrypted values are readable after encryption is turned off")
    func sealedValuesReadableWhenDisabled() throws {
      Defaults[.encryptHistory] = true
      let encryption = HistoryEncryption(keyStore: InMemoryKeyStore())
      let sealed = try #require(encryption.seal(Data("secret".utf8)))
      let sealedTitle = encryption.seal("secret")

      Defaults[.encryptHistory] = false
      #expect(encryption.open(sealed) == Data("secret".utf8))
      #expect(encryption.open(sealedTitle) == "secret")
    }

    @Test("Values sealed with another key are not decrypted")
    func wrongKey() throws {
      Defaults[.encryptHistory] = true
      let sealed = try #require(HistoryEncryption(keyStore: InMemoryKeyStore()).seal(Data("secret".utf8)))
      let sealedTitle = HistoryEncryption(keyStore: InMemoryKeyStore()).seal("secret")
      let other = HistoryEncryption(keyStore: InMemoryKeyStore())
      _ = other.seal(Data("other".utf8))

      #expect(other.open(sealed) == nil)
      #expect(other.open(sealedTitle) == "")
    }

    @Test("The key is reused once created")
    func keyIsPersisted() throws {
      Defaults[.encryptHistory] = true
      let store = InMemoryKeyStore()
      let sealed = try #require(HistoryEncryption(keyStore: store).seal(Data("secret".utf8)))

      #expect(HistoryEncryption(keyStore: store).open(sealed) == Data("secret".utf8))
    }

    @Test("Reading does not create a key")
    func openDoesNotCreateKey() {
      let store = InMemoryKeyStore()
      let encryption = HistoryEncryption(keyStore: store)

      #expect(encryption.open(HistoryEncryption.dataHeader + Data(repeating: 1, count: 40)) == nil)
      #expect(store.read() == nil)
    }

    @Test("History items store encrypted title and contents")
    func historyItemIsStoredEncrypted() {
      Defaults[.encryptHistory] = true
      let item = HistoryItem(contents: [
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("secret".utf8))
      ])
      item.plainTitle = item.generateTitle()

      #expect(item.isEncrypted)
      #expect(item.contents.allSatisfy { $0.isEncrypted })
      #expect(item.text == "secret")
      #expect(item.plainTitle == "secret")
    }

    @Test("Toggling encryption re-stores existing history")
    func applyEncryptionSetting() throws {
      let item = HistoryItem(contents: [
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("secret".utf8))
      ])
      Storage.shared.context.insert(item)
      item.plainTitle = item.generateTitle()
      #expect(!item.isEncrypted)

      Defaults[.encryptHistory] = true
      let encryptedCount = try Storage.shared.applyEncryptionSetting()
      #expect(encryptedCount >= 1)
      #expect(item.isEncrypted)
      #expect(item.text == "secret")
      #expect(item.plainTitle == "secret")
      #expect(Defaults[.historyEncryptionApplied])
      let unchangedCount = try Storage.shared.applyEncryptionSetting()
      #expect(unchangedCount == 0)

      Defaults[.encryptHistory] = false
      let decryptedCount = try Storage.shared.applyEncryptionSetting()
      #expect(decryptedCount >= 1)
      #expect(!item.isEncrypted)
      #expect(item.text == "secret")
      #expect(item.plainTitle == "secret")
      #expect(!Defaults[.historyEncryptionApplied])

      Storage.shared.context.delete(item)
      try Storage.shared.context.save()
    }

    @Test("Duplicates are detected between plain and encrypted items")
    func supersedesAcrossEncryptionStates() {
      let plain = HistoryItem(contents: [
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("secret".utf8))
      ])
      Defaults[.encryptHistory] = true
      let encrypted = HistoryItem(contents: [
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("secret".utf8))
      ])

      #expect(encrypted.supersedes(plain))
      #expect(plain.supersedes(encrypted))
    }
  }
}
