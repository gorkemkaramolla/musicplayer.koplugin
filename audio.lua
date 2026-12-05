-- The pipeline belongs to KOReader, so it also goes away if KOReader exits.
local ffi = require("ffi")
ffi.cdef[[
int gst_init_check(int *argc, char ***argv, void **error);
void *gst_parse_launch(const char *description, void **error);
void *gst_bin_get_by_name(void *bin, const char *name);
void *gst_element_get_bus(void *element);
int gst_element_set_state(void *element, int state);
void *gst_bus_pop_filtered(void *bus, unsigned int types);
const void *gst_message_get_structure(void *message);
void gst_mini_object_unref(void *object);
void gst_object_unref(void *object);
void g_object_set(void *object, const char *property, ...);
void g_error_free(void *error);
int fileno(void *stream);
int getpid(void);
int dup2(int oldfd, int newfd);
int execv(const char *path, char *const argv[]);
]]

local function loadLibrary(name, major)
    for _, candidate in ipairs({ "lib" .. name .. ".so." .. major, "lib" .. name .. ".dylib", "lib" .. name .. ".so" }) do
        local ok, lib = pcall(ffi.load, candidate)
        if ok then return lib end
    end
end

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

local function curlStream(url)
    local util = require("ffi/util")
    local args = { "curl", "-fsSL", "--cacert", kindleTrustStore(), "--connect-timeout", "12", "--speed-time", "30",
        "--speed-limit", "1", "--proto", "=http,https", "--proto-redir", "=http,https", "--", url }
    local argv = ffi.new("const char *[?]", #args + 1, args)
    argv[#args] = nil
    return util.runInSubProcess(function(_, output)
        if ffi.C.dup2(output, 1) >= 0 then
            ffi.C.close(output)
            ffi.C.execv("/usr/bin/curl", ffi.cast("char **", argv))
        end
    end, true)
end

function Audio.open(path, percent, sink)
    if not initialize() then return nil, "backend" end
    local err = ffi.new("void *[1]")
    local remote = path:match("^https?://") ~= nil
    local pipe_source = remote and sink == "alsasink" and require("device").model == "KindleTouch"
    local input = pipe_source and "fdsrc name=source ! decodebin" or remote and "uridecodebin name=source" or "filesrc name=source ! decodebin"
    local pipeline = gst.gst_parse_launch(input .. " ! audioconvert ! "
        .. "audioresample ! volume name=gain ! " .. sink, err)
    if err[0] ~= nil or pipeline == nil then
        if err[0] ~= nil then glib.g_error_free(err[0]) end
        if pipeline ~= nil then gst.gst_object_unref(pipeline) end
        return nil, "pipeline"
    end
    local source = gst.gst_bin_get_by_name(pipeline, "source")
    local pid, fd
    if pipe_source then
        pid, fd = curlStream(path)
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
        gst = gst, obj = obj, pipeline = pipeline, pid = pid, fd = fd,
        gain = gst.gst_bin_get_by_name(pipeline, "gain"),
        bus = gst.gst_element_get_bus(pipeline),
    }, Audio)
    self:setVolume(percent)
    if not self:setPaused(false) then
        self:close()
        return nil, "playback"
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
    local failed = self.gst.gst_message_get_structure(msg) ~= nil
    self.gst.gst_mini_object_unref(msg)
    return failed and "error" or "end"
end

function Audio:close()
    if self.pid then
        local util = require("ffi/util")
        util.terminateSubProcess(self.pid)
        util.isSubProcessDone(self.pid, true)
    end
    self.gst.gst_element_set_state(self.pipeline, 1) -- GST_STATE_NULL
    self.gst.gst_object_unref(self.bus)
    self.gst.gst_object_unref(self.gain)
    self.gst.gst_object_unref(self.pipeline)
    if self.fd then ffi.C.close(self.fd) end
end

return Audio
