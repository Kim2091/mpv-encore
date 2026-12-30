-- encore-inputconf -- reading the commands in the user's input.conf.
--
-- The shader manager can take over a key binding that only toggles one shader.
-- It then deletes the line, so a line that does anything else (a second
-- command, a cycle through several shaders) must never be recognised here.

local M = {}

-- command prefixes that don't change what the command does
local PREFIXES = {
    ["no-osd"] = true, ["osd-auto"] = true, ["osd-bar"] = true, ["osd-msg"] = true,
    ["osd-msg-bar"] = true, ["raw"] = true, ["expand-properties"] = true,
    ["repeatable"] = true, ["nonrepeatable"] = true, ["async"] = true, ["sync"] = true,
}

-- Split one command into its arguments. Returns nil when the line holds more
-- than one command, or quoting this parser doesn't handle.
local function split_args(cmd)
    local args, i = {}, 1
    while true do
        i = cmd:find("%S", i)
        if not i then return args end
        local c = cmd:sub(i, i)
        if c == "#" then return args end
        if c == ";" or c == "!" or c == "`" then return nil end
        if c == '"' then
            local out = {}
            i = i + 1
            while true do
                local ch = cmd:sub(i, i)
                if ch == "" then return nil end
                if ch == '"' then break end
                if ch == "\\" then
                    i = i + 1
                    ch = cmd:sub(i, i)
                    if ch ~= "\\" and ch ~= '"' then return nil end
                end
                out[#out + 1] = ch
                i = i + 1
            end
            args[#args + 1] = table.concat(out)
            i = i + 1
        elseif c == "'" then
            local close = cmd:find("'", i + 1, true)
            if not close then return nil end
            args[#args + 1] = cmd:sub(i + 1, close - 1)
            i = close + 1
        else
            local word = cmd:match("^[^%s;]+", i)
            args[#args + 1] = word
            i = i + #word
        end
    end
end

-- The shader path if `cmd` does nothing but switch ONE shader on or off:
--   change-list glsl-shaders toggle|append|set <path>
--   cycle-values glsl-shaders <path> ""
-- nil otherwise. `sep` is the OS path-list separator (":" or ";").
function M.shader_toggle_path(cmd, sep)
    local args = split_args(cmd)
    if not args then return nil end
    while args[1] and PREFIXES[args[1]] do table.remove(args, 1) end
    if args[2] ~= "glsl-shaders" then return nil end

    local path
    if args[1] == "change-list" and #args == 4 then
        local op = args[3]
        if op == "toggle" or op == "append" or op == "set" then path = args[4] end
        if op == "set" and path and path:find(sep, 1, true) then return nil end
    elseif args[1] == "cycle-values" and #args == 4 then
        if args[4] == "" then path = args[3] elseif args[3] == "" then path = args[4] end
        if path and path:find(sep, 1, true) then return nil end
    end
    if path == "" then return nil end
    return path
end

-- Normalise a key name for comparison: names and modifiers ignore case, but a
-- single character doesn't ("a" and "A" are different keys to mpv).
function M.norm_key(key)
    local mods, last = key:match("^(.*%+)(.+)$")
    if not mods then mods, last = "", key end
    if #last > 1 and not last:find("[\128-\255]") then last = last:lower() end
    return mods:lower() .. last
end

return M
