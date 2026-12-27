# Cadence

A music player for iPhone and iPad, with CarPlay screens. It plays MP3, FLAC, M4A, MP4, OGG and WAV
from your Plex server or from files on the device. It's written in SwiftUI and needs no packages or
other downloads to build.

## What you need

- A Mac with Xcode 26 or later
- iOS 26.1 or later, on a simulator or an iPhone

## Run it in the simulator

1. Open `Cadence.xcodeproj`.
2. Choose the **Cadence** scheme and an iPhone simulator.
3. Press **⌘R** to run, or **⌘U** to run the tests.

From Terminal, use the name of a simulator you have (`xcrun simctl list devices available`):

```bash
xcodebuild -project Cadence.xcodeproj -scheme Cadence \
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

## Where things are

| Files | What they do |
| --- | --- |
| `CadenceApp`, `BottomBar`, `NowPlaying` | Main screens and playback controls |
| `Albums`, `Artists`, `Genres`, `SongDetails` | Grouping, and filling in missing song details |
| `MusicLibrary`, `LocalMusic`, `Downloads` | The library, imported files and downloads |
| `PlexServer`, `PlexClient`, `PlexStream`, `StreamRecorder` | Connecting, streaming and saving while playing |
| `Player` | Playback, queue and lock screen controls |
| `OggVorbis`, `VorbisDecoder` | Playing OGG Vorbis files, which iOS can't play itself |
| `PlaylistStore`, `PlaylistViews`, `Gemini` | Playlists, including ones made by Gemini |
| `CarPlayScene` | CarPlay screens |

## Privacy

Your Plex token and Gemini key are kept in the iOS Keychain. Cadence allows plain HTTP so that it can
reach home servers. HTTP isn't encrypted, so use HTTPS when you connect from outside your home.
