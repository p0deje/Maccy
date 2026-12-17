import Defaults
import SwiftUI

struct HistoryItemView: View {
  @Bindable var item: HistoryItemDecorator
  var previous: HistoryItemDecorator?
  var next: HistoryItemDecorator?
  var index: Int

  private var selectionAppearance: SelectionAppearance {
    let previousSelected = previous?.isSelected ?? false
    let nextSelected = next?.isSelected ?? false
    switch (previousSelected, nextSelected) {
    case (true, false):
      return .topConnection
    case (false, true):
      return .bottomConnection
    case (true, true):
      return .topBottomConnection
    default:
      return .none
    }
  }

  @Default(.showHexColorSwatch) private var showHexColorSwatch
  @Environment(AppState.self) private var appState
  @State private var hoveringDelete = false

  private var colorSwatchImage: NSImage? {
    guard showHexColorSwatch else { return nil }
    return ColorImage.from(item.title)
  }

  private func performSelect() {
    if NSEvent.modifierFlags.contains(.command) && appState.multiSelectionEnabled {
      appState.navigator.addToSelection(item: item)
    } else {
      let flags = NSEvent.ModifierFlags.currentModifierFlags
      Task {
        appState.history.select(item, flags: flags)
      }
    }
  }

  private func performDelete() {
    guard appState.history.items.contains(item) else { return }

    let navigator = appState.navigator
    if navigator.hoverSelectionWhileKeyboardNavigating == item.id {
      navigator.hoverSelectionWhileKeyboardNavigating = nil
    }
    if item.isSelected {
      if navigator.selection.count == 1 {
        appState.deleteSelection()
        return
      }
      // Toggle just this item out of a multiple selection before removing it.
      navigator.addToSelection(item: item)
    }
    appState.history.delete(item)
  }

  var body: some View {
    HStack(spacing: 2) {
      copyArea
      Button(role: .destructive, action: performDelete) {
        Image(systemName: hoveringDelete ? "trash.fill" : "trash")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(hoveringDelete ? Color.red : .secondary)
          .frame(width: 24, height: Popup.itemHeight)
          .background(hoveringDelete ? Color.red.opacity(0.12) : .clear, in: .rect(cornerRadius: Popup.cornerRadius))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .excludeFromWindowMovableByBackground()
      .accessibilityIdentifier("delete-history-item")
      .accessibilityLabel(Text("history_item_delete_action"))
      .accessibilityHint(Text(item.accessibilityLabel))
      .help(Text("history_item_delete_action"))
      .onHover { hoveringDelete = $0 }
      .padding(.trailing, 4)
    }
  }

  private var copyArea: some View {
    ListItemView(
      id: item.id,
      selectionId: item.id,
      appIcon: item.applicationImage,
      image: item.thumbnailImage,
      accessoryImage: item.thumbnailImage != nil ? nil : colorSwatchImage,
      attributedTitle: item.attributedTitle,
      shortcuts: item.shortcuts,
      isSelected: item.isSelected,
      selectionIndex: item.multiSelectionIndex,
      selectionAppearance: selectionAppearance,
      accessibilityLabel: item.accessibilityLabel
    ) {
      Text(verbatim: item.title)
    }
    .accessibilityIdentifier("copy-history-item")
    .buttonAction(performSelect)
    .onAppear {
      item.ensureThumbnailImage()
    }
    .accessibilityAction(named: Text(item.isPinned ? "history_item_unpin_action" : "history_item_pin_action")) {
      appState.history.togglePin(item)
    }
    .accessibilityAction(named: Text("history_item_delete_action")) {
      performDelete()
    }
  }
}
