# LoomPlay

A music player for iPhone and iPad, with CarPlay screens. It plays MP3, FLAC, M4A, MP4, OGG and WAV
from your Plex server or from files on the device. It's written in SwiftUI and needs no packages or
other downloads to build.

## What you need

- A Mac with Xcode 26 or later
- iOS 26.1 or later, on a simulator or an iPhone

## Run it in the simulator

1. Open `LoomPlay.xcodeproj`.
2. Choose the **LoomPlay** scheme and an iPhone simulator.
3. Press **⌘R** to run, or **⌘U** to run the tests.

From Terminal, use the name of a simulator you have (`xcrun simctl list devices available`):

```bash
xcodebuild -project LoomPlay.xcodeproj -scheme LoomPlay \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

The tests use short sample tones and a stand-in Plex server, so they don't need yours.

## Run it on your iPhone

1. Copy the example settings:

   ```bash
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```

2. In `Config/Local.xcconfig`, enter your Apple team ID and an app ID of your own. Git ignores this
   file.
3. In Xcode, sign in under **Settings > Accounts**.
4. Connect and unlock the iPhone, choose it as the destination and press **⌘R**. The first time, turn
   on **Developer Mode** in the phone's Settings if iOS asks.

With a free Apple account, the app stops opening after 7 days until you run it from Xcode again.

## CarPlay

On a real iPhone, CarPlay needs Apple's CarPlay audio entitlement, which you
[request from Apple](https://developer.apple.com/carplay/). Without it, the app works on the phone but
doesn't appear in the car. Once your provisioning profile includes it, add this line to
`Config/Local.xcconfig`:

```
CODE_SIGN_ENTITLEMENTS = Config/CarPlay.entitlements
```

## Project layout

```text
LoomPlay/
├── App/            # LoomPlayApp, RootView, Info.plist
├── Models/         # Song, SongDetails, Album, Artist, Genre, PlayQueue
├── Library/        # MusicLibrary, LocalMusic, Downloads, PlaylistStore
├── Networking/     # PlexServer, PlexClient, PlexStream, StreamRecorder, Connection, Artwork, Gemini, Keychain
├── Audio/          # Player, OggVorbis, VorbisDecoder (pure-Swift Vorbis I decoder)
├── CarPlay/        # CarPlayScene
├── Views/
│   ├── Components/ # Style, BottomBar, CoverView, SelectionControls, DownloadControls
│   ├── Library/    # LibraryView, AlbumViews, ArtistViews, GenreViews
│   ├── Player/     # MiniPlayer, NowPlayingView
│   ├── Playlists/  # PlaylistViews
│   ├── Downloads/  # DownloadsView
│   └── Settings/   # ServerView (Plex, Downloads, Gemini settings)
└── Resources/      # Assets.xcassets, AppIcon.icon, Localizable.xcstrings

LoomPlayTests/
├── Support/        # PlexFixture and audio test fixtures
├── PlexClientTests.swift
├── PlayerTests.swift
├── OggVorbisTests.swift
├── LibraryGroupingTests.swift
├── DownloadsAndPlaylistsTests.swift
└── CarPlayTests.swift
```

## Privacy

Your Plex token and Gemini key are kept in the iOS Keychain. LoomPlay allows plain HTTP so that it can
reach home servers. HTTP isn't encrypted, so use HTTPS when you connect from outside your home.
