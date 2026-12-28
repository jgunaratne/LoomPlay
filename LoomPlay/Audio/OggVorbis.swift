import AVFoundation
import Foundation

/// iOS plays every format in `Song.Format` except OGG files that hold Vorbis. Those are turned into
/// a temporary WAV file for playing.
enum OggVorbis {
  struct Details {
    /// Names are in capitals, such as TITLE.
    var tags: [String: String] = [:]
    var duration: TimeInterval = 0
  }

  static func isVorbis(_ url: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: url),
      let start = try? handle.read(upToCount: 4096)
    else { return false }
    try? handle.close()
    var pages = OggPackets([UInt8](start))
    return pages.next() != nil
  }

  static func details(of url: URL) throws -> Details {
    var packets = OggPackets([UInt8](try Data(contentsOf: url, options: .mappedIfSafe)))
    guard let first = packets.next(), let comments = packets.next() else {
      throw VorbisError.damaged
    }
    var bits = VorbisBits(first, skipping: 12)
    let rate = bits.read(32)
    var details = Details(tags: tags(in: comments))
    if rate > 0 { details.duration = Double(packets.sampleCount) / Double(rate) }
    return details
  }

  private static func tags(in packet: [UInt8]) -> [String: String] {
    guard VorbisDecoder.isHeader(packet, kind: 3) else { return [:] }
    var position = 7
    func number() -> Int {
      var bits = VorbisBits(packet, skipping: position)
      position += 4
      return bits.read(32)
    }
    let vendorLength = number()
    position += vendorLength
    var tags: [String: String] = [:]
    var left = number()
    while left > 0, position < packet.count {
      left -= 1
      let length = number()
      guard position + length <= packet.count else { break }
      let parts = String(decoding: packet[position..<position + length], as: UTF8.self)
        .split(separator: "=", maxSplits: 1)
      position += length
      if parts.count == 2, tags[parts[0].uppercased()] == nil {
        tags[parts[0].uppercased()] = String(parts[1])
      }
    }
    return tags
  }

  /// Returns a temporary WAV file that the caller owns.
  static func decode(_ url: URL) async throws -> URL {
    let task = Task.detached(priority: .userInitiated) { try writeWAV(from: url) }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private static func writeWAV(from url: URL) throws -> URL {
    var packets = OggPackets([UInt8](try Data(contentsOf: url, options: .mappedIfSafe)))
    guard let identification = packets.next(), packets.next() != nil, let setup = packets.next()
    else { throw VorbisError.damaged }
    var decoder = try VorbisDecoder(identification: identification, setup: setup)
    let target = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
    FileManager.default.createFile(atPath: target.path, contents: nil)
    do {
      let handle = try FileHandle(forWritingTo: target)
      defer { try? handle.close() }
      // The sizes in the header are filled in at the end.
      try handle.write(contentsOf: header(for: decoder, bytes: 0))
      let total = packets.sampleCount
      var written = 0
      var pending: [Int16] = []
      func flush() throws {
        try handle.write(contentsOf: pending.withUnsafeBytes { Data($0) })
        pending.removeAll(keepingCapacity: true)
      }
      while written < total, let packet = packets.next() {
        let output = decoder.decode(packet)
        // The last block usually runs past the end of the song.
        let count = min(output.first?.count ?? 0, total - written)
        for index in 0..<count {
          for channel in output {
            let sample = channel[index].isFinite ? channel[index] : 0
            pending.append(Int16(max(-1, min(1, sample)) * 32767))
          }
        }
        written += count
        if pending.count > 1 << 18 {
          try Task.checkCancellation()
          try flush()
        }
      }
      try flush()
      guard written > 0 else { throw VorbisError.damaged }
      try handle.seek(toOffset: 0)
      try handle.write(contentsOf: header(for: decoder, bytes: written * decoder.channels * 2))
    } catch {
      try? FileManager.default.removeItem(at: target)
      throw error
    }
    return target
  }

  private static func header(for decoder: VorbisDecoder, bytes: Int) -> Data {
    var data = Data()
    func add(_ value: Int, size: Int) {
      for index in 0..<size { data.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
    }
    let frame = decoder.channels * 2
    data.append(contentsOf: "RIFF".utf8)
    add(36 + bytes, size: 4)
    data.append(contentsOf: "WAVEfmt ".utf8)
    add(16, size: 4)
    add(1, size: 2)
    add(decoder.channels, size: 2)
    add(decoder.sampleRate, size: 4)
    add(decoder.sampleRate * frame, size: 4)
    add(frame, size: 2)
    add(16, size: 2)
    data.append(contentsOf: "data".utf8)
    add(bytes, size: 4)
    return data
  }
}

/// Reads the packets of the first Vorbis stream in an OGG file, starting with its header packet.
struct OggPackets {
  private let bytes: [UInt8]
  private var position = 0
  private var stream: Int?
  private var ready: [[UInt8]] = []
  private var partial: [UInt8] = []

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  private struct Page {
    let isContinued: Bool
    let isStart: Bool
    let samples: Int
    let stream: Int
    let lengths: ArraySlice<UInt8>
    let body: Int
    var end: Int { body + lengths.reduce(0) { $0 + Int($1) } }
  }

  /// How long the song is, from the last page that says so.
  var sampleCount: Int {
    var start = bytes.count - 27
    while start >= 0 {
      if let page = page(at: start), page.stream == stream, page.samples >= 0 {
        return page.samples
      }
      start -= 1
    }
    return 0
  }

  mutating func next() -> [UInt8]? {
    while ready.isEmpty {
      guard readPage() else { return nil }
    }
    return ready.removeFirst()
  }

  private func page(at start: Int) -> Page? {
    guard start + 27 <= bytes.count, bytes[start] == 0x4F, bytes[start + 1] == 0x67,
      bytes[start + 2] == 0x67, bytes[start + 3] == 0x53
    else { return nil }
    func number(_ offset: Int, _ size: Int) -> UInt64 {
      (0..<size).reduce(0) { $0 | UInt64(bytes[start + offset + $1]) << UInt64($1 * 8) }
    }
    let body = start + 27 + Int(bytes[start + 26])
    guard body <= bytes.count else { return nil }
    return Page(
      isContinued: bytes[start + 5] & 1 != 0, isStart: bytes[start + 5] & 2 != 0,
      samples: Int(Int64(bitPattern: number(6, 8))), stream: Int(number(14, 4)),
      lengths: bytes[(start + 27)..<body], body: body)
  }

  private mutating func readPage() -> Bool {
    // Skip any damage between pages.
    while position + 27 <= bytes.count {
      guard let page = page(at: position), page.end <= bytes.count else {
        position += 1
        continue
      }
      position = page.end
      if stream == nil, page.isStart,
        VorbisDecoder.isHeader(Array(bytes[page.body..<page.end]), kind: 1)
      {
        stream = page.stream
      }
      guard page.stream == stream else { continue }
      add(page)
      return true
    }
    return false
  }

  private mutating func add(_ page: Page) {
    var start = page.body
    var isOrphan = page.isContinued && partial.isEmpty
    if !page.isContinued { partial = [] }
    for length in page.lengths {
      let end = start + Int(length)
      partial += bytes[start..<end]
      start = end
      if length < 255 {
        if !isOrphan { ready.append(partial) }
        isOrphan = false
        partial = []
      }
    }
  }
}

/// Checks that a file holds sound that LoomPlay can play.
func isPlayableAudio(_ url: URL) async -> Bool {
  if OggVorbis.isVorbis(url) {
    return ((try? OggVorbis.details(of: url))?.duration ?? 0) > 0
  }
  let asset = AVURLAsset(url: url)
  guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else {
    return false
  }
  return (try? await asset.load(.isPlayable)) ?? false
}
