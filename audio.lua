-- The process that opens the pipeline owns the audio device until close().
local ffi = require("ffi")
ffi.cdef[[
int gst_init_check(int *argc, char ***argv, void **error);
void *gst_parse_launch(const char *description, void **error);
void *gst_bin_get_by_name(void *bin, const char *name);
void *gst_element_get_bus(void *element);
int gst_element_set_state(void *element, int state);
int gst_element_get_state(void *element, int *state, int *pending, uint64_t timeout);
int gst_element_seek_simple(void *element, int format, int flags, int64_t position);
void gst_message_parse_error(void *message, void **error, char **debug);
uint32_t gst_resource_error_quark(void);
void *gst_bus_pop_filtered(void *bus, unsigned int types);
const void *gst_message_get_structure(void *message);
void gst_mini_object_unref(void *object);
void gst_object_unref(void *object);
void g_object_set(void *object, const char *property, ...);
void g_error_free(void *error);
void g_free(void *mem);
int fileno(void *stream);
int getpid(void);
int dup2(int oldfd, int newfd);
int execv(const char *path, char *const argv[]);
long readlink(const char *path, char *buf, size_t size);
]]

local DIR = debug.getinfo(1, "S").source:sub(2):match("^(.*/)") or "./"

local function loadLibrary(name, major)
    for _, candidate in ipairs({ "lib" .. name .. ".so." .. major, "lib" .. name .. ".dylib", "lib" .. name .. ".so" }) do
        local ok, lib = pcall(ffi.load, candidate)
        if ok then return lib end
    end
end

local has_logger, logger = pcall(require, "logger")
if not has_logger then logger = { warn = print } end

local Audio = {}
Audio.__index = Audio

-- Keep the initialized libraries loaded between tracks.
local gst, obj, glib
local function initialize()
    if gst then return true end
    local core = loadLibrary("gstreamer-1.0", 0) or loadLibrary("gstreamer-0.10", 0)
    obj = loadLibrary("gobject-2.0", 0)
    glib = loadLibrary("glib-2.0", 0)
    if not (core and obj and glib) or core.gst_init_check(nil, nil, nil) == 0 then return false end
    gst = core
    return true
end

-- Kindle Touch ships fdsrc and curl, but no GStreamer HTTP source.
local ca_file, ca_path
local function kindleTrustStore()
    if ca_path then return ca_path end
    -- The stock OpenSSL cannot build every cross-signed chain from KOReader's
    -- newer roots alone. Keep both device trust stores in an anonymous file.
    local combined = io.tmpfile()
    if not combined then return "data/ca-bundle.crt" end
    for _, path in ipairs({ "/etc/ssl/certs/ca-certificates.crt", "data/ca-bundle.crt" }) do
        local file = io.open(path, "rb")
        if file then
            for block in function() return file:read(16384) end do combined:write(block) end
            combined:write("\n")
            file:close()
        end
    end
    combined:flush()
    ca_file = combined
    ca_path = string.format("/proc/%d/fd/%d", ffi.C.getpid(), ffi.C.fileno(ca_file))
    return ca_path
end

-- Run argv[1] with its stdout on a pipe; returns the PID and the read end.
local function spawnLocal(args)
    local util = require("ffi/util")
    local argv = ffi.new("const char *[?]", #args + 1, args)
    argv[#args] = nil
    return util.runInSubProcess(function(_, output)
        if ffi.C.dup2(output, 1) >= 0 then
            ffi.C.close(output)
            ffi.C.execv(args[1], ffi.cast("char **", argv))
        end
    end, true)
end

local function curlArgs(url, ca)
    return { "/usr/bin/curl", "-fsSL", "--cacert", ca, "--connect-timeout", "12", "--speed-time", "30",
        "--speed-limit", "1", "--proto", "=http,https", "--proto-redir", "=http,https", "--", url }
end

-- The LuaJIT running this code, to start the MP4 feeder with.
local function luajit()
    local buf = ffi.new("char[512]")
    local n = ffi.C.readlink("/proc/self/exe", buf, 511)
    return n > 0 and ffi.string(buf, n) or nil
end

local MP4 = { m4a = true, m4b = true, mp4 = true }

-- A typedef would break the second dofile of this module (KOReader reloads plugins).
local GErrorPtr = ffi.typeof("struct { uint32_t domain; int code; char *message; } *")

-- Log GStreamer's own reason: "Cannot play" alone cannot be diagnosed.
-- Returns "busy" when another pipeline still holds the sound card.
local function logError(where, gerror)
    local e = ffi.cast(GErrorPtr, gerror)
    logger.warn("musicplayer:", where, e.code, e.message ~= nil and ffi.string(e.message) or "")
    local busy = e.domain == gst.gst_resource_error_quark() and e.code == 4 -- GST_RESOURCE_ERROR_BUSY
    glib.g_error_free(gerror)
    return busy and "busy" or nil
end

local function takeBusError(bus)
    local msg = gst.gst_bus_pop_filtered(bus, 2) -- GST_MESSAGE_ERROR
    if msg == nil then return end
    local err, debug = ffi.new("void *[1]"), ffi.new("char *[1]")
    gst.gst_message_parse_error(msg, err, debug)
    if debug[0] ~= nil then
        logger.warn("musicplayer: gst debug:", ffi.string(debug[0]))
        glib.g_free(debug[0])
    end
    local reason = err[0] ~= nil and logError("gst error", err[0])
    gst.gst_mini_object_unref(msg)
    return reason
end

-- offset (seconds) resumes a local track where it was released.
function Audio.open(path, percent, sink, offset, runtime)
    if not initialize() then return nil, "backend" end
    local err = ffi.new("void *[1]")
    local remote = path:match("^https?://") ~= nil
    local kindle = sink == "alsasink" and (runtime ~= nil or require("device").model == "KindleTouch")
    -- The Kindle Touch's AAC decoder takes ADTS only; mp4adts.lua turns MP4 frames into ADTS.
    local mp4 = kindle and not remote and MP4[(path:match("%.(%w+)$") or ""):lower()]
    local pipe_source = kindle and (remote or mp4)
    local input = pipe_source and "fdsrc name=source ! decodebin" or remote and "uridecodebin name=source" or "filesrc name=source ! decodebin"
    local pipeline = gst.gst_parse_launch(input .. " ! audioconvert ! "
        .. "audioresample ! volume name=gain ! " .. sink, err)
    if err[0] ~= nil or pipeline == nil then
        if err[0] ~= nil then logError("pipeline", err[0]) end
        if pipeline ~= nil then gst.gst_object_unref(pipeline) end
        return nil, "pipeline"
    end
    local source = gst.gst_bin_get_by_name(pipeline, "source")
    local pid, fd
    if pipe_source then
        local exe = mp4 and luajit()
        local args = mp4 and exe and { exe, DIR .. "mp4adts.lua", path, tostring(math.floor(offset or 0)) }
            or not mp4 and curlArgs(path, kindleTrustStore())
        if args then pid, fd = (runtime and runtime.spawn or spawnLocal)(args) end
        if not pid then
            gst.gst_object_unref(source)
            gst.gst_object_unref(pipeline)
            return nil, "pipeline"
        end
        obj.g_object_set(source, "fd", ffi.cast("int", fd), nil)
    else
        obj.g_object_set(source, remote and "uri" or "location", path, nil)
    end
    gst.gst_object_unref(source)
    local self = setmetatable({
        gst = gst, obj = obj, pipeline = pipeline, pid = pid, fd = fd, runtime = runtime,
        gain = gst.gst_bin_get_by_name(pipeline, "gain"),
        bus = gst.gst_element_get_bus(pipeline),
    }, Audio)
    self:setVolume(percent)
    if offset and offset > 0 and not pipe_source and self:setPaused(true) then
        -- Seeking needs a prerolled pipeline; wait at most 3 s for it.
        gst.gst_element_get_state(pipeline, nil, nil, 3000000000ULL)
        gst.gst_element_seek_simple(pipeline, 3, 5, offset * 1000000000LL) -- TIME, FLUSH | KEY_UNIT
    end
    if not self:setPaused(false) then
        local reason = takeBusError(self.bus)
        self:close()
        return nil, reason or "playback"
    end
    return self
end

function Audio:setVolume(percent)
    self.obj.g_object_set(self.gain, "volume", (percent / 100) ^ 2, nil)
end

function Audio:setPaused(paused)
    return self.gst.gst_element_set_state(self.pipeline, paused and 3 or 4) ~= 0
end

function Audio:poll()
    -- EOS (1) carries no structure. ERROR (2) carries the diagnostic structure.
    local msg = self.gst.gst_bus_pop_filtered(self.bus, 3)
    if msg == nil then return end
    local failed, reason = self.gst.gst_message_get_structure(msg) ~= nil, nil
    if failed then
        local err = ffi.new("void *[1]")
        gst.gst_message_parse_error(msg, err, nil)
        reason = err[0] ~= nil and logError("gst error", err[0]) or nil
    end
    self.gst.gst_mini_object_unref(msg)
    if failed then return "error", reason end
    return "end"
end

function Audio:close()
    if self.pid and self.runtime then
        self.runtime.closeCurl(self.pid)
    elseif self.pid then
        local util = require("ffi/util")
        util.terminateSubProcess(self.pid)
        util.isSubProcessDone(self.pid, true)
    end
    if self.gst.gst_element_set_state(self.pipeline, 1) == 0 then -- GST_STATE_NULL failed
        -- The sink keeps the sound card open; every later track then fails as "busy".
        logger.warn("musicplayer: pipeline did not release the audio device")
    end
    self.gst.gst_object_unref(self.bus)
    self.gst.gst_object_unref(self.gain)
    self.gst.gst_object_unref(self.pipeline)
    if self.fd then ffi.C.close(self.fd) end
end

return Audio
