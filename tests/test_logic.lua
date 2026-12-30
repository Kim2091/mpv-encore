-- Headless logic tests for the settings editor (conf.lua, conffile.lua,
-- editor_conf.txt) and the shared modules, run inside mpv.
-- Run from the repository root:
--   mpv --no-config --idle=once --script=tests/test_logic.lua
local DIR = "scripts/encore-settings"   -- relative to the repo root (cwd)
package.path = DIR .. "/?.lua;script-modules/?.lua;" .. package.path

local conf = require "conf"
local conffile = require "conffile"
local fs = require "encore-fs"

local fails = 0
local function check(cond, label)
    print((cond and "  ok  " or " FAIL ") .. label)
    if not cond then fails = fails + 1 end
end

local tmpdir = (os.getenv("TMPDIR") or os.getenv("TEMP") or os.getenv("TMP") or "/tmp"):gsub("\\", "/")
local function tmpfile(name) return tmpdir .. "/encore_test_" .. name end

local content = fs.read_file(DIR .. "/editor_conf.txt")
local platform = mp.get_property_native("platform")

-- ===========================================================================
print("=== parser ===")
local settings = conf.load(content, platform)
local all = conf.load(content)          -- every platform's settings

check(#all >= 161, "at least 161 settings (got " .. #all .. ")")

local by, seen, dupes, nodir = {}, {}, {}, {}
for _, s in ipairs(settings) do
    local key = (s.file or "?") .. ":" .. s.name
    if seen[key] then dupes[#dupes + 1] = key end
    seen[key] = true
    by[key] = s
    if by[s.name] == nil then by[s.name] = s end
    if not s.directory or s.directory == "" then nodir[#nodir + 1] = key end
end
check(#dupes == 0, "unique file:name (dupes: " .. table.concat(dupes, ", ") .. ")")
check(#nodir == 0, "every setting has a directory (missing: " .. table.concat(nodir, ", ") .. ")")

check(by["video-sync"] and by["video-sync"].kind == "option", "video-sync is option")
check(by["video-sync"].default == "audio", "video-sync default=audio")
check(by["video-sync"].help:find("\n") ~= nil, "help newline unescaped")
check(by["mpv:sub-color"].type == "color", "sub-color type=color")
check(by["mpv:vo"].url ~= nil, "vo has url")
check(by["mpv:cache"].url == "https://mpv.io/manual/master/#options-cache"
    or by["mpv:cache"].url ~= nil, "mpv options get a manual url")
check(by["process-instance"] == nil, "process-instance removed")
check(by["remember-state"] and by["remember-state"].file == "encore", "remember-state is file=encore")
check(by["remember-volume"].depends == "remember-state", "remember-volume depends on remember-state")

-- platform filtering
local function find(list, name)
    for _, s in ipairs(list) do if s.name == name then return s end end
end
local function option_names(s)
    local t = {}
    for _, o in ipairs(s.options) do t[o.name] = true end
    return t
end
local lin, win = conf.load(content, "linux"), conf.load(content, "windows")
check(option_names(find(lin, "hwdec")).vaapi and not option_names(find(lin, "hwdec")).d3d11va,
    "hwdec: linux sees vaapi, not d3d11va")
check(option_names(find(win, "hwdec")).d3d11va and not option_names(find(win, "hwdec")).vaapi,
    "hwdec: windows sees d3d11va, not vaapi")
check(find(lin, "d3d11va-zero-copy") == nil and find(win, "d3d11va-zero-copy") ~= nil,
    "os = windows settings only on windows")

-- ===========================================================================
print("=== settings vs this mpv ===")
local PSEUDO = { auto = true }
local bad = {}
for _, s in ipairs(settings) do
    if s.file == "mpv" and s.kind ~= "command" then
        local base = "option-info/" .. s.name
        if not mp.get_property(base .. "/name") then
            bad[#bad + 1] = s.name .. ": not an option"
        else
            local otype = mp.get_property(base .. "/type")
            local choices = mp.get_property_native(base .. "/choices")
            if s.kind == "option" and type(choices) == "table" and #choices > 0 then
                local valid = {}
                for _, c in ipairs(choices) do valid[tostring(c)] = true end
                for _, o in ipairs(s.options) do
                    if not valid[o.name] and not PSEUDO[o.name] and not tonumber(o.name)
                        and otype == "Choice" then
                        bad[#bad + 1] = s.name .. ": choice '" .. o.name .. "' unknown"
                    end
                end
            end
            if (otype == "Flag" or otype == "Choice") and s.kind == "option" then
                local def = mp.get_property(base .. "/default-value")
                -- "auto" stands for mpv's empty default (e.g. cscale)
                local same = s.default == def or (def == "" and s.default == "auto")
                if def ~= nil and not same then
                    bad[#bad + 1] = s.name .. ": default " .. tostring(s.default)
                        .. " but mpv says " .. def
                end
            end
        end
    end
end
for _, b in ipairs(bad) do print("        " .. b) end
check(#bad == 0, "every mpv setting matches mpv's option list (" .. #bad .. " problems)")

-- ===========================================================================
print("=== conffile round-trip ===")
local fixture = table.concat({
    "# my config",
    "vo=gpu-next",
    "",
    "# audio section",
    "volume = 80  # inline",
    "fullscreen # a flag with a comment",
    "no-border",
    "title=\"a b\" # quoted, then a comment",
    "sub-color='#FF0000'",
    "screenshot-directory=~/Pictures",
    "this is not valid syntax",
    "",
    "# before the first profile",
    "[first]",
    "profile-desc=hello",
    "",
    "# before the empty profile",
    "[empty]",
    "",
    "# trailing comment",
}, "\r\n") .. "\r\n"
local path = tmpfile("rt.conf")
local fh = io.open(path, "wb"); fh:write("\239\187\191" .. fixture); fh:close()

local cf = conffile.new(settings)
cf:load(path, "mpv")
cf:merge_into_settings()

check(by["mpv:vo"].value == "gpu-next", "vo read (got " .. tostring(by["mpv:vo"].value) .. ")")
if by["mpv:border"] then check(by["mpv:border"].value == "no", "no-border -> border=no") end
if by["mpv:fullscreen"] then check(by["mpv:fullscreen"].value == "yes", "flag with comment read") end
if by["mpv:title"] then check(by["mpv:title"].value == "a b", "quoted value read") end
check(by["mpv:sub-color"].value == "#FF0000", "single-quoted colour read")
if by["mpv:screenshot-dir"] then
    check(by["mpv:screenshot-dir"].value == "~/Pictures", "screenshot-directory alias")
end

local unchanged = cf:render("mpv")
check(unchanged:sub(1, 3) == "\239\187\191", "BOM preserved")
check(unchanged:find("\r\n", 1, true) ~= nil and not unchanged:find("[^\r]\n"), "CRLF preserved")

by["mpv:vo"].value = "gpu"
local out = cf:get_content("mpv")
print(out)
for _, want in ipairs({
    "# my config", "vo=gpu\n", "volume = 80  # inline", "fullscreen # a flag with a comment",
    "no-border", "title=\"a b\" # quoted, then a comment", "screenshot-directory=~/Pictures",
    "sub-color='#FF0000'",
    "this is not valid syntax", "# before the first profile\n[first]",
    "# before the empty profile\n[empty]", "# trailing comment",
}) do
    check(out:find(want, 1, true) ~= nil, "kept: " .. want:gsub("\n", "\\n"))
end
os.remove(path)

-- quoting
local esc = conffile.escape_value
check(esc("plain") == "plain", "plain value unquoted")
check(esc("#FF0000") == "'#FF0000'", "# gets quoted")
check(esc([[it's "x"]]) == "%8%it's \"x\"", "both quotes use %n% form")

-- script-opts files are raw
local so = tmpfile("osc.conf")
fh = io.open(so, "wb"); fh:write("# osc\nseekbarstyle=bar\ncolor=#FFFFFF\n"); fh:close()
local cf2 = conffile.new({})
cf2:load(so, "script-opts/osc")
check(cf2:get_content("script-opts/osc"):find("color=#FFFFFF", 1, true) ~= nil,
    "script-opts values written raw")
os.remove(so)

-- ===========================================================================
print("=== encore-fs ===")
local p = tmpfile("atomic.txt")
fs.write_atomic(p, "one")
fs.write_atomic(p, "two")
check(fs.read_file(p) == "two", "write_atomic replaces")
fh = io.open(p, "wb"); fh:write("\239\187\191a\r\nb\r\n"); fh:close()
fs.edit_lines(p, function(lines) lines[#lines + 1] = "c"; return lines end)
check(fs.read_file(p) == "\239\187\191a\r\nb\r\nc\r\n", "edit_lines keeps BOM and CRLF")
os.remove(p)
check(fs.basename("/a/b/c.glsl") == "c.glsl" and fs.stem("/a/b/c.glsl") == "c", "basename/stem")
check(fs.is_url("https://x") and not fs.is_url("/x"), "is_url")

-- a write goes through a symlink and keeps the file's permissions
if platform ~= "windows" then
    local real, link = tmpfile("real.conf"), tmpfile("link.conf")
    local function run(...)
        return mp.command_native({ name = "subprocess", args = { ... }, playback_only = false,
                                   capture_stdout = true }).stdout
    end
    os.remove(link)
    fs.write_atomic(real, "one")
    run("chmod", "600", real)
    run("ln", "-s", real, link)
    fs.write_atomic(link, "two")
    check(fs.read_file(real) == "two", "write through a symlink updates its target")
    check((run("readlink", link) or "") ~= "", "the symlink is still a symlink")
    check(require("mp.utils").file_info(real).mode % 512 == 384, "permissions kept (600)")
    os.remove(link); os.remove(real)
end

-- an unreadable JSON store is moved aside, not overwritten
do
    local store = tmpfile("store.json")
    fh = io.open(store, "wb"); fh:write('{"a":[1,'); fh:close()
    check(type(fs.json_load(store, {})) == "table" and not fs.exists(store),
        "unreadable JSON store moved aside")
    mp.osd_message("", 0)       -- don't repeat the notice through the test log
    local dir, base = store:match("^(.*)/([^/]+)$")
    local kept = 0
    for _, f in ipairs(require("mp.utils").readdir(dir, "files") or {}) do
        if f:sub(1, #base + 12) == base .. ".unreadable-" then
            if fs.read_file(dir .. "/" .. f) == '{"a":[1,' then kept = kept + 1 end
            os.remove(dir .. "/" .. f)
        end
    end
    check(kept == 1, "its contents are kept")
end

-- ===========================================================================
print("=== lines the user didn't change ===")
local function conf_case(text, edit)
    local f = tmpfile("case.conf")
    local h = io.open(f, "wb"); h:write(text); h:close()
    local list = conf.load(content, platform)
    local c = conffile.new(list)
    c:load(f, "mpv"); c:load_libplacebo(); c:merge_into_settings()
    os.remove(f)
    if edit then
        edit(function(name, file)
            for _, s in ipairs(list) do
                if s.name == name and s.file == (file or "mpv") then return s end
            end
        end)
    end
    return c:get_content("mpv"), c
end
local P = "profile=high-quality\n"
check(conf_case(P .. "deband=no\nvolume=70\nvolume=60\n") == P .. "deband=no\nvolume=70\nvolume=60\n",
    "explicit defaults and repeated lines survive")
check(conf_case("volume=70\nvolume=60\n", function(s) s("volume").value = "50" end)
    == "volume=50\n", "changing a repeated setting leaves one line")
check(conf_case("volume=70\nvolume=60\n", function(s)
    s("volume").value = ""; s("volume").remove = true end) == "", "reset removes every line")
check(conf_case("deband=no\n", function(s) s("deband").remove = true end) == "",
    "reset removes an explicit default")
local function pick_no(s) s("deband").value = "no"; s("deband").explicit = true end
check(conf_case(P .. "deband=yes\n", pick_no) == P .. "deband=no\n",
    "a chosen default is written when a profile is set")
check(conf_case(P, pick_no) == P .. "deband=no\n", "... also without an earlier line")
check(conf_case("deband=yes\n", pick_no) == "", "a chosen default needs no line otherwise")
do
    local _, c = conf_case("libplacebo-opts=deband=yes,some_new_option=3\n")
    local v = c:get_key_value_content("libplacebo")
    check(v:find("deband=yes", 1, true) and v:find("some_new_option=3", 1, true),
        "unknown libplacebo options are kept")
end

-- ===========================================================================
print("=== input.conf shader bindings ===")
local ic = require "encore-inputconf"
local function tp(cmd) return ic.shader_toggle_path(cmd, ":") end
check(tp('change-list glsl-shaders toggle "~~/a b.glsl"') == "~~/a b.glsl", "quoted toggle")
check(tp("no-osd change-list glsl-shaders toggle ~~/a.glsl # note") == "~~/a.glsl",
    "prefix, bare path and comment")
check(tp([[change-list glsl-shaders toggle "C:\\s\\a.glsl"]]) == [[C:\s\a.glsl]], "escaped backslashes")
check(tp('cycle-values glsl-shaders "~~/a.glsl" ""') == "~~/a.glsl", "on/off cycle")
check(tp('change-list glsl-shaders toggle "~~/a.glsl"; show-text hi') == nil, "second command: left alone")
check(tp('cycle-values glsl-shaders "~~/a.glsl" "~~/b.glsl" ""') == nil, "several shaders: left alone")
check(tp('change-list glsl-shaders set "~~/a.glsl:~~/b.glsl"') == nil, "shader list: left alone")
check(tp('change-list glsl-shaders clr ""') == nil, "clear: left alone")
check(ic.norm_key("a") ~= ic.norm_key("A") and ic.norm_key("ctrl+a") == ic.norm_key("Ctrl+a")
    and ic.norm_key("f2") == ic.norm_key("F2"), "key names compare the way mpv does")

-- ===========================================================================
print("=== panel ===")
do
    local panel = require "encore-panel"
    local m = panel.open({ title = "test", items = {
        { name = "video-sync", cat = "Video" }, { name = "sub-font-size", cat = "Subtitles" } } })
    local function first(q)
        m.query = q; m:rebuild_list()
        return #m.list_rows == 1 and m.list_rows[1].ref.name or nil
    end
    check(first("video-sync") == "video-sync", "search by option name")
    check(first("Video Sync") == "video-sync", "search by displayed name")
    check(first("size subtitles ") == "sub-font-size", "words in any order")
    check(first("video font") == nil, "every word must match")
    m:close()
    local drawn = false
    m.overlay = { update = function() drawn = true end, remove = function() end }
    m:reload({ { name = "x", cat = "C" } })
    check(not drawn, "a closed panel never draws again")
end

print("=== " .. (fails == 0 and "ALL PASSED" or (fails .. " FAILURES")) .. " ===")
mp.command("quit")
