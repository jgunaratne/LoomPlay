import SwiftUI

struct Genre: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let songs: [Song]

  func matches(_ query: String) -> Bool {
    title.localizedStandardContains(query) || songs.contains { $0.matches(query) }
  }

  /// A song with several genres appears under each of them. Songs without one come last.
  static func group(_ songs: [Song]) -> [Genre] {
    var titles: [String: String] = [:]
    var members: [String: [Song]] = [:]
    for song in songs {
      var used: Set<String> = []
      for genre in song.genres ?? [] {
        let id = genre.lowercased()
        guard !id.isEmpty, used.insert(id).inserted else { continue }
        titles[id] = titles[id] ?? genre
        members[id, default: []].append(song)
      }
      if used.isEmpty { members["", default: []].append(song) }
    }
    return members.map { id, songs in
      Genre(id: id, title: titles[id] ?? String(localized: "No genre"), songs: songs)
    }.sorted {
      if $0.id.isEmpty != $1.id.isEmpty { return $1.id.isEmpty }
      return $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
  }

  /// Splits tags such as "Rock; Pop" and replaces the numbers that old MP3 tags use.
  static func names(inTag tag: String?) -> [String] {
    (tag ?? "").split { ";\0/".contains($0) }.compactMap { part in
      let text = part.trimmingCharacters(in: .whitespaces)
      if let match = text.wholeMatch(of: /\(?(\d{1,3})\)?(.*)/) {
        if !match.2.isEmpty && text.hasPrefix("(") { return String(match.2) }
        if match.2.isEmpty {
          guard let number = Int(match.1), numbered.indices.contains(number) else { return nil }
          return numbered[number]
        }
      }
      return text.isEmpty ? nil : text
    }
  }

  private static let numbered = [
    "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz",
    "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno",
    "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno",
    "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental",
    "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise", "Alternative Rock", "Bass", "Soul",
    "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic",
    "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream",
    "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk", "Jungle",
    "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer",
    "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll",
    "Hard Rock",
  ]
}

struct GenreLink: Hashable { let id: Genre.ID }

struct GenreRow: View {
  let genre: Genre

  var body: some View {
    HStack {
      Text(genre.title).font(.headline)
      Spacer()
      Text(genre.songs.count == 1 ? "1 song" : "\(genre.songs.count) songs").font(.subheadline)
        .foregroundStyle(.secondary)
    }.frame(minHeight: 44).accessibilityElement(children: .combine)
  }
}
