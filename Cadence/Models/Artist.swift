import Foundation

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
