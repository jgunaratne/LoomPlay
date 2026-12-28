import Foundation
import Observation
import UIKit

struct Playlist: Identifiable, Codable, Equatable, Sendable {
  var id = UUID()
  var name: String
  var summary = ""
  /// Complete songs, so a playlist opens offline and before the library has loaded.
  var songs: [Song]
}

@MainActor @Observable
final class PlaylistStore {
  private(set) var playlists: [Playlist] = []
  private(set) var isCreating = false
  /// Playlists that Gemini finished while the user was looking at something else.
  private(set) var unseenCount = 0
  var isOnScreen = false {
    didSet { if isOnScreen { unseenCount = 0 } }
  }
  private(set) var problem: String?
  private(set) var hasGeminiKey = false
  @ObservationIgnored private let file: URL
  @ObservationIgnored private var creation: Task<Void, Never>?

  init(file: URL = URL.applicationSupportDirectory.appending(path: "playlists.json")) {
    self.file = file
  }

  func open() {
    hasGeminiKey = GeminiClient.saved() != nil
    if let data = try? Data(contentsOf: file),
      let saved = try? JSONDecoder().decode([Playlist].self, from: data)
    {
      playlists = saved
    }
  }

  func playlist(_ id: Playlist.ID) -> Playlist? { playlists.first { $0.id == id } }

  // MARK: Editing

  @discardableResult func create(name: String, summary: String = "", songs: [Song]) -> Playlist {
    let playlist = Playlist(name: name, summary: summary, songs: songs)
    playlists.insert(playlist, at: 0)
    save()
    return playlist
  }

  func add(_ songs: [Song], to id: Playlist.ID) {
    change(id) { playlist in
      let present = Set(playlist.songs.map(\.id))
      playlist.songs += songs.filter { !present.contains($0.id) }
    }
  }

  func remove(_ song: Song, from id: Playlist.ID) {
    change(id) { $0.songs.removeAll { $0.id == song.id } }
  }

  func rename(_ id: Playlist.ID, to name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !name.isEmpty { change(id) { $0.name = name } }
  }

  func delete(_ id: Playlist.ID) {
    playlists.removeAll { $0.id == id }
    save()
  }

  private func change(_ id: Playlist.ID, _ edit: (inout Playlist) -> Void) {
    guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
    edit(&playlists[index])
    save()
  }

  private func save() {
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(playlists).write(to: file, options: .atomic)
    } catch {
      problem = String(localized: "Can’t save your playlists. Check your free space.")
    }
  }

  // MARK: Gemini

  func saveGeminiKey(_ key: String) async throws {
    let client = try GeminiClient(key: key)
    try await client.check()
    try Task.checkCancellation()
    try GeminiClient.keychain.save(Data(client.key.utf8))
    hasGeminiKey = true
    problem = nil
  }

  func forgetGeminiKey() throws {
    cancelCreation()
    try GeminiClient.keychain.delete()
    hasGeminiKey = false
  }

  func createWithGemini(describing wish: String, from songs: [Song]) {
    guard !isCreating, let client = GeminiClient.saved() else { return }
    isCreating = true
    problem = nil
    // Asks iOS for extra time if the user leaves the app. It's limited, unless music is playing.
    let extraTime = UIApplication.shared.beginBackgroundTask(withName: "Gemini playlist")
    creation = Task {
      defer { UIApplication.shared.endBackgroundTask(extraTime) }
      do {
        let drafts = try await Self.retryingOnce {
          try await client.makePlaylists(describing: wish, from: songs)
        }
        try Task.checkCancellation()
        for draft in drafts.reversed() {
          create(name: draft.name, summary: draft.summary, songs: draft.songs)
        }
        if !isOnScreen { unseenCount += drafts.count }
      } catch {
        if !Task.isCancelled { problem = error.localizedDescription }
      }
      if !Task.isCancelled { isCreating = false }
    }
  }

  /// iOS drops the connection when it suspends the app, which only shows once the app is back.
  nonisolated static func retryingOnce<Value: Sendable>(
    _ work: @Sendable () async throws -> Value
  ) async throws -> Value {
    do {
      return try await work()
    } catch let error as URLError
      where [.networkConnectionLost, .timedOut, .notConnectedToInternet].contains(error.code)
    {
      try Task.checkCancellation()
      try await Task.sleep(for: .seconds(1))
      return try await work()
    }
  }

  func cancelCreation() {
    creation?.cancel()
    isCreating = false
  }
}
