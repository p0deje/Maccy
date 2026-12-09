import AppKit
import Carbon
import XCTest

@MainActor
final class BatchCopyUITests: XCTestCase {
  func testConfiguredShortcutAndManualPlayback() {
    let board = NSPasteboard.withUniqueName()
    let app = XCUIApplication()
    let modifiers = cmdKey | optionKey | shiftKey
    app.launchArguments += ["enable-testing", "-AppleLanguages", "(en)"]
    app.setKeyboardShortcut("batchCopy", keyCode: kVK_ANSI_B, modifiers: modifiers)
    app.setKeyboardShortcut("popup", keyCode: kVK_ANSI_P, modifiers: modifiers)
    app.launchEnvironment["MACCY_TEST_PASTEBOARD"] = board.name.rawValue
    app.launch()
    defer {
      app.terminate()
      board.releaseGlobally()
    }

    let keys: XCUIElement.KeyModifierFlags = [.command, .option, .shift]
    func checkStatus(_ description: String) {
      let item = app.statusItems.matching(NSPredicate(format: "label CONTAINS %@", description)).firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 5), "Expected menu bar status: \(description)")
    }

    app.typeKey("b", modifierFlags: keys)
    checkStatus("0 copied")
    board.clearContents()
    XCTAssertTrue(board.setString("First", forType: .string))
    checkStatus("1 copied")
    board.clearContents()
    XCTAssertTrue(board.setString("Last", forType: .string))
    app.typeKey("b", modifierFlags: keys)
    checkStatus("2 remaining")
    XCTAssertEqual(board.string(forType: .string), "First")

    app.typeKey("p", modifierFlags: keys)
    let copyNext = app.buttons["batch-copy-next"]
    XCTAssertTrue(copyNext.waitForExistence(timeout: 5))
    copyNext.click()
    checkStatus("1 remaining")
    app.typeKey("p", modifierFlags: keys)
    XCTAssertTrue(copyNext.waitForExistence(timeout: 5))
    copyNext.click()
    XCTAssertEqual(board.string(forType: .string), "Last")

    app.typeKey("b", modifierFlags: keys)
    checkStatus("0 copied")
    app.typeKey("p", modifierFlags: keys)
    let cancel = app.buttons["batch-copy-cancel"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    cancel.click()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
  }
}
