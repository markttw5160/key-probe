-- 按键探针：把收到的每一条输入事件画在屏幕上，用来验证外接键盘（蓝牙或磁吸口）
-- 到底有没有把按键送进应用。
--
-- 读法：
--   key 行 = 设备自带按键（方向键、OK、返回）
--   kbd 行 = 宿主当成外接键盘送进来的键，带 code / text / mods
--   ptr 行 = 触摸
-- 打开监听后敲键：出现 kbd 行、结论行变成反白的「已收到 N 条键盘事件」，
-- 说明这条通路是通的；一条都没有，说明没打通。

local MAX_KEEP = 120       -- 内存里最多留这么多条，长时间开着也不会越攒越多

local F                    -- 字体，on_load 里取
local log_ev = {}          -- 事件记录，新的在末尾
local seq = 0              -- 事件序号
local kbd_count = 0        -- source == "keyboard" 的条数
local listening = false
local listen_err           -- 打开监听失败时的错误码
local B = {}               -- 本帧算出的按钮矩形（只有带触摸的机型才画按钮）

-- 尺寸表：长度都从这里取
local S = {
  xs = 4, sm = 8, md = 16, lg = 24,
  margin = 16, radius = 8, line = 2, hit = 44,
  bar = 42,                 -- 按键提示栏的高
}

-- 任意字号：用用户选的字体；没有可用的 TTF 时退回系统字体
local function font_px(ctx, px, sample)
  local font = ctx.fonts.size and ctx.fonts:size(px, sample or "中A")
  if font and font.px then return font end
  return px >= 28 and ctx.fonts.large or ctx.fonts.medium
end

local function tr(ctx, key, params)
  return ctx.i18n:t(key, params)
end

local function push(text, is_kbd)
  seq = seq + 1
  log_ev[#log_ev + 1] = { n = seq, text = text }
  if #log_ev > MAX_KEEP then table.remove(log_ev, 1) end
  if is_kbd then kbd_count = kbd_count + 1 end
end

local function clear_log()
  log_ev, seq, kbd_count = {}, 0, 0
end

local function mods_text(m)
  if type(m) ~= "table" then return "" end
  local out = ""
  if m.shift then out = out .. "S" end
  if m.ctrl then out = out .. "C" end
  if m.alt then out = out .. "A" end
  if m.meta then out = out .. "M" end
  return out ~= "" and (" mods=" .. out) or ""
end

-- 事件清单里的技术记号保持原样，不翻译
local function fmt(ev)
  if ev.type == "key" then
    if ev.source == "keyboard" then
      local t = ev.text and (" [" .. ev.text .. "]") or ""
      return string.format("kbd %-10s %-4s%s%s",
        ev.code or "?", ev.phase or "?", t, mods_text(ev.mods)), true
    end
    return string.format("key %-5s %s", ev.key or "?", ev.phase or "?"), false
  end
  if ev.type == "pointer" then
    local s = string.format("ptr %-5s %d,%d", ev.phase or "?", ev.x or 0, ev.y or 0)
    if ev.gesture then s = s .. " " .. ev.gesture end
    return s, false
  end
  return "? " .. tostring(ev.type), false
end

local function hit(r, x, y)
  return r ~= nil and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h
end

local function toggle_listen(ctx)
  if not ctx.input.listen then
    listen_err = "inactive"
    return
  end
  local want = not listening
  local ok, err = ctx.input:listen({ keyboard = want })
  if ok then
    listening = want
    listen_err = nil
  else
    listen_err = tostring(err)
  end
end

local function note_text(ctx)
  if listen_err == "inactive" then return tr(ctx, "note.no_listen") end
  if listen_err then return tr(ctx, "note.fail", { err = listen_err }) end
  return listening and tr(ctx, "note.on") or tr(ctx, "note.idle")
end

-- 折行段落：先量出真实高度再画，避免和下面的内容叠在一起
local function para(g, x, y, w, text, font, max_lines)
  local _, h = font:layout(text, w, max_lines * font.line_height, { wrap = "char" })
  g:text_box(x, y, w, h, text, { font = font, wrap = "char", overflow = "clip" })
  return y + h
end

-- ctx.input.keys：表示设备有没有这个键，不是按下状态
local function draw_chips(ctx, g, x, y, w)
  local items = {
    { "↑", "up" }, { "↓", "down" }, { "←", "left" }, { "→", "right" },
    { tr(ctx, "key.ok"), "ok" }, { tr(ctx, "key.back"), "back" },
  }
  local gap = S.xs + 2
  local cw = (w - gap * (#items - 1)) // #items
  local ch = F.small.line_height + 2 * S.sm
  local cx = x
  for _, it in ipairs(items) do
    local on = ctx.input.keys and ctx.input.keys[it[2]] or false
    if on then
      g:rect(cx, y, cw, ch, { fill = true, radius = S.radius })
      g:text(cx + cw // 2, y + ch // 2, it[1],
        { font = F.small, align = "center", valign = "middle", color = 0 })
    else
      g:rect(cx, y, cw, ch, { radius = S.radius, line_width = S.line })
      g:text(cx + cw // 2, y + ch // 2, it[1],
        { font = F.small, align = "center", valign = "middle" })
    end
    cx = cx + cw + gap
  end
  return y + ch
end

-- 结论行：一眼看出到底有没有键盘事件进来
local function draw_conclusion(ctx, g, x, y, w)
  local h = F.body.line_height + 2 * S.sm
  if kbd_count > 0 then
    g:rect(x, y, w, h, { fill = true, radius = S.radius })
    g:text(x + w // 2, y + h // 2, tr(ctx, "probe.got", { n = kbd_count }),
      { font = F.body, align = "center", valign = "middle", color = 0, bold = true })
  else
    g:rect(x, y, w, h, { radius = S.radius, line_width = S.line })
    g:text(x + w // 2, y + h // 2, tr(ctx, "probe.none"),
      { font = F.body, align = "center", valign = "middle" })
  end
  return y + h
end

-- 带触摸的机型：两个按钮。没有触摸的机型不画按钮（方向键要留着记事件），
-- 改成一行说明，由 OK 键切换监听。
local function draw_actions(ctx, g, x, y, w)
  local bh = math.max(S.hit, F.body.line_height + 2 * S.sm)
  if not ctx.input.pointer then
    B.listen, B.clear = nil, nil
    g:rect(x, y, w, bh, { radius = S.radius, line_width = S.line })
    g:text(x + w // 2, y + bh // 2, tr(ctx, "hint.ok", { n = seq }),
      { font = F.small, align = "center", valign = "middle" })
    return y + bh
  end
  local bw = (w - S.md) // 2
  B.listen = { x = x, y = y, w = bw, h = bh }
  B.clear = { x = x + bw + S.md, y = y, w = bw, h = bh }
  local labels = { tr(ctx, listening and "btn.stop" or "btn.listen"), tr(ctx, "btn.clear") }
  for i = 1, 2 do
    local r = (i == 1) and B.listen or B.clear
    g:rect(r.x, r.y, r.w, r.h, { radius = S.radius, line_width = S.line })
    g:text(r.x + r.w // 2, r.y + r.h // 2, labels[i],
      { font = F.body, align = "center", valign = "middle" })
  end
  return y + bh
end

local function draw_log(ctx, g, x, y, w, bottom)
  local lh = F.small.line_height + S.xs
  if #log_ev == 0 then
    g:text(x, y, tr(ctx, "log.empty"), { font = F.small })
    return
  end
  local rows = math.max(0, (bottom - y) // lh)
  for i = 0, rows - 1 do
    local e = log_ev[#log_ev - i]
    if not e then break end
    g:text_box(x, y + i * lh, w, F.small.line_height,
      string.format("%3d %s", e.n, e.text), { font = F.small, overflow = "ellipsis" })
  end
end

-- 按键提示栏：只用于没有触摸的设备
local function key_tab(g, x, screen_h, a, b)
  local y, w, h = screen_h - S.bar, 184, S.bar
  g:rect(x, y, w, h, { radius = S.radius, line_width = S.line })
  g:rect(x, screen_h - 8, w, 8, { fill = true, color = 0 })
  g:rect(x, screen_h - 10, 2, 10, { fill = true })
  g:rect(x + w - 2, screen_h - 10, 2, 10, { fill = true })
  g:rect(x + 91, y + 12, 1, 18, { fill = true })
  g:text(x + 46, y + 21, a, { font = F.body, align = "center", valign = "middle" })
  g:text(x + 138, y + 21, b, { font = F.body, align = "center", valign = "middle" })
end

local function key_hints(ctx, g)
  if ctx.input.pointer then return end
  local k = ctx.input.keys or {}
  local W, H = g:size()
  key_tab(g, 40, H, k.back and tr(ctx, "key.back") or "", k.ok and tr(ctx, "key.ok") or "")
  if k.left or k.right then
    key_tab(g, W - 224, H, k.left and tr(ctx, "key.left") or "", k.right and tr(ctx, "key.right") or "")
  end
  local function edge(x, text)
    g:text_box(x, 175, 24, 140, text,
      { font = F.body, align = "center", valign = "middle", wrap = "char", overflow = "visible" })
  end
  if k.up then edge(0, tr(ctx, "key.up")) end
  if k.down then edge(W - 24, tr(ctx, "key.down")) end
end

function on_load(ctx)
  -- 首帧要读字体文件，先把要用的三个字号打开，免得 on_draw 超时
  if ctx.budget then ctx.budget:extend() end
  F = {
    title = font_px(ctx, 30),
    body = font_px(ctx, 24),
    small = font_px(ctx, 20),
  }
end

function on_input(ctx, ev)
  -- 落在按钮上的触摸由按钮处理，不进事件清单
  if ev.type == "pointer" then
    local on_listen = hit(B.listen, ev.x, ev.y)
    local on_clear = hit(B.clear, ev.x, ev.y)
    if on_listen or on_clear then
      if ev.phase == "up" and ev.gesture == "tap" then
        if on_listen then toggle_listen(ctx) else clear_log() end
        ctx:invalidate()
      end
      return true
    end
    if ev.phase == "move" then return false end
  end

  local text, is_kbd = fmt(ev)
  push(text, is_kbd)

  -- 没有触摸的设备：OK 键切换监听。事件本身照样记一条，方向键不被占用。
  if ev.type == "key" and not ctx.input.pointer and ev.key == "ok" and ev.phase == "up" then
    toggle_listen(ctx)
  end

  ctx:invalidate()

  -- 返回键交给系统，按一下就能退出
  if ev.type == "key" and ev.key == "back" then return false end
  return true
end

function on_draw(ctx, g)
  -- 首帧要栅格化几十个字（约 12 ms/个），先把预算放宽，别卡在 1500 ms 上
  if ctx.budget then ctx.budget:extend() end
  g:clear(0)

  local W, H = g:size()
  local m = S.margin
  local landscape = W > H

  -- 无触摸时下方要给按键提示栏留位，正文不越过 y = 740
  local bottom = H - (ctx.input.pointer and S.sm or 60)
  local footer_h = 2 * F.small.line_height

  -- 横屏两栏：左边设备与按钮，右边事件清单
  local head_w = landscape and math.min(360, W // 2 - m) or (W - 2 * m)
  local log_x, log_w
  if landscape then
    log_x = m + head_w + S.md
    log_w = W - m - log_x
  else
    log_x, log_w = m, head_w
  end

  -- 头部
  local x, y = m, S.lg
  g:text(x, y, tr(ctx, "app.title"), { font = F.title, bold = true })
  y = y + F.title.line_height + S.xs
  y = para(g, x, y, head_w, note_text(ctx), F.small, 2) + S.sm

  y = draw_chips(ctx, g, x, y, head_w) + S.xs
  g:text(x, y, tr(ctx, "caption.keys"), { font = F.small })
  y = y + F.small.line_height + S.sm

  local yes_no = function(b) return b and tr(ctx, "yes") or tr(ctx, "no") end
  local info1 = tr(ctx, "info.device", {
    touch = yes_no(ctx.input.pointer),
    kbd_h = ctx.input.keyboard_h or 0,
    n = seq,
  })
  local info2 = tr(ctx, "info.api", {
    ble = yes_no(ctx.ble ~= nil),
    minor = ctx.api and ctx.api.minor or "?",
    listen = listening and tr(ctx, "state.on") or tr(ctx, "state.off"),
  })
  g:text_box(x, y, head_w, F.small.line_height, info1, { font = F.small, overflow = "ellipsis" })
  y = y + F.small.line_height
  g:text_box(x, y, head_w, F.small.line_height, info2, { font = F.small, overflow = "ellipsis" })
  y = y + F.small.line_height + S.sm

  y = draw_conclusion(ctx, g, x, y, head_w) + S.md
  y = draw_actions(ctx, g, x, y, head_w) + S.md

  -- 事件清单
  local list_x, list_w, list_y, list_bottom
  if landscape then
    list_x, list_w = log_x, log_w
    list_y = S.lg
    list_bottom = bottom - footer_h - S.sm
    g:rect(log_x - S.sm, S.lg, 1, math.max(0, list_bottom - S.lg), { fill = true })
  else
    g:rect(m, y, W - 2 * m, 1, { fill = true })
    list_x, list_w = log_x, log_w
    list_y = y + S.xs + 2
    list_bottom = bottom - footer_h - S.sm
  end
  draw_log(ctx, g, list_x, list_y, list_w, list_bottom)

  -- 底部说明
  para(g, list_x, bottom - footer_h, list_w, tr(ctx, "footer.hint"), F.small, 2)

  -- 按键提示栏
  key_hints(ctx, g)
end
