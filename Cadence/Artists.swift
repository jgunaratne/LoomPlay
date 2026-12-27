import SwiftUI

struct Artist: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  let songs: [Song]

  func matches(_ query: String) -> Bool {
    name.localizedStandardContains(query) || songs.contains { $0.matches(query) }
  }

  /// Uses the album's artist, so guests on single songs don't fill the list.
  static func group(_ songs: [Song]) -> [Artist] {
    var keys: [String: String] = [:]
    var names: [String: String] = [:]
    var members: [String: [Song]] = [:]
    for song in songs {
      let credit = song.albumArtist ?? song.artist
      let key = keys[credit] ?? Album.artistKey(credit)
      keys[credit] = key
      members[key, default: []].append(song)
      // The shortest spelling is the plainest: "Atlas" rather than "Atlas feat. Vega".
      if credit.count < names[key]?.count ?? .max { names[key] = credit }
    }
    return members.map { key, songs in
      let name = names[key] ?? ""
      return Artist(
        id: key, name: name.isEmpty ? String(localized: "Unknown artist") : name, songs: songs)
    }.sorted {
      if $0.id.isEmpty != $1.id.isEmpty { return $1.id.isEmpty }
      return sortName($0.name).localizedStandardCompare(sortName($1.name)) == .orderedAscending
    }
  }

  private static func sortName(_ name: String) -> String {
    name.lowercased().hasPrefix("the ") ? String(name.dropFirst(4)) : name
  }
}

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
