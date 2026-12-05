# Kindle Music Player for KOReader

Listen while you read. A music player for Kindle and other KOReader e-readers, built for e-ink: MP3, AAC/M4A and internet radio, a mini player that never covers your book, and controls on the lock screen. On the Kindle Touch, a small background engine keeps the music going after you leave KOReader and lets KUAL control the same session.

<p align="center">
  <img src="docs/screenshots/player.png" width="200" alt="Player screen with cover art, progress bar, transport controls and volume">
  <img src="docs/screenshots/reading.png" width="200" alt="A book page with the mini player in its own band above the status bar">
  <img src="docs/screenshots/lock-screen.png" width="200" alt="Kindle lock screen with a compact music player card over the sleep screen image">
  <img src="docs/screenshots/library.png" width="200" alt="Library list with titles, artists and links to radio and Audius">
</p>

<sub>Screenshots from a Kindle Touch (600 × 800). The demo covers were drawn for this README.</sub>

## Features

- **Opens instantly.** Tap a song in the file browser and the player is on screen right away. Audio starts a moment later, so a slow first start of the audio pipeline never leaves you staring at the old screen.
- **Never covers your book.** While you read, the mini player sits in its own band above the status bar. The page is laid out around it, so no line is ever hidden. Tap the title to open the player, or use play/pause and next directly.
- **MP3, AAC, M4A and M4B.** Also WAV. The Kindle Touch's decoder only takes raw AAC, so M4A and M4B audiobooks are unpacked on the fly in pure Lua, seeking included.
- **Playlists.** Open an M3U or M3U8 file, or pick it in the library. Relative paths, `#EXTINF` titles and radio stream addresses all work.
- **Tags and cover art.** Title, artist and album come from ID3v2.3/2.4 and iTunes (MP4) tags, with the embedded cover shown in the player. Files without tags show their file name.
- **Lock screen controls.** Lock the device while music plays and a compact player card sits at the bottom of your sleep screen, your own photo included: song, progress bar (tap to seek), play/pause, previous/next, shuffle, repeat and volume (Kindle Touch). Paused, the card stays usable for five minutes, then the Kindle sleeps.
- **All the basics, done properly.** Tap the progress bar to seek (paused songs stay paused), previous/next, shuffle, repeat (all or one), volume, and a sleep timer (15, 30 or 60 minutes) that shows the minutes left.
- **Internet radio.** Built-in stations, a worldwide station search through [Radio Browser](https://www.radio-browser.info/), and stations added by stream URL. Saved stations show up in KUAL too.
- **Audius.** Search and stream freely available tracks from [Audius](https://audius.co/).
- **Picks up where you left off.** The queue, the track and the second are saved, and survive a restart of KOReader or of the device.
- **Gesture actions.** Assign *Music: play / pause*, *Music: next track* or *Music: open player* to any tap, swipe or button in KOReader's gesture manager.
- **Kind to e-ink.** Only the parts of the screen that change are refreshed. Nothing redraws while nothing changes.

### Kindle Touch extras

- **Keeps playing outside KOReader.** Playback runs in a small background engine. Close KOReader, switch to the Kindle's own reader, and the music continues.
- **KUAL menu.** Play/pause, previous, next, volume and stop, plus your track list and radio stations, from KUAL. KOReader and KUAL show and control the same session.
- **Sleeps safely.** When the Kindle goes to sleep with the music paused, the player first closes the sound card and remembers the position. The next song then never fails with a busy audio device.

## Compatibility

| Part | Works on |
|---|---|
| KOReader plugin | Devices with GStreamer (1.0 or 0.10) and audio output. Tested on the Kindle Touch and on Linux desktops. Kobo, Android and Kindles without audio hardware (Kindle 4, Paperwhite 1–3) cannot play sound. Newer Kindles with Bluetooth audio are untested. |
| Lock screen, HTTPS radio | Kindle Touch |
| Background engine and KUAL menu | Kindle Touch (K5) |

Formats: MP3, AAC, M4A, M4B and WAV, plus M3U/M3U8 playlists. Playback uses the device's own decoders. Tested with KOReader 2026.07.

## Install

### Kindle Touch (everything)

1. Download `musicplayer-kindle-touch.zip` from the [latest release](../../releases/latest).
2. Connect the Kindle over USB and unzip the archive into the root of its drive. This adds `koreader/plugins/musicplayer.koplugin/` and `extensions/musicplayer/`.
3. Put your music in the `music` folder at the root of the drive (`/mnt/us/music`).
4. Restart KOReader. For the KUAL menu, [KUAL](https://www.mobileread.com/forums/showthread.php?t=203326) must be installed.

### Any other KOReader device

Copy the repository folder to `koreader/plugins/musicplayer.koplugin/` and restart KOReader. The Kindle-only parts switch themselves off on other devices.

## Use

- **Play a song:** tap it in the file browser. The rest of the folder becomes the queue.
- **Play a playlist:** tap an `.m3u` file, or pick it (☰) in the library. Playlists in `/mnt/us/music` are listed there.
- **Open the player:** tap the disc in the file browser, the title in the mini player while reading, or go to **Tools → Music player**.
- **Library:** the ≡ button in the player lists the current folder and leads to the music folder, your playlists, internet radio and Audius.
- **Settings** (in **Tools → Music player**): show or hide the mini player, and turn the lock screen controls on or off.
- **KUAL:** open **Music player**. **Tracks** lists `/mnt/us/music` and **Radio** your stations. After adding files, choose **Refresh lists**.

## Build the Kindle package

The package bundles LuaJIT, a JSON reader and CA certificates from an official KOReader release for the Kindle Touch (the `kindle` build):

```sh
python3 kindle/package.py koreader-kindle-v2026.07.1.zip musicplayer-kindle-touch.zip
```

## How it works

- `audio.lua` drives GStreamer through LuaJIT's FFI. It works with both GStreamer 1.0 and 0.10.
- `main.lua` is the KOReader side: player, library, mini player, lock screen and gesture actions.
- `tags.lua` reads ID3 and MP4 tags and cover art in pure Lua, so KOReader and the KUAL menu share it.
- `mp4.lua` parses M4A/M4B files; `mp4adts.lua` streams their AAC frames as ADTS into the decoder through a pipe.
- `playlist.lua` reads M3U and M3U8 playlists.
- `kindle/engine.lua` is the background engine on the Kindle Touch. KOReader and KUAL send it commands and read its state through small files in `/tmp/musicplayer-k5`.

## Troubleshooting

- **"The sound card is still held by an earlier track."** Another program still holds the audio device. Restart KOReader.
- **Logs on the Kindle Touch:** `/tmp/musicplayer-k5/engine.log` and `/tmp/musicplayer-k5/state` for the engine, and `koreader/crash.log` for the plugin.

## Known limitations

- No FLAC or Ogg Vorbis: the Kindle Touch has no decoder for them.
- The length of variable-bitrate MP3s is an estimate.
- ID3v1 tags and cover art in WAV files are not read.
- Seeking works in local files only. Live radio has no position.
- Audius may ask for a free API key from [audius.co/api](https://audius.co/api).

## License

[AGPL-3.0](LICENSE), the same license as KOReader. The Kindle package also contains LuaJIT, dkjson and the CA bundle taken from a KOReader release. Their notices are in `kindle/NOTICE`, and KOReader's license is included in the package as `COPYING.koreader`.
