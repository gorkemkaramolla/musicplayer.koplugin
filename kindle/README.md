# Kindle Touch engine and KUAL extension

These files become `extensions/musicplayer/` in the Kindle package. See the [main README](../README.md) for installing and using them.

| File | Role |
|---|---|
| `engine.lua` | Background player. Owns the GStreamer pipeline, the queue, volume, repeat and the sleep timer. Exits when nothing plays and no command is waiting. |
| `control.lua` | Entry point for KUAL. Rewrites `menu.json` from `/mnt/us/music` and the saved stations, then sends one command. |
| `ipc.lua` | Commands and state as files in `/tmp/musicplayer-k5`, guarded with `flock`. |
| `process.lua` | Starts the engine in the background. |
| `run.sh` | Picks a LuaJIT and runs `control.lua`, or the engine with `worker`. |
| `package.py` | Builds the installation ZIP from an official KOReader Kindle release. |

## State

- `/tmp/musicplayer-k5/state`: status, track, position, volume, repeat, sleep timer.
- `/tmp/musicplayer-k5/queue`: the current queue.
- `/tmp/musicplayer-k5/engine.log`: engine errors.
- `extensions/musicplayer/data/session`: queue, track, second, volume and repeat on flash. After a reboot, the engine starts from here.

KOReader connects to the engine when `extensions/musicplayer/` exists on a Kindle Touch. Otherwise the plugin plays in its own process.

## Sleep

While the music plays on the lock screen, the engine renews `deferSuspend` every 30 seconds. When the music is paused and the screen saver starts, the engine closes the pipeline and keeps the position. A paused pipeline that sleeps with the device cannot release the sound card afterwards.
