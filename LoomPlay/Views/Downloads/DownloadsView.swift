import SwiftUI

struct DownloadsView: View {
  let library: MusicLibrary
  let play: ([Song], Song) -> Void
  private var downloads: Downloads { library.downloads }

  var body: some View {
    let waiting = songs(.waiting).sorted {
      // Songs that are moving come first.
      (downloads.progress[$0.id] != nil ? 0 : 1) < (downloads.progress[$1.id] != nil ? 0 : 1)
    }
    let failed = songs(.failed)
    let ready = downloads.songs
    List {
      if !waiting.isEmpty {
        Section("In progress (\(waiting.count))") {
          if let status { Label(status, systemImage: "pause.circle").font(.callout) }
          ForEach(waiting) { row($0) }
          Button("Cancel all", role: .destructive) { downloads.remove(waiting) }
        }
      }
      if !failed.isEmpty {
        Section("Failed (\(failed.count))") {
          Button("Try all again", systemImage: "arrow.clockwise") { downloads.retryFailed() }
          ForEach(failed) { row($0) }
          Button("Clear failed downloads", role: .destructive) { downloads.remove(failed) }
        }
      }
      if !ready.isEmpty {
        Section("On this device (\(ready.count))") {
          ForEach(ready) { song in
            Button {
              play(ready, song)
            } label: {
              SongRow(
                song: song, client: library.client,
                selected: library.player.current?.id == song.id)
            }
            .buttonStyle(.plain)
            .swipeActions { Button("Remove", role: .destructive) { downloads.remove([song]) } }
          }
        }
      }
    }
    .scrollContentBackground(.hidden).background(Backdrop())
    .overlay {
      if downloads.items.isEmpty {
        ContentUnavailableView(
          "No downloads", systemImage: "arrow.down.circle",
          description: Text("Open a song or album in Plex and tap Download."))
      }
    }
    .navigationTitle("Downloads")
    .screenSongs(library) { downloads.songs }
  }

  private var status: String? {
    if library.connection.isLost {
      return String(localized: "Downloads will continue when Plex is back")
    }
    if library.connection.usesCellular && !downloads.usesCellular {
      return String(localized: "Downloads are waiting for Wi-Fi")
    }
    return nil
  }

  private func songs(_ state: Downloads.Item.State) -> [Song] {
    downloads.items.values.filter { $0.state == state }.map(\.song).sorted {
      let order = $0.title.localizedStandardCompare($1.title)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
  }

  private func row(_ song: Song) -> some View {
    let item = downloads.items[song.id]
    let isWaiting = item?.state == .waiting
    return HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(song.title).font(.headline)
        if !song.artist.isEmpty {
          Text(song.artist).font(.subheadline).foregroundStyle(.secondary)
        }
        if let problem = item?.problem {
          Text(isWaiting ? "Trying again soon. \(problem)" : "\(problem)").font(.caption)
        } else if isWaiting && downloads.progress[song.id] == nil {
          Text("Waiting").font(.caption).foregroundStyle(.secondary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if isWaiting {
        if let fraction = downloads.progress[song.id] {
          Text(fraction, format: .percent.precision(.fractionLength(0)))
            .font(.caption.monospacedDigit()).accessibilityHidden(true)
        }
        ProgressRing(fraction: downloads.progress[song.id] ?? 0, size: 28)
        icon("xmark", label: "Cancel download of \(song.title)") { downloads.remove([song]) }
      } else {
        icon("arrow.clockwise", label: "Try \(song.title) again") { downloads.add([song]) }
      }
    }
  }

  private func icon(
    _ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
    }.buttonStyle(.borderless).accessibilityLabel(label)
  }
}
