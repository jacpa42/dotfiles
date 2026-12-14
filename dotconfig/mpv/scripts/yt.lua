local mp = require "mp"
local utils = require "mp.utils"
local options = require "mp.options"

local o = {
    mode = "",
    browser = "firefox",
    cols = 4,
    extra = 20,
    rows = 15,
    font_size = 22,
    workers = 4,
    thumb_workers = 6,
    tmpdir = "/dev/shm",
}
options.read_options(o, "yt")

if mp.get_script_name():match("%d$") then return end
if o.mode == "player" then return end
if o.mode ~= "grid" then return end

local MAX_OVERLAYS = 64

local function new_view(src)
    local v = {
        src = src,
        all = {},
        filter = "",
        sel = 1, top = 0,
        gen = 0,
        loading = false, done = false, err = nil,
    }
    v.items = v.all
    return v
end

local s = {
    home = new_view({ kind = "feed" }),
    view = nil,
    searches = {},
    input = nil,
    hidden = {},
    thumbs = {},
    info = {},
    busy = 0,
    slots = {},
    shown = {},
    files = {},
    vis = {},
}
s.view = s.home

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
    local V = s.view
    local base = V.top * o.cols
    for idx = base + 1, math.min(#V.items, base + L.per + o.extra) do
        if thumb_busy >= o.thumb_workers then return end
        fetch_thumb(V.items[idx].id, L.cw, L.th)
    end
    for idx = base, math.max(1, base - o.cols + 1), -1 do
        if thumb_busy >= o.thumb_workers then return end
        fetch_thumb(V.items[idx].id, L.cw, L.th)
    end
end

local function info_file(id) return prefix .. id .. ".json" end

local settle

local function pump(L)
    if not L or settle:is_enabled() then return end
    local V = s.view
    local last = math.min(#V.items, V.top * o.cols + L.per + o.extra)
    for idx = V.top * o.cols + 1, last do
        if s.busy >= o.workers then return end
        local it = V.items[idx]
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

local function filter_words(f)
    local words = {}
    for w in f:lower():gmatch("%S+") do words[#words + 1] = w end
    return words
end

local function matches(it, words)
    local title = it.lower
    for i = 1, #words do
        if not title:find(words[i], 1, true) then return false end
    end
    return true
end

local function set_filter(V, f)
    local old = V.filter
    if f == old then return end
    local cur = V.items[V.sel]
    local words = filter_words(f)

    if #words == 0 then
        V.items = V.all
    else
        local from = (old ~= "" and f:sub(1, #old) == old) and V.items or V.all
        local out = {}
        for i = 1, #from do
            local it = from[i]
            if matches(it, words) then out[#out + 1] = it end
        end
        V.items = out
    end
    V.filter = f

    V.sel = 1
    local found = false
    if cur then
        for i = 1, #V.items do
            if V.items[i] == cur then V.sel = i; found = true; break end
        end
    end
    if not found then V.top = 0 end
end

local function urlencode(q)
    return (q:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function fetch(V)
    V.gen = V.gen + 1
    local gen = V.gen
    V.all = {}
    V.items = #filter_words(V.filter) == 0 and V.all or {}
    V.sel, V.top = 1, 0
    V.loading, V.done, V.err = true, false, nil
    local count = o.cols * o.rows
    local url = V.src.kind == "search"
        and ("https://www.youtube.com/results?search_query=" .. urlencode(V.src.query))
        or ":ytrec"
    local args = { "yt-dlp", "--flat-playlist", "-J", "--playlist-end", tostring(count + 10) }
    for _, a in ipairs(cookie_args(prefix .. "cookies-" .. V.src.kind .. ".txt")) do
        args[#args + 1] = a
    end
    args[#args + 1] = url

    mp.command_native_async({
        name = "subprocess", args = args, playback_only = false,
        capture_stdout = true, capture_stderr = true,
    }, function(ok, res)
        if gen ~= V.gen then return end
        V.loading, V.done = false, true
        local data = ok and res and res.status == 0 and utils.parse_json(res.stdout)
        if not data then
            V.err = "yt-dlp: " .. (((res or {}).stderr or ""):match("ERROR:[^\n]*") or "failed")
        else
            local words = filter_words(V.filter)
            local split = V.items ~= V.all
            for _, e in ipairs(data.entries or {}) do
                local id, u = e.id, e.url or ""
                if #V.all >= count then break end
                if id and #id == 11 and not s.hidden[id] and not u:find("/shorts/", 1, true) then
                    local title = clean(e.title or "")
                    if title == "" then title = id end
                    local it = { id = id, title = title, lower = title:lower() }
                    V.all[#V.all + 1] = it
                    if split and matches(it, words) then V.items[#V.items + 1] = it end
                end
            end
        end
        if V == s.view then request_render() end
    end)
end

local function show(V)
    s.view = V
    settle_later()
    request_render()
end

local function open_search(q)
    local V = s.searches[q]
    if not V then
        V = new_view({ kind = "search", query = q })
        s.searches[q] = V
        fetch(V)
    end
    show(V)
end

local function view_status(V)
    if V.err then return V.err end
    local search = V.src.kind == "search"
    if #V.all == 0 then
        if V.done then
            return search and ('No results for "' .. V.src.query .. '"')
                or ("Nothing here. Logged in to YouTube in " .. o.browser .. "?")
        end
        return search and ('Searching for "' .. V.src.query .. '"…') or "Loading…"
    end
    if #V.items == 0 then return 'No matches for "' .. V.filter .. '"' end
    return ""
end

local function header_hint()
    if s.input then
        local action = s.input.kind == "filter" and "Enter keep" or "Enter search"
        return action .. "  ·  Esc cancel  ·  Ctrl+U clear"
    end
    local V = s.view
    local parts = {}
    if V.src.kind == "search" then
        parts[#parts + 1] = 'results: "' .. clip(V.src.query, 24) .. '"'
    end
    if V.filter ~= "" then
        parts[#parts + 1] = 'filter: "' .. clip(V.filter, 16) .. '" ' .. #V.items .. "/" .. #V.all
    end
    parts[#parts + 1] = "/ filter"
    parts[#parts + 1] = "Ctrl+/ search YouTube"
    if V.filter ~= "" then
        parts[#parts + 1] = "Esc clear filter"
    elseif V ~= s.home then
        parts[#parts + 1] = "Esc home"
    end
    parts[#parts + 1] = "r reload"
    return table.concat(parts, "  ·  ")
end

function render()
    local L = layout()
    if not L then return end
    local V = s.view
    local items = V.items

    if V.sel > #items then V.sel = math.max(1, #items) end
    local srow = math.floor((V.sel - 1) / o.cols)
    if srow < V.top then V.top = srow end
    if srow >= V.top + L.rows then V.top = srow - L.rows + 1 end

    local ev = { rect(0, 0, L.w, L.h, "0F0F0F") }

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
        local cur = items[V.sel]
        local top_line = s.notice or cur and cur.title or view_status(V)
        ev[#ev + 1] = text(L.x0, ty, tfs, s.notice and "FFFFFF" or "957A5F",
                           esc(clip(top_line, maxc_top)), true)
    end

    local wanted, vis = {}, {}
    local maxc = math.max(6, math.floor(L.cw / (L.fs * 0.55)))
    for slot = 0, math.min(L.per, MAX_OVERLAYS) - 1 do
        local idx = V.top * o.cols + slot + 1
        local it = items[idx]
        if not it then break end
        local x, y = cell_xy(L, slot)
        if idx == V.sel then
            local b = math.max(3, math.floor(L.m / 3))
            ev[#ev + 1] = rect(x - b, y - b, L.cw + 2 * b, L.th + 2 * b, "957A5F")
        end
        ev[#ev + 1] = rect(x, y, L.cw, L.th, "262626")
        if it.cut_n ~= maxc then
            it.cut_n, it.cut = maxc, esc(clip(it.title, maxc))
        end
        ev[#ev + 1] = text(x, y + L.th + math.floor(L.m * 0.4), L.fs,
                           idx == V.sel and "FFFFFF" or "A0A0A0", it.cut, false)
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

local function moved()
    settle_later()
    request_render()
end

local function move_v(rows)
    local V = s.view
    local n = #V.items
    if n == 0 then return end
    local r, c = math.floor((V.sel - 1) / o.cols), (V.sel - 1) % o.cols
    local last_row = math.floor((n - 1 - c) / o.cols)
    local nr = math.max(0, math.min(last_row, r + rows))
    if nr ~= r then
        V.sel = nr * o.cols + c + 1
        moved()
    end
end

local function move_h(d)
    local V = s.view
    local n = #V.items
    if n == 0 then return end
    local c = (V.sel - 1) % o.cols + d
    local i = V.sel + d
    if c >= 0 and c < o.cols and i >= 1 and i <= n then
        V.sel = i
        moved()
    end
end

local function scroll(rows)
    local V = s.view
    local L = layout()
    local n = #V.items
    if not L or n == 0 then return end
    local max_top = math.max(0, math.ceil(n / o.cols) - L.rows)
    local top = math.max(0, math.min(max_top, V.top + rows))
    if top ~= V.top then
        local r, c = math.floor((V.sel - 1) / o.cols), (V.sel - 1) % o.cols
        local last_row = math.floor((n - 1 - c) / o.cols)
        local nr = math.max(0, math.min(last_row, r + top - V.top))
        V.sel = nr * o.cols + c + 1
        V.top = top
        moved()
    end
end

local function page() local L = layout(); return L and L.rows or 1 end
local function half() return math.max(2, math.floor(page() / 2)) end

local notice_timer = mp.add_timeout(5, function() s.notice = nil; request_render() end)
notice_timer:kill()

local function play()
    local it = s.view.items[s.view.sel]
    if not it then return end
    s.notice = "Loading " .. it.title .. "…"
    notice_timer:kill()
    notice_timer:resume()
    request_render()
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

local function drop_id(t, id)
    for i = 1, #t do
        if t[i].id == id then table.remove(t, i); return end
    end
end

local function remove()
    local V = s.view
    local it = V.items[V.sel]
    if not it then return end
    s.hidden[it.id] = true
    local views = { s.home }
    for _, sv in pairs(s.searches) do views[#views + 1] = sv end
    for _, v in ipairs(views) do
        if v.items ~= v.all then drop_id(v.items, it.id) end
        drop_id(v.all, it.id)
        v.sel = math.max(1, math.min(v.sel, #v.items))
    end
    request_render()
end

local function back()
    local V = s.view
    if V.filter ~= "" then
        set_filter(V, "")
        moved()
    elseif V ~= s.home then
        show(s.home)
    end
end

local g_timer = mp.add_timeout(0.6, function() end)
g_timer:kill()
local function g_key()
    if g_timer:is_enabled() then
        g_timer:kill()
        move_v(-math.huge)
    else
        g_timer:resume()
    end
end

local bind_grid, unbind_grid

local function edited()
    if s.input.kind == "filter" then
        set_filter(s.view, s.input.text)
        settle_later()
    end
    request_render()
end

local function set_text(t)
    if t == s.input.text then return end
    s.input.text = t
    edited()
end

local INPUT_KEYS

local function stop_input()
    for i in ipairs(INPUT_KEYS) do mp.remove_key_binding("yt-input-" .. i) end
    s.input = nil
    bind_grid()
    request_render()
end

local function submit()
    local inp = s.input
    stop_input()
    if inp.kind == "search" then
        local q = inp.text:gsub("^%s+", ""):gsub("%s+$", "")
        if q ~= "" then open_search(q) end
    end
end

local function cancel()
    if s.input.kind == "filter" then set_filter(s.view, s.input.prev) end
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
    local f = s.view.filter
    s.input = { kind = kind, text = kind == "filter" and f or "", prev = f }
    for i, b in ipairs(INPUT_KEYS) do
        mp.add_forced_key_binding(b[1], "yt-input-" .. i, b[2], b[3] or { repeatable = true })
    end
    request_render()
end

local ONCE = { repeatable = false }

local GRID_KEYS = {
    { "h", function() move_h(-1) end },    { "LEFT",  function() move_h(-1) end },
    { "l", function() move_h(1) end },     { "RIGHT", function() move_h(1) end },
    { "k", function() move_v(-1) end },    { "UP",    function() move_v(-1) end },
    { "j", function() move_v(1) end },     { "DOWN",  function() move_v(1) end },
    { "Ctrl+u", function() move_v(-half()) end },
    { "Ctrl+d", function() move_v(half()) end },
    { "0", function() move_h(-((s.view.sel - 1) % o.cols)) end },
    { "$", function() move_h(math.min(o.cols - 1 - (s.view.sel - 1) % o.cols, #s.view.items - s.view.sel)) end },
    { "g",    g_key, ONCE },
    { "G",    function() move_v(math.huge) end },
    { "ENTER", play, ONCE },
    { "KP_ENTER", play, ONCE },
    { "x", remove },
    { "r", function() fetch(s.view); moved() end, ONCE },
    { "/", function() start_input("filter") end, ONCE },
    { "Ctrl+/", function() start_input("search") end, ONCE },
    { "ESC", back, ONCE },
}

bind_grid = function()
    for i, b in ipairs(GRID_KEYS) do
        mp.add_forced_key_binding(b[1], "yt-" .. i, b[2], b[3] or { repeatable = true })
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

fetch(s.home)
request_render()
