import SwiftUI

struct RootView: View {
  let library: MusicLibrary
  @State private var page = Page.library
  @State private var showPlayer = false
  @State private var showSettings = false
  @State private var barHeight: CGFloat = 0
  /// Changes when the current page's button is tapped, to return to that page's first screen.
  @State private var homeTaps: [Page: Int] = [:]

  var body: some View {
    TabView(selection: $page) {
      Tab(value: Page.library) {
        LibraryView(library: library, homeTaps: homeTaps[.library] ?? 0, play: play) {
          showSettings = true
        }
        .aboveBottomBar(height: library.isSelecting ? 0 : barHeight)
      }
      Tab(value: Page.playlists) {
        PlaylistsView(library: library, homeTaps: homeTaps[.playlists] ?? 0, play: play) {
          showSettings = true
        }
        .aboveBottomBar(height: library.isSelecting ? 0 : barHeight)
        .onAppear { library.playlists.isOnScreen = true }
        .onDisappear { library.playlists.isOnScreen = false }
      }
      Tab(value: Page.downloads) {
        NavigationStack { DownloadsView(library: library, play: play) }
          .aboveBottomBar(height: barHeight)
      }
    }
    .overlay {
      if !library.isSelecting {
        VStack(spacing: 0) {
          Spacer(minLength: 0)
          bottomControls
        }.ignoresSafeArea(.keyboard, edges: .bottom)
      }
    }
    .sheet(isPresented: $showPlayer) { NowPlaying(library: library) }
    .sheet(isPresented: $showSettings) { ServerView(library: library) {} }
  }

  private var bottomControls: some View {
    VStack(spacing: 8) {
      if let song = library.player.current {
        MiniPlayer(player: library.player, song: song) { showPlayer = true }
          .frame(minHeight: 48).glassEffect(.regular, in: Capsule())
      }
      BottomBar(library: library, page: $page) { homeTaps[page, default: 0] += 1 }
    }
    .frame(maxWidth: 560).padding(.horizontal, 16).padding(.top, 8)
    .frame(maxWidth: .infinity)
    .background {
      // Fades the list out behind the controls, so their labels stay readable.
      LinearGradient(
        stops: [.init(color: .paper.opacity(0), location: 0), .init(color: .paper, location: 0.8)],
        startPoint: .top, endPoint: .bottom
      ).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      barHeight = $0
    }
  }

  private func play(_ songs: [Song], startingAt song: Song) {
    library.player.play(songs, startingAt: song, client: library.client)
    showPlayer = true
  }
}

extension View {
  /// Hides the system's tab bar and keeps the end of each list clear of our own.
  fileprivate func aboveBottomBar(height: CGFloat) -> some View {
    safeAreaInset(edge: .bottom, spacing: 0) {
      Color.clear.frame(height: height).allowsHitTesting(false)
    }.toolbarVisibility(.hidden, for: .tabBar)
  }
}
