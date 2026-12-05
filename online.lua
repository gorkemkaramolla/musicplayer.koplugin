local _ = require("gettext")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local Menu = require("ui/widget/menu")
local Online = {}

local function message(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function prompt(title, accept, callback)
    local dialog
    dialog = require("ui/widget/inputdialog"):new{
        title = title,
        buttons = { {
            { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
            { text = accept, is_enter_default = true, callback = function()
                local value = dialog:getInputText():match("^%s*(.-)%s*$")
                if value == "" then return end
                UIManager:close(dialog)
                callback(value)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

local function choose(title, tracks, selectTrack, actions)
    local items, menu = {}
    for i, track in ipairs(tracks) do
        items[#items + 1] = { text = track.name, callback = function()
            UIManager:close(menu)
            require("ui/network/manager"):runWhenOnline(function() selectTrack(tracks, i) end)
        end }
    end
    for i, action in ipairs(actions or {}) do
        table.insert(items, i, { text = action.text, callback = function()
            UIManager:close(menu)
            action.run()
        end })
    end
    menu = Menu:new{ title = title, item_table = items, is_borderless = true, covers_fullscreen = true }
    UIManager:show(menu)
end

local function streamUrl(value)
    return type(value) == "string" and value:match("^https?://[^/%s]+") and not value:find("[%s%c]")
end

local function directory(query, selectTrack)
    require("ui/network/manager"):runWhenOnline(function()
        local trapper = require("ui/trapper")
        trapper:wrap(function()
            local done, body = trapper:dismissableRunInSubprocess(function()
                require("socketutil"):set_timeout(6, 12)
                local filter = query and ("name=" .. require("socket.url").escape(query)) or "countrycode=TR"
                local url = "https://all.api.radio-browser.info/json/stations/search?"
                    .. filter .. "&hidebroken=true&codec=MP3&order=clickcount&reverse=true&limit=100"
                local data, code = require("socket.http").request(url)
                return tonumber(code) == 200 and data or ""
            end, _("Searching Radio Browser…"), true)
            if not done then return end
            local ok, rows = pcall(require("json").decode, body or "")
            if not ok or type(rows) ~= "table" then return message(_("Radio Browser is unavailable. Try again later.")) end
            local tracks, seen = {}, {}
            local live = _("Live radio")
            for _, row in ipairs(rows) do
                local name = (row.name or ""):match("^%s*(.-)%s*$")
                local url = row.url_resolved
                if name ~= "" and streamUrl(url) and tonumber(row.hls) ~= 1 and not seen[url] then
                    tracks[#tracks+1] = { name = name, path = url, remote = true, live = true, ext = live }
                    seen[url] = true
                end
            end
            if #tracks == 0 then return message(_("No matching MP3 stations.")) end
            choose(_("Select to save and play"), tracks, function(list, i)
                local station = list[i]
                local saved = G_reader_settings:readSetting("musicplayer_stations", {})
                for _, entry in ipairs(saved) do
                    if entry.path == station.path then return selectTrack(list, i) end
                end
                saved[#saved+1] = { name = station.name, path = station.path }
                G_reader_settings:saveSetting("musicplayer_stations", saved)
                selectTrack(list, i)
            end)
        end)
    end)
end

function Online.radio(selectTrack)
    local tracks = {}
    local function station(name, path)
        tracks[#tracks + 1] = { name = name, path = path, ext = _("Live radio"), remote = true, live = true }
    end
    local base = "http://playerservices.streamtheworld.com/api/livestream-redirect/"
    station("Virgin Radio Türkiye", base .. "VIRGIN_RADIO.mp3")
    station("Süper FM", base .. "SUPER_FM.mp3")
    station("Metro FM", base .. "METRO_FM.mp3")
    local custom = G_reader_settings:readSetting("musicplayer_stations", {})
    for _, entry in ipairs(custom) do
        if type(entry.name) == "string" and streamUrl(entry.path) then station(entry.name, entry.path) end
    end
    local function addCustom()
        prompt(_("Station name"), _("Next"), function(name)
            prompt(_("Direct stream URL (HTTP or HTTPS)"), _("Save"), function(url)
                if not streamUrl(url) then return message(_("Enter a direct HTTP or HTTPS audio stream address.")) end
                custom[#custom + 1] = { name = name, path = url }
                G_reader_settings:saveSetting("musicplayer_stations", custom)
                Online.radio(selectTrack)
            end)
        end)
    end
    choose(_("Internet radio"), tracks, selectTrack, {
        { text = _("Browse stations in Türkiye"), run = function() directory(nil, selectTrack) end },
        { text = _("Find station by name…"), run = function()
            prompt(_("Station name (worldwide)"), _("Search"), function(q) directory(q, selectTrack) end)
        end },
        { text = _("Add by stream URL…"), run = addCustom },
    })
end

local api = "https://api.audius.co/v1/tracks/"
local function apiParams()
    local key = G_reader_settings:readSetting("musicplayer_audius_key")
    if key then return "api_key=" .. require("socket.url").escape(key) end
    return "app_name=KOReaderMusic"
end

local function search(query)
    local socketutil = require("socketutil")
    socketutil:set_timeout(8, 15)
    local url = api .. "search?" .. apiParams() .. "&limit=25&query=" .. require("socket.url").escape(query)
    local body, code = require("socket.http").request(url)
    if tonumber(code) == 401 or tonumber(code) == 403 then return "auth" end
    if tonumber(code) == 200 then return body end
    return ""
end

local function searchOnline(query, selectTrack)
    require("ui/network/manager"):runWhenOnline(function()
        local trapper = require("ui/trapper")
        trapper:wrap(function()
            local done, body = trapper:dismissableRunInSubprocess(function() return search(query) end,
                _("Searching Audius…"), true)
            if not done then return end
            if body == "auth" then
                return prompt(_("Audius requires a public API key (from audius.co/api)."), _("Retry"), function(key)
                    G_reader_settings:saveSetting("musicplayer_audius_key", key)
                    searchOnline(query, selectTrack)
                end)
            end
            local ok, result = pcall(require("json").decode, body or "")
            if not ok or type(result) ~= "table" or type(result.data) ~= "table" then
                return message(_("Audius search is unavailable. Check Wi-Fi and try again."))
            end
            local tracks = {}
            for _, song in ipairs(result.data) do
                if song.is_streamable == true and not song.is_stream_gated and song.id and song.title then
                    local artist = song.user and song.user.name
                    tracks[#tracks + 1] = { name = artist and (artist .. " · " .. song.title) or song.title,
                        path = api .. song.id .. "/stream?" .. apiParams(), ext = "Audius",
                        duration = tonumber(song.duration), remote = true }
                end
            end
            if #tracks == 0 then return message(_("No freely streamable matches on Audius.")) end
            choose(_("Audius") .. " · " .. query, tracks, selectTrack)
        end)
    end)
end

function Online.search(selectTrack)
    prompt(_("Search Audius by artist or song"), _("Search"), function(query)
        searchOnline(query, selectTrack)
    end)
end

return Online
