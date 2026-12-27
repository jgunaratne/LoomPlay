import UIKit
import XCTest

func fixture(_ name: String, _ type: String) throws -> URL {
  try XCTUnwrap(Bundle(for: PlexFixture.self).url(forResource: name, withExtension: type))
}

/// Intercepts every request. No server or credentials are needed to exercise the Plex contract.
final class PlexFixture: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    do {
      guard let url = request.url, url.host == "music.example.org",
        request.value(forHTTPHeaderField: "X-Plex-Token") == "fixture"
      else {
        throw URLError(.userAuthenticationRequired)
      }
      var body = try payload(for: url)
      var headers = [
        "Content-Type": url.pathExtension == "flac" ? "audio/flac" : "application/json"
      ]
      var status = 200
      if request.value(forHTTPHeaderField: "Range") != nil {
        guard let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes=")
        else {
          throw URLError(.badServerResponse)
        }
        let limits = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        guard limits.count == 2, body.indices.contains(limits[0]), limits[0] <= limits[1] else {
          throw URLError(.badServerResponse)
        }
        let last = min(body.count - 1, limits[1])
        headers["Content-Range"] = "bytes \(limits[0])-\(last)/\(body.count)"
        headers["Content-Type"] = "audio/mpeg"
        headers["Accept-Ranges"] = "bytes"
        body = body.subdata(in: limits[0]..<(last + 1))
        status = 206
      }
      headers["Content-Length"] = String(body.count)
      guard
        let response = HTTPURLResponse(
          url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
      else { throw URLError(.badServerResponse) }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  private func payload(for url: URL) throws -> Data {
    let folder = url.deletingLastPathComponent().lastPathComponent
    if ["tone", "alac", "opus", "stereo", "minutes"].contains(folder) {
      guard
        let file = Bundle(for: PlexFixture.self).url(
          forResource: folder, withExtension: url.pathExtension)
      else { throw URLError(.fileDoesNotExist) }
      return try Data(contentsOf: file)
    }
    if url.path == "/library/parts/1/file.flac" || url.path == "/library/parts/3/file.mp3" {
      guard
        let file = Bundle(for: PlexFixture.self).url(
          forResource: "tone", withExtension: url.pathExtension)
      else { throw URLError(.fileDoesNotExist) }
      return try Data(contentsOf: file)
    }
    if url.path == "/library/metadata/2/thumb" {
      return UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData {
        UIColor.orange.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
      }
    }
    if url.path == "/library/sections" {
      return Data(
        #"{"MediaContainer":{"Directory":[{"key":"1","type":"movie"},{"key":"3","type":"artist","Location":[{"path":"/data/music"}]}]}}"#
          .utf8)
    }
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if url.path == "/library/sections/3/all", query.contains(URLQueryItem(name: "type", value: "9"))
    {
      return Data(
        #"{"MediaContainer":{"totalSize":1,"Metadata":[{"ratingKey":"20","Genre":[{"tag":"Folk"},{"tag":"Rock"}]}]}}"#
          .utf8)
    }
    if url.path == "/library/sections/3/all", query.contains(URLQueryItem(name: "type", value: "8"))
    {
      return Data(#"{"MediaContainer":{"totalSize":1,"Metadata":[{"ratingKey":"9"}]}}"#.utf8)
    }
    guard url.path == "/library/sections/3/all",
      query.contains(URLQueryItem(name: "type", value: "10"))
    else { throw URLError(.unsupportedURL) }
    switch query.first(where: { $0.name == "X-Plex-Container-Start" })?.value {
    case "0":
      return Data(
        #"""
        {"MediaContainer":{"totalSize":3,"Metadata":[
          {"ratingKey":"1","title":"Intro","index":4,"parentIndex":2,"parentRatingKey":"20","duration":123500,"parentTitle":"North",
           "grandparentTitle":"Atlas","parentThumb":"/library/metadata/2/thumb",
           "Media":[{"container":"flac","Part":[{"key":"/library/parts/1/file.flac"}]}]},
          {"ratingKey":"2","Media":[{"Part":[{"key":"/library/parts/2/file.wma"}]}]}]}}
        """#.utf8)
    case "2":
      return Data(
        #"{"MediaContainer":{"totalSize":3,"Metadata":[{"ratingKey":"3","parentRatingKey":"30","parentTitle":"[Unknown Album]","grandparentTitle":"[Unknown Artist]","Media":[{"Part":[{"key":"/library/parts/3/file.mp3","file":"/data/music/Atlas/South/02 - Intro.mp3"}]}]}]}}"#
          .utf8)
    default: throw URLError(.badURL)
    }
  }
}
