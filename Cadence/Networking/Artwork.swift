import AVFoundation
import ImageIO
import UIKit

actor Artwork {
  static let shared = Artwork()
  private let images = NSCache<NSString, UIImage>()

  /// Covers from Plex. iOS may empty this folder if the phone runs out of space.
  private let folder: URL
  private static let largeSide = 1000

  init(folder: URL = URL.cachesDirectory.appending(path: "Covers")) {
    self.folder = folder
    images.totalCostLimit = 32 * 1024 * 1024
  }

  func clear() { images.removeAllObjects() }

  func deleteSavedCovers() {
    clear()
    try? FileManager.default.removeItem(at: folder)
  }

  /// Returns a Plex cover from this device, or from the server the first time. The server gives a
  /// changed cover a new address, so a saved one never goes out of date.
  func coverData(for song: Song, client: PlexClient?) async throws -> Data? {
    if let saved = try? Data(contentsOf: Downloads.coverURL(for: song)) { return saved }
    guard case .plex(_, let cover?) = song.source else { return nil }
    let file = folder.appending(path: Downloads.safeName(Self.key(for: song, cover: cover)))
    if let saved = try? Data(contentsOf: file) { return saved }
    guard let client else { return nil }
    let request = try client.server.request(path: cover, accept: "image/*")
    let original = try await client.data(for: request)
    // Originals can be several megabytes. Keep one copy at the largest size the app shows.
    guard let bitmap = Self.bitmap(from: original, side: Self.largeSide),
      let data = UIImage(cgImage: bitmap).jpegData(compressionQuality: 0.85)
    else { return nil }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
    return data
  }

  private static func key(for song: Song, cover: String) -> String {
    (song.id.split(separator: "/").first ?? "") + cover
  }

  private static func bitmap(from data: Data, side: Int) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: side,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  func image(for song: Song, client: PlexClient?, large: Bool) async -> UIImage? {
    let side = large ? Self.largeSide : 160
    let key: String
    switch song.source {
    case .file: key = song.id
    case .plex(_, let cover):
      guard let cover else { return nil }
      key = Self.key(for: song, cover: cover)
    }
    let cacheKey = "\(side):\(key)" as NSString
    if let cached = images.object(forKey: cacheKey) { return cached }
    do {
      let data: Data
      switch song.source {
      case .file(let url):
        let tags = try await AVURLAsset(url: url).load(.commonMetadata)
        guard let item = tags.first(where: { $0.commonKey == .commonKeyArtwork }),
          let bytes = try await item.load(.dataValue)
        else { return nil }
        data = bytes
      case .plex:
        guard let bytes = try await coverData(for: song, client: client) else { return nil }
        data = bytes
      }
      try Task.checkCancellation()
      guard let bitmap = Self.bitmap(from: data, side: side) else { return nil }
      let image = UIImage(cgImage: bitmap)
      images.setObject(image, forKey: cacheKey, cost: bitmap.bytesPerRow * bitmap.height)
      return image
    } catch {
      // Missing artwork must not prevent playback.
      return nil
    }
  }
}
