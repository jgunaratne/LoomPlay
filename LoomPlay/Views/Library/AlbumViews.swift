import SwiftUI

struct AlbumRow: View {
  let album: Album
  let client: PlexClient?
  @State private var thumbnail: UIImage?
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    HStack(spacing: 12) {
      if !textSize.isAccessibilitySize {
        Cover(image: thumbnail).frame(width: 64, height: 64)
          .clipShape(RoundedRectangle(cornerRadius: 8))
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(album.title).font(.headline).lineLimit(textSize.isAccessibilitySize ? nil : 3)
        if !album.artist.isEmpty {
          Text(album.artist).font(.subheadline).foregroundStyle(.secondary)
            .lineLimit(textSize.isAccessibilitySize ? nil : 1)
        }
        Text(album.songs.count == 1 ? "1 song" : "\(album.songs.count) songs").font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
    .task(id: album.id) {
      guard let song = album.songs.first else { return }
      let image = await Artwork.shared.image(for: song, client: client, large: false)
      if !Task.isCancelled { thumbnail = image }
    }
  }
}

struct AlbumView: View {
  let library: MusicLibrary
  let id: Album.ID
  let play: ([Song], Song) -> Void
  let remove: (Song) -> Void
  @State private var cover: UIImage?
  @State private var selection: Set<String>?

  var body: some View {
    // Look the album up again so removed songs disappear while this page is open.
    if let album = library.album(id) {
      List {
        VStack(spacing: 8) {
          Cover(image: cover).frame(maxWidth: 220).clipShape(RoundedRectangle(cornerRadius: 14))
          Text(album.title).font(.system(.title2, design: .serif, weight: .bold))
            .accessibilityAddTraits(.isHeader)
          if !album.artist.isEmpty { Text(album.artist).foregroundStyle(.secondary) }
          if album.songs[0].isRemote {
            DownloadButton(
              title: "Download album", downloads: library.downloads, songs: album.songs)
          }
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        SongList(
          library: library, songs: album.orderedSongs, isAlbum: true, selection: $selection,
          play: play,
          remove: remove)
      }
      .listStyle(.plain).scrollContentBackground(.hidden)
      .background(Backdrop())
      .navigationTitle(album.title).navigationBarTitleDisplayMode(.inline)
      .screenSongs(library) { library.album(id)?.orderedSongs ?? [] }
      .selectionLayout(isSelecting: selection != nil, library: library)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu("Album options", systemImage: "ellipsis") {
            AddToPlaylistMenu(store: library.playlists, songs: album.orderedSongs)
          }
        }
        SelectionToolbar(selection: $selection, library: library) { chosen in
          album.songs.filter { chosen.contains($0.id) }
        }
      }
      .task {
        guard let song = album.songs.first else { return }
        cover = await Artwork.shared.image(for: song, client: library.client, large: true)
      }
    } else {
      ContentUnavailableView("This album is no longer in your library", systemImage: "music.note")
    }
  }
}
