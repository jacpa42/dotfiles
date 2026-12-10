local mp = require "mp"
local utils = require "mp.utils"
local options = require "mp.options"

local o = {
    mode = "",
    browser = "firefox",
    cols = 4,
    extra = 20,
    font_size = 22,
    workers = 4,
    thumb_workers = 6,
    tmpdir = "/dev/shm",
}
options.read_options(o, "yt")

if mp.get_script_name():match("%d$") then return end


if o.mode == "player" then
    mp.add_forced_key_binding("ESC", "yt-back", function() mp.command("quit") end)
    return
end


if o.mode ~= "grid" then return end

local MAX_OVERLAYS = 64

local s = {
    all = {},                -- everything loaded from the current source
    items = {},              -- what's shown (s.all after the / filter)
    sel = 1, top = 0, status = "",
    src = { kind = "feed" }, -- { kind = "feed" } or { kind = "search", query = "..." }
    filter = "",
    input = nil,             -- { kind = "filter"|"search", text = "", prev = "" } while typing
    req = 0,
    hidden = {},
    thumbs = {},
    info = {},
    busy = 0,
    slots = {},
    shown = {},
    files = {},
    vis = {},
}

local ass = mp.create_osd_overlay("ass-events")
local prefix = o.tmpdir .. "/mpv-yt-" .. utils.getpid() .. "-"
local ram_cookies = prefix .. "cookies.txt"
local render

local dirty = false
local function request_render() dirty = true end
mp.register_idle(function()
    if dirty then
        dirty = false
        render()
    end
end)

local function track(f) s.files[#s.files + 1] = f; return f end
track(ram_cookies)

local function exists(f) return utils.file_info(f) ~= nil end

local function cookie_args(file)
    if exists(ram_cookies) then
        if file and file ~= ram_cookies then
            if not exists(file) then
                local i, out = io.open(ram_cookies, "rb"), io.open(track(file), "wb")
                if i and out then out:write(i:read("*a")) end
                if i then i:close() end
                if out then out:close() end
            end
            return { "--cookies", file }
        end
        return { "--cookies", ram_cookies }
    end
    return { "--cookies-from-browser", o.browser, "--cookies", ram_cookies }
end


local function esc(t)
    return ((t or ""):gsub("\\", "/"):gsub("{", "("):gsub("}", ")"):gsub("\n", " "))
end

local function clean(t)
    t = t:gsub("[\240-\244][\128-\191][\128-\191][\128-\191]", "")
         :gsub("\226[\152-\158][\128-\191]", "")
         :gsub("\239\184[\128-\143]", "")
         :gsub("\226\128\141", "")
         :gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    return t
end

local UTF8_CHAR = "[\1-\127\194-\244][\128-\191]*"

local function chars(t)
    local cs = {}
    for c in t:gmatch(UTF8_CHAR) do cs[#cs + 1] = c end
    return cs
end

local function clip(t, maxc)
    local cs = chars(t)
    if #cs <= maxc then return t end
    return table.concat(cs, "", 1, maxc - 1) .. "…"
end

-- keep the end visible (for the input line, so the cursor never scrolls away)
local function clip_left(t, maxc)
    local cs = chars(t)
    if #cs <= maxc then return t end
    return "…" .. table.concat(cs, "", #cs - maxc + 2)
end

local function rect(x, y, w, h, color)
    return string.format(
        "{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\p1}m %d %d l %d %d %d %d %d %d{\\p0}",
        color, x, y, x + w, y, x + w, y + h, x, y + h)
end

local function text(x, y, size, color, t, bold, an)
    return string.format("{\\an%d\\pos(%d,%d)\\fs%d\\bord0\\shad0\\q2\\1c&H%s&\\b%d}%s",
        an or 7, x, y, size, color, bold and 1 or 0, t)
end


local layout_cache

local function layout()
    local w, h = mp.get_osd_size()
    if not w or w <= 0 or h <= 0 then return nil end
    local lc = layout_cache
    if lc and lc.w == w and lc.h == h then return lc end
    local fs = math.max(12, math.floor(o.font_size * h / 1080))
    local m = math.max(8, math.floor(w * 0.015))
    local header = math.floor(fs * 1.6 + m * 1.5)
    local text_h = math.floor(fs * 1.4 + m)
    local avail = h - header

    local cw = math.floor((w - m * (o.cols + 1)) / o.cols)
    local th = math.floor(cw * 9 / 16)
    local rows = math.max(1, math.floor(avail / (th + text_h) + 0.5))
    local ch = math.floor(avail / rows)
    if th + text_h > ch then
        th = math.max(20, ch - text_h)
        cw = math.floor(th * 16 / 9)
    end
    ch = th + text_h
    local x0 = math.floor((w - (o.cols * cw + (o.cols - 1) * m)) / 2)
    layout_cache = { w = w, h = h, fs = fs, m = m, header = header, x0 = x0,
                     cw = cw, th = th, ch = ch, rows = rows, per = rows * o.cols }
    return layout_cache
end

local function cell_xy(L, slot)
    local r, c = math.floor(slot / o.cols), slot % o.cols
    return L.x0 + c * (L.cw + L.m), L.header + r * L.ch
end


local THUMB_SIZES = { "maxresdefault", "hq720", "sddefault", "hqdefault", "mqdefault" }

local thumb_busy = 0

local function thumb_start(w)
    if w <= 320 then return 5 end
    if w <= 480 then return 4 end
    return 1
end

local function thumb_key(id, w, h) return id .. "-" .. w .. "x" .. h end

local queue_thumbs

local function thumb_done(key, state)
    s.thumbs[key] = state
    thumb_busy = thumb_busy - 1
    if state == "ready" and s.vis[key] then
        request_render()
    else
        queue_thumbs(layout())
    end
end

local function fetch_thumb(id, w, h)
    local key = thumb_key(id, w, h)
    if s.thumbs[key] or thumb_busy >= o.thumb_workers then return end
    s.thumbs[key] = "loading"
    thumb_busy = thumb_busy + 1
    local file = track(prefix .. key .. ".bgra")

    local function try(n)
        local name = THUMB_SIZES[n]
        if not name then return thumb_done(key, "failed") end
        mp.command_native_async({
            name = "subprocess", playback_only = false,
            capture_stdout = false, capture_stderr = false,
            args = { "ffmpeg", "-nostdin", "-loglevel", "quiet", "-y",
                     "-i", "https://i.ytimg.com/vi/" .. id .. "/" .. name .. ".jpg",
                     "-vf", "crop=iw:'min(ih,iw*9/16)',scale=" .. w .. ":" .. h .. ":flags=lanczos",
                     "-f", "rawvideo", "-pix_fmt", "bgra", file },
        }, function(ok, res)
            if ok and res.status == 0 then
                thumb_done(key, "ready")
            else
                try(n + 1)
            end
        end)
    end
    try(thumb_start(w))
end

queue_thumbs = function(L)
    if not L then return end
    local base = s.top * o.cols
    for idx = base + 1, math.min(#s.items, base + L.per + o.extra) do
        if thumb_busy >= o.thumb_workers then return end
        fetch_thumb(s.items[idx].id, L.cw, L.th)
    end
    for idx = base, math.max(1, base - o.cols + 1), -1 do
        if thumb_busy >= o.thumb_workers then return end
        fetch_thumb(s.items[idx].id, L.cw, L.th)
    end
end

local function info_file(id) return prefix .. id .. ".json" end

local settle

local function pump(L)
    if not L or settle:is_enabled() then return end
    local last = math.min(#s.items, s.top * o.cols + L.per + o.extra)
    for idx = s.top * o.cols + 1, last do
        if s.busy >= o.workers then return end
        local it = s.items[idx]
        if not s.info[it.id] then
            s.info[it.id] = "loading"
            s.busy = s.busy + 1
            local worker = 1
            while s.slots[worker] do worker = worker + 1 end
            s.slots[worker] = true
            local args = { "nice", "-n", "10", "yt-dlp", "-J", "--no-playlist" }
            for _, a in ipairs(cookie_args(prefix .. "cookies-" .. worker .. ".txt")) do
                args[#args + 1] = a
            end
            args[#args + 1] = "https://www.youtube.com/watch?v=" .. it.id
            mp.command_native_async({
                name = "subprocess", args = args, playback_only = false,
                capture_stdout = true, capture_stderr = true,
            }, function(ok, res)
                s.busy = s.busy - 1
                s.slots[worker] = nil
                local f = ok and res.status == 0 and io.open(track(info_file(it.id)), "wb")
                if f then
                    f:write(res.stdout)
                    f:close()
                    s.info[it.id] = "ready"
                else
                    s.info[it.id] = "failed"
                end
                pump(layout())
            end)
        end
    end
end

settle = mp.add_timeout(0.35, function() pump(layout()) end)
settle:kill()

local function settle_later()
    settle:kill()
    settle:resume()
end


-------------------------------- filtering --------------------------------

-- Every space-separated word must appear in the title (case-insensitive, ASCII).
local function apply_filter()
    local keep = s.items[s.sel] and s.items[s.sel].id
    local words = {}
    for w in s.filter:lower():gmatch("%S+") do words[#words + 1] = w end

    s.items = {}
    for _, it in ipairs(s.all) do
        local title, ok = it.lower, true
        for _, w in ipairs(words) do
            if not title:find(w, 1, true) then ok = false; break end
        end
        if ok then s.items[#s.items + 1] = it end
    end

    s.sel, s.top = 1, 0
    for i, it in ipairs(s.items) do
        if it.id == keep then s.sel = i; break end
    end
    if #s.items == 0 and #s.all > 0 then
        s.status = 'No matches for "' .. s.filter .. '"'
    end
end


local function header_hint()
    if s.input then
        local action = s.input.kind == "filter" and "Enter keep" or "Enter search"
        return action .. "  ·  Esc cancel  ·  Ctrl+U clear"
    end
    local parts = {}
    if s.src.kind == "search" then
        parts[#parts + 1] = 'results: "' .. clip(s.src.query, 24) .. '"'
    end
    if s.filter ~= "" then
        parts[#parts + 1] = 'filter: "' .. clip(s.filter, 16) .. '" ' .. #s.items .. "/" .. #s.all
    end
    parts[#parts + 1] = "/ filter"
    parts[#parts + 1] = "Ctrl+/ search YouTube"
    if s.filter ~= "" or s.src.kind == "search" then parts[#parts + 1] = "Esc back" end
    parts[#parts + 1] = "r reload"
    return table.concat(parts, "  ·  ")
end


local function clear_overlays()
    for id in pairs(s.shown) do mp.command_native({ "overlay-remove", id }) end
    s.shown = {}
end

function render()
    local L = layout()
    if not L then return end

    local srow = math.floor((s.sel - 1) / o.cols)
    if srow < s.top then s.top = srow end
    if srow >= s.top + L.rows then s.top = srow - L.rows + 1 end

    local ev = { rect(0, 0, L.w, L.h, "0F0F0F") }

    -- header: key hints on the right, title / input line on the left
    local ty = math.floor(L.m * 0.75)
    local tfs = math.floor(L.fs * 1.1)
    local hfs = math.max(10, math.floor(L.fs * 0.75))
    local hint = header_hint()
    ev[#ev + 1] = text(L.w - L.x0, ty + math.floor((tfs - hfs) / 2), hfs, "808080", esc(hint), false, 9)

    local hint_w = #chars(hint) * hfs * 0.55
    local maxc_top = math.max(10, math.floor((L.w - 2 * L.x0 - hint_w - 2 * L.m) / (L.fs * 0.6)))
    if s.input then
        local label = s.input.kind == "filter" and "/" or "Search YouTube: "
        ev[#ev + 1] = text(L.x0, ty, tfs, "FFFFFF",
                           esc(clip_left(label .. s.input.text .. "|", maxc_top)), true)
    else
        local cur = s.items[s.sel]
        local top_line = cur and cur.title or s.status
        ev[#ev + 1] = text(L.x0, ty, tfs, "957A5F", esc(clip(top_line, maxc_top)), true)
    end

    local wanted, vis = {}, {}
    local maxc = math.max(6, math.floor(L.cw / (L.fs * 0.55)))
    for slot = 0, math.min(L.per, MAX_OVERLAYS) - 1 do
        local idx = s.top * o.cols + slot + 1
        local it = s.items[idx]
        if not it then break end
        local x, y = cell_xy(L, slot)
        if idx == s.sel then
            local b = math.max(3, math.floor(L.m / 3))
            ev[#ev + 1] = rect(x - b, y - b, L.cw + 2 * b, L.th + 2 * b, "957A5F")
        end
        ev[#ev + 1] = rect(x, y, L.cw, L.th, "262626")
        if it.cut_n ~= maxc then
            it.cut_n, it.cut = maxc, esc(clip(it.title, maxc))
        end
        ev[#ev + 1] = text(x, y + L.th + math.floor(L.m * 0.4), L.fs,
                           idx == s.sel and "FFFFFF" or "A0A0A0", it.cut, false)
        local key = thumb_key(it.id, L.cw, L.th)
        vis[key] = true
        if s.thumbs[key] == "ready" then
            wanted[slot] = { key = key, x = x, y = y, tag = key .. "@" .. x .. "," .. y }
        end
    end

    s.vis = vis
    queue_thumbs(L)

    for id, wnt in pairs(wanted) do
        if s.shown[id] ~= wnt.tag then
            mp.command_native({ "overlay-add", id, wnt.x, wnt.y, prefix .. wnt.key .. ".bgra",
                                0, "bgra", L.cw, L.th, L.cw * 4 })
            s.shown[id] = wnt.tag
        end
    end
    for id in pairs(s.shown) do
        if not wanted[id] then
            mp.command_native({ "overlay-remove", id })
            s.shown[id] = nil
        end
    end

    local data = table.concat(ev, "\n")
    if data ~= s.ass_data or ass.res_x ~= L.w or ass.res_y ~= L.h then
        s.ass_data = data
        ass.res_x, ass.res_y = L.w, L.h
        ass.data = data
        ass:update()
    end

    pump(L)
end


-------------------------------- loading --------------------------------

local function urlencode(q)
    return (q:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- load(nil) reloads the current source (keeps the filter);
-- load({...}) switches source (clears the filter).
local function load(src)
    src = src or s.src
    if src ~= s.src then s.filter = "" end
    s.src = src

    local L = layout()
    local count = (L and L.per or 12) + o.extra
    s.all, s.items, s.sel, s.top = {}, {}, 1, 0
    s.status = src.kind == "search" and ('Searching for "' .. src.query .. '"…') or "Loading…"
    clear_overlays()
    render()

    s.req = s.req + 1
    local req = s.req
    local url = src.kind == "search"
        and ("https://www.youtube.com/results?search_query=" .. urlencode(src.query))
        or ":ytrec"
    local args = { "yt-dlp", "--flat-playlist", "-J", "--playlist-end", tostring(count + 10) }
    for _, a in ipairs(cookie_args()) do args[#args + 1] = a end
    args[#args + 1] = url

    mp.command_native_async({
        name = "subprocess", args = args, playback_only = false,
        capture_stdout = true, capture_stderr = true,
    }, function(ok, res)
        if req ~= s.req then return end
        local data = ok and res.status == 0 and utils.parse_json(res.stdout)
        if not data then
            s.status = "yt-dlp: " .. (((res or {}).stderr or ""):match("ERROR:[^\n]*") or "failed")
        else
            for _, e in ipairs(data.entries or {}) do
                local u = e.url or ""
                if e.id and #e.id == 11 and not s.hidden[e.id]
                   and not u:find("/shorts/", 1, true) and #s.all < count then
                    local title = clean(e.title or "")
                    title = title ~= "" and title or e.id
                    s.all[#s.all + 1] = { id = e.id, title = title, lower = title:lower() }
                end
            end
            if #s.all == 0 then
                s.status = src.kind == "search"
                    and ('No results for "' .. src.query .. '"')
                    or ("Nothing here. Logged in to YouTube in " .. o.browser .. "?")
            else
                s.status = ""
            end
            apply_filter()
        end
        render()
    end)
end


-------------------------------- actions --------------------------------

local function move(d)
    if #s.items == 0 then return end
    s.sel = math.max(1, math.min(#s.items, s.sel + d))
    settle_later()
    request_render()
end

local function scroll(rows)
    local L = layout()
    if not L or #s.items == 0 then return end
    local max_top = math.max(0, math.ceil(#s.items / o.cols) - L.rows)
    local top = math.max(0, math.min(max_top, s.top + rows))
    if top == s.top then return end
    s.sel = math.max(1, math.min(#s.items, s.sel + (top - s.top) * o.cols))
    s.top = top
    settle_later()
    request_render()
end

local function play()
    local it = s.items[s.sel]
    if not it then return end
    local args = { "mpv", "--script-opts=yt-mode=player",
                   "--force-media-title=" .. it.title }
    if s.info[it.id] == "ready" then
        args[#args + 1] = "--ytdl-raw-options-append=load-info-json=" .. info_file(it.id)
    elseif exists(ram_cookies) then
        args[#args + 1] = "--ytdl-raw-options-append=cookies=" .. ram_cookies
    end
    args[#args + 1] = "https://www.youtube.com/watch?v=" .. it.id
    mp.commandv("run", (table.unpack or unpack)(args))
end

local function remove()
    local it = s.items[s.sel]
    if not it then return end
    s.hidden[it.id] = true
    table.remove(s.items, s.sel)
    for i, a in ipairs(s.all) do
        if a.id == it.id then table.remove(s.all, i); break end
    end
    s.sel = math.max(1, math.min(s.sel, #s.items))
    request_render()
end

-- Esc: clear filter, then leave search results, then the usual "exit fullscreen"
local function back()
    if s.filter ~= "" then
        s.filter = ""
        apply_filter()
        render()
    elseif s.src.kind == "search" then
        load({ kind = "feed" })
    else
        mp.command("set fullscreen no")
    end
end

local function hover(_, pos)
    if not pos or not pos.hover then return end
    local L = layout()
    if not L then return end
    for slot = 0, L.per - 1 do
        local x, y = cell_xy(L, slot)
        if pos.x >= x and pos.x < x + L.cw and pos.y >= y and pos.y < y + L.ch then
            local idx = s.top * o.cols + slot + 1
            if s.items[idx] and idx ~= s.sel then
                s.sel = idx
                request_render()
            end
            return
        end
    end
end


-------------------------------- text input --------------------------------

local bind_grid, unbind_grid

local function edited()
    if s.input.kind == "filter" then
        s.filter = s.input.text
        apply_filter()
    end
    render()
end

local function set_text(t)
    s.input.text = t
    edited()
end

local INPUT_KEYS

local function stop_input()
    for i in ipairs(INPUT_KEYS) do mp.remove_key_binding("yt-input-" .. i) end
    s.input = nil
    bind_grid()
    render()
end

local function submit()
    local inp = s.input
    stop_input()
    if inp.kind == "search" then
        local q = inp.text:gsub("^%s+", ""):gsub("%s+$", "")
        if q ~= "" then load({ kind = "search", query = q }) end
    end
end

local function cancel()
    local inp = s.input
    if inp.kind == "filter" then
        s.filter = inp.prev
        apply_filter()
    end
    stop_input()
end

INPUT_KEYS = {
    { "ANY_UNICODE", function(e)
        if e.event == "up" or not e.key_text then return end
        set_text(s.input.text .. e.key_text)
    end, { complex = true, repeatable = true } },
    { "BS",      function() set_text((s.input.text:gsub(UTF8_CHAR .. "$", ""))) end },
    { "Ctrl+BS", function() set_text((s.input.text:gsub("%S*%s*$", ""))) end },
    { "Ctrl+w",  function() set_text((s.input.text:gsub("%S*%s*$", ""))) end },
    { "Ctrl+u",  function() set_text("") end },
    { "ENTER",    submit },
    { "KP_ENTER", submit },
    { "ESC",      cancel },
}

local function start_input(kind)
    unbind_grid()
    s.input = { kind = kind, text = kind == "filter" and s.filter or "", prev = s.filter }
    for i, b in ipairs(INPUT_KEYS) do
        mp.add_forced_key_binding(b[1], "yt-input-" .. i, b[2], b[3] or { repeatable = true })
    end
    render()
end


-------------------------------- bindings --------------------------------

local GRID_KEYS = {
    { "h", function() move(-1) end },      { "LEFT",  function() move(-1) end },
    { "l", function() move(1) end },       { "RIGHT", function() move(1) end },
    { "k", function() move(-o.cols) end }, { "UP",    function() move(-o.cols) end },
    { "j", function() move(o.cols) end },  { "DOWN",  function() move(o.cols) end },
    { "ENTER", play }, { "KP_ENTER", play },
    { "PGDWN", function() local L = layout(); if L then move(L.per) end end },
    { "PGUP",  function() local L = layout(); if L then move(-L.per) end end },
    { "HOME",  function() move(-#s.items) end },
    { "END",   function() move(#s.items) end },
    { "WHEEL_DOWN", function() scroll(1) end },
    { "WHEEL_UP",   function() scroll(-1) end },
    { "x", remove },
    { "r", function() load() end },
    { "/", function() start_input("filter") end },
    { "Ctrl+/", function() start_input("search") end },
    { "ESC", back },
}

bind_grid = function()
    for i, b in ipairs(GRID_KEYS) do
        mp.add_forced_key_binding(b[1], "yt-" .. i, b[2], { repeatable = true })
    end
end

unbind_grid = function()
    for i in ipairs(GRID_KEYS) do mp.remove_key_binding("yt-" .. i) end
end

bind_grid()

local resize_timer
mp.observe_property("osd-dimensions", "native", function()
    if resize_timer then resize_timer:kill() end
    resize_timer = mp.add_timeout(0.15, render)
end)

mp.commandv("script-message", "osc-idlescreen", "no")

mp.register_event("shutdown", function()
    for _, f in ipairs(s.files) do os.remove(f) end
end)

load()
