-- encore-files — file operations via native OS dialogs.
--
-- Recreates mpv.net's open-files / load-sub / load-audio / open-clipboard /
-- open-optical-media. Native file pickers aren't part of mpv's scripting API,
-- so encore-platform drives the OS's own dialog (PowerShell's WinForms
-- OpenFileDialog on Windows; kdialog / zenity on Linux) through mpv's
-- subprocess command — still pure "script", no compiled helper.
--
-- Bindings (script name "encore_files"):
--   script-binding encore_files/open-files
--   script-binding encore_files/load-sub
--   script-binding encore_files/load-audio
--   script-binding encore_files/open-clipboard
--   script-binding encore_files/open-dvd
--   script-binding encore_files/open-bluray
--   script-binding encore_files/reveal-in-folder   (cross-platform)

package.path = mp.command_native({ "expand-path", "~~/script-modules/?.lua" })
    .. ";" .. package.path

local platform = require "encore-platform"
local fs = require "encore-fs"

local function open_dialog(title, filters, multiple, cb)
    platform.open_dialog({ title = title, filters = filters, multiple = multiple }, cb)
end

local VIDEO_EXTS = { "mp4", "mkv", "avi", "mov", "webm", "flv", "wmv", "m4v", "mpg", "mpeg",
                     "ts", "m2ts", "ogv" }
local AUDIO_EXTS = { "mp3", "flac", "m4a", "opus", "ogg", "wav", "wma", "aac", "ac3", "dts" }
local IMAGE_EXTS = { "png", "jpg", "jpeg", "gif", "webp", "bmp", "avif", "jxl" }

local function concat(...)
    local out = {}
    for _, t in ipairs({ ... }) do for _, v in ipairs(t) do out[#out + 1] = v end end
    return out
end

local MEDIA_FILTER = { { name = "Media files", exts = concat(VIDEO_EXTS, AUDIO_EXTS, IMAGE_EXTS) } }
local SUB_FILTER = { { name = "Subtitles", exts = { "srt", "ass", "ssa", "sub", "idx", "vtt", "sup" } } }
local AUDIO_FILTER = { { name = "Audio", exts = AUDIO_EXTS } }

-- ---------------------------------------------------------------------------
-- Commands
-- ---------------------------------------------------------------------------

local function open_files()
    open_dialog("Open files", MEDIA_FILTER, true, function(paths)
        if #paths == 0 then return end
        for i, p in ipairs(paths) do
            mp.commandv("loadfile", p, i == 1 and "replace" or "append")
        end
        mp.osd_message(#paths == 1 and "Opened 1 file" or ("Opened " .. #paths .. " files"), 2)
    end)
end

local function load_sub()
    open_dialog("Load subtitle", SUB_FILTER, false, function(paths)
        if paths[1] then
            mp.commandv("sub-add", paths[1])
            mp.osd_message("Subtitles added", 2)
        end
    end)
end

local function load_audio()
    open_dialog("Load audio", AUDIO_FILTER, false, function(paths)
        if paths[1] then
            mp.commandv("audio-add", paths[1])
            mp.osd_message("Audio track added", 2)
        end
    end)
end

local function open_clipboard()
    platform.read_clipboard(function(text)
        -- take the first non-blank line (a path or URL)
        local target = text and text:match("[^\r\n]*%S[^\r\n]*")
        target = target and target:match("^%s*(.-)%s*$")
        if not target or target == "" then
            mp.osd_message("Clipboard is empty", 2)
            return
        end
        -- file:// URIs from file managers -> plain paths (file://host/x drops
        -- the host; file:///C:/x on Windows becomes C:/x)
        if target:match("^file://") then
            target = target:gsub("^file://[^/]*", ""):gsub("%%(%x%x)", function(h)
                return string.char(tonumber(h, 16))
            end)
            if target:match("^/%a:[/\\]") then target = target:sub(2) end
        end
        mp.commandv("loadfile", target)
        local shown = target
        if #shown > 60 then shown = shown:sub(1, 59) .. "…" end
        mp.osd_message("Opened: " .. shown, 2)
    end)
end

local function open_optical(prefix, label)
    mp.commandv("loadfile", prefix)
    mp.osd_message("Opening " .. label .. "…", 2)
end

-- Reveal the current file in the OS file manager, selected where possible
-- (Explorer, Finder, and freedesktop file managers such as Dolphin/Nautilus).
local function reveal_in_folder()
    local path = mp.get_property("path")
    if not path or path == "" then
        mp.osd_message("Nothing is playing", 2)
        return
    end
    if fs.is_url(path) then
        mp.osd_message("Can't show a stream in the file manager", 4)
        return
    end
    platform.reveal(fs.abs_path(path))
end

mp.add_key_binding(nil, "open-files", open_files)
mp.add_key_binding(nil, "load-sub", load_sub)
mp.add_key_binding(nil, "load-audio", load_audio)
mp.add_key_binding(nil, "open-clipboard", open_clipboard)
mp.add_key_binding(nil, "open-dvd", function() open_optical("dvd://", "DVD") end)
mp.add_key_binding(nil, "open-bluray", function() open_optical("bd://", "Blu-ray") end)
mp.add_key_binding(nil, "reveal-in-folder", reveal_in_folder)

mp.register_script_message("open-files", open_files)
mp.register_script_message("open-clipboard", open_clipboard)
mp.register_script_message("reveal-in-folder", reveal_in_folder)
