-- encore-platform -- native file dialogs and clipboard reads, per OS.
--
-- Neither is part of mpv's scripting API, so we shell out to whatever the
-- system provides, through mpv's async subprocess command (still pure Lua, no
-- compiled helper):
--
--   Windows  PowerShell + WinForms OpenFileDialog / Get-Clipboard
--   Linux    kdialog (preferred on KDE), zenity, yad or qarma for dialogs;
--            wl-paste / xclip / xsel for the clipboard
--
-- The clipboard is read through mpv's own `clipboard/text` property first
-- (mpv 0.40+; native on Windows, macOS and Wayland), so the external tools are
-- only a fallback.
--
--   package.path = mp.command_native({"expand-path", "~~/script-modules/?.lua"})
--                  .. ";" .. package.path
--   local platform = require "encore-platform"
--   platform.open_dialog{ title = "Open", filters = {...}, multiple = true,
--                         dir = "/start/dir" }, function(paths) ... end)
--   platform.read_clipboard(function(text) ... end)

local mp = require "mp"
local msg = require "mp.msg"
local utils = require "mp.utils"

local M = {}

M.os = mp.get_property_native("platform")   -- "windows" | "darwin" | "linux" | ...
M.is_windows = M.os == "windows"
M.is_macos = M.os == "darwin"
M.is_unix = not M.is_windows and not M.is_macos

-- Locate an executable on PATH (nil if absent). Results are cached.
local which_cache = {}
function M.which(name)
    if which_cache[name] ~= nil then return which_cache[name] or nil end
    local found = false
    for dir in (os.getenv("PATH") or ""):gmatch("[^:]+") do
        local p = dir .. "/" .. name
        local info = utils.file_info(p)
        if info and info.is_file then found = p; break end
    end
    which_cache[name] = found
    return found or nil
end

-- Run argv asynchronously; cb(stdout_or_nil, status). Never throws.
local function run(args, cb)
    mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
        args = args,
    }, function(success, res)
        local status = res and res.status or -1
        if not success or status ~= 0 then
            cb(nil, status)
        else
            cb(res.stdout or "", status)
        end
    end)
end
M.run = run

-- Run a PowerShell snippet (Windows); cb(stdout_trimmed_or_nil).
function M.powershell(script, cb)
    run({ "powershell", "-NoProfile", "-NonInteractive", "-STA", "-Command", script },
        function(out)
            if not out then msg.warn("powershell failed") end
            if cb then cb(out and (out:gsub("%s+$", ""))) end
        end)
end

-- Fire-and-forget launch of a detached process.
local function launch(args)
    msg.verbose("launch: " .. utils.format_json(args))
    mp.command_native({ name = "subprocess", args = args, playback_only = false,
                        detach = true })
end

-- Open a URL in the default browser. On Windows rundll32's FileProtocolHandler
-- is the reliable launcher for http(s) URLs (cmd's `start` proved flaky).
function M.open_url(url)
    if M.is_windows then
        launch({ "rundll32.exe", "url.dll,FileProtocolHandler", url })
    elseif M.is_macos then
        launch({ "open", url })
    else
        launch({ "xdg-open", url })
    end
end

-- Create a directory and its parents (no-op if it exists). Synchronous.
function M.mkdir_p(dir)
    if utils.file_info(dir) then return true end
    local args = M.is_windows
        and { "powershell", "-NoProfile", "-NonInteractive", "-Command",
              "New-Item -ItemType Directory -Force -Path '" .. dir:gsub("'", "''") .. "' | Out-Null" }
        or { "mkdir", "-p", dir }
    local r = mp.command_native({ name = "subprocess", args = args, playback_only = false,
                                  capture_stderr = true })
    return r and r.status == 0
end

local function percent_encode_path(p)
    return (p:gsub("[^%w%-%._~/]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- Show a file in the OS file manager, selected where the platform allows:
-- Explorer /select, Finder -R, and on Linux the freedesktop FileManager1 D-Bus
-- interface (Dolphin, Nautilus, Nemo, ...), falling back to opening the folder.
function M.reveal(path)
    if M.is_windows then
        -- Explorer parses its own command line: the quotes must be around the
        -- path ONLY (/select,"C:\x y.mkv"). mpv's subprocess quotes whole argv
        -- tokens, so go through .NET's Process.Start, whose raw argument string
        -- reaches CreateProcess verbatim.
        local win = path:gsub("/", "\\"):gsub("'", "''")
        M.powershell("[Diagnostics.Process]::Start('explorer.exe','/select,\"" .. win .. "\"') | Out-Null")
    elseif M.is_macos then
        launch({ "open", "-R", path })
    else
        local folder = (utils.split_path(path))
        if not M.which("dbus-send") then launch({ "xdg-open", folder }); return end
        run({ "dbus-send", "--session", "--print-reply", "--dest=org.freedesktop.FileManager1",
              "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems",
              "array:string:file://" .. percent_encode_path(path), "string:" },
            function(out)
                if out == nil then launch({ "xdg-open", folder }) end
            end)
    end
end

local function split_lines(out)
    local paths = {}
    for raw in ((out or "") .. "\n"):gmatch("(.-)\n") do
        local line = raw:gsub("\r$", "")
        if line ~= "" then paths[#paths + 1] = line end
    end
    return paths
end

-- ---------------------------------------------------------------------------
-- File dialogs
-- ---------------------------------------------------------------------------
-- opts.filters: { { name = "Media files", exts = { "mp4", "mkv", ... } }, ... }
-- An "All files" filter is always appended.

local function ps_quote(s) return "'" .. tostring(s):gsub("'", "''") .. "'" end

local function windows_folder_dialog(opts, cb)
    local script = {
        "Add-Type -AssemblyName System.Windows.Forms;",
        "$d = New-Object System.Windows.Forms.FolderBrowserDialog;",
        "$d.Description = " .. ps_quote(opts.title or "Select a folder") .. ";",
    }
    if opts.dir then
        script[#script + 1] = "$d.SelectedPath = " .. ps_quote(opts.dir:gsub("/", "\\")) .. ";"
    end
    script[#script + 1] = "if ($d.ShowDialog() -eq 'OK') { [Console]::Out.Write($d.SelectedPath) }"
    M.powershell(table.concat(script, " "), function(out) cb(split_lines(out)) end)
end

local function windows_dialog(opts, cb)
    if opts.directory then return windows_folder_dialog(opts, cb) end
    local parts = {}
    for _, f in ipairs(opts.filters or {}) do
        local globs = {}
        for _, e in ipairs(f.exts) do globs[#globs + 1] = "*." .. e end
        parts[#parts + 1] = f.name .. "|" .. table.concat(globs, ";")
    end
    parts[#parts + 1] = "All files|*.*"
    local script = {
        "Add-Type -AssemblyName System.Windows.Forms;",
        "$d = New-Object System.Windows.Forms.OpenFileDialog;",
        "$d.Multiselect = $" .. tostring(opts.multiple and true or false) .. ";",
        "$d.Title = " .. ps_quote(opts.title or "Open") .. ";",
        "$d.Filter = " .. ps_quote(table.concat(parts, "|")) .. ";",
    }
    if opts.dir then
        script[#script + 1] = "$d.InitialDirectory = " .. ps_quote(opts.dir:gsub("/", "\\")) .. ";"
    end
    script[#script + 1] =
        "if ($d.ShowDialog() -eq 'OK') { [Console]::Out.Write(($d.FileNames -join \"`n\")) }"
    M.powershell(table.concat(script, " "), function(out) cb(split_lines(out)) end)
end

local function start_dir(opts)
    local d = opts.dir
    if not d or d == "" then d = mp.get_property("working-directory") end
    if not d or d == "" then d = os.getenv("HOME") or "/" end
    return d
end

-- GTK filter patterns are case-sensitive, so list both cases for zenity & co.
local function globs(exts, both_cases)
    local g = {}
    for _, e in ipairs(exts) do
        g[#g + 1] = "*." .. e
        if both_cases and e:upper() ~= e then g[#g + 1] = "*." .. e:upper() end
    end
    return table.concat(g, " ")
end

local function kdialog_args(opts)
    if opts.directory then
        return { "kdialog", "--title", opts.title or "Select a folder",
                 "--getexistingdirectory", start_dir(opts) }
    end
    local filt = {}
    for _, f in ipairs(opts.filters or {}) do
        filt[#filt + 1] = f.name .. " (" .. globs(f.exts) .. ")"
    end
    filt[#filt + 1] = "All files (*)"
    local args = { "kdialog", "--title", opts.title or "Open",
                   "--getopenfilename", start_dir(opts) .. "/", table.concat(filt, "\n") }
    if opts.multiple then
        args[#args + 1] = "--multiple"
        args[#args + 1] = "--separate-output"
    end
    return args
end

-- zenity, yad and qarma share zenity's command line.
local function zenity_args(bin, opts)
    local args = { bin, "--file-selection", "--title=" .. (opts.title or "Open"),
                   "--filename=" .. start_dir(opts) .. "/" }
    if opts.directory then
        args[#args + 1] = "--directory"
        return args
    end
    if opts.multiple then
        args[#args + 1] = "--multiple"
        args[#args + 1] = "--separator=\n"
    end
    for _, f in ipairs(opts.filters or {}) do
        args[#args + 1] = "--file-filter=" .. f.name .. " | " .. globs(f.exts, true)
    end
    args[#args + 1] = "--file-filter=All files | *"
    return args
end

-- Ordered list of available unix dialog backends, the desktop's own first.
local function unix_backends()
    local desktop = (os.getenv("XDG_CURRENT_DESKTOP") or ""):upper()
    local order = desktop:find("KDE") and { "kdialog", "zenity", "yad", "qarma" }
                                       or { "zenity", "kdialog", "yad", "qarma" }
    local out = {}
    for _, b in ipairs(order) do
        if M.which(b) then out[#out + 1] = b end
    end
    return out
end

local function unix_dialog(opts, cb)
    local backends = unix_backends()
    if #backends == 0 then
        mp.osd_message("No file dialog found — install zenity or kdialog.", 4)
        msg.warn("file dialog: none of kdialog/zenity/yad/qarma is on PATH")
        return
    end
    local bin = backends[1]
    local args = bin == "kdialog" and kdialog_args(opts) or zenity_args(bin, opts)
    msg.verbose("file dialog: " .. utils.format_json(args))
    -- exit status 1 means "cancelled" for all of these; treat as no selection
    run(args, function(out) cb(split_lines(out)) end)
end

-- Shows a native open-file dialog; cb receives an array of selected paths
-- (empty when cancelled). Returns false when no dialog is available here.
-- opts: title, filters = {{name=, exts={}}}, multiple, dir (start folder),
--       directory (pick a folder instead of files)
function M.open_dialog(opts, cb)
    if M.is_windows then
        windows_dialog(opts, cb)
        return true
    elseif M.is_unix then
        unix_dialog(opts, cb)
        return true
    end
    mp.osd_message("Native file dialogs aren't supported on this platform.", 3)
    return false
end

-- Can this system show a file dialog at all? (Cheap; used to hide menu rows.)
function M.has_dialog()
    if M.is_windows then return true end
    return M.is_unix and #unix_backends() > 0
end

-- ---------------------------------------------------------------------------
-- Clipboard
-- ---------------------------------------------------------------------------

local function unix_clipboard_cmds()
    local cmds = {}
    if os.getenv("WAYLAND_DISPLAY") and M.which("wl-paste") then
        cmds[#cmds + 1] = { "wl-paste", "--no-newline" }
    end
    if os.getenv("DISPLAY") then
        if M.which("xclip") then cmds[#cmds + 1] = { "xclip", "-selection", "clipboard", "-o" } end
        if M.which("xsel") then cmds[#cmds + 1] = { "xsel", "--clipboard", "--output" } end
    end
    return cmds
end

-- Reads the clipboard text; cb(text_or_nil).
local read_fallback

function M.read_clipboard(cb)
    -- mpv's own clipboard (0.40+). Since 0.42 the property isn't refreshed
    -- unless --clipboard-monitor is on, so ask for an update first (the
    -- command doesn't exist before 0.42; its error is harmless).
    mp.command_native_async({ "update-clipboard", "text" }, function()
        local text = mp.get_property("clipboard/text")
        if text and text ~= "" then cb(text) else read_fallback(cb) end
    end)
end

read_fallback = function(cb)
    if M.is_windows then
        run({ "powershell", "-NoProfile", "-NonInteractive", "-STA", "-Command",
              "Get-Clipboard -Raw" }, function(out) cb(out) end)
        return
    end

    local cmds = M.is_unix and unix_clipboard_cmds() or {}
    if M.os == "darwin" then cmds = { { "pbpaste" } } end
    local i = 0
    local function try_next()
        i = i + 1
        local args = cmds[i]
        if not args then
            if #cmds == 0 and M.is_unix then
                msg.warn("clipboard: mpv can't read it here and wl-paste/xclip/xsel aren't installed")
            end
            cb(nil)
            return
        end
        run(args, function(out)
            if out and out ~= "" then cb(out) else try_next() end
        end)
    end
    try_next()
end

return M
