import SwiftUI

struct Cover: View {
  let image: UIImage?

  var body: some View {
    Color.clear.aspectRatio(1, contentMode: .fit)
      .overlay {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          Image("Sleeve").resizable().scaledToFill()
        }
      }
      .clipped().accessibilityHidden(true)
  }
}

struct SongRow: View {
  let song: Song
  let client: PlexClient?
  let selected: Bool
  var isInAlbum = false
  @State private var thumbnail: UIImage?
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    HStack(spacing: 12) {
      if isInAlbum {
        if let track = song.track {
          Text(track, format: .number).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            .frame(minWidth: 24, alignment: .trailing)
        }
      } else if !textSize.isAccessibilitySize {
        Cover(image: thumbnail).frame(width: 52, height: 52).clipShape(
          RoundedRectangle(cornerRadius: 8))
      }
      VStack(alignment: .leading, spacing: 4) {
        // Never shorten the name here. It's how people recognize the song.
        Text(song.title).font(.headline).fixedSize(horizontal: false, vertical: true)
        let credit = [song.artist, isInAlbum ? "" : song.album].filter { !$0.isEmpty }
        if !credit.isEmpty {
          Text(credit.joined(separator: " · "))
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(
              textSize.isAccessibilitySize ? nil : 2)
        }
        HStack(spacing: 8) {
          if song.duration > 0 { Text(clockTime(song.duration)).monospacedDigit() }
          Text(song.format.rawValue.uppercased()).bold().foregroundStyle(Color.brand)
        }.font(.caption).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
      if selected {
        Image(systemName: "waveform").foregroundStyle(Color.brand).accessibilityHidden(true)
      }
    }
    .frame(minHeight: 52).contentShape(Rectangle())
    .accessibilityElement(children: .combine).accessibilityAddTraits(selected ? .isSelected : [])
    .task(id: song.id) {
      guard !isInAlbum else { return }
      let image = await Artwork.shared.image(for: song, client: client, large: false)
      if !Task.isCancelled { thumbnail = image }
    }
  }
}

private struct TransportButton: View {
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
