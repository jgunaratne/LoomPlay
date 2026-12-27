import SwiftUI

struct PlaylistsView: View {
  let library: MusicLibrary
  let homeTaps: Int
  let play: ([Song], Song) -> Void
  let openSettings: () -> Void
  @State private var wish = ""
  @State private var path = NavigationPath()
  @FocusState private var isWriting: Bool
  private var store: PlaylistStore { library.playlists }

  var body: some View {
    NavigationStack(path: $path) {
      List {
        Section {
          creator
        } footer: {
          if store.hasGeminiKey {
            Text(
              "Gemini receives your song, artist, album and genre names. It doesn’t get your music."
            )
          }
        }.listRowBackground(Color.brand.opacity(0.08))
        Section {
          ForEach(store.playlists) { playlist in
            HStack(spacing: 12) {
              Button {
                if let song = library.player.firstChoice(from: playlist.songs) {
                  play(playlist.songs, song)
                }
              } label: {
                Image(systemName: "play.fill").foregroundStyle(.white)
                  .frame(width: 48, height: 48).background(LinearGradient.sunset, in: Circle())
              }
              .buttonStyle(.borderless).disabled(playlist.songs.isEmpty)
              .accessibilityLabel("Play \(playlist.name)")
              NavigationLink(value: playlist.id) {
                VStack(alignment: .leading, spacing: 4) {
                  Text(playlist.name).font(.headline)
                  if !playlist.summary.isEmpty {
                    Text(playlist.summary).font(.subheadline).foregroundStyle(.secondary)
                      .lineLimit(2)
                  }
                  Text(playlist.songs.count == 1 ? "1 song" : "\(playlist.songs.count) songs")
                    .font(.caption).foregroundStyle(.secondary)
                }
              }
            }
            .swipeActions {
              Button("Delete", role: .destructive) { store.delete(playlist.id) }
            }
          }
          if store.playlists.isEmpty {
            Text("No playlists yet. You can also add songs from their … menu.")
              .foregroundStyle(.secondary)
          }
        }.listRowBackground(Color.clear)
      }
      .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Backdrop())
      .scrollDismissesKeyboard(.immediately)
      .navigationTitle("Playlists")
      .screenSongs(library) { store.playlists.flatMap(\.songs) }
      .navigationDestination(for: Playlist.ID.self) { id in
        PlaylistView(library: library, id: id, play: play)
      }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("New empty playlist", systemImage: "plus") {
            store.create(name: String(localized: "New playlist"), songs: [])
          }
        }
      }
    }
    .onChange(of: homeTaps) { path = NavigationPath() }
  }

  @ViewBuilder private var creator: some View {
    if !store.hasGeminiKey {
      VStack(alignment: .leading, spacing: 12) {
        Label("Playlists by Gemini", systemImage: "sparkles").font(.headline)
        Text("Describe a mood or moment and Gemini picks songs from your library.")
        Button("Add your Gemini key", action: openSettings).buttonStyle(.glassProminent)
          .tint(.brandFill)
      }.padding(.vertical, 4)
    } else if store.isCreating {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          ProgressView("Gemini is choosing songs…")
          Text("You can keep using Cadence.").font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Cancel") { store.cancelCreation() }.buttonStyle(.glass)
      }
    } else {
      let songs = library.allSongs
      VStack(alignment: .leading, spacing: 12) {
        TextField("Upbeat songs for a road trip", text: $wish, axis: .vertical)
          .focused($isWriting).lineLimit(1...4).frame(minHeight: 44)
          .accessibilityLabel("Describe a playlist")
        Button {
          isWriting = false
          store.createWithGemini(
            describing: wish.trimmingCharacters(in: .whitespacesAndNewlines), from: songs)
        } label: {
          Label(
            wish.isEmpty ? "Make 5 playlists for me" : "Create playlist", systemImage: "sparkles"
          ).labelStyle(.white).frame(maxWidth: .infinity, minHeight: 32)
        }.buttonStyle(.glassProminent).tint(.brandFill).disabled(songs.isEmpty)
        if library.loading { Text("Your library is still loading.").font(.caption) }
      }.padding(.vertical, 4)
    }
    if let problem = store.problem {
      Label(problem, systemImage: "exclamationmark.triangle").font(.callout)
    }
  }
}

private struct PlaylistView: View {
  let library: MusicLibrary
  let id: Playlist.ID
  let play: ([Song], Song) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var isRenaming = false
  @State private var confirmDeletion = false
  @State private var name = ""
  @State private var selection: Set<String>?

  var body: some View {
    if let playlist = library.playlists.playlist(id) {
      let remote = playlist.songs.filter(\.isRemote)
      List {
        VStack(spacing: 12) {
          if !playlist.summary.isEmpty {
            Text(playlist.summary).foregroundStyle(.secondary).multilineTextAlignment(.center)
          }
          if !remote.isEmpty {
            DownloadButton(title: "Download playlist", downloads: library.downloads, songs: remote)
          }
        }
        .frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
        if playlist.songs.isEmpty {
          Text("Add songs from their … menu in the library.").foregroundStyle(.secondary)
            .listRowBackground(Color.clear)
        } else {
          SongList(
            library: library, songs: playlist.songs, selection: $selection, play: play,
            removeFromPlaylist: { library.playlists.remove($0, from: id) })
        }
      }
      .listStyle(.plain).scrollContentBackground(.hidden).background(Backdrop())
      .navigationTitle(playlist.name)
      .screenSongs(library) { library.playlists.playlist(id)?.songs ?? [] }
      .selectionLayout(isSelecting: selection != nil, library: library)
      .toolbar {
        SelectionToolbar(selection: $selection, library: library) { chosen in
          playlist.songs.filter { chosen.contains($0.id) }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu("Playlist options", systemImage: "ellipsis") {
            Button("Rename", systemImage: "pencil") {
              name = playlist.name
              isRenaming = true
            }
            Button("Delete playlist", systemImage: "trash", role: .destructive) {
              confirmDeletion = true
            }
          }
        }
      }
      .alert("Rename playlist", isPresented: $isRenaming) {
        TextField("Name", text: $name)
        Button("Save") { library.playlists.rename(id, to: name) }
        Button("Cancel", role: .cancel) {}
      }
      .confirmationDialog(
        "Delete this playlist? Your songs stay in the library.", isPresented: $confirmDeletion,
        titleVisibility: .visible
      ) {
        Button("Delete playlist", role: .destructive) {
          dismiss()
          library.playlists.delete(id)
        }
      }
    }
  }
}

struct AddToPlaylistMenu: View {
  let store: PlaylistStore
  let songs: [Song]
  var onAdd: () -> Void = {}

  var body: some View {
    Menu("Add to playlist", systemImage: "text.badge.plus") {
      Button("New playlist", systemImage: "plus") {
        store.create(name: String(localized: "New playlist"), songs: songs)
        onAdd()
      }
      ForEach(store.playlists) { playlist in
        Button(playlist.name) {
          store.add(songs, to: playlist.id)
          onAdd()
        }
      }
    }
  }
}

struct GeminiSettings: View {
  let store: PlaylistStore
  @State private var key = ""
  @State private var problem: String?
  @State private var checking: Task<Void, Never>?

  var body: some View {
    Section {
      if store.hasGeminiKey {
        Label("Key saved", systemImage: "checkmark.circle")
        Button("Remove key", role: .destructive) {
          do { try store.forgetGeminiKey() } catch { problem = error.localizedDescription }
        }
      } else {
        SecureField("Gemini API key", text: $key).textInputAutocapitalization(.never)
          .autocorrectionDisabled().frame(minHeight: 44).disabled(checking != nil)
        if checking != nil {
          ProgressView("Checking key…")
        } else {
          Button("Save key", action: save).disabled(key.isEmpty)
        }
        if let url = URL(string: "https://aistudio.google.com/apikey") {
          Link("Get a key from Google AI Studio", destination: url)
        }
      }
      if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
    } header: {
      Text("Gemini playlists")
    } footer: {
      Text(
        "Your key stays in the iOS Keychain. When you create a playlist, Cadence sends the names of your songs, artists, albums and genres to Google. Usage may be billed to your key."
      )
    }
    .onDisappear { checking?.cancel() }
  }

  private func save() {
    problem = nil
    checking = Task {
      defer { checking = nil }
      do {
        try await store.saveGeminiKey(key)
        key = ""
      } catch {
        if !Task.isCancelled { problem = error.localizedDescription }
      }
    }
  }
}
