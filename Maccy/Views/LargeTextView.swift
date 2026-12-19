import AppKit
import Observation
import SwiftUI

struct LargeTextView: NSViewRepresentable {
  @Environment(\.isEnabled) private var isEnabled

  private let previewText: String?
  private let highlightRanges: [Range<String.Index>]
  private let highlightStyle: HighlightMatch
  private let editorState: EditorState?
  private let isEditableOverwrite: Bool
  private var accessibilityLabel: String?
  private var onCancel: (() -> Void)?

  private var isEditable: Bool { isEditableOverwrite && editorState != nil }

  init(
    text: String,
    highlightRanges: [Range<String.Index>] = [],
    highlightStyle: HighlightMatch = .color,
    accessibilityLabel: String? = nil
  ) {
    self.isEditableOverwrite = false
    self.previewText = text
    self.highlightRanges = highlightRanges
    self.highlightStyle = highlightStyle
    self.editorState = nil
    self.accessibilityLabel = accessibilityLabel
  }

  init(
    editorState: EditorState,
    isEditable: Bool = true,
    accessibilityLabel: String? = nil,
    onCancel: (() -> Void)? = nil
  ) {
    self.isEditableOverwrite = isEditable
    self.previewText = nil
    self.highlightRanges = []
    self.highlightStyle = .color
    self.editorState = editorState
    self.accessibilityLabel = accessibilityLabel
    self.onCancel = onCancel
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  func makeNSView(context: Context) -> NSScrollView {
    let textColor: NSColor = isEnabled ? .labelColor : .disabledControlTextColor
    let scrollView = Self.makeScrollView(
      text: editorState?.text ?? previewText ?? "",
      isEditable: isEditable,
      accessibilityLabel: accessibilityLabel,
      textColor: textColor
    )
    if let textView = scrollView.documentView as? NSTextView {
      textView.delegate = context.coordinator
      editorState?.textView = textView
      if !isEditable, !highlightRanges.isEmpty {
        Self.applyPreviewText(
          previewText ?? "",
          highlightRanges: highlightRanges,
          highlightStyle: highlightStyle,
          textColor: textColor,
          to: textView
        )
      }
    }
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    let previousEditorState = context.coordinator.parent.editorState
    context.coordinator.parent = self
    guard let textView = scrollView.documentView as? NSTextView else { return }

    let textColor: NSColor = isEnabled ? .labelColor : .disabledControlTextColor
    textView.isEditable = isEditable
    textView.isSelectable = isEditable
    textView.allowsUndo = isEditable
    textView.setAccessibilityLabel(accessibilityLabel)

    if previousEditorState !== editorState {
      previousEditorState?.detach()
      textView.textColor = textColor
      textView.string = editorState?.text ?? previewText ?? ""
      editorState?.textView = textView
    }

    // The native text view owns editable content until it is saved. SwiftUI
    // updates must not copy the text or replace its storage after each edit.
    if isEditable {
      textView.textColor = textColor
      return
    }

    let coordinator = context.coordinator
    guard coordinator.lastPreviewText != previewText
      || coordinator.lastHighlightRanges != highlightRanges
      || coordinator.lastHighlightStyle != highlightStyle
      || coordinator.lastIsEnabled != isEnabled else {
      return
    }
    coordinator.lastPreviewText = previewText
    coordinator.lastHighlightRanges = highlightRanges
    coordinator.lastHighlightStyle = highlightStyle
    coordinator.lastIsEnabled = isEnabled
    Self.applyPreviewText(
      previewText ?? "",
      highlightRanges: highlightRanges,
      highlightStyle: highlightStyle,
      textColor: textColor,
      to: textView
    )
  }

  static func applyPreviewText(
    _ text: String,
    highlightRanges: [Range<String.Index>],
    highlightStyle: HighlightMatch,
    textColor: NSColor,
    to textView: NSTextView
  ) {
    let baseFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    let attributed = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: baseFont,
        .foregroundColor: textColor
      ]
    )
    if highlightRanges.isEmpty {
      textView.isRichText = false
      textView.font = baseFont
      textView.textColor = textColor
      textView.textStorage?.setAttributedString(attributed)
      return
    }

    highlightStyle.apply(to: attributed, in: text, ranges: highlightRanges, baseFont: baseFont)
    textView.isRichText = true
    textView.textStorage?.setAttributedString(attributed)
  }

  static func dismantleNSView(
    _ scrollView: NSScrollView,
    coordinator: Coordinator
  ) {
    coordinator.parent.editorState?.detach()
    (scrollView.documentView as? NSTextView)?.delegate = nil
  }

  static func makeScrollView(
    text: String,
    isEditable: Bool = false,
    accessibilityLabel: String? = nil,
    textColor: NSColor = .labelColor
  ) -> NSScrollView {
    let textView = NSTextView(usingTextLayoutManager: true)
    textView.isEditable = isEditable
    textView.isSelectable = isEditable
    textView.allowsUndo = isEditable
    textView.setAccessibilityLabel(accessibilityLabel)
    textView.isRichText = false
    textView.drawsBackground = false
    textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    textView.textColor = textColor
    textView.textContainerInset = .zero
    textView.minSize = .zero
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.lineFragmentPadding = 0
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.heightTracksTextView = false
    textView.string = text

    let scrollView = NSScrollView()
    scrollView.documentView = textView
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = false
    return scrollView
  }

  @Observable
  final class EditorState: NSObject {
    private(set) var hasChanges = false

    @ObservationIgnored private var storedText: String
    @ObservationIgnored fileprivate weak var textView: NSTextView?
    fileprivate let undoManager = UndoManager()

    var text: String { textView?.string ?? storedText }

    init(text: String) {
      self.storedText = text
      super.init()

      for name in [
        Notification.Name.NSUndoManagerDidUndoChange,
        .NSUndoManagerDidRedoChange,
      ] {
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(undoHistoryDidChange(_:)),
          name: name,
          object: undoManager
        )
      }
    }

    isolated deinit {
      NotificationCenter.default.removeObserver(self)
    }

    fileprivate func markChanged() {
      hasChanges = true
    }

    fileprivate func detach() {
      storedText = text
      textView = nil
    }

    @objc private func undoHistoryDidChange(_ notification: Notification) {
      hasChanges = undoManager.canUndo
    }
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: LargeTextView
    var lastPreviewText: String?
    var lastHighlightRanges: [Range<String.Index>]
    var lastHighlightStyle: HighlightMatch
    var lastIsEnabled: Bool?

    init(_ parent: LargeTextView) {
      self.parent = parent
      self.lastPreviewText = parent.previewText
      self.lastHighlightRanges = parent.highlightRanges
      self.lastHighlightStyle = parent.highlightStyle
    }

    func textDidChange(_ notification: Notification) {
      parent.editorState?.markChanged()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
      parent.editorState?.undoManager
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector)
      -> Bool
    {
      guard parent.isEditable, !textView.hasMarkedText() else { return false }

      if commandSelector == #selector(NSResponder.cancelOperation(_:)),
        let onCancel = parent.onCancel
      {
        onCancel()
        return true
      }

      return false
    }
  }
}
