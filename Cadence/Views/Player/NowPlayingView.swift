import SwiftUI

private struct SkipButton: View {
  let symbol: String
  let label: LocalizedStringKey
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.title2).frame(width: 60, height: 60)
        .contentShape(Circle()).glassEffect(.regular.interactive(), in: Circle())
    }.buttonStyle(.plain).accessibilityLabel(label)
  }
}

struct NowPlaying: View {
  let library: MusicLibrary
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  private var player: Player { library.player }

  var body: some View {
    NavigationStack {
      Group {
        if let song = player.current {
          // Long names take room from the cover. If that isn't enough, only this part scrolls.
          VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
              details(of: song, coverSize: 380)
              details(of: song, coverSize: 300)
              details(of: song, coverSize: 220)
              details(of: song, coverSize: 140)
              ScrollView { details(of: song, coverSize: 140) }.clipped()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls(for: song)
          }
        }
      }
      .background {
        ZStack {
          Backdrop()
          if !reduceTransparency, let artwork = player.artwork {
            Color.clear.overlay {
              Image(uiImage: artwork).resizable().scaledToFill().blur(radius: 60).opacity(0.3)
            }.clipped().ignoresSafeArea().accessibilityHidden(true)
          }
        }
      }
      .navigationTitle("Now Playing").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            player.setShuffled(!player.isShuffled)
          } label: {
            Image(systemName: "shuffle").foregroundStyle(player.isShuffled ? .white : Color.brand)
              .frame(width: 36, height: 36)
              .background { if player.isShuffled { Circle().fill(Color.brandFill) } }
          }
          .accessibilityLabel("Shuffle").accessibilityAddTraits(.isToggle)
          .accessibilityValue(player.isShuffled ? "On" : "Off")
        }
        ToolbarItem(placement: .topBarTrailing) {
          NavigationLink {
            List(player.queue.songs) { song in
              Button {
                player.jump(to: song)
              } label: {
                SongRow(song: song, client: library.client, selected: player.current?.id == song.id)
              }.buttonStyle(.plain)
            }.listStyle(.plain).navigationTitle("Queue")
          } label: {
            Label("Queue", systemImage: "list.bullet")
          }
        }
      }
    }
  }

  private func details(of song: Song, coverSize: CGFloat) -> some View {
    VStack(spacing: 24) {
      Cover(image: player.artwork).frame(maxWidth: coverSize)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.16), radius: 20, y: 10)
      VStack(spacing: 6) {
        Text(song.title).font(.system(.title2, design: .serif, weight: .bold))
          .accessibilityAddTraits(.isHeader)
        if !song.artist.isEmpty { Text(song.artist).font(.headline) }
        if !song.album.isEmpty {
          Text(song.album).font(.subheadline).foregroundStyle(.secondary)
        }
        HStack(spacing: 8) {
          if song.isRemote {
            Label("Plex", systemImage: "server.rack")
          } else {
            Label("On Device", systemImage: "folder")
          }
          Text(verbatim: "·")
          Text(song.format.rawValue.uppercased())
        }.font(.caption.bold()).foregroundStyle(Color.brand)
      }.multilineTextAlignment(.center)
      if let failure = player.failure {
        Label(failure, systemImage: "exclamationmark.triangle").font(.callout)
      }
    }.padding(.horizontal, 24).padding(.vertical, 16).frame(maxWidth: 500)
  }

  /// Always on screen, whatever the length of the song's name.
  private func controls(for song: Song) -> some View {
    VStack(spacing: 16) {
      Scrubber(player: player).id(song.id)
      GlassEffectContainer(spacing: 20) {
        HStack(spacing: 24) {
          SkipButton(symbol: "backward.end.fill", label: "Previous song or restart") {
            player.previous()
          }
          TransportButton(player: player, large: true)
          SkipButton(symbol: "forward.end.fill", label: "Next song") { player.next() }
            .disabled(!player.queue.hasNext).opacity(player.queue.hasNext ? 1 : 0.4)
        }
      }
    }
    .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 16)
    .frame(maxWidth: 500).frame(maxWidth: .infinity)
  }
}

/// Jumps to wherever the bar is touched or dragged. The system slider ignores taps on its track,
/// and loses the drag when the sheet around it starts to move.
private struct Scrubber: View {
  let player: Player
  /// Where the finger is, from 0 to 1.
  @GestureState private var touch: Double?

  private func spokenTime(_ value: Double) -> String {
    Duration.seconds(value.rounded(.down)).formatted(
      .units(allowed: [.hours, .minutes, .seconds], width: .wide))
  }

  var body: some View {
    let maxTime = max(1, player.duration)
    let elapsed = min(touch.map { $0 * maxTime } ?? player.position, maxTime)
    VStack(spacing: 0) {
      GeometryReader { geometry in
        let thumb: CGFloat = touch == nil ? 16 : 26
        let x = geometry.size.width * elapsed / maxTime
        ZStack(alignment: .leading) {
          Capsule().fill(.primary.opacity(0.15)).frame(height: 6)
          Capsule().fill(Color.brand).frame(width: x, height: 6)
          Circle().fill(Color.brand).frame(width: thumb, height: thumb)
            .offset(x: min(max(x - thumb / 2, 0), geometry.size.width - thumb))
        }
        .frame(maxHeight: .infinity).contentShape(Rectangle())
        .highPriorityGesture(
          DragGesture(minimumDistance: 0).updating($touch) { drag, touch, _ in
            touch = min(max(drag.location.x / max(1, geometry.size.width), 0), 1)
          })
      }
      .frame(height: 44)
      // This also runs when iOS takes the gesture away, so a drag always counts.
      .onChange(of: touch) { last, now in
        if let last, now == nil { player.seek(to: last * maxTime) }
      }
      .animation(.snappy(duration: 0.15), value: touch == nil)
      .accessibilityRepresentation {
        Slider(
          value: Binding(get: { elapsed }, set: { player.seek(to: $0) }), in: 0...maxTime, step: 10
        )
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text("\(spokenTime(elapsed)) of \(spokenTime(player.duration))"))
      }
      .disabled(!player.canSeek)
      HStack {
        Text(clockTime(elapsed))
        Spacer()
        // Shown here so that nothing moves when loading starts or ends.
        if player.isWaiting && player.failure == nil {
          Text("Loading…")
          Spacer()
        }
        Text(player.duration > 0 ? clockTime(player.duration) : "–:––")
      }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).accessibilityHidden(true)
    }
  }
}
