import AVFoundation
import Foundation

/// Only app-owned copies live here. Rebuild their URLs from the current sandbox on every launch.
actor LocalMusic {
  private let folder: URL
  private let files = FileManager.default

  init(folder: URL = URL.applicationSupportDirectory.appending(path: "Music")) {
    self.folder = folder
  }

  func songs() async throws -> [Song] {
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let urls = try files.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil,
      options: .skipsHiddenFiles)
    var songs: [Song] = []
    for url in urls {
      try Task.checkCancellation()
      if let format = Song.Format(name: url.pathExtension) {
        songs.append(await describe(url, format: format))
      }
    }
    return songs.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  func add(_ url: URL) async throws -> Song {
    guard let format = Song.Format(name: url.pathExtension) else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let staging = folder.appending(path: ".\(UUID()).\(format.rawValue)")
    defer { try? files.removeItem(at: staging) }
    try copyFromProvider(url, to: staging)
    guard await isPlayableAudio(staging) else { throw CocoaError(.fileReadCorruptFile) }
    try Task.checkCancellation()
    let base = url.deletingPathExtension().lastPathComponent
    var destination = folder.appending(path: "\(base).\(format.rawValue)")
    var number = 2
    while files.fileExists(atPath: destination.path) {
      destination = folder.appending(path: "\(base) (\(number)).\(format.rawValue)")
      number += 1
    }
    try files.moveItem(at: staging, to: destination)
    return await describe(destination, format: format)
  }

  func remove(_ song: Song) throws {
    guard case .file(let url) = song.source,
      url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
    else { throw CocoaError(.fileWriteNoPermission) }
    try files.removeItem(at: url)
  }

  private func copyFromProvider(_ url: URL, to target: URL) throws {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var coordinationError: NSError?
    var copyError: Error?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) {
      source in
      do { try FileManager.default.copyItem(at: source, to: target) } catch { copyError = error }
    }
    if let coordinationError { throw coordinationError }
    if let copyError { throw copyError }
  }

  private func describe(_ url: URL, format: Song.Format) async -> Song {
    let vorbis = OggVorbis.isVorbis(url) ? try? OggVorbis.details(of: url) : nil
    let asset = AVURLAsset(url: url)
    let tags = (try? await asset.load(.commonMetadata)) ?? []
    func tag(_ key: AVMetadataKey) async -> String? {
      guard let item = tags.first(where: { $0.commonKey == key }),
        let value = try? await item.load(.stringValue), !value.isEmpty
      else { return nil }
      return value
    }
    // Album order lives outside the common tags: ID3 frames for MP3, Vorbis comments for FLAC and
    // OGG, iTunes items for M4A.
    let allTags = (try? await asset.load(.metadata)) ?? []
    func rawTag(_ names: Set<String>) async -> String? {
      if let vorbis { return names.compactMap { vorbis.tags[$0] }.first }
      guard
        let item = allTags.first(where: {
          ($0.key as? String).map { names.contains($0.uppercased()) } ?? false
        }), let value = try? await item.load(.stringValue), !value.isEmpty
      else { return nil }
      return value
    }
    func iTunesTag(_ identifier: AVMetadataIdentifier) async -> String? {
      guard let item = allTags.first(where: { $0.identifier == identifier }) else { return nil }
      return try? await item.load(.stringValue)
    }
    // iTunes keeps "3 of 12" as pairs of bytes: two unused, then the number.
    func iTunesNumber(_ identifier: AVMetadataIdentifier) async -> Int? {
      guard let item = allTags.first(where: { $0.identifier == identifier }),
        let data = try? await item.load(.dataValue), data.count >= 4
      else { return nil }
      let bytes = [UInt8](data)
      let number = Int(bytes[2]) << 8 | Int(bytes[3])
      return number > 0 ? number : nil
    }
    var duration = vorbis?.duration ?? 0
    if vorbis == nil { duration = (try? await asset.load(.duration))?.seconds ?? 0 }
    // Only the file name is known here. Imports don't keep their original folders.
    // iOS doesn't map FLAC's tags to the common ones, so read those by name.
    var title = await tag(.commonKeyTitle)
    if title == nil { title = await rawTag(["TIT2", "TITLE"]) }
    var artist = await tag(.commonKeyArtist)
    if artist == nil { artist = await rawTag(["TPE1", "ARTIST"]) }
    var album = await tag(.commonKeyAlbumName)
    if album == nil { album = await rawTag(["TALB", "ALBUM"]) }
    var track = leadingNumber(await rawTag(["TRCK", "TRACKNUMBER"]))
    if track == nil { track = await iTunesNumber(.iTunesMetadataTrackNumber) }
    var disc = leadingNumber(await rawTag(["TPOS", "DISCNUMBER"]))
    if disc == nil { disc = await iTunesNumber(.iTunesMetadataDiscNumber) }
    var albumArtist = await rawTag(["TPE2", "ALBUMARTIST"])
    if albumArtist == nil { albumArtist = await iTunesTag(.iTunesMetadataAlbumArtist) }
    var genre = await rawTag(["TCON", "GENRE"])
    if genre == nil { genre = await iTunesTag(.iTunesMetadataUserGenre) }
    let details = SongDetails(
      title: title, artist: artist, album: album, track: track, disc: disc,
      file: url.lastPathComponent)
    return Song(
      id: "file/" + url.lastPathComponent, title: details.title, artist: details.artist,
      album: details.album, format: format, duration: duration.isFinite ? max(0, duration) : 0,
      source: .file(url), albumArtist: albumArtist, disc: details.disc,
      track: details.track, genres: Genre.names(inTag: genre))
  }
}

/// Reads the position from tags such as "3" or "3/12".
func leadingNumber(_ text: String?) -> Int? {
  text.flatMap { Int($0.prefix { $0.isNumber }) }
}
