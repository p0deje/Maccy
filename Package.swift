// swift-tools-version: 6.2
import PackageDescription
import Foundation

let persistence = ProcessInfo.processInfo.environment["MACCY_PERSISTENCE_TESTS"] == "1"

let package = Package(
  name: "MaccyBackend",
  defaultLocalization: "en",
  platforms: [.macOS(.v14)],
  targets: [
    .target(
      name: "MaccyBackend",
      path: "BackendHarness",
      exclude: persistence ? [] : ["Fixtures.swift", "HistoryItemContent.swift"],
      swiftSettings: [.define("BACKEND_TESTING"), .defaultIsolation(MainActor.self)]
    ),
    .testTarget(name: "MaccyBackendTests", dependencies: ["MaccyBackend"], path: "BackendTests/Tests",
      exclude: persistence ? [] : ["PersistenceTests.swift"])
  ]
)
