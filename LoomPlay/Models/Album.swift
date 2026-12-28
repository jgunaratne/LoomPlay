import Foundation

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
