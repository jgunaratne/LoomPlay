import SwiftUI

struct Album: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let artist: String
  /// In library order. Use `orderedSongs` to show or play the album.
  let songs: [Song]

  var orderedSongs: [Song] {
    songs.sorted { first, second in
      let left = (first.disc ?? 1, first.track ?? Int.max)
      let right = (second.disc ?? 1, second.track ?? Int.max)
      if left != right { return left < right }
      return first.fallbackOrder.localizedStandardCompare(second.fallbackOrder)
        == .orderedAscending
    }
  }

  func matches(_ query: String) -> Bool {
    title.localizedStandardContains(query) || artist.localizedStandardContains(query)
      || songs.contains { $0.matches(query) }
  }

  static func id(startingWith song: Song) -> String { "album/\(song.id)" }

  /// Ignores guests, a leading "The" and differences in spelling.
  static func artistKey(_ credit: String) -> String {
    comparable(
      credit.replacing(/(?i)\s*[(\[]?\b(?:feat|ft|featuring)\b.*$/, with: "")
        .replacing(/(?i)^the\s+/, with: ""))
  }

  /// Servers often split one album when its songs credit guests, spell the name differently or lack
  /// tags. Songs with the same album name belong together if they also share the server's album, an
  /// artist or a folder. The name alone isn't enough: many artists have a "Greatest Hits". Nor are
  /// name and artist when the track lists differ: one artist can have several albums called "Live".
  static func group(_ songs: [Song]) -> [Album] {
    var names: [String: (key: String, disc: Int?)] = [:]
    var artists: [String: String] = [:]
    func albumName(_ song: Song) -> (key: String, disc: Int?) {
      if let known = names[song.album] { return known }
      let suffix = song.album.firstMatch(
        of: /(?i)[\s\-,(\[]*\b(?:cd|disc|disk)\s*(\d+)\s*[)\]]?\s*$/)
      let title = suffix.map { String(song.album[..<$0.range.lowerBound]) } ?? song.album
      let name = (comparable(title), suffix.flatMap { Int($0.1) })
      names[song.album] = name
      return name
    }
    func artistName(_ song: Song) -> String {
      let credit = song.albumArtist ?? song.artist
      if let known = artists[credit] { return known }
      let name = artistKey(credit)
      artists[credit] = name
      return name
    }

    // Each song points towards the first song of its album.
    var parents = Array(songs.indices)
    func first(_ index: Int) -> Int {
      var index = index
      while parents[index] != index {
        parents[index] = parents[parents[index]]
        index = parents[index]
      }
      return index
    }
    // Links that are certain.
    var owners: [String: Int] = [:]
    for (index, song) in songs.enumerated() {
      let name = albumName(song).key
      var links = [song.albumID.map { "id:\($0)" }]
      if name.isEmpty {
        links.append("untitled:\(song.isRemote)")
      } else if artistName(song).isEmpty && song.folder == nil && song.albumID == nil {
        links.append("name:\(song.isRemote):\(name)")
      }
      for case let link? in links {
        guard let owner = owners[link] else {
          owners[link] = index
          continue
        }
        let (one, two) = (first(owner), first(index))
        parents[max(one, two)] = min(one, two)
      }
    }

    // Links that only hold if the track lists fit together.
    var tracks: [Int: [String: String]] = [:]
    var onServer: Set<Int> = []
    for (index, song) in songs.enumerated() where song.albumID != nil {
      let start = first(index)
      onServer.insert(start)
      guard let track = song.track else { continue }
      let position = "\(albumName(song).disc ?? song.disc ?? 1)/\(track)"
      if tracks[start]?[position] == nil {
        tracks[start, default: [:]][position] = comparable(song.title)
      }
    }
    func differ(_ one: Int, _ two: Int) -> Bool {
      guard onServer.contains(one), onServer.contains(two), let one = tracks[one],
        let two = tracks[two]
      else { return false }
      let shared = one.compactMap { position, title in two[position].map { (title, $0) } }
      let different = shared.count { !$0.contains($1) && !$1.contains($0) }
      return different * 2 > shared.count
    }
    var candidates: [String: [Int]] = [:]
    for (index, song) in songs.enumerated() {
      let name = albumName(song).key
      guard !name.isEmpty else { continue }
      let artist = artistName(song)
      let links = [
        artist.isEmpty ? nil : "artist:\(song.isRemote):\(name):\(artist)",
        song.folder.map { "folder:\(name):\($0)" },
      ]
      for case let link? in links {
        let start = first(index)
        let known = (candidates[link] ?? []).map(first)
        if known.contains(start) { continue }
        guard let match = known.first(where: { !differ($0, start) }) else {
          candidates[link, default: []].append(start)
          continue
        }
        let (kept, absorbed) = (min(match, start), max(match, start))
        parents[absorbed] = kept
        tracks[kept, default: [:]].merge(tracks[absorbed] ?? [:]) { old, _ in old }
        if onServer.contains(absorbed) { onServer.insert(kept) }
      }
    }
    return Dictionary(grouping: songs.indices, by: first).map { start, members in
      let songs = members.map { songs[$0] }
      let title = mostCommon(songs.map(\.album)).value
      let credit = mostCommon(songs.map { $0.albumArtist ?? $0.artist }) {
        artists[$0] ?? $0
      }
      return Album(
        id: id(startingWith: songs[0]),
        title: title.isEmpty ? String(localized: "Other songs") : title,
        artist: credit.count * 2 > songs.count
          ? credit.value : String(localized: "Various artists"),
        songs: withoutCopies(songs))
    }.sorted {
      let order = $0.title.localizedStandardCompare($1.title)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
  }

  /// Merging can bring together an MP3 and a FLAC of the same track. Show the better one. Imported
  /// files always stay visible, because this list is where people remove them.
  private static func withoutCopies(_ songs: [Song]) -> [Song] {
    var kept: [Song] = []
    var positions: [String: [Int]] = [:]
    for song in songs {
      let title = comparable(song.title)
      let copy = positions[title]?.first { position in
        let other = kept[position]
        return song.isRemote && other.isRemote && (song.disc ?? 1) == (other.disc ?? 1)
          && (song.track == other.track || song.track == nil || other.track == nil)
          && abs(song.duration - other.duration) <= 2
      }
      guard let copy else {
        positions[title, default: []].append(kept.count)
        kept.append(song)
        continue
      }
      if song.format.isLossless && !kept[copy].format.isLossless { kept[copy] = song }
    }
    return kept
  }

  /// The first of the most frequent values, counting values with the same key together.
  private static func mostCommon(
    _ values: [String], key: (String) -> String = { $0 }
  ) -> (value: String, count: Int) {
    var counts: [String: Int] = [:]
    for value in values { counts[key(value), default: 0] += 1 }
    let highest = counts.values.max() ?? 0
    // Of equal spellings the shortest is the plainest: "Atlas" rather than "Atlas feat. Vega".
    let winners = values.filter { counts[key($0)] == highest }
    return (winners.min { $0.count < $1.count } ?? "", highest)
  }

  /// Ignores case, accents, spacing and punctuation.
  private static func comparable(_ text: String) -> String {
    let folded = text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    let plain = folded.filter { $0.isLetter || $0.isNumber }
    return plain.isEmpty ? folded.trimmingCharacters(in: .whitespaces) : plain
  }
}

extension Song {
  /// File names often start with the track number, so they beat titles when tags have none.
  fileprivate var fallbackOrder: String {
    if case .file(let url) = source { return url.lastPathComponent }
    return title
  }
}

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
