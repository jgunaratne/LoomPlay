import SwiftUI

struct Cover: View {
  let image: UIImage?

  var body: some View {
    Color.clear.aspectRatio(1, contentMode: .fit)
      .overlay {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          Image("Sleeve").resizable().scaledToFill()
        }
      }
      .clipped().accessibilityHidden(true)
  }
}

struct SongRow: View {
  let song: Song
  let client: PlexClient?
  let selected: Bool
  var isInAlbum = false
  @State private var thumbnail: UIImage?
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    HStack(spacing: 12) {
      if isInAlbum {
        if let track = song.track {
          Text(track, format: .number).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            .frame(minWidth: 24, alignment: .trailing)
        }
      } else if !textSize.isAccessibilitySize {
        Cover(image: thumbnail).frame(width: 52, height: 52).clipShape(
          RoundedRectangle(cornerRadius: 8))
      }
      VStack(alignment: .leading, spacing: 4) {
        // Never shorten the name here. It's how people recognize the song.
        Text(song.title).font(.headline).fixedSize(horizontal: false, vertical: true)
        let credit = [song.artist, isInAlbum ? "" : song.album].filter { !$0.isEmpty }
        if !credit.isEmpty {
          Text(credit.joined(separator: " · "))
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(
              textSize.isAccessibilitySize ? nil : 2)
        }
        HStack(spacing: 8) {
          if song.duration > 0 { Text(clockTime(song.duration)).monospacedDigit() }
          Text(song.format.rawValue.uppercased()).bold().foregroundStyle(Color.brand)
        }.font(.caption).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
      if selected {
        Image(systemName: "waveform").foregroundStyle(Color.brand).accessibilityHidden(true)
      }
    }
    .frame(minHeight: 52).contentShape(Rectangle())
    .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? .isSelected : [])
    .task(id: song.id) {
      guard !isInAlbum else { return }
      let image = await Artwork.shared.image(for: song, client: client, large: false)
      if !Task.isCancelled { thumbnail = image }
    }
  }
}

struct PlayButtons: View {
  let player: Player
  let songs: [Song]
  let play: ([Song], Song) -> Void
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    let layout =
      textSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
    GlassEffectContainer(spacing: 12) {
      layout {
        Button {
          player.setShuffled(false)
          if let song = player.firstChoice(from: songs) { play(songs, song) }
        } label: {
          Label("Play all", systemImage: "play.fill").labelStyle(.white).frame(
            maxWidth: .infinity, minHeight: 36)
        }.buttonStyle(.glassProminent).tint(.brandFill)
        Button {
          player.setShuffled(true)
          if let song = player.firstChoice(from: songs) { play(songs, song) }
        } label: {
          Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity, minHeight: 36)
        }.buttonStyle(.glass)
      }
    }.font(.headline).listRowBackground(Color.clear).listRowSeparator(.hidden)
      .listRowInsets(.top, 4).listRowInsets(.bottom, 4)
  }
}

extension View {
  /// Tells the bottom bar's Play and Shuffle buttons what this page contains.
  func screenSongs(_ library: MusicLibrary, songs: @escaping () -> [Song]) -> some View {
    onAppear { library.screenSongs = songs }
  }
}

/// Playback buttons and song rows, for use inside a `List`.
struct SongList: View {
  let library: MusicLibrary
  let songs: [Song]
  /// On an album page the cover and album name would only repeat the header.
  var isAlbum = false
  var showsPlayButtons = true
  @Binding var selection: Set<String>?
  let play: ([Song], Song) -> Void
  /// Deletes an imported file. Leave out where that would be surprising.
  var remove: ((Song) -> Void)?
  var removeFromPlaylist: ((Song) -> Void)?

  var body: some View {
    if showsPlayButtons { PlayButtons(player: library.player, songs: songs, play: play) }
    ForEach(songs) { song in
      let row = SongRow(
        song: song, client: library.client, selected: library.player.current?.id == song.id,
        isInAlbum: isAlbum)
      if selection != nil {
        SelectableRow(id: song.id, selection: $selection) {
          row
          DownloadBadge(downloads: library.downloads, songs: [song])
        }.listRowBackground(Color.clear)
      } else {
        HStack(spacing: 8) {
          Button {
            play(songs, song)
          } label: {
            row
          }.buttonStyle(HoldButtonStyle { selection = [song.id] })
          DownloadBadge(downloads: library.downloads, songs: [song])
          Menu {
            options(for: song)
          } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
          }.accessibilityLabel("Options for \(song.title)")
        }
        .listRowBackground(Color.clear)
      }
    }
  }

  @ViewBuilder private func options(for song: Song) -> some View {
    AddToPlaylistMenu(store: library.playlists, songs: [song])
    if let removeFromPlaylist {
      Button("Remove from playlist", systemImage: "minus.circle") { removeFromPlaylist(song) }
    }
    if !song.isRemote {
      if let remove {
        Button("Remove copy", systemImage: "trash", role: .destructive) { remove(song) }
      }
    } else {
      switch library.downloads.items[song.id]?.state {
      case nil, .failed:
        Button("Download", systemImage: "arrow.down.circle") { library.downloads.add([song]) }
      case .waiting:
        Button("Cancel download", systemImage: "xmark") { library.downloads.remove([song]) }
      case .ready:
        Button("Remove download", systemImage: "trash", role: .destructive) {
          library.downloads.remove([song])
        }
      }
    }
  }
}
