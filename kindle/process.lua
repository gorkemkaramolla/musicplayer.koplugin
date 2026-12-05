local ffi = require("ffi")
local C = ffi.C
ffi.cdef[[
int pipe(int fds[2]);
int fork(void);
int kill(int, int);
int waitpid(int, int *, int);
void _exit(int);
]]
local Process = {}

-- Give fdsrc the stdout pipe of args[1] (curl for radio, the MP4 feeder for AAC).
-- Keep the PID so stopping a stalled stream also stops that process.
function Process.spawn(args)
    local argv = ffi.new("const char *[?]", #args + 1, args)
    argv[#args] = nil
    local pipe = ffi.new("int[2]")
    if C.pipe(pipe) ~= 0 then return end
    local pid = C.fork()
    if pid == 0 then
        C.close(pipe[0])
        if C.dup2(pipe[1], 1) >= 0 then
            C.close(pipe[1])
            C.execv(args[1], ffi.cast("char **", argv))
        end
        C._exit(127)
    end
    C.close(pipe[1])
    if pid < 0 then C.close(pipe[0]); return end
    return pid, pipe[0]
end

function Process.closeCurl(pid)
    C.kill(pid, 9)
    while C.waitpid(pid, nil, 0) < 0 and ffi.errno() == 4 do end
end

return Process
