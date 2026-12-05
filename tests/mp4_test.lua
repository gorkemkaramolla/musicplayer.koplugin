-- Run from the repository root: luajit tests/mp4_test.lua
local Mp4 = dofile("mp4.lua")

local function be(n, width)
    local out = {}
    for i = width, 1, -1 do out[i] = string.char(n % 256); n = math.floor(n / 256) end
    return table.concat(out)
end
local function box(kind, ...) local body = table.concat({ ... }); return be(#body + 8, 4) .. kind .. body end
local function full(kind, ...) return box(kind, "\0\0\0\0", ...) end

-- Three AAC-LC frames, 44.1 kHz stereo: 1024 samples each at a timescale of 44100.
local frames = { "AAAA", "BBBBBB", "CC" }
local mdat_body = table.concat(frames)
local esds = full("esds",
    "\3\25", "\0\1\0",                                -- ES descriptor, ES_ID, flags
    "\4\17", "\64\21\0\0\0", "\0\0\0\0", "\0\0\0\0",  -- decoder config: AAC, audio stream
    "\5\2", "\18\16")                                  -- AudioSpecificConfig: LC, 44.1 kHz, 2 channels
local mp4a = box("mp4a", ("\0"):rep(6), "\0\1", ("\0"):rep(8), "\0\2\0\16\0\0\0\0", be(44100 * 65536, 4), esds)
local function moov(mdat_at)
    return box("moov",
        box("trak", box("mdia",
            full("mdhd", be(0, 4), be(0, 4), be(44100, 4), be(3072, 4), "\0\0\0\0"),
            full("hdlr", "\0\0\0\0", "soun", ("\0"):rep(12), "\0"),
            box("minf", box("stbl",
                full("stsd", be(1, 4), mp4a),
                full("stsz", be(0, 4), be(3, 4), be(4, 4), be(6, 4), be(2, 4)),
                full("stsc", be(1, 4), be(1, 4), be(3, 4), be(1, 4)),
                full("stco", be(1, 4), be(mdat_at, 4)))))),
        box("udta", full("meta", box("ilst",
            box("\169nam", box("data", "\0\0\0\1\0\0\0\0", "Clair de lune")),
            box("\169ART", box("data", "\0\0\0\1\0\0\0\0", "Claude Debussy")),
            box("covr", box("data", "\0\0\0\13\0\0\0\0", "JPEGDATA"))))))
end
local ftyp = box("ftyp", "M4A ", "\0\0\0\0")
local head = ftyp .. moov(0)
local file = ftyp .. moov(#head + 8) .. box("mdat", mdat_body)

local path = os.tmpname()
local f = assert(io.open(path, "wb")); f:write(file); f:close()

local info = assert(Mp4.open(path))
assert(info.rate == 44100 and info.channels == 2 and info.profile == 1, "audio config")
assert(math.abs(Mp4.duration(path) - 3072 / 44100) < 1e-9, "duration")

local out = {}
Mp4.stream(info, 0, function(bytes) out[#out + 1] = bytes end)
assert(#out == 3, "three frames")
for i, frame in ipairs(out) do
    local a, b, c, d, e = frame:byte(1, 5)
    assert(a == 0xFF and b == 0xF1, "ADTS sync")
    assert(c == 1 * 64 + 4 * 4 + 0, "profile, rate index, channels")
    local len = (d % 4) * 2048 + e * 8 + math.floor(frame:byte(6) / 32)
    assert(len == #frames[i] + 7 and frame:sub(8) == frames[i], "frame " .. i)
end

out = {}
Mp4.stream(info, 1024 / 44100 * 2, function(bytes) out[#out + 1] = bytes end)
assert(#out == 1 and out[1]:sub(8) == "CC", "start from the third frame")

local tags = Mp4.tags(path, true)
assert(tags.title == "Clair de lune" and tags.artist == "Claude Debussy" and tags.cover == "JPEGDATA", "tags")
assert(Mp4.tags(path).cover == nil, "cover only on request")
assert(Mp4.open("/nonexistent.m4a") == nil)

os.remove(path)
print("mp4 ok")
