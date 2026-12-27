import Foundation

/// Assembles a streamed song on disk from the pieces the player happened to ask for. Anything that
/// goes wrong here only stops the recording, never the music.
actor StreamRecorder {
  private let file: URL
  private var handle: FileHandle?
  private var received = IndexSet()
  private var size: Int?

  init(format: Song.Format) {
    file = FileManager.default.temporaryDirectory.appending(
      path: "\(UUID()).\(format.rawValue)")
  }

  deinit {
    // Once a finished file has been handed over, `handle` is nil and the file isn't ours.
    if handle != nil { try? FileManager.default.removeItem(at: file) }
  }

  /// Returns the finished file, once, when these bytes complete it. The caller then owns it.
  func write(_ data: Data, at offset: Int64, of total: Int64) -> URL? {
    if size == nil {
      size = Int(total)
      FileManager.default.createFile(atPath: file.path, contents: nil)
      handle = try? FileHandle(forWritingTo: file)
    }
    guard let handle, let size else { return nil }
    do {
      // A different size means that the file changed on the server.
      guard size == Int(total) else { throw CocoaError(.fileReadCorruptFile) }
      try handle.seek(toOffset: UInt64(offset))
      try handle.write(contentsOf: data)
      received.insert(integersIn: Int(offset)..<Int(offset) + data.count)
      guard received.count == size else { return nil }
      try handle.close()
      self.handle = nil
      return file
    } catch {
      try? handle.close()
      self.handle = nil
      try? FileManager.default.removeItem(at: file)
      return nil
    }
  }

  /// The next missing piece, or nil when nothing is missing or the recording has stopped.
  func nextGap(limit: Int) -> ClosedRange<Int64>? {
    guard handle != nil, let size else { return nil }
    guard let gap = IndexSet(integersIn: 0..<size).subtracting(received).rangeView.first else {
      return nil
    }
    return Int64(gap.lowerBound)...Int64(min(gap.upperBound, gap.lowerBound + limit) - 1)
  }
}
