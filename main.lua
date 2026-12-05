local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Dispatcher = require("dispatcher")
local DocumentRegistry = require("document/documentregistry")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local InfoMessage = require("ui/widget/infomessage")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Menu = require("ui/widget/menu")
local OverlapGroup = require("ui/widget/overlapgroup")
local ProgressWidget = require("ui/widget/progresswidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local bit = require("bit")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local Screen = Device.screen

local PLUGIN_DIR = debug.getinfo(1, "S").source:sub(2):match("^(.*/)")
local Audio = dofile(PLUGIN_DIR .. "audio.lua")
local Online = dofile(PLUGIN_DIR .. "online.lua")
local Tags = dofile(PLUGIN_DIR .. "tags.lua")
local Mp4 = dofile(PLUGIN_DIR .. "mp4.lua")
local Playlist = dofile(PLUGIN_DIR .. "playlist.lua")
local RenderImage = require("ui/renderimage")
local MUSIC_DIR = Device:isKindle() and "/mnt/us/music"
    or G_reader_settings:readSetting("home_dir") or lfs.currentdir()
local AUDIO_EXT = { mp3 = true, wav = true, m4a = true, m4b = true, aac = true }

local function fileExt(path)
    return (path:match("%.(%w+)$") or ""):lower()
end

local function isAudio(path)
    return AUDIO_EXT[fileExt(path)] == true
end

local function isPlaylist(path)
    local ext = fileExt(path)
    return ext == "m3u" or ext == "m3u8"
end

local function formatTime(seconds)
    seconds = math.max(0, math.floor(seconds))
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function scale(n) return Screen:scaleBySize(n) end

-- Track length in seconds, or nil if unknown.
local MP3_KBPS = {
    v1 = { 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 }, -- MPEG-1 layer III
    v2 = { 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 },     -- MPEG-2/2.5 layer III
}
local function trackDuration(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:seek("set", 0)
    local head = f:read(10) or ""
    if fileExt(path) == "m4a" or fileExt(path) == "m4b" then
        f:close()
        return Mp4.duration(path)
    end
    if fileExt(path) == "wav" then
        -- Find the chunks instead of assuming a 44-byte header: some tools add extra chunks.
        head = head .. (f:read(4086) or "")
        f:close()
        local fmt = head:find("fmt ", 1, true)
        if not fmt or #head < fmt + 19 then return nil end
        local a, b, c, d = head:byte(fmt + 16, fmt + 19) -- byte rate, little endian
        local byte_rate = a + b * 256 + c * 65536 + d * 16777216
        local data = head:find("data", fmt, true)
        local audio_start = data and (data + 7) or 44
        return byte_rate > 0 and (size - audio_start) / byte_rate or nil
    end
    -- shortcut: MP3 length comes from the first frame's bitrate, so VBR files show an approximate time.
    local audio_start = 0
    if #head == 10 and head:sub(1, 3) == "ID3" then -- skip the tag (it can hold album art)
        local s1, s2, s3, s4 = head:byte(7, 10)
        audio_start = 10 + s1 * 2097152 + s2 * 16384 + s3 * 128 + s4
    end
    f:seek("set", audio_start)
    local buf = f:read(8192) or ""
    f:close()
    for i = 1, #buf - 2 do
        local b1, b2, b3 = buf:byte(i, i + 2)
        if b1 == 0xFF and bit.band(b2, 0xE0) == 0xE0 and bit.band(b2, 0x06) == 0x02 then
            local kbps = (bit.band(b2, 0x18) == 0x18 and MP3_KBPS.v1 or MP3_KBPS.v2)[bit.rshift(b3, 4)]
            if kbps then return (size - audio_start) * 8 / (kbps * 1000) end
        end
    end
    return nil
end

local function localTrack(path)
    local name = path:match("([^/]+)$")
    local tags = Tags.read(path)
    return {
        path = path,
        file = name,
        name = tags.title or (name:gsub("%.%w+$", "")),
        artist = tags.artist,
        album = tags.album,
        ext = fileExt(name):upper(),
    }
end

-- Songs of a folder, and with `playlists` its M3U files instead.
local function scanFolder(dir, playlists)
    local found = {}
    if lfs.attributes(dir, "mode") ~= "directory" then return found end
    local wanted = playlists and isPlaylist or isAudio
    for name in lfs.dir(dir) do
        local path = dir .. "/" .. name
        if wanted(name) and name:sub(1, 1) ~= "." and lfs.attributes(path, "mode") == "file" then
            table.insert(found, playlists and { path = path, file = name, name = name:gsub("%.%w+$", "") }
                or localTrack(path))
        end
    end
    -- File order, so numbered album files keep their track order whatever the titles say.
    table.sort(found, function(a, b) return a.file:lower() < b.file:lower() end)
    return found
end

-- A playlist's songs and streams, in its order; songs the player cannot open are skipped.
local function readPlaylist(path)
    local tracks = {}
    local function exists(p) return lfs.attributes(p, "mode") == "file" end
    for _, entry in ipairs(Playlist.read(path, exists)) do
        if entry.remote then
            table.insert(tracks, { path = entry.path, name = entry.title or entry.path, remote = true, live = true,
                ext = _("Live radio") })
        elseif isAudio(entry.path) then
            local track = localTrack(entry.path)
            -- The song's own title tag wins; #EXTINF names untagged files.
            if entry.title and track.name == track.file:gsub("%.%w+$", "") then track.name = entry.title end
            table.insert(tracks, track)
        end
    end
    return tracks
end

-- The plugin is re-created when you switch between the file browser and a book,
-- so playback state lives in one shared table to keep the music going across that.
local state = rawget(_G, "__musicplayer_state")
if not state then
    state = {
        queue = {},
        volume = G_reader_settings:readSetting("musicplayer_volume_pct", 100), -- 0-100
        repeat_mode = G_reader_settings:readSetting("musicplayer_repeat", "off"), -- off / all / one
        shuffle = G_reader_settings:readSetting("musicplayer_shuffle", false),
    }
    rawset(_G, "__musicplayer_state", state)
end

-- Embedded cover art. The first call for a track decodes it in the background and
-- refreshes the open screens; later calls return a copy scaled to fit `size`, or nil.
local function coverArt(track, size)
    local c = state.cover
    if c and c.path == track.path then
        if not c.bb then return nil end
        if not c.scaled[size] then
            local fit = math.min(size / c.bb:getWidth(), size / c.bb:getHeight())
            c.scaled[size] = RenderImage:scaleBlitBuffer(c.bb,
                math.floor(c.bb:getWidth() * fit), math.floor(c.bb:getHeight() * fit), false)
        end
        return c.scaled[size]
    end
    local ext = fileExt(track.path)
    if track.remote or not (ext == "mp3" or ext == "m4a" or ext == "m4b") or state.cover_pending == track.path then return end
    state.cover_pending = track.path
    UIManager:scheduleIn(0.2, function()
        state.cover_pending = nil
        local data = Tags.read(track.path, true).cover
        local ok, bb = pcall(RenderImage.renderImageData, RenderImage, data, data and #data, false)
        local old = state.cover
        if old then
            if old.bb then old.bb:free() end
            for _, scaled in pairs(old.scaled) do scaled:free() end
        end
        state.cover = { path = track.path, bb = ok and bb or nil, scaled = {} }
        if not (ok and bb) then return end
        if state.view then state.view:rebuild() end
        if state.saver then state.saver:updateControls() end
    end)
end

local function keepAwake(on)
    if (state.awake == true) == on then return end
    if on then UIManager:preventStandby() else UIManager:allowStandby() end
    state.awake = on
end

-- resume_at: seconds into a track whose pipeline was released before sleep.
local function elapsed()
    if not state.started_at then return state.resume_at or 0 end
    return (state.paused_at or os.time()) - state.started_at
end

-- The track shown in the controls: playing, paused, or released before sleep.
local function currentTrack()
    return (state.audio or state.resume_at) and state.queue[state.index] or nil
end

local function isPlaying()
    return state.audio ~= nil and not state.paused
end

local play, startPolling, poll, showNowPlaying

local function refreshBadge()
    if state.owner and state.owner.badge_area then
        UIManager:setDirty(state.owner.ui, "ui", state.owner.badge_refresh)
    end
end

local function refreshViews()
    if state.saver then state.saver:updateControls() end
    if state.view then state.view:rebuild() end
    refreshBadge()
end

-- A plain plugin installation keeps its in-process backend. The Kindle package
-- adds the standalone engine and enables the same session from both menus.
local extension = "/mnt/us/extensions/musicplayer/"
local shared = Device.model == "KindleTouch" and lfs.attributes(extension .. "engine.lua")
    and dofile(extension .. "ipc.lua")
local syncShared
local function sendShared(cmd)
    local ok, err = shared.send(cmd, extension .. "run.sh")
    if not ok then
        logger.warn("musicplayer: engine command failed", err)
        UIManager:show(InfoMessage:new{ text = _("Cannot contact the music player.") })
    end
    UIManager:unschedule(syncShared)
    UIManager:scheduleIn(0.2, syncShared)
    return ok
end

local function stop()
    if shared then return sendShared{ action = "stop" } end
    if state.audio then state.audio:close() end
    if state.polling then UIManager:unschedule(state.poll_callback) end
    state.polling = false
    state.audio, state.paused, state.started_at, state.paused_at, state.resume_at = nil, false, nil, nil, nil
    state.sleep_at = nil
    keepAwake(false)
    refreshBadge()
end

-- Without the Kindle engine, remember the local track and second across restarts.
local function saveSession()
    local track = not shared and currentTrack()
    if not track or track.remote then return end
    G_reader_settings:saveSetting("musicplayer_session", { path = track.path, offset = math.floor(elapsed()) })
end

-- After a pipeline slept with the device, KOReader was seen holding the sound card
-- with nothing playing ("ring buffer still acquired"), so every later track failed as
-- busy until restart. Likely ALSA cannot drop a suspended stream. Close it before
-- sleep and resume from the same second.
local function release()
    if shared then
        local token = tostring(time.now()) .. ":" .. tostring(state.engine_revision)
        if sendShared{ action = "release", token = token } and not shared.waitReleased(token) then
            logger.warn("musicplayer: engine did not confirm release before sleep")
        end
        return
    end
    if not state.audio then return end
    local at, live = elapsed(), state.queue[state.index].live
    stop()
    if not live then state.resume_at = math.max(0, at) end
    saveSession()
    refreshViews()
end

-- Shuffle picks the next song once per track, so "Up next" names the song that follows.
-- shortcut: shuffle draws at random every time and may repeat songs; use a shuffled order if users ask.
local function nextIndex()
    if not state.index then return nil end
    if state.shuffle and #state.queue > 1 then
        local pick = state.shuffle_pick
        if not pick or pick == state.index or not state.queue[pick] then
            repeat pick = math.random(#state.queue) until pick ~= state.index
            state.shuffle_pick = pick
        end
        return pick
    end
    if state.index < #state.queue then return state.index + 1 end
    if state.repeat_mode == "all" then return 1 end
    return nil
end

local function onTrackEnd()
    if state.queue[state.index].live then
        stop()
    elseif state.repeat_mode == "one" then
        play(state.index)
    elseif nextIndex() then
        play(nextIndex())
    else
        stop()
    end
end

local function playbackError(reason)
    local track = state.queue[state.index]
    local message = reason == "backend" and _("Music playback requires GStreamer on this device.")
        or reason == "busy" and _("The sound card is still held by an earlier track. Restart KOReader to free it.")
        or (track and track.remote and _("Cannot open the stream. Check Wi-Fi, the station address and GStreamer network support."))
        or _("Cannot play this track. Check the audio output and installed GStreamer plugins.")
    UIManager:show(InfoMessage:new{ text = message })
end

poll = function()
    state.polling = false
    if not state.audio or state.paused then return end
    local event, reason = state.audio:poll()
    if event then
        if event == "error" then
            stop()
            playbackError(reason)
        else
            onTrackEnd()
        end
        refreshViews()
    else
        if state.view and UIManager:getTopmostVisibleWidget() == state.view then state.view:refreshProgress() end
        startPolling()
    end
end

startPolling = function()
    if not state.polling then
        state.polling, state.poll_callback = true, poll
        UIManager:scheduleIn(state.view and 2 or 4, poll)
    end
end

play = function(i, offset)
    local track = state.queue[i]
    if not track then return end
    if shared then
        -- The engine owns volume and repeat once it runs; a local copy may be stale
        -- (changed from KUAL) and would undo that change.
        local fresh = state.engine_revision == nil
        return sendShared{ action = "load", queue = state.queue, index = i, offset = offset,
            volume = fresh and state.volume or nil, repeat_mode = fresh and state.repeat_mode or nil,
            shuffle = fresh and state.shuffle or nil }
    end
    stop()
    state.index = i
    local start = time.now()
    local audio, reason = Audio.open(track.path, state.volume, Device:isKindle() and "alsasink" or "autoaudiosink", offset)
    logger.dbg("musicplayer: opening", track.name, "took", time.to_ms(time.since(start)), "ms")
    if not audio then return playbackError(reason) end
    state.audio, state.started_at = audio, os.time() - math.floor(offset or 0)
    if not track.remote and track.duration == nil then track.duration = trackDuration(track.path) or false end
    refreshBadge()
    keepAwake(true)
    startPolling()
end

-- Paint the player first: the first GStreamer start can take seconds on a Kindle.
local function playSoon(i, offset)
    state.index = i
    UIManager:scheduleIn(0.05, function()
        play(i, offset)
        refreshViews()
    end)
end

local function togglePause()
    if shared and (state.engine_queue or state.audio) then
        -- Show the new state at once; the engine's own report follows within a second.
        if state.audio then
            if state.paused then
                state.started_at = state.started_at + (os.time() - (state.paused_at or os.time()))
                state.paused_at = nil
            else
                state.paused_at = os.time()
            end
            state.paused = not state.paused
        end
        return sendShared{ action = "toggle" }
    end
    if not state.audio then return play(state.index or 1, state.resume_at) end
    if not state.audio:setPaused(not state.paused) then
        stop()
        return playbackError()
    end
    if state.paused then
        state.started_at = state.started_at + (os.time() - state.paused_at)
        state.paused_at = nil
    else
        state.paused_at = os.time()
    end
    state.paused = not state.paused
    if state.paused then saveSession(); state.sleep_at = nil end
    keepAwake(not state.paused)
    if not state.paused then startPolling() end
end

-- Jump to `at` seconds. Playing goes on from there; paused or stopped only moves the
-- position, and play starts from it. The bar moves at once: reopening the track takes a moment.
local function seekTo(at)
    local playing = isPlaying()
    if state.started_at then
        state.started_at = (state.paused_at or os.time()) - at
    else
        state.resume_at = at
    end
    if state.view then state.view:refreshProgress() end
    if state.saver then
        state.saver.touched = os.time()
        state.saver:refreshProgress()
    end
    UIManager:scheduleIn(0.05, function()
        if shared then return sendShared{ action = "seek", offset = at } end
        if playing then return play(state.index, at) end
        stop()
        state.resume_at = at
        saveSession()
        refreshViews()
    end)
end

local function skip(step)
    if shared and state.engine_queue then
        return sendShared{ action = step < 0 and "previous" or "next" }
    end
    local n = #state.queue
    if n == 0 then return end
    if step < 0 and not state.queue[state.index or 1].live and state.audio and elapsed() > 3 then
        play(state.index) -- like Spotify: "previous" first restarts the current song
    elseif step > 0 and state.shuffle and n > 1 then
        play(nextIndex())
    else
        play(((state.index or 1) - 1 + step) % n + 1)
    end
end

local function changeVolume(delta)
    local volume = math.max(0, math.min(100, state.volume + delta))
    if volume == state.volume then return false end
    state.volume = volume
    G_reader_settings:saveSetting("musicplayer_volume_pct", state.volume)
    if shared then sendShared{ action = "volume", value = volume }
    elseif state.audio then state.audio:setVolume(state.volume) end
    return true
end

-- Everything that changes more than the volume bar or the progress bar.
local function viewKey()
    return table.concat({ tostring(state.index), tostring(state.engine_queue), tostring(state.audio ~= nil),
        tostring(state.paused), tostring(state.resume_at ~= nil), state.repeat_mode or "",
        tostring(state.shuffle), tostring(state.sleep_at) }, "|")
end

syncShared = function()
    local snapshot = shared.read("state")
    if snapshot then
        local active = snapshot.status == "playing" or snapshot.status == "paused"
        local alive = active and shared.running()
        if snapshot.revision ~= state.engine_revision or (active and not alive and state.audio) then
            if snapshot.queue_revision and snapshot.queue_revision ~= state.engine_queue then
                local saved = shared.read("queue")
                if saved and saved.revision == snapshot.queue_revision then
                    state.queue, state.engine_queue = saved.tracks, saved.revision
                end
            end
            if state.engine_queue == snapshot.queue_revision then
                local before = viewKey()
                state.engine_revision = snapshot.revision
                state.index = snapshot.index
                state.audio = alive and true or nil
                state.paused = alive and snapshot.status == "paused"
                state.started_at = alive and (snapshot.started or os.time() - (snapshot.offset or 0)) or nil
                state.paused_at = state.paused and os.time() or nil
                state.resume_at = snapshot.status == "released" and snapshot.offset or nil
                state.volume, state.repeat_mode = snapshot.volume, snapshot.repeat_mode
                state.sleep_at = snapshot.sleep_at
                state.shuffle = snapshot.shuffle or false
                local track = currentTrack()
                if track and not track.remote and track.duration == nil then
                    track.duration = trackDuration(track.path) or false
                end
                keepAwake(isPlaying())
                if snapshot.error then playbackError(snapshot.error) end
                -- Volume or position only: update those in place instead of redrawing the screen.
                if viewKey() ~= before then
                    refreshViews()
                elseif state.view then
                    state.view:updateLive()
                end
            end
        elseif alive and state.view and UIManager:getTopmostVisibleWidget() == state.view then
            state.view:refreshProgress()
        end
    end
    UIManager:scheduleIn(state.view and 1 or 3, syncShared)
end

-- Sleep timer: each tap moves to the next longer time from now, then off.
local SLEEP_MINUTES = { 15, 30, 60 }
local function cycleSleep()
    local left = state.sleep_at and (state.sleep_at - os.time()) / 60 or 0
    local minutes
    for _, m in ipairs(SLEEP_MINUTES) do
        if m > left + 1 then minutes = m break end
    end
    local at = minutes and os.time() + minutes * 60 or nil
    state.sleep_at = at
    if shared then return sendShared{ action = "sleep", minutes = minutes or 0 } end
    if at then
        UIManager:scheduleIn(minutes * 60, function()
            if state.sleep_at ~= at then return end -- changed or cancelled since
            state.sleep_at = nil
            if isPlaying() then togglePause() end
            refreshViews()
        end)
    end
end

local REPEAT_NEXT = { off = "all", all = "one", one = "off" }

local function cycleRepeat()
    state.repeat_mode = REPEAT_NEXT[state.repeat_mode] or "off"
    G_reader_settings:saveSetting("musicplayer_repeat", state.repeat_mode)
    if shared then sendShared{ action = "repeat", mode = state.repeat_mode } end
end

local function toggleShuffle()
    state.shuffle, state.shuffle_pick = not state.shuffle, nil
    G_reader_settings:saveSetting("musicplayer_shuffle", state.shuffle)
    if shared then sendShared{ action = "shuffle", on = state.shuffle } end
end

---------------------------------------------------------------- Shared pieces

-- White icons for dark cards; dark = true picks the black copy for white pages.
local function icon(name, size, dark, dim)
    return ImageWidget:new{ file = PLUGIN_DIR .. "icons/" .. (dark and "dark/" or "") .. name .. ".svg",
        width = size, height = size, alpha = true, dim = dim }
end

-- Groups keep no screen position; a frame records it so it can be refreshed alone.
local function region(child)
    return FrameContainer:new{ bordersize = 0, padding = 0, margin = 0, child }
end

-- A tap target around any widget.
local Transport = InputContainer:extend{}

function Transport:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self[1] = CenterContainer:new{ dimen = self.dimen, self.image }
    self.ges_events = { Activate = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end

function Transport:onActivate()
    self.action()
    return true
end

-- Progress bar with a finger-sized tap target: tap a point to jump there.
-- Only local files: streams cannot seek, and live radio has no length.
local Seek = InputContainer:extend{}

function Seek:init()
    self.dimen = Geom:new{ w = self.bar.width, h = scale(28) }
    self[1] = CenterContainer:new{ dimen = self.dimen, self.bar }
    self.ges_events = { Seek = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end

function Seek:onSeek(_, ges)
    local track = state.queue[state.index]
    if track and not track.remote and track.duration and self.dimen.x then
        local fraction = math.max(0, math.min((ges.pos.x - self.dimen.x) / self.dimen.w, 0.98))
        seekTo(math.floor(fraction * track.duration))
    end
    return true
end

---------------------------------------------------------------- Library

local function startOnline(list, i)
    state.queue = list
    showNowPlaying()
    playSoon(i)
end

-- tracks: the list to show; the queue changes only when a track is picked.
local function showLibrary(tracks, subtitle)
    tracks = tracks or (#state.queue > 0 and state.queue) or scanFolder(MUSIC_DIR)
    local menu
    local items = {}
    local playing = currentTrack()
    for i, track in ipairs(tracks) do
        local current = playing and playing.path == track.path
        table.insert(items, {
            text = (current and "▶  " or "") .. track.name,
            mandatory = track.artist or track.ext,
            mandatory_dim = not current or nil,
            bold = current or nil,
            callback = function()
                UIManager:close(menu)
                state.queue = tracks
                playSoon(i)
            end,
        })
    end
    if #items == 0 then
        table.insert(items, { text = _("Open a song in the file browser, or add songs to this folder."), dim = true })
    end
    local function action(text, run)
        items[#items + 1] = { text = text, mandatory = "›", callback = function()
            UIManager:close(menu)
            run()
        end }
    end
    if tracks[1] and (tracks[1].remote or tracks[1].path:match("^(.*)/") ~= MUSIC_DIR) then
        action(_("Music folder"), function() showLibrary(scanFolder(MUSIC_DIR)) end)
    end
    for _, list in ipairs(scanFolder(MUSIC_DIR, true)) do
        action("☰  " .. list.name, function() showLibrary(readPlaylist(list.path), list.name) end)
    end
    action(_("Internet radio"), function() Online.radio(startOnline) end)
    action(_("Search music on Audius"), function() Online.search(startOnline) end)
    menu = Menu:new{
        title = _("Library"),
        subtitle = subtitle or tracks[1] and tracks[1].remote and tracks[1].ext
            or (tracks[1] and tracks[1].path:match("^(.*)/") or MUSIC_DIR),
        item_table = items,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
    }
    UIManager:show(menu)
end

---------------------------------------------------------------- Player screen

local NowPlaying = InputContainer:extend{
    covers_fullscreen = true,
}

function NowPlaying:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then self.key_events = { ClosePlayer = { { "Back" } } } end
    self:rebuild(true)
end

function NowPlaying:onClosePlayer()
    if not shared then stop() end
    UIManager:close(self)
    return true
end

function NowPlaying:onCloseWidget()
    if state.view == self then state.view = nil end
    UIManager:setDirty(nil, "flashui")
end

-- The MP3 length is estimated from the first frame, so never show more than the total.
function NowPlaying:shownElapsed()
    local track = currentTrack()
    local total = track and track.duration
    return total and math.min(elapsed(), total) or elapsed()
end

function NowPlaying:progressPercent()
    local track = currentTrack()
    if not track or not track.duration or track.duration <= 0 then return 0 end
    return math.min(1, elapsed() / track.duration)
end

-- Rebuilding is cheap; the screen refresh is what costs, so `part_name` limits it to one block.
function NowPlaying:rebuild(no_refresh, part_name)
    local w, h = self.dimen.w, self.dimen.h
    local inner = w - 2 * scale(40)
    local track = currentTrack() or state.queue[state.index]
    local black, gray = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_DARK_GRAY
    local function tap(image, width, height, action)
        return Transport:new{ width = width, height = height or width, image = image, action = action }
    end
    local function after(fn, what)
        return function()
            fn()
            self:rebuild(false, what)
        end
    end

    local bar = scale(56)
    local top = OverlapGroup:new{
        dimen = Geom:new{ w = w, h = bar },
        LeftContainer:new{ dimen = Geom:new{ w = w, h = bar },
            tap(IconWidget:new{ icon = "appbar.menu", width = scale(30), height = scale(30) }, bar, bar, function() showLibrary() end) },
        RightContainer:new{ dimen = Geom:new{ w = w, h = bar }, HorizontalGroup:new{
            tap(icon("minimize", scale(26), true), bar, bar, function() UIManager:close(self) end),
            tap(IconWidget:new{ icon = "close", width = scale(30), height = scale(30) }, bar, bar,
                function() self:onClosePlayer() end),
        } },
    }

    -- The song's embedded cover, or the lock screen card's disc as a stand-in.
    local art = math.min(math.floor(w * 0.5), math.floor(h * 0.28))
    local cover_bb = track and coverArt(track, art)
    local cover = cover_bb and CenterContainer:new{ dimen = Geom:new{ w = art, h = art },
        ImageWidget:new{ image = cover_bb, image_disposable = false } }
        or FrameContainer:new{
            background = Blitbuffer.COLOR_GRAY_3, bordersize = 0, padding = 0, radius = scale(18),
            CenterContainer:new{ dimen = Geom:new{ w = art, h = art }, icon("record", math.floor(art * 0.62)) },
        }

    local title = TextWidget:new{
        text = track and track.name or _("Nothing playing"),
        face = Font:getFace("tfont", 22),
        max_width = inner,
    }
    local subtitle = TextWidget:new{
        text = track and (track.artist and table.concat({ track.artist, track.album }, " · ")
            or string.format("%d / %d · %s", state.index, #state.queue, track.ext))
            or _("Tap ≡ to pick a song"),
        face = Font:getFace("cfont", 15),
        fgcolor = gray,
        max_width = inner,
    }

    self.progress_bar = ProgressWidget:new{
        width = inner, height = scale(5), percentage = self:progressPercent(),
        fillcolor = black, bgcolor = Blitbuffer.COLOR_LIGHT_GRAY,
        bordersize = 0, radius = 0, margin_h = 0, margin_v = 0,
    }
    local time_face = Font:getFace("cfont", 13)
    self.elapsed_text = TextWidget:new{ text = formatTime(self:shownElapsed()), face = time_face, fgcolor = gray }
    local total_text = TextWidget:new{
        text = (track and track.live and _("Live")) or (track and track.duration and formatTime(track.duration)) or "--:--",
        face = time_face, fgcolor = gray, overlap_align = "right",
    }
    self.progress_block = region(VerticalGroup:new{
        Seek:new{ bar = self.progress_bar },
        OverlapGroup:new{
            dimen = Geom:new{ w = inner, h = self.elapsed_text:getSize().h },
            allow_mirroring = false,
            self.elapsed_text,
            total_text,
        },
    })

    -- Transport: previous · play/pause in a black disc · next
    local big, small = scale(84), scale(72)
    local toggle = FrameContainer:new{
        background = black, bordersize = 0, padding = 0, radius = math.floor(big / 2),
        CenterContainer:new{ dimen = Geom:new{ w = big, h = big },
            icon(isPlaying() and "pause" or "play", scale(34)) },
    }
    self.controls = region(HorizontalGroup:new{
        align = "center",
        tap(icon("previous", scale(34), true), small, small, after(function() skip(-1) end)),
        HorizontalSpan:new{ width = scale(30) },
        tap(toggle, big, big, after(togglePause, "controls")),
        HorizontalSpan:new{ width = scale(30) },
        tap(icon("next", scale(34), true), small, small, after(function() skip(1) end)),
    })

    -- Volume: −  ━━━━━━━━  +  80%
    local vol_btn = scale(48)
    local vol_face = Font:getFace("cfont", 15)
    local vol_label = TextWidget:new{ text = "100%", face = vol_face, fgcolor = gray }
    local label_size = vol_label:getSize()
    vol_label:setText(state.volume .. "%")
    self.vol_label, self.shown_volume = vol_label, state.volume
    local volume_bar = ProgressWidget:new{
        width = inner - 2 * vol_btn - label_size.w - scale(8),
        height = scale(5), percentage = state.volume / 100,
        fillcolor = black, bgcolor = Blitbuffer.COLOR_LIGHT_GRAY,
        bordersize = 0, radius = 0, margin_h = 0, margin_v = 0,
    }
    self.volume_bar = volume_bar
    local function adjustVolume(delta)
        if changeVolume(delta) then self:updateVolume() end
    end
    local sign = function(text) return TextWidget:new{ text = text, face = Font:getFace("cfont", 26) } end
    self.volume_row = region(HorizontalGroup:new{
        align = "center",
        tap(sign("−"), vol_btn, vol_btn, function() adjustVolume(-10) end),
        volume_bar,
        tap(sign("+"), vol_btn, vol_btn, function() adjustVolume(10) end),
        HorizontalSpan:new{ width = scale(8) },
        CenterContainer:new{ dimen = Geom:new{ w = label_size.w, h = label_size.h }, vol_label },
    })

    -- Shuffle · repeat · sleep timer. Like Spotify: an active mode is black with a dot
    -- under it, an inactive one is dimmed; repeat cycles off, all, one.
    local third = math.floor(inner / 3)
    local glyph = scale(30)
    local function mode(name, active, label, callback)
        local dot = FrameContainer:new{ background = active and black or Blitbuffer.COLOR_WHITE,
            bordersize = 0, padding = 0, radius = scale(2),
            VerticalSpan:new{ width = scale(4) }, width = scale(4), height = scale(4) }
        local face = HorizontalGroup:new{ align = "center", icon(name, glyph, true, not active) }
        if label then
            table.insert(face, HorizontalSpan:new{ width = scale(6) })
            table.insert(face, TextWidget:new{ text = label, face = Font:getFace("cfont", 14) })
        end
        return tap(VerticalGroup:new{ align = "center", face, VerticalSpan:new{ width = scale(4) }, dot },
            third, scale(58), after(callback, "options"))
    end
    local options = region(HorizontalGroup:new{
        mode("shuffle", state.shuffle, nil, toggleShuffle),
        mode(state.repeat_mode == "one" and "repeat-one" or "repeat", state.repeat_mode ~= "off", nil, cycleRepeat),
        mode("sleep", state.sleep_at ~= nil, self:sleepLabel(), cycleSleep),
    })
    self.options, self.shown_sleep = options, self:sleepLabel()

    -- With shuffle in the Kindle engine, the engine draws the next song itself.
    local upcoming = state.repeat_mode == "one" and state.index
        or not (shared and state.shuffle) and nextIndex() or nil
    local up_next = TextWidget:new{
        text = upcoming and state.queue[upcoming] and (_("Up next: ") .. state.queue[upcoming].name) or " ",
        face = Font:getFace("cfont", 14),
        fgcolor = gray,
        max_width = inner,
    }

    local function gap(n) return VerticalSpan:new{ width = scale(n) } end
    local body = VerticalGroup:new{
        align = "center",
        cover, gap(22), title, gap(4), subtitle, gap(22), self.progress_block,
        gap(14), self.controls, gap(18), self.volume_row, gap(10), options, gap(6), up_next,
    }
    self[1] = FrameContainer:new{
        width = w, height = h, background = Blitbuffer.COLOR_WHITE, bordersize = 0, padding = 0,
        VerticalGroup:new{
            top,
            CenterContainer:new{ dimen = Geom:new{ w = w, h = h - bar }, body },
        },
    }
    if not no_refresh then
        local part = part_name and self[part_name]
        UIManager:setDirty(self, function() return "ui", part and part.dimen or self.dimen end)
    end
end

-- "ui", not "fast": the fast waveform is black and white only, so gray digits and the
-- light track of a bar would vanish until the next full refresh.
function NowPlaying:refreshProgress()
    if self:sleepLabel() ~= self.shown_sleep then return self:rebuild(false, "options") end
    local text = formatTime(self:shownElapsed())
    local percent = self:progressPercent()
    if text == self.elapsed_text.text and percent == self.progress_bar.percentage then return end
    self.progress_bar:setPercentage(percent)
    self.elapsed_text:setText(text)
    UIManager:setDirty(self, function() return "ui", self.progress_block.dimen end)
end

function NowPlaying:updateVolume()
    if self.shown_volume == state.volume then return end
    self.shown_volume = state.volume
    self.vol_label:setText(state.volume .. "%")
    self.volume_bar:setPercentage(state.volume / 100)
    UIManager:setDirty(self, function() return "ui", self.volume_row.dimen end)
end

-- Minutes left, not a clock time: the Kindle's clock often runs in UTC.
function NowPlaying:sleepLabel()
    return state.sleep_at and string.format(_("%d min"), math.max(1, math.ceil((state.sleep_at - os.time()) / 60)))
end

-- Engine reports that change no layout: only the volume and the position.
function NowPlaying:updateLive()
    self:updateVolume()
    self:refreshProgress()
end

showNowPlaying = function()
    if #state.queue == 0 then state.queue = scanFolder(MUSIC_DIR) end
    if state.view and UIManager:getTopmostVisibleWidget() == state.view then return state.view:rebuild() end
    if state.view then UIManager:close(state.view) end
    local start = time.now()
    state.view = NowPlaying:new{}
    UIManager:show(state.view, "ui")
    logger.dbg("musicplayer: player built in", time.to_ms(time.since(start)), "ms")
end

---------------------------------------------------------------- Lock screen card

-- Only the card. KOReader owns the sleep screen beneath it, a photo included.
local MusicScreen = InputContainer:extend{ modal = true, covers_fullscreen = false }

local function setKindleInputLock(locked)
    for _, path in ipairs({ "/proc/touch", "/proc/whitney_button" }) do
        local f = io.open(path, "w")
        if f then f:write(locked and "lock" or "unlock"); f:close() end
    end
end

local LOCK_IDLE_SECONDS = 300

local function wakeKindle()
    os.execute("lipc-set-prop -i com.lab126.powerd wakeUp 1")
end

-- Card rows: song, progress (tap to seek), transport with shuffle and repeat at its
-- sides, volume. Only the card is drawn; the sleep screen beneath stays the reader's own.
function MusicScreen:init()
    local w, h = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = w, h = h }
    local white, light, dark = Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_LIGHT_GRAY, Blitbuffer.COLOR_GRAY_3
    local pad = scale(14)
    local width = math.min(w - scale(24), scale(520))
    local content = width - 2 * pad
    local function touch(action)
        return function()
            self.touched = os.time()
            action()
            self:updateControls()
        end
    end

    -- Row 1: disc (opens the player) · title over artist · volume − 35% +
    local disc, vol_btn = scale(36), scale(40)
    local percent_face = Font:getFace("cfont", 14)
    local label_w = TextWidget:new{ text = "100%", face = percent_face }:getSize().w
    local text_w = content - disc - scale(10) - 2 * vol_btn - label_w
    self.title = TextWidget:new{ text = "", face = Font:getFace("tfont", 16), max_width = text_w, fgcolor = white }
    self.subtitle = TextWidget:new{ text = " ", face = Font:getFace("cfont", 12), max_width = text_w, fgcolor = light }
    local open = Transport:new{ width = disc, height = disc, image = icon("record", disc), action = function()
        if self.native then
            state.open_player = true
            wakeKindle()
        else
            UIManager:close(self)
            showNowPlaying()
        end
    end }
    self.volume_label = TextWidget:new{ text = "", face = percent_face, fgcolor = light }
    local function volume(delta) return function() changeVolume(delta) end end
    local head = HorizontalGroup:new{ align = "center", open, HorizontalSpan:new{ width = scale(10) },
        LeftContainer:new{ dimen = Geom:new{ w = text_w, h = disc },
            VerticalGroup:new{ align = "left", self.title, self.subtitle } },
        Transport:new{ width = vol_btn, height = disc, image = icon("volume-down", scale(22)), action = touch(volume(-10)) },
        CenterContainer:new{ dimen = Geom:new{ w = label_w, h = disc }, self.volume_label },
        Transport:new{ width = vol_btn, height = disc, image = icon("volume-up", scale(22)), action = touch(volume(10)) } }

    -- Row 2: 0:12 ━━━━━━━━ 3:20 (tap the bar to seek)
    local time_face = Font:getFace("cfont", 12)
    local time_w = TextWidget:new{ text = "00:00", face = time_face }:getSize().w
    self.elapsed_text = TextWidget:new{ text = "0:00", face = time_face, fgcolor = light }
    self.total_text = TextWidget:new{ text = "", face = time_face, fgcolor = light }
    self.progress_bar = ProgressWidget:new{ width = content - 2 * time_w - scale(16), height = scale(4), percentage = 0,
        fillcolor = white, bgcolor = Blitbuffer.COLOR_DARK_GRAY,
        bordersize = 0, radius = 0, margin_h = 0, margin_v = 0 }
    self.progress_block = region(HorizontalGroup:new{ align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = time_w, h = scale(28) }, self.elapsed_text },
        HorizontalSpan:new{ width = scale(8) },
        Seek:new{ bar = self.progress_bar },
        HorizontalSpan:new{ width = scale(8) },
        RightContainer:new{ dimen = Geom:new{ w = time_w, h = scale(28) }, self.total_text } })

    -- Row 3: shuffle · previous · play/pause in a white disc · next · repeat
    local glyph, cell, big = scale(24), math.floor(content / 5), scale(48)
    local function button(name, action, size)
        return Transport:new{ width = cell, height = big, image = icon(name, size or glyph), action = touch(action) }
    end
    self.images = {}
    for _, name in ipairs({ "shuffle", "shuffle-off", "repeat", "repeat-one", "repeat-off" }) do
        self.images[name] = icon(name, glyph)
    end
    self.images.play, self.images.pause = icon("play", scale(24), true), icon("pause", scale(24), true)
    self.toggle_disc = FrameContainer:new{ background = white, bordersize = 0, padding = 0, radius = math.floor(big / 2),
        CenterContainer:new{ dimen = Geom:new{ w = big, h = big }, self.images.pause } }
    self.toggle = Transport:new{ width = cell, height = big, image = self.toggle_disc, action = touch(togglePause) }
    self.shuffle = button("shuffle-off", toggleShuffle)
    self.repeat_button = button("repeat-off", cycleRepeat)
    local transport = HorizontalGroup:new{ align = "center",
        self.shuffle, button("previous", function() skip(-1) end, scale(28)), self.toggle,
        button("next", function() skip(1) end, scale(28)), self.repeat_button }

    self.card = FrameContainer:new{ background = dark, bordersize = 0, radius = scale(24),
        padding = pad, padding_top = scale(10), padding_bottom = scale(8),
        VerticalGroup:new{ align = "center", head, self.progress_block, transport },
    }
    self[1] = BottomContainer:new{ dimen = self.dimen, VerticalGroup:new{
        align = "center", self.card, VerticalSpan:new{ width = scale(12) },
    } }
    self:updateControls(true)
    -- The time moves while music plays; only the progress row is redrawn.
    self.tick = function()
        if state.saver ~= self then return end
        self:refreshProgress()
        UIManager:scheduleIn(2, self.tick)
    end
    UIManager:scheduleIn(2, self.tick)
end

function MusicScreen:setProgress()
    local track = state.queue[state.index]
    self.elapsed_text:setText(formatTime(NowPlaying.shownElapsed()))
    self.progress_bar:setPercentage(NowPlaying.progressPercent())
    self.total_text:setText((track and track.live and _("Live"))
        or (track and track.duration and formatTime(track.duration)) or "--:--")
end

function MusicScreen:refreshProgress()
    local text, percent = self.elapsed_text.text, self.progress_bar.percentage
    self:setProgress()
    if text == self.elapsed_text.text and percent == self.progress_bar.percentage then return end
    UIManager:setDirty(self, function() return "ui", self.progress_block.dimen end)
end

function MusicScreen:updateControls(initial)
    local track = state.queue[state.index]
    self.title:setText(self.hint or (track and track.name) or _("Nothing playing"))
    self.subtitle:setText(track and (track.artist and table.concat({ track.artist, track.album }, " · ")
        or track.ext) or " ")
    local images = self.images
    self.toggle_disc[1][1] = isPlaying() and images.pause or images.play
    self.shuffle[1][1] = state.shuffle and images.shuffle or images["shuffle-off"]
    self.repeat_button[1][1] = images[state.repeat_mode == "one" and "repeat-one"
        or state.repeat_mode == "all" and "repeat" or "repeat-off"]
    self.volume_label:setText(state.volume .. "%")
    self:setProgress()
    if not initial then UIManager:setDirty(self, "ui", self.card.dimen) end
end

-- Consume unhandled gestures so a tap on the wallpaper cannot reach the reader.
function MusicScreen:onGesture(gesture)
    if not self.native and gesture and gesture.ges == "tap" then UIManager:close(self) end
    return true
end

function MusicScreen:onKeyPress(key)
    if self.native and key:match({ "Home" }) then
        wakeKindle()
    elseif not self.native then
        UIManager:close(self)
    end
    return true
end

function MusicScreen:onCloseWidget()
    if self.tick then UIManager:unschedule(self.tick) end
    if self.renew then UIManager:unschedule(self.renew) end
    if state.saver == self then state.saver = nil end
    if self.native and Device.readyToSuspend == self.ready_handler then
        Device.readyToSuspend = self.original_ready
    end
    if state.view then state.view:rebuild() end
    UIManager:setDirty("all", "full")
end

local function showMusicScreen(native)
    if state.saver or not state.audio then return end
    local saver = MusicScreen:new{ native = native }
    state.saver = saver
    if native then
        -- This Kindle's powerd locks the zForce driver as well as KOReader's input.
        -- Keep the native power-button wake path and defer CPU suspend during audio.
        setKindleInputLock(false)
        Device.input:inhibitInput(false)
        saver.original_ready = Device.readyToSuspend
        saver.touched = os.time()
        -- Stay awake while music plays, and for a while after the last tap so a paused
        -- song can be resumed from the card. Then free the sound card and let the Kindle sleep.
        saver.renew = function()
            if state.saver ~= saver then return end
            if isPlaying() or os.time() - saver.touched < LOCK_IDLE_SECONDS then
                os.execute("lipc-set-prop -i com.lab126.powerd deferSuspend 60")
                UIManager:scheduleIn(30, saver.renew)
            else
                release()
                saver.hint = _("Press the power button to wake")
                saver:updateControls()
                UIManager:forceRePaint()
                setKindleInputLock(true)
                Device.input:inhibitInput(true)
            end
        end
        saver.ready_handler = function(device, delay)
            saver.original_ready(device, delay)
            UIManager:unschedule(saver.renew)
            saver.renew()
        end
        Device.readyToSuspend = saver.ready_handler
    end
    UIManager:show(saver, "ui")
end

---------------------------------------------------------------- Plugin

local MusicPlayer = WidgetContainer:extend{
    name = "musicplayer",
    is_doc_only = false,
}

-- Paint the badge with its host so a background widget never takes page-turn focus.
-- Layout: [disc][title][play/pause][next]; the disc and title open the player.
function MusicPlayer:installBadge()
    local host = self.ui
    local paint, dispatch = host.paintTo, host.handleEvent
    local height = scale(34)
    local button = scale(38)
    local title_w = scale(132)
    local white = Blitbuffer.COLOR_WHITE
    local title = TextWidget:new{ text = "", face = Font:getFace("cfont", 15), fgcolor = white,
        max_width = title_w - scale(8) }
    local function pill(child)
        return FrameContainer:new{ background = Blitbuffer.COLOR_GRAY_3, bordersize = 0,
            padding = 0, padding_left = scale(2), padding_right = scale(4),
            radius = math.floor(height / 2), child }
    end
    local function cell(width, child)
        return CenterContainer:new{ dimen = Geom:new{ w = width, h = height }, child }
    end
    local play_icon, pause_icon = icon("play", scale(16)), icon("pause", scale(16))
    local toggle = cell(button, pause_icon)
    local idle = FrameContainer:new{ background = Blitbuffer.COLOR_GRAY_3, bordersize = 0, padding = 0,
        radius = math.floor(height / 2), cell(height, icon("record", scale(22))) }
    local playing = pill(HorizontalGroup:new{
        cell(button, icon("record", scale(22))), LeftContainer:new{ dimen = Geom:new{ w = title_w, h = height }, title },
        toggle, cell(button, icon("next", scale(16))),
    })
    local function enabled() return G_reader_settings:readSetting("musicplayer_badge", true) end
    -- In a book the badge gets its own band above the status bar, so it never covers text:
    -- crengine's bottom margin and the paging view's visible area both add footer:getHeight().
    local footer = host.view and host.view.footer
    local footer_height = footer and footer.getHeight
    local band = height + scale(6)
    if footer then
        footer.getHeight = function(f) return footer_height(f) + (enabled() and band or 0) end
    end
    local function visible()
        return not state.saver and not Device.screen_saver_mode and enabled()
            -- Hidden or overlapping status bar: no band is reserved, so stay off the page.
            and (not footer or (host.view.footer_visible and not footer.settings.reclaim_height))
    end
    -- The file browser's page buttons reach the right corner; only the disc fits there.
    local function compact() return host.file_chooser ~= nil end -- created after init
    host.paintTo = function(ui, bb, x, y)
        paint(ui, bb, x, y)
        local track = not compact() and currentTrack()
        local badge = track and playing or idle
        local size = badge:getSize()
        local right = x + Screen:getWidth() - (footer and scale(10) or scale(24))
        local bottom = footer and footer_height(footer) + scale(3) or scale(16)
        self.badge_area = Geom:new{ x = right - size.w, y = y + Screen:getHeight() - height - bottom,
            w = size.w, h = height }
        -- Both sizes share the same trailing edge. Clear the entire previous pill on stop.
        self.badge_refresh = Geom:new{ x = right - playing:getSize().w, y = self.badge_area.y,
            w = playing:getSize().w, h = height }
        state.owner = self
        if visible() then
            if track then
                if title.text ~= track.name then title:setText(track.name) end
                title.fgcolor = isPlaying() and white or Blitbuffer.COLOR_GRAY_B
                toggle[1] = isPlaying() and pause_icon or play_icon
            end
            badge:paintTo(bb, self.badge_area.x, self.badge_area.y)
        end
    end
    host.handleEvent = function(ui, event)
        local g = event.handler == "onGesture" and event.args[1]
        local r = self.badge_area
        -- In a book the status bar under the badge is part of the target, for an easier tap.
        local r_bottom = r and (footer and Screen:getHeight() or r.y + r.h)
        if g and g.ges == "tap" and visible() and r and g.pos
                and g.pos.x >= r.x and g.pos.x < r.x + r.w and g.pos.y >= r.y - scale(4) and g.pos.y < r_bottom then
            local from_right = r.x + r.w - g.pos.x
            local controls = not compact() and currentTrack()
            if controls and from_right < button + scale(4) then
                skip(1)
            elseif controls and from_right < 2 * button + scale(4) then
                togglePause()
            else
                showNowPlaying()
                return true
            end
            refreshViews()
            return true
        end
        return dispatch(ui, event)
    end
end

function MusicPlayer:init()
    if shared then
        if state.shared_callback then UIManager:unschedule(state.shared_callback) end
        state.shared_callback = syncShared
        syncShared()
        -- After a reboot the run directory is empty; the engine restores its saved session.
        if not shared.read("state") and lfs.attributes(extension .. "data/session", "mode") then
            sendShared{ action = "noop" }
        end
    elseif #state.queue == 0 then
        local session = G_reader_settings:readSetting("musicplayer_session")
        if type(session) == "table" and session.path and lfs.attributes(session.path, "mode") == "file" then
            state.queue = scanFolder(session.path:match("^(.*)/"))
            for i, track in ipairs(state.queue) do
                if track.path == session.path then
                    state.index, state.resume_at = i, session.offset or 0
                    track.duration = trackDuration(track.path) or false
                end
            end
        end
    end
    self:onDispatcherRegisterActions()
    self:installBadge()
    self.ui.menu:registerToMainMenu(self)
    -- Let the file browser open songs and playlists with this player (shown in "Open with…" too).
    DocumentRegistry:addAuxProvider({
        provider_name = _("Music player"),
        provider = "musicplayer",
        order = 50,
        disable_file = true,
        disable_type = false,
    })
    local associations = G_reader_settings:readSetting("provider", {})
    for ext in pairs(AUDIO_EXT) do
        if associations[ext] == nil then associations[ext] = "musicplayer" end
    end
    for _, ext in ipairs({ "m3u", "m3u8" }) do
        if associations[ext] == nil then associations[ext] = "musicplayer" end
    end
    G_reader_settings:saveSetting("provider", associations)
end

-- The file browser only lists files it can open as books; make it list songs too.
function MusicPlayer:onPathChanged()
    local chooser = self.ui.file_chooser
    if not chooser or chooser.musicplayer_filter then return end
    local original = chooser.file_filter
    chooser.file_filter = function(file)
        return isAudio(file) or isPlaylist(file) or original == nil or original(file)
    end
    chooser.musicplayer_filter = true
    UIManager:nextTick(function() chooser:refreshPath() end)
end

function MusicPlayer:isFileTypeSupported(file)
    return isAudio(file) or isPlaylist(file)
end

function MusicPlayer:openFile(file)
    if isPlaylist(file) then
        local tracks = readPlaylist(file)
        if #tracks == 0 then
            return UIManager:show(InfoMessage:new{ text = _("This playlist has no songs the player can open.") })
        end
        state.queue = tracks
        playSoon(1)
        return showNowPlaying()
    end
    local current = currentTrack()
    local already = current and current.path == file and isPlaying()
    state.queue = scanFolder(file:match("^(.*)/") or MUSIC_DIR)
    for i, track in ipairs(state.queue) do
        if track.path == file then
            if already then state.index = i else playSoon(i) end
            break
        end
    end
    showNowPlaying()
end

function MusicPlayer:showNowPlaying()
    showNowPlaying()
end

function MusicPlayer:showRadio()
    Online.radio(startOnline)
end

function MusicPlayer:searchMusic()
    Online.search(startOnline)
end

function MusicPlayer:onSuspend()
    if not state.audio then return end
    local lock_card = Device.model == "KindleTouch" and Device:supportsScreensaver()
        and G_reader_settings:readSetting("musicplayer_screen_on_lock", true)
    if state.paused or not lock_card then return release() end
    UIManager:nextTick(function()
        if Device.screen_saver_mode then showMusicScreen(true) else release() end
    end)
end

function MusicPlayer:onResume()
    if state.saver and state.saver.native then
        UIManager:close(state.saver)
        -- The Kindle home screen can repaint after KOReader receives the wake event.
        UIManager:scheduleIn(2, function()
            if Device.screen_saver_mode then return end
            if state.open_player then
                state.open_player = nil
                showNowPlaying()
            end
            UIManager:setDirty("all", "full")
        end)
    end
end

function MusicPlayer:addToMainMenu(menu_items)
    menu_items.musicplayer = {
        text = _("Music player"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local items = { { text = _("Open player"), callback = showNowPlaying } }
            local track = currentTrack()
            if track then
                items[1].text = _("Now playing") .. " · " .. track.name
                table.insert(items, { text = isPlaying() and _("Pause") or _("Resume"), callback = togglePause })
                if Device.model ~= "KindleTouch" and state.audio then
                    table.insert(items, { text = _("Music screen"), callback = function() showMusicScreen(false) end })
                end
                table.insert(items, { text = _("Next track"), callback = function() skip(1) end })
                table.insert(items, { text = _("Stop playback"), callback = stop })
            end
            table.insert(items, { text = _("Internet radio"), callback = function() self:showRadio() end })
            table.insert(items, { text = _("Search music on Audius"), callback = function() self:searchMusic() end })
            table.insert(items, { text = _("Show music badge while reading and browsing"),
                checked_func = function() return G_reader_settings:readSetting("musicplayer_badge", true) end,
                callback = function()
                    G_reader_settings:saveSetting("musicplayer_badge",
                        not G_reader_settings:readSetting("musicplayer_badge", true))
                    -- Re-lay out the page so the badge band appears or goes away.
                    if self.ui.typeset and self.ui.typeset.unscaled_margins then
                        self.ui.typeset:onSetPageMargins(self.ui.typeset.unscaled_margins)
                    elseif self.ui.view and self.ui.view.recalculate then
                        self.ui.view:recalculate()
                    end
                    refreshBadge()
                end })
            if Device.model == "KindleTouch" then
                table.insert(items, {
                    text = _("Music controls on lock"),
                    checked_func = function() return G_reader_settings:readSetting("musicplayer_screen_on_lock", true) end,
                    callback = function()
                        G_reader_settings:saveSetting("musicplayer_screen_on_lock",
                            not G_reader_settings:readSetting("musicplayer_screen_on_lock", true))
                    end,
                })
            end
            return items
        end,
    }
end

MusicPlayer._trackDuration = trackDuration -- for the self-check script
function MusicPlayer:onDispatcherRegisterActions()
    Dispatcher:registerAction("musicplayer_toggle", { category = "none", event = "MusicPlayerToggle",
        title = _("Music: play / pause"), general = true })
    Dispatcher:registerAction("musicplayer_next", { category = "none", event = "MusicPlayerNext",
        title = _("Music: next track"), general = true })
    Dispatcher:registerAction("musicplayer_open", { category = "none", event = "MusicPlayerOpen",
        title = _("Music: open player"), general = true, separator = true })
end

function MusicPlayer:onMusicPlayerToggle()
    togglePause()
    refreshViews()
    return true
end

function MusicPlayer:onMusicPlayerNext()
    skip(1)
    refreshViews()
    return true
end

function MusicPlayer:onMusicPlayerOpen()
    showNowPlaying()
    return true
end

function MusicPlayer:onExit()
    saveSession()
    if shared then
        UIManager:unschedule(state.shared_callback)
        keepAwake(false)
        return
    end
    stop()
end
MusicPlayer._state = state

return MusicPlayer
