-- AAC in MP4 (M4A, M4B): length, tags, cover art, and an ADTS stream.
-- The Kindle Touch's AAC decoder accepts ADTS only, not the frames qtdemux hands it,
-- so its player reads the frames here and gives each one an ADTS header.
-- Pure Lua, shared by the KOReader plugin and the Kindle engine.
local Mp4 = {}

local RATES = { [0] = 96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350 }

local function u32(s, i)
    local a, b, c, d = s:byte(i, i + 3)
    return ((a * 256 + b) * 256 + c) * 256 + d
end

-- Box at pos: type, content start, end. Size 1 is a 64-bit size, 0 runs to the limit.
local function box(f, pos, limit)
    if pos + 8 > limit then return end
    f:seek("set", pos)
    local h = f:read(8)
    if not h or #h < 8 then return end
    local size, header = u32(h, 1), 8
    if size == 1 then
        local ext = f:read(8) or ""
        if #ext < 8 then return end
        size, header = u32(ext, 1) * 4294967296 + u32(ext, 5), 16
    elseif size == 0 then
        size = limit - pos
    end
    if size < header then return end
    return h:sub(5, 8), pos + header, math.min(pos + size, limit)
end

-- Children of [from, to) with the given type, in order.
local function children(f, from, to, kind)
    local found, pos = {}, from
    while true do
        local t, start, stop = box(f, pos, to)
        if not t then break end
        if t == kind then found[#found + 1] = { start, stop } end
        pos = stop
    end
    return found
end

local function child(f, range, ...)
    for _, kind in ipairs({ ... }) do
        range = range and children(f, range[1], range[2], kind)[1]
    end
    return range
end

local function read(f, range, skip, n)
    f:seek("set", range[1] + (skip or 0))
    return f:read(n or (range[2] - range[1] - (skip or 0))) or ""
end

-- MPEG-4 descriptor length: 1 to 4 bytes, 7 bits each.
local function descriptor(s, i)
    local tag, len = s:byte(i), 0
    i = i + 1
    for _ = 1, 4 do
        local b = s:byte(i)
        if not b then return end
        i = i + 1
        len = len * 128 + b % 128
        if b < 128 then break end
    end
    return tag, i, len
end

-- AudioSpecificConfig from the esds box: profile, sample rate index, channels.
local function audioConfig(esds)
    local i = 5 -- after the full box header
    local tag, start, len = descriptor(esds, i)
    if tag ~= 3 then return end
    local flags = esds:byte(start + 2)
    i = start + 3
    if flags >= 128 then i = i + 2 end                   -- dependsOn_ES_ID
    if flags % 128 >= 64 then i = i + 1 + esds:byte(i) end -- URL
    if flags % 64 >= 32 then i = i + 2 end               -- OCR_ES_ID
    tag, start, len = descriptor(esds, i)
    if tag ~= 4 then return end
    tag, start, len = descriptor(esds, start + 13)
    if tag ~= 5 or len < 2 then return end
    local a, b = esds:byte(start, start + 1)
    local object = math.floor(a / 8)
    local rate_index = (a % 8) * 2 + math.floor(b / 128)
    local channels = math.floor(b / 8) % 16
    -- HE-AAC (5, 29) carries an AAC-LC core at this rate; the decoder sees the core.
    if object == 5 or object == 29 then object = 2 end
    return object, rate_index, channels
end

-- Audio track description, or nil, reason.
function Mp4.open(path)
    local f = io.open(path, "rb")
    if not f then return nil, "open" end
    local size = f:seek("end")
    local moov = children(f, 0, size, "moov")[1]
    local info
    for _, trak in ipairs(moov and children(f, moov[1], moov[2], "trak") or {}) do
        local mdia = child(f, trak, "mdia")
        local hdlr = child(f, mdia, "hdlr")
        if hdlr and read(f, hdlr, 8, 4) == "soun" then
            local stbl = child(f, mdia, "minf", "stbl")
            local stsd = child(f, stbl, "stsd")
            local mp4a = stsd and children(f, stsd[1] + 8, stsd[2], "mp4a")[1]
            local esds = mp4a and children(f, mp4a[1] + 28, mp4a[2], "esds")[1]
            local object, rate_index, channels = audioConfig(esds and read(f, esds) or "")
            local mdhd = read(f, child(f, mdia, "mdhd") or { 0, 0 }, 0, 32)
            local v1 = mdhd:byte(1) == 1
            local ok = #mdhd >= (v1 and 32 or 20)
            local timescale = ok and u32(mdhd, v1 and 21 or 13) or 0
            local duration = ok and (v1 and u32(mdhd, 25) * 4294967296 + u32(mdhd, 29) or u32(mdhd, 17)) or 0
            local stsz, stsc = child(f, stbl, "stsz"), child(f, stbl, "stsc")
            local stco, co64 = child(f, stbl, "stco"), child(f, stbl, "co64")
            if object and object >= 1 and object <= 4 and RATES[rate_index] and stsz and stsc and (stco or co64) then
                local sz, sc = read(f, stsz, 0, 12), read(f, stsc)
                local entries = {}
                for i = 1, u32(sc, 5) do
                    local at = 9 + (i - 1) * 12
                    entries[i] = { first = u32(sc, at), samples = u32(sc, at + 4) }
                end
                local offsets = stco or co64
                info = {
                    path = path, profile = object - 1, rate_index = rate_index, channels = channels,
                    rate = RATES[rate_index], duration = timescale > 0 and duration / timescale or nil,
                    sample_size = u32(sz, 5), samples = u32(sz, 9), sizes_at = stsz[1] + 12,
                    chunks = u32(read(f, offsets, 4, 4), 1), offsets_at = offsets[1] + 8, wide = co64 ~= nil,
                    stsc = entries,
                }
                break
            end
        end
    end
    f:close()
    if not info then return nil, "format" end
    return info
end

function Mp4.duration(path)
    local info = Mp4.open(path)
    return info and info.duration
end

-- Numbers read in order from a table in the file, a block at a time.
local function reader(f, at, width)
    local buf, pos, base = "", 1, at
    return function()
        if pos > #buf then
            f:seek("set", base)
            buf, pos = f:read(width * 4096) or "", 1
            base = base + #buf
            if #buf < width then return nil end
        end
        local n = width == 8 and u32(buf, pos) * 4294967296 + u32(buf, pos + 4) or u32(buf, pos)
        pos = pos + width
        return n
    end
end

local function adtsHeader(info, length)
    local len = length + 7
    return string.char(0xFF, 0xF1,
        info.profile * 64 + info.rate_index * 4 + math.floor(info.channels / 4),
        (info.channels % 4) * 64 + math.floor(len / 2048),
        math.floor(len / 8) % 256,
        (len % 8) * 32 + 0x1F, 0xFC)
end

-- Calls write(bytes) with ADTS frames from `seconds` on; stops when write returns false.
function Mp4.stream(info, seconds, write)
    local data, meta, offs = io.open(info.path, "rb"), io.open(info.path, "rb"), io.open(info.path, "rb")
    local nextSize = info.sample_size == 0 and reader(meta, info.sizes_at, 4) or function() return info.sample_size end
    local nextOffset = reader(offs, info.offsets_at, info.wide and 8 or 4)
    local first = math.floor((seconds or 0) * info.rate / 1024) -- AAC frames hold 1024 samples
    local sample, entry = 0, 1
    for chunk = 1, info.chunks do
        while info.stsc[entry + 1] and info.stsc[entry + 1].first <= chunk do entry = entry + 1 end
        local offset = nextOffset()
        if not offset then break end
        for _ = 1, info.stsc[entry].samples do
            local size = nextSize()
            if not size or sample >= info.samples then break end
            if sample >= first then
                data:seek("set", offset)
                if write(adtsHeader(info, size) .. (data:read(size) or "")) == false then
                    data:close(); meta:close(); offs:close()
                    return
                end
            end
            offset, sample = offset + size, sample + 1
        end
    end
    data:close(); meta:close(); offs:close()
end

-- iTunes tags: title, artist, album and, with want_cover, the cover image bytes.
local ITEMS = { ["\169nam"] = "title", ["\169ART"] = "artist", ["\169alb"] = "album" }

function Mp4.tags(path, want_cover)
    local tags = {}
    local f = io.open(path, "rb")
    if not f then return tags end
    local size = f:seek("end")
    local moov = children(f, 0, size, "moov")[1]
    local meta = child(f, moov, "udta", "meta")
    local ilst = meta and children(f, meta[1] + 4, meta[2], "ilst")[1]
    local pos = ilst and ilst[1]
    while pos do
        local kind, start, stop = box(f, pos, ilst[2])
        if not kind then break end
        local key = ITEMS[kind] or (kind == "covr" and want_cover and "cover")
        local data = key and children(f, start, stop, "data")[1]
        if data and data[2] - data[1] > 8 then
            local value = read(f, data, 8)
            if key ~= "cover" then value = value:match("^%s*(.-)%s*$") end
            if value ~= "" then tags[key] = value end
        end
        pos = stop
    end
    f:close()
    return tags
end

return Mp4
