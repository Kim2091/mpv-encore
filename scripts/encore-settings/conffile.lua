-- conffile.lua — read/write mpv config files, preserving comments & sections.
--
-- Started as a port of the config I/O in mpv.net's ConfWindow.xaml.cs; the
-- line parser now follows mpv's own config syntax (quoted "…", '…' and %n%…
-- values; an unquoted '#' starts a comment).
--
-- A single list of "conf items" (one per meaningful line) is shared across
-- every config file, tagged by a file name ("mpv", "encore", "libplacebo",
-- "script-opts/<id>"). Items carry their leading comment, inline comment and
-- [profile] so the file can be rewritten with formatting intact. Lines the user
-- didn't change stay exactly as they are, also when they set a default (that
-- can be deliberate: `deband=no` after `profile=high-quality`). Lines the parser doesn't
-- understand are kept verbatim.

package.path = mp.command_native({ "expand-path", "~~/script-modules/?.lua" })
    .. ";" .. package.path
local fs = require "encore-fs"

local M = {}

local CF = {}
CF.__index = CF

local trim = fs.trim

local function starts_with(s, prefix) return s:sub(1, #prefix) == prefix end

local escape_value = fs.escape_conf_value
M.escape_value = escape_value

-- Old option spellings mpv still accepts, mapped to the name the editor uses,
-- so an existing user line binds to the canonical setting.
local ALIASES = {
    fs = "fullscreen",
    loop = "loop-file",
    ["screenshot-directory"] = "screenshot-dir",
    ["watch-later-directory"] = "watch-later-dir",
    ["sub-border-color"] = "sub-outline-color",
    ["sub-border-size"] = "sub-outline-size",
    ["osd-border-color"] = "osd-outline-color",
    ["osd-border-size"] = "osd-outline-size",
}
M.ALIASES = ALIASES

-- script-opts files are parsed by mp.options, which takes everything after the
-- first '=' literally (no quotes, '#' only at line start: colours use '#').
local function is_raw_tag(tag) return starts_with(tag, "script-opts/") end
M.is_raw_tag = is_raw_tag

-- settings: the list produced by conf.load().
function M.new(settings)
    local self = setmetatable({}, CF)
    self.settings = settings
    self.items = {}          -- list of conf items
    self.format = {}         -- file_tag -> { bom = "", eol = "\n" }
    self.use_space = 0       -- "name = value" style count
    self.use_no_space = 0    -- "name=value" style count
    return self
end

local function read_lines(path)
    local content = fs.read_file(path)
    if not content then return nil end
    local fmt = { bom = "", eol = "\n" }
    if content:sub(1, 3) == "\239\187\191" then
        fmt.bom = content:sub(1, 3); content = content:sub(4)
    end
    if content:find("\r\n", 1, true) then fmt.eol = "\r\n" end
    content = content:gsub("\r\n", "\n"):gsub("\r", "\n")
    local lines = {}
    for line in (content .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    if lines[#lines] == "" then lines[#lines] = nil end
    return lines, fmt
end

-- Parse the part of an option line after "name": returns value, line_comment,
-- or false when it isn't valid mpv syntax. `rest` starts right after the name.
-- value is nil for a bare flag.
local function parse_value(rest)
    rest = rest:gsub("^%s+", "")
    if rest == "" then return nil, "" end                       -- bare flag
    if rest:sub(1, 1) == "#" then return nil, rest end          -- flag # comment
    if rest:sub(1, 1) ~= "=" then return false end              -- garbage
    rest = rest:sub(2):gsub("^%s+", "")

    local value, after
    local q = rest:sub(1, 1)
    if q == '"' or q == "'" then
        local close = rest:find(q, 2, true)
        if not close then return false end
        value, after = rest:sub(2, close - 1), rest:sub(close + 1)
    elseif rest:match("^%%%d+%%") then
        local n, body = rest:match("^%%(%d+)%%(.*)$")
        n = tonumber(n)
        if #body < n then return false end
        value, after = body:sub(1, n), body:sub(n + 1)
    else
        local h = rest:find("#", 1, true)
        if h then
            return trim(rest:sub(1, h - 1)), trim(rest:sub(h))
        end
        return trim(rest), ""
    end
    after = trim(after)
    if after ~= "" and after:sub(1, 1) ~= "#" then return false end
    return value, after
end

local function new_item(file_tag, fields)
    local item = {
        file = file_tag, is_section_item = false, comment = "", section = "",
        section_comment = "", line_comment = "", name = "", value = "",
    }
    for k, v in pairs(fields) do item[k] = v end
    return item
end

-- Parse one config file into conf items tagged with file_tag.
function CF:load(path, file_tag)
    local lines, fmt = read_lines(path)
    if not lines then return end
    self.format[file_tag] = fmt
    local raw_mode = is_raw_tag(file_tag)

    local comment = ""
    local in_section = false

    local function push(fields)
        fields.comment = comment
        fields.is_section_item = in_section
        self.items[#self.items + 1] = new_item(file_tag, fields)
        comment = ""
    end

    for _, raw in ipairs(lines) do
        local line = trim(raw)

        if line == "" then
            comment = comment .. "\n"
        elseif starts_with(line, "#") then
            comment = comment .. line .. "\n"
        elseif not raw_mode and starts_with(line, "[") and line:find("]", 1, true) then
            -- profile header: a placeholder item carries the header and the
            -- comment above it, so empty profiles and their notes survive.
            in_section = true
            self.items[#self.items + 1] = new_item(file_tag, {
                is_section_item = true, header = true,
                section = line:sub(1, (line:find("]", 1, true))),
                section_comment = comment,
            })
            comment = ""
        elseif raw_mode then
            local k, v = line:match("^([^=]+)=(.*)$")
            if k then
                push({ name = trim(k), value = trim(v) })
            else
                push({ raw = raw })
            end
        else
            local body = line:gsub("^%-%-", "")
            local name, rest = body:match("^([%w][%w%-_%.]*)(.*)$")
            local value, line_comment
            if name then value, line_comment = parse_value(rest) end

            if not name or value == false then
                push({ raw = raw })                 -- keep what we can't parse
            else
                name = name:lower()
                if value == nil then                -- bare flag
                    if starts_with(name, "no-") then
                        name, value = name:sub(4), "no"
                    else
                        value = "yes"
                    end
                end
                if line:find("%s=") or line:find("=%s") then
                    self.use_space = self.use_space + 1
                else
                    self.use_no_space = self.use_no_space + 1
                end
                push({ name = ALIASES[name] or name, value = value,
                       line_comment = line_comment or "", orig = line })
            end
        end
    end

    -- comments after the last option
    if comment:find("%S") then push({}) end
end

-- Expand a "libplacebo-opts" value (a comma-separated key=value list) into
-- individual "libplacebo" items.
function CF:load_libplacebo()
    local snapshot = {}
    for i, item in ipairs(self.items) do snapshot[i] = item end
    for _, item in ipairs(snapshot) do
        if item.name == "libplacebo-opts" and item.file == "mpv" and not item.is_section_item then
            self:load_key_value_list(item.value, "libplacebo")
        end
    end
end

function CF:load_key_value_list(options, file_tag)
    for pair in (options or ""):gmatch("[^,]+") do
        local eq = pair:find("=", 1, true)
        if eq then
            self.items[#self.items + 1] = new_item(file_tag, {
                name = trim(pair:sub(1, eq - 1)):lower(),
                value = trim(pair:sub(eq + 1)),
            })
        end
    end
end

-- Copy values from conf items onto the matching settings and link them, so
-- rewriting can reuse the original item (and its comments).
function CF:merge_into_settings()
    for _, setting in ipairs(self.settings) do
        setting.start_value = setting.value
        for _, item in ipairs(self.items) do
            if setting.name == item.name and setting.file == item.file
                and not item.is_section_item and not item.raw then
                setting.value = item.value
                setting.start_value = setting.value
                setting.conf_item = item
                item.setting_base = setting
            end
        end
    end
end

local function differs(setting)
    return (setting.value or "") ~= (setting.default or "")
end

-- Does this setting still have the value its line in the file gives it?
local function untouched(setting)
    local item = setting.conf_item
    return item and not setting.remove and setting.value == item.value
end

-- Should this setting have a line of its own? Normally only when it differs
-- from the default; but with a `profile=` in the file, a default the user
-- picked has to be written too, or the profile's value would win.
local function needs_line(setting, has_profile)
    if setting.remove then return false end
    if differs(setting) then return true end
    return has_profile and setting.explicit and (setting.value or "") ~= ""
end

-- Serialise a file's settings as a comma-separated key=value list (used to
-- rebuild libplacebo-opts). Options the editor doesn't know are kept.
function CF:get_key_value_content(file_tag)
    local out = {}
    for _, setting in ipairs(self.settings) do
        if setting.file == file_tag and (untouched(setting) or needs_line(setting)) then
            out[#out + 1] = setting.name .. "=" .. escape_value(setting.value)
        end
    end
    for _, item in ipairs(self.items) do
        if item.file == file_tag and not item.setting_base then
            out[#out + 1] = item.name .. "=" .. escape_value(item.value)
        end
    end
    return table.concat(out, ",")
end

-- Rebuild a config file's text from the conf items and settings, preserving
-- comments, profiles and every line that wasn't changed. Always "\n" line
-- endings; see CF:render for the on-disk form. Returns "" for an empty file.
function CF:get_content(file_tag)
    local sb = {}
    local written = {}
    local raw_mode = is_raw_tag(file_tag)
    local eq = (not raw_mode and self.use_space > self.use_no_space) and " = " or "="
    local esc = raw_mode and tostring or escape_value

    local has_profile = false
    for _, item in ipairs(self.items) do
        if item.file == file_tag and item.name == "profile" and not item.is_section_item then
            has_profile = true
        end
    end

    local function append(s) sb[#sb + 1] = s end
    local function line_for(item, value)
        -- an unchanged line is written exactly as the user wrote it
        if item.orig and value == item.value then
            append(item.orig .. "\n")
            return
        end
        append(item.name .. eq .. esc(value))
        if item.line_comment ~= "" then append(" " .. item.line_comment) end
        append("\n")
    end

    -- 1) top-level items
    for _, item in ipairs(self.items) do
        if item.file == file_tag and not item.is_section_item then
            if item.comment ~= "" then append(item.comment) end
            if item.raw then
                append(item.raw .. "\n")
            elseif item.setting_base then
                -- a setting set twice: the last line wins in mpv, and that's
                -- the one merge linked. A change goes there, and the earlier
                -- lines are dropped so a reset can't bring one back.
                local setting = item.setting_base
                if untouched(setting) then
                    line_for(item, item.value)
                    written[item.name] = true
                elseif setting.conf_item == item and needs_line(setting, has_profile) then
                    line_for(item, setting.value)
                    written[item.name] = true
                end
            elseif item.name ~= "" then
                line_for(item, item.value)
            end
        end
    end

    -- 2) settings not already in the file
    for _, setting in ipairs(self.settings) do
        if setting.file == file_tag and not written[setting.name]
            and needs_line(setting, has_profile) and not setting.conf_item then
            append(setting.name .. eq .. esc(setting.value) .. "\n")
            written[setting.name] = true
        end
    end

    -- 3) profile items, verbatim
    for _, item in ipairs(self.items) do
        if item.file == file_tag and item.is_section_item then
            if item.header then
                local so_far = table.concat(sb)
                if so_far ~= "" and not so_far:find("\n\n$")
                    and not item.section_comment:find("^\n") then
                    append("\n")
                end
                if item.section_comment ~= "" then append(item.section_comment) end
                append(item.section .. "\n")
            else
                if item.comment ~= "" then append(item.comment) end
                if item.raw then
                    append(item.raw .. "\n")
                elseif item.name ~= "" then
                    line_for(item, item.value)
                end
            end
        end
    end

    local text = trim(table.concat(sb))
    if text == "" then return "" end
    return text .. "\n"
end

-- get_content in the file's original encoding (BOM and line endings kept).
function CF:render(file_tag)
    local text = self:get_content(file_tag)
    local fmt = self.format[file_tag] or { bom = "", eol = "\n" }
    if fmt.eol ~= "\n" then text = text:gsub("\n", fmt.eol) end
    return fmt.bom .. text
end

return M
