-- Commands and snapshots live on tmpfs. Both locks are released by the kernel
-- on process exit. A client holds the inbox lock only while appending a command.
local ffi = require("ffi")
local folder = debug.getinfo(1, "S").source:sub(2):match("^(.*/)") or "./"
local json = dofile(folder .. "dkjson.lua")
ffi.cdef[[
int open(const char *, int, ...);
int close(int);
int flock(int, int);
int mkdir(const char *, unsigned int);
int usleep(unsigned int);
]]
local C = ffi.C
local dir = os.getenv("MUSICPLAYER_RUN_DIR") or "/tmp/musicplayer-k5"
local IPC = { dir = dir }

function IPC.lock(name, try)
    C.mkdir(dir, 448) -- 0700
    local fd = C.open(dir .. "/" .. name, 524354, ffi.cast("int", 384)) -- O_CLOEXEC | O_RDWR | O_CREAT, 0600
    assert(fd >= 0, "cannot open music player lock")
    if C.flock(fd, try and 6 or 2) == 0 then return fd end
    local err = ffi.errno()
    C.close(fd)
    if try and err == 11 then return nil end
    error("cannot lock music player: " .. err)
end

function IPC.unlock(fd)
    C.close(fd)
end

function IPC.running()
    local fd = IPC.lock("engine.lock", true)
    if not fd then return true end
    IPC.unlock(fd)
    return false
end

-- folder defaults to the tmpfs run directory.
function IPC.read(name, folder)
    local f = io.open((folder or dir) .. "/" .. name)
    if not f then return end
    local data = f:read("*a")
    f:close()
    return json.decode(data)
end

function IPC.publish(name, data, folder)
    local path = (folder or dir) .. "/" .. name
    local f = assert(io.open(path .. ".new", "w"))
    assert(f:write(json.encode(data)))
    assert(f:close())
    assert(os.rename(path .. ".new", path))
end

function IPC.send(cmd, launcher)
    local lock = IPC.lock("inbox.lock")
    local ok, err = pcall(function()
        local f = assert(io.open(dir .. "/inbox", "a"))
        assert(f:write(json.encode(cmd), "\n"))
        assert(f:close())
        if not IPC.running() then
            local script = launcher:gsub("'", "'\\''")
            local result = os.execute("sh '" .. script .. "' worker </dev/null >>'" ..
                dir:gsub("'", "'\\''") .. "/engine.log' 2>&1 &")
            assert(result == true or result == 0, "cannot start music player")
        end
    end)
    IPC.unlock(lock)
    return ok, err
end

-- During suspend the device may freeze the worker as soon as this handler
-- returns. Give the engine time to close ALSA before handing powerd control.
function IPC.waitReleased(token)
    for _ = 1, 40 do
        local status = IPC.read("state")
        if status and status.release_token == token then return true end
        C.usleep(25000)
    end
    return false
end

return IPC
