import SwiftUI
import UniformTypeIdentifiers

private enum Grouping: String { case albums, artists, songs, genres }

struct LibraryView: View {
  let library: MusicLibrary
  let homeTaps: Int
  let play: ([Song], Song) -> Void
  let openSettings: () -> Void
  @AppStorage("libraryGrouping") private var grouping = Grouping.albums
  @State private var query = ""
  @State private var showFiles = false
  @State private var removal: Song?
  @State private var selection: Set<String>?
  @State private var path = NavigationPath()

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if library.opening {
          ProgressView("Opening library…")
        } else if library.needsSetup {
          Welcome(connect: { openSettings() }, add: { showFiles = true })
        } else {
          browser
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Backdrop())
      .navigationDestination(for: Album.ID.self) { id in
        AlbumView(library: library, id: id, play: play) { removal = $0 }
      }
      .navigationDestination(for: GenreLink.self) { link in
        AlbumCollectionView(
          library: library, title: library.genres.first { $0.id == link.id }?.title,
          songs: { library.genres.first { $0.id == link.id }?.songs ?? [] }, play: play
        ) { path.append($0) }
      }
      .navigationDestination(for: ArtistLink.self) { link in
        AlbumCollectionView(
          library: library, title: library.artists.first { $0.id == link.id }?.name,
          songs: { library.artists.first { $0.id == link.id }?.songs ?? [] }, play: play
        ) { path.append($0) }
      }
    }
    .onChange(of: homeTaps) { path = NavigationPath() }
    .fileImporter(
      isPresented: $showFiles,
      allowedContentTypes: Song.Format.importTypes,
      allowsMultipleSelection: true
    ) { result in
      switch result {
      case .success(let urls):
        query = ""
        Task { await library.add(urls) }
      case .failure(let error):
        if (error as NSError).code != NSUserCancelledError {
          library.alert = String(
            localized:
              "Can’t open those files. Check that they’re available in Files, then try again.")
        }
      }
    }
    .alert(
      "Music library",
      isPresented: Binding(
        get: { library.alert != nil }, set: { if !$0 { library.alert = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(library.alert ?? "")
    }
    .confirmationDialog(
      "Remove the copy from LoomPlay?",
      isPresented: Binding(
        get: { removal != nil }, set: { if !$0 { removal = nil } }),
      titleVisibility: .visible, presenting: removal
    ) { song in
      Button("Remove copy", role: .destructive) { Task { await library.remove(song) } }
    } message: { song in
      Text("Your original file for “\(song.title)” will stay in Files.")
    }
  }

  /// In the order of the list, album by album where it shows albums.
  private var shownSongs: [Song] {
    switch grouping {
    case .albums:
      return library.albums.filter { query.isEmpty || $0.matches(query) }
        .flatMap(\.orderedSongs)
    case .artists:
      return library.artists.filter { query.isEmpty || $0.matches(query) }.flatMap(\.songs)
    case .songs: return library.songs.filter { $0.matches(query) }
    case .genres:
      return library.genres.filter { query.isEmpty || $0.matches(query) }.flatMap(\.songs)
    }
  }

  private var browser: some View {
    let isPlex = library.source == .plex
    let songs =
      grouping != .songs
      ? [] : (query.isEmpty ? library.songs : library.songs.filter { $0.matches(query) })
    let artists =
      grouping != .artists
      ? [] : (query.isEmpty ? library.artists : library.artists.filter { $0.matches(query) })
    let genres =
      grouping != .genres
      ? [] : (query.isEmpty ? library.genres : library.genres.filter { $0.matches(query) })
    let albums =
      grouping == .albums
      ? (query.isEmpty ? library.albums : library.albums.filter { $0.matches(query) }) : []
    return List {
      VStack(spacing: 12) {
        if !library.songs.isEmpty {
          Picker("Group music by", selection: $grouping) {
            Text("Albums").tag(Grouping.albums)
            Text("Artists").tag(Grouping.artists)
            Text("Songs").tag(Grouping.songs)
            Text("Genres").tag(Grouping.genres)
          }.pickerStyle(.segmented)
        }
        ConnectionNote(library: library)
        if isPlex && !library.isOffline, let message = library.serverError {
          VStack(spacing: 4) {
            Label(message, systemImage: "exclamationmark.triangle").font(.callout)
            Button {
              library.refresh()
            } label: {
              Text("Try again").frame(minHeight: 44)
            }.buttonStyle(.borderless)
          }.padding(.horizontal)
        }
        if isPlex && library.loading && !library.isOffline { ProgressView("Loading Plex music…") }
        if !isPlex && library.importing { ProgressView("Importing music…") }
      }
      // The sides keep the system's margin, which differs between iPhone sizes.
      .listRowInsets(.top, 2).listRowInsets(.bottom, 8)
      .listRowBackground(Color.clear).listRowSeparator(.hidden)
      if songs.isEmpty && albums.isEmpty && genres.isEmpty && artists.isEmpty {
        emptyState(isPlex: isPlex).listRowBackground(Color.clear).listRowSeparator(.hidden)
      } else {
        ForEach(genres) { genre in
          OpenRow(
            id: genre.id, selection: $selection,
            open: { path.append(GenreLink(id: genre.id)) }
          ) {
            GenreRow(genre: genre)
          }.listRowBackground(Color.clear)
        }
        ForEach(artists) { artist in
          OpenRow(
            id: artist.id, selection: $selection,
            open: { path.append(ArtistLink(id: artist.id)) }
          ) {
            ArtistRow(artist: artist, client: library.client)
          }.listRowBackground(Color.clear)
        }
        ForEach(albums) { album in
          OpenRow(
            id: album.id, selection: $selection,
            open: { path.append(album.id) }
          ) {
            albumRow(album)
          }.listRowBackground(Color.clear)
        }
        if !songs.isEmpty {
          SongList(
            library: library, songs: songs, showsPlayButtons: false, selection: $selection,
            play: play
          ) {
            removal = $0
          }
        }
      }
    }
    .listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.immediately)
    .refreshable { await library.reload() }
    .contentMargins(.top, 0, for: .scrollContent).environment(\.defaultMinListRowHeight, 0)
    .onChange(of: library.serverError) { _, error in
      if isPlex, let error { UIAccessibility.post(notification: .announcement, argument: error) }
    }
    // Shown as the label for going back. The bar itself shows the app's name.
    .navigationTitle("Library").navigationBarTitleDisplayMode(.inline)
    .screenSongs(library) { shownSongs }
    .searchable(text: $query, prompt: "Search your music")
    .selectionLayout(isSelecting: selection != nil, library: library)
    .onChange(of: grouping) { selection = nil }
    .onChange(of: library.source) { selection = nil }
    .toolbar {
      if !library.songs.isEmpty {
        SelectionToolbar(selection: $selection, library: library) { chosen in
          switch grouping {
          case .albums: library.albums.filter { chosen.contains($0.id) }.flatMap(\.songs)
          case .artists: library.artists.filter { chosen.contains($0.id) }.flatMap(\.songs)
          case .songs: library.songs.filter { chosen.contains($0.id) }
          case .genres: library.genres.filter { chosen.contains($0.id) }.flatMap(\.songs)
          }
        }
      }
      if selection == nil {
        // Plain buttons share the bar's own glass. A segmented control would add a second layer.
        ToolbarItem(placement: .topBarLeading) {
          HStack(spacing: 6) {
            sourceButton(.device, label: "On this iPhone, works offline", symbol: "iphone")
            sourceButton(.plex, label: "Plex", symbol: "server.rack")
          }
        }
        ToolbarItem(placement: .principal) {
          Text(verbatim: "LoomPlay").font(.headline).foregroundStyle(Color.brand).fixedSize()
            .accessibilityAddTraits(.isHeader)
        }
      }
      if !isPlex && selection == nil {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Import from Files", systemImage: "plus") { showFiles = true }
            .disabled(library.importing)
        }
      }
      if selection == nil {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Settings", systemImage: "gearshape", action: openSettings)
        }
      }
    }
  }

  private func albumRow(_ album: Album) -> some View {
    HStack {
      AlbumRow(album: album, client: library.client)
      Spacer(minLength: 0)
      DownloadBadge(downloads: library.downloads, songs: album.songs)
    }
  }

  private func sourceButton(
    _ source: MusicLibrary.Source, label: LocalizedStringKey, symbol: String
  ) -> some View {
    let isCurrent = library.source == source
    return Button {
      guard !isCurrent else { return }
      query = ""
      library.choose(source)
    } label: {
      Image(systemName: symbol).font(.subheadline.weight(.semibold))
        .foregroundStyle(isCurrent ? Color.white : Color.primary)
        .frame(width: 36, height: 36)
        .background(isCurrent ? Color.brandFill : Color.clear, in: Circle())
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel(label)
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
  }

  @ViewBuilder private func emptyState(isPlex: Bool) -> some View {
    if !query.isEmpty {
      ContentUnavailableView.search(text: query)
    } else if isPlex && library.client == nil {
      ContentUnavailableView {
        Label("Your Plex library", systemImage: "server.rack")
      } description: {
        Text("Stream music from your home server.")
      } actions: {
        Button("Connect to Plex") { openSettings() }.buttonStyle(.glass).controlSize(.large)
      }
    } else if !isPlex && !library.importing {
      ContentUnavailableView {
        Label("No music on this iPhone", systemImage: "iphone")
      } description: {
        Text(
          "Download songs from Plex, or import music files. They play without a connection.")
      } actions: {
        Button("Import from Files") { showFiles = true }.buttonStyle(.glass).controlSize(.large)
      }
    } else if isPlex && !library.loading && library.serverError == nil && !library.isOffline {
      ContentUnavailableView(
        "No songs found", systemImage: "music.note",
        description: Text(
          "Add music to your Plex server, then refresh the library in Settings."))
    }
  }
}

private struct Welcome: View {
  let connect: () -> Void
  let add: () -> Void

  var body: some View {
    GeometryReader { geometry in
      ScrollView {
        VStack(spacing: 28) {
          Image("Sleeve").resizable().scaledToFit()
            .frame(maxWidth: min(320, max(176, geometry.size.height * 0.4)))
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.16), radius: 20, y: 12)
            .accessibilityHidden(true)
          VStack(spacing: 8) {
            Text(verbatim: "LoomPlay").font(.system(.largeTitle, design: .serif, weight: .bold))
              .foregroundStyle(Color.brand).accessibilityAddTraits(.isHeader)
            Text("Play music from your home server or this device.")
              .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
          }
          VStack(spacing: 12) {
            Button(action: connect) {
              Label("Connect to Plex", systemImage: "server.rack").labelStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.glassProminent).tint(.brandFill)
            Button(action: add) {
              Label("Import from Files", systemImage: "folder")
                .frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.glass)
          }.font(.headline)
        }.frame(maxWidth: 380).padding(28)
          .frame(maxWidth: .infinity, minHeight: geometry.size.height)
      }
    }
  }
}
