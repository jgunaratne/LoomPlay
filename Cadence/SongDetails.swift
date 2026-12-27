import Foundation

/// Fills gaps in a song's tags from where its file is stored, such as
/// `Artist/Album/03 - Title.mp3`. Real tags always win over guesses from names.
struct SongDetails: Equatable {
  var title: String
  var artist: String
  var album: String
  var track: Int?
  var disc: Int?
  /// True when the album came from a folder instead of a tag.
  private(set) var isAlbumGuessed = false
  private(set) var folder: String?

  /// - Parameters:
  ///   - file: The full path of the audio file, when known.
  ///   - roots: Library folders. Only the folders below one of them describe the music.
  init(
    title: String?, artist: String?, album: String?, track: Int? = nil, disc: Int? = nil,
    file: String?, roots: [String] = []
  ) {
    self.title = Self.known(title)
    self.artist = Self.known(artist)
    self.album = Self.known(album)
    self.track = track
    self.disc = disc
    guard let file else { return }
    let path = Self.parts(file)
    guard let name = path.last else { return }
    var folders: [String] = []
    if let root = roots.map(Self.parts).filter({ path.starts(with: $0) }).max(by: {
      $0.count < $1.count
    }) {
      folders = Array(path.dropFirst(root.count).dropLast())
    }
    readFolders(folders)
    readName((name as NSString).deletingPathExtension)
  }

  private mutating func readFolders(_ all: [String]) {
    var folders = all
    if let last = folders.last, let match = last.wholeMatch(of: /(?i)(?:cd|disc|disk)[ _-]*(\d+)/) {
      disc = disc ?? Int(match.1)
      folders.removeLast()
    }
    if !folders.isEmpty { folder = folders.joined(separator: "/") }
    folders.removeAll { Self.genericFolders.contains($0.lowercased()) }
    guard let folder = folders.last.map(Self.spaced) else { return }
    if folders.count > 1, artist.isEmpty { artist = Self.spaced(folders[folders.count - 2]) }
    guard album.isEmpty else { return }
    let halves = folder.components(separatedBy: " - ")
    if folders.count == 1, halves.count == 2, Int(halves[0]) == nil {
      // "Artist - Album" in a single folder.
      if artist.isEmpty { artist = halves[0] }
      album = halves[1]
    } else if !Self.same(folder, artist) {
      album = folder
      if halves.count > 1, Self.same(halves[0], artist) {
        album = halves.dropFirst().joined(separator: " - ")
      }
    }
    isAlbumGuessed = !album.isEmpty
  }

  private mutating func readName(_ stem: String) {
    var pieces = Self.spaced(stem).components(separatedBy: " - ")
    // "Artist - Album - 03 - Title": drop the parts we can already account for.
    while pieces.count > 1 {
      if let number = Int(pieces[0]) {
        track = track ?? number
      } else if !Self.same(pieces[0], artist) && !Self.same(pieces[0], album) {
        break
      }
      pieces.removeFirst()
    }
    if pieces.count == 2, artist.isEmpty, title.isEmpty {
      let first = Self.splitNumber(pieces.removeFirst(), track: track)
      artist = first.text
      track = track ?? first.number
    }
    let named = Self.splitNumber(pieces.joined(separator: " - "), track: track)
    track = track ?? named.number
    if title.isEmpty {
      title = named.text
    } else if Self.isMissingStart(title, of: named.text), !startsWithCredit(named.text) {
      title = named.text
    }
  }

  private func startsWithCredit(_ name: String) -> Bool {
    [artist, album].contains {
      !$0.isEmpty && name.range(of: $0, options: [.anchored, .caseInsensitive]) != nil
    }
  }

  /// Plex sometimes drops a leading number or word, so "99 Problems" arrives as "Problems".
  private static func isMissingStart(_ title: String, of name: String) -> Bool {
    name.count > title.count
      && name.range(of: title, options: [.anchored, .backwards, .caseInsensitive]) != nil
  }

  /// Separates "03. Title" but leaves names that merely begin with a number, like "99 Problems".
  private static func splitNumber(_ text: String, track: Int?) -> (number: Int?, text: String) {
    guard let match = text.wholeMatch(of: /(?:\d-)?(\d{1,3})(\s*[.\-)]\s*|\s+)(\S.*)/),
      let number = Int(match.1)
    else { return (nil, text) }
    let hasSeparator = !match.2.allSatisfy(\.isWhitespace)
    // "3.14 Remix" is a number, not track 3.
    if match.2 == ".", match.3.first?.isNumber == true { return (nil, text) }
    guard hasSeparator || match.1.hasPrefix("0") || number == track else { return (nil, text) }
    return (number, String(match.3))
  }

  private static func known(_ text: String?) -> String {
    let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let plain = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]()<>")).lowercased()
    return ["unknown", "unknown album", "unknown artist", "unknown title"].contains(plain)
      ? "" : text
  }

  private static func parts(_ path: String) -> [String] {
    path.split { $0 == "/" || $0 == "\\" }.map(String.init)
  }

  private static func spaced(_ text: String) -> String {
    (text.contains(" ") ? text : text.replacingOccurrences(of: "_", with: " "))
      .trimmingCharacters(in: .whitespaces)
  }

  private static func same(_ first: String, _ second: String) -> Bool {
    !first.isEmpty
      && first.compare(second, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
  }

  private static let genericFolders: Set<String> = [
    "music", "mp3", "mp3s", "flac", "downloads", "unsorted", "misc", "unknown", "unknown album",
    "unknown artist", "[unknown album]", "[unknown artist]",
  ]
}
