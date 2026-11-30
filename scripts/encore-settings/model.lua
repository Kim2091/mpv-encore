-- model.lua — how the settings editor presents and edits settings in the
-- shared encore-panel (labels, markers, detail pane, edit flows).
--
-- M.new(opts) returns a panel model. opts:
--   items      the settings array (conf.lua)
--   on_change  function(setting, old_value) -> ok   persist + live-apply
--   on_reset   function(setting)                    reset to default
--   start_category   category path to open at (optional)

local panel = require "encore-panel"
local platform = require "encore-platform"

local M = {}

local prettify = panel.prettify

-- The category tree, top to bottom. Categories not listed sort after these.
M.CATEGORY_ORDER = {
    "Playback", "Playback/Resume & History", "Playback/Playlist & Files",
    "Playback/Seeking & Chapters",
    "Video", "Video/Decoding", "Video/Deinterlacing", "Video/Scaling", "Video/Frame Timing",
    "Video/Debanding & Dithering", "Video/HDR & Tone Mapping", "Video/Color",
    "Video/Position & Aspect", "Video/Renderer", "Video/libplacebo",
    "Audio", "Audio/Output", "Audio/Loudness", "Audio/ReplayGain",
    "Subtitles", "Subtitles/Selection", "Subtitles/Appearance",
    "Subtitles/Position & Timing", "Subtitles/ASS", "Subtitles/Secondary",
    "Window", "Window/Size & Position",
    "Interface", "Interface/OSD Bar", "Interface/On-Screen Controller",
    "Interface/Context Menu", "Interface/Built-in Scripts",
    "Screenshots", "Input", "Network & Cache", "Network & Cache/YouTube & Streaming",
    "Encore",
}

local function truthy(v)
    v = tostring(v or ""):lower()
    return v == "yes" or v == "true" or v == "1"
end

local function non_default(s)
    return s.kind ~= "command" and (s.value or "") ~= (s.default or "")
end

local function changed_this_session(s)
    return s.kind ~= "command" and (s.value or "") ~= (s.session_start or s.value or "")
end

local function value_str(s)
    if s.kind == "command" then return "" end
    local v = s.value
    if v == nil or v == "" then
        return (s.default and s.default ~= "") and s.default or "(default)"
    end
    return v
end

local function is_yes_no(s)
    if s.kind ~= "option" or #s.options ~= 2 then return false end
    local set = {}
    for _, o in ipairs(s.options) do set[o.name] = true end
    return set.yes and set.no
end

function M.new(opts)
    local model = {
        title = "Settings",
        items = opts.items,
        activate_label = "edit",
        category_order = M.CATEGORY_ORDER,
        start_category = opts.start_category,
        empty_detail = "Select a setting to see its description.",
        smart_categories = {
            { name = "Changed", filter = function(_, s) return non_default(s) end },
        },
    }

    function model.label_of(_, s)
        local l = prettify(s.name)
        if s.kind == "command" then l = l .. "…" end
        return l
    end

    function model.value_of(_, s) return value_str(s) end

    -- *  changed this session   ●  differs from mpv's default
    function model.marker_of(_, s)
        if changed_this_session(s) then return "*" end
        if non_default(s) then return "●" end
        return ""
    end

    -- search covers the name, category, help and every choice's name and help,
    -- so typing "vaapi" finds hwdec
    function model.search_text(_, s)
        if not s._haystack then
            local parts = { s.name, s.directory or "", s.help or "" }
            for _, o in ipairs(s.options or {}) do
                parts[#parts + 1] = o.name
                parts[#parts + 1] = o.help or ""
            end
            s._haystack = table.concat(parts, " "):lower()
        end
        return s._haystack
    end

    -- `depends = <name>`: shown only while that setting is truthy
    function model.visible(menu, s)
        if not s.depends then return true end
        local dep = menu.by_name[s.depends]
        if not dep then return true end
        return truthy(dep.value ~= "" and dep.value or dep.default)
    end

    function model.detail(_, s)
        local b = {}
        b[#b + 1] = { t = "title", text = model.label_of(nil, s) }
        if s.kind == "command" then
            if s.help and s.help ~= "" then
                b[#b + 1] = { t = "gap" }
                b[#b + 1] = { t = "text", text = s.help }
            end
            b[#b + 1] = { t = "gap" }
            b[#b + 1] = { t = "action", text = "Open…", command = s.command }
            return b
        end
        b[#b + 1] = { t = "sub", text = s.name }
        b[#b + 1] = { t = "gap" }
        b[#b + 1] = { t = "text", text = "value:  " .. value_str(s) }
        if s.help and s.help ~= "" then
            b[#b + 1] = { t = "gap" }
            b[#b + 1] = { t = "text", text = s.help }
        end
        b[#b + 1] = { t = "gap" }
        local meta = {}
        if s.default and s.default ~= "" then meta[#meta + 1] = "default: " .. s.default end
        if s.recommended and s.recommended ~= "" then
            meta[#meta + 1] = "recommended: " .. s.recommended
        end
        if s.type and s.type ~= "" then meta[#meta + 1] = "type: " .. s.type end
        if s.file and s.file ~= "live" then meta[#meta + 1] = "file: " .. s.file end
        b[#b + 1] = { t = "text", text = table.concat(meta, "   ·   "), c = "dim" }
        if s.restart or s.live_failed then
            b[#b + 1] = { t = "text", text = "Takes effect after restarting mpv.", c = "dim" }
        end
        if s.url and s.url ~= "" then
            b[#b + 1] = { t = "link", text = s.url, url = s.url }
        end
        return b
    end

    local function commit(menu, s, v)
        local old = s.value
        s.value = v
        if opts.on_change(s, old) == false then s.value = old end
        menu:refresh()
    end

    local function ask(menu, s)
        local hint = s.type and (" [" .. s.type .. "]") or ""
        menu:ask_text{
            id = s.name, prompt = s.name .. hint, default = s.value, return_item = s,
            on_submit = function(text) commit(menu, s, text) end,
        }
    end

    function model.on_activate(menu, s)
        if s.kind == "command" then
            menu:close()
            mp.command(s.command)
        elseif is_yes_no(s) then
            -- a yes/no flag toggles in place
            local cur = (s.value ~= nil and s.value ~= "") and s.value or s.default
            commit(menu, s, cur == "yes" and "no" or "yes")
        elseif s.kind == "option" then
            local choices = {}
            for _, o in ipairs(s.options) do
                choices[#choices + 1] = { label = o.text or o.name, value = o.name, help = o.help }
            end
            menu:choose{
                title = "Choose: " .. prettify(s.name),
                options = choices, current = s.value,
                detail_item = s, return_item = s,
                on_pick = function(v) commit(menu, s, v) end,
            }
        elseif (s.type == "folder" or s.type == "file") and platform.has_dialog() then
            menu:choose{
                title = prettify(s.name),
                options = {
                    { label = "Browse…", value = "browse" },
                    { label = "Type a path…", value = "type" },
                    { label = "Clear", value = "clear" },
                },
                detail_item = s, return_item = s,
                on_pick = function(v)
                    if v == "clear" then
                        commit(menu, s, "")
                    elseif v == "type" then
                        mp.add_timeout(0, function() ask(menu, s) end)
                    else
                        platform.open_dialog({
                            title = prettify(s.name), directory = s.type == "folder",
                            dir = (s.value ~= "" and s.type == "folder")
                                and mp.command_native({ "expand-path", s.value }) or nil,
                        }, function(paths)
                            if paths[1] and not menu.closed then commit(menu, s, paths[1]) end
                        end)
                    end
                end,
            }
        else
            ask(menu, s)
        end
    end

    if opts.on_reset then
        function model.on_reset(_, s)
            if s.kind ~= "command" then opts.on_reset(s) end
        end
    end

    return model
end

return M
