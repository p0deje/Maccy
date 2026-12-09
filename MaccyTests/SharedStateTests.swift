import AppKit
import Testing
@testable import Maccy

@Suite(.serialized)
enum SharedStateTests {}

@MainActor
final class TestClipboard {
  let pasteboard: NSPasteboard
  let clipboard: Clipboard

  init() {
    pasteboard = .withUniqueName()
    clipboard = Clipboard(pasteboard: pasteboard)
  }

  isolated deinit {
    clipboard.stop()
    pasteboard.releaseGlobally()
  }
}
