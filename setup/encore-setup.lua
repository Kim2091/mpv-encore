-- encore-setup.lua -- installs, updates or removes Encore; the setup windows
-- (setup/windows.ps1 and install.sh) are thin front ends for this.
--
-- It runs inside mpv, so mpv itself says where its config folder is (portable
-- installs, Scoop, Flatpak and MPV_HOME all work) and every system shares the
-- same copying code:
--
--   ENCORE_SETUP_ACTION=status|install|remove  ENCORE_SETUP_OUT=<result file>
--   mpv --idle=yes --vo=null --ao=null --load-scripts=no --script=setup/encore-setup.lua
--
-- The result file holds "key=value" lines: ok, error, state (none | installed),
-- installed, version, folder, mpv, note.
--
-- encore-install.json in the config folder records what was installed. The
-- user's own settings (mpv.conf, encore.conf, bookmarks, ...) are never touched.

local utils = require "mp.utils"

local env = {}
for _, kv in ipairs(utils.get_env_list()) do
    local k, v = kv:match("^(ENCORE_SETUP_[A-Z]+)=(.*)$")
    if k then env[k] = v end
end

local unpack = table.unpack or unpack
local result = {}
local function finish()
    local lines = {}
    for _, k in ipairs({ "ok", "error", "state", "installed", "version", "folder", "mpv", "note" }) do
        if result[k] then
            lines[#lines + 1] = k .. "=" .. tostring(result[k]):gsub("[\r\n]+", " ")
        end
    end
    local text = table.concat(lines, "\n") .. "\n"
    local f = env.ENCORE_SETUP_OUT and io.open(env.ENCORE_SETUP_OUT, "wb")
    if f then f:write(text); f:close() else print(text) end
    mp.command("quit")
end

local function main()
    local here = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
    local setup_dir = here:match("^(.*)/[^/]*$") or "."
    local SRC = setup_dir .. "/.."
    package.path = SRC .. "/script-modules/?.lua;" .. package.path
    local fs = require "encore-fs"
    local platform = require "encore-platform"

    local home = mp.command_native({ "expand-path", "~~home/" })
    if not home or home == "" then error("mpv has no settings folder here", 0) end
    home = home:gsub("\\", "/"):gsub("/+$", "")
    local RECORD = home .. "/encore-install.json"

    -- Files the user may have had before Encore, or may have edited since.
    local SHARED = { "menu.conf", "script-opts/context_menu.conf" }

    local function version_in(root)
        local text = fs.read_file(root .. "/script-modules/encore-panel.lua")
        return text and text:match('ENCORE_VERSION%s*=%s*"([^"]+)"')
    end

    local function is_ours(rel)
        return not rel:find("..", 1, true) and not rel:find("\\", 1, true)
            and (rel:match("^scripts/encore%-") or rel:match("^script%-modules/encore%-")) ~= nil
    end

    local function source_files()
        local out = {}
        local function walk(rel)
            for _, f in ipairs(utils.readdir(SRC .. "/" .. rel, "files") or {}) do
                if is_ours(rel .. "/" .. f) then out[#out + 1] = rel .. "/" .. f end
            end
            for _, d in ipairs(utils.readdir(SRC .. "/" .. rel, "dirs") or {}) do
                if is_ours(rel .. "/" .. d) then walk(rel .. "/" .. d) end
            end
        end
        walk("scripts"); walk("script-modules")
        table.sort(out)
        return out
    end

    local function load_record()
        local r = utils.parse_json(fs.read_file(RECORD) or "")
        if type(r) ~= "table" then r = {} end
        for _, k in ipairs({ "files", "shipped", "originals" }) do
            if type(r[k]) ~= "table" then r[k] = {} end
        end
        return r
    end

    -- a free name next to `rel`: menu.conf.before-encore, ...-2, ...-3
    local function free_name(rel, suffix)
        local name, i = rel .. suffix, 1
        while fs.exists(home .. "/" .. name) do
            i = i + 1
            name = rel .. suffix .. "-" .. i
        end
        return name
    end

    local function describe()
        result.version = version_in(SRC) or "?"
        result.folder = home
        result.mpv = mp.get_property("mpv-version", "mpv")
        local v = version_in(home)
        result.state = v and "installed" or "none"
        result.installed = v
    end

    local function check_mpv()
        local major, minor = mp.get_property("mpv-version", ""):match("v?(%d+)%.(%d+)")
        major, minor = tonumber(major), tonumber(minor)
        if major == 0 and minor < 41 then
            error(("Encore needs mpv 0.41 or newer, and this is mpv 0.%d. "
                .. "Please update mpv, then run this again."):format(minor), 0)
        end
    end

    -- Starting PowerShell takes a second or so, so each of these handles all
    -- folders in a single call.
    local function powershell_each(paths, statement)
        local quoted = {}
        for _, p in ipairs(paths) do quoted[#quoted + 1] = "'" .. p:gsub("'", "''") .. "'" end
        mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
            args = { "powershell", "-NoProfile", "-NonInteractive", "-Command",
                "foreach ($p in " .. table.concat(quoted, ",") .. ") { try { " .. statement .. " } catch { } }" } })
    end

    local function make_dirs(files)
        local missing, seen = {}, {}
        for _, rel in ipairs(files) do
            local dir = (home .. "/" .. rel):match("^(.*)/")
            if not seen[dir] and not fs.exists(dir) then missing[#missing + 1] = dir end
            seen[dir] = true
        end
        if #missing == 0 then return end
        if platform.is_windows then
            powershell_each(missing, "[void][IO.Directory]::CreateDirectory($p)")
        else
            mp.command_native({ name = "subprocess", playback_only = false, capture_stderr = true,
                args = { "mkdir", "-p", unpack(missing) } })
        end
        for _, dir in ipairs(missing) do
            if not fs.exists(dir) then error("Couldn't create the folder " .. dir, 0) end
        end
    end

    local function write(rel, data)
        local path = home .. "/" .. rel
        if fs.read_file(path) == data then return end
        if not fs.write_atomic(path, data) then error("Couldn't write " .. path, 0) end
    end

    local function remove_empty_dirs(files)
        local dirs, seen = {}, {}
        for _, rel in ipairs(files) do
            local d = rel:match("^(.*)/")
            while d and is_ours(d) do
                if not seen[d] then seen[d] = true; dirs[#dirs + 1] = d end
                d = d:match("^(.*)/")
            end
        end
        table.sort(dirs, function(a, b) return #a > #b end)
        for i, d in ipairs(dirs) do dirs[i] = home .. "/" .. d end
        -- both only ever delete a folder that is empty
        if platform.is_windows then
            if #dirs > 0 then powershell_each(dirs, "[IO.Directory]::Delete($p)") end
        else
            for _, d in ipairs(dirs) do os.remove(d) end
        end
    end

    local function install()
        check_mpv()
        -- read everything first: an incomplete download changes nothing
        local files, data = source_files(), {}
        for _, rel in ipairs(files) do data[rel] = fs.read_file(SRC .. "/" .. rel) end
        for _, rel in ipairs(SHARED) do data[rel] = fs.read_file(SRC .. "/" .. rel) end
        if not data["scripts/encore-settings/main.lua"] or not data["script-modules/encore-panel.lua"]
            or not data["menu.conf"] or not data["script-opts/context_menu.conf"] then
            error("Some of Encore's files are missing. Please download it again and extract the whole zip.", 0)
        end

        local record = load_record()
        local kept = {}
        local all = { unpack(files) }
        for _, rel in ipairs(SHARED) do all[#all + 1] = rel end
        make_dirs(all)
        for _, rel in ipairs(files) do write(rel, data[rel]) end
        for _, rel in ipairs(SHARED) do
            local cur = fs.read_file(home .. "/" .. rel)
            if cur and cur ~= data[rel] and cur ~= record.shipped[rel] then
                -- the user's own version: keep a copy before replacing it
                local encores = cur:find("encore", 1, true) ~= nil
                local name = free_name(rel, encores and ".encore-backup" or ".before-encore")
                write(name, cur)
                kept[#kept + 1] = name
                if not encores and not record.originals[rel] then record.originals[rel] = name end
            end
            write(rel, data[rel])
        end

        -- files an older version had and this one doesn't
        local new, stale = {}, {}
        for _, rel in ipairs(files) do new[rel] = true end
        for _, rel in ipairs(record.files) do
            if type(rel) == "string" and is_ours(rel) and not new[rel] then
                os.remove(home .. "/" .. rel)
                stale[#stale + 1] = rel
            end
        end
        remove_empty_dirs(stale)

        local shipped = {}
        for _, rel in ipairs(SHARED) do shipped[rel] = data[rel] end
        write("encore-install.json", utils.format_json({
            version = version_in(SRC), files = files, shipped = shipped,
            originals = next(record.originals) and record.originals or nil,
        }))
        if #kept > 0 then
            result.note = "The menu file you had before was kept as " .. table.concat(kept, " and ") .. "."
        end
    end

    local function remove()
        local record = load_record()
        local files, seen = {}, {}
        for _, list in ipairs({ record.files, source_files() }) do
            for _, rel in ipairs(list) do
                if type(rel) == "string" and is_ours(rel) and not seen[rel] then
                    seen[rel] = true
                    files[#files + 1] = rel
                end
            end
        end
        for _, rel in ipairs(files) do
            local path = home .. "/" .. rel
            if fs.exists(path) and not os.remove(path) then error("Couldn't remove " .. path, 0) end
        end
        remove_empty_dirs(files)

        for _, rel in ipairs(SHARED) do
            local path = home .. "/" .. rel
            local cur = fs.read_file(path)
            if cur and (cur == record.shipped[rel] or cur == fs.read_file(SRC .. "/" .. rel)) then
                os.remove(path)
            elseif cur and cur:find("encore", 1, true) then
                -- an edited menu would be full of entries that no longer work
                local name = free_name(rel, ".encore-backup")
                os.rename(path, home .. "/" .. name)
                result.note = "The menu file you had edited was kept as " .. name .. "."
            end
            local original = record.originals[rel]
            if type(original) == "string" and original:sub(1, #rel + 14) == rel .. ".before-encore"
                and not original:find("/", #rel, true) and not fs.exists(path) then
                os.rename(home .. "/" .. original, path)
            end
        end
        os.remove(RECORD)
    end

    local action = env.ENCORE_SETUP_ACTION or "status"
    if action == "install" then install()
    elseif action == "remove" then remove()
    elseif action ~= "status" then error("unknown action " .. action, 0) end
    describe()
end

local ok, err = pcall(main)
result.ok = ok and "yes" or "no"
if not ok then result.error = err end
finish()
