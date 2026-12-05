-- Run from the repository root: luajit tests/playlist_test.lua
local Playlist = dofile("playlist.lua")

local path = os.tmpname()
local f = assert(io.open(path, "wb"))
f:write("\239\187\191#EXTM3U\r\n",
    "#EXTINF:215,Pachelbel - Canon in D\r\n",
    "Classical/canon.mp3\r\n",
    "\r\n",
    "# a comment\n",
    "./missing.mp3\n",
    "/abs/song.m4a\n",
    "#EXTINF:-1,Radio Paradise\n",
    "https://stream.example/rp.mp3\n",
    "file:///abs/other.mp3\n",
    "Folder\\win.mp3\n")
f:close()

local dir = path:match("^(.*)/")
local present = {
    [dir .. "/Classical/canon.mp3"] = true, ["/abs/song.m4a"] = true,
    ["/abs/other.mp3"] = true, [dir .. "/Folder/win.mp3"] = true,
}
local list = Playlist.read(path, function(p) return present[p] end)
os.remove(path)

assert(#list == 5, "five entries, the missing file left out: " .. #list)
assert(list[1].path == dir .. "/Classical/canon.mp3" and list[1].title == "Pachelbel - Canon in D", "relative + EXTINF")
assert(list[2].path == "/abs/song.m4a" and list[2].title == nil, "absolute, title only for its own entry")
assert(list[3].remote and list[3].path == "https://stream.example/rp.mp3" and list[3].title == "Radio Paradise", "stream")
assert(list[4].path == "/abs/other.mp3", "file:// URL")
assert(list[5].path == dir .. "/Folder/win.mp3", "Windows separators")
assert(#Playlist.read("/nonexistent.m3u") == 0)
print("playlist ok")
