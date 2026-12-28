import Foundation
import Observation

@MainActor @Observable
final class MusicLibrary {
  /// Everything stored on this iPhone, which always works offline, or everything on the server.
  enum Source: String { case device, plex }

  /// Shared by the phone and CarPlay scenes, either of which can launch the app.
  static let shared = MusicLibrary()

  let player = Player()
  let downloads = Downloads()
  let playlists = PlaylistStore()
  let connection = Connection()
  private(set) var source = Source.device
  /// True after losing Plex moved the list to this iPhone. It moves back when Plex returns.
  private(set) var switchedAutomatically = false
  var alert: String?
  /// True while rows are being chosen, when the selection bar needs the mini player's space.
  var isSelecting = false
  /// The songs on the page the user is looking at, in order. Each page replaces this when it
  /// appears.
  @ObservationIgnored var screenSongs: () -> [Song] = { [] }
  private(set) var opening = true
  private(set) var importing = false
  private(set) var loading = false
  /// Songs on the server that LoomPlay can't play, by format.
  private(set) var leftOut: [String: Int] = [:]
  private(set) var serverError: String?
  /// Files the user added, as opposed to downloads from Plex.
  private var imported: [Song] = [] {
    didSet { showLocal() }
  }
  /// Imported files and finished downloads together.
  private(set) var local: [Song] = [] {
    didSet {
      localAlbums = Album.group(local)
      localGenres = Genre.group(local)
      localArtists = Artist.group(local)
    }
  }
  private(set) var remote: [Song] = [] {
    didSet {
      remoteAlbums = Album.group(remote)
      remoteGenres = Genre.group(remote)
      remoteArtists = Artist.group(remote)
    }
  }
  private(set) var localAlbums: [Album] = []
  private(set) var remoteAlbums: [Album] = []
  private(set) var localGenres: [Genre] = []
  private(set) var localArtists: [Artist] = []
  private(set) var remoteGenres: [Genre] = []
  private(set) var remoteArtists: [Artist] = []
  private var genreNames: [String: [String]] = [:]
  private(set) var client: PlexClient?
  private let files = LocalMusic()
  private var refreshTask: Task<Void, Never>?
  private var genreTask: Task<Void, Never>?
  private var openTask: Task<Void, Never>?

  var isOffline: Bool { connection.isLost || client == nil }

  var songs: [Song] { source == .device ? local : remote }
  /// Every song once. Downloads also appear in the server's list.
  var allSongs: [Song] {
    let stored = Set(local.map(\.id))
    return local + remote.filter { !stored.contains($0.id) }
  }
  var albums: [Album] { source == .device ? localAlbums : remoteAlbums }
  var artists: [Artist] { source == .device ? localArtists : remoteArtists }
  var genres: [Genre] { source == .device ? localGenres : remoteGenres }
  var needsSetup: Bool { client == nil && local.isEmpty && downloads.items.isEmpty && !importing }

  func album(_ id: Album.ID) -> Album? {
    // Both lists can hold the same album, but this iPhone may only have part of it.
    let albums =
      source == .device ? localAlbums + remoteAlbums : remoteAlbums + localAlbums
    // Two rows can merge as more songs load, so also accept any album that absorbed this one.
    return albums.first { $0.id == id }
      ?? albums.first { $0.songs.contains { Album.id(startingWith: $0) == id } }
  }

  /// Pauses what's playing. Otherwise plays the page on screen, picking up where the current song
  /// stopped if it's on that page.
  func togglePlay() {
    if player.isPlaying {
      player.toggle()
      return
    }
    let page = pageSongs()
    let ids = Set(page.map(\.id))
    guard let current = player.current, !player.hasFinished, ids.contains(current.id) else {
      if page.isEmpty { player.toggle() } else { player.play(page, client: client) }
      return
    }
    // Keep a playlist going from the whole library, but leave the library for a single album.
    if !player.queue.songs.allSatisfy({ ids.contains($0.id) }) {
      player.replaceQueue(page, client: client)
    }
    player.toggle()
  }

  /// Switches between playing in order and shuffling. Turning it on with nothing loaded also starts
  /// the music.
  func toggleShuffle() {
    player.setShuffled(!player.isShuffled)
    if player.isShuffled && player.current == nil { player.play(pageSongs(), client: client) }
  }

  /// What's on screen. Falls back to the whole library where that has nothing to play.
  private func pageSongs() -> [Song] {
    for songs in [screenSongs, { self.songs }, { self.local }] {
      var seen: Set<Song.ID> = []
      let playable = songs().filter { song in
        (!isOffline || !song.isRemote || downloads.file(for: song) != nil)
          && seen.insert(song.id).inserted
      }
      if !playable.isEmpty { return playable }
    }
    return []
  }

  func open() async {
    let task = openTask ?? Task { await load() }
    openTask = task
    await task.value
  }

  /// Shows the user's choice of source, and remembers it.
  func choose(_ source: Source) {
    self.source = source
    switchedAutomatically = false
    UserDefaults.standard.set(source.rawValue, forKey: "librarySource")
    if source == .plex { retryPlex() }
  }

  func retryPlex() {
    Task {
      await connection.check()
      if !isOffline && !loading && (remote.isEmpty || serverError != nil) { refresh() }
    }
  }

  private func showLocal() {
    let songs = (imported + downloads.songs).sorted {
      let order = $0.title.localizedStandardCompare($1.title)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
    if songs != local { local = songs }
  }

  private func connectionChanged() {
    if isOffline {
      if source == .plex && !local.isEmpty {
        source = .device
        switchedAutomatically = true
      }
      player.networkLost()
    } else {
      if switchedAutomatically {
        source = .plex
        switchedAutomatically = false
      }
      if !loading && (remote.isEmpty || serverError != nil) { refresh() }
    }
  }

  private func load() async {
    downloads.onChange = { [weak self] in self?.showLocal() }
    connection.onChange = { [weak self] in self?.connectionChanged() }
    player.localFile = { [weak self] in self?.downloads.file(for: $0) }
    player.isOffline = { [weak self] in self?.isOffline ?? false }
    player.streamFailed = { [weak self] in Task { await self?.connection.check() } }
    player.shouldSaveStreams = { [weak self] in self?.downloads.canSaveWhilePlaying ?? false }
    player.streamSaved = { [weak self] song, file in
      Task { await self?.downloads.keep(song, file: file) }
    }
    playlists.open()
    await downloads.open()
    do { imported = try await files.songs() } catch {
      alert = String(localized: "Can’t open your music folder. Unlock your device and try again.")
    }
    do {
      if let server = try ServerStore.load() {
        client = PlexClient(server: server)
        connection.client = client
        await downloads.use(client)
        refresh()
      }
    } catch { alert = error.localizedDescription }
    showLocal()
    if let saved = UserDefaults.standard.string(forKey: "librarySource") {
      source = Source(rawValue: saved) ?? .device
    } else if client != nil && !UserDefaults.standard.bool(forKey: "offlineMode") {
      source = .plex
    }
    if client == nil && !local.isEmpty { source = .device }
    connection.start()
    opening = false
  }

  /// Test access before replacing an existing connection or stopping its queue.
  func connect(address: String, token: String) async throws {
    var server = try PlexServer(address: address, token: token)
    // Keep the identity of a server we already know, so its downloads still match its songs.
    if let known = client?.server, known.baseURL == server.baseURL {
      server = try PlexServer(address: address, token: token, clientID: known.clientID)
    }
    let candidate = PlexClient(server: server)
    let sections = try await candidate.musicSections()
    try Task.checkCancellation()
    try ServerStore.save(server)
    clearServer()
    client = candidate
    connection.client = candidate
    await downloads.use(candidate)
    refresh(sections: sections)
    choose(.plex)
  }

  func disconnect() throws {
    try ServerStore.forget()
    clearServer()
    connection.client = nil
    Task { await downloads.use(nil) }
    Task { await Artwork.shared.deleteSavedCovers() }
    choose(.device)
  }

  private func clearServer() {
    refreshTask?.cancel()
    if player.current?.isRemote == true { player.stop() }
    loading = false
    client = nil
    genreTask?.cancel()
    genreNames = [:]
    leftOut = [:]
    remote.removeAll()
    serverError = nil
    Task { await Artwork.shared.clear() }
  }

  /// Reads the current library from the server, for a pull-down. Returns when it has loaded.
  func reload() async {
    guard client != nil else { return }
    await connection.check()
    if !connection.isLost {
      refresh()
      await refreshTask?.value
    }
    // The Plex list explains its own problems, but this iPhone's list has no place for them.
    if source == .device && (connection.isLost || serverError != nil) {
      alert = String(localized: "Can’t reach Plex, so the library wasn’t refreshed.")
    }
  }

  func refresh(sections: [MusicSection]? = nil) {
    guard let client else { return }
    refreshTask?.cancel()
    genreTask?.cancel()
    loading = true
    serverError = nil
    // Show songs as they arrive the first time. Later, keep the old list until the new one is
    // ready.
    let isFirst = remote.isEmpty
    refreshTask = Task { [weak self] in
      var songs: [Song] = []
      var shown = 0
      do {
        let found: [MusicSection]
        if let sections { found = sections } else { found = try await client.musicSections() }
        let leftOut = try await client.loadSongs(in: found) { page in
          guard !Task.isCancelled, let self else { return }
          songs += page.map(self.addingGenres)
          // Grouping a big library takes a moment, so update at 250, 500, 1000 and so on.
          if isFirst && songs.count >= shown * 2 {
            self.remote = songs
            shown = songs.count
          }
        }
        guard let self, !Task.isCancelled else { return }
        self.leftOut = leftOut
        if songs != self.remote { self.remote = songs }
        self.downloads.updateDetails(from: songs)
        self.loadGenres(from: client, in: found)
      } catch {
        guard let self, !Task.isCancelled else { return }
        if isFirst && songs.count > shown { self.remote = songs }
        self.serverError = error.localizedDescription
        if case PlexError.network = error { await self.connection.check() }
      }
      guard !Task.isCancelled else { return }
      self?.loading = false
      self?.showLocal()
    }
  }

  /// The songs are already usable. If this fails, they simply stay without a genre for now.
  private func loadGenres(from client: PlexClient, in sections: [MusicSection]) {
    genreTask = Task { [weak self] in
      guard let names = try? await client.genres(in: sections), let self, !Task.isCancelled
      else { return }
      genreNames = names
      let songs = remote.map(addingGenres)
      if songs != remote { remote = songs }
      downloads.updateDetails(from: songs)
      showLocal()
    }
  }

  private func addingGenres(_ song: Song) -> Song {
    guard song.genres == nil,
      let source = song.genreSources?.first(where: { genreNames[$0] != nil })
    else { return song }
    var song = song
    song.genres = genreNames[source]
    return song
  }

  func add(_ urls: [URL]) async {
    guard !importing else { return }
    importing = true
    choose(.device)
    defer { importing = false }
    var failed: [String] = []
    for url in urls {
      do {
        let song = try await files.add(url)
        imported.append(song)
      } catch { failed.append(url.lastPathComponent) }
    }
    if !failed.isEmpty {
      let names = Array(failed.prefix(3)).formatted(.list(type: .and))
      alert = String(
        localized:
          "Couldn’t import \(names). Check that they’re MP3, FLAC, M4A, MP4, OGG or WAV files and that you have free space."
      )
    }
  }

  func remove(_ song: Song) async {
    do {
      try await files.remove(song)
      player.remove(song)
      imported.removeAll { $0.id == song.id }
      await Artwork.shared.clear()
    } catch {
      alert = String(localized: "Can’t remove this copy. Try again after you unlock your device.")
    }
  }
}
