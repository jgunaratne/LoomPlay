import Foundation

struct PlayQueue {
  /// In playing order.
  private(set) var songs: [Song] = []
  private(set) var index = 0
  /// In the order of the album or list they came from.
  private var original: [Song] = []
  var current: Song? { songs.indices.contains(index) ? songs[index] : nil }
  var hasNext: Bool { index + 1 < songs.count }

  mutating func start(_ songs: [Song], at song: Song, shuffled: Bool = false) {
    guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return }
    original = songs
    self.songs = songs
    self.index = index
    if shuffled { setShuffled(true) }
  }

  /// Reorders what comes next. The current song stays where it is.
  mutating func setShuffled(_ shuffled: Bool) {
    guard let current, let place = original.firstIndex(where: { $0.id == current.id }) else {
      return
    }
    if shuffled {
      var others = original
      others.remove(at: place)
      songs = [current] + others.shuffled()
      index = 0
    } else {
      songs = original
      index = place
    }
  }

  mutating func move(by step: Int) {
    if songs.indices.contains(index + step) { index += step }
  }

  mutating func jump(to song: Song) {
    if let place = songs.firstIndex(where: { $0.id == song.id }) { index = place }
  }

  mutating func remove(_ song: Song) {
    original.removeAll { $0.id == song.id }
    guard let position = songs.firstIndex(where: { $0.id == song.id }) else { return }
    songs.remove(at: position)
    if position < index { index -= 1 }
    if index >= songs.count { index = max(0, songs.count - 1) }
  }
}
