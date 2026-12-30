-- encore-settings — a graphical settings editor for mpv, in pure Lua.
--
-- Drops into mpv's ~~/scripts/ as a directory script. No mpv source changes, no
-- .NET, no external dependencies — it uses only mpv's built-in scripting API, so
-- future mpv updates require no rebasing.
--
-- Open it from the right-click menu (Settings), or bind a key, e.g.:
--     c  script-binding encore_settings/open
-- or trigger via:  script-message-to encore_settings open [category/path]
-- (mpv normalises the script directory name "encore-settings" to "encore_settings".)

local mp = require "mp"
local msg = require "mp.msg"

package.path = mp.command_native({ "expand-path", "~~/script-modules/?.lua" })
    .. ";" .. package.path

local conf = require "conf"
local conffile = require "conffile"
local model = require "model"
local panel = require "encore-panel"
local fs = require "encore-fs"
local platform = require "encore-platform"

local MPV_CONF = fs.expand("~~home/mpv.conf")
local ENCORE_CONF = fs.expand("~~home/encore.conf")
local SCRIPT_OPTS_DIR = fs.expand("~~home/script-opts")

local function path_for(tag)
    if tag == "mpv" then return MPV_CONF end
    if tag == "encore" then return ENCORE_CONF end
    local id = tag:match("^script%-opts/(.+)$")
    if id then return SCRIPT_OPTS_DIR .. "/" .. id .. ".conf" end
    return nil
end

-- ---------------------------------------------------------------------------
-- Setting definitions (loaded once) and their values (re-read from disk
-- whenever the editor opens and before every write, so edits made elsewhere —
-- by hand, or by the shader manager — are never overwritten)
-- ---------------------------------------------------------------------------

local settings, cf

local function load_definitions()
    local dir = mp.get_script_directory()
    local content = dir and fs.read_file(dir .. "/editor_conf.txt")
    if not content then
        msg.error("editor_conf.txt not found in " .. tostring(dir))
        return false
    end

    local all = conf.load(content, platform.os)
    -- hide mpv options this build doesn't have (platform- or build-specific)
    settings = {}
    for _, s in ipairs(all) do
        if s.file ~= "mpv" or s.kind == "command"
            or mp.get_property("option-info/" .. s.name .. "/name") then
            settings[#settings + 1] = s
        else
            msg.verbose("hiding " .. s.name .. ": not an option in this mpv")
        end
    end
    msg.info(string.format("loaded %d settings", #settings))
    return true
end

local function file_tags()
    local tags, seen = { "mpv", "encore" }, { mpv = true, encore = true }
    for _, s in ipairs(settings) do
        if s.file and conffile.is_raw_tag(s.file) and not seen[s.file] then
            seen[s.file] = true
            tags[#tags + 1] = s.file
        end
    end
    return tags
end

local function reload_from_disk()
    for _, s in ipairs(settings) do
        if not s.property then
            s.value = s.default
            s.conf_item, s.explicit, s.remove = nil, nil, nil
        end
    end
    cf = conffile.new(settings)
    for _, tag in ipairs(file_tags()) do cf:load(path_for(tag), tag) end
    cf:load_libplacebo()
    cf:merge_into_settings()
    for _, s in ipairs(settings) do
        if s.session_start == nil and not s.property then s.session_start = s.value end
    end
end

-- Live controls (e.g. the loudness mode) read their value from a property.
local function refresh_live()
    for _, s in ipairs(settings) do
        if s.property and s.property ~= "" then
            local v = mp.get_property_native(s.property)
            v = (v == nil) and (s.default or "") or tostring(v)
            s.value = v
            if s.session_start == nil then s.session_start = v end
        end
    end
end

local function find_setting(name, file)
    for _, s in ipairs(settings) do
        if s.name == name and s.file == file then return s end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Live-apply
-- ---------------------------------------------------------------------------

-- Set an mpv option at runtime. An empty value or the default restores mpv's
-- own default. Returns true, or false and mpv's error.
local function apply_option(name, value, default)
    if value == nil or value == "" or value == default then
        local def = mp.get_property_native("option-info/" .. name .. "/default-value")
        if def == nil then return true end
        local ok, err = mp.set_property_native(name, def)
        return ok ~= nil, err
    end
    local ok, err = mp.set_property(name, value)
    return ok ~= nil, err
end

local function apply_script_opt(s)
    local id = s.file:match("^script%-opts/(.+)$")
    local v = s.value
    if v == nil or v == "" then v = s.default or "" end
    mp.commandv("change-list", "script-opts", "append", id .. "-" .. s.name .. "=" .. v)
end

local unpack_fn = table.unpack or unpack

-- Send `script-message-to <target> <name> [args...]` from a "<target> <name>
-- ..." spec, optionally appending one extra argument.
local function send_script_message(spec, extra)
    local args = { "script-message-to" }
    for tok in spec:gmatch("%S+") do args[#args + 1] = tok end
    if extra ~= nil then args[#args + 1] = extra end
    if #args >= 3 then mp.commandv(unpack_fn(args)) end
end

-- ---------------------------------------------------------------------------
-- Persist
-- ---------------------------------------------------------------------------

local function write_tag(tag)
    local path = path_for(tag)
    if not path then return end
    local text = cf:render(tag)
    if text == (fs.read_file(path) or "") then return end   -- nothing to write
    if text == "" and not fs.exists(path) then return end   -- don't create empty files
    if tag:match("^script%-opts/") then platform.mkdir_p(SCRIPT_OPTS_DIR) end
    if not fs.write_atomic(path, text) then
        mp.osd_message("Changed for now, but it couldn't be saved: "
            .. fs.basename(path) .. " can't be written", 5)
    end
end

local function sync_libplacebo()
    local opts = find_setting("libplacebo-opts", "mpv")
    if opts then opts.value = cf:get_key_value_content("libplacebo") end
    return opts
end

-- Called after a setting is committed in the editor. Returns false to make the
-- editor revert the value (mpv rejected it).
-- `reset` removes the setting's line instead of writing a value.
local function on_change(setting, _, reset)
    local v = setting.value

    -- live controls are owned by a feature script: just tell it
    if setting.message and setting.message ~= "" then
        send_script_message(setting.message, v or "")
        return true
    end

    -- apply first: mpv validates the value, so a typo never reaches mpv.conf
    if setting.file == "mpv" then
        local ok, err = apply_option(setting.name, v, setting.default)
        setting.live_failed = not ok or nil
        if not ok then
            if setting.kind == "string" then
                mp.osd_message("Invalid value for " .. setting.name .. ": " .. tostring(err), 4)
                return false
            end
            msg.verbose(string.format("could not apply %s=%s live (%s)",
                setting.name, tostring(v), tostring(err)))
        end
    end

    -- merge with what's on disk now, then re-apply this one change
    reload_from_disk()
    setting.value = v
    if reset then setting.remove = true else setting.explicit = true end

    if setting.file == "libplacebo" then
        local opts = sync_libplacebo()
        if opts then apply_option("libplacebo-opts", opts.value, "") end
    elseif setting.file and conffile.is_raw_tag(setting.file) then
        apply_script_opt(setting)
    end

    if setting.file == "mpv" or setting.file == "libplacebo" then
        write_tag("mpv")
    else
        write_tag(setting.file)
    end

    if setting.notify and setting.notify ~= "" then send_script_message(setting.notify) end
    return true
end

local function on_reset(setting)
    if setting.property then
        setting.value = setting.default
    else
        setting.value = setting.kind == "string" and "" or setting.default
    end
    if on_change(setting, nil, true) ~= false then
        mp.osd_message("Reset " .. panel.prettify(setting.name) .. " to default", 2)
    end
end

-- ---------------------------------------------------------------------------
-- Entry point
-- ---------------------------------------------------------------------------

-- Only one menu may exist at a time. Free-text editing briefly unbinds the
-- menu's keys (so a global "open" key becomes live again); ignore re-opens.
local active

local function open_menu(category)
    if active and not active.closed then
        if category and category ~= "" then
            active:select_category(category); active:render()
        end
        return
    end
    if not settings and not load_definitions() then
        mp.osd_message("Settings could not be loaded (see the console log)", 4)
        return
    end
    reload_from_disk()
    refresh_live()
    active = panel.open(model.new({
        items = settings,
        on_change = on_change,
        on_reset = on_reset,
        start_category = (category ~= "" and category) or nil,
    }))
end

mp.add_key_binding(nil, "open", function() open_menu() end)
mp.register_script_message("open", open_menu)

-- Load eagerly so errors surface at startup rather than on first keypress.
load_definitions()

-- First run: the right-click menu is Encore's only entry point, so say so once
-- (on the idle screen, where the user is looking for what to do).
do
    local marker = fs.expand("~~state/encore-welcomed")
    if not fs.exists(marker) then
        mp.add_timeout(1, function()
            if not mp.get_property_native("idle-active") then return end
            mp.osd_message("Encore: right-click for the menu", 5)
            local dir = marker:match("^(.*)[/\\]")
            if dir then platform.mkdir_p(dir) end
            fs.write_atomic(marker, "")
        end)
    end
end
