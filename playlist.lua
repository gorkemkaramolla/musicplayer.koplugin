-- M3U and M3U8 playlists: one path or address per line, "#" lines are comments,
-- except #EXTINF, which names the entry that follows. Relative paths are relative
-- to the playlist's folder. Pure Lua, shared by the KOReader plugin and the KUAL menu.
local Playlist = {}

-- Entries in order: { path, title (from #EXTINF or nil), remote (true for http/https) }.
-- Local files that are missing are left out.
function Playlist.read(path, exists)
    local f = io.open(path, "rb")
    if not f then return {} end
    local data = f:read("*a") or ""
    f:close()
    data = data:gsub("^\239\187\191", "") -- UTF-8 byte order mark
    local dir = path:match("^(.*)/") or "."
    exists = exists or function(p)
        local file = io.open(p, "rb")
        if file then file:close() end
        return file ~= nil
    end
    local entries, title = {}, nil
    for line in data:gmatch("[^\r\n]+") do
        line = line:match("^%s*(.-)%s*$")
        if line:match("^#EXTINF:") then
            title = line:match("^#EXTINF:[^,]*,(.+)$")
        elseif line ~= "" and line:sub(1, 1) ~= "#" then
            local remote = line:match("^https?://") ~= nil
            local target = line
            if not remote then
                target = target:gsub("^file://", ""):gsub("\\", "/")
                if target:sub(1, 1) ~= "/" then target = dir .. "/" .. target:gsub("^%./", "") end
            end
            if remote or exists(target) then
                entries[#entries + 1] = { path = target, title = title, remote = remote or nil }
            end
            title = nil
        end
    end
    return entries
end

return Playlist
