--[[--
Runs the Verse Codex InkApp (app/index.lua, written for the Xteink X4 Pro: a 480x800 screen and
the XTOS "ctx" / "g" mini-app API) inside a full-screen KOReader widget.

The app draws in its own 480x800 units; this host scales every call to the device's screen
(text is rendered at the scaled size, so it stays sharp) and centres the page. Taps, swipes and
page-turn keys are passed to the app the way the X4 Pro's host passes them.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local RenderImage = require("ui/renderimage")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local Screen = Device.screen

local floor, max, min = math.floor, math.max, math.min
local APP_W, APP_H = 480, 800
-- the X4 Pro's three system fonts: glyph size and line height, in app units
local FONTS = { small = { 17, 20 }, medium = { 21, 24 }, large = { 27, 30 } }
local FULL_EVERY = 8          -- a flashing full refresh every so many screen updates (e-ink ghosting)

local function round(v) return floor(v + 0.5) end

local function color(c)
    c = tonumber(c) or 15
    if c < 0 then c = 0 elseif c > 15 then c = 15 end
    return Blitbuffer.Color8(255 - c * 17)
end

------------------------------------------------------------------ base64 (pictures are stored as text)

local B64 = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, 64 do B64[alphabet:byte(i)] = i - 1 end
end

local function b64decode(s)
    s = s:gsub("[^%w%+/]", "")
    local out, k, char = {}, 0, string.char
    for i = 1, #s, 4 do
        local a, b, c, d = s:byte(i, i + 3)
        a, b = B64[a] or 0, B64[b] or 0
        c, d = c and B64[c], d and B64[d]
        local n = a * 262144 + b * 4096 + (c or 0) * 64 + (d or 0)
        local b1, b2, b3 = floor(n / 65536), floor(n / 256) % 256, n % 256
        k = k + 1
        if d then out[k] = char(b1, b2, b3)
        elseif c then out[k] = char(b1, b2)
        else out[k] = char(b1) end
    end
    return table.concat(out)
end

local function png_size(s)
    if #s < 24 or s:sub(2, 4) ~= "PNG" then return nil end
    local function u32(i)
        local a, b, c, d = s:byte(i, i + 3)
        return ((a * 256 + b) * 256 + c) * 256 + d
    end
    return u32(17), u32(21)
end

------------------------------------------------------------------ the widget

local Host = InputContainer:extend{
    name = "versecodex_host",
    covers_fullscreen = true,
    root = nil,               -- the plugin folder (holds app/index.lua and data/)
}

function Host:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.S = min(sw / APP_W, sh / APP_H)
    self.ox = floor((sw - APP_W * self.S) / 2)
    self.oy = floor((sh - APP_H * self.S) / 2)
    self.images = setmetatable({}, { __mode = "k" })
    self.fonts = {}
    self.measures, self.n_measures = {}, 0
    self.updates = 0

    if Device:isTouchDevice() then
        self.ges_events = {
            Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
            Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        }
    end
    if Device:hasKeys() then
        self.key_events = {
            CodexBack = { { Device.input.group.Back }, event = "CodexKey", args = "back" },
            CodexNext = { { Device.input.group.PgFwd }, event = "CodexKey", args = "down" },
            CodexPrev = { { Device.input.group.PgBack }, event = "CodexKey", args = "up" },
            CodexUp = { { "Up" }, event = "CodexKey", args = "up" },
            CodexDown = { { "Down" }, event = "CodexKey", args = "down" },
            CodexLeft = { { "Left" }, event = "CodexKey", args = "left" },
            CodexRight = { { "Right" }, event = "CodexKey", args = "right" },
        }
    end

    self.storage_dir = DataStorage:getSettingsDir() .. "/versecodex"
    if lfs.attributes(self.storage_dir, "mode") ~= "directory" then lfs.mkdir(self.storage_dir) end

    self.ctx = self:makeCtx()
    self.g = self:makeG()
    self:loadApp()
end

-- the app is plain Lua with global on_load / on_draw / on_input functions and a global ctx
function Host:loadApp()
    local env = setmetatable({ ctx = self.ctx }, { __index = _G })
    local chunk, err = loadfile(self.root .. "/app/index.lua")
    if not chunk then
        logger.err("Verse Codex: cannot load the app:", err)
        self.error = tostring(err)
        return
    end
    setfenv(chunk, env)
    local ok, e = pcall(chunk)
    if not ok then
        logger.err("Verse Codex: app failed to start:", e)
        self.error = tostring(e)
        return
    end
    self.app = env
    self:call("on_load")
end

function Host:call(name, ...)
    local f = self.app and self.app[name]
    if type(f) ~= "function" then return nil end
    local ok, r = pcall(f, self.ctx, ...)
    if not ok then
        logger.err("Verse Codex:", name, r)
        return nil
    end
    return r
end

------------------------------------------------------------------ ctx: what the app asks the host for

function Host:font(glyph_px, line_h)
    local key = glyph_px .. "/" .. line_h
    if self.fonts[key] then return self.fonts[key] end
    local host = self
    -- Font:getFace scales its size by the screen's DPI; undo that so the glyphs match the page scale
    local dpi = Screen:scaleBySize(1000) / 1000
    local face = Font:getFace("cfont", max(6, round(glyph_px * self.S / dpi)))
    local f = {
        face = face,
        line_height = line_h,
        size = glyph_px,
        measure = function(this, s)
            s = tostring(s or "")
            local mkey = key .. "\0" .. s
            local w = host.measures[mkey]
            if w then return w end
            local m = RenderText:sizeUtf8Text(0, 1e6, face, s, true, false)
            w = round(m.x / host.S)
            if host.n_measures > 20000 then host.measures, host.n_measures = {}, 0 end
            host.measures[mkey] = w
            host.n_measures = host.n_measures + 1
            return w
        end,
    }
    self.fonts[key] = f
    return f
end

function Host:makeCtx()
    local host = self
    local fonts = {
        small = self:font(FONTS.small[1], FONTS.small[2]),
        medium = self:font(FONTS.medium[1], FONTS.medium[2]),
        large = self:font(FONTS.large[1], FONTS.large[2]),
    }
    function fonts:size(px)
        px = tonumber(px) or 24
        return host:font(round(px * 0.85), floor(px * 1.2))
    end

    local ctx = {
        api = { major = 2, minor = 9 },
        fonts = fonts,
        package = {
            read = function(_, name)
                if type(name) ~= "string" or name:find("[/\\]") then return nil end
                local fh = io.open(host.root .. "/data/" .. name, "rb")
                if not fh then return nil, "not_found" end
                local s = fh:read("*a")
                fh:close()
                return s
            end,
        },
        storage = {
            read = function(_, name)
                if type(name) ~= "string" or name:find("[/\\]") then return nil end
                local fh = io.open(host.storage_dir .. "/" .. name, "rb")
                if not fh then return nil, "not_found" end
                local s = fh:read("*a")
                fh:close()
                return s
            end,
            write = function(_, name, s)
                if type(name) ~= "string" or name:find("[/\\]") then return false end
                local fh = io.open(host.storage_dir .. "/" .. name, "wb")
                if not fh then return false end
                fh:write(tostring(s))
                fh:close()
                return true
            end,
        },
        base64 = { decode = function(_, s) return b64decode(s) end },
        image = { decode = function(_, bytes) return host:decodeImage(bytes) end },
        clock = {
            now = function()
                local t = os.time()
                local utc = os.time(os.date("!*t", t))
                return { epoch_sec = t, local_sec = t + (t - utc) }
            end,
            millis = function() return time.to_ms(time.now()) end,
        },
        input = {
            text = function(_, opts, fn) host:askText(opts or {}, fn) end,
        },
        invalidate = function() host:refresh() end,
        gc = function() collectgarbage() end,
        host_quit = function() host:onClose() end,
        host_update = function() host:checkUpdate() end,
    }
    return ctx
end

------------------------------------------------------------------ updates from the public repo
-- update.tsv (tools/manifest.py) lists every file of the plugin with its size and SHA-1. The plugin
-- downloads the files that differ, checks them, then swaps them in.

local REPO_RAW = "https://raw.githubusercontent.com/DanZ0RR/versecodex.koplugin/main/"

local function parse_manifest(s)
    local m = { files = {}, order = {} }
    for line in (s or ""):gmatch("[^\n]+") do
        local f = {}
        for v in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = v end
        if f[1] == "V" and f[2] == "app" then m.app = f[3]
        elseif f[1] == "V" and f[2] == "data" then m.stamp, m.game = f[3] or "", f[4] or ""
        elseif f[1] == "F" and f[2] then
            m.files[f[2]] = { size = tonumber(f[3]) or -1, sha1 = f[4] or "" }
            m.order[#m.order + 1] = f[2]
        end
    end
    return m
end

local function newer(a, b)
    local x, y = {}, {}
    for v in tostring(a or "0"):gmatch("%d+") do x[#x + 1] = tonumber(v) end
    for v in tostring(b or "0"):gmatch("%d+") do y[#y + 1] = tonumber(v) end
    for i = 1, max(#x, #y) do
        if (x[i] or 0) ~= (y[i] or 0) then return (x[i] or 0) > (y[i] or 0) end
    end
    return false
end

local function http_get(url)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local sink = {}
    local code = socket.skip(1, http.request{ url = url, method = "GET", sink = ltn12.sink.table(sink) })
    socketutil:reset_timeout()
    if code ~= 200 then return nil, "HTTP " .. tostring(code) end
    return table.concat(sink)
end

local function read_file(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local s = fh:read("*a")
    fh:close()
    return s
end

local function write_file(path, s)
    local fh = io.open(path, "wb")
    if not fh then return false end
    fh:write(s)
    fh:close()
    return true
end

local function size_text(n)
    if n < 1e6 then return math.max(1, round(n / 1000)) .. " KB" end
    return string.format("%.1f MB", n / 1e6)
end

function Host:info(text, timeout)
    local InfoMessage = require("ui/widget/infomessage")
    if self.info_box then UIManager:close(self.info_box) end
    self.info_box = InfoMessage:new{ text = text, timeout = timeout }
    UIManager:show(self.info_box)
    UIManager:forceRePaint()
end

function Host:checkUpdate()
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:runWhenOnline(function() self:doCheckUpdate() end)
end

function Host:doCheckUpdate()
    self:info(_("Checking for updates…"))
    local body, err = http_get(REPO_RAW .. "update.tsv")
    if not body then
        self:info(_("Could not reach the update server") .. " (" .. tostring(err) .. ").", 5)
        return
    end
    local remote = parse_manifest(body)
    local here = parse_manifest(read_file(self.root .. "/update.tsv"))
    if not remote.app or not remote.stamp then
        self:info(_("The update list could not be read."), 5)
        return
    end
    local todo, bytes = {}, 0
    for _k, path in ipairs(remote.order) do
        local f = remote.files[path]
        local have = here.files[path]
        if not have or have.sha1 ~= f.sha1 then
            todo[#todo + 1] = { path = path, size = f.size, sha1 = f.sha1 }
            bytes = bytes + max(0, f.size)
        end
    end
    if #todo == 0 or not (newer(remote.app, here.app) or (remote.stamp or "") > (here.stamp or "")) then
        self:info(string.format(_("Verse Codex %s is up to date (catalog for Star Citizen %s)."),
            here.app or "?", here.game or "?"), 5)
        return
    end
    if self.info_box then UIManager:close(self.info_box); self.info_box = nil end
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = string.format(_("Verse Codex %s is available (catalog for Star Citizen %s).\n\nDownload %d files (%s)?"),
            remote.app, remote.game, #todo, size_text(bytes)),
        ok_text = _("Download"),
        ok_callback = function() self:doUpdate(body, remote, here, todo) end,
    })
end

function Host:doUpdate(manifest_text, remote, here, todo)
    local sha1 = require("ffi/sha2").sha1
    local tmp = self.root .. "/.update"
    local function cleanup()
        for _k, t in ipairs(todo) do os.remove(tmp .. "/" .. t.path) end
        os.remove(tmp .. "/app"); os.remove(tmp .. "/data"); os.remove(tmp)
    end
    for _k, d in ipairs({ tmp, tmp .. "/app", tmp .. "/data" }) do
        if lfs.attributes(d, "mode") ~= "directory" then lfs.mkdir(d) end
    end
    for i, t in ipairs(todo) do
        self:info(string.format(_("Downloading Verse Codex… %d / %d"), i, #todo))
        local body, err = http_get(REPO_RAW .. t.path)
        if not body or (t.size >= 0 and #body ~= t.size) or sha1(body) ~= t.sha1 then
            cleanup()
            self:info(_("The download failed or arrived damaged. Nothing was changed.") ..
                (err and (" (" .. err .. ")") or ""), 6)
            return
        end
        if not write_file(tmp .. "/" .. t.path, body) then
            cleanup()
            self:info(_("Could not save the update (storage full?). Nothing was changed."), 6)
            return
        end
    end
    -- everything arrived intact: swap the files in, drop files the new version no longer has
    local needs_restart = false
    for _k, t in ipairs(todo) do
        local dest = self.root .. "/" .. t.path
        local dir = dest:match("^(.*)/[^/]+$")
        if dir and lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
        os.remove(dest)
        os.rename(tmp .. "/" .. t.path, dest)
        if t.path == "main.lua" or t.path == "_meta.lua" then needs_restart = true end
    end
    for _k, path in ipairs(here.order) do
        if not remote.files[path] and path:match("^data/") then os.remove(self.root .. "/" .. path) end
    end
    write_file(self.root .. "/update.tsv", manifest_text)
    cleanup()
    if self.info_box then UIManager:close(self.info_box); self.info_box = nil end
    self:onClose()
    if needs_restart then
        local ConfirmBox = require("ui/widget/confirmbox")
        UIManager:show(ConfirmBox:new{
            text = string.format(_("Verse Codex was updated to %s. Restart KOReader now to finish?"), remote.app),
            ok_text = _("Restart"),
            ok_callback = function() UIManager:restartKOReader() end,
        })
    else
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{
            text = string.format(_("Verse Codex was updated to %s. Open it again to use the new version."), remote.app),
        })
    end
end

function Host:decodeImage(bytes)
    if type(bytes) ~= "string" or #bytes == 0 then return nil end
    local w, h = png_size(bytes)
    if not w then
        local bb = RenderImage:renderImageData(bytes, #bytes)
        if not bb then return nil end
        w, h = bb:getWidth(), bb:getHeight()
        bb:free()
    end
    local img = { width = w, height = h, data = bytes }
    function img.release(this)
        if this.bb then this.bb:free() end
        this.bb, this.data = nil, nil
        host.images[this] = nil
    end
    self.images[img] = true
    return img
end

-- the picture rendered at the size it is drawn on this screen (kept until the size changes)
function Host:scaledImage(img, dw, dh)
    if img.bb and img.bw == dw and img.bh == dh then return img.bb end
    if img.bb then img.bb:free(); img.bb = nil end
    if not img.data then return nil end
    local bb = RenderImage:renderImageData(img.data, #img.data)
    if not bb then return nil end
    if bb:getWidth() ~= dw or bb:getHeight() ~= dh then
        bb = RenderImage:scaleBlitBuffer(bb, dw, dh, true)
    end
    img.bb, img.bw, img.bh = bb, dw, dh
    return bb
end

function Host:askText(opts, fn)
    local dialog
    dialog = InputDialog:new{
        title = opts.title or _("Search"),
        input = opts.text or "",
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Search"),
                is_enter_default = true,
                callback = function()
                    local t = dialog:getInputText()
                    UIManager:close(dialog)
                    if type(fn) == "function" then
                        local ok, e = pcall(fn, self.ctx, t)
                        if not ok then logger.err("Verse Codex: text input:", e) end
                    end
                    self:refresh()
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Host:refresh()
    self.updates = self.updates + 1
    local mode = (self.updates % FULL_EVERY == 0) and "full" or "ui"
    UIManager:setDirty(self, function() return mode, self.dimen end)
end

------------------------------------------------------------------ g: drawing, scaled to the screen

-- a line of width lw (device pixels) between two device points
local function segment(bb, x1, y1, x2, y2, lw, c)
    local h = lw / 2
    if round(y1) == round(y2) then
        local a = min(x1, x2)
        bb:paintRect(round(a - h), round(y1 - h), round(math.abs(x2 - x1) + lw), lw, c)
        return
    end
    if round(x1) == round(x2) then
        local a = min(y1, y2)
        bb:paintRect(round(x1 - h), round(a - h), lw, round(math.abs(y2 - y1) + lw), c)
        return
    end
    local steps = max(math.abs(x2 - x1), math.abs(y2 - y1))
    steps = max(1, math.ceil(steps))
    for i = 0, steps do
        local px = x1 + (x2 - x1) * i / steps
        local py = y1 + (y2 - y1) * i / steps
        bb:paintRect(round(px - h), round(py - h), lw, lw, c)
    end
end

-- even-odd scanline fill of a polygon given in device pixels
local function fill_polygon(bb, xs, ys, c)
    local n = #xs
    local y0, y1 = math.huge, -math.huge
    for i = 1, n do y0 = min(y0, ys[i]); y1 = max(y1, ys[i]) end
    for y = floor(y0), math.ceil(y1) - 1 do
        local yc = y + 0.5
        local cross = {}
        local j = n
        for i = 1, n do
            local ya, yb = ys[j], ys[i]
            if (ya <= yc and yb > yc) or (yb <= yc and ya > yc) then
                cross[#cross + 1] = xs[j] + (yc - ya) * (xs[i] - xs[j]) / (yb - ya)
            end
            j = i
        end
        table.sort(cross)
        for k = 1, #cross - 1, 2 do
            local a, b = round(cross[k]), round(cross[k + 1])
            if b > a then bb:paintRect(a, y, b - a, 1, c) end
        end
    end
end

function Host:makeG()
    local host = self
    local g = {}
    local function X(v) return host.px + v * host.S end
    local function Y(v) return host.py + v * host.S end
    local function lw_of(o, default)
        return max(1, round(((o and (o.line_width or o.lw)) or default or 1) * host.S))
    end

    function g:clear(c)
        host.bb:paintRect(host.dimen.x, host.dimen.y, host.dimen.w, host.dimen.h, color(tonumber(c) or 0))
    end

    function g:text(x, y, s, o)
        o = o or {}
        local f = o.font or host.ctx.fonts.medium
        if not f or not f.face then return end
        s = tostring(s or "")
        local face = f.face
        local fh, asc = face.ftsize:getHeightAndAscender()
        local top = Y(y) + (f.line_height * host.S - fh) / 2
        RenderText:renderUtf8Text(host.bb, round(X(x)), round(top + asc), face, s, true, false,
            color(o.color or 15))
    end

    function g:rect(x, y, w, h, o)
        o = o or {}
        local c = color(o.color or 15)
        local x0, y0 = round(X(x)), round(Y(y))
        local dw, dh = round(X(x + w)) - x0, round(Y(y + h)) - y0
        if dw <= 0 or dh <= 0 then return end
        local r = round((o.radius or 0) * host.S)
        if o.fill then
            host.bb:paintRoundedRect(x0, y0, dw, dh, c, r)
        else
            host.bb:paintBorder(x0, y0, dw, dh, min(lw_of(o), floor(min(dw, dh) / 2)), c, r)
        end
    end

    function g:line(x1, y1, x2, y2, o)
        segment(host.bb, X(x1), Y(y1), X(x2), Y(y2), lw_of(o, 1), color(o and o.color))
    end

    function g:polyline(pts, o)
        local c, lw = color(o and o.color), lw_of(o, 1)
        for i = 1, #pts - 3, 2 do
            segment(host.bb, X(pts[i]), Y(pts[i + 1]), X(pts[i + 2]), Y(pts[i + 3]), lw, c)
        end
    end

    function g:polygon(pts, o)
        o = o or {}
        local c = color(o.color)
        if o.fill then
            local xs, ys = {}, {}
            for i = 1, #pts - 1, 2 do
                xs[#xs + 1] = X(pts[i]); ys[#ys + 1] = Y(pts[i + 1])
            end
            if #xs >= 3 then fill_polygon(host.bb, xs, ys, c) end
        else
            local lw = lw_of(o, 1)
            local n = #pts
            for i = 1, n - 1, 2 do
                local j = (i + 2 > n) and 1 or i + 2
                segment(host.bb, X(pts[i]), Y(pts[i + 1]), X(pts[j]), Y(pts[j + 1]), lw, c)
            end
        end
    end

    function g:circle(cx, cy, r, o)
        o = o or {}
        local R = round(r * host.S)
        if R <= 0 then return end
        if o.fill then
            host.bb:paintCircle(round(X(cx)), round(Y(cy)), R, color(o.color))
        else
            host.bb:paintCircle(round(X(cx)), round(Y(cy)), R, color(o.color), min(R, lw_of(o, 1)))
        end
    end

    -- angles in degrees, clockwise from 3 o'clock (drawn as short segments)
    function g:arc(cx, cy, r, a0, a1, o)
        local c, lw = color(o and o.color), lw_of(o, 1)
        local steps = max(8, math.ceil(math.abs(a1 - a0) / 6))
        local px, py
        for i = 0, steps do
            local a = math.rad(a0 + (a1 - a0) * i / steps)
            local qx, qy = X(cx + r * math.cos(a)), Y(cy + r * math.sin(a))
            if px then segment(host.bb, px, py, qx, qy, lw, c) end
            px, py = qx, qy
        end
    end

    function g:image(img, x, y, o)
        if type(img) ~= "table" then return end
        local w = (o and o.w) or img.width
        local h = (o and o.h) or img.height
        local x0, y0 = round(X(x)), round(Y(y))
        local dw, dh = round(X(x + w)) - x0, round(Y(y + h)) - y0
        if dw <= 0 or dh <= 0 then return end
        local bb = host:scaledImage(img, dw, dh)
        if bb then host.bb:blitFrom(bb, x0, y0, 0, 0, dw, dh) end
    end

    return g
end

------------------------------------------------------------------ KOReader widget plumbing

function Host:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self.bb, self.px, self.py = bb, x + self.ox, y + self.oy
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    if self.error then
        local f = self.ctx.fonts.small
        RenderText:renderUtf8Text(bb, x + 20, y + 60, f.face, "Verse Codex could not start: " .. self.error, true, false, Blitbuffer.COLOR_BLACK)
        return
    end
    self:call("on_draw", self.g)
end

function Host:toApp(pos)
    return (pos.x - self.dimen.x - self.ox) / self.S, (pos.y - self.dimen.y - self.oy) / self.S
end

function Host:send(ev)
    if not self.app then
        if ev.type == "key" and ev.key == "back" or ev.type == "pointer" then self:onClose() end
        return true
    end
    local handled = self:call("on_input", ev)
    if handled == false and ev.type == "key" and ev.key == "back" then
        self:onClose()
    end
    return true
end

function Host:onTap(_, ges)
    local x, y = self:toApp(ges.pos)
    if x < 0 or y < 0 or x >= APP_W or y >= APP_H then return true end
    return self:send{ type = "pointer", phase = "up", gesture = "tap", x = round(x), y = round(y),
        time_ms = time.to_ms(time.now()) }
end

local SWIPES = { west = "swipe_left", east = "swipe_right", north = "swipe_up", south = "swipe_down" }

function Host:onSwipe(_, ges)
    local gesture = SWIPES[ges.direction]
    if not gesture then return true end
    local x, y = self:toApp(ges.pos)
    return self:send{ type = "pointer", phase = "up", gesture = gesture, x = round(x), y = round(y),
        time_ms = time.to_ms(time.now()) }
end

function Host:onCodexKey(key)
    if key == "back" then
        return self:send{ type = "key", key = "back", phase = "up" }
    end
    return self:send{ type = "key", key = key, phase = "down", time_ms = time.to_ms(time.now()) }
end

function Host:onClose()
    UIManager:close(self, "full")
    return true
end

function Host:onCloseWidget()
    self:call("on_leave")
    for img in pairs(self.images) do
        if img.bb then img.bb:free() end
        img.bb, img.data = nil, nil
    end
    self.images = {}
    self.app = nil
    collectgarbage()
end

return Host
