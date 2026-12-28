import AVFoundation
import XCTest

@testable import LoomPlay

final class PlayerTests: XCTestCase {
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

  @MainActor
  func testPlayAndShuffleUseTheScreenAndSkipsUnreachableSongs() throws {
    let tone = try XCTUnwrap(
      Bundle(for: PlexFixture.self).url(forResource: "tone", withExtension: "mp3"))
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
