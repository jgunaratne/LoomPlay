import SwiftUI

struct ArtistLink: Hashable { let id: Artist.ID }

struct ArtistRow: View {
  let artist: Artist
  let client: PlexClient?
  @State private var thumbnail: UIImage?
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    HStack(spacing: 12) {
      if !textSize.isAccessibilitySize {
        Cover(image: thumbnail).frame(width: 52, height: 52).clipShape(Circle())
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(artist.name).font(.headline)
        Text(artist.songs.count == 1 ? "1 song" : "\(artist.songs.count) songs")
          .font(.subheadline).foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
    .task(id: artist.id) {
      guard let song = artist.songs.first else { return }
      let image = await Artwork.shared.image(for: song, client: client, large: false)
      if !Task.isCancelled { thumbnail = image }
    }
  }
}

/// The albums of one artist or genre. Each opens as the complete album.
struct AlbumCollectionView: View {
  let library: MusicLibrary
  let title: String?
  let songs: () -> [Song]
  let play: ([Song], Song) -> Void
  let open: (Album.ID) -> Void
  @State private var selection: Set<String>?

  var body: some View {
    let albums = Album.group(songs())
    if let title, !albums.isEmpty {
      List {
        PlayButtons(
          player: library.player, songs: albums.flatMap(\.orderedSongs), play: play)
        ForEach(albums) { album in
          OpenRow(id: album.id, selection: $selection, open: { open(album.id) }) {
            HStack {
              AlbumRow(album: album, client: library.client)
              Spacer(minLength: 0)
              DownloadBadge(downloads: library.downloads, songs: album.songs)
            }
          }.listRowBackground(Color.clear)
        }
      }
      .listStyle(.plain).scrollContentBackground(.hidden)
      .background(Backdrop())
      .navigationTitle(title)
      .screenSongs(library) { Album.group(songs()).flatMap(\.orderedSongs) }
      .selectionLayout(isSelecting: selection != nil, library: library)
      .toolbar {
        SelectionToolbar(selection: $selection, library: library) { chosen in
          albums.filter { chosen.contains($0.id) }.flatMap(\.songs)
        }
      }
    } else {
      ContentUnavailableView("No music here right now", systemImage: "music.note")
    }
  }
}
