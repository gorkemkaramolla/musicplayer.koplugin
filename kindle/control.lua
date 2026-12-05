local ipc = require("ipc")
local json = require("dkjson")
local Tags = dofile("tags.lua")
local MUSIC = "/mnt/us/music"
local AUDIO = { mp3 = true, wav = true, m4a = true, m4b = true, aac = true }

-- Same order and titles as the KOReader library: by file name, titles from the tags.
local function scanMusic()
    local tracks = {}
    local ls = io.popen("ls '" .. MUSIC .. "' 2>/dev/null")
    for file in ls:lines() do
        local name, ext = file:match("^([^.].*)%.([^./]+)$")
        if ext and AUDIO[ext:lower()] then
            local path = MUSIC .. "/" .. file
            local tags = Tags.read(path)
            tracks[#tracks + 1] = { path = path, file = file, name = tags.title or name,
                artist = tags.artist, album = tags.album, ext = ext:upper() }
        end
    end
    ls:close()
    table.sort(tracks, function(a, b) return a.file:lower() < b.file:lower() end)
    return tracks
end

-- Built-in stations plus the ones saved from KOReader's radio browser.
local function stations()
    local list = {}
    local function add(name, url)
        if type(name) == "string" and type(url) == "string" and url:match("^https?://[^/%s]+") then
            list[#list + 1] = { name = name, path = url, remote = true, live = true, ext = "Live radio" }
        end
    end
    for _, entry in ipairs(dofile("stations.lua")) do add(entry[1], entry[2]) end
    local ok, settings = pcall(dofile, "/mnt/us/koreader/settings.reader.lua")
    if ok and type(settings) == "table" and type(settings.musicplayer_stations) == "table" then
        for _, entry in ipairs(settings.musicplayer_stations) do add(entry.name, entry.path) end
    end
    return list
end

local function item(name, params, extra)
    local entry = { name = name, action = "./run.sh", params = params, exitmenu = false }
    for k, v in pairs(extra or {}) do entry[k] = v end
    return entry
end

-- KUAL reads menu.json when it opens and after an item marked "refresh".
local function writeMenu(tracks, radio)
    local songs, stations_menu = { item("Play all", "folder") }, {}
    for i, track in ipairs(tracks) do songs[#songs + 1] = item(track.name, "track " .. i) end
    if #tracks == 0 then songs[1] = item("No songs in " .. MUSIC, "menu", { refresh = true }) end
    for i, station in ipairs(radio) do stations_menu[#stations_menu + 1] = item(station.name, "station " .. i) end
    local menu = { items = { { name = "Music player", items = {
        item("Play / pause", "toggle"),
        item("Previous track", "previous"),
        item("Next track", "next"),
        item("Volume +", "louder"),
        item("Volume -", "quieter"),
        item("Stop playback", "stop"),
        { name = "Tracks", items = songs },
        { name = "Radio", items = stations_menu },
        item("Refresh lists", "menu", { refresh = true }),
    } } } }
    local f = io.open("menu.json.new", "w")
    if f and f:write(json.encode(menu, { indent = true })) and f:close() then
        os.rename("menu.json.new", "menu.json")
    end
end

local action, n = arg[1], tonumber(arg[2])
local tracks, radio = scanMusic(), stations()
writeMenu(tracks, radio)
local command
if action == "menu" then
    return
elseif action == "folder" or action == "track" then
    assert(#tracks > 0, "No songs in the music folder")
    command = { action = "load", queue = tracks, index = math.max(1, math.min(n or 1, #tracks)) }
elseif action == "station" then
    assert(radio[n or 0], "No such station")
    command = { action = "load", queue = radio, index = n }
elseif action == "louder" or action == "quieter" then
    command = { action = "volume", delta = action == "louder" and 10 or -10 }
elseif action == "toggle" or action == "next" or action == "previous" or action == "stop" then
    command = { action = action }
else
    error("Unknown command: " .. tostring(action))
end
assert(ipc.send(command, "./run.sh"))
