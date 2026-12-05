-- Run from the repository root: luajit tests/tags_test.lua
local Tags = dofile("tags.lua")

local function be32(n, syncsafe)
    local base = syncsafe and 128 or 256
    return string.char(math.floor(n / base ^ 3) % base, math.floor(n / base ^ 2) % base,
        math.floor(n / base) % base, n % base)
end

local function tag(version, frames)
    local body = {}
    for _, f in ipairs(frames) do
        body[#body + 1] = f[1] .. be32(#f[2], version == 4) .. "\0\0" .. f[2]
    end
    body = table.concat(body)
    return "ID3" .. string.char(version, 0, 0) .. be32(#body, true) .. body
end

local function utf16le(s) -- ASCII and Latin-1 only, enough for the test
    return (s:gsub(".", function(c) return c .. "\0" end))
end

local path = os.tmpname()
local function check(bytes, want, want_cover)
    local f = assert(io.open(path, "wb"))
    f:write(bytes, "\255\251\144\0") -- tag, then the start of an MP3 frame
    f:close()
    local got = Tags.read(path, want_cover)
    for k, v in pairs(want) do
        assert(got[k] == v, ("%s: expected %q, got %q"):format(k, v, tostring(got[k])))
    end
    return got
end

-- ID3v2.4, UTF-8, with a front cover after a back cover.
local got = check(tag(4, {
    { "TIT2", "\3Gymnopédie No. 1" }, { "TPE1", "\3Erik Satie" }, { "TALB", "\3Trois Gymnopédies" },
    { "APIC", "\3image/png\0\4back\0BACK" }, { "APIC", "\3image/png\0\3front\0FRONT" },
}), { title = "Gymnopédie No. 1", artist = "Erik Satie", album = "Trois Gymnopédies" }, true)
assert(got.cover == "FRONT", "front cover preferred")

-- ID3v2.3, UTF-16 with a byte order mark, and Latin-1.
check(tag(3, {
    { "TIT2", "\1\255\254" .. utf16le("Le Cygne") .. "\0\0" }, { "TPE1", "\0Saint-Sa\235ns" },
}), { title = "Le Cygne", artist = "Saint-Saëns" })

-- Without want_cover the picture is skipped.
assert(check(tag(3, { { "APIC", "\0image/jpeg\0\3\0JPEG" } }), {}).cover == nil)

-- No tag, and a missing file.
check("", {})
assert(next(Tags.read("/nonexistent/file.mp3")) == nil)

os.remove(path)
print("tags ok")
