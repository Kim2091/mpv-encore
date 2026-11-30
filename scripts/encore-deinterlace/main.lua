-- encore-deinterlace — choose which deinterlacing filter mpv uses.
--
-- mpv's --deinterlace always inserts its own pick (bwdif, or the hardware
-- decoder's post-processor). This script lets you choose the filter and its
-- output rate (Settings → Video → Deinterlacing).
--
-- With a filter chosen, Encore takes over mpv's deinterlace switch: the `d`
-- key, right-click → Video → Deinterlace, and deinterlace=yes|auto in mpv.conf
-- all keep working, but turn on the chosen filter (as a labelled vf entry,
-- @encore-deint, so your own vf chain is untouched) instead of mpv's. With the
-- filter left on "auto", mpv's built-in behaviour is unchanged.
--
-- State for the menu checkmark: user-data/encore-deinterlace (bool).
-- script-message-to encore_deinterlace reload   re-read settings, re-apply

package.path = mp.command_native({ "expand-path", "~~/script-modules/?.lua" })
    .. ";" .. package.path

local msg = require "mp.msg"
local config = require "encore-config"

local LABEL = "@encore-deint"

-- How each choice is built. `rate` = the filter takes a frame/field rate
-- option, given as { frame-value, field-value }.
local FILTERS = {
    bwdif        = { name = "bwdif",        rate = { "send_frame", "send_field" } },
    yadif        = { name = "yadif",        rate = { "send_frame", "send_field" } },
    w3fdif       = { name = "w3fdif",       rate = { "frame", "field" } },
    estdif       = { name = "estdif",       rate = { "frame", "field" } },
    bwdif_vulkan = { name = "bwdif_vulkan", rate = { "send_frame", "send_field" } },
    bwdif_cuda   = { name = "bwdif_cuda",   rate = { "send_frame", "send_field" } },
    yadif_cuda   = { name = "yadif_cuda",   rate = { "send_frame", "send_field" } },
    vavpp        = { name = "vavpp",    hw = true },
    vdpaupp      = { name = "vdpaupp",  hw = true, extra = "deint=yes" },
    d3d11vpp     = { name = "d3d11vpp", hw = true, extra = "deint=yes" },
}

-- "off" | "on" | "auto" (deinterlace only frames flagged as interlaced)
local state = "off"
local swallow_no = false     -- the next deinterlace=no is our own doing

local function choice() return config.get("deinterlace-filter", "auto") end
local function custom() return FILTERS[choice()] ~= nil end

local function ours_present()
    for _, f in ipairs(mp.get_property_native("vf") or {}) do
        if f.label == LABEL:sub(2) then return true end
    end
    return false
end

local function remove_ours()
    if ours_present() then mp.commandv("vf", "remove", LABEL) end
end

local function filter_string()
    local f = FILTERS[choice()]
    local params = {}
    local only_interlaced = state == "auto"
    if f.hw then
        if f.extra then params[#params + 1] = f.extra end
        if only_interlaced then params[#params + 1] = "interlaced-only=yes" end
    else
        local field = config.get("deinterlace-output", "field") ~= "frame"
        params[#params + 1] = "mode=" .. f.rate[field and 2 or 1]
        local parity = mp.get_property("deinterlace-field-parity", "auto")
        params[#params + 1] = "parity=" .. parity
        params[#params + 1] = "deint=" .. (only_interlaced and "interlaced" or "all")
    end
    local s = LABEL .. ":" .. f.name
    if #params > 0 then s = s .. "=" .. table.concat(params, ":") end
    return s
end

local function apply()
    if not custom() or state == "off" then
        remove_ours()
        mp.set_property_native("user-data/encore-deinterlace", false)
        return
    end
    local vf = filter_string()
    msg.verbose("deinterlace filter: " .. vf)
    local _, err = mp.command_native({ "vf", "add", vf })
    if err then
        mp.osd_message("Deinterlacer " .. choice() .. " can't run here: " .. tostring(err), 4)
        state = "off"
    end
    mp.set_property_native("user-data/encore-deinterlace", state ~= "off")
end

-- mpv's own switch changed (d key, menu, mpv.conf, settings editor)
local function on_deinterlace(_, v)
    v = tostring(v)
    if v == "true" then v = "yes" elseif v == "false" then v = "no" end
    if not custom() then
        state = v == "no" and "off" or (v == "auto" and "auto" or "on")
        remove_ours()
        mp.set_property_native("user-data/encore-deinterlace", false)
        return
    end
    if v == "no" then
        if swallow_no then swallow_no = false; return end
        state = "off"
    else
        -- while ours is running mpv's switch sits at "no", so turning it on
        -- again is a toggle: off if ours was on, otherwise on (or auto)
        if state ~= "off" and v == "yes" then
            state = "off"
        else
            state = (v == "auto") and "auto" or "on"
        end
        swallow_no = true
        mp.set_property("deinterlace", "no")     -- keep mpv's own filter out
        mp.osd_message("Deinterlace: " .. (state == "off" and "off" or choice()), 2)
    end
    apply()
end

mp.observe_property("deinterlace", "native", on_deinterlace)
mp.observe_property("deinterlace-field-parity", "native", function()
    if state ~= "off" and custom() then apply() end
end)

mp.register_script_message("reload", function()
    config.reload()
    if not custom() then
        -- hand control back to mpv in the state we were in
        local was = state
        remove_ours()
        mp.set_property_native("user-data/encore-deinterlace", false)
        if was ~= "off" then mp.set_property("deinterlace", was == "auto" and "auto" or "yes") end
        return
    end
    -- switching to a custom filter while mpv's own deinterlacer is on: take over
    local v = mp.get_property("deinterlace")
    if v ~= "no" then
        state = "off"                   -- a takeover, not a toggle
        on_deinterlace(nil, v)
        return
    end
    apply()
end)
