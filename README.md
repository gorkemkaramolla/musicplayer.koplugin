# Kindle Music Player for KOReader

A music player for KOReader, made for listening while you read. Works offline with your own files, and can stream internet radio.

<p align="center">
  <img src="docs/screenshots/player.png" width="200" alt="Player screen with cover art, progress bar and controls">
  <img src="docs/screenshots/reading.png" width="200" alt="Book page with the mini player above the status bar">
  <img src="docs/screenshots/lock-screen.png" width="200" alt="Kindle lock screen with a small music player card">
  <img src="docs/screenshots/library.png" width="200" alt="Library with songs, a playlist and radio">
</p>

## Features

- MP3, AAC, M4A, M4B and WAV, plus M3U playlists
- Cover art and tags
- A mini player while you read that never covers the text
- Controls on the lock screen (Kindle Touch)
- Shuffle, repeat, sleep timer, tap-to-seek
- Internet radio and Audius
- Keeps playing outside KOReader, with a KUAL menu (Kindle Touch)
- Remembers where you left off

## Install

**Kindle Touch:** download `musicplayer-kindle-touch.zip` from [Releases](../../releases/latest), unzip it into the root of the Kindle's drive, put your music in `music/`, and restart KOReader.

**Other devices:** copy this folder to `koreader/plugins/musicplayer.koplugin/`. Needs GStreamer and a sound output, so Kobo and Kindles without audio won't work.

## Use

Tap a song or an `.m3u` file in the file browser. The player is also under **Tools → Music player**.

## Notes

- No FLAC or Ogg: the Kindle Touch can't decode them.
- Length of VBR MP3s is approximate.
- Logs: `koreader/crash.log`, and `/tmp/musicplayer-k5/` for the Kindle engine.

To build the Kindle package: `python3 kindle/package.py <koreader-kindle-release.zip> musicplayer-kindle-touch.zip`

## License

[AGPL-3.0](LICENSE), same as KOReader. The Kindle package bundles LuaJIT and dkjson from KOReader; see `kindle/NOTICE`.
