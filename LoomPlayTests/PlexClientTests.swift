import AVFoundation
import Foundation
import XCTest

@testable import LoomPlay

final class PlexClientTests: XCTestCase {
  func testServerNormalizesWebURLAndKeepsTokenOutOfURL() throws {
    let server = try PlexServer(
      address: " http://192.168.0.8:32400/web/index.html#!/home ", token: "fixture")
    let request = try server.request(path: "/library/parts/1/2/file.flac")
    XCTAssertEqual(
      request.url?.absoluteString, "http://192.168.0.8:32400/library/parts/1/2/file.flac")
    XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture")
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "X-Plex-Client-Identifier"), server.clientID.uuidString)
  }

  func testProxyPathAndAnonymousAccess() throws {
    let server = try PlexServer(address: "https://music.example.org/plex/", token: "")
    let request = try server.request(path: "/library/sections")
    XCTAssertNil(request.value(forHTTPHeaderField: "X-Plex-Token"))
    XCTAssertEqual(request.url?.path, "/plex/library/sections")
  }

  func testRejectsInvalidDestinations() throws {
    XCTAssertThrowsError(try PlexServer(address: "https://app.plex.tv/web", token: ""))
    XCTAssertThrowsError(try PlexServer(address: "file:///tmp/song.mp3", token: ""))
    XCTAssertNoThrow(try PlexServer(address: "http://example.org:32400", token: ""))
    XCTAssertThrowsError(try PlexServer(address: "https://home.local/?token=example", token: ""))
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    XCTAssertThrowsError(try server.request(path: "//other.example.org/music"))
    XCTAssertThrowsError(try server.request(path: "/library/%2e%2e/account"))
  }

  func testUnauthorizedServer() throws {
    let server = try PlexServer(address: "https://music.example.org", token: "")
    let response = try XCTUnwrap(
      HTTPURLResponse(
        url: server.baseURL, statusCode: 401,
        httpVersion: nil, headerFields: nil))
    XCTAssertThrowsError(try PlexClient.validate(response)) { error in
      XCTAssertEqual(error as? PlexError, .authorization)
    }
  }

  @MainActor
  func testMusicOnlyAndPaginationIncludingSkippedFormats() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PlexFixture.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    let client = PlexClient(server: server, session: session)
    let sections = try await client.musicSections()
    XCTAssertEqual(sections, [MusicSection(key: "3", folders: ["/data/music"])])
    var songs: [Song] = []
    let leftOut = try await client.loadSongs(in: sections) { songs += $0 }
    XCTAssertEqual(leftOut, ["WMA": 1])
    XCTAssertEqual(songs.map(\.format), [.flac, .mp3])
    let first = try XCTUnwrap(songs.first)
    XCTAssertTrue(first.matches("atlas"))
    XCTAssertTrue(first.matches("north"))
    XCTAssertEqual(first.duration, 123.5)
    XCTAssertEqual(first.track, 4)
    let untagged = try XCTUnwrap(songs.last)
    XCTAssertEqual(untagged.title, "Intro")
    XCTAssertEqual(untagged.artist, "Atlas")
    XCTAssertEqual(untagged.album, "South")
    XCTAssertEqual(untagged.track, 2)
    XCTAssertNil(untagged.albumID)
    XCTAssertEqual(first.genreSources, ["20"])
    let genres = try await client.genres(in: sections)
    XCTAssertEqual(genres, ["20": ["Folk", "Rock"]])
    XCTAssertEqual(first.disc, 2)
    XCTAssertEqual(first.albumID, "\(server.clientID)/20")
    XCTAssertEqual(
      first.source, .plex(part: "/library/parts/1/file.flac", cover: "/library/metadata/2/thumb"))
  }

  @MainActor
  func testStreamRangesAndTemporaryPlaybackFile() async throws {
    XCTAssertEqual(try PlexStream.contentLength("bytes 30-99/100", offset: 30, count: 70), 100)
    XCTAssertThrowsError(try PlexStream.contentLength("bytes 0-99/100", offset: 30, count: 70))
    XCTAssertThrowsError(try PlexStream.contentLength("bytes 0-99/50", offset: 0, count: 100))
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PlexFixture.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    let stream = try PlexStream(
      client: PlexClient(server: server, session: session),
      part: "/library/parts/1/file.flac", format: .flac)
    let asset = try stream.asset()
    XCTAssertEqual(asset.url.scheme, "loomplay")
    XCTAssertNil(asset.url.query)
    let temporary = try await stream.temporaryCopy()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let playable = try await AVURLAsset(url: temporary).load(.isPlayable)
    XCTAssertTrue(playable)
  }

  @MainActor
  func testAVFoundationReadsMP3UsingAuthenticatedRanges() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PlexFixture.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    let stream = try PlexStream(
      client: PlexClient(server: server, session: session),
      part: "/library/parts/3/file.mp3", format: .mp3)
    defer { stream.cancel() }
    let asset = try stream.asset()
    let duration = try await asset.load(.duration)
    XCTAssertEqual(duration.seconds, 1.25, accuracy: 0.15)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    XCTAssertFalse(audio.isEmpty)
  }

  func testRecorderAssemblesPiecesInAnyOrder() async throws {
    let recorder = StreamRecorder(format: .mp3)
    let missing = await recorder.nextGap(limit: 4)
    XCTAssertNil(missing)
    let end = await recorder.write(Data([8, 9]), at: 8, of: 10)
    XCTAssertNil(end)
    let gap = await recorder.nextGap(limit: 4)
    XCTAssertEqual(gap, 0...3)
    let start = await recorder.write(Data([0, 1, 2, 3, 4]), at: 0, of: 10)
    XCTAssertNil(start)
    let rest = await recorder.nextGap(limit: 100)
    XCTAssertEqual(rest, 5...7)
    // Overlapping pieces are normal after seeking.
    let finished = await recorder.write(Data([4, 5, 6, 7, 8]), at: 4, of: 10)
    let file = try XCTUnwrap(finished)
    defer { try? FileManager.default.removeItem(at: file) }
    XCTAssertEqual(try Data(contentsOf: file), Data(0..<10))
    let again = await recorder.write(Data([0]), at: 0, of: 10)
    XCTAssertNil(again)

    let changed = StreamRecorder(format: .mp3)
    _ = await changed.write(Data([0]), at: 0, of: 2)
    let mismatch = await changed.write(Data([1, 2]), at: 1, of: 3)
    XCTAssertNil(mismatch)
    let stopped = await changed.nextGap(limit: 1)
    XCTAssertNil(stopped)
  }
}
