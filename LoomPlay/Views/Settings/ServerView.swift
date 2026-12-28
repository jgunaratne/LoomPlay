import SwiftUI

struct ServerView: View {
  let library: MusicLibrary
  let onConnect: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @State private var address = ""
  @State private var token = ""
  @State private var issue: String?
  @State private var connecting: Task<Void, Never>?
  @State private var signingIn: Task<Void, Never>?
  @State private var confirmForget = false
  @AccessibilityFocusState private var errorFocused: Bool

  var body: some View {
    NavigationStack {
      Form {
        if let client = library.client {
          Section("Saved server") {
            Label(client.server.baseURL.absoluteString, systemImage: "server.rack")
            Button("Refresh library", systemImage: "arrow.clockwise") {
              library.refresh()
              dismiss()
            }
            if !library.leftOut.isEmpty {
              let count = library.leftOut.values.reduce(0, +)
              let formats = library.leftOut.keys.sorted().formatted(.list(type: .and))
              Text("Songs not shown because of their format: \(count) (\(formats))").font(.callout)
                .foregroundStyle(.secondary)
            }
            Button("Forget server", role: .destructive) { confirmForget = true }
          }.disabled(connecting != nil)
        }
        if library.client != nil || !library.downloads.items.isEmpty {
          DownloadSettings(downloads: library.downloads)
        }
        GeminiSettings(store: library.playlists)
        Section {
          VStack(alignment: .leading, spacing: 8) {
            Text("Server URL").font(.headline)
            TextField(
              "Server URL", text: $address, prompt: Text(verbatim: "http://192.168.1.20:32400")
            )
            .keyboardType(.URL).frame(minHeight: 44)
          }
          VStack(alignment: .leading, spacing: 8) {
            Text("Plex token").font(.headline)
            SecureField(
              "Plex token", text: $token, prompt: Text("Optional if your server allows it")
            )
            .frame(minHeight: 44)
          }
          if signingIn != nil {
            HStack {
              ProgressView("Waiting for Plex sign-in…")
              Spacer()
              Button("Cancel") { signingIn?.cancel() }
            }
          } else {
            Button(
              "Sign in with Plex to get token", systemImage: "person.badge.key", action: signIn)
          }
        } header: {
          if library.client == nil { Text("Home server") } else { Text("Replace connection") }
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text(
              "Use the address of your Plex Media Server, not app.plex.tv. LoomPlay saves this connection in the iOS Keychain."
            )
            if address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(
              "http://")
            {
              Label(
                "HTTP sends music and tokens without encryption. Only use it on trusted home Wi-Fi. Prefer HTTPS.",
                systemImage: "exclamationmark.shield")
            }
          }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(connecting != nil)
        Section {
          DisclosureGroup("Help connecting") {
            Text(
              "On your home Wi-Fi, enter the address of the computer running Plex, including its port. For example: http://music.local:32400"
            )
            Text(
              "If Plex denies access, enter a Plex token, not your password. Keep the token private."
            )
            if let url = URL(
              string:
                "https://support.plex.tv/articles/204059436-finding-an-authentication-token-x-plex-token/"
            ) {
              Link("Plex guide to authentication tokens", destination: url)
            }
          }
        }
        Section {
          if let issue {
            Label(issue, systemImage: "exclamationmark.triangle")
              .accessibilityFocused($errorFocused)
          }
          if connecting != nil {
            ProgressView("Checking server…")
          } else {
            Button("Connect to Plex", action: connect)
              .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
      .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            connecting?.cancel()
            signingIn?.cancel()
            dismiss()
          }
        }
      }
      .onAppear { address = library.client?.server.baseURL.absoluteString ?? "" }
      .onDisappear {
        connecting?.cancel()
        signingIn?.cancel()
      }
      .onChange(of: issue) { _, newValue in errorFocused = newValue != nil }
      .confirmationDialog(
        "Forget this server and delete its saved token?",
        isPresented: $confirmForget, titleVisibility: .visible
      ) {
        Button("Forget server", role: .destructive) {
          do {
            try library.disconnect()
            onConnect()
            dismiss()
          } catch { issue = error.localizedDescription }
        }
      }
    }
  }

  private func connect() {
    issue = nil
    connecting = Task {
      defer { connecting = nil }
      do {
        try await library.connect(address: address, token: token)
        token = ""
        onConnect()
        dismiss()
      } catch {
        if !Task.isCancelled { issue = error.localizedDescription }
      }
    }
  }

  private func signIn() {
    issue = nil
    let clientID = library.client?.server.clientID ?? UUID()
    signingIn = Task {
      defer { signingIn = nil }
      do {
        let pin = try await PlexAuth.requestPin(clientID: clientID)
        guard let url = PlexAuth.authURL(clientID: clientID, code: pin.code) else {
          throw PlexError.address
        }
        openURL(url)
        let received = try await PlexAuth.pollToken(
          pinID: pin.id, code: pin.code, clientID: clientID)
        token = received
        if !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          connect()
        }
      } catch {
        if !Task.isCancelled { issue = error.localizedDescription }
      }
    }
  }
}

/// Settings shown with the Plex connection.
struct DownloadSettings: View {
  let downloads: Downloads
  @State private var confirmRemoval = false

  var body: some View {
    Section {
      Toggle(
        "Save songs as I play them",
        isOn: Binding(
          get: { downloads.savesWhilePlaying }, set: { downloads.savesWhilePlaying = $0 }))
      Toggle(
        "Download over cellular",
        isOn: Binding(get: { downloads.usesCellular }, set: { downloads.usesCellular = $0 }))
      if !downloads.items.isEmpty {
        LabeledContent("Storage used") {
          Text(downloads.storageUsed(), format: .byteCount(style: .file))
        }
        Button("Remove all downloads", role: .destructive) { confirmRemoval = true }
          .confirmationDialog(
            "Remove all downloaded music from this device?", isPresented: $confirmRemoval,
            titleVisibility: .visible
          ) {
            Button("Remove all downloads", role: .destructive) { downloads.removeAll() }
          }
      }
    } header: {
      Text("Downloads")
    } footer: {
      Text(
        "Songs you stream are kept for offline listening. Saving pauses when your iPhone has less than 2 GB free."
      )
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
        "Your key stays in the iOS Keychain. When you create a playlist, LoomPlay sends the names of your songs, artists, albums and genres to Google. Usage may be billed to your key."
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
