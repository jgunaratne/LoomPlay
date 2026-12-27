import Foundation

enum PlexError: LocalizedError, Equatable {
  case address, insecure, authorization, keychain, response, connection, noMusic
  case httpStatus(Int)
  case network(String)

  var errorDescription: String? {
    switch self {
    case .address:
      return String(
        localized: "Enter your server URL with http:// or https://, not the Plex website.")
    case .insecure:
      return String(
        localized:
          "Use HTTPS outside your home network. For local HTTP, use a private IP or .local name.")
    case .authorization:
      return String(localized: "Plex denied access. Sign in with Plex or enter a valid token.")
    case .keychain:
      return String(localized: "Can’t access the Keychain. Unlock your device and try again.")
    case .response:
      return String(
        localized: "This doesn’t look like a Plex server. Check the URL and port, usually 32400.")
    case .connection:
      return String(
        localized:
          "Can’t reach Plex. Check your Wi-Fi, server address and Local Network permission in Settings."
      )
    case .noMusic:
      return String(
        localized: "No music libraries found. Add a music library in Plex or check your access.")
    case .httpStatus(let code):
      return String(localized: "Plex server returned HTTP \(code). Check the server URL and port.")
    case .network(let detail):
      return String(localized: "Can’t reach Plex: \(detail)")
    }
  }
}

/// Follow redirects only on the same host so Plex tokens never leak to a third-party domain.
private final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    if let fromHost = response.url?.host?.lowercased(),
      let toHost = request.url?.host?.lowercased(),
      fromHost == toHost
    {
      completionHandler(request)
    } else {
      completionHandler(nil)
    }
  }
}

struct MusicSection: Equatable, Sendable {
  let key: String
  /// Where the server keeps this library's files.
  let folders: [String]
}

struct PlexClient: Sendable {
  let server: PlexServer
  private static let transport: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    return URLSession(
      configuration: configuration, delegate: SameHostRedirects(), delegateQueue: nil)
  }()
  let session: URLSession

  init(server: PlexServer, session: URLSession? = nil) {
    self.server = server
    self.session = session ?? Self.transport
  }

  func data(for request: URLRequest) async throws -> Data {
    do {
      let (data, response) = try await session.data(for: request)
      try Self.validate(response)
      return data
    } catch let error as PlexError {
      throw error
    } catch let error as URLError {
      throw PlexError.network("\(error.localizedDescription) (code \(error.errorCode))")
    } catch {
      throw PlexError.network(error.localizedDescription)
    }
  }

  static func validate(_ response: URLResponse) throws {
    guard let response = response as? HTTPURLResponse else { throw PlexError.response }
    switch response.statusCode {
    case 200...299: return
    case 401, 403: throw PlexError.authorization
    default: throw PlexError.httpStatus(response.statusCode)
    }
  }

  private func container(_ path: String, query: [URLQueryItem] = []) async throws -> Container {
    let data = try await data(for: server.request(path: path, query: query))
    do {
      return try JSONDecoder().decode(Envelope.self, from: data).mediaContainer
    } catch {
      throw PlexError.response
    }
  }

  /// Any answer counts, even a refusal: this asks about the network, not the account.
  func isReachable() async -> Bool {
    guard var request = try? server.request(path: "/library/sections") else { return false }
    request.timeoutInterval = 8
    return (try? await session.data(for: request)) != nil
  }

  func musicSections() async throws -> [MusicSection] {
    let root = try await container("/library/sections")
    let sections = (root.directories ?? []).compactMap { section -> MusicSection? in
      guard section.type == "artist", Int(section.key) != nil else { return nil }
      return MusicSection(key: section.key, folders: (section.locations ?? []).map(\.path))
    }
    guard !sections.isEmpty else { throw PlexError.noMusic }
    return sections
  }

  /// Publish pages as they arrive. Returns how many songs were left out, by format.
  @discardableResult func loadSongs(
    in sections: [MusicSection], onPage: @MainActor ([Song]) -> Void
  ) async throws -> [String: Int] {
    var seen: Set<String> = []
    var leftOut: [String: Int] = [:]
    for section in sections {
      var next: Int? = 0
      while let offset = next {
        let page = try await page(of: section, type: 10, from: offset)
        next = page.next
        let songs = page.records.compactMap {
          $0.song(on: server.clientID, folders: section.folders)
        }.filter { seen.insert($0.id).inserted }
        try Task.checkCancellation()
        for record in page.records {
          if let format = record.unsupportedFormat { leftOut[format, default: 0] += 1 }
        }
        if !songs.isEmpty { await onPage(songs) }
      }
    }
    return leftOut
  }

  /// Genres by album or artist identifier. Plex rarely includes them with the songs themselves.
  func genres(in sections: [MusicSection]) async throws -> [String: [String]] {
    var found: [String: [String]] = [:]
    for section in sections {
      for type in [9, 8] {
        var next: Int? = 0
        while let offset = next {
          let page = try await page(of: section, type: type, from: offset)
          next = page.next
          for record in page.records {
            if let genres = record.genreNames { found[record.ratingKey] = genres }
          }
        }
      }
    }
    return found
  }

  /// Advances by raw records, not just supported audio files. `next` is nil on the last page.
  private func page(
    of section: MusicSection, type: Int, from offset: Int
  ) async throws -> (records: [PlexTrack], next: Int?) {
    try Task.checkCancellation()
    let limit = 250
    let page = try await container(
      "/library/sections/\(section.key)/all",
      query: [
        URLQueryItem(name: "type", value: String(type)),
        URLQueryItem(name: "X-Plex-Container-Start", value: String(offset)),
        URLQueryItem(name: "X-Plex-Container-Size", value: String(limit)),
      ])
    let records = page.tracks ?? []
    let end = offset + records.count
    // A server that ignores paging returns everything at once, so never ask it for more.
    if records.isEmpty || records.count > limit { return (records, nil) }
    let hasMore = page.totalSize.map { end < $0 } ?? (records.count == limit)
    return (records, hasMore ? end : nil)
  }
}

private struct Envelope: Decodable {
  let mediaContainer: Container
  enum CodingKeys: String, CodingKey { case mediaContainer = "MediaContainer" }
}

private struct Container: Decodable {
  struct Directory: Decodable {
    struct Location: Decodable { let path: String }
    let key: String
    let type: String
    let locations: [Location]?
    enum CodingKeys: String, CodingKey {
      case key, type
      case locations = "Location"
    }
  }
  let directories: [Directory]?
  let tracks: [PlexTrack]?
  let totalSize: Int?
  enum CodingKeys: String, CodingKey {
    case directories = "Directory"
    case tracks = "Metadata"
    case totalSize
  }
}

private struct PlexTrack: Decodable {
  struct Media: Decodable {
    struct Part: Decodable {
      let key: String?
      let file: String?
      let container: String?
    }
    let parts: [Part]?
    let container: String?
    let audioCodec: String?
    enum CodingKeys: String, CodingKey {
      case parts = "Part"
      case container, audioCodec
    }
  }
  struct Tag: Decodable { let tag: String }
  let ratingKey: String
  let parentRatingKey: String?
  let grandparentRatingKey: String?
  let genres: [Tag]?
  let index: Int?
  let parentIndex: Int?
  let title: String?
  let grandparentTitle: String?
  let originalTitle: String?
  let parentTitle: String?
  let parentThumb: String?
  let thumb: String?
  let duration: Double?
  let media: [Media]?
  enum CodingKeys: String, CodingKey {
    case ratingKey, parentRatingKey, grandparentRatingKey, index, parentIndex, title,
      grandparentTitle, originalTitle,
      parentTitle, parentThumb, thumb,
      duration
    case media = "Media"
    case genres = "Genre"
  }

  private static func formatName(of part: Media.Part, in item: Media) -> String {
    let suffix = ((part.key ?? "") as NSString).pathExtension
    let codec = item.audioCodec ?? ""
    let name = (part.container ?? item.container ?? (suffix.isEmpty ? codec : suffix)).lowercased()
    // Plex calls every M4A file an MP4.
    return name == "mp4" && suffix.lowercased() == "m4a" ? "m4a" : name
  }

  /// Set when none of this song's files can be played.
  var unsupportedFormat: String? {
    let names = (media ?? []).flatMap { item in
      (item.parts ?? []).map { Self.formatName(of: $0, in: item) }
    }
    guard let name = names.first, !names.contains(where: { Song.Format(name: $0) != nil })
    else { return nil }
    return name.isEmpty ? String(localized: "Unknown format") : name.uppercased()
  }

  var genreNames: [String]? {
    let names = (genres ?? []).map(\.tag).filter { !$0.isEmpty }
    return names.isEmpty ? nil : names
  }

  func song(on serverID: UUID, folders: [String]) -> Song? {
    for item in media ?? [] {
      for part in item.parts ?? [] {
        guard let key = part.key, key.hasPrefix("/library/parts/") else { continue }
        guard let format = Song.Format(name: Self.formatName(of: part, in: item)) else {
          continue
        }
        // Plex files untagged songs under a made-up album for each artist.
        let details = SongDetails(
          title: title, artist: originalTitle ?? grandparentTitle, album: parentTitle, track: index,
          disc: parentIndex, file: part.file, roots: folders)
        let hasRealAlbum = !details.isAlbumGuessed && !details.album.isEmpty
        return Song(
          id: "\(serverID)/\(ratingKey)",
          title: details.title.isEmpty ? String(localized: "Untitled song") : details.title,
          artist: details.artist, album: details.album, format: format,
          duration: (duration ?? 0) / 1000, source: .plex(part: key, cover: parentThumb ?? thumb),
          albumID: hasRealAlbum ? parentRatingKey.map { "\(serverID)/\($0)" } : nil,
          albumArtist: hasRealAlbum ? grandparentTitle : nil, disc: details.disc,
          track: details.track, folder: details.folder, genres: genreNames,
          genreSources: [parentRatingKey, grandparentRatingKey].compactMap { $0 })
      }
    }
    return nil
  }
}

enum PlexAuth {
  struct Pin: Decodable, Sendable {
    let id: Int
    let code: String
    let authToken: String?
  }

  static func requestPin(clientID: UUID) async throws -> Pin {
    guard let url = URL(string: "https://plex.tv/api/v2/pins?strong=true") else {
      throw PlexError.address
    }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(clientID.uuidString, forHTTPHeaderField: "X-Plex-Client-Identifier")
    request.setValue("LoomPlay", forHTTPHeaderField: "X-Plex-Product")
    let (data, response) = try await URLSession.shared.data(for: request)
    try PlexClient.validate(response)
    return try JSONDecoder().decode(Pin.self, from: data)
  }

  static func authURL(clientID: UUID, code: String) -> URL? {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=+#")
    let encodedCode = code.addingPercentEncoding(withAllowedCharacters: allowed) ?? code
    let encodedClient =
      clientID.uuidString.addingPercentEncoding(withAllowedCharacters: allowed)
      ?? clientID.uuidString
    return URL(
      string:
        "https://app.plex.tv/auth#?clientID=\(encodedClient)&code=\(encodedCode)&context%5Bdevice%5D%5Bproduct%5D=LoomPlay"
    )
  }

  static func pollToken(pinID: Int, code: String, clientID: UUID) async throws -> String {
    guard let url = URL(string: "https://plex.tv/api/v2/pins/\(pinID)?code=\(code)") else {
      throw PlexError.response
    }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(clientID.uuidString, forHTTPHeaderField: "X-Plex-Client-Identifier")
    request.setValue("LoomPlay", forHTTPHeaderField: "X-Plex-Product")
    for _ in 0..<90 {
      try Task.checkCancellation()
      let (data, response) = try await URLSession.shared.data(for: request)
      try PlexClient.validate(response)
      let pin = try JSONDecoder().decode(Pin.self, from: data)
      if let token = pin.authToken, !token.isEmpty { return token }
      try await Task.sleep(for: .seconds(2))
    }
    throw PlexError.authorization
  }
}
