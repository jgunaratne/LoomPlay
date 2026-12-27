import AVFoundation
import MediaPlayer
import Observation
import UIKit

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

@MainActor @Observable
final class Player {
  private(set) var queue = PlayQueue()
  private(set) var artwork: UIImage?
  private(set) var position: TimeInterval = 0
  private(set) var duration: TimeInterval = 0
  private(set) var isPlaying = false
  private(set) var isShuffled = UserDefaults.standard.bool(forKey: "isShuffled")
  /// True once the last song has played to its end.
  private(set) var hasFinished = false
  private(set) var isWaiting = false
  private(set) var canSeek = false
  private(set) var failure: String?
  var current: Song? { queue.current }

  /// Finds a downloaded copy, which always plays in preference to a stream.
  @ObservationIgnored var localFile: (Song) -> URL? = { _ in nil }
  @ObservationIgnored var isOffline: () -> Bool = { false }
  @ObservationIgnored var streamFailed: () -> Void = {}
  @ObservationIgnored var shouldSaveStreams: () -> Bool = { false }
  /// Receives a complete copy of a streamed song and takes ownership of the file.
  @ObservationIgnored var streamSaved: (Song, URL) -> Void = { _, _ in }

  private let engine = AVPlayer()
  private var client: PlexClient?
  private var stream: PlexStream?
  private var temporaryFile: URL?
  private var fallback: Task<Void, Never>?
  private var coverTask: Task<Void, Never>?
  private var status: NSKeyValueObservation?
  private var timeControl: NSKeyValueObservation?
  @ObservationIgnored private nonisolated(unsafe) var timeObserver: Any?
  @ObservationIgnored private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
  @ObservationIgnored private nonisolated(unsafe) var remoteTargets: [(MPRemoteCommand, Any)] = []
  private var resumeAfterInterruption = false
  private var isMoving = false
  private var lastMove = 0

  init() {
    timeObserver = engine.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.updateClock() }
    }
    timeControl = Self.observeTimeControl(of: engine) { [weak self] in
      Task { @MainActor in
        guard let self, self.engine.currentItem != nil, self.failure == nil else { return }
        self.isWaiting = self.engine.timeControlStatus == .waitingToPlayAtSpecifiedRate
        self.updateNowPlaying()
      }
    }
    installControls()
  }

  /// Starts with `song`, or with whatever comes first in the current mode.
  func play(_ songs: [Song], startingAt song: Song? = nil, client: PlexClient?) {
    guard let song = song ?? firstChoice(from: songs) else { return }
    self.client = songs.contains(where: \.isRemote) ? client : nil
    queue.start(songs, at: song, shuffled: isShuffled)
    begin()
  }

  func firstChoice(from songs: [Song]) -> Song? {
    isShuffled ? songs.randomElement() : songs.first
  }

  /// Plays these songs after the current one, which must be among them.
  func replaceQueue(_ songs: [Song], client: PlexClient?) {
    guard let current else { return }
    self.client = songs.contains(where: \.isRemote) ? client : nil
    queue.start(songs, at: current, shuffled: isShuffled)
    updateNowPlaying()
  }

  func jump(to song: Song) {
    queue.jump(to: song)
    begin()
  }

  func setShuffled(_ shuffled: Bool) {
    guard shuffled != isShuffled else { return }
    isShuffled = shuffled
    UserDefaults.standard.set(shuffled, forKey: "isShuffled")
    queue.setShuffled(shuffled)
    updateNowPlaying()
  }

  func toggle() { isPlaying ? pause() : resume() }

  func next() {
    guard queue.hasNext else { return }
    if !(isOffline() && skipToPlayable()) {
      queue.move(by: 1)
      begin()
    }
  }

  /// Moves on when a stream has stalled and the network is gone.
  func networkLost() {
    guard let song = current, isPlaying, isWaiting, !canPlayOffline(song) else { return }
    skipToPlayable()
  }

  private func canPlayOffline(_ song: Song) -> Bool { !song.isRemote || localFile(song) != nil }

  @discardableResult private func skipToPlayable() -> Bool {
    guard
      let target = queue.songs.indices.first(where: {
        $0 > queue.index && canPlayOffline(queue.songs[$0])
      })
    else { return false }
    queue.move(by: target - queue.index)
    begin()
    return true
  }

  func previous() {
    if (position > 3 || queue.index == 0) && failure == nil {
      seek(to: 0)
    } else {
      queue.move(by: -1)
      begin()
    }
  }

  func seek(to seconds: TimeInterval) {
    guard seconds.isFinite, canSeek else { return }
    hasFinished = false
    position = min(max(seconds, 0), duration)
    move(to: position)
    updateNowPlaying()
  }

  /// Without a limit, iOS may settle for any place it finds convenient.
  private func move(to seconds: TimeInterval) {
    let leeway = CMTime(seconds: 0.5, preferredTimescale: 600)
    lastMove += 1
    isMoving = true
    let number = lastMove
    Self.seek(
      engine, to: CMTime(seconds: seconds, preferredTimescale: 600), leeway: leeway
    ) { [weak self] in
      Task { @MainActor in if self?.lastMove == number { self?.isMoving = false } }
    }
  }

  func remove(_ song: Song) {
    if current?.id == song.id { stop() } else { queue.remove(song) }
    updateNowPlaying()
  }

  func stop() {
    resetItem()
    queue = PlayQueue()
    client = nil
    isPlaying = false
    updateNowPlaying()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func resetItem() {
    resumeAfterInterruption = false
    coverTask?.cancel()
    fallback?.cancel()
    fallback = nil
    stream?.cancel()
    stream = nil
    status = nil
    engine.pause()
    engine.replaceCurrentItem(with: nil)
    if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
    temporaryFile = nil
    artwork = nil
    failure = nil
    position = 0
    isMoving = false
    duration = 0
    canSeek = false
    isWaiting = false
  }

  private func begin() {
    guard let song = current else { return }
    resetItem()
    hasFinished = false
    duration = song.duration
    isPlaying = true
    isWaiting = true
    do {
      try activate()
      switch song.source {
      case .file(let url):
        attachFile(url)
      case .plex(let part, _):
        if let url = localFile(song) {
          attachFile(url)
          break
        }
        guard let client else { throw PlexError.connection }
        let loader = try PlexStream(client: client, part: part, format: song.format)
        if shouldSaveStreams() {
          loader.recorder = StreamRecorder(format: song.format)
          loader.onSaved = { [weak self] file in self?.streamSaved(song, file) }
        }
        stream = loader
        attach(AVPlayerItem(asset: try loader.asset()))
      }
    } catch {
      fail()
      return
    }
    updateNowPlaying()
    coverTask = Task { [weak self, client] in
      let image = await Artwork.shared.image(for: song, client: client, large: true)
      guard let self, !Task.isCancelled else { return }
      self.artwork = image
      self.updateNowPlaying()
    }
  }

  private func activate() throws {
    let audio = AVAudioSession.sharedInstance()
    try audio.setCategory(.playback, mode: .default)
    try audio.setActive(true)
  }

  private func attach(_ item: AVPlayerItem, from start: TimeInterval = 0) {
    isWaiting = isPlaying
    engine.replaceCurrentItem(with: item)
    if start > 0 { move(to: start) }
    status = Self.observeStatus(of: item) { [weak self, weak item] newStatus in
      Task { @MainActor in
        guard let self, let item, self.engine.currentItem === item else { return }
        if newStatus == .failed { self.recover() }
        if newStatus == .readyToPlay {
          self.updateClock()
          self.updateNowPlaying()
        }
      }
    }
    if isPlaying { engine.play() }
  }

  /// Plays a file, converting it first if iOS can't read it.
  private func attachFile(_ url: URL, from start: TimeInterval = 0) {
    guard OggVorbis.isVorbis(url) else {
      attach(AVPlayerItem(url: url), from: start)
      return
    }
    isWaiting = isPlaying
    fallback = Task { [weak self] in
      do {
        let converted = try await OggVorbis.decode(url)
        guard let self, !Task.isCancelled else {
          try? FileManager.default.removeItem(at: converted)
          return
        }
        if let old = self.temporaryFile { try? FileManager.default.removeItem(at: old) }
        self.temporaryFile = converted
        self.attach(AVPlayerItem(url: converted), from: start)
      } catch {
        if !Task.isCancelled { self?.fail() }
      }
    }
  }

  private func recover() {
    guard let stream else {
      fail()
      return
    }
    stream.cancel()
    self.stream = nil
    status = nil
    engine.replaceCurrentItem(with: nil)
    canSeek = false
    isWaiting = isPlaying
    let start = position
    // The song may have been saved while it was playing.
    if let song = current, let url = localFile(song) {
      attachFile(url, from: start)
      return
    }
    fallback = Task { [weak self] in
      do {
        let url = try await stream.temporaryCopy()
        guard let self, !Task.isCancelled else {
          try? FileManager.default.removeItem(at: url)
          return
        }
        self.temporaryFile = url
        if self.shouldSaveStreams(), let song = self.current {
          let copy = url.deletingLastPathComponent().appending(
            path: "\(UUID()).\(song.format.rawValue)")
          if (try? FileManager.default.copyItem(at: url, to: copy)) != nil {
            self.streamSaved(song, copy)
          }
        }
        self.attachFile(url, from: start)
      } catch {
        if !Task.isCancelled { self?.fail() }
      }
    }
  }

  private func fail() {
    let wasPlaying = isPlaying
    pause()
    if wasPlaying, let song = current, !canPlayOffline(song) {
      streamFailed()
      if skipToPlayable() { return }
    }
    canSeek = false
    failure =
      current?.isRemote == true
      ? String(localized: "Can’t play this song. Check your Plex connection, then tap Retry.")
      : String(localized: "Can’t play this file. Try importing it again.")
    UIAccessibility.post(notification: .announcement, argument: failure)
  }

  private func resume() {
    guard current != nil else { return }
    if failure != nil {
      begin()
      return
    }
    do { try activate() } catch {
      fail()
      return
    }
    hasFinished = false
    isPlaying = true
    if engine.currentItem != nil { engine.play() } else { isWaiting = true }
    updateNowPlaying()
  }

  private func pause() {
    resumeAfterInterruption = false
    engine.pause()
    isPlaying = false
    isWaiting = false
    updateNowPlaying()
  }

  private func updateClock() {
    // Until a jump lands, the item still reports the old place.
    guard !isMoving, let item = engine.currentItem, item.status == .readyToPlay else { return }
    let seconds = item.currentTime().seconds
    if seconds.isFinite { position = max(0, seconds) }
    let length = item.duration.seconds
    // Some files state the wrong length. Plex has measured its own.
    let isMeasured = current?.isRemote == true && (current?.duration ?? 0) > 0
    if !isMeasured && length.isFinite && length > 0 && length != duration { duration = length }
    canSeek = duration > 0 && failure == nil
  }

  private func updateNowPlaying() {
    let center = MPNowPlayingInfoCenter.default()
    let remote = MPRemoteCommandCenter.shared()
    remote.nextTrackCommand.isEnabled = queue.hasNext
    remote.previousTrackCommand.isEnabled = current != nil
    // CarPlay's shuffle button shows this.
    remote.changeShuffleModeCommand.currentShuffleType = isShuffled ? .items : .off
    guard let song = current else {
      center.nowPlayingInfo = nil
      return
    }
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: song.title, MPMediaItemPropertyArtist: song.artist,
      MPMediaItemPropertyAlbumTitle: song.album, MPMediaItemPropertyPlaybackDuration: duration,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
      MPNowPlayingInfoPropertyPlaybackRate: engine.timeControlStatus == .playing ? 1.0 : 0.0,
    ]
    if let artwork {
      info[MPMediaItemPropertyArtwork] = Self.makeArtwork(artwork)
    }
    center.nowPlayingInfo = info
  }

  private func bind(_ command: MPRemoteCommand, action: @escaping @MainActor (Player) -> Void) {
    let token = Self.addRemoteTarget(to: command) { [weak self] in
      Task { @MainActor in if let self { action(self) } }
    }
    remoteTargets.append((command, token))
  }

  private func installControls() {
    let remote = MPRemoteCommandCenter.shared()
    bind(remote.playCommand) { $0.resume() }
    bind(remote.pauseCommand) { $0.pause() }
    bind(remote.togglePlayPauseCommand) { $0.toggle() }
    bind(remote.previousTrackCommand) { $0.previous() }
    bind(remote.nextTrackCommand) { $0.next() }
    let seek = remote.changePlaybackPositionCommand
    let token = Self.addSeekTarget(to: seek) { [weak self] seconds in
      Task { @MainActor in self?.seek(to: seconds) }
    }
    remoteTargets.append((seek, token))
    let shuffle = remote.changeShuffleModeCommand
    let shuffleToken = Self.addShuffleTarget(to: shuffle) { [weak self] shuffled in
      Task { @MainActor in self?.setShuffled(shuffled) }
    }
    remoteTargets.append((shuffle, shuffleToken))
    let center = NotificationCenter.default
    for name in [
      Notification.Name.AVPlayerItemDidPlayToEndTime, .AVPlayerItemFailedToPlayToEndTime,
    ] {
      observers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          guard let item = note.object as? AVPlayerItem else { return }
          Task { @MainActor in
            guard let self, self.engine.currentItem === item else { return }
            if name == .AVPlayerItemFailedToPlayToEndTime {
              self.recover()
              return
            }
            self.stream?.finishSaving()
            if self.queue.hasNext {
              self.next()
            } else {
              self.pause()
              self.seek(to: 0)
              self.hasFinished = true
            }
          }
        })
    }
    observers.append(
      center.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: nil, queue: .main
      ) { [weak self] note in
        let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        Task { @MainActor in
          guard let self else { return }
          if type == AVAudioSession.InterruptionType.began.rawValue {
            let wasPlaying = self.isPlaying
            self.pause()
            self.resumeAfterInterruption = wasPlaying
          } else if self.resumeAfterInterruption {
            self.resumeAfterInterruption = false
            if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
              self.resume()
            }
          }
        }
      })
    observers.append(
      center.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: nil, queue: .main
      ) { [weak self] note in
        let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
          Task { @MainActor in self?.pause() }
        }
      })
  }

  private nonisolated static func observeTimeControl(
    of engine: AVPlayer, onChange: @escaping @Sendable () -> Void
  ) -> NSKeyValueObservation {
    engine.observe(\.timeControlStatus, options: [.new]) { _, _ in
      onChange()
    }
  }

  private nonisolated static func seek(
    _ engine: AVPlayer, to time: CMTime, leeway: CMTime, onLanding: @escaping @Sendable () -> Void
  ) {
    engine.seek(to: time, toleranceBefore: leeway, toleranceAfter: leeway) { _ in onLanding() }
  }

  private nonisolated static func observeStatus(
    of item: AVPlayerItem, onChange: @escaping @Sendable (AVPlayerItem.Status) -> Void
  ) -> NSKeyValueObservation {
    item.observe(\.status, options: [.initial, .new]) { item, _ in
      onChange(item.status)
    }
  }

  private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: image.size) { _ in image }
  }

  private nonisolated static func addRemoteTarget(
    to command: MPRemoteCommand, handler: @escaping @Sendable () -> Void
  ) -> Any {
    command.addTarget { _ in
      handler()
      return .success
    }
  }

  private nonisolated static func addShuffleTarget(
    to command: MPChangeShuffleModeCommand, handler: @escaping @Sendable (Bool) -> Void
  ) -> Any {
    command.addTarget { event in
      guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
      handler(event.shuffleType != .off)
      return .success
    }
  }

  private nonisolated static func addSeekTarget(
    to command: MPChangePlaybackPositionCommand,
    handler: @escaping @Sendable (TimeInterval) -> Void
  ) -> Any {
    command.addTarget { event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      handler(event.positionTime)
      return .success
    }
  }

  deinit {
    if let timeObserver { engine.removeTimeObserver(timeObserver) }
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    for (command, target) in remoteTargets { command.removeTarget(target) }
  }
}
