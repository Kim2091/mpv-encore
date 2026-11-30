-- encore-fs -- shared file and path helpers for the Encore scripts.
--
--   package.path = mp.command_native({"expand-path", "~~/script-modules/?.lua"})
--                  .. ";" .. package.path
--   local fs = require "encore-fs"
--
-- Every script that persists state goes through write_atomic, so a crash or a
-- failed rename can never leave the user's mpv.conf (or a JSON store) empty.

local mp = require "mp"
local utils = require "mp.utils"
local msg = require "mp.msg"

local M = {}

function M.expand(p) return mp.command_native({ "expand-path", p }) end

function M.trim(s) return (tostring(s):gsub("^%s+", ""):gsub("%s+$", "")) end

-- Whole file as a string, or nil when it can't be read.
function M.read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

function M.exists(path)
    return utils.file_info(path) ~= nil
end

-- Write `bytes` to `path` without ever leaving a truncated file behind: write a
-- temp file next to it, then rename over the original (atomic on POSIX). Where
-- rename can't overwrite (Windows), move the original aside to a .bak first and
-- restore it if the swap fails. Returns true, or false and an error string.
function M.write_atomic(path, bytes)
    local tmp = path .. ".encore-tmp"
    local w, err = io.open(tmp, "wb")
    if not w then
        msg.error("cannot write " .. tmp .. ": " .. tostring(err))
        return false, err
    end
    local ok_w, werr = w:write(bytes)
    w:close()
    if not ok_w then
        os.remove(tmp)
        msg.error("cannot write " .. tmp .. ": " .. tostring(werr))
        return false, werr
    end
    if os.rename(tmp, path) then return true end

    local bak = path .. ".encore-bak"
    os.remove(bak)
    local had_original = os.rename(path, bak)
    local ok, rerr = os.rename(tmp, path)
    if not ok then
        if had_original then os.rename(bak, path) end
        os.remove(tmp)
        msg.error("cannot replace " .. path .. ": " .. tostring(rerr))
        return false, rerr
    end
    os.remove(bak)
    return true
end

-- JSON stores. json_load returns `default` when the file is missing or invalid.
function M.json_load(path, default)
    local raw = M.read_file(path)
    if not raw or raw == "" then return default end
    local data = utils.parse_json(raw)
    if data == nil then
        msg.warn("ignoring unreadable " .. path)
        return default
    end
    return data
end

function M.json_save(path, data)
    local json, err = utils.format_json(data)
    if not json then
        msg.error("cannot encode " .. path .. ": " .. tostring(err))
        return false
    end
    return M.write_atomic(path, json)
end

-- Line-based in-place editing of a text config file, preserving its BOM and
-- line endings. `fn(lines)` gets an array of lines (no terminators); if it
-- returns a table, that is written back atomically. A missing file is passed
-- as an empty array (and only created if fn returns lines).
-- Returns fn's result.
function M.edit_lines(path, fn)
    local raw = M.read_file(path) or ""
    local bom = ""
    if raw:sub(1, 3) == "\239\187\191" then bom, raw = raw:sub(1, 3), raw:sub(4) end
    local eol = raw:find("\r\n", 1, true) and "\r\n" or "\n"
    local text = raw:gsub("\r\n", "\n")
    local lines = {}
    if text ~= "" then
        local had_final = text:sub(-1) == "\n"
        if had_final then text = text:sub(1, -2) end
        for l in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = l end
    end
    local out = fn(lines)
    if type(out) == "table" then
        local body = table.concat(out, eol)
        if #out > 0 then body = body .. eol end
        M.write_atomic(path, bom .. body)
    end
    return out
end

-- Paths ---------------------------------------------------------------------

function M.is_url(p)
    return p:match("^%a[%w%+%-%.]*://") ~= nil
end

function M.is_absolute(p)
    return p:match("^%a:[\\/]") ~= nil or p:match("^[\\/]") ~= nil
end

-- Resolve a path relative to mpv's working directory. URLs pass through.
function M.abs_path(p)
    if not p or p == "" or M.is_url(p) or M.is_absolute(p) then return p end
    local cwd = mp.get_property("working-directory")
    if cwd and cwd ~= "" then return utils.join_path(cwd, p) end
    return p
end

function M.basename(p)
    return (p:gsub("[\\/]+$", ""):match("[^\\/]+$")) or p
end

-- basename without its extension
function M.stem(p)
    local b = M.basename(p)
    return b:match("^(.+)%.[^.]+$") or b
end

-- mpv.conf value quoting. Plain values stay bare; values with characters that
-- would be misread get quoted; a value containing both quote kinds (or a
-- newline) uses mpv's length-prefixed %n% form, which needs no escaping.
function M.escape_conf_value(value)
    value = tostring(value or "")
    local has_s, has_d = value:find("'", 1, true), value:find('"', 1, true)
    if (has_s and has_d) or value:find("\n", 1, true) then
        return "%" .. #value .. "%" .. value
    end
    if has_s then return '"' .. value .. '"' end
    if has_d then return "'" .. value .. "'" end
    if value:find("#", 1, true) or value:sub(1, 1) == "%" or value:match("^%s")
        or value:match("%s$") then
        return "'" .. value .. "'"
    end
    return value
end

return M
