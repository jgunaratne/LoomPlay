import SwiftUI

struct TransportButton: View {
  let player: Player
  var large = false

  private var symbol: String {
    if player.failure != nil { return "arrow.clockwise" }
    return player.isPlaying ? "pause.fill" : "play.fill"
  }

  private var label: LocalizedStringKey {
    if player.failure != nil { return "Retry" }
    return player.isPlaying ? "Pause" : "Play"
  }

  var body: some View {
    if large {
      Button {
        player.toggle()
      } label: {
        Image(systemName: symbol).font(.largeTitle).foregroundStyle(.white)
          .frame(width: 84, height: 84).background(LinearGradient.sunset, in: Circle())
          .glassEffect(.clear.interactive(), in: Circle())
      }.buttonStyle(.plain).accessibilityLabel(label)
    } else {
      Button {
        player.toggle()
      } label: {
        Image(systemName: symbol).font(.title3).frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }.buttonStyle(.plain).foregroundStyle(Color.brand).accessibilityLabel(label)
    }
  }
}

/// Sits above the bottom bar, on glass.
struct MiniPlayer: View {
  let player: Player
  let song: Song
  let expand: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      Button(action: expand) {
        HStack(spacing: 10) {
          Cover(image: player.artwork).frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8))
          VStack(alignment: .leading, spacing: 0) {
            Text(song.title).font(.subheadline.bold())
            if player.failure != nil {
              Text("Playback failed").font(.caption)
            } else if player.isWaiting {
              Text("Loading…").font(.caption)
            } else if !song.artist.isEmpty {
              Text(song.artist).font(.caption).foregroundStyle(.secondary)
            }
          }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityHint("Opens Now Playing")
      TransportButton(player: player)
      Button {
        player.next()
      } label: {
        Image(systemName: "forward.end.fill").frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityLabel("Next song").disabled(!player.queue.hasNext)
    }.padding(.horizontal, 12)
  }
}
