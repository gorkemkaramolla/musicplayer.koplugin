-- Writes the AAC frames of an MP4 file to stdout as ADTS, for decoders that need it.
-- Usage: luajit mp4adts.lua <file> [start seconds]
local Mp4 = dofile((arg[0]:match("^(.*/)") or "./") .. "mp4.lua")
local info = Mp4.open(arg[1])
if not info then os.exit(1) end
io.stdout:setvbuf("full")
Mp4.stream(info, tonumber(arg[2]) or 0, function(bytes) return io.stdout:write(bytes) ~= nil end)
