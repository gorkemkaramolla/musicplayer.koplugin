-- Title, artist, album and cover art from an MP3's ID3v2.3/2.4 tag, or an MP4's iTunes tags.
-- Pure Lua, shared by the KOReader plugin and the KUAL menu.
-- shortcut: ID3v1, ID3v2.2 and unsynchronised tags are ignored and the file name is used;
-- add them if real libraries show bare file names.
local Tags = {}
local Mp4 = dofile((debug.getinfo(1, "S").source:sub(2):match("^(.*/)") or "./") .. "mp4.lua")
local MP4 = { m4a = true, m4b = true, mp4 = true }

local FIELDS = { TIT2 = "title", TPE1 = "artist", TALB = "album" }

local function utf8char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

-- UTF-16 with an optional byte order mark; stops at the first NUL.
local function utf16(s, big)
    local bom = s:sub(1, 2)
    if bom == "\255\254" then big, s = false, s:sub(3) elseif bom == "\254\255" then big, s = true, s:sub(3) end
    local out, high = {}
    for i = 1, #s - 1, 2 do
        local a, b = s:byte(i, i + 1)
        local u = big and a * 256 + b or b * 256 + a
        if u == 0 then break end
        if u >= 0xD800 and u < 0xDC00 then
            high = u
        elseif u >= 0xDC00 and u < 0xE000 then
            if high then out[#out + 1] = utf8char(0x10000 + (high - 0xD800) * 1024 + (u - 0xDC00)) end
            high = nil
        else
            out[#out + 1] = utf8char(u)
        end
    end
    return table.concat(out)
end

-- Text frame: an encoding byte (0 Latin-1, 1 UTF-16, 2 UTF-16BE, 3 UTF-8), then the value.
local function text(data)
    local encoding, s = data:byte(1), data:sub(2)
    if encoding == 1 or encoding == 2 then
        s = utf16(s, encoding == 2)
    else
        s = s:match("^[^%z]*")
        if encoding == 0 then s = s:gsub("[\128-\255]", function(c) return utf8char(c:byte()) end) end
    end
    s = s:match("^%s*(.-)%s*$")
    return s ~= "" and s or nil
end

-- APIC: encoding, MIME type, picture type, description, then the image bytes.
local function picture(data)
    local encoding = data:byte(1)
    local mime_end = data:find("\0", 2, true)
    if not mime_end then return end
    local kind, desc_end = data:byte(mime_end + 1), nil
    if encoding == 1 or encoding == 2 then
        for i = mime_end + 2, #data - 1, 2 do
            if data:byte(i) == 0 and data:byte(i + 1) == 0 then desc_end = i + 1 break end
        end
    else
        desc_end = data:find("\0", mime_end + 2, true)
    end
    if desc_end and desc_end < #data then return kind, data:sub(desc_end + 1) end
end

local function int(s, syncsafe)
    local a, b, c, d = s:byte(1, 4)
    local base = syncsafe and 128 or 256
    return ((a * base + b) * base + c) * base + d
end

-- Returns a table with any of title, artist, album and, with want_cover, cover (image bytes).
-- Frames the caller does not need are skipped with seek, so a large cover costs no reading.
function Tags.read(path, want_cover)
    if path and MP4[(path:match("%.(%w+)$") or ""):lower()] then return Mp4.tags(path, want_cover) end
    local tags = {}
    local f = path and io.open(path, "rb")
    if not f then return tags end
    local head = f:read(10)
    if head and #head == 10 and head:sub(1, 3) == "ID3" then
        local version, flags = head:byte(4), head:byte(6)
        local stop = 10 + int(head:sub(7, 10), true)
        if (version == 3 or version == 4) and flags < 128 then
            local pos = 10
            if math.floor(flags / 64) % 2 == 1 then -- extended header
                local ext = f:read(4) or ""
                local n = #ext == 4 and int(ext, version == 4) or 0
                pos = pos + (version == 4 and n or n + 4)
                f:seek("set", pos)
            end
            local front
            while pos + 10 <= stop do
                local frame = f:read(10)
                if not frame or #frame < 10 or frame:byte(1) == 0 then break end
                local id, size = frame:sub(1, 4), int(frame:sub(5, 8), version == 4)
                pos = pos + 10 + size
                if pos > stop then break end
                local key = FIELDS[id]
                if key and not tags[key] and size > 0 then
                    tags[key] = text(f:read(size) or "")
                elseif id == "APIC" and want_cover and not front and size < 8 * 1024 * 1024 then
                    local kind, image = picture(f:read(size) or "")
                    if image then tags.cover, front = image, kind == 3 end
                end
                f:seek("set", pos)
            end
        end
    end
    f:close()
    return tags
end

return Tags
