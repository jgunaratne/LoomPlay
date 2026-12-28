import SwiftUI

/// Choosing several rows at once. `selection` is nil until the user holds a row.
struct SelectionToolbar: ToolbarContent {
  @Binding var selection: Set<String>?
  let library: MusicLibrary
  let songs: (Set<String>) -> [Song]

  var body: some ToolbarContent {
    if let chosen = selection {
      let picked = songs(chosen)
      let remote = picked.filter(\.isRemote)
      ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { selection = nil } }
      ToolbarItemGroup(placement: .bottomBar) {
        AddToPlaylistMenu(store: library.playlists, songs: picked) { selection = nil }
          .disabled(picked.isEmpty)
        Spacer()
        Text("\(chosen.count) selected").font(.subheadline).fixedSize()
        Spacer()
        if !remote.isEmpty {
          Button("Remove downloads", systemImage: "trash") {
            library.downloads.remove(remote)
            selection = nil
          }.disabled(remote.allSatisfy { library.downloads.items[$0.id] == nil })
          Button("Download", systemImage: "arrow.down.circle") {
            library.downloads.add(remote)
            selection = nil
          }
        }
      }
    }
  }
}

extension View {
  /// Gives the selection bar the bottom of the screen.
  func selectionLayout(isSelecting: Bool, library: MusicLibrary) -> some View {
    onChange(of: isSelecting) { library.isSelecting = isSelecting }
      .onDisappear { library.isSelecting = false }
  }
}

/// Taps run the button's action. Holding starts a selection instead.
struct HoldButtonStyle: PrimitiveButtonStyle {
  let onHold: () -> Void
  @State private var isPressed = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.contentShape(Rectangle()).opacity(isPressed ? 0.6 : 1)
      .onTapGesture { configuration.trigger() }
      .onLongPressGesture(minimumDuration: 0.4) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onHold()
      } onPressingChanged: {
        isPressed = $0
      }
      .accessibilityAction(named: "Select", onHold)
  }
}

/// A row that opens another page, or can be chosen once a selection has started.
struct OpenRow<Content: View>: View {
  let id: String
  @Binding var selection: Set<String>?
  let open: () -> Void
  @ViewBuilder let content: Content

  var body: some View {
    if selection != nil {
      SelectableRow(id: id, selection: $selection) { content }
    } else {
      Button(action: open) {
        HStack(spacing: 8) {
          content.frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
      }.buttonStyle(HoldButtonStyle { selection = [id] })
    }
  }
}

struct SelectableRow<Content: View>: View {
  let id: String
  @Binding var selection: Set<String>?
  @ViewBuilder let content: Content

  var body: some View {
    let isChosen = selection?.contains(id) == true
    Button {
      if isChosen { selection?.remove(id) } else { selection?.insert(id) }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").font(.title3)
          .foregroundStyle(Color.brand).accessibilityHidden(true)
        content
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
  }
}
