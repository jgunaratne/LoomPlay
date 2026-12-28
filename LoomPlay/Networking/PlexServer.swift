import Foundation

/// Store the address and credential as a single unit. A new address must never inherit a token.
struct PlexServer: Codable, Sendable {
  let baseURL: URL
  let clientID: UUID
  private let token: String

  init(address: String, token: String, clientID: UUID = UUID()) throws {
    let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var parts = URLComponents(string: address),
      let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
      let host = parts.host?.lowercased(), !host.isEmpty, host != "app.plex.tv",
      parts.user == nil, parts.password == nil, parts.query == nil,
      (1...65535).contains(parts.port ?? 32400), !address.contains("\\")
    else { throw PlexError.address }
    var path = parts.path
    while path.hasSuffix("/") { path.removeLast() }
    for suffix in ["/web/index.html", "/web"] where path.hasSuffix(suffix) {
      path.removeLast(suffix.count)
      break
    }
    parts.path = path
    parts.fragment = nil
    parts.scheme = scheme
    guard let url = parts.url else { throw PlexError.address }
    let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw PlexError.authorization }
    baseURL = url
    self.token = token
    self.clientID = clientID
  }

  func request(path: String, query: [URLQueryItem] = [], accept: String = "application/json") throws
    -> URLRequest
  {
    // Treat server-provided media keys as paths, never as URLs with their own authority.
    guard path.hasPrefix("/library/"), let decoded = path.removingPercentEncoding,
      !decoded.contains("\\"), !decoded.split(separator: "/").contains(".."),
      !path.contains("?"), !path.contains("#"),
      var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
    else { throw PlexError.response }
    components.path += decoded
    components.queryItems = query.isEmpty ? nil : query
    guard let url = components.url else { throw PlexError.response }
    var request = URLRequest(url: url, timeoutInterval: 25)
    request.setValue(accept, forHTTPHeaderField: "Accept")
    request.setValue(clientID.uuidString, forHTTPHeaderField: "X-Plex-Client-Identifier")
    request.setValue("LoomPlay", forHTTPHeaderField: "X-Plex-Product")
    request.setValue("iOS", forHTTPHeaderField: "X-Plex-Platform")
    request.setValue("1.0", forHTTPHeaderField: "X-Plex-Version")
    if !token.isEmpty { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
    return request
  }
}

enum ServerStore {
  // The original name. Changing it would sign people out.
  private static let item = KeychainItem(service: "LoomPlay.Plex")

  static func load() throws -> PlexServer? {
    guard let data = try item.load() else { return nil }
    guard let server = try? JSONDecoder().decode(PlexServer.self, from: data) else {
      throw PlexError.keychain
    }
    return server
  }

  static func save(_ server: PlexServer) throws { try item.save(JSONEncoder().encode(server)) }

  static func forget() throws { try item.delete() }
}
