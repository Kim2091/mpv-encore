-- encore-menu — keep mpv's right-click menu a readable size.
--
-- On Linux and macOS mpv draws the menu itself (context_menu.lua). By default
-- it scales with the window height, so it becomes unreadable in a small window;
-- with scaling off it's a fixed size that looks tiny in a large one. This
-- script does both: it scales the menu with the window, but never below
-- `menu-font-size` (encore.conf, the size at a 720-pixel-tall window) and never
-- above 1.6 times that. The menu picks the new size up the next time it opens.
-- Windows uses the native menu, so this does nothing there.
--
-- script-message-to encore_menu reload   re-read menu-font-size

if mp.get_property_native("platform") == "windows" then return end

package.path = mp.command_native({ "expand-path", "~~/script-modules/?.lua" })
    .. ";" .. package.path

local config = require "encore-config"

local last

local function update()
    local _, h = mp.get_osd_size()
    if not h or h == 0 then return end
    -- the menu multiplies by the HiDPI scale itself; work in scaled pixels
    local hidpi = mp.get_property_number("display-hidpi-scale", 1) or 1
    local base = tonumber(config.get("menu-font-size", "18")) or 18
    local size = base * (h / hidpi) / 720
    size = math.floor(math.max(base, math.min(size, base * 1.6)) + 0.5)
    if size ~= last then
        last = size
        mp.commandv("change-list", "script-opts", "append",
            "context_menu-font_size=" .. size)
    end
end

mp.observe_property("osd-dimensions", "native", update)
mp.observe_property("display-hidpi-scale", "native", update)
mp.register_script_message("reload", function()
    config.reload()
    last = nil
    update()
end)
