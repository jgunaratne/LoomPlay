import SwiftUI

enum Page: CaseIterable {
  case library, playlists, downloads

  var title: LocalizedStringKey {
    switch self {
    case .library: "Library"
    case .playlists: "Playlists"
    case .downloads: "Downloads"
    }
  }

  var symbol: String {
    switch self {
    case .library: "music.note.house"
    case .playlists: "music.note.list"
    case .downloads: "arrow.down.circle"
    }
  }
}

/// Play and Shuffle, then the pages. A system tab bar would briefly select Play and Shuffle as if
/// they were pages, so this draws its own bar where only pages can have the highlight.
struct BottomBar: View {
  let library: MusicLibrary
  @Binding var page: Page
  /// Called when the page that's already showing is tapped again.
  let goHome: () -> Void
  @Namespace private var highlight
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let player = library.player
    HStack(spacing: 0) {
      if !library.local.isEmpty || !library.remote.isEmpty || player.current != nil {
        action(
          player.isPlaying ? "Pause" : "Play",
          symbol: player.isPlaying ? "pause.fill" : "play.fill"
        ) {
          library.togglePlay()
        }
        action("Shuffle", symbol: "shuffle", isOn: player.isShuffled) { library.toggleShuffle() }
          .accessibilityAddTraits(.isToggle)
          .accessibilityValue(player.isShuffled ? "On" : "Off")
        Divider().frame(height: 28).padding(.horizontal, 2)
      }
      ForEach(Page.allCases, id: \.self) { pageButton($0) }
    }
    .padding(4)
    .glassEffect(.regular, in: Capsule())
    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: page)
  }

  private func action(
    _ title: LocalizedStringKey, symbol: String, isOn: Bool = false, run: @escaping () -> Void
  ) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      run()
    } label: {
      BarLabel(title: title, symbol: symbol, isOn: isOn)
    }.buttonStyle(BarButtonStyle())
  }

  private func pageButton(_ choice: Page) -> some View {
    let isCurrent = choice == page
    let count =
      switch choice {
      case .library: 0
      case .playlists: library.playlists.unseenCount
      case .downloads: library.downloads.waitingCount
      }
    return Button {
      if isCurrent { goHome() } else { page = choice }
    } label: {
      BarLabel(
        title: choice.title, symbol: choice.symbol, color: isCurrent ? .brand : .primary,
        count: count
      )
      .background {
        if isCurrent {
          Capsule().fill(.primary.opacity(0.14)).matchedGeometryEffect(id: 0, in: highlight)
        }
      }
    }
    .buttonStyle(BarButtonStyle())
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
    .accessibilityValue(count > 0 ? Text(count, format: .number) : Text(verbatim: ""))
  }
}

private struct BarLabel: View {
  let title: LocalizedStringKey
  let symbol: String
  var color = Color.primary
  var isOn = false
  var count = 0

  var body: some View {
    VStack(spacing: 2) {
      Image(systemName: symbol).font(.system(size: 19, weight: .medium))
        .contentTransition(.symbolEffect(.replace))
        .foregroundStyle(isOn ? .white : color)
        .frame(width: 42, height: 27)
        .background { if isOn { Capsule().fill(LinearGradient.sunset) } }
        .overlay(alignment: .topTrailing) {
          if count > 0 {
            Text(count, format: .number).font(.system(size: 11, weight: .bold))
              .foregroundStyle(.white).padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
              .background(Color.brandFill, in: Capsule()).offset(x: 6, y: -4)
              .accessibilityHidden(true)
          }
        }
      Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        .minimumScaleFactor(0.8).foregroundStyle(color)
    }
    .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
    // The bar can't grow with the text size, so holding an item shows it large instead.
    .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
  }
}

private struct BarButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
  }
}
