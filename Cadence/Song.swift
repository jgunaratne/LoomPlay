import Foundation
import UniformTypeIdentifiers

struct Song: Identifiable, Equatable, Codable, Sendable {
  enum Format: String, Codable, CaseIterable, Sendable {
    case mp3, flac, m4a, mp4, ogg, wav

    /// Accepts a file extension or a Plex container name.
    init?(name: String) {
      switch name.lowercased() {
      case "oga", "opus": self = .ogg
      case "wave": self = .wav
      case let name: self.init(rawValue: name)
      }
    }

    var contentType: UTType {
      switch self {
      case .mp3: return .mp3
      case .m4a: return .mpeg4Audio
      case .mp4: return .mpeg4Movie
      case .wav: return .wav
      case .flac, .ogg: return UTType(filenameExtension: rawValue) ?? .audio
      }
    }

    /// Everything the Files picker should offer.
    static let importTypes =
      allCases.map(\.contentType)
      + (allCases.map(\.rawValue) + ["oga", "opus"]).compactMap { UTType(filenameExtension: $0) }

    var isLossless: Bool { self == .flac || self == .wav }
  }

  enum Source: Equatable, Codable, Sendable {
    case file(URL)
    case plex(part: String, cover: String?)
  }

  let id: String
  let title: String
  let artist: String
  let album: String
  let format: Format
  let duration: TimeInterval
  let source: Source
  /// The server's identifier for the album, when it has one.
  var albumID: String?
  var albumArtist: String?
  var disc: Int?
  var track: Int?
  /// The server folder holding the album, without any disc subfolder.
  var folder: String?
  var genres: [String]?
  /// The server's album and artist, which usually carry the genre instead of the song.
  var genreSources: [String]?

  var isRemote: Bool {
    if case .plex = source { return true }
    return false
  }

  func matches(_ query: String) -> Bool {
    query.isEmpty || title.localizedStandardContains(query)
      || album.localizedStandardContains(query) || artist.localizedStandardContains(query)
  }
}

func clockTime(_ seconds: TimeInterval) -> String {
  guard seconds.isFinite, seconds >= 0, seconds < 1e10 else { return "–:––" }
  let time = Duration.seconds(seconds.rounded(.down))
  if seconds >= 3600 { return time.formatted(.time(pattern: .hourMinuteSecond)) }
  return time.formatted(.time(pattern: .minuteSecond))
}
