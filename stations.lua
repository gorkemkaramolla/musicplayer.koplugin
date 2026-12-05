-- Built-in radio stations, shared by the KOReader plugin and the KUAL menu.
-- Each entry: { name, direct MP3 stream URL }.
local base = "http://playerservices.streamtheworld.com/api/livestream-redirect/"
return {
    { "Virgin Radio Türkiye", base .. "VIRGIN_RADIO.mp3" },
    { "Süper FM", base .. "SUPER_FM.mp3" },
    { "Metro FM", base .. "METRO_FM.mp3" },
}
