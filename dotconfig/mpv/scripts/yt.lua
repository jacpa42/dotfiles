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
    items = {}, sel = 1, top = 0, status = "",
    req = 0,
    hidden = {},
    thumbs = {},
    info = {},
    busy = 0,
    slots = {},
    shown = {},
    files = {},
}

local ass = mp.create_osd_overlay("ass-events")
local prefix = o.tmpdir .. "/mpv-yt-" .. utils.getpid() .. "-"
local ram_cookies = prefix .. "cookies.txt"
local render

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

local function clip(t, maxc)
    local cs = {}
    for c in t:gmatch("[\1-\127\194-\244][\128-\191]*") do cs[#cs + 1] = c end
    if #cs <= maxc then return t end
    return table.concat(cs, "", 1, maxc - 1) .. "…"
end

local function rect(x, y, w, h, color)
    return string.format(
        "{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\p1}m %d %d l %d %d %d %d %d %d{\\p0}",
        color, x, y, x + w, y, x + w, y + h, x, y + h)
end

local function text(x, y, size, color, t, bold)
    return string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad0\\q2\\1c&H%s&\\b%d}%s",
        x, y, size, color, bold and 1 or 0, t)
end


local function layout()
    local w, h = mp.get_osd_size()
    if not w or w <= 0 or h <= 0 then return nil end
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
    return { w = w, h = h, fs = fs, m = m, header = header, x0 = x0,
             cw = cw, th = th, ch = ch, rows = rows, per = rows * o.cols }
end

local function cell_xy(L, slot)
    local r, c = math.floor(slot / o.cols), slot % o.cols
    return L.x0 + c * (L.cw + L.m), L.header + r * L.ch
end


local THUMB_SIZES = { "maxresdefault", "hq720", "sddefault", "hqdefault", "mqdefault" }

local function fetch_thumb(id, w, h)
    local key = id .. "-" .. w .. "x" .. h
    if s.thumbs[key] then return key end
    s.thumbs[key] = "loading"
    local file = track(prefix .. key .. ".bgra")

    local function try(n)
        local name = THUMB_SIZES[n]
        if not name then
            s.thumbs[key] = "failed"
            return
        end
        mp.command_native_async({
            name = "subprocess", playback_only = false,
            capture_stdout = true, capture_stderr = true,
            args = { "ffmpeg", "-loglevel", "error", "-y",
                     "-i", "https://i.ytimg.com/vi/" .. id .. "/" .. name .. ".jpg",
                     "-vf", "crop=iw:'min(ih,iw*9/16)',scale=" .. w .. ":" .. h .. ":flags=lanczos",
                     "-f", "rawvideo", "-pix_fmt", "bgra", file },
        }, function(ok, res)
            if ok and res.status == 0 then
                s.thumbs[key] = "ready"
                render()
            else
                try(n + 1)
            end
        end)
    end
    try(1)
    return key
end

local function info_file(id) return prefix .. id .. ".json" end

local function pump(L)
    if not L then return end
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
            local args = { "yt-dlp", "-J", "--no-playlist" }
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
    local cur = s.items[s.sel]
    local top_line = cur and cur.title or s.status
    local maxc_top = math.floor((L.w - 2 * L.x0) / (L.fs * 0.6))
    ev[#ev + 1] = text(L.x0, math.floor(L.m * 0.75), math.floor(L.fs * 1.1), "1C1C1C",
                       esc(clip(top_line, maxc_top)), true)

    local wanted = {}
    local maxc = math.max(6, math.floor(L.cw / (L.fs * 0.55)))
    for slot = 0, math.min(L.per, MAX_OVERLAYS) - 1 do
        local idx = s.top * o.cols + slot + 1
        local it = s.items[idx]
        if not it then break end
        local x, y = cell_xy(L, slot)
        if idx == s.sel then
            local b = math.max(3, math.floor(L.m / 3))
            ev[#ev + 1] = rect(x - b, y - b, L.cw + 2 * b, L.th + 2 * b, "EEEEEE")
        end
        ev[#ev + 1] = rect(x, y, L.cw, L.th, "262626")
        ev[#ev + 1] = text(x, y + L.th + math.floor(L.m * 0.4), L.fs,
                           idx == s.sel and "FFFFFF" or "A0A0A0", esc(clip(it.title, maxc)), false)
        local key = fetch_thumb(it.id, L.cw, L.th)
        if s.thumbs[key] == "ready" then
            wanted[slot] = { key = key, x = x, y = y, tag = key .. "@" .. x .. "," .. y }
        end
    end

    local first = s.top * o.cols + L.per + 1
    for idx = first, math.min(#s.items, first + o.extra - 1) do
        fetch_thumb(s.items[idx].id, L.cw, L.th)
    end

    ass.res_x, ass.res_y = L.w, L.h
    ass.data = table.concat(ev, "\n")
    ass:update()

    for id, tag in pairs(s.shown) do
        if not wanted[id] or wanted[id].tag ~= tag then
            mp.command_native({ "overlay-remove", id })
            s.shown[id] = nil
        end
    end
    for id, wnt in pairs(wanted) do
        if s.shown[id] ~= wnt.tag then
            mp.command_native({ "overlay-add", id, wnt.x, wnt.y, prefix .. wnt.key .. ".bgra",
                                0, "bgra", L.cw, L.th, L.cw * 4 })
            s.shown[id] = wnt.tag
        end
    end

    pump(L)
end


local function refresh()
    local L = layout()
    local count = (L and L.per or 12) + o.extra
    s.items, s.sel, s.top = {}, 1, 0
    s.status = "Loading…"
    clear_overlays()
    render()

    s.req = s.req + 1
    local req = s.req
    local args = { "yt-dlp", "--flat-playlist", "-J", "--playlist-end", tostring(count + 10) }
    for _, a in ipairs(cookie_args()) do args[#args + 1] = a end
    args[#args + 1] = ":ytrec"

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
                local url = e.url or ""
                if e.id and #e.id == 11 and not s.hidden[e.id]
                   and not url:find("/shorts/", 1, true) and #s.items < count then
                    local title = clean(e.title or "")
                    s.items[#s.items + 1] = { id = e.id, title = title ~= "" and title or e.id }
                end
            end
            s.status = #s.items == 0 and ("Nothing here. Logged in to YouTube in " .. o.browser .. "?") or ""
        end
        render()
    end)
end

local function move(d)
    if #s.items == 0 then return end
    s.sel = math.max(1, math.min(#s.items, s.sel + d))
    render()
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
    s.sel = math.max(1, math.min(s.sel, #s.items))
    render()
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
                render()
            end
            return
        end
    end
end

local binds = {
    { "h", function() move(-1) end },      { "LEFT",  function() move(-1) end },
    { "l", function() move(1) end },       { "RIGHT", function() move(1) end },
    { "k", function() move(-o.cols) end }, { "UP",    function() move(-o.cols) end },
    { "j", function() move(o.cols) end },  { "DOWN",  function() move(o.cols) end },
    { "ENTER", play }, { "KP_ENTER", play },
    { "x", remove },
    { "r", refresh },
}
for i, b in ipairs(binds) do
    mp.add_forced_key_binding(b[1], "yt-" .. i, b[2], { repeatable = true })
end

mp.observe_property("mouse-pos", "native", hover)

local resize_timer
mp.observe_property("osd-dimensions", "native", function()
    if resize_timer then resize_timer:kill() end
    resize_timer = mp.add_timeout(0.15, render)
end)

mp.commandv("script-message", "osc-idlescreen", "no")

mp.register_event("shutdown", function()
    for _, f in ipairs(s.files) do os.remove(f) end
end)

refresh()
