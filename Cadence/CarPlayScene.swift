import CarPlay
import Observation
import UIKit

/// Browses and plays music on the car screen, with the same pages as the phone. iOS creates this
/// from the scene manifest in Info.plist, sometimes without ever opening the phone interface.
@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  /// iOS stops an audio app that stacks more than five screens. Leave one for Now Playing.
  private static let deepestList = 4

  /// Something to open or play in a list. The song supplies the cover.
  private struct Entry {
    let title: String
    let detail: String
    let cover: Song?
    let open: @MainActor () -> Void
  }

  private struct SongRow {
    let id: Song.ID
    weak var item: CPListItem?
  }

  var library = MusicLibrary.shared
  let libraryTab = CPListTemplate(title: String(localized: "Library"), sections: [])
  let playlistsTab = CPListTemplate(title: String(localized: "Playlists"), sections: [])
  let downloadsTab = CPListTemplate(title: String(localized: "Downloads"), sections: [])
  private var controller: CPInterfaceController?
  private var update: Task<Void, Never>?
  private var artwork: [ObjectIdentifier: Task<Void, Never>] = [:]
  private var songRows: [SongRow] = []
  private var shownFailure: String?
  private let placeholder = UIImage(named: "Sleeve")?.preparingThumbnail(
    of: CGSize(width: 160, height: 160))

  func templateApplicationScene(
    _ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController
  ) {
    controller = interfaceController
    libraryTab.tabImage = UIImage(systemName: "music.note.house")
    playlistsTab.tabImage = UIImage(systemName: "music.note.list")
    downloadsTab.tabImage = UIImage(systemName: "arrow.down.circle")
    playlistsTab.emptyViewTitleVariants = [String(localized: "No playlists")]
    playlistsTab.emptyViewSubtitleVariants = [String(localized: "Create one on your iPhone.")]
    downloadsTab.emptyViewTitleVariants = [String(localized: "No downloads")]
    downloadsTab.emptyViewSubtitleVariants = [
      String(localized: "Download songs or albums on your iPhone.")
    ]
    showLibrary()
    interfaceController.setRootTemplate(
      CPTabBarTemplate(templates: [libraryTab, playlistsTab, downloadsTab]), animated: false,
      completion: nil)
    let nowPlaying = CPNowPlayingTemplate.shared
    nowPlaying.add(self)
    nowPlaying.isUpNextButtonEnabled = true
    nowPlaying.isAlbumArtistButtonEnabled = true
    showNowPlayingButtons()
    watchLibrary()
    watchPlayer()
    Task { await library.open() }
  }

  func templateApplicationScene(
    _ scene: CPTemplateApplicationScene, didDisconnectInterfaceController: CPInterfaceController
  ) {
    CPNowPlayingTemplate.shared.remove(self)
    controller = nil
    update?.cancel()
    update = nil
    for task in artwork.values { task.cancel() }
    artwork.removeAll()
    songRows.removeAll()
  }

  // MARK: Following the library and player

  private func watchLibrary() {
    withObservationTracking {
      _ = (library.localAlbums, library.remoteAlbums, library.opening, library.source)
      _ = (library.isOffline, library.playlists.playlists, library.playlists.isCreating)
      _ = (library.playlists.hasGeminiKey, library.playlists.problem)
      _ = (library.loading, library.serverError, library.client?.server.clientID)
      _ = (library.localGenres, library.remoteGenres, library.downloads.waitingCount)
      _ = library.downloads.failedCount
    } onChange: { [weak self] in
      Task { @MainActor in self?.libraryChanged() }
    }
  }

  private func libraryChanged() {
    guard controller != nil else { return }
    // Plex songs arrive in many pages. Redraw the car screen at most once a second.
    if update == nil {
      update = Task { [weak self] in
        try? await Task.sleep(for: .seconds(1))
        guard let self, !Task.isCancelled else { return }
        self.update = nil
        self.showLibrary()
        self.showNowPlayingButtons()
      }
    }
    watchLibrary()
  }

  private func watchPlayer() {
    withObservationTracking {
      _ = (library.player.current?.id, library.player.failure)
    } onChange: { [weak self] in
      Task { @MainActor in self?.playerChanged() }
    }
  }

  private func playerChanged() {
    guard let controller else { return }
    let current = library.player.current?.id
    for row in songRows { row.item?.isPlaying = row.id == current }
    showNowPlayingButtons()
    let failure = library.player.failure
    if let failure, failure != shownFailure, controller.presentedTemplate == nil {
      let dismiss = CPAlertAction(title: String(localized: "OK"), style: .cancel) {
        [weak self] _ in
        self?.controller?.dismissTemplate(animated: true, completion: nil)
      }
      controller.presentTemplate(
        CPAlertTemplate(titleVariants: [failure], actions: [dismiss]), animated: true,
        completion: nil)
    }
    shownFailure = failure
    watchPlayer()
  }

  // MARK: Tabs

  func showLibrary() {
    showLibraryTab()
    showPlaylistsTab()
    showDownloadsTab()
  }

  private func showLibraryTab() {
    var sections: [CPListSection] = []
    if !library.songs.isEmpty {
      sections.append(CPListSection(items: playRows { [library] in library.songs }))
      let pages = [
        page(String(localized: "Albums"), symbol: "square.stack", count: library.albums.count) {
          [weak self] in self?.albumEntries(self?.library.albums ?? []) ?? []
        },
        page(String(localized: "Artists"), symbol: "music.mic", count: library.artists.count) {
          [weak self] in self?.artistEntries() ?? []
        },
        page(String(localized: "Songs"), symbol: "music.note", count: library.songs.count) {
          [weak self] in self?.songEntries(self?.library.songs ?? []) ?? []
        },
        page(String(localized: "Genres"), symbol: "guitars", count: library.genres.count) {
          [weak self] in self?.genreEntries() ?? []
        },
      ]
      sections.append(
        CPListSection(items: pages, header: String(localized: "Browse"), sectionIndexTitle: nil))
    }
    var sources = [
      sourceRow(
        .device, title: String(localized: "On this iPhone"), symbol: "iphone",
        detail: library.local.isEmpty
          ? String(localized: "No music yet") : String(localized: "Works offline"))
    ]
    if library.client != nil {
      sources.append(
        sourceRow(
          .plex, title: String(localized: "Plex"), symbol: "server.rack", detail: plexStatus))
    }
    sections.append(
      CPListSection(items: sources, header: String(localized: "Music from"), sectionIndexTitle: nil)
    )
    libraryTab.updateSections(sections)
  }

  private var plexStatus: String {
    if library.isOffline { return String(localized: "Can’t reach Plex") }
    if library.opening || library.loading { return String(localized: "Loading…") }
    if let error = library.serverError { return error }
    return count(library.remote.count)
  }

  private func showPlaylistsTab() {
    let store = library.playlists
    var items: [CPListItem] = []
    if store.isCreating {
      items.append(
        CPListItem(
          text: String(localized: "Gemini is choosing songs…"), detailText: nil,
          image: UIImage(systemName: "sparkles")))
    } else if store.hasGeminiKey, !library.allSongs.isEmpty {
      items.append(
        row(
          String(localized: "Make 5 playlists for me"), detail: store.problem, symbol: "sparkles"
        ) { [library] in
          library.playlists.createWithGemini(describing: "", from: library.allSongs)
        })
    }
    let playlists = store.playlists.filter { !$0.songs.isEmpty }
    let room = max(0, CPListTemplate.maximumItemCount - items.count)
    items += playlists.prefix(room).map { playlist in
      row(playlist.name, detail: count(playlist.songs.count), symbol: "music.note.list") {
        [weak self] in self?.play(playlist.songs)
      }
    }
    playlistsTab.updateSections(items.isEmpty ? [] : [CPListSection(items: items)])
  }

  private func showDownloadsTab() {
    let downloads = library.downloads
    var leading: [CPListItem] = []
    if downloads.waitingCount > 0 {
      leading.append(
        CPListItem(
          text: String(localized: "Downloading"), detailText: count(downloads.waitingCount),
          image: UIImage(systemName: "arrow.down.circle.dotted")))
    }
    if downloads.failedCount > 0 {
      leading.append(
        row(
          String(localized: "Try failed downloads again"), detail: count(downloads.failedCount),
          symbol: "arrow.clockwise"
        ) { downloads.retryFailed() })
    }
    let songs = downloads.songs
    if !songs.isEmpty { leading += playRows { downloads.songs } }
    show(albumEntries(Album.group(songs)), in: downloadsTab, after: leading)
  }

  // MARK: Entries

  private func albumEntries(_ albums: [Album]) -> [Entry] {
    albums.map { album in
      Entry(title: album.title, detail: album.artist, cover: album.songs.first) { [weak self] in
        self?.open(album)
      }
    }
  }

  private func artistEntries() -> [Entry] {
    library.artists.map { artist in
      Entry(title: artist.name, detail: count(artist.songs.count), cover: artist.songs.first) {
        [weak self] in self?.openAlbums(of: artist.songs, title: artist.name)
      }
    }
  }

  private func genreEntries() -> [Entry] {
    library.genres.map { genre in
      Entry(title: genre.title, detail: count(genre.songs.count), cover: genre.songs.first) {
        [weak self] in self?.openAlbums(of: genre.songs, title: genre.title)
      }
    }
  }

  private func songEntries(_ songs: [Song]) -> [Entry] {
    songs.map { song in
      Entry(title: song.title, detail: song.artist, cover: song) { [weak self] in
        self?.play(songs, startingAt: song)
      }
    }
  }

  // MARK: Lists

  private func page(
    _ title: String, symbol: String, count: Int, entries: @escaping @MainActor () -> [Entry]
  ) -> CPListItem {
    let item = row(title, detail: count.formatted(), symbol: symbol) { [weak self] in
      guard let self else { return }
      let list = CPListTemplate(title: title, sections: [])
      show(entries(), in: list, after: [])
      push(list)
    }
    item.accessoryType = .disclosureIndicator
    return item
  }

  private func openAlbums(of songs: [Song], title: String) {
    let albums = Album.group(songs)
    if albums.count == 1 {
      open(albums[0])
      return
    }
    let ordered = albums.flatMap(\.orderedSongs)
    let list = CPListTemplate(title: title, sections: [])
    show(albumEntries(albums), in: list, after: playRows { ordered })
    push(list)
  }

  private func open(_ album: Album) {
    let songs = album.orderedSongs
    let current = library.player.current?.id
    let leading = playRows { songs }
    let items = songs.prefix(max(1, CPListTemplate.maximumItemCount - leading.count)).map { song in
      let item = CPListItem(text: song.title, detailText: song.artist)
      item.isPlaying = song.id == current
      item.handler = { [weak self] _, done in
        self?.play(songs, startingAt: song)
        done()
      }
      return item
    }
    songRows.removeAll { $0.item == nil }
    songRows += zip(songs, items).map { SongRow(id: $0.id, item: $1) }
    push(CPListTemplate(title: album.title, sections: [CPListSection(items: leading + items)]))
  }

  /// Cars cap the length of a list, so split a large library into alphabetical ranges.
  private func show(
    _ entries: [Entry], in template: CPListTemplate, after leading: [CPListItem]
  ) {
    let limit = max(2, CPListTemplate.maximumItemCount - leading.count)
    guard entries.count > limit else {
      let items = entries.map { entry in
        let item = CPListItem(
          text: entry.title, detailText: entry.detail, image: placeholder, accessoryImage: nil,
          accessoryType: .none)
        item.handler = { _, done in
          entry.open()
          done()
        }
        return item
      }
      let all = leading + items
      template.updateSections(all.isEmpty ? [] : [CPListSection(items: all)])
      loadArtwork(for: template, pairs: zip(entries, items).map { ($0.cover, $1) })
      return
    }
    var size = limit
    while (entries.count + size - 1) / size > limit { size *= limit }
    let ranges = stride(from: 0, to: entries.count, by: size).map { start in
      let part = Array(entries[start..<min(start + size, entries.count)])
      let title = "\(part[0].title.prefix(12)) – \(part[part.count - 1].title.prefix(12))"
      let item = CPListItem(text: title, detailText: nil)
      item.accessoryType = .disclosureIndicator
      item.handler = { [weak self] _, done in
        guard let self else { return done() }
        let list = CPListTemplate(title: title, sections: [])
        self.show(part, in: list, after: [])
        self.push(list)
        done()
      }
      return item
    }
    template.updateSections([CPListSection(items: leading + ranges)])
  }

  private func playRows(_ songs: @escaping @MainActor () -> [Song]) -> [CPListItem] {
    [
      row(String(localized: "Play all"), symbol: "play.fill") { [weak self] in
        self?.library.player.setShuffled(false)
        self?.play(songs())
      },
      row(String(localized: "Shuffle"), symbol: "shuffle") { [weak self] in
        self?.library.player.setShuffled(true)
        self?.play(songs())
      },
    ]
  }

  private func sourceRow(
    _ source: MusicLibrary.Source, title: String, symbol: String, detail: String
  ) -> CPListItem {
    let item = row(title, detail: detail, symbol: symbol) { [weak self] in
      self?.library.choose(source)
      self?.showLibrary()
    }
    if library.source == source { item.setAccessoryImage(UIImage(systemName: "checkmark")) }
    return item
  }

  private func row(
    _ title: String, detail: String? = nil, symbol: String,
    action: @escaping @MainActor () -> Void
  ) -> CPListItem {
    let item = CPListItem(text: title, detailText: detail, image: UIImage(systemName: symbol))
    item.handler = { _, done in
      action()
      done()
    }
    return item
  }

  private func count(_ songs: Int) -> String {
    songs == 1 ? String(localized: "1 song") : String(localized: "\(songs) songs")
  }

  private func loadArtwork(for template: CPListTemplate, pairs: [(Song?, CPListItem)]) {
    let key = ObjectIdentifier(template)
    artwork[key]?.cancel()
    let client = library.client
    // CarPlay has no lazy rows. Stop after the first covers rather than fetch a whole library.
    artwork[key] = Task {
      for (song, item) in pairs.prefix(60) {
        guard !Task.isCancelled else { return }
        guard let song else { continue }
        if let image = await Artwork.shared.image(for: song, client: client, large: false),
          !Task.isCancelled
        {
          item.setImage(image)
        }
      }
    }
  }

  // MARK: Moving between screens

  private func push(_ template: CPTemplate) {
    guard let controller else { return }
    if controller.templates.count < Self.deepestList {
      controller.pushTemplate(template, animated: true, completion: nil)
    } else {
      controller.popToRootTemplate(animated: false) { [weak self] _, _ in
        self?.controller?.pushTemplate(template, animated: true, completion: nil)
      }
    }
  }

  private func showNowPlaying() {
    guard let controller else { return }
    let nowPlaying = CPNowPlayingTemplate.shared
    if controller.topTemplate === nowPlaying { return }
    if controller.templates.contains(nowPlaying) {
      controller.pop(to: nowPlaying, animated: true, completion: nil)
    } else {
      controller.pushTemplate(nowPlaying, animated: true, completion: nil)
    }
  }

  private func play(_ songs: [Song], startingAt song: Song? = nil) {
    guard !songs.isEmpty else { return }
    library.player.play(songs, startingAt: song, client: library.client)
    showNowPlaying()
  }

  // MARK: Now Playing

  private func showNowPlayingButtons() {
    var buttons: [CPNowPlayingButton] = [
      CPNowPlayingShuffleButton { [weak self] _ in
        guard let player = self?.library.player else { return }
        player.setShuffled(!player.isShuffled)
      }
    ]
    if let song = library.player.current, song.isRemote {
      let state = library.downloads.items[song.id]?.state
      let symbol =
        switch state {
        case .ready: "arrow.down.circle.fill"
        case .waiting: "arrow.down.circle.dotted"
        case .failed, nil: "arrow.down.circle"
        }
      if let image = UIImage(systemName: symbol) {
        let button = CPNowPlayingImageButton(image: image) { [weak self] _ in
          self?.library.downloads.add([song])
        }
        button.isEnabled = state == nil || state == .failed
        buttons.append(button)
      }
    }
    CPNowPlayingTemplate.shared.updateNowPlayingButtons(buttons)
  }
}

extension CarPlaySceneDelegate: @preconcurrency CPNowPlayingTemplateObserver {
  func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
    let queue = library.player.queue
    let items = queue.songs.dropFirst(queue.index).prefix(CPListTemplate.maximumItemCount).map {
      song in
      let item = CPListItem(text: song.title, detailText: song.artist)
      item.isPlaying = song.id == queue.current?.id
      item.handler = { [weak self] _, done in
        self?.library.player.jump(to: song)
        self?.showNowPlaying()
        done()
      }
      return item
    }
    push(
      CPListTemplate(
        title: String(localized: "Queue"), sections: [CPListSection(items: Array(items))]))
  }

  func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
    guard let id = library.player.current?.id,
      let album = (library.albums + library.localAlbums + library.remoteAlbums).first(where: {
        $0.songs.contains { $0.id == id }
      })
    else { return }
    open(album)
  }
}
