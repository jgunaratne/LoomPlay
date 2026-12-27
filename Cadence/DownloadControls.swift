import SwiftUI

struct ProgressRing: View {
  let fraction: Double
  var size: CGFloat = 24

  var body: some View {
    ZStack {
      Circle().stroke(Color.brand.opacity(0.2), lineWidth: size / 8)
      Circle().trim(from: 0, to: fraction)
        .stroke(
          LinearGradient(colors: [.pink, .orange], startPoint: .top, endPoint: .bottom),
          style: StrokeStyle(lineWidth: size / 8, lineCap: .round)
        )
        .rotationEffect(.degrees(-90))
    }
    .padding(size / 16).frame(width: size, height: size)
    .accessibilityElement().accessibilityLabel("Downloading")
    .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
  }
}

/// Shows one song's download, or the combined state of an album's.
struct DownloadBadge: View {
  let downloads: Downloads
  let songs: [Song]

  private var state: Downloads.Item.State? {
    let states = songs.map { downloads.items[$0.id]?.state }
    if states.contains(.waiting) { return .waiting }
    if states.contains(.failed) { return .failed }
    return states.contains(nil) ? nil : .ready
  }

  var body: some View {
    switch state {
    case .ready:
      Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.brand)
        .accessibilityLabel("Downloaded")
    case .waiting: ProgressRing(fraction: downloads.fractionDone(of: songs))
    case .failed:
      Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
        .accessibilityLabel("Download failed")
    case nil: EmptyView()
    }
  }
}

struct DownloadButton: View {
  let title: LocalizedStringKey
  let downloads: Downloads
  let songs: [Song]

  var body: some View {
    let states = songs.map { downloads.items[$0.id]?.state }
    if states.allSatisfy({ $0 == .ready }) {
      Button("Remove download", systemImage: "trash") { downloads.remove(songs) }
        .buttonStyle(.glass)
    } else if states.contains(.waiting) {
      HStack(spacing: 12) {
        ProgressRing(fraction: downloads.fractionDone(of: songs), size: 44)
        Text("\(states.count { $0 == .ready }) of \(states.count { $0 != nil }) downloaded")
          .font(.callout.monospacedDigit())
        Button("Cancel") {
          downloads.remove(songs.filter { downloads.items[$0.id]?.state == .waiting })
        }.buttonStyle(.glass).accessibilityLabel("Cancel download")
      }
    } else {
      Button(title, systemImage: "arrow.down.circle") { downloads.add(songs) }
        .buttonStyle(.glass)
    }
  }
}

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

/// Explains the list when Plex can't be reached. Shows nothing the rest of the time.
struct ConnectionNote: View {
  let library: MusicLibrary

  var isNeeded: Bool {
    library.client != nil && library.connection.isLost
      && (library.source == .plex || library.switchedAutomatically)
  }

  var body: some View {
    if isNeeded {
      HStack {
        Label(
          library.source == .device
            ? "Plex is out of reach. Showing music on this iPhone." : "Can’t reach Plex",
          systemImage: "wifi.slash"
        ).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        Button("Try again") { library.retryPlex() }.buttonStyle(.glass)
      }
    }
  }
}

/// Settings shown with the Plex connection.
struct DownloadSettings: View {
  let downloads: Downloads
  @State private var confirmRemoval = false

  var body: some View {
    Section {
      Toggle(
        "Save songs as I play them",
        isOn: Binding(
          get: { downloads.savesWhilePlaying }, set: { downloads.savesWhilePlaying = $0 }))
      Toggle(
        "Download over cellular",
        isOn: Binding(get: { downloads.usesCellular }, set: { downloads.usesCellular = $0 }))
      if !downloads.items.isEmpty {
        LabeledContent("Storage used") {
          Text(downloads.storageUsed(), format: .byteCount(style: .file))
        }
        Button("Remove all downloads", role: .destructive) { confirmRemoval = true }
          .confirmationDialog(
            "Remove all downloaded music from this device?", isPresented: $confirmRemoval,
            titleVisibility: .visible
          ) {
            Button("Remove all downloads", role: .destructive) { downloads.removeAll() }
          }
      }
    } header: {
      Text("Downloads")
    } footer: {
      Text(
        "Songs you stream are kept for offline listening. Saving pauses when your iPhone has less than 2 GB free."
      )
    }
  }
}
