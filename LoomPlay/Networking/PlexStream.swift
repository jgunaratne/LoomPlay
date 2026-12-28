import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// AVPlayer sees a private URL. Only URLSession talks to Plex, with the token in a header. Install
/// on the main queue so load, cancellation and seek callbacks are serialized.
@MainActor
final class PlexStream: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
  private let client: PlexClient
  private let request: URLRequest
  private let format: Song.Format
  private static let pieceSize = 512 * 1024
  /// Set both of these to keep the song. `onSaved` takes ownership of the file.
  var recorder: StreamRecorder?
  var onSaved: (URL) -> Void = { _ in }
  private var pending: [ObjectIdentifier: Task<Void, Never>] = [:]

  init(client: PlexClient, part: String, format: Song.Format) throws {
    self.client = client
    self.format = format
    request = try client.server.request(path: part, accept: "*/*")
  }

  func asset() throws -> AVURLAsset {
    guard let url = URL(string: "loomplay://audio/\(UUID()).\(format.rawValue)") else {
      throw PlexError.address
    }
    let asset = AVURLAsset(url: url)
    asset.resourceLoader.setDelegate(self, queue: .main)
    return asset
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
  ) -> Bool {
    let id = ObjectIdentifier(loadingRequest)
    pending[id] = Task { [weak self] in
      guard let self else { return }
      defer { pending[id] = nil }
      do {
        try await supply(loadingRequest)
        if !Task.isCancelled && !loadingRequest.isCancelled { loadingRequest.finishLoading() }
      } catch {
        if !Task.isCancelled && !loadingRequest.isCancelled {
          loadingRequest.finishLoading(with: error)
        }
      }
    }
    return true
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest
  ) {
    pending.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
  }

  func cancel() {
    for task in pending.values { task.cancel() }
    pending.removeAll()
  }

  private func supply(_ loading: AVAssetResourceLoadingRequest) async throws {
    let target = loading.dataRequest
    var offset = max(target?.currentOffset ?? 0, target?.requestedOffset ?? 0)
    var end: Int64 = 2  // A content-information probe may have no data request.
    if let target {
      end =
        target.requestsAllDataToEndOfResource
        ? Int64.max : target.requestedOffset + Int64(target.requestedLength)
    }
    while offset < end {
      try Task.checkCancellation()
      let last = min(offset + Int64(Self.pieceSize), end) - 1
      let (data, size) = try await fetch(offset...last)
      try Task.checkCancellation()
      if let info = loading.contentInformationRequest {
        info.contentType = format.contentType.identifier
        info.contentLength = size
        info.isByteRangeAccessSupported = true
      }
      target?.respond(with: data)
      await record(data, at: offset, of: size)
      offset += Int64(data.count)
      end = min(end, size)
    }
  }

  /// Fetches whatever the player skipped. Call when a song has played to its end. This keeps going
  /// after `cancel`, so the next song can start meanwhile.
  func finishSaving() {
    guard let recorder else { return }
    Task {
      while let gap = await recorder.nextGap(limit: Self.pieceSize) {
        guard let (data, size) = try? await fetch(gap) else { return }
        await record(data, at: gap.lowerBound, of: size)
      }
    }
  }

  private func record(_ data: Data, at offset: Int64, of size: Int64) async {
    if let file = await recorder?.write(data, at: offset, of: size) { onSaved(file) }
  }

  private func fetch(_ range: ClosedRange<Int64>) async throws -> (Data, Int64) {
    var piece = request
    piece.setValue(
      "bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
    piece.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    return try await Self.fetch(piece, session: client.session, range: range)
  }

  // A proxy may ignore Range and return a whole FLAC. Keep that response off the heap,
  // and perform all synchronous disk reads away from the main actor.
  private nonisolated static func fetch(
    _ chunk: URLRequest, session: URLSession, range: ClosedRange<Int64>
  ) async throws -> (Data, Int64) {
    let (file, response) = try await session.download(for: chunk)
    defer { try? FileManager.default.removeItem(at: file) }
    try Task.checkCancellation()
    try PlexClient.validate(response)
    guard let http = response as? HTTPURLResponse, http.statusCode == 206,
      let header = http.value(forHTTPHeaderField: "Content-Range")
    else { throw PlexError.response }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: range.count + 1), data.count <= range.count else {
      throw PlexError.response
    }
    return (data, try contentLength(header, offset: range.lowerBound, count: data.count))
  }

  nonisolated static func contentLength(_ header: String, offset: Int64, count: Int) throws -> Int64
  {
    let pieces = header.split(separator: "/")
    let next = offset + Int64(count)
    guard pieces.count == 2, count > 0, pieces[0] == "bytes \(offset)-\(next - 1)",
      let size = Int64(pieces[1]), next <= size
    else { throw PlexError.response }
    return size
  }

  /// Some servers don't offer byte ranges, and some files need a local URL for decoding.
  func temporaryCopy() async throws -> URL {
    let (file, response) = try await client.session.download(for: request)
    defer { try? FileManager.default.removeItem(at: file) }
    try Task.checkCancellation()
    try PlexClient.validate(response)
    let copy = FileManager.default.temporaryDirectory.appending(
      path: "\(UUID()).\(format.rawValue)")
    try FileManager.default.moveItem(at: file, to: copy)
    return copy
  }
}
