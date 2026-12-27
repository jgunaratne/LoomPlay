import AVFoundation
import CarPlay
import UIKit
import XCTest

@testable import Cadence

final class CadenceTests: XCTestCase {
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
    XCTAssertEqual(asset.url.scheme, "cadence")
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

  @MainActor
  func testEveryFormatPlaysFromFilesAndFromPlex() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PlexFixture.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    let client = PlexClient(server: server, session: session)
    let player = Player()
    defer { player.stop() }
    for (name, format) in [
      ("tone", Song.Format.mp3), ("tone", .flac), ("tone", .m4a), ("alac", .m4a), ("tone", .mp4),
      ("tone", .wav), ("tone", .ogg), ("opus", .ogg), ("stereo", .ogg),
    ] {
      let file = try fixture(name, format.rawValue)
      let part = "/library/parts/\(name)/file.\(format.rawValue)"
      for source in [Song.Source.file(file), .plex(part: part, cover: nil)] {
        let song = Song(
          id: "\(source)", title: name, artist: "", album: "", format: format, duration: 0,
          source: source)
        player.play([song], startingAt: song, client: client)
        for _ in 0..<150 where player.position < 0.4 && player.failure == nil {
          try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(player.failure, "\(source)")
        XCTAssertGreaterThanOrEqual(player.position, 0.4, "\(source)")
        XCTAssertGreaterThan(player.duration, 1, "\(source)")
      }
    }
  }

  func testVorbisMatchesReferenceDecoder() async throws {
    // Both files have the plain 44-byte header and 16-bit samples.
    func samples(_ url: URL) throws -> [Int] {
      let bytes = [UInt8](try Data(contentsOf: url).dropFirst(44))
      return stride(from: 0, to: bytes.count - 1, by: 2).map {
        Int(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8))
      }
    }
    let url = try fixture("stereo", "ogg")
    XCTAssertTrue(OggVorbis.isVorbis(url))
    XCTAssertFalse(OggVorbis.isVorbis(try fixture("opus", "ogg")))
    let decoded = try await OggVorbis.decode(url)
    defer { try? FileManager.default.removeItem(at: decoded) }
    let ours = try samples(decoded)
    // Made from stereo.ogg by ffmpeg.
    let reference = try samples(try fixture("stereo", "wav"))
    XCTAssertEqual(ours.count, reference.count)
    let largest = zip(ours, reference).map { abs($0 - $1) }.max() ?? .max
    XCTAssertLessThanOrEqual(largest, 3)
    XCTAssertGreaterThan(reference.map(abs).max() ?? 0, 6000)
    XCTAssertEqual(try AVAudioFile(forReading: decoded).fileFormat.channelCount, 2)
  }

  func testDamagedVorbisNeverCrashes() async throws {
    let original = [UInt8](try Data(contentsOf: fixture("tone", "ogg")))
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).ogg")
    defer { try? FileManager.default.removeItem(at: url) }
    var state: UInt64 = 42
    func random(_ limit: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(limit))
    }
    for round in 0..<400 {
      var bytes = original
      for _ in 0..<1 + random(12) {
        // Most of the risk is in the headers.
        let limit = round % 2 == 0 ? bytes.count : min(4500, bytes.count)
        bytes[random(limit)] = UInt8(random(256))
      }
      if round % 5 == 0 { bytes.removeLast(random(bytes.count)) }
      try Data(bytes).write(to: url)
      _ = await isPlayableAudio(url)
      if let output = try? await OggVorbis.decode(url) {
        try FileManager.default.removeItem(at: output)
      }
    }
  }

  func testImportReadsTagsOfEveryFormat() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = LocalMusic(folder: folder)
    for (name, type) in [
      ("tone", "m4a"), ("alac", "m4a"), ("tone", "mp4"), ("tone", "ogg"), ("opus", "ogg"),
    ] {
      let song = try await store.add(try fixture(name, type))
      XCTAssertEqual([song.title, song.artist, song.album], ["Tone", "Atlas", "North"], type)
      XCTAssertEqual([song.track, song.disc], [3, 2], type)
      XCTAssertEqual(song.albumArtist, "Atlas Trio", type)
      XCTAssertEqual(song.genres, ["Folk"], type)
      XCTAssertEqual(song.duration, 1.25, accuracy: 0.05, type)
    }
    let wave = try await store.add(try fixture("tone", "wav"))
    XCTAssertEqual(wave.format, .wav)
    XCTAssertEqual(wave.duration, 1.25, accuracy: 0.05)
    let saved = try await store.songs()
    XCTAssertEqual(saved.count, 6)
  }

  func testFormatNames() {
    XCTAssertEqual(
      ["MP3", "m4a", "mp4", "oga", "opus", "wave"].map { Song.Format(name: $0) },
      [.mp3, .m4a, .mp4, .ogg, .ogg, .wav])
    XCTAssertNil(Song.Format(name: "wma"))
  }

  private func fixture(_ name: String, _ type: String) throws -> URL {
    try XCTUnwrap(Bundle(for: CadenceTests.self).url(forResource: name, withExtension: type))
  }

  func testImportPersistsBothFormatsWithoutOverwritingOrDeletingOriginal() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = LocalMusic(folder: folder)
    let bundle = Bundle(for: CadenceTests.self)
    let mp3 = try XCTUnwrap(bundle.url(forResource: "tone", withExtension: "mp3"))
    let flac = try XCTUnwrap(bundle.url(forResource: "tone", withExtension: "flac"))
    let song = try await store.add(mp3)
    let other = try await store.add(flac)
    let duplicate = try await store.add(mp3)
    XCTAssertNotEqual(song.id, duplicate.id)
    XCTAssertEqual(song.format, .mp3)
    XCTAssertEqual(other.format, .flac)
    for imported in [song, other] {
      XCTAssertEqual(imported.title, "Test tone")
      XCTAssertEqual(imported.artist, "Cadence")
      XCTAssertEqual(imported.album, "Fixtures")
    }
    XCTAssertEqual(other.duration, 1.25, accuracy: 0.1)
    let restored = try await LocalMusic(folder: folder).songs()
    XCTAssertEqual(Set(restored.map(\.id)), [song.id, other.id, duplicate.id])
    try await store.remove(song)
    let remaining = try await store.songs()
    XCTAssertEqual(remaining.count, 2)
    XCTAssertTrue(FileManager.default.fileExists(atPath: mp3.path))
  }

  func testAlbumsGroupAndOrderSongs() throws {
    func song(
      _ id: String, _ album: String, artist: String = "A", albumArtist: String? = nil,
      disc: Int? = nil, track: Int? = nil
    ) -> Song {
      Song(
        id: id, title: id, artist: artist, album: album, format: .mp3, duration: 1,
        source: .file(URL(fileURLWithPath: "/\(id).mp3")), albumArtist: albumArtist, disc: disc,
        track: track)
    }
    let albums = Album.group([
      song("d2t1", "Zebra", disc: 2, track: 1), song("t10", "Zebra", track: 10),
      song("t2", "Zebra", track: 2), song("other", "Zebra", artist: "B"),
      song("10 last", "Mix", artist: "X", albumArtist: "Various"),
      song("2 first", "Mix", artist: "Y", albumArtist: "Various"), song("loose", ""),
    ])
    XCTAssertEqual(albums.count, 4)
    XCTAssertEqual(albums.filter { $0.title == "Zebra" }.count, 2)
    let zebra = try XCTUnwrap(albums.first { $0.title == "Zebra" && $0.artist == "A" })
    XCTAssertEqual(zebra.orderedSongs.map(\.id), ["t2", "t10", "d2t1"])
    let mix = try XCTUnwrap(albums.first { $0.title == "Mix" })
    XCTAssertEqual(mix.artist, "Various")
    XCTAssertEqual(mix.orderedSongs.map(\.id), ["2 first", "10 last"])
    XCTAssertEqual(leadingNumber("3/12"), 3)
    XCTAssertNil(leadingNumber("A1"))
  }

  func testGenresGroupSongs() {
    func song(_ id: String, _ genres: [String]?) -> Song {
      Song(
        id: id, title: id, artist: "", album: "", format: .mp3, duration: 1,
        source: .plex(part: "/library/parts/\(id)", cover: nil), genres: genres)
    }
    let groups = Genre.group([
      song("a", ["Rock", "Folk"]), song("b", ["rock", "Rock"]), song("c", nil), song("d", []),
    ])
    XCTAssertEqual(groups.map(\.title), ["Folk", "Rock", "No genre"])
    XCTAssertEqual(groups.map { $0.songs.map(\.id) }, [["a"], ["a", "b"], ["c", "d"]])
    XCTAssertEqual(Genre.names(inTag: "Rock; Pop"), ["Rock", "Pop"])
    XCTAssertEqual(Genre.names(inTag: "(17)"), ["Rock"])
    XCTAssertEqual(Genre.names(inTag: "(4)Eurodisco"), ["Eurodisco"])
    XCTAssertEqual(Genre.names(inTag: "80s"), ["80s"])
    XCTAssertEqual(Genre.names(inTag: nil), [])
  }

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
      Bundle(for: CadenceTests.self).url(forResource: "tone", withExtension: "mp3"))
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

  @MainActor
  func testPlayAndShuffleUseTheScreenAndSkipsUnreachableSongs() throws {
    let tone = try XCTUnwrap(
      Bundle(for: CadenceTests.self).url(forResource: "tone", withExtension: "mp3"))
    let stored = (1...3).map { number in
      Song(
        id: "file/\(number)", title: "\(number)", artist: "", album: "", format: .mp3, duration: 1,
        source: .file(tone))
    }
    let remote = Song(
      id: "s/1", title: "Away", artist: "", album: "", format: .mp3, duration: 1,
      source: .plex(part: "/library/parts/1/a.mp3", cover: nil))
    // Without a server, only stored songs can play.
    let library = MusicLibrary()
    library.player.setShuffled(false)
    library.togglePlay()
    XCTAssertNil(library.player.current)
    library.screenSongs = { stored + [remote, stored[0]] }
    library.togglePlay()
    XCTAssertEqual(library.player.queue.songs, stored)
    library.player.stop()
    // With nothing loaded, turning on Shuffle also starts the music.
    library.toggleShuffle()
    XCTAssertTrue(library.player.isShuffled)
    XCTAssertTrue(library.player.isPlaying)
    XCTAssertEqual(library.player.queue.songs.map(\.id).sorted(), stored.map(\.id))
    let current = library.player.current
    library.toggleShuffle()
    XCTAssertFalse(library.player.isShuffled)
    XCTAssertEqual(library.player.current, current)
    XCTAssertEqual(library.player.queue.songs, stored)
    library.player.stop()
  }

  @MainActor
  func testPlayButtonPausesResumesAndFollowsThePage() throws {
    let tone = try fixture("tone", "mp3")
    func songs(_ ids: ClosedRange<Int>) -> [Song] {
      ids.map {
        Song(
          id: "\($0)", title: "\($0)", artist: "", album: "", format: .mp3, duration: 1,
          source: .file(tone))
      }
    }
    let library = MusicLibrary()
    let player = library.player
    player.setShuffled(false)
    library.screenSongs = { songs(1...2) }
    library.togglePlay()
    XCTAssertEqual(player.current?.id, "1")
    XCTAssertTrue(player.isPlaying)
    library.togglePlay()
    XCTAssertFalse(player.isPlaying)
    // A page with everything resumes and keeps the shorter queue.
    library.screenSongs = { songs(1...9) }
    library.togglePlay()
    XCTAssertTrue(player.isPlaying)
    XCTAssertEqual(player.queue.songs, songs(1...2))
    library.togglePlay()
    // Another page starts its own songs.
    library.screenSongs = { songs(3...6) }
    library.togglePlay()
    XCTAssertEqual(player.current?.id, "3")
    XCTAssertEqual(player.queue.songs, songs(3...6))
    library.togglePlay()
    // A shorter page with the current song resumes it and continues with that page.
    library.screenSongs = { songs(2...4) }
    library.togglePlay()
    XCTAssertEqual(player.current?.id, "3")
    XCTAssertEqual(player.queue.songs, songs(2...4))
    player.stop()
  }

  func testShufflingKeepsTheCurrentSongAndCanBeUndone() {
    let songs = (0..<20).map {
      Song(
        id: "\($0)", title: "", artist: "", album: "", format: .mp3, duration: 1,
        source: .file(URL(fileURLWithPath: "/\($0).mp3")))
    }
    var queue = PlayQueue()
    queue.start(songs, at: songs[7])
    queue.setShuffled(true)
    XCTAssertEqual(queue.current, songs[7])
    XCTAssertEqual(queue.index, 0)
    XCTAssertNotEqual(queue.songs, songs)
    XCTAssertEqual(Set(queue.songs.map(\.id)), Set(songs.map(\.id)))
    queue.jump(to: songs[3])
    queue.remove(songs[0])
    queue.setShuffled(false)
    XCTAssertEqual(queue.current, songs[3])
    XCTAssertEqual(queue.songs, Array(songs.dropFirst()))
  }

  @MainActor
  func testCarPlayShowsTheSamePagesAsThePhone() async throws {
    let library = MusicLibrary()
    let scene = CarPlaySceneDelegate()
    scene.library = library
    scene.showLibrary()
    // Only the choice of source is left without music.
    XCTAssertEqual(scene.libraryTab.sections.count, 1)
    await library.add([try fixture("tone", "m4a")])
    let song = try XCTUnwrap(library.local.first)
    scene.showLibrary()
    func titles(_ template: CPListTemplate, _ section: Int) -> [String?] {
      template.sections[section].items.map { ($0 as? CPListItem)?.text }
    }
    XCTAssertEqual(titles(scene.libraryTab, 0), ["Play all", "Shuffle"])
    XCTAssertEqual(titles(scene.libraryTab, 1), ["Albums", "Artists", "Songs", "Genres"])
    XCTAssertEqual(titles(scene.libraryTab, 2), ["On this iPhone"])
    library.playlists.create(name: "Drive", songs: [song])
    scene.showLibrary()
    XCTAssertTrue(titles(scene.playlistsTab, 0).contains("Drive"))
    await library.remove(song)
  }

  @MainActor
  func testJumpingLandsInTheRightPlaceAndPlaysOn() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PlexFixture.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let server = try PlexServer(address: "https://music.example.org", token: "fixture")
    let client = PlexClient(server: server, session: session)
    let player = Player()
    defer { player.stop() }
    let file = try fixture("minutes", "mp3")
    for source in [
      Song.Source.file(file), .plex(part: "/library/parts/minutes/file.mp3", cover: nil),
    ] {
      let song = Song(
        id: "\(source)", title: "", artist: "", album: "", format: .mp3, duration: 120,
        source: source)
      player.play([song], client: client)
      for _ in 0..<100 where player.position < 0.3 {
        try await Task.sleep(for: .milliseconds(100))
      }
      for target in [90.0, 20] {
        player.seek(to: target)
        for _ in 0..<50 where player.position < target + 1 {
          // It must never show the old place again.
          XCTAssertEqual(player.position, target, accuracy: 2, "\(source)")
          try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.position, target + 1, accuracy: 1, "\(source)")
      }
    }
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
  func testOfflineQueueSkipsToDownloadedSong() throws {
    let songs = (1...3).map { number in
      Song(
        id: "s/\(number)", title: "\(number)", artist: "", album: "", format: .mp3, duration: 1,
        source: .plex(part: "/library/parts/\(number)/a.mp3", cover: nil))
    }
    let tone = try XCTUnwrap(
      Bundle(for: CadenceTests.self).url(forResource: "tone", withExtension: "mp3"))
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

  func testSplitAlbumsMergeIntoOneRow() throws {
    func song(
      _ id: String, _ album: String, _ artist: String, server: String? = nil,
      folder: String? = nil, format: Song.Format = .mp3, title: String? = nil
    ) -> Song {
      Song(
        id: id, title: title ?? id, artist: artist, album: album, format: format, duration: 100,
        source: .plex(part: "/library/parts/\(id)", cover: nil), albumID: server, folder: folder)
    }
    let albums = Album.group([
      // One album the server split five ways.
      song("a", "North Star", "Atlas", server: "1"),
      song("b", "North star", "Atlas feat. Vega", server: "2"),
      song("c", "North Star (Disc 2)", "The Atlas", server: "3", folder: "Atlas/North"),
      song("d", "North Star", "Someone Else", server: "4", folder: "Atlas/North"),
      song("e", "North Star", "", folder: "Atlas/North"),
      // Same name, different music.
      song("f", "Greatest Hits", "Atlas", server: "5"),
      song("g", "Greatest Hits", "Vega", server: "6"),
      // Same folder, different albums.
      song("h", "South", "Atlas", server: "7", folder: "Atlas/North"),
      // Two formats of one track.
      song("i", "West", "Atlas", server: "8", title: "Go"),
      song("j", "West", "Atlas", server: "9", format: .flac, title: "Go"),
    ])
    XCTAssertEqual(
      albums.map(\.title), ["Greatest Hits", "Greatest Hits", "North Star", "South", "West"])
    let merged = try XCTUnwrap(albums.first { $0.title == "North Star" })
    XCTAssertEqual(merged.songs.map(\.id), ["a", "b", "c", "d", "e"])
    XCTAssertEqual(merged.artist, "Atlas")
    XCTAssertEqual(merged.id, "album/a")
    XCTAssertEqual(albums.last?.songs.map(\.id), ["j"])
    XCTAssertEqual(Set(albums.map(\.id)).count, albums.count)
  }

  func testAlbumsWithTheSameNameStaySeparateWhenTheirTracksDiffer() throws {
    func song(_ album: String, _ server: String, _ track: Int, _ title: String) -> Song {
      Song(
        id: "\(server)/\(track)", title: title, artist: "Atlas", album: album, format: .mp3,
        duration: 100, source: .plex(part: "/library/parts/1", cover: nil), albumID: server,
        track: track)
    }
    let albums = Album.group([
      song("Live", "1980", 1, "Hello"), song("Live", "1980", 2, "Rain"),
      song("Live", "2001", 1, "Doors"), song("Live", "2001", 2, "Tide"),
      // The rest of the 1980 album, which the server filed separately.
      song("Live", "1980b", 3, "Goodbye"),
      song("North Star", "s", 1, "Hello"), song("North Star (Live)", "l", 1, "Hello"),
      song("Box", "b1", 1, "One"), song("Box (Disc 2)", "b2", 1, "Two"),
    ])
    XCTAssertEqual(albums.map(\.title), ["Box", "Live", "Live", "North Star", "North Star (Live)"])
    XCTAssertEqual(albums.map(\.songs.count), [2, 3, 2, 1, 1])
  }

  func testArtistsGroupSongs() {
    func song(_ id: String, _ artist: String, albumArtist: String? = nil) -> Song {
      Song(
        id: id, title: id, artist: artist, album: "", format: .mp3, duration: 1,
        source: .plex(part: "/library/parts/1", cover: nil), albumArtist: albumArtist)
    }
    let artists = Artist.group([
      song("a", "Atlas feat. Vega"), song("b", "Atlas"), song("c", "The Zephyrs"),
      song("d", "Guest", albumArtist: "Atlas"), song("e", ""), song("f", "Vega"),
    ])
    XCTAssertEqual(artists.map(\.name), ["Atlas", "Vega", "The Zephyrs", "Unknown artist"])
    XCTAssertEqual(artists.first?.songs.map(\.id), ["a", "b", "d"])
  }

  func testMissingDetailsComeFromFileLocation() {
    func details(
      _ file: String, title: String? = nil, artist: String? = nil, album: String? = nil,
      track: Int? = nil
    ) -> [String] {
      let found = SongDetails(
        title: title, artist: artist, album: album, track: track, file: file, roots: ["/m"])
      return [found.title, found.artist, found.album, found.track.map(String.init) ?? ""]
    }
    let unknown = "[Unknown Album]"
    XCTAssertEqual(
      details("/m/Atlas/North/CD 2/07. Go.mp3", album: unknown), ["Go", "Atlas", "North", "7"])
    XCTAssertEqual(
      details("/m/Atlas - North/Atlas - 03 - Go.mp3", album: unknown),
      ["Go", "Atlas", "North", "3"])
    XCTAssertEqual(details("/m/Atlas - Go.mp3", album: unknown), ["Go", "Atlas", "", ""])
    XCTAssertEqual(
      details("D:\\x\\Atlas\\Go.mp3", title: "Go", artist: "Atlas"), ["Go", "Atlas", "", ""])
    XCTAssertEqual(
      details("/m/Atlas/Go.mp3", title: "Go", artist: "Atlas", album: unknown),
      ["Go", "Atlas", "", ""])
    // Restores a dropped beginning.
    XCTAssertEqual(details("/m/99 Problems.mp3", title: "Problems")[0], "99 Problems")
    XCTAssertEqual(
      details("/m/A/B/04 The Long Way.mp3", title: "Long Way", artist: "A", album: "B")[0],
      "The Long Way")
    // Leaves real tags alone.
    XCTAssertEqual(
      details("/m/A/X/04 A Go.mp3", title: "Go", artist: "A", album: "B", track: 4),
      ["Go", "A", "B", "4"])
    XCTAssertEqual(
      details("/m/A/B/A - B - 04 - Go.mp3", title: "Go", artist: "A", album: "B")[0], "Go")
    XCTAssertEqual(details("/m/A/B/whatever.mp3", title: "Go", artist: "C")[0], "Go")
  }

  func testQueueBoundsAndRemoval() throws {
    let songs = (1...3).map { number in
      Song(
        id: String(number), title: "Title", artist: "", album: "", format: .mp3, duration: 20,
        source: .file(URL(fileURLWithPath: "/song.mp3")))
    }
    var queue = PlayQueue()
    queue.start(songs, at: songs[1])
    XCTAssertTrue(queue.hasNext)
    queue.remove(songs[0])
    XCTAssertEqual(queue.current, songs[1])
    queue.move(by: -1)
    XCTAssertEqual(queue.current, songs[1])
    queue.move(by: 1)
    XCTAssertFalse(queue.hasNext)
    queue.move(by: 1)
    XCTAssertEqual(queue.current, songs[2])
  }
}

private actor Counter {
  private(set) var value = 0
  func next() -> Int {
    value += 1
    return value
  }
}

/// Intercepts every request. No server or credentials are needed to exercise the Plex contract.
private final class PlexFixture: URLProtocol {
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
        let file = Bundle(for: CadenceTests.self).url(
          forResource: folder, withExtension: url.pathExtension)
      else { throw URLError(.fileDoesNotExist) }
      return try Data(contentsOf: file)
    }
    if url.path == "/library/parts/1/file.flac" || url.path == "/library/parts/3/file.mp3" {
      guard
        let file = Bundle(for: CadenceTests.self).url(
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
