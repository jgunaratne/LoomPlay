import Accelerate
import Foundation

enum VorbisError: Error { case damaged, unsupported }

/// Reads values packed from the lowest bit up. Reading past the end gives zeros.
struct VorbisBits {
  let bytes: [UInt8]
  private(set) var position = 0
  var isPastEnd: Bool { position > bytes.count * 8 }

  init(_ bytes: [UInt8], skipping count: Int = 0) {
    self.bytes = bytes
    position = count * 8
  }

  func peek(_ count: Int) -> UInt32 {
    var value: UInt64 = 0
    let first = position >> 3
    for index in 0..<5 where first + index < bytes.count {
      value |= UInt64(bytes[first + index]) << UInt64(index * 8)
    }
    return UInt32(truncatingIfNeeded: (value >> UInt64(position & 7)) & ((1 << UInt64(count)) - 1))
  }

  mutating func skip(_ count: Int) { position += count }

  mutating func read(_ count: Int) -> Int {
    let value = peek(count)
    position += count
    return Int(value)
  }

  mutating func flag() -> Bool { read(1) == 1 }
}

/// The number of bits needed to hold a value.
private func bitWidth(_ value: Int) -> Int {
  value <= 0 ? 0 : Int.bitWidth - value.leadingZeroBitCount
}

private struct Codebook {
  private static let shortBits = 10
  /// Huge books only appear in damaged files.
  private static let sizeLimit = 1 << 22

  let dimensions: Int
  /// One vector of `dimensions` values for each entry, or empty for a book of plain numbers.
  private(set) var vectors: [Float] = []
  private var lengths: [UInt8] = []
  /// Entry for each possible next 10 bits, or -1 when the code is longer.
  private var short = [Int32](repeating: -1, count: 1 << shortBits)
  /// Longer codes in order, aligned to the top bit.
  private var long: [(code: UInt32, entry: Int32)] = []
  private var onlyEntry: Int?

  init(from bits: inout VorbisBits) throws {
    guard bits.read(24) == 0x564342 else { throw VorbisError.damaged }
    dimensions = bits.read(16)
    let count = bits.read(24)
    guard dimensions > 0, count > 0, count * dimensions <= Self.sizeLimit else {
      throw VorbisError.damaged
    }
    lengths = [UInt8](repeating: 0, count: count)
    try readLengths(from: &bits)
    try assignCodes()
    try readVectors(from: &bits)
  }

  private mutating func readLengths(from bits: inout VorbisBits) throws {
    if bits.flag() {
      var length = bits.read(5) + 1
      var entry = 0
      while entry < lengths.count {
        let run = bits.read(bitWidth(lengths.count - entry))
        guard length <= 32, entry + run <= lengths.count else { throw VorbisError.damaged }
        for index in entry..<entry + run { lengths[index] = UInt8(length) }
        entry += run
        length += 1
      }
    } else {
      let isSparse = bits.flag()
      for index in lengths.indices where !isSparse || bits.flag() {
        lengths[index] = UInt8(bits.read(5) + 1)
      }
    }
    guard !bits.isPastEnd else { throw VorbisError.damaged }
  }

  /// Each entry takes the lowest free code of its length.
  private mutating func assignCodes() throws {
    let used = lengths.indices.filter { lengths[$0] > 0 }
    if used.count == 1 { onlyEntry = used[0] }
    var free = [UInt32](repeating: 0, count: 33)
    for (order, entry) in used.enumerated() {
      let length = Int(lengths[entry])
      var code: UInt32 = 0
      if order == 0 {
        for depth in 1...length { free[depth] = 1 << UInt32(32 - depth) }
      } else {
        guard let depth = (1...length).last(where: { free[$0] != 0 }) else {
          throw VorbisError.damaged
        }
        code = free[depth]
        free[depth] = 0
        for deeper in (depth + 1)..<(length + 1) {
          free[deeper] = code | 1 << UInt32(32 - deeper)
        }
      }
      if length <= Self.shortBits {
        var index = Int(code.bitReversed)
        while index < short.count {
          short[index] = Int32(entry)
          index += 1 << length
        }
      } else {
        long.append((code, Int32(entry)))
      }
    }
    long.sort { $0.code < $1.code }
  }

  private mutating func readVectors(from bits: inout VorbisBits) throws {
    let kind = bits.read(4)
    guard kind > 0 else { return }
    guard kind <= 2 else { throw VorbisError.damaged }
    let minimum = Self.float(UInt32(bits.read(32)))
    let step = Self.float(UInt32(bits.read(32)))
    let width = bits.read(4) + 1
    let isRunning = bits.flag()
    let count = kind == 1 ? gridSize() : lengths.count * dimensions
    var grid: [Float] = []
    grid.reserveCapacity(count)
    for _ in 0..<count { grid.append(Float(bits.read(width)) * step + minimum) }
    guard !bits.isPastEnd else { throw VorbisError.damaged }
    vectors.reserveCapacity(lengths.count * dimensions)
    for entry in lengths.indices {
      var last: Float = 0
      var rest = entry
      for dimension in 0..<dimensions {
        let index = kind == 1 ? rest % count : entry * dimensions + dimension
        rest /= count
        let value = grid[index] + last
        if isRunning { last = value }
        vectors.append(value)
      }
    }
  }

  /// The largest number whose power of `dimensions` doesn't exceed the number of entries.
  private func gridSize() -> Int {
    func fits(_ size: Int) -> Bool {
      var total = 1
      for _ in 0..<dimensions {
        total *= size
        if total > lengths.count { return false }
        if size == 1 { return true }
      }
      return true
    }
    var size = 1
    while fits(size + 1) { size += 1 }
    return size
  }

  private static func float(_ packed: UInt32) -> Float {
    let value = scalbn(Double(packed & 0x1F_FFFF), Int((packed & 0x7FE0_0000) >> 21) - 788)
    return Float(packed >> 31 == 1 ? -value : value)
  }

  /// Returns nil at the end of the packet.
  func entry(from bits: inout VorbisBits) -> Int? {
    var found = Int(short[Int(bits.peek(Self.shortBits))])
    if let onlyEntry {
      found = onlyEntry
    } else if found < 0 {
      let next = bits.peek(32).bitReversed
      var low = 0
      var high = long.count
      while low < high {
        let middle = (low + high) / 2
        if long[middle].code <= next { low = middle + 1 } else { high = middle }
      }
      guard low > 0 else { return nil }
      found = Int(long[low - 1].entry)
    }
    bits.skip(Int(lengths[found]))
    return bits.isPastEnd ? nil : found
  }
}

extension UInt32 {
  fileprivate var bitReversed: UInt32 {
    var value = byteSwapped
    value = (value >> 4) & 0x0F0F_0F0F | (value & 0x0F0F_0F0F) << 4
    value = (value >> 2) & 0x3333_3333 | (value & 0x3333_3333) << 2
    return (value >> 1) & 0x5555_5555 | (value & 0x5555_5555) << 1
  }
}

/// The rough shape of the spectrum: straight lines between points, on a decibel scale.
private struct Floor {
  struct Group {
    var dimensions = 0
    var choiceBits = 0
    var choiceBook = 0
    var books: [Int] = []
  }

  private static let ranges = [256, 128, 86, 64]
  private static let levels: [Float] = (0..<256).map {
    Float(pow(10, 7 * Double($0 + 1) / 256 - 7))
  }

  private var partitions: [Int] = []
  private var groups: [Group] = []
  private let multiplier: Int
  private var positions: [Int] = [0]
  private var order: [Int] = []
  /// For each point, the nearest earlier points on either side.
  private var neighbors: [(low: Int, high: Int)] = []

  init(from bits: inout VorbisBits, books: Int) throws {
    let kind = bits.read(16)
    // Type 0 disappeared from encoders before Vorbis 1.0.
    guard kind == 1 else { throw VorbisError.unsupported }
    let count = bits.read(5)
    for _ in 0..<count { partitions.append(bits.read(4)) }
    for _ in 0..<(partitions.max() ?? -1) + 1 {
      var group = Group()
      group.dimensions = bits.read(3) + 1
      group.choiceBits = bits.read(2)
      if group.choiceBits > 0 { group.choiceBook = bits.read(8) }
      for _ in 0..<(1 << group.choiceBits) { group.books.append(bits.read(8) - 1) }
      guard group.choiceBook < books, group.books.allSatisfy({ $0 < books }) else {
        throw VorbisError.damaged
      }
      groups.append(group)
    }
    multiplier = bits.read(2) + 1
    let width = bits.read(4)
    positions.append(1 << width)
    for partition in partitions {
      for _ in 0..<groups[partition].dimensions { positions.append(bits.read(width)) }
    }
    guard Set(positions).count == positions.count, !bits.isPastEnd else {
      throw VorbisError.damaged
    }
    order = positions.indices.sorted { [positions] in positions[$0] < positions[$1] }
    for index in positions.indices {
      let earlier = 0..<index
      let low = earlier.filter { positions[$0] < positions[index] }
      let high = earlier.filter { positions[$0] > positions[index] }
      neighbors.append(
        (
          low.max { positions[$0] < positions[$1] } ?? 0,
          high.min { positions[$0] < positions[$1] } ?? min(1, index)
        ))
    }
  }

  /// Returns nil when this channel is silent.
  func points(from bits: inout VorbisBits, books: [Codebook]) -> [Int]? {
    guard bits.flag() else { return nil }
    let width = bitWidth(Self.ranges[multiplier - 1] - 1)
    var values = [bits.read(width), bits.read(width)]
    for partition in partitions {
      let group = groups[partition]
      var choice = 0
      if group.choiceBits > 0 {
        guard let entry = books[group.choiceBook].entry(from: &bits) else { return nil }
        choice = entry
      }
      for _ in 0..<group.dimensions {
        let book = group.books[choice & (1 << group.choiceBits - 1)]
        choice >>= group.choiceBits
        if book < 0 {
          values.append(0)
        } else {
          guard let entry = books[book].entry(from: &bits) else { return nil }
          values.append(entry)
        }
      }
    }
    return bits.isPastEnd ? nil : values
  }

  func curve(_ points: [Int], count: Int) -> [Float] {
    let range = Self.ranges[multiplier - 1]
    var heights = points
    var isUsed = [Bool](repeating: false, count: points.count)
    isUsed[0] = true
    isUsed[1] = true
    for index in points.indices.dropFirst(2) {
      let (low, high) = neighbors[index]
      let rise = heights[high] - heights[low]
      let offset =
        abs(rise) * (positions[index] - positions[low]) / (positions[high] - positions[low])
      let guess = heights[low] + (rise < 0 ? -offset : offset)
      let value = points[index]
      guard value != 0 else {
        heights[index] = guess
        continue
      }
      isUsed[low] = true
      isUsed[high] = true
      isUsed[index] = true
      let above = range - guess
      let height: Int
      if value >= 2 * min(above, guess) {
        height = above > guess ? value : guess - value + above - 1
      } else {
        height = value % 2 == 1 ? guess - (value + 1) / 2 : guess + value / 2
      }
      heights[index] = min(max(height, 0), range - 1)
    }
    var curve = [Float](repeating: 0, count: count)
    var x = 0
    var y = heights[0] * multiplier
    for index in order.dropFirst() where isUsed[index] {
      let nextX = positions[index]
      let nextY = heights[index] * multiplier
      Self.draw(from: (x, y), to: (nextX, nextY), on: &curve)
      x = nextX
      y = nextY
    }
    if x < count { for index in x..<count { curve[index] = Self.level(y) } }
    return curve
  }

  private static func level(_ index: Int) -> Float { levels[min(max(index, 0), 255)] }

  private static func draw(from start: (Int, Int), to end: (Int, Int), on curve: inout [Float]) {
    guard start.0 < curve.count else { return }
    let width = end.0 - start.0
    let rise = end.1 - start.1
    let base = rise / width
    let step = rise < 0 ? base - 1 : base + 1
    let extra = abs(rise) - abs(base) * width
    var y = start.1
    var error = 0
    for x in start.0..<min(end.0, curve.count) {
      curve[x] = level(y)
      error += extra
      if error >= width {
        error -= width
        y += step
      } else {
        y += base
      }
    }
  }
}

/// The fine detail of the spectrum, coded in up to eight passes.
private struct Residue {
  let kind: Int
  private let begin: Int
  private let end: Int
  private let partSize: Int
  private let classBook: Int
  private var books: [[Int]] = []

  init(from bits: inout VorbisBits, books codebooks: [Codebook]) throws {
    kind = bits.read(16)
    begin = bits.read(24)
    end = bits.read(24)
    partSize = bits.read(24) + 1
    let classes = bits.read(6) + 1
    classBook = bits.read(8)
    guard kind <= 2, begin <= end, classBook < codebooks.count else { throw VorbisError.damaged }
    var passes: [Int] = []
    for _ in 0..<classes {
      let low = bits.read(3)
      passes.append(bits.flag() ? bits.read(5) << 3 | low : low)
    }
    for used in passes {
      books.append((0..<8).map { used >> $0 & 1 == 1 ? bits.read(8) : -1 })
    }
    let isValid = books.joined().allSatisfy {
      $0 < 0 || ($0 < codebooks.count && !codebooks[$0].vectors.isEmpty)
    }
    guard isValid, !bits.isPastEnd else { throw VorbisError.damaged }
  }

  /// A packet may end early. Whatever was read until then counts.
  func decode(
    from bits: inout VorbisBits, books codebooks: [Codebook], channels: [Bool], count: Int
  ) -> [[Float]] {
    guard kind == 2 else {
      return decodeParts(from: &bits, books: codebooks, isActive: channels, count: count)
    }
    guard channels.contains(true) else {
      return channels.map { _ in [Float](repeating: 0, count: count) }
    }
    let mixed = decodeParts(
      from: &bits, books: codebooks, isActive: [true], count: count * channels.count)[0]
    return channels.indices.map { channel in
      (0..<count).map { mixed[$0 * channels.count + channel] }
    }
  }

  private func decodeParts(
    from bits: inout VorbisBits, books codebooks: [Codebook], isActive: [Bool], count: Int
  ) -> [[Float]] {
    var output = isActive.map { _ in [Float](repeating: 0, count: count) }
    let parts = (min(end, count) - min(begin, count)) / partSize
    guard parts > 0 else { return output }
    let perWord = codebooks[classBook].dimensions
    var classes = isActive.map { _ in [Int](repeating: 0, count: parts + perWord) }
    for pass in 0..<8 {
      for part in 0..<parts {
        if pass == 0 && part % perWord == 0 {
          for channel in isActive.indices where isActive[channel] {
            guard var word = codebooks[classBook].entry(from: &bits) else { return output }
            for index in (0..<perWord).reversed() {
              classes[channel][part + index] = word % books.count
              word /= books.count
            }
          }
        }
        for channel in isActive.indices where isActive[channel] {
          let book = books[classes[channel][part]][pass]
          guard book >= 0 else { continue }
          let start = begin + part * partSize
          guard add(codebooks[book], at: start, to: &output[channel], from: &bits) else {
            return output
          }
        }
      }
    }
    return output
  }

  private func add(
    _ book: Codebook, at start: Int, to output: inout [Float], from bits: inout VorbisBits
  ) -> Bool {
    let size = book.dimensions
    let steps = kind == 0 ? partSize / size : (partSize + size - 1) / size
    for step in 0..<steps {
      guard let entry = book.entry(from: &bits) else { return false }
      for index in 0..<size {
        let offset = kind == 0 ? step + index * steps : step * size + index
        if offset < partSize { output[start + offset] += book.vectors[entry * size + index] }
      }
    }
    return true
  }
}

/// Turns a spectrum back into sound. `size` is the block length, twice the spectrum's length.
private struct InverseTransform {
  private let half: Int
  private let cosines: [Float]
  private let sines: [Float]
  private let fourier: vDSP.DiscreteFourierTransform<Float>
  /// The rising edge of the overlap with a neighboring block of this size.
  let slope: [Float]

  init(size: Int) throws {
    half = size / 2
    let half = half
    let angles = (0..<half / 2).map { Double.pi * Double(8 * $0 + 1) / Double(8 * half) }
    cosines = angles.map { Float(cos($0)) }
    sines = angles.map { Float(sin($0)) }
    slope = (0..<half).map {
      let edge = sin((Double($0) + 0.5) / Double(half) * .pi / 2)
      return Float(sin(.pi / 2 * edge * edge))
    }
    fourier = try vDSP.DiscreteFourierTransform(
      count: half / 2, direction: .forward, transformType: .complexComplex, ofType: Float.self)
  }

  func callAsFunction(_ spectrum: [Float]) -> [Float] {
    // A cosine transform of `half` points, done as a complex transform of half that size.
    let count = half / 2
    var real = [Float](repeating: 0, count: count)
    var imaginary = real
    for index in 0..<count {
      let a = spectrum[2 * index]
      let b = spectrum[half - 1 - 2 * index]
      real[index] = a * cosines[index] + b * sines[index]
      imaginary[index] = b * cosines[index] - a * sines[index]
    }
    let turned = fourier.transform(real: real, imaginary: imaginary)
    var wave = [Float](repeating: 0, count: half)
    for index in 0..<count {
      let a = turned.real[index]
      let b = turned.imaginary[index]
      wave[2 * index] = a * cosines[index] + b * sines[index]
      wave[half - 1 - 2 * index] = a * sines[index] - b * cosines[index]
    }
    // The block mirrors those points around its quarters.
    var block = [Float](repeating: 0, count: 2 * half)
    for index in 0..<count {
      block[index] = wave[index + count]
      block[count + index] = -wave[half - 1 - index]
      block[half + index] = -wave[count - 1 - index]
      block[half + count + index] = -wave[index]
    }
    return block
  }
}

/// Decodes Vorbis, the usual contents of an OGG file. iOS plays Opus in OGG but not Vorbis. Follows
/// the Vorbis I specification: https://xiph.org/vorbis/doc/Vorbis_I_spec.html
struct VorbisDecoder {
  private struct Mapping {
    var couplings: [(magnitude: Int, angle: Int)] = []
    var submapOfChannel: [Int] = []
    var submaps: [(floor: Int, residue: Int)] = []
  }

  let channels: Int
  let sampleRate: Int
  private var transforms: [InverseTransform] = []
  private let sizes: [Int]
  private var books: [Codebook] = []
  private var floors: [Floor] = []
  private var residues: [Residue] = []
  private var mappings: [Mapping] = []
  private var modes: [(isLong: Bool, mapping: Int)] = []
  /// The second half of the last block, for each channel.
  private var tails: [[Float]] = []

  static func isHeader(_ packet: [UInt8], kind: UInt8) -> Bool {
    packet.starts(with: [kind] + Array("vorbis".utf8))
  }

  /// `identification` and `setup` are the first and third packets of the stream.
  init(identification: [UInt8], setup: [UInt8]) throws {
    guard Self.isHeader(identification, kind: 1), Self.isHeader(setup, kind: 5) else {
      throw VorbisError.damaged
    }
    var bits = VorbisBits(identification, skipping: 7)
    let version = bits.read(32)
    channels = bits.read(8)
    sampleRate = bits.read(32)
    bits.skip(96)
    sizes = [1 << bits.read(4), 1 << bits.read(4)]
    guard version == 0, sampleRate > 0, !bits.isPastEnd, sizes[0] <= sizes[1],
      sizes.allSatisfy((64...8192).contains)
    else { throw VorbisError.damaged }
    guard (1...2).contains(channels) else { throw VorbisError.unsupported }
    transforms = try sizes.map { try InverseTransform(size: $0) }
    var setup = VorbisBits(setup, skipping: 7)
    try readSetup(from: &setup)
  }

  private mutating func readSetup(from bits: inout VorbisBits) throws {
    for _ in 0..<bits.read(8) + 1 { books.append(try Codebook(from: &bits)) }
    for _ in 0..<bits.read(6) + 1 { bits.skip(16) }
    for _ in 0..<bits.read(6) + 1 { floors.append(try Floor(from: &bits, books: books.count)) }
    for _ in 0..<bits.read(6) + 1 { residues.append(try Residue(from: &bits, books: books)) }
    for _ in 0..<bits.read(6) + 1 { mappings.append(try readMapping(from: &bits)) }
    for _ in 0..<bits.read(6) + 1 {
      let isLong = bits.flag()
      bits.skip(32)
      modes.append((isLong, bits.read(8)))
    }
    guard bits.flag(), !bits.isPastEnd, modes.allSatisfy({ $0.mapping < mappings.count }) else {
      throw VorbisError.damaged
    }
  }

  private func readMapping(from bits: inout VorbisBits) throws -> Mapping {
    guard bits.read(16) == 0 else { throw VorbisError.damaged }
    var mapping = Mapping()
    let submaps = bits.flag() ? bits.read(4) + 1 : 1
    if bits.flag() {
      let width = bitWidth(channels - 1)
      for _ in 0..<bits.read(8) + 1 {
        let pair = (magnitude: bits.read(width), angle: bits.read(width))
        guard pair.magnitude != pair.angle, max(pair.magnitude, pair.angle) < channels else {
          throw VorbisError.damaged
        }
        mapping.couplings.append(pair)
      }
    }
    bits.skip(2)
    mapping.submapOfChannel = (0..<channels).map { _ in submaps > 1 ? bits.read(4) : 0 }
    for _ in 0..<submaps {
      bits.skip(8)
      mapping.submaps.append((bits.read(8), bits.read(8)))
    }
    guard mapping.submapOfChannel.allSatisfy({ $0 < submaps }),
      mapping.submaps.allSatisfy({ $0.floor < floors.count && $0.residue < residues.count })
    else { throw VorbisError.damaged }
    return mapping
  }

  /// Returns the next samples of each channel. The first packet only primes the overlap, and
  /// damaged packets give nothing.
  mutating func decode(_ packet: [UInt8]) -> [[Float]] {
    var bits = VorbisBits(packet)
    guard !packet.isEmpty, !bits.flag() else { return [] }
    let number = bits.read(bitWidth(modes.count - 1))
    guard modes.indices.contains(number) else { return [] }
    let mode = modes[number]
    let size = sizes[mode.isLong ? 1 : 0]
    let isLeftLong = mode.isLong && bits.flag()
    let isRightLong = mode.isLong && bits.flag()
    guard !bits.isPastEnd else { return [] }

    let spectra = spectra(from: &bits, mapping: mappings[mode.mapping], count: size / 2)
    var output: [[Float]] = []
    var newTails: [[Float]] = []
    for (channel, spectrum) in spectra.enumerated() {
      var block = transforms[mode.isLong ? 1 : 0](spectrum)
      shape(&block, isLeftLong: isLeftLong, isRightLong: isRightLong)
      if tails.indices.contains(channel) {
        let tail = tails[channel]
        // Blocks overlap so that their quarter points meet.
        let shift = size / 4 - tail.count / 2
        output.append(
          (0..<tail.count / 2 + size / 4).map { index in
            (index < tail.count ? tail[index] : 0)
              + (index + shift >= 0 ? block[index + shift] : 0)
          })
      }
      newTails.append(Array(block[(size / 2)...]))
    }
    tails = newTails
    return output
  }

  private func spectra(
    from bits: inout VorbisBits, mapping: Mapping, count: Int
  ) -> [[Float]] {
    let curves = mapping.submapOfChannel.map { submap -> [Float]? in
      let floor = floors[mapping.submaps[submap].floor]
      return floor.points(from: &bits, books: books).map { floor.curve($0, count: count) }
    }
    var isActive = curves.map { $0 != nil }
    for pair in mapping.couplings where isActive[pair.magnitude] || isActive[pair.angle] {
      isActive[pair.magnitude] = true
      isActive[pair.angle] = true
    }
    var spectra = curves.map { _ in [Float](repeating: 0, count: count) }
    for (index, submap) in mapping.submaps.enumerated() {
      let members = mapping.submapOfChannel.indices.filter { mapping.submapOfChannel[$0] == index }
      let decoded = residues[submap.residue].decode(
        from: &bits, books: books, channels: members.map { isActive[$0] }, count: count)
      for (channel, values) in zip(members, decoded) { spectra[channel] = values }
    }
    for pair in mapping.couplings.reversed() {
      for index in 0..<count {
        let magnitude = spectra[pair.magnitude][index]
        let angle = spectra[pair.angle][index]
        let other = (magnitude > 0) == (angle > 0) ? magnitude - angle : magnitude + angle
        spectra[pair.magnitude][index] = angle > 0 ? magnitude : other
        spectra[pair.angle][index] = angle > 0 ? other : magnitude
      }
    }
    for (channel, curve) in curves.enumerated() {
      if let curve {
        spectra[channel] = vDSP.multiply(spectra[channel], curve)
      } else {
        spectra[channel] = [Float](repeating: 0, count: count)
      }
    }
    return spectra
  }

  /// Fades both ends of a block. A long block next to a short one uses the short one's fade.
  private func shape(_ block: inout [Float], isLeftLong: Bool, isRightLong: Bool) {
    let size = block.count
    let left = transforms[isLeftLong ? 1 : 0].slope
    let right = transforms[isRightLong ? 1 : 0].slope
    let leftStart = size / 4 - left.count / 2
    let rightStart = size * 3 / 4 - right.count / 2
    for index in 0..<leftStart { block[index] = 0 }
    for index in left.indices { block[leftStart + index] *= left[index] }
    for index in right.indices { block[rightStart + index] *= right[right.count - 1 - index] }
    for index in (rightStart + right.count)..<size { block[index] = 0 }
  }
}
