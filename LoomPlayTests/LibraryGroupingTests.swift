import XCTest

@testable import LoomPlay

final class LibraryGroupingTests: XCTestCase {
  func testFormatNames() {
    XCTAssertEqual(
      ["MP3", "m4a", "mp4", "oga", "opus", "wave"].map { Song.Format(name: $0) },
      [.mp3, .m4a, .mp4, .ogg, .ogg, .wav])
    XCTAssertNil(Song.Format(name: "wma"))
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

  func testImportPersistsBothFormatsWithoutOverwritingOrDeletingOriginal() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = LocalMusic(folder: folder)
    let bundle = Bundle(for: PlexFixture.self)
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
      XCTAssertEqual(imported.artist, "LoomPlay")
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
}
