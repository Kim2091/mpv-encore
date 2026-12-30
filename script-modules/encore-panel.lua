-- encore-panel.lua — a reusable ASS-drawn two-pane menu (tree + list + detail).
--
-- This is the rendering/navigation engine extracted from the settings menu so
-- more than one feature can share the exact same look and behaviour (the
-- settings editor, shader manager, bookmarks and media info all use it). It is
-- purely a UI engine: it knows nothing about settings or shaders. A host
-- supplies a "model" describing its items and a few presentation hooks.
--
-- Layout is master–detail:
--   * left pane  = the category tree ONLY (expand/collapse sub-categories);
--   * right-top  = the selected category's direct items (name = value);
--   * right-bot  = a live detail/help panel for the focused item.
-- Focus is either the tree (left) or the item list (right); the active pane gets
-- the bright accent selection bar, the inactive one a dim outline.
--
-- The model passed to M.open(model) may set:
--   title           header subtitle after "Encore"
--   items           array of host item objects (required)
--   on_change(item) called after a value commit (default no-op)
--   category_of(menu,item) -> "a/b/c" tree path     (default item.directory)
--   category_order         array of category paths to show first, in order
--   smart_categories       { {name=, filter=fn(menu,item)}, ... } virtual
--                          categories listed above the tree (e.g. "Changed")
--   label_of(menu,item)    -> display name          (default prettify(item.name))
--   value_of(menu,item)    -> value string|nil      (default item.value)
--   marker_of(menu,item)   -> status glyph          (default none)
--   hint_of(menu,item)     -> search-row hint       (default its category)
--   search_text(menu,item) -> haystack string       (default name + category)
--   visible(menu,item)     -> bool                   (default true)
--   detail(menu,item)      -> array of detail blocks (default the label)
--   on_activate(menu,item) -> handle ENTER/click     (default no-op)
--   on_reset(menu,item)    -> handle Del             (optional)
--   reset_label            footer word for Del (default "reset")
--   activate_label         footer word for Enter ("select", "edit", "copy"...)
--   start_in_list          open focused on the item list
--   start_category         category path to open at
--   empty_detail           placeholder when nothing focused
--
-- Detail blocks (returned by model.detail) are plain tables:
--   {t="title", text=}   {t="sub", text=}   {t="gap"}
--   {t="text",  text=, c="text"|"dim"|"faint"}
--   {t="link",  text=, url=}       opens url in the browser (click / Ctrl+O)
--   {t="action", text=, command=}  runs an mpv command (click / Ctrl+O)
--
-- Only one Encore panel is open at a time, across all scripts: opening one
-- closes any other.
--
-- Hosts drive custom edit flows from on_activate using the public helpers
-- menu:choose{...}, menu:ask_text{...} and menu:refresh().
--
-- It uses mp.input.get for free-text value entry (which needs a real text
-- cursor); everything else is handled here with forced key bindings.

local assdraw = require "mp.assdraw"
local input = require "mp.input"

local M = {}

-- Package version, shown in the menu header alongside the mpv version. Single
-- source of truth for the whole package — bump per release.
local ENCORE_VERSION = "2.0.0"

-- mpv's version string with the trailing git hash dropped, e.g.
-- "mpv v0.41.0-dev-g2d5dfb343" -> "mpv v0.41.0-dev".
local function mpv_version()
    return (mp.get_property("mpv-version", "mpv"):gsub("%-g%x+.*$", ""))
end

local platform = require "encore-platform"
local open_url = platform.open_url

-- ---------------------------------------------------------------------------
-- UTF-8 helpers (labels and search text can be non-ASCII)
-- ---------------------------------------------------------------------------

local function ulen(s)
    local _, n = tostring(s):gsub("[^\128-\191]", "")
    return n
end

-- the first n characters of s
local function usub(s, n)
    if n <= 0 then return "" end
    local count = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 128 or b >= 192 then
            count = count + 1
            if count > n then return s:sub(1, i - 1) end
        end
    end
    return s
end

-- s without its last character
local function uchop(s)
    local i = #s
    while i > 1 and s:byte(i) >= 128 and s:byte(i) < 192 do i = i - 1 end
    return s:sub(1, i - 1)
end

-- ---------------------------------------------------------------------------
-- Model defaults
-- ---------------------------------------------------------------------------

-- Words that should render as acronyms / special cases rather than Title-Case.
local ACRONYM = {
    gpu = "GPU", hdr = "HDR", sdr = "SDR", vo = "VO", ao = "AO", api = "API",
    osd = "OSD", osc = "OSC", fps = "FPS", rgb = "RGB", yuv = "YUV", icc = "ICC",
    lut = "LUT", lut3d = "LUT3D", csp = "CSP", ar = "AR", uhd = "UHD", id = "ID",
    url = "URL", png = "PNG", jpeg = "JPEG", jpg = "JPG", hwdec = "HWDEC",
    dxva2 = "DXVA2", d3d11va = "D3D11VA", vaapi = "VAAPI", vdpau = "VDPAU",
    cuda = "CUDA", nvdec = "NVDEC", pq = "PQ", hlg = "HLG", av1 = "AV1",
    hevc = "HEVC", ["3d"] = "3D", ["2d"] = "2D", ictcp = "ICtCp", ipt = "IPT",
    ytdl = "YTDL", ass = "ASS", srt = "SRT", vsync = "VSync", dr = "DR",
    cscale = "CScale", dscale = "DScale", tscale = "TScale", jxl = "JXL",
    webp = "WebP", avif = "AVIF", spdif = "S/PDIF",
    -- a couple of friendlier expansions
    exts = "Extensions",
}

-- Turn a raw option name into a friendly display label: split on dashes /
-- underscores, map known acronyms, Title-Case the rest ("hdr-compute-peak" ->
-- "HDR Compute Peak", "video-sync" -> "Video Sync"). Display only.
local function prettify(name)
    local out = {}
    for word in tostring(name):gmatch("[^%-_]+") do
        local lw = word:lower()
        if ACRONYM[lw] then
            out[#out + 1] = ACRONYM[lw]
        else
            out[#out + 1] = word:sub(1, 1):upper() .. word:sub(2)
        end
    end
    return table.concat(out, " ")
end

-- expose prettify to hosts (e.g. for chooser titles) without re-implementing it
M.prettify = prettify

-- The model defaults. M.open merges the host's model over these so every hook
-- always resolves. Each takes (menu, item) so hosts can reach menu state.
local DEFAULTS = {
    title = "",
    version = ENCORE_VERSION,
    activate_label = "select",
    on_change = function() end,
    empty_detail = "Select an item to see its description.",

    category_of = function(_, item) return item.directory or item.cat or "" end,
    label_of    = function(_, item) return prettify(item.name) end,
    value_of    = function(_, item) return item.value end,
    marker_of   = function() return "" end,
    hint_of     = function(menu, item) return menu.model.category_of(menu, item) end,
    search_text = function(menu, item)
        return (tostring(item.name) .. " " .. menu.model.category_of(menu, item)):lower()
    end,
    visible     = function() return true end,
    detail      = function(menu, item)
        return { { t = "title", text = menu:label(item) } }
    end,
    on_activate = function() end,
}

-- ---------------------------------------------------------------------------
-- Category tree
-- ---------------------------------------------------------------------------

local function build_tree(menu)
    local root = { name = "", path = "", children = {}, order = {}, settings = {},
                   depth = -1, expanded = true }

    -- virtual categories first: their items are computed by a filter
    for _, sc in ipairs(menu.model.smart_categories or {}) do
        root.children[sc.name] = { name = sc.name, path = sc.name, children = {},
            order = {}, settings = {}, depth = 0, expanded = false, parent = root,
            filter = sc.filter, smart = true }
        root.order[#root.order + 1] = sc.name
    end

    local function node_for(cat)
        local node, path, depth = root, "", 0
        for part in (cat or ""):gmatch("[^/]+") do
            path = path == "" and part or (path .. "/" .. part)
            if not node.children[part] then
                local child = { name = part, path = path, children = {}, order = {},
                                settings = {}, depth = depth, expanded = false,
                                parent = node }
                node.children[part] = child
                node.order[#node.order + 1] = part
            end
            node = node.children[part]
            depth = depth + 1
        end
        return node
    end

    -- a fixed category order, when the host gives one
    for _, cat in ipairs(menu.model.category_order or {}) do node_for(cat) end
    for _, s in ipairs(menu.settings) do
        local node = node_for(menu.model.category_of(menu, s))
        node.settings[#node.settings + 1] = s
    end

    -- drop pre-created categories that ended up with nothing in them
    local function prune(node)
        local keep = {}
        for _, name in ipairs(node.order) do
            local c = node.children[name]
            prune(c)
            if c.smart or #c.settings > 0 or #c.order > 0 then
                keep[#keep + 1] = name
            else
                node.children[name] = nil
            end
        end
        node.order = keep
    end
    prune(root)
    return root
end

-- ---------------------------------------------------------------------------
-- Menu state
-- ---------------------------------------------------------------------------

local Menu = {}
Menu.__index = Menu

local VISIBLE_ROWS = 16

-- The menu this script currently has open (one per script; and via the
-- broadcast below, one across all Encore scripts).
local current

local function index_items(self)
    -- name -> item, for resolving `depends` (conditional visibility)
    self.by_name = {}
    for _, s in ipairs(self.settings) do
        if s.name and self.by_name[s.name] == nil then self.by_name[s.name] = s end
    end
end

local function expand_top(tree)
    for _, name in ipairs(tree.order) do
        local c = tree.children[name]
        if not c.smart then c.expanded = true end
    end
end

-- Another Encore script opened its panel: close ours.
mp.register_script_message("encore-panel-opened", function(sender)
    if sender ~= mp.get_script_name() and current and not current.closed then
        current:close()
    end
end)

function M.open(model)
    local self = setmetatable({}, Menu)
    self.model = setmetatable(model or {}, { __index = DEFAULTS })
    self.settings = self.model.items or {}
    self.on_change = self.model.on_change
    index_items(self)
    self.tree = build_tree(self)
    -- Friendlier default: expand the top level of categories so the user sees
    -- the major sections at a glance (their sub-categories stay collapsed).
    expand_top(self.tree)
    current = self
    -- every other Encore script closes its panel when it sees this
    mp.commandv("script-message", "encore-panel-opened", mp.get_script_name())
    self.query = ""
    self.focus = "tree"              -- "tree" | "list"
    self.mode = "browse"             -- "browse" | "options" | "search"
    self.choose_state = nil

    -- two independent scroll/selection cursors
    self.tree_sel = 1
    self.tree_scroll = 0
    self.list_sel = 1
    self.list_scroll = 0
    self.help_scroll = 0             -- scroll offset for the detail/help pane
    self._help_for = nil             -- item the help_scroll currently applies to

    self.overlay = mp.create_osd_overlay("ass-events")
    self.closed = false
    self:bind_keys()
    self:rebuild_tree()
    self:rebuild_list()
    -- Some menus (a single category, e.g. bookmarks) read better opening straight
    -- in the item list rather than on the one-entry tree.
    if self.model.start_in_list and #self.list_rows > 0 then self.focus = "list" end
    if self.model.start_category then self:select_category(self.model.start_category) end
    self:render()
    return self
end

-- Expand to a category path ("Audio/Loudness") and focus its items.
function Menu:select_category(path)
    local node = self.tree
    for part in path:gmatch("[^/]+") do
        node = node.children[part]
        if not node then return false end
        if node.parent then node.parent.expanded = true end
    end
    self:rebuild_tree()
    if not self:select_node(node) then return false end
    self:rebuild_list()
    if #self.list_rows > 0 then self.focus = "list" end
    return true
end

-- Convenience wrappers so render/list code reads cleanly.
function Menu:label(s)  return self.model.label_of(self, s) end
function Menu:val(s)    return self.model.value_of(self, s) end
function Menu:mark(s)   return self.model.marker_of(self, s) end
function Menu:visible(s) return self.model.visible(self, s) end

-- ---------------------------------------------------------------------------
-- Row list construction
-- ---------------------------------------------------------------------------

-- Walk the tree depth-first, emitting one row per category node (items are NOT
-- shown here — they live in the right pane).
function Menu:flatten_tree(node, rows)
    for _, name in ipairs(node.order) do
        local child = node.children[name]
        rows[#rows + 1] = {
            ref = child, depth = child.depth, label = name,
            expandable = #child.order > 0,
            has_settings = #child.settings > 0,
        }
        if child.expanded then
            self:flatten_tree(child, rows)
        end
    end
end

-- Build self.tree_rows from the current expand/collapse state.
function Menu:rebuild_tree()
    local rows = {}
    self:flatten_tree(self.tree, rows)
    self.tree_rows = rows
    if self.tree_sel > #rows then self.tree_sel = #rows end
    if self.tree_sel < 1 then self.tree_sel = 1 end
end

-- The node currently highlighted in the tree.
function Menu:current_node()
    local row = self.tree_rows[self.tree_sel]
    return row and row.ref or nil
end

-- Build self.list_rows: depends on mode.
--   options : the choices for the chooser currently open
--   search  : flat matches across ALL items (each tagged with its category)
--   browse  : the direct items of the currently-selected tree node
-- `keep_sel` preserves list_sel where sensible; otherwise it resets to 1.
function Menu:rebuild_list(keep_sel)
    local rows = {}

    if self.mode == "options" then
        local cs = self.choose_state
        for _, opt in ipairs(cs.options) do
            rows[#rows + 1] = { kind = "option", label = opt.label or opt.value,
                                ref = opt, hint = opt.help, dot = (opt.value == cs.current) }
        end
    elseif self.query ~= "" then
        local q = self.query:lower():gsub("^%s+", ""):gsub("%s+$", "")
        -- every word has to match somewhere, in any order; the displayed label
        -- counts too, so both "video-sync" and "video sync" find Video Sync
        local words = {}
        for w in q:gmatch("%S+") do words[#words + 1] = w end
        local function matches(s)
            local hay = self.model.search_text(self, s) .. " " .. tostring(self:label(s)):lower()
            for _, w in ipairs(words) do
                if not hay:find(w, 1, true) then return false end
            end
            return true
        end
        -- rank: exact name, name prefix, name/label contains, then any match
        -- (help text, choices); file order within each rank
        local function rank(s)
            local n = tostring(s.name or ""):lower()
            local l = tostring(self:label(s)):lower()
            if n == q or l == q then return 0 end
            if n:sub(1, #q) == q or l:sub(1, #q) == q then return 1 end
            if n:find(q, 1, true) or l:find(q, 1, true) then return 2 end
            return 3
        end
        local hits = {}
        for i, s in ipairs(self.settings) do
            if self:visible(s) and matches(s) then
                hits[#hits + 1] = { s = s, r = rank(s), i = i }
            end
        end
        table.sort(hits, function(a, b)
            if a.r ~= b.r then return a.r < b.r end
            return a.i < b.i
        end)
        for _, h in ipairs(hits) do
            rows[#rows + 1] = { kind = "setting", ref = h.s,
                marker = self:mark(h.s), hint = self.model.hint_of(self, h.s) }
        end
    else
        local node = self:current_node()
        if node and node.filter then
            for _, s in ipairs(self.settings) do
                if self:visible(s) and node.filter(self, s) then
                    rows[#rows + 1] = { kind = "setting", ref = s, marker = self:mark(s),
                                        hint = self.model.hint_of(self, s) }
                end
            end
        elseif node then
            for _, s in ipairs(node.settings) do
                if self:visible(s) then
                    rows[#rows + 1] = { kind = "setting", ref = s, marker = self:mark(s) }
                end
            end
        end
    end

    self.list_rows = rows
    if not keep_sel then self.list_sel = 1 end
    if self.list_sel > #rows then self.list_sel = #rows end
    if self.list_sel < 1 then self.list_sel = 1 end
end

-- Generic scroll clamp for a list of length `total` given a cursor `sel`,
-- current `scroll`, and visible window `vis`. Returns the new scroll offset.
local function clamp_scroll(sel, scroll, vis, total)
    if sel > scroll + vis then scroll = sel - vis end
    if sel <= scroll then scroll = sel - 1 end
    if scroll < 0 then scroll = 0 end
    if total <= vis then scroll = 0 end
    return scroll
end

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

local function ass_escape(s)
    -- neutralise ASS control characters and collapse newlines to spaces
    return (tostring(s):gsub("\\", "/"):gsub("[{}]", ""):gsub("[\r\n]+", " "))
end

-- word-wrap plain text to a column width, returning ASS with \N breaks
local function wrap(text, width)
    text = tostring(text):gsub("\r", "")
    local out = {}
    for paragraph in (text .. "\n"):gmatch("(.-)\n") do
        local line = ""
        for w in paragraph:gmatch("%S+") do
            local word = w
            -- hard-break words too long for a line (paths, URLs)
            while ulen(word) > width do
                if line ~= "" then out[#out + 1] = line; line = "" end
                out[#out + 1] = usub(word, width)
                word = word:sub(#usub(word, width) + 1)
            end
            if line ~= "" and ulen(line) + ulen(word) + 1 > width then
                out[#out + 1] = line
                line = word
            elseif word ~= "" then
                line = line == "" and word or (line .. " " .. word)
            end
        end
        out[#out + 1] = line
    end
    return table.concat(out, "\\N")
end

-- The item whose detail should be shown in the bottom-right pane.
function Menu:focused_setting()
    if self.mode == "options" then return self.choose_state and self.choose_state.detail_item end
    local row = self.list_rows[self.list_sel]
    if row and row.kind == "setting" then return row.ref end
    return nil
end

-- Colours are ASS BGR (&HBBGGRR&). Tuned to match mpv's native (Windows 11)
-- context menu: flat dark-grey panels, white text, a neutral grey hover/
-- selection bar, and a single restrained blue accent reserved for state.
local C_PANEL   = "&H2B2B2B&"   -- panel fill (#2B2B2B)
local C_RIGHT   = "&H2F2F2F&"   -- slightly lighter detail-pane fill (#2F2F2F)
local C_TEXT    = "&HF5F5F5&"   -- near-white body text
local C_DIM     = "&H9D9D9D&"   -- secondary text (shortcuts / values)
local C_FAINT   = "&H6E6E6E&"   -- tertiary / placeholder / disabled
local C_ACCENT  = "&HC8C8C8&"   -- neutral "accent": arrows, dots, titles (light grey)
local C_NODE    = "&HD0D0D0&"   -- category text
local C_SELTXT  = "&HFFFFFF&"   -- text on the selection bar (white on grey)
local C_SELBG   = "&H454545&"   -- selection / hover bar fill (neutral grey)
local C_DIVIDER = "&H3A3A3A&"   -- subtle divider line
local C_MODIFIED = "&HFFCD60&"  -- "*" modified marker (Windows accent blue #60CDFF)
local C_LINK    = "&HFFCD60&"   -- clickable URL (blue, underlined)
local C_FOOT    = "&HB0B0B0&"   -- footer status-bar text
-- tree hierarchy tiers
local C_TOPHEAD  = "&HFFFFFF&"  -- top-level category text (bright white, bold)
local C_SUBHEAD  = "&HD0D0D0&"  -- sub-category text (light grey, bold)
local C_SETNAME  = "&HE0E0E0&"  -- item name
local C_SETVAL   = "&H9D9D9D&"  -- item value (dimmer)

-- Truncate a plain string to at most `n` characters, appending an ellipsis.
local function truncate(s, n)
    s = tostring(s)
    if ulen(s) <= n then return s end
    if n <= 1 then return "…" end
    return usub(s, n - 1) .. "…"
end

-- Breadcrumb for the selected category, e.g. "Video › libplacebo › Debanding".
local function node_breadcrumb(node)
    local parts = {}
    local n = node
    while n and n.path ~= "" do
        table.insert(parts, 1, n.name)
        n = n.parent
    end
    return table.concat(parts, " › ")
end

function Menu:render()
    -- a file dialog or text prompt can finish after the panel was closed;
    -- drawing then would leave a panel on screen that nothing can dismiss
    if self.closed then return end
    local osd_w, osd_h = mp.get_osd_size()
    if not osd_h or osd_h == 0 then osd_h = 720; osd_w = 1280 end

    local function I(v) return math.floor(v + 0.5) end

    -- Text scales with the window, but never below a readable size: in a small
    -- window the fonts stop shrinking and the panel uses more of the window.
    local hidpi = mp.get_property_number("display-hidpi-scale", 1) or 1
    local S = math.max(osd_h, 600 * hidpi)
    local small = S > osd_h
    local mx, my = small and 0.015 or 0.05, small and 0.015 or 0.06

    -- overall panel box
    local boxL = I(osd_w * mx)
    local boxR = I(osd_w * (1 - mx))
    local boxT = I(osd_h * my)
    local boxB = I(osd_h * (1 - my))
    local pad  = I(S * (small and 0.02 or 0.03))

    local fs       = I(S / 32)        -- list rows
    local title_fs = I(S / 22)        -- header
    local help_fs  = I(S / 34)        -- description text
    local foot_fs  = I(S / 44)
    local rowH     = I(fs * 1.5)
    -- approximate average glyph width for truncation maths
    local glyphW   = fs * 0.52

    -- columns: left = tree, right = list (top) + help (bottom)
    local divX   = I(boxL + (boxR - boxL) * 0.40)
    local treeX  = boxL + pad
    local treeW  = divX - treeX - I(pad * 0.5)
    local rightX = divX + pad
    local rightW = boxR - pad - rightX

    -- vertical layout (shared header rows)
    local titleY  = boxT + pad
    local searchY = titleY + I(title_fs * 1.55)
    local bodyTop = searchY + I(fs * 2.1)
    local footY   = boxB - pad - foot_fs
    local bodyBot = footY - I(foot_fs * 0.8)

    -- the tree spans the whole body height on the left
    local treeTop = bodyTop
    local treeBot = bodyBot

    -- the right pane is split: item list on top, help on the bottom. Give the
    -- list only as much height as it needs, so short categories leave plenty of
    -- room for the description; cap it so long lists still scroll.
    local bodyH = bodyBot - bodyTop
    local nList = #self.list_rows
    local listCap  = I(bodyH * 0.52)
    local listMin  = I(bodyH * 0.26)
    local listWant = nList * rowH + I(rowH * 0.3)
    local listH    = math.max(listMin, math.min(listWant, listCap))
    local listTop = bodyTop
    local listBot = bodyTop + listH
    local helpTop = listBot + I(pad * 0.7)
    local helpBot = bodyBot

    -- visible-row windows for each pane (independent)
    self.tree_visible = math.max(1, math.floor((treeBot - treeTop) / rowH))
    self.list_visible = math.max(1, math.floor((listBot - listTop) / rowH))

    -- clamp both scrolls now that we know the visible window sizes
    self.tree_scroll = clamp_scroll(self.tree_sel, self.tree_scroll,
        self.tree_visible, #self.tree_rows)
    self.list_scroll = clamp_scroll(self.list_sel, self.list_scroll,
        self.list_visible, #self.list_rows)

    local a = assdraw.ass_new()

    local function box(x0, y0, x1, y1, colour, alpha)
        a:new_event()
        a:pos(0, 0)
        a:append(string.format("{\\bord0\\shad0\\1c%s\\1a%s}", colour, alpha or "&H00&"))
        a:draw_start()
        a:rect_cw(I(x0), I(y0), I(x1), I(y1))
        a:draw_stop()
    end

    -- an outlined (hollow) rectangle, used for the inactive-pane cursor
    local function outline(x0, y0, x1, y1, colour, alpha, th)
        th = th or I(osd_h * 0.003)
        box(x0, y0, x1, y0 + th, colour, alpha)
        box(x0, y1 - th, x1, y1, colour, alpha)
        box(x0, y0, x0 + th, y1, colour, alpha)
        box(x1 - th, y0, x1, y1, colour, alpha)
    end

    -- the footer status bar occupies the band below bodyBot; the panes and the
    -- vertical divider stop above it so the footer reads as one clean strip.
    local footSepY = bodyBot + I(foot_fs * 0.5)

    -- 1) background panel (left + right tinted differently) with subtle shadow.
    box(boxL + 3, boxT + 3, boxR + 3, boxB + 3, "&H000000&", "&H50&")  -- drop shadow
    box(boxL, boxT, boxR, boxB, C_PANEL, "&H0A&")
    box(divX, boxT, boxR, footSepY, C_RIGHT, "&H0A&")
    -- thin native-style hairline border around the whole panel
    outline(boxL, boxT, boxR, boxB, C_DIVIDER, "&H10&")

    -- 2) header underline + vertical divider + right horizontal split + footer rule
    box(treeX, searchY - I(fs * 0.7), boxR - pad, searchY - I(fs * 0.7) + I(osd_h * 0.0025),
        C_DIVIDER, "&H30&")
    box(divX, boxT, divX + I(osd_h * 0.002), footSepY, C_DIVIDER, "&H30&")
    local splitY = I((listBot + helpTop) / 2)
    box(rightX, splitY, boxR - pad, splitY + I(osd_h * 0.002), C_DIVIDER, "&H30&")
    box(boxL + pad, footSepY, boxR - pad, footSepY + I(osd_h * 0.0025), C_DIVIDER, "&H30&")

    local tree_active = (self.focus == "tree")
    local list_active = (self.focus == "list") or (self.mode == "options")

    -- =====================================================================
    -- LEFT PANE — category tree
    -- =====================================================================
    local tTotal = #self.tree_rows
    local tFrom = self.tree_scroll + 1
    local tTo = math.min(self.tree_scroll + self.tree_visible, tTotal)

    -- selection / cursor bar for the tree
    if tTotal > 0 and self.tree_sel >= tFrom and self.tree_sel <= tTo then
        local j = self.tree_sel - tFrom
        local y = treeTop + j * rowH
        local x0 = boxL + I(pad * 0.4)
        local x1 = divX - I(pad * 0.4)
        local y1 = y + rowH - I(fs * 0.18)
        if tree_active then
            box(x0, y, x1, y1, C_SELBG, "&H0A&")
        else
            outline(x0, y, x1, y1, C_ACCENT, "&H66&")
        end
    end

    for i = tFrom, tTo do
        local row = self.tree_rows[i]
        local y = treeTop + (i - tFrom) * rowH + I(rowH / 2)
        local sel = (i == self.tree_sel)
        local top = (row.depth or 0) == 0
        local indent = I((row.depth or 0) * fs * 0.95)
        local x = treeX + I(pad * 0.4) + I(fs * 0.4) + indent
        local avail = math.max(6, math.floor((divX - I(pad * 0.6) - x) / glyphW))

        local on_bar = sel and tree_active
        local marker = row.expandable and (row.ref.expanded and "▾" or "▸") or "·"
        local mcol = on_bar and C_SELTXT or C_ACCENT
        local ncol = on_bar and C_SELTXT or (top and C_TOPHEAD or C_SUBHEAD)
        local label = truncate(row.label, avail - 2)
        local sztag = top and ("\\fs" .. I(fs * 1.06)) or ""

        a:new_event()
        a:append(string.format("{\\an4\\pos(%d,%d)\\fs%d\\bord0\\shad0\\q2}", x, y, fs))
        a:append(string.format("{\\1c%s}%s {\\1c%s\\b1%s}%s{\\b0}",
            mcol, marker, ncol, sztag, ass_escape(label)))
    end

    -- tree scroll indicators
    if tFrom > 1 then
        a:new_event()
        a:append(string.format("{\\an6\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}▲ %d",
            divX - I(pad * 0.5), treeTop - I(fs * 0.2), foot_fs, C_FAINT, tFrom - 1))
    end
    if tTotal > tTo then
        a:new_event()
        a:append(string.format("{\\an9\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}▼ %d more",
            divX - I(pad * 0.5), treeBot - I(foot_fs * 1.1), foot_fs, C_DIM, tTotal - tTo))
    end

    -- =====================================================================
    -- RIGHT-TOP PANE — item list (or search results / chooser options)
    -- =====================================================================
    local lTotal = #self.list_rows
    local lFrom = self.list_scroll + 1
    local lTo = math.min(self.list_scroll + self.list_visible, lTotal)

    -- right list label / breadcrumb
    local listTitle
    if self.mode == "options" then
        listTitle = self.choose_state.title or "Choose"
    elseif self.query ~= "" then
        listTitle = string.format("Search results (%d)", lTotal)
    else
        local node = self:current_node()
        listTitle = node and node_breadcrumb(node) or "Settings"
    end
    a:new_event()
    a:append(string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s\\b1}%s{\\b0}",
        rightX, listTop - I(fs * 1.35), help_fs, C_ACCENT,
        ass_escape(truncate(listTitle, math.floor(rightW / (help_fs * 0.52))))))

    -- selection / cursor bar for the list
    if lTotal > 0 and self.list_sel >= lFrom and self.list_sel <= lTo then
        local j = self.list_sel - lFrom
        local y = listTop + j * rowH
        local x0 = rightX - I(pad * 0.2)
        local x1 = boxR - pad + I(pad * 0.2)
        local y1 = y + rowH - I(fs * 0.18)
        if list_active then
            box(x0, y, x1, y1, C_SELBG, "&H0A&")
        else
            outline(x0, y, x1, y1, C_ACCENT, "&H66&")
        end
    end

    if lTotal == 0 then
        a:new_event()
        local msg = self.query ~= "" and ("No items match “" .. self.query .. "”.")
            or "This category has no direct items."
        a:append(string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}%s",
            rightX, listTop + I(rowH * 0.4), fs, C_DIM, ass_escape(msg)))
    end

    for i = lFrom, lTo do
        local row = self.list_rows[i]
        local y = listTop + (i - lFrom) * rowH + I(rowH / 2)
        local sel = (i == self.list_sel)
        local on_bar = sel and list_active
        local x = rightX + I(fs * 0.4)
        local maincol = on_bar and C_SELTXT or C_TEXT
        local avail = math.max(6, math.floor((boxR - pad - I(fs * 0.4) - x) / glyphW))

        a:new_event()
        a:append(string.format("{\\an4\\pos(%d,%d)\\fs%d\\bord0\\shad0\\q2}", x, y, fs))

        if row.kind == "option" then
            local dot = row.dot and "● " or "   "
            local dcol = on_bar and C_SELTXT or C_ACCENT
            a:append(string.format("{\\1c%s}%s{\\1c%s}%s",
                dcol, dot, maincol, ass_escape(truncate(row.label, avail - 3))))
        else -- item: marker + "name = value"
            local mk = row.marker or ""
            local mcol = on_bar and C_SELTXT
                or (mk == "*" and C_MODIFIED or (mk == "●" and C_ACCENT or C_DIM))
            local s = row.ref
            local nm = self:label(s)
            local val = self:val(s) or ""
            -- reserve room for the search category hint if present
            local hintLen = (row.hint and row.hint ~= "") and (math.min(ulen(row.hint), 22) + 3) or 0
            local budget = avail - 2 - hintLen
            local nmShown = nm
            if ulen(nm) + 3 + ulen(val) > budget then
                local valBudget = math.max(6, math.floor((budget - ulen(nm) - 3)))
                if valBudget < 8 then
                    nmShown = truncate(nm, budget - 6)
                    valBudget = math.max(4, budget - ulen(nmShown) - 3)
                end
                val = truncate(val, valBudget)
            end
            local mkText = (mk ~= "") and (mk .. " ") or "  "
            local nmcol = on_bar and C_SELTXT or C_SETNAME
            local valcol = on_bar and C_SELTXT or C_SETVAL
            -- when an item has no value, render just the name (no "= ")
            if val == "" then
                a:append(string.format("{\\1c%s}%s{\\1c%s}%s",
                    mcol, mkText, nmcol, ass_escape(nmShown)))
            else
                a:append(string.format("{\\1c%s}%s{\\1c%s}%s {\\1c%s}= {\\1c%s}%s",
                    mcol, mkText, nmcol, ass_escape(nmShown),
                    on_bar and C_SELTXT or C_FAINT, valcol, ass_escape(val)))
            end

            if row.hint and row.hint ~= "" then
                a:append(string.format("   {\\fs%d\\1c%s}[%s]",
                    I(fs * 0.78), on_bar and C_SELTXT or C_FAINT,
                    ass_escape(truncate(row.hint, 22))))
            end
        end
    end

    -- list scroll indicators
    if lFrom > 1 then
        a:new_event()
        a:append(string.format("{\\an6\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}▲ %d",
            boxR - pad, listTop - I(fs * 0.2), foot_fs, C_FAINT, lFrom - 1))
    end
    if lTotal > lTo then
        a:new_event()
        a:append(string.format("{\\an9\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}▼ %d more",
            boxR - pad, listBot - I(foot_fs * 1.1), foot_fs, C_DIM, lTotal - lTo))
    end

    -- =====================================================================
    -- HEADER — title + search box
    -- =====================================================================
    a:new_event()
    a:append(string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s\\b1}Encore{\\b0}"
        .. "{\\fs%d\\1c%s}  %s", treeX, titleY, title_fs, C_TEXT,
        I(title_fs * 0.72), C_DIM, ass_escape(self.model.title)))

    -- version line, right-aligned in the header: Encore + mpv versions
    a:new_event()
    a:append(string.format("{\\an6\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}Encore v%s   ·   %s",
        boxR - pad, titleY + I(title_fs * 0.5), foot_fs, C_DIM,
        self.model.version, ass_escape(mpv_version())))

    a:new_event()
    if self.query ~= "" then
        a:append(string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}Search:  {\\1c%s}%s{\\1c%s}▌",
            treeX, searchY, fs, C_DIM, C_TEXT,
            ass_escape(truncate(self.query, math.floor(treeW / glyphW) - 9)), C_ACCENT))
    else
        a:append(string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}Search:  {\\1c%s}type to filter all items…",
            treeX, searchY, fs, C_DIM, C_FAINT))
    end

    -- =====================================================================
    -- RIGHT-BOTTOM PANE — detail / help for the focused item
    -- =====================================================================
    self:render_detail(a, rightX, helpTop, rightW, helpBot, title_fs, help_fs, fs)

    -- =====================================================================
    -- FOOTER — context-sensitive key hints
    -- =====================================================================
    local hint
    local act = self.model.activate_label
    local del = self.model.on_reset and ("    Del " .. (self.model.reset_label or "reset")) or ""
    if self.mode == "options" then
        hint = "↑↓ move    Enter choose    ←/Esc cancel"
    elseif self.query ~= "" then
        hint = "↑↓ move    Enter " .. act .. del .. "    type to refine    Esc clear search"
    elseif self.focus == "tree" then
        hint = "↑↓ category    →/Enter open    ← collapse · parent    type to search    Esc close"
    else
        hint = "↑↓ item    Enter " .. act .. del .. "    ←/Esc back    type to search"
    end
    -- mention help scrolling when the description overflows its pane
    if (self.help_max_scroll or 0) > 0 and self.mode ~= "options" then
        hint = hint .. "    ⇧↑↓/wheel scroll help"
    end
    -- mention the manual link when the focused item has one
    if self.link and self.mode ~= "options" then
        hint = hint .. (self.link.command and ("    Ctrl+O " .. self.link.text_short)
                                          or "    Ctrl+O open link")
    end
    local footTextY = I((footSepY + (boxB - pad)) / 2)
    a:new_event()
    a:append(string.format("{\\an4\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}%s",
        treeX + I(pad * 0.2), footTextY, foot_fs, C_FOOT, hint))

    -- Hit-test geometry for mouse support, recomputed each render.
    self.tree_hit  = { x0 = boxL + I(pad * 0.4), x1 = divX - I(pad * 0.4),
                       top = treeTop, rowH = rowH, from = tFrom, to = tTo }
    self.list_hit  = { x0 = rightX - I(pad * 0.2), x1 = boxR - pad + I(pad * 0.2),
                       top = listTop, rowH = rowH, from = lFrom, to = lTo }
    self.panel_rect = { x0 = boxL, y0 = boxT, x1 = boxR, y1 = boxB }

    -- Pin the ASS coordinate space to the OSD size we measured.
    self.overlay.res_x = osd_w
    self.overlay.res_y = osd_h
    self.overlay.data = a.text
    self.overlay:update()
end

-- Bottom-right pane: detail/help for the focused item, built from model blocks.
function Menu:render_detail(a, x, top, w, bot, title_fs, help_fs, fs)
    local function I(v) return math.floor(v + 0.5) end
    local cols = math.max(16, math.floor(w / (help_fs * 0.47)))
    local paneH = bot - top

    -- clickable-link state, recomputed each render
    self.link = nil
    self.url_rect = nil

    local s = self:focused_setting()
    if not s then
        a:new_event()
        a:append(string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}%s",
            x, top, help_fs, C_FAINT, ass_escape(self.model.empty_detail)))
        return
    end

    -- turn the model's detail blocks into wrapped, coloured lines
    local lines = {}
    local function add(text, colour, fontsz, bold, link)
        for piece in (wrap(text, cols) .. "\\N"):gmatch("(.-)\\N") do
            lines[#lines + 1] = { text = piece, colour = colour, fs = fontsz, bold = bold, link = link }
        end
    end
    local url_first, url_last
    local function colour_of(c)
        if c == "dim" then return C_DIM elseif c == "faint" then return C_FAINT end
        return C_TEXT
    end

    for _, blk in ipairs(self.model.detail(self, s)) do
        if blk.t == "gap" then
            lines[#lines + 1] = { text = "", colour = C_DIM, fs = I(help_fs * 0.45) }
        elseif blk.t == "title" then
            lines[#lines + 1] = { text = wrap(ass_escape(blk.text), cols),
                                  colour = C_ACCENT, fs = title_fs, bold = true }
        elseif blk.t == "sub" then
            lines[#lines + 1] = { text = ass_escape(blk.text), colour = C_FAINT, fs = help_fs }
        elseif blk.t == "link" or blk.t == "action" then
            -- one clickable link per pane; the first one wins
            if not self.link then
                self.link = { url = blk.url, command = blk.command,
                              text_short = ((blk.text or ""):gsub("…$", ""):lower()) }
                url_first = #lines + 1
                add(ass_escape(blk.text), C_LINK, help_fs, false, true)
                url_last = #lines
            else
                add(ass_escape(blk.text), C_DIM, help_fs)
            end
        else -- "text"
            add(ass_escape(blk.text), colour_of(blk.c), help_fs)
        end
    end

    -- Show the FULL detail. If it overflows, scroll it (wheel / Shift+Up/Down)
    -- rather than truncating. Reset scroll when the focused item changes.
    if self._help_for ~= s then
        self._help_for = s
        self.help_scroll = 0
    end
    self.help_rect = { x0 = x, y0 = top, x1 = x + w, y1 = bot }

    local function line_h(fsz) return fsz * 1.28 end

    local function fits_from(startIdx)
        local used = 0
        for i = startIdx, #lines do
            used = used + line_h(lines[i].fs)
            if used > paneH then return false end
        end
        return true
    end
    local max_scroll = (#lines > 0) and (#lines - 1) or 0
    for off = 0, #lines - 1 do
        if fits_from(off + 1) then max_scroll = off; break end
    end
    self.help_max_scroll = max_scroll
    if self.help_scroll > max_scroll then self.help_scroll = max_scroll end
    if self.help_scroll < 0 then self.help_scroll = 0 end

    local startIdx = self.help_scroll + 1
    a:new_event()
    a:append(string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0}", x, top))
    local used, lastIdx = 0, self.help_scroll
    for i = startIdx, #lines do
        local h = line_h(lines[i].fs)
        if used + h > paneH then break end
        local line_top = top + used
        used = used + h
        if i > startIdx then a:append("\\N") end
        a:append(string.format("{\\fs%d\\1c%s%s%s}%s",
            lines[i].fs, lines[i].colour,
            lines[i].bold and "\\b1" or "\\b0",
            lines[i].link and "\\u1" or "\\u0", lines[i].text))
        if url_first and i >= url_first and i <= url_last then
            if not self.url_rect then
                self.url_rect = { x0 = x, y0 = line_top, x1 = x + w, y1 = line_top + h }
            else
                self.url_rect.y1 = line_top + h
            end
        end
        lastIdx = i
    end

    if self.help_scroll > 0 then
        a:new_event()
        a:append(string.format("{\\an9\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}▲",
            x + w, top - I(help_fs * 0.1), I(help_fs * 0.85), C_ACCENT))
    end
    if lastIdx < #lines then
        a:new_event()
        a:append(string.format("{\\an3\\pos(%d,%d)\\fs%d\\bord0\\shad0\\1c%s}▼ scroll",
            x + w, bot, I(help_fs * 0.8), C_ACCENT))
    end
end

-- ---------------------------------------------------------------------------
-- Navigation — tree pane
-- ---------------------------------------------------------------------------

function Menu:tree_move(delta)
    if #self.tree_rows == 0 then return end
    self.tree_sel = self.tree_sel + delta
    if self.tree_sel < 1 then self.tree_sel = #self.tree_rows end
    if self.tree_sel > #self.tree_rows then self.tree_sel = 1 end
    self:rebuild_list()
    self:render()
end

function Menu:select_node(node)
    for i, r in ipairs(self.tree_rows) do
        if r.ref == node then self.tree_sel = i; return true end
    end
    return false
end

function Menu:toggle_node(expand)
    local row = self.tree_rows[self.tree_sel]
    if not row or not row.expandable then return false end
    local node = row.ref
    if expand == nil then
        node.expanded = not node.expanded
    else
        node.expanded = expand
    end
    self:rebuild_tree()
    self:select_node(node)
    self:rebuild_list()
    self:render()
    return true
end

function Menu:tree_forward()
    local row = self.tree_rows[self.tree_sel]
    if not row then return end
    if row.expandable and not row.ref.expanded then
        self:toggle_node(true)
    else
        if #self.list_rows > 0 then
            self.focus = "list"
            self.list_sel = math.max(1, math.min(self.list_sel, #self.list_rows))
            self:render()
        elseif row.expandable then
            self:render()
        end
    end
end

function Menu:tree_back()
    local row = self.tree_rows[self.tree_sel]
    if not row then return end
    if row.expandable and row.ref.expanded then
        self:toggle_node(false)
    else
        local parent = row.ref.parent
        if parent and parent.path ~= "" then
            self:select_node(parent)
            self:rebuild_list()
            self:render()
        end
    end
end

-- ---------------------------------------------------------------------------
-- Navigation — list pane
-- ---------------------------------------------------------------------------

function Menu:list_move(delta)
    if #self.list_rows == 0 then return end
    self.list_sel = self.list_sel + delta
    if self.list_sel < 1 then self.list_sel = #self.list_rows end
    if self.list_sel > #self.list_rows then self.list_sel = 1 end
    self:render()
end

function Menu:list_back()
    self.focus = "tree"
    self:render()
end

-- ENTER in the list: pick a chooser option, or activate an item.
function Menu:list_activate()
    local row = self.list_rows[self.list_sel]
    if not row then return end
    if row.kind == "option" then
        local opt = row.ref
        local cs = self.choose_state
        self.mode = "browse"
        self.choose_state = nil
        self.focus = "list"
        self.list_sel = self.saved_list_sel or 1
        self.list_scroll = 0
        if cs and cs.on_pick then cs.on_pick(opt.value) end
        self:rebuild_list(true)
        if cs and cs.return_item then self:select_list_setting(cs.return_item) end
        self:render()
    elseif row.kind == "setting" then
        self.model.on_activate(self, row.ref)
    end
end

-- ---------------------------------------------------------------------------
-- Public helpers for host on_activate flows
-- ---------------------------------------------------------------------------

-- Open an inline chooser (the combobox sub-mode). o = {
--   title, options = {{label, value, help}, ...}, current,
--   on_pick(value), detail_item (shown in the help pane), return_item }
function Menu:choose(o)
    self.mode = "options"
    self.choose_state = o
    self.focus = "list"
    self.saved_list_sel = self.list_sel
    self.list_sel = 1
    self.list_scroll = 0
    for i, opt in ipairs(o.options) do
        if opt.value == o.current then self.list_sel = i; break end
    end
    self:rebuild_list(true)
    self:render()
end

-- Ask for free text via mp.input. o = { prompt, default, on_submit(text), return_item }
--
-- Crucially, o.on_submit runs from the `closed` handler — AFTER the menu's overlay
-- and key bindings have been restored — not from `submit`. A host on_submit may
-- mutate items and call menu:reload()/refresh() (which render); doing that while
-- the input is still tearing down would draw onto the just-removed overlay and
-- leave an orphaned, undismissable overlay behind (a frozen menu).
function Menu:ask_text(o)
    self.overlay:remove()
    self:unbind_keys()
    local submitted, value = false, nil
    input.get({
        id = "encore/" .. (o.id or o.prompt or ""),
        prompt = (o.prompt or "") .. ":",
        default_text = o.default or "",
        submit = function(text)
            submitted, value = true, text
            input.terminate()
        end,
        closed = function()
            if not self.closed then
                self.overlay = mp.create_osd_overlay("ass-events")
                self:bind_keys()
            end
            if submitted and o.on_submit then o.on_submit(value) end
            self:rebuild_list(true)
            if o.return_item then self:select_list_setting(o.return_item) end
            self:render()
        end,
    })
end

-- Rebuild the list from current items (after a host mutates them) and redraw.
function Menu:refresh(keep_sel)
    self:rebuild_list(keep_sel ~= false)
    self:render()
end

-- Rebuild EVERYTHING (tree + lists) from a new/changed items array. Use this when
-- items are added or removed (which changes the category tree); refresh() alone
-- only re-reads the current node's items. Expansion state and the selected
-- category are preserved by path where possible.
function Menu:reload(items)
    if items then self.model.items = items; self.settings = items end
    index_items(self)

    -- remember expanded category paths and the selected category path
    local exp = {}
    local function walk(node)
        for _, name in ipairs(node.order) do
            local c = node.children[name]
            if c.expanded then exp[c.path] = true end
            walk(c)
        end
    end
    if self.tree then walk(self.tree) end
    local sel_node = self:current_node()
    local sel_path = sel_node and sel_node.path

    self.tree = build_tree(self)
    expand_top(self.tree)
    local function restore(node)
        for _, name in ipairs(node.order) do
            local c = node.children[name]
            if exp[c.path] then c.expanded = true end
            restore(c)
        end
    end
    restore(self.tree)

    self:rebuild_tree()
    if sel_path then
        for i, r in ipairs(self.tree_rows) do
            if r.ref.path == sel_path then self.tree_sel = i; break end
        end
    end
    self:rebuild_list(true)
    self:render()
end

-- Leave the chooser without picking, restoring the browse list.
function Menu:exit_options(focus_item)
    self.mode = "browse"
    self.choose_state = nil
    self.list_sel = self.saved_list_sel or 1
    self.list_scroll = 0
    self.focus = "list"
    self:rebuild_list(true)
    if focus_item then self:select_list_setting(focus_item) end
    self:render()
end

-- Point list_sel at the row holding a given item (after a rebuild).
function Menu:select_list_setting(s)
    for i, r in ipairs(self.list_rows) do
        if r.kind == "setting" and r.ref == s then self.list_sel = i; return true end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Search
-- ---------------------------------------------------------------------------

function Menu:enter_search_if_needed()
    if self.query ~= "" then
        self.focus = "list"
        self.mode = "browse"
    end
end

function Menu:type_char(c)
    if self.mode == "options" then return end   -- typing doesn't filter choices
    self:set_query(self.query .. c)
end

function Menu:set_query(q)
    self.query = q
    self.list_sel = 1
    self.list_scroll = 0
    self:rebuild_list()
    if q == "" then self.focus = "tree" else self:enter_search_if_needed() end
    self:render()
end

function Menu:clear_search() self:set_query("") end

function Menu:backspace()
    if self.mode == "options" or self.query == "" then return end
    self:set_query(uchop(self.query))
end

-- ---------------------------------------------------------------------------
-- Key dispatch (focus-aware)
-- ---------------------------------------------------------------------------

function Menu:on_down()
    if self.focus == "list" or self.mode == "options" then self:list_move(1)
    else self:tree_move(1) end
end
function Menu:on_up()
    if self.focus == "list" or self.mode == "options" then self:list_move(-1)
    else self:tree_move(-1) end
end
function Menu:on_page(delta)
    if self.focus == "list" or self.mode == "options" then
        self:list_move(delta * (self.list_visible or VISIBLE_ROWS))
    else
        self:tree_move(delta * (self.tree_visible or VISIBLE_ROWS))
    end
end

function Menu:on_enter()
    if self.focus == "list" or self.mode == "options" then self:list_activate()
    else self:tree_forward() end
end

function Menu:help_scroll_by(delta)
    local maxs = self.help_max_scroll or 0
    local v = (self.help_scroll or 0) + delta
    if v < 0 then v = 0 end
    if v > maxs then v = maxs end
    if v ~= self.help_scroll then
        self.help_scroll = v
        self:render()
    end
end

function Menu:on_wheel(dir, e)
    if e then
        local ev = e.event
        if ev ~= "down" and ev ~= "press" and ev ~= "repeat" then return end
    end
    local scale = (e and tonumber(e.scale)) or 1
    local steps = math.max(1, math.floor(scale + 0.5))
    local pos = mp.get_property_native("mouse-pos")
    local r = self.help_rect
    if pos and r and pos.x and pos.x >= r.x0 and pos.x <= r.x1
        and pos.y >= r.y0 and pos.y <= r.y1 then
        self:help_scroll_by(dir * steps)
    elseif self.focus == "list" or self.mode == "options" then
        self:list_move(dir * steps)
    else
        self:tree_move(dir * steps)
    end
end

function Menu:on_right()
    if self.mode == "options" then return end
    if self.focus == "list" then self:list_activate()
    else self:tree_forward() end
end

function Menu:on_left()
    if self.mode == "options" then
        local ri = self.choose_state and self.choose_state.return_item
        self:exit_options(ri)
    elseif self.focus == "list" then
        if self.query ~= "" then self:clear_search() else self:list_back() end
    else
        self:tree_back()
    end
end

function Menu:on_esc()
    if self.mode == "options" then
        local ri = self.choose_state and self.choose_state.return_item
        self:exit_options(ri)
    elseif self.focus == "list" then
        if self.query ~= "" then self:clear_search() else self:list_back() end
    else
        self:close()
    end
end

function Menu:on_home_end(to_end)
    if self.focus == "list" or self.mode == "options" then
        if #self.list_rows == 0 then return end
        self.list_sel = to_end and #self.list_rows or 1
    else
        if #self.tree_rows == 0 then return end
        self.tree_sel = to_end and #self.tree_rows or 1
        self:rebuild_list()
    end
    self:render()
end

function Menu:on_delete()
    if self.mode == "options" or not self.model.on_reset then return end
    local row = self.list_rows[self.list_sel]
    if (self.focus == "list" or self.query ~= "") and row and row.kind == "setting" then
        self.model.on_reset(self, row.ref)
        self:refresh()
    end
end

-- ---------------------------------------------------------------------------
-- Mouse
-- ---------------------------------------------------------------------------

function Menu:hit_test(x, y)
    local th = self.tree_hit
    if th and x >= th.x0 and x <= th.x1 then
        for i = th.from, th.to do
            local ytop = th.top + (i - th.from) * th.rowH
            if y >= ytop and y < ytop + th.rowH then return "tree", i end
        end
    end
    local lh = self.list_hit
    if lh and x >= lh.x0 and x <= lh.x1 then
        for i = lh.from, lh.to do
            local ytop = lh.top + (i - lh.from) * lh.rowH
            if y >= ytop and y < ytop + lh.rowH then return "list", i end
        end
    end
    local r = self.help_rect
    if r and x >= r.x0 and x <= r.x1 and y >= r.y0 and y <= r.y1 then
        return "help", nil
    end
    return nil, nil
end

function Menu:on_mouse_move(x, y)
    if self.closed then return end
    self.mouse_x, self.mouse_y = x, y
    local pane, idx = self:hit_test(x, y)
    if pane == "tree" then
        if self.mode == "options" or self.query ~= "" then return end
        if self.focus ~= "tree" or self.tree_sel ~= idx then
            self.focus = "tree"
            self.tree_sel = idx
            self:rebuild_list()
            self:render()
        end
    elseif pane == "list" then
        if self.list_sel ~= idx or (self.mode ~= "options" and self.focus ~= "list") then
            if self.mode ~= "options" then self.focus = "list" end
            self.list_sel = idx
            self:render()
        end
    end
end

function Menu:on_mouse_click()
    if self.closed then return end
    local x, y = self.mouse_x, self.mouse_y
    if not x then
        local p = mp.get_property_native("mouse-pos")
        if p then x, y = p.x, p.y end
    end
    if not x then return end
    local ur = self.url_rect
    if self.link and ur and x >= ur.x0 and x <= ur.x1
        and y >= ur.y0 and y <= ur.y1 then
        self:activate_link()
        return
    end
    local pane, idx = self:hit_test(x, y)
    if pane == "tree" then
        if self.mode == "options" or self.query ~= "" then return end
        self.focus = "tree"
        self.tree_sel = idx
        local row = self.tree_rows[idx]
        if row and row.expandable then
            self:toggle_node()
        else
            self:rebuild_list()
            self:render()
        end
    elseif pane == "list" then
        if self.mode ~= "options" then self.focus = "list" end
        self.list_sel = idx
        self:list_activate()
    elseif pane == nil then
        local pr = self.panel_rect
        if pr and not (x >= pr.x0 and x <= pr.x1 and y >= pr.y0 and y <= pr.y1) then
            self:close()
        end
    end
end

-- Ctrl+O / click on the detail pane's link: open a URL, or close the panel and
-- run an mpv command (used to jump between panels).
function Menu:activate_link()
    local l = self.link
    if not l then return end
    if l.command then
        self:close()
        mp.command(l.command)
    elseif l.url and l.url ~= "" then
        open_url(l.url)
    end
end

-- ---------------------------------------------------------------------------
-- Key bindings
-- ---------------------------------------------------------------------------

-- Every forced binding the panel holds while open. One table drives both
-- bind_keys and unbind_keys, so they can't drift apart.
local function binding_table(self)
    return {
        { "DOWN", "down", function() self:on_down() end, true },
        { "UP", "up", function() self:on_up() end, true },
        { "PGDWN", "pgdn", function() self:on_page(1) end, true },
        { "PGUP", "pgup", function() self:on_page(-1) end, true },
        { "HOME", "home", function() self:on_home_end(false) end },
        { "END", "end", function() self:on_home_end(true) end },
        { "Shift+DOWN", "hdown", function() self:help_scroll_by(1) end, true },
        { "Shift+UP", "hup", function() self:help_scroll_by(-1) end, true },
        { "ENTER", "enter", function() self:on_enter() end },
        { "KP_ENTER", "kpenter", function() self:on_enter() end },
        { "RIGHT", "right", function() self:on_right() end },
        { "LEFT", "left", function() self:on_left() end },
        { "ESC", "esc", function() self:on_esc() end },
        { "BS", "bs", function() self:backspace() end, true },
        { "Ctrl+BS", "cbs", function() self:clear_search() end },
        { "DEL", "del", function() self:on_delete() end },
        { "Ctrl+o", "openurl", function() self:activate_link() end },
        { "MBTN_RIGHT", "rclick", function() self:on_esc() end },
        -- swallow keys that would otherwise reach mpv's own bindings
        { "TAB", "tab", function() end },
        { "MBTN_LEFT_DBL", "dblclick", function() end },
    }
end

function Menu:bind_keys()
    for _, b in ipairs(binding_table(self)) do
        mp.add_forced_key_binding(b[1], "uimenu_" .. b[2], b[3],
            b[4] and { repeatable = true } or nil)
    end
    -- all printable text (any case, punctuation, non-ASCII) feeds the search,
    -- the same mechanism console.lua uses
    mp.add_forced_key_binding("ANY_UNICODE", "uimenu_text", function(e)
        if (e.event == "down" or e.event == "repeat" or e.event == "press")
            and e.key_text and e.key_text ~= "" then
            self:type_char(e.key_text)
        end
    end, { complex = true, repeatable = true })

    mp.add_forced_key_binding("WHEEL_DOWN", "uimenu_wdown",
        function(e) self:on_wheel(1, e) end, { complex = true })
    mp.add_forced_key_binding("WHEEL_UP", "uimenu_wup",
        function(e) self:on_wheel(-1, e) end, { complex = true })
    mp.add_forced_key_binding("MBTN_LEFT", "uimenu_click",
        function(e) if e.event == "down" then self:on_mouse_click() end end,
        { complex = true })

    self._observers = {}
    local function observe(prop, kind, fn)
        mp.observe_property(prop, kind, fn)
        self._observers[#self._observers + 1] = fn
    end
    observe("mouse-pos", "native", function(_, pos)
        if pos and pos.x then self:on_mouse_move(pos.x, pos.y) end
    end)
    -- re-layout when the window is resized
    observe("osd-dimensions", "native", function()
        if not self.closed then self:render() end
    end)
    -- step aside when mpv's console or context menu opens (they'd fight over
    -- the same keys). Ignore the initial value: only a change to open counts.
    for _, prop in ipairs({ "user-data/mpv/console/open", "user-data/mpv/context-menu/open" }) do
        local seen = false
        observe(prop, "bool", function(_, v)
            if seen and v then self:close() end
            seen = true
        end)
    end
end

function Menu:unbind_keys()
    for _, b in ipairs(binding_table(self)) do
        mp.remove_key_binding("uimenu_" .. b[2])
    end
    for _, n in ipairs({ "text", "wdown", "wup", "click" }) do
        mp.remove_key_binding("uimenu_" .. n)
    end
    for _, fn in ipairs(self._observers or {}) do mp.unobserve_property(fn) end
    self._observers = nil
end

function Menu:close()
    if self.closed then return end
    self.closed = true
    self:unbind_keys()
    self.overlay:remove()
    if current == self then current = nil end
end

return M
