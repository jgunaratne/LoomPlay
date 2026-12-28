import XCTest

@testable import LoomPlay

final class DownloadsAndPlaylistsTests: XCTestCase {
  func testDownloadProblems() throws {
    // iOS reports 206 when it continues a transfer after a dropped connection.
    XCTAssertNil(DownloadProblem(status: 200))
    XCTAssertNil(DownloadProblem(status: 206))
    XCTAssertEqual(DownloadProblem(status: 401), .refused)
    XCTAssertEqual(DownloadProblem(status: 404)?.isTemporary, false)
    XCTAssertEqual(DownloadProblem(status: 503)?.isTemporary, true)
    XCTAssertTrue(DownloadProblem(URLError(.timedOut)).isTemporary)
    XCTAssertFalse(DownloadProblem(URLError(.cannotWriteToFile)).isTemporary)
    // Downloads saved by earlier versions have no reason or attempt count.
    let old = try JSONEncoder().encode(
      Downloads.Item(
        song: Song(
          id: "s/1", title: "Go", artist: "", album: "", format: .mp3, duration: 1,
          source: .plex(part: "/library/parts/1/a.mp3", cover: nil)), state: .failed))
    XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("problem"))
    XCTAssertNil(try JSONDecoder().decode(Downloads.Item.self, from: old).problem)
  }

  func testDownloadProgressCombinesSongs() {
    XCTAssertEqual(Downloads.fractionDone([]), 0)
    XCTAssertEqual(Downloads.fractionDone([1, 0.5, 0]), 0.5)
    XCTAssertEqual(Downloads.fractionDone([1, 1]), 1)
  }

  func testDownloadRecordsSurviveSavingAndStayInTheirFolder() throws {
    let song = Song(
      id: "server/../../7", title: "Intro", artist: "Atlas", album: "North", format: .flac,
      duration: 9, source: .plex(part: "/library/parts/1/file.flac", cover: nil), track: 4)
    let saved = try JSONEncoder().encode([Downloads.Item(song: song, state: .ready)])
    let restored = try JSONDecoder().decode([Downloads.Item].self, from: saved)
    XCTAssertEqual(restored.first?.song, song)
    XCTAssertEqual(restored.first?.state, .ready)
    XCTAssertEqual(
      Downloads.fileURL(for: song).deletingLastPathComponent().standardizedFileURL.path,
      Downloads.folder.standardizedFileURL.path)
  }

  @MainActor
  func testStreamedSongBecomesDownload() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PlexFixture.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    let part = "/library/parts/3/file.mp3"
    let stream = try PlexStream(
      client: PlexClient(server: server, session: session), part: part, format: .mp3)
    stream.recorder = StreamRecorder(format: .mp3)
    let saved = expectation(description: "The complete song is saved")
    var file: URL?
    stream.onSaved = {
      file = $0
      saved.fulfill()
    }
    let asset = try stream.asset()
    _ = try await asset.load(.duration)
    stream.cancel()
    stream.finishSaving()
    await fulfillment(of: [saved], timeout: 20)
    let received = try XCTUnwrap(file)
    let original = try XCTUnwrap(
      Bundle(for: PlexFixture.self).url(forResource: "tone", withExtension: "mp3"))
    XCTAssertEqual(try Data(contentsOf: received), try Data(contentsOf: original))

    let song = Song(
      id: "test/\(UUID())", title: "Go", artist: "", album: "", format: .mp3, duration: 1,
      source: .plex(part: part, cover: nil))
    let downloads = Downloads()
    let previous = downloads.savesWhilePlaying
    defer { downloads.savesWhilePlaying = previous }
    downloads.savesWhilePlaying = true
    await downloads.keep(song, file: received)
    let kept = try XCTUnwrap(downloads.file(for: song))
    XCTAssertEqual(try Data(contentsOf: kept), try Data(contentsOf: original))
    XCTAssertFalse(FileManager.default.fileExists(atPath: received.path))
    downloads.remove([song])
    XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
  }

  @MainActor
  func testOfflineQueueSkipsToDownloadedSong() throws {
    let songs = (1...3).map { number in
      Song(
        id: "s/\(number)", title: "\(number)", artist: "", album: "", format: .mp3, duration: 1,
        source: .plex(part: "/library/parts/\(number)/a.mp3", cover: nil))
    }
    let tone = try XCTUnwrap(
      Bundle(for: PlexFixture.self).url(forResource: "tone", withExtension: "mp3"))
    let player = Player()
    player.isOffline = { true }
    player.localFile = { $0.id == "s/2" ? nil : tone }
    player.play(songs, startingAt: songs[0], client: nil)
    XCTAssertEqual(player.current?.id, "s/1")
    player.next()
    XCTAssertEqual(player.current?.id, "s/3")
    XCTAssertNil(player.failure)
    player.stop()
  }

  func testConnectionNeedsTwoResultsToChange() {
    var health = ConnectionHealth()
    health.record(reached: false)
    health.record(reached: true)
    health.record(reached: false)
    XCTAssertFalse(health.isLost)
    health.record(reached: false)
    XCTAssertTrue(health.isLost)
    health.record(reached: true)
    XCTAssertTrue(health.isLost)
    health.record(reached: true)
    XCTAssertFalse(health.isLost)
  }

  func testCoversStayOnDevice() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PlexFixture.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    let client = PlexClient(server: server, session: session)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let song = Song(
      id: "\(UUID())/1", title: "Go", artist: "", album: "", format: .mp3, duration: 1,
      source: .plex(part: "/library/parts/1", cover: "/library/metadata/2/thumb"))
    let missing = await Artwork(folder: folder).image(for: song, client: nil, large: false)
    XCTAssertNil(missing)
    let first = await Artwork(folder: folder).image(for: song, client: client, large: false)
    XCTAssertNotNil(first)
    // A new launch, with no server to ask.
    let relaunched = Artwork(folder: folder)
    let saved = await relaunched.image(for: song, client: nil, large: true)
    XCTAssertNotNil(saved)
    await relaunched.deleteSavedCovers()
    let deleted = await relaunched.image(for: song, client: nil, large: false)
    XCTAssertNil(deleted)
  }

  func testGeminiPicksOnlySongsWeSent() throws {
    let songs = (0..<3).map { number in
      Song(
        id: "\(number)", title: "Song\n\(number)", artist: "Atlas", album: "North", format: .mp3,
        duration: 1, source: .plex(part: "/library/parts/\(number)", cover: nil), genres: ["Rock"])
    }
    XCTAssertEqual(
      GeminiClient.listing(of: songs), "[Atlas / North / Rock]\n0 Song 0\n1 Song 1\n2 Song 2")
    func reply(_ text: String, finish: String = "STOP") throws -> Data {
      try JSONSerialization.data(withJSONObject: [
        "candidates": [
          [
            "finishReason": finish,
            "content": ["parts": [["text": "hmm", "thought": true], ["text": text]]],
          ]
        ]
      ])
    }
    let answer =
      #"{"playlists":[{"name":"Drive","description":"Go","songs":[2,0,2,99,-1]},{"name":"None","description":"","songs":[7]}]}"#
    XCTAssertEqual(
      try GeminiClient.drafts(from: reply(answer), songs: songs),
      [PlaylistDraft(name: "Drive", summary: "Go", songs: [songs[2], songs[0]])])
    XCTAssertThrowsError(
      try GeminiClient.drafts(from: reply(answer, finish: "MAX_TOKENS"), songs: songs))
    XCTAssertThrowsError(try GeminiClient.drafts(from: reply("Sorry"), songs: songs))
    XCTAssertThrowsError(try GeminiClient(key: "two words"))
    XCTAssertEqual(
      GeminiClient.problem(
        status: 400, body: Data(#"{"error":{"details":"API_KEY_INVALID"}}"#.utf8)),
      .key)
    XCTAssertEqual(GeminiClient.problem(status: 429, body: Data()), .quota)
    let many =
      songs
      + (3..<50).map { number in
        Song(
          id: "\(number)", title: "Other", artist: "", album: "", format: .mp3, duration: 1,
          source: .plex(part: "/library/parts/\(number)", cover: nil))
      }
    let picked = GeminiClient.candidates(from: many, for: "some rock", limit: 10)
    XCTAssertEqual(picked.count, 10)
    XCTAssertTrue(songs.allSatisfy(picked.contains))
  }

  func testGeminiRetriesOnceAfterSuspension() async throws {
    let calls = Counter()
    let value = try await PlaylistStore.retryingOnce {
      if await calls.next() == 1 { throw URLError(.networkConnectionLost) }
      return "done"
    }
    XCTAssertEqual(value, "done")
    let refusals = Counter()
    do {
      _ = try await PlaylistStore.retryingOnce { () -> String in
        _ = await refusals.next()
        throw GeminiProblem.quota
      }
      XCTFail("A refusal shouldn't be retried")
    } catch {
      XCTAssertEqual(error as? GeminiProblem, .quota)
    }
    let count = await refusals.value
    XCTAssertEqual(count, 1)
  }

  @MainActor
  func testPlaylistsAreSaved() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/playlists.json")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let song = Song(
      id: "1", title: "Go", artist: "", album: "", format: .mp3, duration: 1,
      source: .plex(part: "/library/parts/1", cover: nil))
    let store = PlaylistStore(file: file)
    let playlist = store.create(name: "Drive", songs: [song])
    store.add([song], to: playlist.id)
    store.rename(playlist.id, to: "  ")
    let restored = PlaylistStore(file: file)
    restored.open()
    XCTAssertEqual(restored.playlists, [playlist])
    restored.remove(song, from: playlist.id)
    XCTAssertEqual(restored.playlist(playlist.id)?.songs, [])
    restored.delete(playlist.id)
    XCTAssertTrue(restored.playlists.isEmpty)
  }
}
