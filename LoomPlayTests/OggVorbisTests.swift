import AVFoundation
import XCTest

@testable import LoomPlay

final class OggVorbisTests: XCTestCase {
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
}
