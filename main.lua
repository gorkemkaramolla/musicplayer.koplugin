local Blitbuffer = require("ffi/blitbuffer")
local BottomContainer = require("ui/widget/container/bottomcontainer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local DocumentRegistry = require("document/documentregistry")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local InfoMessage = require("ui/widget/infomessage")
local Menu = require("ui/widget/menu")
local OverlapGroup = require("ui/widget/overlapgroup")
local ProgressWidget = require("ui/widget/progresswidget")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local bit = require("bit")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local Screen = Device.screen

local PLUGIN_DIR = debug.getinfo(1, "S").source:sub(2):match("^(.*/)")
local Audio = dofile(PLUGIN_DIR .. "audio.lua")
local MUSIC_DIR = Device:isKindle() and "/mnt/us/music"
    or G_reader_settings:readSetting("home_dir") or lfs.currentdir()
local AUDIO_EXT = { mp3 = true, wav = true }

local function fileExt(path)
    return (path:match("%.(%w+)$") or ""):lower()
end

local function isAudio(path)
    return AUDIO_EXT[fileExt(path)] == true
end

local function formatTime(seconds)
    seconds = math.max(0, math.floor(seconds))
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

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

local function scanFolder(dir)
    local tracks = {}
    if lfs.attributes(dir, "mode") ~= "directory" then return tracks end
    for name in lfs.dir(dir) do
        if isAudio(name) and name:sub(1, 1) ~= "." and lfs.attributes(dir .. "/" .. name, "mode") == "file" then
            table.insert(tracks, {
                path = dir .. "/" .. name,
                name = (name:gsub("%.%w+$", "")),
                ext = fileExt(name):upper(),
            })
        end
    end
    table.sort(tracks, function(a, b) return a.name:lower() < b.name:lower() end)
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
    }
    rawset(_G, "__musicplayer_state", state)
end

local function keepAwake(on)
    if (state.awake == true) == on then return end
    if on then UIManager:preventStandby() else UIManager:allowStandby() end
    state.awake = on
end

local function elapsed()
    if not state.started_at then return 0 end
    return (state.paused_at or os.time()) - state.started_at
end

local Online = dofile(PLUGIN_DIR .. "online.lua")
local play, startPolling, poll, startOnlineQueue

local function refreshBadge()
    if state.owner and state.owner.badge_area then
        UIManager:setDirty(state.owner.ui, "ui", state.owner.badge_refresh)
    end
end

local function stop()
    if state.audio then state.audio:close() end
    if state.polling then UIManager:unschedule(state.poll_callback) end
    state.polling = false
    state.audio, state.paused, state.started_at, state.paused_at = nil, false, nil, nil
    keepAwake(false)
    refreshBadge()
end

local function nextIndex()
    if not state.index then return nil end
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
    local message = reason == "backend" and _("Music playback requires GStreamer on this device.")
        or (state.queue[state.index] and state.queue[state.index].remote and _("Cannot open the stream. Check Wi-Fi, the station address and GStreamer network support."))
        or _("Cannot play this track. Check the audio output and installed GStreamer plugins.")
    UIManager:show(InfoMessage:new{ text = message })
end

poll = function()
    state.polling = false
    if not state.audio or state.paused then return end
    local event = state.audio:poll()
    if event then
        if event == "error" then
            stop()
            playbackError()
        else
            onTrackEnd()
        end
        if state.saver then state.saver:updateControls() end
        if state.mini and state.owner then state.owner:showMiniPlayer() end
        if state.view then state.view:rebuild() end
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

play = function(i)
    local track = state.queue[i]
    if not track then return end
    stop()
    state.index = i
    local audio, reason = Audio.open(track.path, state.volume, Device:isKindle() and "alsasink" or "autoaudiosink")
    if not audio then return playbackError(reason) end
    state.audio, state.started_at = audio, os.time()
    if not track.remote and track.duration == nil then track.duration = trackDuration(track.path) or false end
    refreshBadge()
    keepAwake(true)
    startPolling()
end

local function togglePause()
    if not state.audio then return play(state.index or 1) end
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
    keepAwake(not state.paused)
    if not state.paused then startPolling() end
end

local function skip(step)
    local n = #state.queue
    if n == 0 then return end
    if step < 0 and not state.queue[state.index or 1].live and state.audio and elapsed() > 3 then
        play(state.index) -- like Spotify: "previous" first restarts the current song
    else
        play(((state.index or 1) - 1 + step) % n + 1)
    end
end

local function changeVolume(delta)
    local volume = math.max(0, math.min(100, state.volume + delta))
    if volume == state.volume then return false end
    state.volume = volume
    G_reader_settings:saveSetting("musicplayer_volume_pct", state.volume)
    if state.audio then state.audio:setVolume(state.volume) end
    return true
end

local REPEAT_NEXT = { off = "all", all = "one", one = "off" }
local REPEAT_LABEL = { off = _("Repeat: off"), all = _("Repeat: all"), one = _("Repeat: one") }

---------------------------------------------------------------- Now playing screen

local NowPlaying = InputContainer:extend{
    covers_fullscreen = true,
}

function NowPlaying:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then self.key_events = { ClosePlayer = { { "Back" } } } end
    self:rebuild(true)
end

function NowPlaying:onClosePlayer()
    stop()
    UIManager:close(self)
    return true
end

function NowPlaying:onCloseWidget()
    if state.view == self then state.view = nil end
    UIManager:setDirty("all", "full")
end

function NowPlaying:progressPercent()
    local track = state.index and state.queue[state.index]
    if not track or not track.duration or track.duration <= 0 or not state.started_at then return 0 end
    return math.min(1, elapsed() / track.duration)
end

function NowPlaying:rebuild(no_refresh)
    local w, h = self.dimen.w, self.dimen.h
    local inner = w - 2 * Screen:scaleBySize(40)
    local track = state.index and state.queue[state.index]
    local is_playing = state.audio ~= nil and not state.paused
    local gap = VerticalSpan:new{ width = Screen:scaleBySize(14) }

    local head_button = Screen:scaleBySize(48)
    local title_bar = TitleBar:new{
        width = w - 2 * head_button,
        fullscreen = true,
        title = _("Now playing"),
        with_bottom_line = true,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self:showLibrary() end,

    }

    local title = TextWidget:new{
        text = track and track.name or _("Nothing playing"),
        face = Font:getFace("tfont", 24),
        max_width = inner,
    }
    local subtitle = TextWidget:new{
        text = track and string.format("%d / %d · %s", state.index, #state.queue, track.ext)
            or _("Tap the menu icon to pick a song"),
        face = Font:getFace("cfont", 16),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        max_width = inner,
    }

    -- Progress bar with elapsed / total time.
    self.progress_bar = ProgressWidget:new{
        width = inner,
        height = Screen:scaleBySize(8),
        percentage = self:progressPercent(),
        fillcolor = Blitbuffer.COLOR_BLACK,
        bordersize = 0,
        bgcolor = Blitbuffer.COLOR_LIGHT_GRAY,
        margin_h = 0,
        margin_v = 0,
    }
    local time_face = Font:getFace("cfont", 14)
    self.elapsed_text = TextWidget:new{ text = formatTime(elapsed()), face = time_face }
    local total_text = TextWidget:new{
        text = (track and track.duration) and formatTime(track.duration) or "--:--",
        face = time_face,
        overlap_align = "right",
    }
    self.progress_block = FrameContainer:new{
        bordersize = 0,
        padding = 0,
        VerticalGroup:new{
            self.progress_bar,
            VerticalSpan:new{ width = Screen:scaleBySize(4) },
            OverlapGroup:new{
                dimen = Geom:new{ w = inner, h = self.elapsed_text:getSize().h },
                allow_mirroring = false,
                self.elapsed_text,
                total_text,
            },
        },
    }

    -- Transport controls: ⏮  (▶/⏸)  ⏭
    local big = Screen:scaleBySize(96)
    local small = Screen:scaleBySize(80)
    local function refreshAfter(fn)
        return function()
            fn()
            self:rebuild()
        end
    end
    local controls = HorizontalGroup:new{
        align = "center",
        Button:new{
            text = "⏮", text_font_size = 34, bordersize = 0, width = small, height = small,
            callback = refreshAfter(function() skip(-1) end),
        },
        HorizontalSpan:new{ width = Screen:scaleBySize(28) },
        Button:new{
            text = is_playing and "⏸" or "▶", text_font_size = 40,
            width = big, height = big, radius = math.floor(big / 2), bordersize = Size.border.thick,
            callback = refreshAfter(togglePause),
        },
        HorizontalSpan:new{ width = Screen:scaleBySize(28) },
        Button:new{
            text = "⏭", text_font_size = 34, bordersize = 0, width = small, height = small,
            callback = refreshAfter(function() skip(1) end),
        },
    }

    -- Volume: [−] ━━━━━━━━━ [+]  86%
    local vol_btn = Screen:scaleBySize(56)
    local vol_label = TextWidget:new{
        text = "100%",
        face = Font:getFace("cfont", 16),
    }
    local vol_gap = Screen:scaleBySize(10)
    local label_size = Geom:new{ w = vol_label:getSize().w, h = vol_label:getSize().h }
    vol_label:setText(state.volume .. "%")
    local function adjustVolume(delta)
        if not changeVolume(delta) then return end
        vol_label:setText(state.volume .. "%")
        self.volume_bar:setPercentage(state.volume / 100)
        UIManager:setDirty(self, "ui", self.volume_block.dimen)
    end
    local volume_row = HorizontalGroup:new{
        align = "center",
        Button:new{
            text = "−", text_font_size = 26, width = vol_btn, height = vol_btn,
            radius = math.floor(vol_btn / 2), bordersize = Size.border.button,
            callback = function() adjustVolume(-10) end,
        },
        HorizontalSpan:new{ width = vol_gap },
        ProgressWidget:new{
            width = inner - 2 * vol_btn - 3 * vol_gap - label_size.w,
            height = Screen:scaleBySize(8),
            percentage = state.volume / 100,
            fillcolor = Blitbuffer.COLOR_BLACK,
            bgcolor = Blitbuffer.COLOR_LIGHT_GRAY,
            bordersize = 0,
            margin_h = 0,
            margin_v = 0,
        },
        HorizontalSpan:new{ width = vol_gap },
        Button:new{
            text = "+", text_font_size = 26, width = vol_btn, height = vol_btn,
            radius = math.floor(vol_btn / 2), bordersize = Size.border.button,
            callback = function() adjustVolume(10) end,
        },
        HorizontalSpan:new{ width = vol_gap },
        CenterContainer:new{ dimen = label_size, vol_label },
    }
    self.volume_bar = volume_row[3]
    self.volume_block = FrameContainer:new{ padding = 0, bordersize = 0, volume_row }

    -- Repeat / Library / Stop
    local third = math.floor((inner - 2 * vol_gap) / 3)
    local function pill(text, callback)
        return Button:new{
            text = text, text_font_size = 16, width = third,
            radius = Screen:scaleBySize(20), bordersize = Size.border.button,
            callback = callback,
        }
    end
    local options_row = HorizontalGroup:new{
        pill(REPEAT_LABEL[state.repeat_mode], refreshAfter(function()
            state.repeat_mode = REPEAT_NEXT[state.repeat_mode]
            G_reader_settings:saveSetting("musicplayer_repeat", state.repeat_mode)
        end)),
        HorizontalSpan:new{ width = vol_gap },
        pill(_("Library"), function() self:showLibrary() end),
        HorizontalSpan:new{ width = vol_gap },
        pill(_("Stop & close"), function() self:onClosePlayer() end),
    }

    local upcoming = state.repeat_mode == "one" and state.index or nextIndex()
    local up_next = TextWidget:new{
        text = upcoming and (_("Up next: ") .. state.queue[upcoming].name) or _("Up next: nothing"),
        face = Font:getFace("cfont", 15),
        fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        max_width = inner,
    }

    self[1] = FrameContainer:new{
        width = w,
        height = h,
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        VerticalGroup:new{
            align = "center",
            HorizontalGroup:new{
                title_bar,
                Button:new{ text = "−", width = head_button, height = head_button, bordersize = 0,
                    callback = function() UIManager:close(self) end },
                Button:new{ icon = "close", width = head_button, height = head_button, bordersize = 0,
                    callback = function() self:onClosePlayer() end },
            },
            VerticalSpan:new{ width = Screen:scaleBySize(20) },
            title,
            VerticalSpan:new{ width = Screen:scaleBySize(4) },
            subtitle,
            gap,
            self.progress_block,
            gap,
            controls,
            gap,
            self.volume_block,
            gap,
            options_row,
            gap,
            up_next,
        },
    }
    if not no_refresh then
        UIManager:setDirty(self, "ui")
    end
end

function NowPlaying:refreshProgress()
    self.progress_bar:setPercentage(self:progressPercent())
    self.elapsed_text:setText(formatTime(elapsed()))
    UIManager:setDirty(self, function() return "fast", self.progress_block.dimen end)
end

local function showLibrary(folder)
    local tracks = folder and scanFolder(MUSIC_DIR) or state.queue
    if #tracks == 0 then tracks = scanFolder(MUSIC_DIR) end
    local menu
    local items = {}
    for i, track in ipairs(tracks) do
        local current = state.audio and state.queue[state.index].path == track.path
        table.insert(items, {
            text = (current and "▶  " or "") .. track.name,
            mandatory = track.ext,
            bold = current or nil,
            callback = function()
                UIManager:close(menu)
                state.queue = tracks
                play(i)
                if state.view then state.view:rebuild() end
            end,
        })
    end
    if #items == 0 then
        table.insert(items, { text = _("Open an MP3 or WAV in the file browser, or add songs to this folder."), dim = true })
    end
    local function onlineItem(text, method)
        items[#items + 1] = { text = text, callback = function()
            UIManager:close(menu)
            Online[method](function(list, i) startOnlineQueue(list, i, not state.view) end)
        end }
    end
    onlineItem(_("Internet radio"), "radio")
    onlineItem(_("Search music on Audius"), "search")
    menu = Menu:new{
        title = _("Library"),
        subtitle = tracks[1] and tracks[1].remote and tracks[1].ext
            or (tracks[1] and tracks[1].path:match("^(.*)/") or MUSIC_DIR),
        item_table = items,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
    }
    UIManager:show(menu)
end

function NowPlaying:showLibrary()
    showLibrary(false)
end

-- Paint only the clock and transport. KOReader owns the photograph beneath them.
local GestureRange = require("ui/gesturerange")
local ImageWidget = require("ui/widget/imagewidget")
local MusicScreen = InputContainer:extend{ modal = true, covers_fullscreen = false }
local Transport = InputContainer:extend{}

local function icon(name, size)
    return ImageWidget:new{ file = PLUGIN_DIR .. "icons/" .. name .. ".svg",
        width = size, height = size, alpha = true }
end

function Transport:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self[1] = CenterContainer:new{ dimen = self.dimen, self.image }
    self.ges_events = { Activate = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end

function Transport:onActivate()
    self.action()
    return true
end

local function setKindleInputLock(locked)
    for _, path in ipairs({ "/proc/touch", "/proc/whitney_button" }) do
        local f = io.open(path, "w")
        if f then f:write(locked and "lock" or "unlock"); f:close() end
    end
end

function MusicScreen:init()
    local w, h = Screen:getWidth(), Screen:getHeight()
    local scale = function(n) return Screen:scaleBySize(n) end
    self.dimen = Geom:new{ x = 0, y = 0, w = w, h = h }
    local white, dark = Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_GRAY_3
    local width = math.min(math.floor(w * 0.8), scale(480))
    local disc = math.min(scale(48), math.floor(width / 6))
    local content = width - disc - scale(56)
    self.title = TextWidget:new{ text = "", face = Font:getFace("tfont", 18),
        max_width = content, fgcolor = white }
    local function button(name, action)
        return Transport:new{ width = math.floor(content / 4), height = scale(44),
            image = icon(name, scale(22)), action = function()
                action()
                self:updateControls()
            end }
    end
    self.toggle = button("pause", togglePause)
    self.play_image = icon("play", scale(22))
    self.pause_image = self.toggle.image
    local controls = HorizontalGroup:new{
        button("previous", function() skip(-1) end), self.toggle,
        button("next", function() skip(1) end), button("stop", stop),
    }
    self.card = FrameContainer:new{ background = dark, bordersize = 0, radius = scale(42),
        padding = scale(7), padding_left = scale(22), padding_right = scale(22),
        HorizontalGroup:new{ align = "center", icon("record", disc), HorizontalSpan:new{ width = scale(12) },
            VerticalGroup:new{ align = "center",
                CenterContainer:new{ dimen = Geom:new{ w = content, h = scale(28) }, self.title }, controls },
        },
    }
    self.clock = TextWidget:new{ text = os.date("%H:%M"), face = Font:getFace("cfont", 30), fgcolor = white }
    self.clock_frame = FrameContainer:new{ background = dark, radius = scale(18), bordersize = 0,
        padding = scale(4), padding_left = scale(12), padding_right = scale(12),
        CenterContainer:new{ dimen = Geom:new{ w = scale(100), h = scale(40) }, self.clock },
    }
    self[1] = OverlapGroup:new{ dimen = self.dimen,
        CenterContainer:new{ dimen = Geom:new{ w = w, h = math.floor(h * 0.24) }, self.clock_frame },
        BottomContainer:new{ dimen = self.dimen, VerticalGroup:new{
            align = "center", self.card, VerticalSpan:new{ width = scale(26) },
        } },
    }
    self:updateControls(true)
    self.tick = function()
        if state.saver ~= self then return end
        self.clock:setText(os.date("%H:%M"))
        UIManager:setDirty(self, "ui", self.clock_frame.dimen)
        UIManager:scheduleIn(60 - tonumber(os.date("%S")), self.tick)
    end
    UIManager:scheduleIn(60 - tonumber(os.date("%S")), self.tick)
end

function MusicScreen:updateControls(initial)
    local track = state.queue[state.index]
    self.title:setText(track and track.name or _("Nothing playing"))
    self.toggle[1][1] = state.audio and not state.paused and self.pause_image or self.play_image
    if not initial then UIManager:setDirty(self, "ui", self.card.dimen) end
end

-- Consume unhandled gestures so a tap on the wallpaper cannot reach the reader.
function MusicScreen:onGesture(gesture)
    if not self.native and gesture and gesture.ges == "tap" then UIManager:close(self) end
    return true
end

function MusicScreen:onKeyPress(key)
    if self.native and key:match({ "Home" }) then
        os.execute("lipc-set-prop -i com.lab126.powerd wakeUp 1")
    elseif not self.native then
        UIManager:close(self)
    end
    return true
end

function MusicScreen:onCloseWidget()
    UIManager:unschedule(self.tick)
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
        saver.renew = function()
            if state.saver ~= saver then return end
            if state.audio and not state.paused then
                os.execute("lipc-set-prop -i com.lab126.powerd deferSuspend 60")
                UIManager:scheduleIn(30, saver.renew)
            else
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
function MusicPlayer:installBadge()
    local host = self.ui
    local paint, dispatch = host.paintTo, host.handleEvent
    local scale = function(n) return Screen:scaleBySize(n) end
    local height = scale(42)
    local button = scale(42)
    local white = Blitbuffer.COLOR_WHITE
    local title = TextWidget:new{ text = "", face = Font:getFace("cfont", 15), fgcolor = white,
        max_width = scale(134) }
    local function pill(child)
        return FrameContainer:new{ background = Blitbuffer.COLOR_GRAY_3, bordersize = 0,
            padding = 0, radius = math.floor(height / 2), child }
    end
    local function cell(width, child)
        return CenterContainer:new{ dimen = Geom:new{ w = width, h = height }, child }
    end
    local idle = pill(cell(button, icon("record", scale(20))))
    local playing = pill(HorizontalGroup:new{
        cell(button, icon("record", scale(20))), cell(scale(138), title), cell(button, icon("next", scale(20))),
    })
    local function visible()
        return not state.saver and not Device.screen_saver_mode
            and G_reader_settings:readSetting("musicplayer_badge", true)
    end
    host.paintTo = function(ui, bb, x, y)
        paint(ui, bb, x, y)
        local badge = state.audio and playing or idle
        local size = badge:getSize()
        local right = x + Screen:getWidth() - scale(28)
        self.badge_area = Geom:new{ x = right - size.w, y = y + Screen:getHeight() - height - scale(16),
            w = size.w, h = height }
        -- Both sizes share the same trailing edge. Clear the entire previous pill on stop.
        self.badge_refresh = Geom:new{ x = right - playing:getSize().w, y = self.badge_area.y,
            w = playing:getSize().w, h = height }
        state.owner = self
        if visible() then
            local name = state.audio and state.queue[state.index].name or ""
            if title.text ~= name then title:setText(name) end
            badge:paintTo(bb, self.badge_area.x, self.badge_area.y)
        end
    end
    host.handleEvent = function(ui, event)
        local g = event.handler == "onGesture" and event.args[1]
        local r = self.badge_area
        if g and g.ges == "tap" and visible() and r and g.pos
                and g.pos.x >= r.x and g.pos.x < r.x + r.w and g.pos.y >= r.y and g.pos.y < r.y + r.h then
            if state.audio and g.pos.x >= r.x + r.w - button then skip(1) else self:showMiniPlayer() end
            return true
        end
        return dispatch(ui, event)
    end
end

function MusicPlayer:showMiniPlayer()
    if state.mini then UIManager:close(state.mini) end
    local dialog
    local function open(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    local function control(name, fn)
        return Transport:new{ width = Screen:scaleBySize(54), height = Screen:scaleBySize(48),
            image = icon(name, Screen:scaleBySize(22)), action = open(function()
                fn()
                self:showMiniPlayer()
            end) }
    end
    local track = state.queue[state.index]
    dialog = require("ui/widget/buttondialog"):new{
        title = state.audio and track.name or _("Music player"), title_align = "center",
        width_factor = 0.8,
        anchor = function() return { y = self.badge_area.y - Screen:scaleBySize(4) } end,
        buttons = {
            { { text = _("Library"), callback = open(function() showLibrary(true) end) },
              { text = _("Queue"), callback = open(function() showLibrary(false) end) },
              { text = _("Radio"), callback = open(function() self:showRadio(true) end) } },
            { { text = _("Search Audius"), callback = open(function() self:searchMusic(true) end) },
              { text = _("Full player"), callback = open(function() self:showNowPlaying() end) } },
        },
    }
    if state.audio then
        local row = HorizontalGroup:new{
            control("previous", function() skip(-1) end),
            control(state.paused and "play" or "pause", togglePause),
            control("next", function() skip(1) end),
            control("stop", stop),
            Transport:new{ width = Screen:scaleBySize(54), height = Screen:scaleBySize(48),
                image = icon("minimize", Screen:scaleBySize(22)), action = function() UIManager:close(dialog) end },
        }
        dialog:addWidget(FrameContainer:new{ background = Blitbuffer.COLOR_GRAY_3, radius = Screen:scaleBySize(18),
            bordersize = 0, padding = 0, row })
    end
    local close = dialog.onCloseWidget
    dialog.onCloseWidget = function(widget)
        if state.mini == widget then state.mini = nil end
        if close then close(widget) end
    end
    state.mini = dialog
    UIManager:show(dialog)
end

function MusicPlayer:init()
    self:installBadge()
    self.ui.menu:registerToMainMenu(self)
    -- Let the file browser open MP3/WAV files with this player (shown in "Open with…" too).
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
    G_reader_settings:saveSetting("provider", associations)
end

-- The file browser only lists files it can open as books; make it list songs too.
function MusicPlayer:onPathChanged()
    local chooser = self.ui.file_chooser
    if not chooser or chooser.musicplayer_filter then return end
    local original = chooser.file_filter
    chooser.file_filter = function(file)
        return isAudio(file) or original == nil or original(file)
    end
    chooser.musicplayer_filter = true
    UIManager:nextTick(function() chooser:refreshPath() end)
end

function MusicPlayer:isFileTypeSupported(file)
    return isAudio(file)
end

function MusicPlayer:openFile(file)
    state.queue = scanFolder(file:match("^(.*)/") or MUSIC_DIR)
    for i, track in ipairs(state.queue) do
        if track.path == file then
            play(i)
            break
        end
    end
    self:showNowPlaying()
end

function MusicPlayer:showNowPlaying()
    if #state.queue == 0 then state.queue = scanFolder(MUSIC_DIR) end
    if state.view then UIManager:close(state.view) end
    state.view = NowPlaying:new{}
    UIManager:show(state.view)
end

startOnlineQueue = function(tracks, index, keep_reading)
    state.queue = tracks
    play(index)
    if state.audio and not keep_reading then MusicPlayer:showNowPlaying() end
end

function MusicPlayer:showRadio(keep_reading)
    Online.radio(function(list, i) startOnlineQueue(list, i, keep_reading) end)
end

function MusicPlayer:searchMusic(keep_reading)
    Online.search(function(list, i) startOnlineQueue(list, i, keep_reading) end)
end

function MusicPlayer:onSuspend()
    if Device.model ~= "KindleTouch" or not Device:supportsScreensaver() or not state.audio
            or not G_reader_settings:readSetting("musicplayer_screen_on_lock", true) then return end
    UIManager:nextTick(function()
        if Device.screen_saver_mode then showMusicScreen(true) end
    end)
end

function MusicPlayer:onResume()
    if state.saver and state.saver.native then
        UIManager:close(state.saver)
        -- The Kindle home screen can repaint after KOReader receives the wake event.
        UIManager:scheduleIn(2, function()
            if not Device.screen_saver_mode then UIManager:setDirty("all", "full") end
        end)
    end
end

function MusicPlayer:addToMainMenu(menu_items)
    menu_items.musicplayer = {
        text = _("Music player"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local items = { { text = _("Open player"), callback = function() self:showNowPlaying() end } }
            if state.audio then
                items[1].text = _("Now playing") .. " · " .. state.queue[state.index].name
                table.insert(items, { text = state.paused and _("Resume") or _("Pause"), callback = togglePause })
                if Device.model ~= "KindleTouch" then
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
function MusicPlayer:onExit()
    stop()
end
MusicPlayer._state = state

return MusicPlayer
