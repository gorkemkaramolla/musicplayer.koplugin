local ffi = require("ffi")
local json = require("dkjson")
local ipc = require("ipc")
local Audio = require("audio")
local process = require("process")
local owner = ipc.lock("engine.lock", true)
if not owner then return end

-- The run directory is tmpfs; the session copy on flash survives a reboot.
local DATA = os.getenv("MUSICPLAYER_DATA_DIR") or "data"
local state = ipc.read("state")
local saved = ipc.read("queue")
local queue = saved and saved.tracks or {}
if not state then
    state = { volume = 100, repeat_mode = "off", revision = 0 }
    local session = ipc.read("session", DATA)
    if session and type(session.queue) == "table" and session.queue[session.index or 0] then
        queue = session.queue
        state.index, state.offset, state.status = session.index, session.offset, "released"
        state.volume, state.repeat_mode = session.volume or 100, session.repeat_mode or "off"
        state.queue_revision = 1
        ipc.publish("queue", { revision = 1, tracks = queue })
    end
end
local audio, renew_at, save_at, check_at
math.randomseed(os.time())

local function position()
    return state.started and math.max(0, os.time() - state.started) or state.offset or 0
end

local function persist()
    if not queue[state.index or 0] then return end
    local live = queue[state.index].live
    pcall(ipc.publish, "session", { queue = queue, index = state.index, volume = state.volume,
        repeat_mode = state.repeat_mode, offset = not live and position() or nil }, DATA)
    save_at = os.time() + 60
end

local function publish()
    state.revision = state.revision + 1
    ipc.publish("state", state)
    persist()
end

-- Powerd leaves "active" when the screen saver starts; the CPU may sleep soon after.
local function screenOff()
    local p = io.popen("lipc-get-prop com.lab126.powerd state 2>/dev/null")
    if not p then return false end
    local value = p:read("*l")
    p:close()
    return value ~= nil and value ~= "active"
end

local function close()
    if audio then audio:close(); audio = nil end
    state.started, state.status, state.offset = nil, "stopped", nil
end

-- A paused pipeline that sleeps with the device cannot close the sound card
-- afterwards, so close it and keep the position for the next toggle.
local function release()
    local offset = position()
    close()
    local track = queue[state.index or 0]
    if track and not track.live then state.offset, state.status = offset, "released" end
end

-- The song after `index`: a random other one with shuffle, else the next in line.
local function following(index)
    if state.shuffle and #queue > 1 then
        local pick
        repeat pick = math.random(#queue) until pick ~= index
        return pick
    end
    if index < #queue then return index + 1 end
    if state.repeat_mode == "all" then return 1 end
end

local function start(index, offset)
    local track = queue[index]
    if not track then return end
    close()
    state.index = index
    local reason
    audio, reason = Audio.open(track.path, state.volume, "alsasink", offset, process)
    if audio then
        state.started, state.status = os.time() - math.floor(offset or 0), "playing"
    else
        state.error = reason or "playback"
    end
end

local function command(c)
    state.error = nil
    local action = c.action
    if action == "load" and c.queue and c.queue[c.index] then
        queue = c.queue
        state.queue_revision = state.revision + 1
        ipc.publish("queue", { revision = state.queue_revision, tracks = queue })
        if c.volume then state.volume = c.volume end
        if c.repeat_mode then state.repeat_mode = c.repeat_mode end
        if c.shuffle ~= nil then state.shuffle = c.shuffle end
        start(c.index, c.offset)
    elseif action == "toggle" then
        if not audio then
            start(state.index or 1, state.offset)
        else
            local pause = state.status == "playing"
            local offset = position()
            if audio:setPaused(pause) then
                state.status = pause and "paused" or "playing"
                state.started = not pause and os.time() - offset or nil
                state.offset = pause and offset or nil
                if pause then state.sleep_at = nil end
            else
                close()
                state.error = "playback"
            end
        end
    elseif (action == "next" or action == "previous") and #queue > 0 then
        local index = state.index or 1
        local step = action == "next" and 1 or -1
        if step == -1 and audio and not queue[index].live and position() > 3 then step = 0 end
        if step == 1 and state.shuffle and #queue > 1 then
            start(following(index))
        else
            start((index - 1 + step) % #queue + 1)
        end
    elseif action == "volume" then
        state.volume = math.max(0, math.min(100, c.value or state.volume + (c.delta or 0)))
        if audio then audio:setVolume(state.volume) end
    elseif action == "repeat" then
        state.repeat_mode = c.mode
    elseif action == "shuffle" then
        state.shuffle = c.on and true or nil
    elseif action == "sleep" then
        state.sleep_at = (c.minutes or 0) > 0 and os.time() + c.minutes * 60 or nil
    elseif action == "seek" and queue[state.index or 0] then
        -- Playing goes on from the new second; otherwise only the position moves.
        if state.status == "playing" then
            start(state.index, c.offset)
        else
            close()
            state.offset, state.status = math.max(0, c.offset or 0), "released"
        end
    elseif action == "release" and audio then
        release()
    elseif action == "stop" then
        close()
        state.sleep_at = nil
    end
    if action == "release" then state.release_token = c.token end
    publish()
end

-- A dead worker cannot still own a pipeline. Keep its last selection and position.
if state.status == "playing" or state.status == "paused" then release() end
publish()
while true do
    local lock = ipc.lock("inbox.lock")
    local inbox = ipc.dir .. "/inbox"
    local batch = ipc.dir .. "/batch"
    local ready = os.rename(inbox, batch)
    if not ready and not audio then
        ipc.unlock(owner)
        ipc.unlock(lock)
        break
    end
    ipc.unlock(lock)
    if ready then
        for line in io.lines(batch) do
            local c = json.decode(line)
            -- One malformed command must not stop the music.
            local ok, err = pcall(command, c or {})
            if not ok then io.stderr:write("musicplayer: command failed: ", tostring(err), "\n") end
        end
        os.remove(batch)
    end
    if audio and state.status == "playing" then
        local event, reason = audio:poll()
        if event then
            local index = state.index
            if event == "error" then close(); state.error = reason or "playback"
            elseif queue[index].live then close()
            elseif state.repeat_mode == "one" then start(index)
            else
                local after = following(index)
                if after then start(after) else close() end
            end
            publish()
        end
        if state.status == "playing" and os.time() >= (renew_at or 0) then
            -- powerd rejects deferSuspend while the reader is active.
            os.execute('test "$(lipc-get-prop com.lab126.powerd state)" = active || '
                .. 'lipc-set-prop -i com.lab126.powerd deferSuspend 60')
            renew_at = os.time() + 30
        end
        if os.time() >= (save_at or 0) then persist() end
        -- Sleep timer: stop like a pause, but free the sound card at once.
        if state.sleep_at and os.time() >= state.sleep_at then
            state.sleep_at = nil
            release()
            publish()
        end
    elseif audio and state.status == "paused" and os.time() >= (check_at or 0) then
        -- Nobody else releases the card when KOReader is closed.
        check_at = os.time() + 2
        if screenOff() then release(); publish() end
    end
    if audio then ffi.C.usleep(state.status == "playing" and 200000 or 500000) end
end
