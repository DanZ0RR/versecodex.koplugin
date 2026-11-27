-- Verse Codex: an offline catalog of Star Citizen ships, vehicles, weapons, armor and components
-- for the Xteink X4 Pro (XTOS Licorice mini-app, API 2.x, 480x800 portrait, touch + side keys).
-- Design language: .claude/skills/inkapp-eink-ui/SKILL.md
--
-- Data (built on a computer by tools/build_data.py, read with ctx.package:read, whole files):
--   cats.tsv          C<TAB>key<TAB>label<TAB>count | G<TAB>key<TAB>group<TAB>count | M<TAB>name<TAB>value
--   i_<key>.tsv       id, name, sub, group, detail shard, picture shard ('' = none), badge, stat
--   d_<key>_<n>.tsv   "\n"-led lines: id<TAB>field<TAB>field...  A field is
--                       @text / @*text   a tag pill (outlined / solid)
--                       !Label=Value=Unit  a hero number (up to 3)
--                       ^peers             what the bars compare against
--                       %Label=Value=0..1000  a comparison bar
--                       #Heading, Label=Value, ~paragraph ("\n" written as "\\n")
--   m_<key>_<n>.tsv   "\n"-led lines: id<TAB>base64 of a 1-bit PNG (pencil-sketch picture)
-- Saved entries live in the app's own storage as fav.txt ("key<TAB>id<TAB>name<TAB>sub" lines).
--
-- Every ctx.* call is a method (colon) call wrapped in pcall. Colours: 0 = white, 15 = black.
-- Nothing large is filled black (e-ink ghosting); the host draws at most ~1024 commands a frame.

-- integer division without the // operator, so the same file also runs on LuaJIT (KOReader)
local function idiv(a, b) return math.floor(a / b) end

local W, H = 480, 800
local M = 20                    -- side margin
local CW = W - 2 * M            -- content width
local RULE_Y = 64               -- the thick rule under the header
local PAGER_Y = 704             -- Prev / Next pills
local FOOT_Y = 756              -- footer rule; hint text below it
local ROW_H = 64
local LIST_TOP = 124
local ROWS = idiv((PAGER_Y - 8 - LIST_TOP), ROW_H)
local BODY_TOP = 92             -- detail content starts here (under the page segments)
local BODY_BOTTOM = PAGER_Y - 8
local SEARCH_MAX = 150
local BLACK, WHITE = 15, 0

local cats, cat_by_key, groups_of, meta = {}, {}, {}, {}
local guide_cat = nil
local favs = {}
local screen = 'home'           -- home | list | groups | detail | about
local status = nil
local stack = {}

local list = { title = '', src = nil, offs = nil, items = nil, n = 0, top = 1, key = nil, group = nil, kind = 'cat', query = nil }
local gsel = { rows = {}, top = 1 }
local det = { blocks = {}, pages = {}, page = 1, key = nil, id = nil, title = '', sub = '', cat = '', img = nil }
local feat = { rows = {}, pick = 1, img = nil, row = nil, heroes = nil }

------------------------------------------------------------------ helpers

local fonts = {}
local function font(name)
  if fonts[name] ~= nil then return fonts[name] or nil end
  local f = nil
  if type(name) == 'number' then
    local ok, r = pcall(function() return ctx.fonts:size(name, '0123456789.,k%-/') end)
    if not ok or not r then ok, r = pcall(function() return ctx.fonts:size(name) end) end
    f = ok and r or nil
    if not f then local ok2, l = pcall(function() return ctx.fonts.large end); f = ok2 and l or nil end
  else
    local ok, r = pcall(function() return ctx.fonts[name] end)
    f = ok and r or nil
  end
  fonts[name] = f or false
  return f
end
local function width(fname, s)
  local f = font(fname)
  local ok, w = pcall(function() return f:measure(s) end)
  return (ok and type(w) == 'number') and w or #s * 11
end
local function line_h(fname)
  local ok, h = pcall(function() return font(fname).line_height end)
  return (ok and tonumber(h)) or (fname == 'large' and 30 or fname == 'small' and 20 or 24)
end
local function drop_last(s) return (s:gsub('[%z\1-\127\192-\255][\128-\191]*$', '')) end
local function fit(s, fname, maxw)
  s = tostring(s or '')
  if width(fname, s) <= maxw then return s end
  while #s > 1 and width(fname, s .. '...') > maxw do s = drop_last(s) end
  return s .. '...'
end
-- word wrap on ASCII spaces (a "%s" pattern could match the 0xA0 byte inside UTF-8 letters)
local function wrap(s, fname, maxw)
  local out = {}
  for para in (tostring(s) .. '\n'):gmatch('([^\n]*)\n') do
    local line = ''
    for word in para:gmatch('[^ \t]+') do
      local cand = line == '' and word or (line .. ' ' .. word)
      if line ~= '' and width(fname, cand) > maxw then
        out[#out + 1] = line
        line = word
      else
        line = cand
      end
      while width(fname, line) > maxw and #line > 1 do
        local head = line
        while #head > 1 and width(fname, head) > maxw do head = drop_last(head) end
        out[#out + 1] = head
        line = line:sub(#head + 1)
      end
    end
    out[#out + 1] = line
  end
  return out
end
local function split(s, sep)
  local out, i = {}, 1
  while true do
    local j = s:find(sep, i, true)
    if not j then out[#out + 1] = s:sub(i); return out end
    out[#out + 1] = s:sub(i, j - 1)
    i = j + #sep
  end
end
local function lower(s) return (s:lower()) end

local function pkg_read_raw(name)
  local ok, s = pcall(function() return ctx.package:read(name) end)
  if ok and type(s) == 'string' then return s end
  ok, s = pcall(function() return ctx.data:read_text(name) end)
  return (ok and type(s) == 'string') and s or nil
end
local function store_read(name)
  local ok, s = pcall(function() return ctx.storage:read(name) end)
  return (ok and type(s) == 'string') and s or nil
end
-- catalog files downloaded by the updater: data file name -> the storage file holding the newer copy
local override, override_sha, override_stamp, override_gen = {}, {}, nil, nil
local function pkg_read(name)
  local st = override[name]
  if st then
    local s = store_read(st)
    if s then return s end
  end
  return pkg_read_raw(name)
end
local function store_write(name, s) pcall(function() ctx.storage:write(name, s) end) end
local function gc() pcall(function() ctx:gc() end) end
local function refresh() pcall(function() ctx:invalidate() end) end
-- a host that can close the app itself (the KOReader plugin) gets a "<" on the home header
local function can_quit()
  local ok, f = pcall(function() return ctx.host_quit end)
  return ok and type(f) == 'function'
end
local function now_day()
  local ok, t = pcall(function() return ctx.clock:now() end)
  local sec = ok and type(t) == 'table' and tonumber(t.local_sec or t.epoch_sec) or 0
  return idiv(sec, 86400)
end

------------------------------------------------------------------ data

local function load_cats()
  cats, cat_by_key, groups_of, meta, guide_cat = {}, {}, {}, {}, nil
  local s = pkg_read('cats.tsv')
  if not s then status = 'Catalog data missing'; return end
  for line in s:gmatch('[^\n]+') do
    local f = split(line, '\t')
    if f[1] == 'C' then
      local c = { key = f[2], label = f[3], count = tonumber(f[4]) or 0 }
      -- the Guide (keybinds, how things work) has its own tab instead of a tile on the grid
      if c.key == 'guide' then guide_cat = c else cats[#cats + 1] = c end
      cat_by_key[c.key] = c
      groups_of[c.key] = {}
    elseif f[1] == 'G' and groups_of[f[2]] then
      local gr = groups_of[f[2]]
      gr[#gr + 1] = { name = f[3], count = tonumber(f[4]) or 0 }
    elseif f[1] == 'M' then
      meta[f[2]] = f[3]
    end
  end
end

local function row_from(key, line)
  local f = split(line, '\t')
  return { key = key, id = f[1], name = f[2] or '?', sub = f[3] or '', group = f[4] or '', shard = f[5] or '0',
           img = f[6] or '', badge = f[7] or '', stat = f[8] or '' }
end
local function parse_row(key, s, off)
  local e = s:find('\n', off, true) or (#s + 1)
  return row_from(key, s:sub(off, e - 1))
end
local function line_offsets(s)
  local offs, i = {}, 1
  while i <= #s do
    offs[#offs + 1] = i
    local e = s:find('\n', i, true)
    if not e then break end
    i = e + 1
  end
  return offs
end
local function list_row(i)
  if list.items then return list.items[i] end
  local off = list.offs and list.offs[i]
  return off and parse_row(list.key, list.src, off) or nil
end

-- "\n"-led shard file: the text after "\n<id>\t" up to the line's end. Not cached: the heap is small.
local function shard_line(file, id)
  local s = pkg_read(file)
  if not s then return nil end
  local a = s:find('\n' .. id .. '\t', 1, true)
  if not a then return nil end
  local b = s:find('\n', a + 1, true) or (#s + 1)
  return s:sub(a + #id + 2, b - 1)
end

local function release(img)
  if img then pcall(function() img:release() end) end
end
local function load_picture(key, id, shard)
  if not shard or shard == '' then return nil end
  local b64 = shard_line('m_' .. key .. '_' .. shard .. '.tsv', id)
  gc()
  if not b64 then return nil end
  local ok, bytes = pcall(function() return ctx.base64:decode(b64) end)
  b64 = nil
  if not ok or type(bytes) ~= 'string' then return nil end
  local ok2, img = pcall(function() return ctx.image:decode(bytes) end)
  bytes = nil
  gc()
  return ok2 and img or nil
end
local function img_size(img)
  local ok, w, h = pcall(function() return img.width, img.height end)
  if ok and tonumber(w) and tonumber(h) then return tonumber(w), tonumber(h) end
  return 0, 0
end

local function load_favs()
  favs = {}
  for line in (store_read('fav.txt') or ''):gmatch('[^\n]+') do
    local f = split(line, '\t')
    if #f >= 2 then favs[#favs + 1] = { key = f[1], id = f[2], name = f[3] or '?', sub = f[4] or '' } end
  end
end
local function save_favs()
  local out = {}
  for _k, v in ipairs(favs) do out[#out + 1] = table.concat({ v.key, v.id, v.name, v.sub }, '\t') end
  store_write('fav.txt', table.concat(out, '\n') .. '\n')
end
local function fav_index(key, name)
  for k, v in ipairs(favs) do if v.key == key and v.name == name then return k end end
  return nil
end

------------------------------------------------------------------ drawing kit

local function text(g, x, y, s, fname, color)
  g:text(x, y, s, { font = font(fname), color = color or BLACK })
end
local function bold(g, x, y, s, fname, color)  -- the system fonts have one weight: draw twice
  text(g, x, y, s, fname, color)
  text(g, x + 1, y, s, fname, color)
end
local function text_r(g, xr, y, s, fname) text(g, xr - width(fname, s), y, s, fname) end
local function text_c(g, xc, y, s, fname, color) text(g, xc - idiv(width(fname, s), 2), y, s, fname, color) end
local function bold_r(g, xr, y, s, fname) bold(g, xr - width(fname, s) - 1, y, s, fname) end

local function rrect(g, x, y, w, h, r, opts)
  opts = opts or {}
  g:rect(x, y, w, h, { radius = r, line_width = opts.lw or 2, fill = opts.fill or false })
end
local function hrule(g, x, y, w, t) g:rect(x, y, w, t or 1, { fill = true }) end
local function dashed(g, x, y, w)
  local i = 0
  while i < w do
    g:line(x + i, y, x + math.min(i + 9, w), y)
    i = i + 15
  end
end
-- a pill: solid = black with white text; returns its width
local function pill(g, x, y, s, solid, fname, h)
  fname = fname or 'small'
  h = h or 30
  local w = width(fname, s) + 24
  if solid then
    rrect(g, x, y, w, h, idiv(h, 2), { fill = true })
    bold(g, x + 12, y + idiv((h - line_h(fname)), 2), s, fname, WHITE)
  else
    rrect(g, x, y, w, h, idiv(h, 2), { lw = 2 })
    text(g, x + 12, y + idiv((h - line_h(fname)), 2), s, fname)
  end
  return w
end
local function pill_w(s, fname) return width(fname or 'small', s) + 24 end
-- a progress bar: outlined pill filled to ratio 0..1
local function bar(g, x, y, w, h, ratio)
  rrect(g, x, y, w, h, idiv(h, 2), { lw = 2 })
  local fw = math.floor((w - 4) * math.max(0, math.min(1, ratio)))
  if fw >= h - 4 then rrect(g, x + 2, y + 2, fw, h - 4, idiv((h - 4), 2), { fill = true }) end
end
local function chevron_left(g, x, y, s)
  g:polyline({ x + s, y, x, y + s, x + s, y + 2 * s })
  g:polyline({ x + s + 1, y, x + 1, y + s, x + s + 1, y + 2 * s })
end
local function chevron_right(g, x, y, s)
  g:polyline({ x, y, x + s, y + s, x, y + 2 * s })
  g:polyline({ x + 1, y, x + s + 1, y + s, x + 1, y + 2 * s })
end
local function star(g, cx, cy, r, filled)
  local pts = {}
  for k = 0, 9 do
    local a = -math.pi / 2 + k * math.pi / 5
    local rr = (k % 2 == 0) and r or r * 0.45
    pts[#pts + 1] = math.floor(cx + rr * math.cos(a) + 0.5)
    pts[#pts + 1] = math.floor(cy + rr * math.sin(a) + 0.5)
  end
  if filled then g:polygon(pts, { fill = true }) else
    pts[#pts + 1] = pts[1]; pts[#pts + 1] = pts[2]
    g:polyline(pts)
  end
end

-- category icons, drawn in a 36x36 box at (x, y)
local ICONS = {
  ships = function(g, x, y)
    g:polygon({ x + 18, y + 1, x + 30, y + 30, x + 18, y + 23, x + 6, y + 30 }, { fill = true })
    g:line(x + 1, y + 34, x + 10, y + 34); g:line(x + 26, y + 34, x + 35, y + 34)
  end,
  ground = function(g, x, y)
    g:rect(x + 2, y + 12, 32, 13, { radius = 4, line_width = 3 })
    g:polygon({ x + 9, y + 12, x + 13, y + 4, x + 25, y + 4, x + 29, y + 12 }, {})
    g:circle(x + 9, y + 28, 5, { fill = true }); g:circle(x + 27, y + 28, 5, { fill = true })
  end,
  shipwpn = function(g, x, y)
    g:circle(x + 18, y + 18, 13, { line_width = 3 })
    g:circle(x + 18, y + 18, 3, { fill = true })
    g:line(x + 18, y + 0, x + 18, y + 9); g:line(x + 18, y + 27, x + 18, y + 36)
    g:line(x + 0, y + 18, x + 9, y + 18); g:line(x + 27, y + 18, x + 36, y + 18)
  end,
  missiles = function(g, x, y)
    g:polygon({ x + 4, y + 32, x + 26, y + 10, x + 33, y + 3, x + 30, y + 13, x + 8, y + 35 }, { fill = true })
    g:polygon({ x + 4, y + 22, x + 12, y + 24, x + 2, y + 34 }, { fill = true })
    g:polygon({ x + 14, y + 32, x + 12, y + 24, x + 2, y + 34 }, { fill = true })
  end,
  comps = function(g, x, y)
    g:rect(x + 8, y + 8, 20, 20, { radius = 3, line_width = 3 })
    g:rect(x + 14, y + 14, 8, 8, { fill = true })
    for k = 0, 2 do
      local o = 11 + k * 7
      g:line(x + o, y + 1, x + o, y + 7); g:line(x + o, y + 29, x + o, y + 35)
      g:line(x + 1, y + o, x + 7, y + o); g:line(x + 29, y + o, x + 35, y + o)
    end
  end,
  mining = function(g, x, y)
    g:polygon({ x + 8, y + 4, x + 28, y + 4, x + 35, y + 14, x + 18, y + 34, x + 1, y + 14 }, {})
    g:line(x + 1, y + 14, x + 35, y + 14)
    g:polyline({ x + 8, y + 4, x + 13, y + 14, x + 18, y + 34, x + 23, y + 14, x + 28, y + 4 })
  end,
  fpswpn = function(g, x, y)
    g:polygon({ x + 1, y + 8, x + 35, y + 8, x + 35, y + 16, x + 17, y + 16, x + 13, y + 33, x + 4, y + 33, x + 7, y + 16, x + 1, y + 16 }, { fill = true })
    g:rect(x + 16, y + 16, 6, 7, { line_width = 2 })
  end,
  armor = function(g, x, y)
    g:polygon({ x + 18, y + 1, x + 33, y + 7, x + 31, y + 23, x + 18, y + 35, x + 5, y + 23, x + 3, y + 7 }, {})
    g:polygon({ x + 9, y + 12, x + 27, y + 12, x + 24, y + 19, x + 12, y + 19 }, { fill = true })
  end,
  attach = function(g, x, y)
    g:rect(x + 6, y + 12, 24, 12, { radius = 5, line_width = 3 })
    g:circle(x + 5, y + 18, 5, { line_width = 2 }); g:circle(x + 31, y + 18, 5, { line_width = 2 })
    g:line(x + 12, y + 6, x + 12, y + 12); g:line(x + 24, y + 6, x + 24, y + 12)
  end,
}
local TAB_ICONS = {
  guide = function(g, x, y)   -- a keyboard
    g:rect(x, y + 5, 30, 20, { radius = 4, line_width = 3 })
    for i = 0, 3 do g:rect(x + 5 + i * 6, y + 10, 3, 3, { fill = true }) end
    g:rect(x + 8, y + 17, 14, 3, { fill = true })
  end,
  home = function(g, x, y)
    g:polygon({ x + 2, y + 14, x + 14, y + 3, x + 26, y + 14 }, { fill = true })
    g:rect(x + 6, y + 14, 16, 12, { line_width = 3 })
  end,
  search = function(g, x, y)
    g:circle(x + 11, y + 11, 8, { line_width = 3 })
    g:line(x + 17, y + 17, x + 26, y + 26); g:line(x + 18, y + 17, x + 27, y + 26)
  end,
  saved = function(g, x, y) star(g, x + 14, y + 14, 13, false) end,
  about = function(g, x, y)
    g:circle(x + 14, y + 14, 12, { line_width = 3 })
    g:rect(x + 13, y + 12, 3, 9, { fill = true }); g:rect(x + 13, y + 7, 3, 3, { fill = true })
  end,
}

-- the header: "< Title" (or a plain title on home) and a right-hand note, then a thick rule
local function header(g, title, right, back)
  local x = M
  if back then chevron_left(g, M, 22, 10); x = M + 22 end
  bold(g, x, 18, fit(title, 'large', CW - (x - M) - (right and (width('small', right) + 16) or 0)), 'large')
  if right then text_r(g, W - M, 26, right, 'small') end
  hrule(g, M, RULE_Y, CW, 3)
end
local function footer(g, hint)
  hrule(g, 0, FOOT_Y, W, 2)
  if hint then text_c(g, idiv(W, 2), FOOT_Y + 14, fit(hint, 'small', CW), 'small') end
end
local function pager(g, cur, total)
  local pw, ph = 128, 44
  local prev_on, next_on = cur > 1, cur < total
  rrect(g, M, PAGER_Y, pw, ph, idiv(ph, 2), { lw = prev_on and 2 or 1 })
  chevron_left(g, M + 22, PAGER_Y + 14, 8)
  text(g, M + 44, PAGER_Y + 10, 'Prev', 'medium')
  rrect(g, W - M - pw, PAGER_Y, pw, ph, idiv(ph, 2), { lw = next_on and 2 or 1 })
  text(g, W - M - pw + 26, PAGER_Y + 10, 'Next', 'medium')
  chevron_right(g, W - M - 30, PAGER_Y + 14, 8)
  text_c(g, idiv(W, 2), PAGER_Y + 10, cur .. ' / ' .. total, 'medium')
end
local function in_box(x, y, bx, by, bw, bh) return x >= bx and x < bx + bw and y >= by and y < by + bh end
local function pager_hit(x, y)
  if y < PAGER_Y - 6 or y > PAGER_Y + 50 then return nil end
  if x < M + 140 then return -1 elseif x > W - M - 140 then return 1 end
  return nil
end

------------------------------------------------------------------ navigation

local function go(to)
  stack[#stack + 1] = screen
  screen = to
  status = nil
end
local function back()
  status = nil
  if #stack == 0 then screen = 'home'; return false end
  screen = table.remove(stack)
  return true
end

local function apply_group()
  if not list.src then return end
  local all = line_offsets(list.src)
  if list.group then
    local out = {}
    for _k, off in ipairs(all) do
      local e = list.src:find('\n', off, true) or (#list.src + 1)
      local grp = list.src:sub(off, e - 1):match('^[^\t]*\t[^\t]*\t[^\t]*\t([^\t]*)')
      if grp == list.group then out[#out + 1] = off end
    end
    all = out
  end
  list.offs, list.n = all, #all
end
local function set_items(items) list.src, list.offs, list.items, list.n = nil, nil, items, #items end

local function leave_home()
  release(feat.img); feat.img = nil
  gc()
end

local function open_cat(c)
  leave_home()
  list.src, list.offs, list.items = nil, nil, nil
  gc()
  list.src = pkg_read('i_' .. c.key .. '.tsv') or ''
  list.kind, list.key, list.group, list.top, list.query = 'cat', c.key, nil, 1, nil
  list.title = c.label
  apply_group()
  go('list')
end

local function saved_items()
  local items = {}
  for _k, v in ipairs(favs) do items[#items + 1] = { key = v.key, id = v.id, name = v.name, sub = v.sub, group = '', fav = true, badge = '', stat = '' } end
  table.sort(items, function(a, b) return lower(a.name) < lower(b.name) end)
  for _k, it in ipairs(items) do it.stat = cat_by_key[it.key] and cat_by_key[it.key].label or '' end
  return items
end
local function open_saved()
  leave_home()
  set_items(saved_items())
  list.kind, list.key, list.group, list.top, list.query = 'saved', nil, nil, 1, nil
  list.title = 'Saved'
  go('list')
end
local function refresh_saved()
  if screen ~= 'list' or list.kind ~= 'saved' then return end
  set_items(saved_items())
  if list.top > list.n then list.top = math.max(1, list.top - ROWS) end
end

local function search(q)
  q = lower((q or ''):gsub('^%s+', ''):gsub('%s+$', ''))
  if q == '' then return end
  leave_home()
  local found, more = {}, false
  list.src, list.offs, list.items = nil, nil, nil
  local where = {}
  for _k, c in ipairs(cats) do where[#where + 1] = c end
  if guide_cat then where[#where + 1] = guide_cat end
  for _k, c in ipairs(where) do
    local s = pkg_read('i_' .. c.key .. '.tsv') or ''
    for line in s:gmatch('[^\n]+') do
      local name, sub = line:match('^[^\t]*\t([^\t]*)\t([^\t]*)')
      if name and (lower(name):find(q, 1, true) or lower(sub):find(q, 1, true)) then
        if #found < SEARCH_MAX then
          local r = row_from(c.key, line)
          r.own_sub = r.sub
          r.sub = c.label .. ' · ' .. r.sub
          found[#found + 1] = r
        else
          more = true
        end
      end
    end
    s = nil
    gc()
  end
  set_items(found)
  list.kind, list.key, list.group, list.top, list.query = 'search', nil, nil, 1, q
  list.title = 'Search'
  if screen == 'list' and list.kind == 'search' then status = nil else go('list') end
  if #found == 0 then status = 'Nothing found for "' .. q .. '"'
  elseif more then status = 'First ' .. SEARCH_MAX .. ' matches shown' end
end
local function ask_search()
  local ok = pcall(function()
    ctx.input:text({ title = 'Search ships, items and keys', text = '' }, function(_c, t)
      search(t)
      refresh()
    end)
  end)
  if not ok then status = 'Keyboard not available' end
end

local function find_saved(v)
  local s = pkg_read('i_' .. v.key .. '.tsv') or ''
  local fallback = nil
  for _k, off in ipairs(line_offsets(s)) do
    local r = parse_row(v.key, s, off)
    if r.name == v.name then
      if r.sub == v.sub then return r end
      fallback = fallback or r
    end
  end
  return fallback
end

------------------------------------------------------------------ detail layout

-- a keybind: "&Label=mode|Cap+Cap,mode|Cap=description" (mode: '', 'Hold', 'Double-tap', ...)
local CAP_H = 28
local function cap_w(t) return width('small', t) + 18 end
local function alt_w(a)
  local w = (a.mode ~= '') and (width('small', a.mode) + 8) or 0
  for j, c in ipairs(a.caps) do w = w + cap_w(c) + ((j > 1) and 18 or 0) end
  return w
end
local function key_block(s)
  local f = split(s, '=')
  local label, desc = f[1] or '', f[3] or ''
  local alts = {}
  for _k, alt in ipairs(split(f[2] or '', ',')) do
    local bar = alt:find('|', 1, true)
    alts[#alts + 1] = { mode = bar and alt:sub(1, bar - 1) or '', caps = split(bar and alt:sub(bar + 1) or alt, '+') }
  end
  -- alternatives packed in rows ("or" between them)
  local rows, row, rw = {}, {}, 0
  local orw = width('small', 'or') + 16
  for _k, a in ipairs(alts) do
    local w = alt_w(a)
    if #row > 0 and rw + orw + w > CW then rows[#rows + 1] = { alts = row, w = rw }; row, rw = {}, 0 end
    if #row > 0 then rw = rw + orw end
    row[#row + 1] = a
    rw = rw + w
  end
  if #row > 0 then rows[#rows + 1] = { alts = row, w = rw } end
  local b = { k = 'key', rows = rows }
  if #rows == 1 and width('small', label) + 16 + rows[1].w <= CW then
    b.lines, b.inline, b.h = { label }, true, 38
  else
    b.lines, b.inline = wrap(label, 'small', CW), false
    b.h = 8 + #b.lines * 24 + #rows * 34 + 4
  end
  b.desc = (desc ~= '') and wrap(desc, 'small', CW - 12) or {}
  b.h = b.h + #b.desc * 22 + 6
  return b
end
local function draw_alts(g, x, y, alts)
  for i, a in ipairs(alts) do
    if i > 1 then text(g, x + 8, y + 4, 'or', 'small'); x = x + width('small', 'or') + 16 end
    if a.mode ~= '' then text(g, x, y + 4, a.mode, 'small'); x = x + width('small', a.mode) + 8 end
    for j, c in ipairs(a.caps) do
      if j > 1 then text(g, x + 4, y + 4, '+', 'small'); x = x + 18 end
      local w = cap_w(c)
      rrect(g, x, y, w, CAP_H, 6, { lw = 2 })
      bold(g, x + 9, y + 4, c, 'small')
      x = x + w
    end
  end
end

-- blocks: { k = kind, h = height, ... }; pages: lists of block indexes
local function detail_blocks(raw, title, sub, img)
  local blocks = {}
  local function add(b) blocks[#blocks + 1] = b end
  if img then
    local w, h = img_size(img)
    if w > 0 then add({ k = 'img', h = h + 14, w = w, ih = h }) end
  end
  local tl = wrap(title, 'large', CW)
  add({ k = 'title', lines = tl, h = #tl * 32 + 2 })
  if sub ~= '' then add({ k = 'sub', t = sub, h = 28 }) end
  local tags, heroes, bars, peers, rest = {}, {}, {}, nil, {}
  for _k, field in ipairs(split(raw, '\t')) do
    local c = field:sub(1, 1)
    if c == '@' then
      local solid = field:sub(2, 2) == '*'
      tags[#tags + 1] = { t = field:sub(solid and 3 or 2), solid = solid }
    elseif c == '!' then
      local f = split(field:sub(2), '=')
      heroes[#heroes + 1] = { l = f[1], v = f[2] or '', u = f[3] or '' }
    elseif c == '%' then
      local f = split(field:sub(2), '=')
      bars[#bars + 1] = { l = f[1], v = f[2] or '', r = (tonumber(f[3]) or 0) / 1000 }
    elseif c == '^' then
      peers = field:sub(2)
    else
      rest[#rest + 1] = field
    end
  end
  if #tags > 0 then
    -- lay the pills out in rows
    local rows, x, row = {}, 0, {}
    for _k, t in ipairs(tags) do
      local w = pill_w(t.t)
      if x > 0 and x + w > CW then rows[#rows + 1] = row; row = {}; x = 0 end
      row[#row + 1] = t
      x = x + w + 8
    end
    rows[#rows + 1] = row
    add({ k = 'tags', rows = rows, h = #rows * 38 + 6 })
  end
  if #heroes > 0 then add({ k = 'heroes', list = heroes, h = 96 }) end
  if #bars > 0 then
    add({ k = 'peers', t = 'Compared with ' .. (peers or 'similar items'), h = 34 })
    for _k, b in ipairs(bars) do add({ k = 'bar', l = b.l, v = b.v, r = b.r, h = 50 }) end
  end
  for _k, field in ipairs(rest) do
    local c = field:sub(1, 1)
    if c == '#' then
      add({ k = 'head', t = field:sub(2), h = 48, brk = true })
    elseif c == '~' then
      local t = field:sub(2):gsub('\\n', '\n')
      for _j, l in ipairs(wrap(t, 'small', CW)) do add({ k = 'p', t = l, h = 25 }) end
      add({ k = 'gap', h = 8 })
    elseif c == '&' then
      add(key_block(field:sub(2)))
    else
      local eq = field:find('=', 1, true)
      if eq then
        local label, value = field:sub(1, eq - 1), field:sub(eq + 1)
        local lw = width('small', label) + 20
        local vl = wrap(value, 'medium', math.max(140, CW - lw))
        add({ k = 'kv', l = label, vl = vl, h = 18 + #vl * 26 })
      end
    end
  end
  return blocks
end

local function paginate(blocks)
  local pages, cur, y = {}, {}, 0
  local room = BODY_BOTTOM - BODY_TOP
  for i, b in ipairs(blocks) do
    -- a heading never ends a page: it starts the next one if fewer than two rows fit under it
    local need = b.h + ((b.k == 'head') and 70 or 0)
    if #cur > 0 and y + need > room then
      pages[#pages + 1] = cur
      cur, y = {}, 0
    end
    cur[#cur + 1] = i
    y = y + b.h
  end
  if #cur > 0 then pages[#pages + 1] = cur end
  return pages
end

local function open_entry(r)
  if r.fav then
    r = find_saved(r)
    if not r then status = 'This entry is no longer in the catalog'; return end
  end
  leave_home()
  release(det.img); det.img = nil
  gc()
  local raw = shard_line('d_' .. r.key .. '_' .. r.shard .. '.tsv', r.id)
  gc()
  if not raw then status = 'Entry not found'; return end
  det.key, det.id, det.title = r.key, r.id, r.name
  det.sub = r.own_sub or r.sub
  det.cat = cat_by_key[r.key] and cat_by_key[r.key].label or ''
  det.img = load_picture(r.key, r.id, r.img)
  det.blocks = detail_blocks(raw, det.title, det.sub, det.img)
  det.pages = paginate(det.blocks)
  det.page = 1
  go('detail')
end

------------------------------------------------------------------ home

local function load_featured()
  -- ships with a picture, one featured a day (Another picks the next)
  if #feat.rows == 0 then
    local s = pkg_read('i_ships.tsv') or ''
    for line in s:gmatch('[^\n]+') do
      local r = row_from('ships', line)
      if r.img ~= '' then feat.rows[#feat.rows + 1] = line end
    end
    if #feat.rows > 0 then feat.pick = now_day() % #feat.rows + 1 end
  end
  if #feat.rows == 0 then return end
  feat.row = row_from('ships', feat.rows[feat.pick])
  release(feat.img); feat.img = nil
  feat.img = load_picture('ships', feat.row.id, feat.row.img)
  feat.heroes = {}
  local raw = shard_line('d_ships_' .. feat.row.shard .. '.tsv', feat.row.id) or ''
  for field in raw:gmatch('[^\t]+') do
    if field:sub(1, 1) == '!' then
      local f = split(field:sub(2), '=')
      feat.heroes[#feat.heroes + 1] = f[1] .. ' ' .. (f[2] or '') .. ((f[3] or '') ~= '' and (' ' .. f[3]) or '')
    end
  end
  gc()
end

local FEAT_Y, FEAT_H = 106, 292
local GRID_Y, TILE_H, GAP = 412, 96, 10
local TAB_Y = 722
local function tile_rect(k)
  local tw = idiv((CW - 2 * GAP), 3)
  local col, row = (k - 1) % 3, idiv((k - 1), 3)
  return M + col * (tw + GAP), GRID_Y + row * (TILE_H + GAP), tw, TILE_H
end
local TABS = { { 'home', 'Home' }, { 'search', 'Search' }, { 'guide', 'Guide' }, { 'saved', 'Saved' }, { 'about', 'About' } }

local function draw_tabs(g, active)
  hrule(g, 0, TAB_Y, W, 2)
  local tw = idiv(W, #TABS)
  for k, t in ipairs(TABS) do
    local cx = (k - 1) * tw + idiv(tw, 2)
    TAB_ICONS[t[1]](g, cx - 14, TAB_Y + 10)
    if t[1] == active then
      bold(g, cx - idiv(width('small', t[2]), 2), TAB_Y + 44, t[2], 'small')
      g:rect(cx - 18, TAB_Y + 68, 36, 4, { fill = true, radius = 2 })
    else
      text_c(g, cx, TAB_Y + 44, t[2], 'small')
    end
  end
end

-- tile labels: whole words, or a word hyphenated where it reads well when the device font is wide
local HYPHENS = { Components = { 'Compo-', 'nents' }, Attachments = { 'Attach-', 'ments' },
                  Personal = { 'Perso-', 'nal' }, vehicles = { 'vehi-', 'cles' }, weapons = { 'wea-', 'pons' },
                  salvage = { 'sal-', 'vage' }, Missiles = { 'Mis-', 'siles' } }
local function tile_lines(label, maxw)
  local words = {}
  for wd in label:gmatch('[^ ]+') do
    local h = HYPHENS[wd]
    if h and width('small', wd) + 1 > maxw then
      words[#words + 1] = { h[1], glue = true }
      words[#words + 1] = { h[2] }
    else
      words[#words + 1] = { wd }
    end
  end
  local lines, cur, prev_glue = {}, nil, false
  for _k, wd in ipairs(words) do
    local cand = cur and (cur .. (prev_glue and '' or ' ') .. wd[1]) or wd[1]
    if cur and width('small', cand) + 1 > maxw then
      lines[#lines + 1] = cur
      cur = wd[1]
    else
      cur = cand
    end
    prev_glue = wd.glue or false
  end
  if cur then lines[#lines + 1] = cur end
  return lines
end

local function draw_home(g)
  local tx = M
  if can_quit() then chevron_left(g, M, 22, 10); tx = M + 22 end
  bold(g, tx, 16, 'VERSE CODEX', 'large')
  text_r(g, W - M, 24, meta.game and ('Alpha ' .. meta.game) or '', 'small')
  hrule(g, M, RULE_Y - 8, CW, 3)
  -- featured ship
  bold(g, M, 72, 'Ship of the day', 'small')
  if #feat.rows > 1 then text_r(g, W - M - 16, 72, 'Another', 'small'); chevron_right(g, W - M - 8, 76, 6) end
  rrect(g, M, FEAT_Y, CW, FEAT_H, 14, { lw = 2 })
  if feat.row then
    local iy = FEAT_Y + 10
    if feat.img then
      local w, h = img_size(feat.img)
      local sw, sh = math.min(w, CW - 24), 0
      sh = idiv(h * sw, math.max(1, w))
      if sh > 170 then sh = 170; sw = idiv(w * sh, math.max(1, h)) end
      g:image(feat.img, M + idiv((CW - sw), 2), iy, { w = sw, h = sh })
      iy = iy + sh + 8
    end
    bold(g, M + 18, iy, fit(feat.row.name, 'large', CW - 36), 'large')
    text(g, M + 18, iy + 34, fit(feat.row.sub, 'small', CW - 36), 'small')
    if feat.heroes and #feat.heroes > 0 then
      text(g, M + 18, iy + 60, fit(table.concat(feat.heroes, '  ·  '), 'small', CW - 36), 'small')
    end
  else
    text(g, M + 18, FEAT_Y + 20, 'No pictures in this build', 'small')
  end
  -- categories
  for k, c in ipairs(cats) do
    if k > 9 then break end
    local x, y, w, h = tile_rect(k)
    rrect(g, x, y, w, h, 12, { lw = 2 })
    local ll = tile_lines(c.label, w - 20)
    local nl = math.min(2, #ll)
    -- one-line labels leave room for the icon lower down; two-line labels push it up
    if ICONS[c.key] then ICONS[c.key](g, x + 12, y + (nl == 2 and 8 or 14)) end
    text_r(g, x + w - 12, y + 12, tostring(c.count), 'small')
    for j = 1, nl do
      bold(g, x + 12, y + h - 8 - (nl - j + 1) * 21, fit(ll[j], 'small', w - 20), 'small')
    end
  end
  if status then text(g, M, TAB_Y - 26, fit(status, 'small', CW), 'small') end
  draw_tabs(g, 'home')
end

------------------------------------------------------------------ list screens

local function page_of(top, n) return idiv((top - 1), ROWS) + 1, math.max(1, idiv((n + ROWS - 1), ROWS)) end

local function draw_list(g)
  local right = tostring(list.n)
  header(g, list.title, right, true)
  -- chips: the current filter (solid) and the action (outlined)
  local cx = M
  if list.kind == 'cat' then
    cx = cx + pill(g, cx, 78, list.group or ('All ' .. (cat_by_key[list.key] and cat_by_key[list.key].label:lower() or '')), true) + 10
    if #(groups_of[list.key] or {}) > 1 then
      local w = pill(g, cx, 78, 'Filter      ', false)
      chevron_right(g, cx + w - 22, 86, 6)
    end
  elseif list.kind == 'search' then
    cx = cx + pill(g, cx, 78, '"' .. fit(list.query or '', 'small', 220) .. '"', true) + 10
    pill(g, cx, 78, 'New search', false)
  else
    pill(g, cx, 78, 'Saved entries', true)
  end
  for i = 0, ROWS - 1 do
    local r = list_row(list.top + i)
    if not r then break end
    local y = LIST_TOP + i * ROW_H
    local right_w = 0
    if r.badge ~= '' then
      right_w = pill_w(r.badge) + 8
      pill(g, W - M - pill_w(r.badge), y + 6, r.badge, false, 'small', 26)
    end
    bold(g, M, y + 6, fit(r.name, 'medium', CW - right_w - 6), 'medium')
    local stat_w = r.stat ~= '' and (width('small', r.stat) + 12) or 0
    text(g, M, y + 36, fit(r.sub, 'small', CW - stat_w), 'small')
    if r.stat ~= '' then bold_r(g, W - M, y + 36, r.stat, 'small') end
    hrule(g, M, y + ROW_H - 2, CW, 1)
  end
  if list.n == 0 and not status then
    text(g, M, LIST_TOP + 16, list.kind == 'saved' and 'Nothing saved yet.' or 'Nothing here.', 'medium')
    if list.kind == 'saved' then text(g, M, LIST_TOP + 48, 'Open an entry and tap the star to keep it here.', 'small') end
  end
  if status then text(g, M, PAGER_Y - 30, fit(status, 'small', CW), 'small') end
  local p, n = page_of(list.top, list.n)
  pager(g, p, n)
  footer(g, list.kind == 'search' and 'Tap a result to open it' or 'Tap an entry · swipe to turn pages')
end

local function draw_groups(g)
  header(g, 'Filter', cat_by_key[list.key] and cat_by_key[list.key].label or '', true)
  for i = 0, ROWS - 1 do
    local r = gsel.rows[gsel.top + i]
    if not r then break end
    local y = LIST_TOP - 40 + i * ROW_H
    local on = (r.name == list.group) or (r.all and not list.group)
    g:circle(M + 12, y + idiv(ROW_H, 2), 11, { line_width = 2 })
    if on then g:circle(M + 12, y + idiv(ROW_H, 2), 6, { fill = true }) end
    local label = fit(r.label, 'medium', CW - 120)
    if on then bold(g, M + 36, y + 20, label, 'medium') else text(g, M + 36, y + 20, label, 'medium') end
    text_r(g, W - M, y + 22, tostring(r.count), 'small')
    hrule(g, M, y + ROW_H - 2, CW, 1)
  end
  local p, n = page_of(gsel.top, #gsel.rows)
  pager(g, p, n)
  footer(g, 'Pick a group to narrow the list')
end

------------------------------------------------------------------ detail screen

local function draw_block(g, b, y)
  if b.k == 'img' then
    g:image(det.img, M + idiv((CW - b.w), 2), y + 4)
  elseif b.k == 'title' then
    for j, l in ipairs(b.lines) do bold(g, M, y + (j - 1) * 32, l, 'large') end
  elseif b.k == 'sub' then
    text(g, M, y + 2, fit(b.t, 'small', CW), 'small')
  elseif b.k == 'tags' then
    for j, row in ipairs(b.rows) do
      local x = M
      for _i, t in ipairs(row) do x = x + pill(g, x, y + 4 + (j - 1) * 38, t.t, t.solid) + 8 end
    end
  elseif b.k == 'heroes' then
    local n = #b.list
    local cw = idiv(CW, n)
    hrule(g, M, y + 4, CW, 1)
    for j, hd in ipairs(b.list) do
      local x = M + (j - 1) * cw
      if j > 1 then g:line(x, y + 16, x, y + 82) end
      local tx = x + (j > 1 and 12 or 0)
      local big = 40
      local vw = width(big, hd.v)
      if vw > cw - 24 then big = 30; vw = width(big, hd.v) end
      bold(g, tx, y + 14, hd.v, big)
      if hd.u ~= '' then text(g, tx + vw + 5, y + 14 + line_h(big) - 22, fit(hd.u, 'small', cw - vw - 20), 'small') end
      text(g, tx, y + 64, fit(hd.l, 'small', cw - 14), 'small')
    end
    hrule(g, M, y + 92, CW, 1)
  elseif b.k == 'peers' then
    text(g, M, y + 8, fit(b.t, 'small', CW), 'small')
  elseif b.k == 'bar' then
    text(g, M, y + 2, b.l, 'small')
    bold_r(g, W - M, y, fit(b.v, 'medium', idiv(CW, 2)), 'medium')
    bar(g, M, y + 28, CW, 14, b.r)
  elseif b.k == 'head' then
    bold(g, M, y + 14, b.t, 'medium')
    hrule(g, M, y + 42, CW, 2)
  elseif b.k == 'kv' then
    text(g, M, y + 8, b.l, 'small')
    for j, v in ipairs(b.vl) do bold_r(g, W - M, y + 5 + (j - 1) * 26, v, 'medium') end
    dashed(g, M, y + b.h - 3, CW)
  elseif b.k == 'p' then
    text(g, M, y + 2, b.t, 'small')
  elseif b.k == 'key' then
    local dy
    if b.inline then
      text(g, M, y + 9, b.lines[1], 'small')
      draw_alts(g, W - M - b.rows[1].w, y + 5, b.rows[1].alts)
      dy = y + 38
    else
      for j, l in ipairs(b.lines) do text(g, M, y + 8 + (j - 1) * 24, l, 'small') end
      local ry = y + 8 + #b.lines * 24 + 2
      for j, r in ipairs(b.rows) do draw_alts(g, M, ry + (j - 1) * 34, r.alts) end
      dy = ry + #b.rows * 34 + 2
    end
    for j, l in ipairs(b.desc) do text(g, M + 12, dy + (j - 1) * 22, l, 'small') end
    dashed(g, M, y + b.h - 3, CW)
  end
end

local function draw_detail(g)
  local saved = fav_index(det.key, det.title) ~= nil
  header(g, det.cat, nil, true)
  star(g, W - M - 14, 34, 14, saved)
  -- page segments under the rule
  local n = #det.pages
  if n > 1 then
    local sw = idiv((CW - (n - 1) * 6), n)
    for k = 1, n do
      rrect(g, M + (k - 1) * (sw + 6), 74, sw, 8, 4, { fill = k <= det.page, lw = 2 })
    end
  end
  local y = BODY_TOP
  for _k, i in ipairs(det.pages[det.page] or {}) do
    local b = det.blocks[i]
    draw_block(g, b, y)
    y = y + b.h
  end
  if status then text(g, M, PAGER_Y - 30, fit(status, 'small', CW), 'small') end
  pager(g, det.page, math.max(1, n))
  footer(g, saved and 'Saved · tap the star to remove' or 'Tap the star to save · swipe for more')
end

------------------------------------------------------------------ updates
-- The public repo holds the newest catalog and an update.tsv listing every file (tools/manifest.py).
-- On the X4 Pro (net permission) the app downloads the changed data files into its own storage and
-- reads them in place of the package's; the app's code itself is updated by the store. A host that
-- can update the whole app (the KOReader plugin: ctx.host_update) does it its own way.

local UPDATE_URL = 'https://raw.githubusercontent.com/DanZ0RR/versecodex.koplugin/main/'
local DATA_FORMAT = 2
local upd = { state = 'idle', text = nil, btn = nil }

local function can_update()
  local ok, f = pcall(function() return ctx.host_update end)
  if ok and type(f) == 'function' then return 'host' end
  local ok2, n = pcall(function() return ctx.net end)
  if ok2 and n ~= nil then return 'net' end
  return nil
end

local function parse_manifest(s)
  local m = { files = {}, order = {} }
  for line in (s or ''):gmatch('[^\n]+') do
    local f = split(line, '\t')
    if f[1] == 'V' and f[2] == 'app' then m.app = f[3]
    elseif f[1] == 'V' and f[2] == 'data' then m.stamp, m.game, m.format = f[3] or '', f[4] or '', tonumber(f[5]) or 0
    elseif f[1] == 'F' and f[2] then
      m.files[f[2]] = { size = tonumber(f[3]) or -1, sha1 = f[4] or '' }
      m.order[#m.order + 1] = f[2]
    end
  end
  return m
end

local function newer(a, b)   -- version a > version b ("1.10.0" > "1.9.2")
  local x, y = split(a or '0', '.'), split(b or '0', '.')
  for i = 1, math.max(#x, #y) do
    local p, q = tonumber(x[i]) or 0, tonumber(y[i]) or 0
    if p ~= q then return p > q end
  end
  return false
end

-- which downloaded files to use; a package at least as new as the download (a store update) wins
local function load_overrides()
  override, override_sha, override_stamp, override_gen = {}, {}, nil, nil
  local s = store_read('active.tsv')
  if not s then return end
  local own = parse_manifest(pkg_read_raw('update.tsv'))
  local stamp, gen, map, shas = nil, nil, {}, {}
  for line in s:gmatch('[^\n]+') do
    local f = split(line, '\t')
    if f[1] == 'S' then stamp, gen = f[2], f[3]
    elseif f[1] == 'O' and f[3] then map[f[2]] = f[3]; shas[f[2]] = f[4] or '' end
  end
  if not stamp or (own.stamp and own.stamp >= stamp) then
    for _n, st in pairs(map) do pcall(function() ctx.storage:remove(st) end) end
    pcall(function() ctx.storage:remove('active.tsv') end)
    return
  end
  override, override_sha, override_stamp, override_gen = map, shas, stamp, gen
end

local function http_get(url, fn)
  local ok, e = pcall(function()
    ctx.net:request({ url = url, method = 'GET', timeout_ms = 30000 }, function(_c, resp)
      local code = (type(resp) == 'table') and tonumber(resp.status or resp.status_code or resp.code) or nil
      local body = (type(resp) == 'table') and resp.body or nil
      if type(body) == 'string' and (code == nil or code == 200) then fn(body)
      else fn(nil, code and ('HTTP ' .. code) or 'no answer') end
    end)
  end)
  if not ok then fn(nil, tostring(e)) end
end

local function sha1_of(s)
  local ok, h = pcall(function() return ctx.hash:sha1(s) end)
  if not ok or type(h) ~= 'string' then return nil end
  if #h == 20 then h = h:gsub('.', function(c) return string.format('%02x', c:byte()) end) end
  return h:lower()
end

local function mb(n)
  if n < 1e6 then return math.max(1, math.floor(n / 1000 + 0.5)) .. ' KB' end
  return string.format('%.1f MB', n / 1e6)
end

local function upd_fail(msg) upd.state, upd.text = 'error', msg; refresh() end

local function check_update()
  if can_update() == 'host' then pcall(function() ctx:host_update() end); return end
  upd.state, upd.text = 'checking', 'Checking for a new catalog...'
  refresh()
  pcall(function() ctx.net:keep_wifi(120000) end)
  http_get(UPDATE_URL .. 'update.tsv', function(body, err)
    if not body then upd_fail('No connection (' .. tostring(err) .. ').'); return end
    local remote = parse_manifest(body)
    local own = parse_manifest(pkg_read_raw('update.tsv'))
    local cur = override_stamp or own.stamp or ''
    local app_note = (remote.app and own.app and newer(remote.app, own.app)) and (' App ' .. remote.app .. ' is out: update it from the store.') or ''
    if not remote.stamp then upd_fail('The update list could not be read.'); return end
    if (remote.format or 0) > DATA_FORMAT then
      upd_fail('The new catalog needs a newer app.' .. app_note)
      return
    end
    if remote.stamp <= cur then
      upd.state, upd.text = 'idle', 'The catalog is up to date (' .. (meta.game or '') .. ').' .. app_note
      refresh()
      return
    end
    local todo, bytes = {}, 0
    for _k, path in ipairs(remote.order) do
      local name = path:match('^data/([^/]+)$')
      if name and name ~= 'update.tsv' then
        local f = remote.files[path]
        local have = override_sha[name] or (own.files[path] and own.files[path].sha1)
        if have ~= f.sha1 then todo[#todo + 1] = { name = name, size = f.size, sha1 = f.sha1 }; bytes = bytes + math.max(0, f.size) end
      end
    end
    upd.remote, upd.todo = remote, todo
    upd.state = 'ready'
    upd.text = 'New catalog for Star Citizen ' .. remote.game .. ': ' .. #todo .. ' files, ' .. mb(bytes) .. '.'
    refresh()
  end)
end

local function finish_update(remote, got, gen)
  local lines, keep = { 'S\t' .. remote.stamp .. '\t' .. gen }, {}
  for _k, path in ipairs(remote.order) do
    local name = path:match('^data/([^/]+)$')
    if name and name ~= 'update.tsv' then
      local f = remote.files[path]
      if got[name] then
        lines[#lines + 1] = 'O\t' .. name .. '\t' .. got[name] .. '\t' .. f.sha1
        keep[got[name]] = true
      elseif override[name] and override_sha[name] == f.sha1 then
        lines[#lines + 1] = 'O\t' .. name .. '\t' .. override[name] .. '\t' .. f.sha1
        keep[override[name]] = true
      end
    end
  end
  local ok, w = pcall(function() return ctx.storage:write('active.tsv', table.concat(lines, '\n') .. '\n') end)
  if not ok or w == false then upd_fail('Could not save the update.'); return end
  for _n, st in pairs(override) do
    if not keep[st] then pcall(function() ctx.storage:remove(st) end) end
  end
  load_overrides()
  load_cats()
  upd.state, upd.text, upd.todo, upd.remote = 'done', 'Catalog updated to Star Citizen ' .. (meta.game or remote.game) .. '.', nil, nil
  refresh()
end

local function download_update()
  local todo, remote = upd.todo or {}, upd.remote
  if not remote then return end
  local gen = 'u' .. (remote.stamp:gsub('%D', '')):sub(3, 14)   -- a fresh prefix per update
  local got, i = {}, 0
  release(det.img); det.img = nil
  release(feat.img); feat.img = nil
  gc()
  upd.state = 'busy'
  local function step()
    i = i + 1
    if i > #todo then finish_update(remote, got, gen); return end
    local t = todo[i]
    upd.text = 'Downloading ' .. i .. ' of ' .. #todo .. '...'
    refresh()
    pcall(function() ctx.net:keep_wifi(120000) end)
    http_get(UPDATE_URL .. 'data/' .. t.name, function(body, err)
      if not body then upd_fail('Download stopped (' .. tostring(err) .. '). Try again later.'); return end
      if t.size >= 0 and #body ~= t.size then upd_fail('A file arrived damaged. Try again.'); return end
      local h = sha1_of(body)
      if h and h ~= t.sha1 then upd_fail('A file arrived damaged. Try again.'); return end
      local st = gen .. '_' .. t.name
      local ok, w = pcall(function() return ctx.storage:write(st, body) end)
      body = nil
      gc()
      if not ok or w == false then upd_fail('Not enough storage for the update.'); return end
      got[t.name] = st
      step()
    end)
  end
  step()
end

------------------------------------------------------------------ about

local function draw_about(g)
  header(g, 'About', nil, true)
  -- a ringed planet, like the app icon
  local cx, cy = idiv(W, 2), 170
  g:circle(cx, cy, 56, { line_width = 6 })
  g:rect(cx - 150, cy - 4, 300, 8, { radius = 4, line_width = 3 })
  g:rect(cx - 52, cy - 4, 104, 8, { fill = true })
  star(g, cx + 120, cy - 70, 10, true)
  star(g, cx - 130, cy + 60, 7, true)
  text_c(g, idiv(W, 2), 250, 'VERSE CODEX', 'large')
  text_c(g, idiv(W, 2), 284, (meta.game and ('Star Citizen ' .. meta.game .. ' · ') or '') .. 'built ' .. (meta.date or ''), 'small')
  local y = 316
  local paras = {
    'A pocket catalog of ships, vehicles, weapons, armor and components, with a guide to flight and every default PC keybind (from the game itself' .. (meta.keys and (', ' .. meta.keys) or '') .. '). Works offline.',
    'Data and pictures: the Star Citizen Wiki (starcitizen.tools). Text is CC BY-SA 4.0; pictures are Cloud Imperium game art. Thanks to the wiki editors.',
    'Unofficial fan-made app, not affiliated with or endorsed by Cloud Imperium Games. Star Citizen is a trademark of Cloud Imperium Rights LLC.',
  }
  for _k, p in ipairs(paras) do
    for _j, l in ipairs(wrap(p, 'small', CW)) do text(g, M, y, l, 'small'); y = y + 23 end
    y = y + 10
  end
  upd.btn = nil
  if can_update() then
    rrect(g, M, y, CW, 84, 12, { lw = 2 })
    bold(g, M + 16, y + 10, 'Updates', 'small')
    local label = (upd.state == 'ready') and 'Download' or ((upd.state == 'busy' or upd.state == 'checking') and nil or 'Check')
    local bw = label and pill_w(label) or 0
    local msg = upd.text or ('Catalog built ' .. (meta.date or '?') .. '. Check for a newer one.')
    for j, l in ipairs(wrap(msg, 'small', CW - 40 - bw)) do
      if j <= 2 then text(g, M + 16, y + 34 + (j - 1) * 22, l, 'small') end
    end
    if label then
      local bx, by = W - M - 14 - bw, y + 27
      pill(g, bx, by, label, false)
      bold(g, bx + 12, by + idiv((30 - line_h('small')), 2), label, 'small')
      upd.btn = { bx - 10, by - 12, bw + 20, 54 }
    end
  else
    rrect(g, M, y, CW, 84, 12, { lw = 2 })
    bold(g, M + 16, y + 10, 'Tips', 'small')
    text(g, M + 16, y + 34, 'Swipe or use the side keys to turn pages.', 'small')
    text(g, M + 16, y + 56, 'Bars compare an entry with similar ones.', 'small')
  end
  footer(g, 'Unofficial fan app')
end

function on_draw(c, g)
  if not g then return end
  local ok, e = pcall(function()
    g:clear(WHITE)
    if screen == 'home' then draw_home(g)
    elseif screen == 'list' then draw_list(g)
    elseif screen == 'groups' then draw_groups(g)
    elseif screen == 'detail' then draw_detail(g)
    elseif screen == 'about' then draw_about(g) end
  end)
  if not ok then pcall(function() g:text(8, H - 100, fit('Error: ' .. tostring(e), 'small', W - 16)) end) end
end

------------------------------------------------------------------ input

local function page(delta)
  if screen == 'list' then
    local last = math.max(1, list.n - (list.n - 1) % ROWS)
    list.top = math.max(1, math.min(last, list.top + delta * ROWS))
  elseif screen == 'groups' then
    local n = #gsel.rows
    local last = math.max(1, n - (n - 1) % ROWS)
    gsel.top = math.max(1, math.min(last, gsel.top + delta * ROWS))
  elseif screen == 'detail' then
    det.page = math.max(1, math.min(#det.pages, det.page + delta))
  end
end

local function open_groups()
  local total = cat_by_key[list.key] and cat_by_key[list.key].count or list.n
  gsel.rows = { { label = 'All', all = true, count = total } }
  for _k, gr in ipairs(groups_of[list.key] or {}) do gsel.rows[#gsel.rows + 1] = { label = gr.name, name = gr.name, count = gr.count } end
  gsel.top = 1
  go('groups')
end

local function toggle_fav()
  local k = fav_index(det.key, det.title)
  if k then table.remove(favs, k) else
    favs[#favs + 1] = { key = det.key, id = det.id, name = det.title, sub = det.sub }
  end
  save_favs()
end

local function go_back()
  if screen == 'detail' then release(det.img); det.img = nil; gc() end
  back()
  refresh_saved()
  if screen == 'home' then load_featured() end
end

local function tap_home(x, y)
  if y < 64 and x < idiv(W, 2) and can_quit() then pcall(function() ctx:host_quit() end); return end
  if y >= TAB_Y then
    local k = idiv(x, (idiv(W, #TABS))) + 1
    local t = TABS[k] and TABS[k][1]
    if t == 'search' then ask_search()
    elseif t == 'guide' then if guide_cat then open_cat(guide_cat) end
    elseif t == 'saved' then open_saved()
    elseif t == 'about' then leave_home(); go('about') end
    return
  end
  if y >= 64 and y < FEAT_Y and x > idiv(W, 2) and #feat.rows > 1 then
    feat.pick = feat.pick % #feat.rows + 1
    load_featured()
    return
  end
  if in_box(x, y, M, FEAT_Y, CW, FEAT_H) and feat.row then
    list.kind = 'cat'
    open_entry(feat.row)
    return
  end
  for k, c in ipairs(cats) do
    local bx, by, bw, bh = tile_rect(k)
    if in_box(x, y, bx, by, bw, bh) then open_cat(c); return end
  end
end

local function tap(x, y)
  if screen == 'home' then tap_home(x, y); return end
  -- header: back on the left, the star on the right of an entry
  if y < RULE_Y + 4 then
    if screen == 'detail' and x > W - 100 then toggle_fav() elseif x < idiv(W, 2) then go_back() end
    return
  end
  if screen == 'about' then
    local b = upd.btn
    if b and in_box(x, y, b[1], b[2], b[3], b[4]) then
      if upd.state == 'ready' then download_update() else check_update() end
    end
    return
  end
  local ph = pager_hit(x, y)
  if ph then page(ph); return end
  if y >= PAGER_Y - 6 then return end
  if screen == 'detail' then
    page(x < idiv(W, 3) and -1 or 1)
    return
  end
  if screen == 'list' and y >= 74 and y < 114 then
    if list.kind == 'cat' and #(groups_of[list.key] or {}) > 1 then open_groups()
    elseif list.kind == 'search' then ask_search() end
    return
  end
  if screen == 'list' and y >= LIST_TOP then
    local i = idiv((y - LIST_TOP), ROW_H)
    if i < ROWS then
      local r = list_row(list.top + i)
      if r then open_entry(r) end
    end
  elseif screen == 'groups' and y >= LIST_TOP - 40 then
    local i = idiv((y - (LIST_TOP - 40)), ROW_H)
    local r = i < ROWS and gsel.rows[gsel.top + i]
    if r then
      list.group = r.name
      list.top = 1
      apply_group()
      back()
    end
  end
end

local last_key, last_key_ms = nil, nil
local function key_accepted(ev)
  local ph = ev.phase or ev.action or ev.state
  if ph == 'up' or ph == 'release' or ph == 'released' or ev.pressed == false or ev.down == false then return false end
  local okt, nowms = pcall(function() return ctx.clock:millis() end)
  local t = tonumber(ev.time_ms) or (okt and tonumber(nowms)) or nil
  if t and last_key == ev.key and last_key_ms and t - last_key_ms >= 0 and t - last_key_ms < 250 then return false end
  last_key, last_key_ms = ev.key, t
  return true
end

function on_input(c, ev)
  local handled = true
  local ok, e = pcall(function()
    if type(ev) ~= 'table' then return end
    if ev.type == 'pointer' then
      if ev.phase ~= 'up' then return end
      if ev.gesture == 'swipe_left' or ev.gesture == 'swipe_up' then page(1)
      elseif ev.gesture == 'swipe_right' or ev.gesture == 'swipe_down' then page(-1)
      else tap(ev.x or 0, ev.y or 0) end
    elseif ev.type == 'touch' then
      tap(ev.x or 0, ev.y or 0)
    elseif ev.type == 'key' and ev.key == 'back' then
      if ev.phase ~= 'up' and ev.phase ~= nil then return end
      if screen == 'home' then handled = false else go_back() end
    elseif ev.type == 'key' and key_accepted(ev) then
      if ev.key == 'down' or ev.key == 'right' then page(1)
      elseif ev.key == 'up' or ev.key == 'left' then page(-1) end
    end
  end)
  if not ok then status = 'Error: ' .. tostring(e) end
  refresh()
  return handled
end

function on_load(c)
  load_overrides()
  load_cats()
  load_favs()
  screen = 'home'
  load_featured()
end

function on_leave()
  release(det.img); det.img = nil
  release(feat.img); feat.img = nil
end

-- state for tools/test_app.py (the offline test); the host never calls it
function _codex_state()
  return { screen = screen, status = status, list = list, det = det, gsel = gsel, feat = feat, ROWS = ROWS,
           upd = upd, meta = meta, override = override }
end
