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
