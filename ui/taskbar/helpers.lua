local Button = require("ui.button")
local Text = require("utils.text_utils")

local M = {}

M.STATUS_MAX_CHARS = 120
M.STATUS_TRUNCATION_SUFFIX = "..."
M.CONTROL_GAP = 6

-- Empty taskbar slot: 13x11, #363636, 2px corners.
M.TASKBAR_SLOT_W = 13
M.TASKBAR_SLOT_H = 11
M.TASKBAR_MODE_SLOT_W = 27
M.TASKBAR_MODE_SLOT_H = 11
M.TASKBAR_SLOT_RADIUS = 2
M.TASKBAR_SLOT_COLOR = { 0x36 / 255, 0x36 / 255, 0x36 / 255 }

function M.drawTaskbarSlot(cellX, cellY, cellW, cellH, slotW, slotH)
  local x = tonumber(cellX) or 0
  local y = tonumber(cellY) or 0
  local w = tonumber(cellW) or 0
  local h = tonumber(cellH) or 0
  slotW = tonumber(slotW) or M.TASKBAR_SLOT_W
  slotH = tonumber(slotH) or M.TASKBAR_SLOT_H
  local sx = math.floor(x + (w - slotW) / 2)
  local sy = math.floor(y + (h - slotH) / 2)
  local c = M.TASKBAR_SLOT_COLOR
  love.graphics.setColor(c[1], c[2], c[3], 1)
  love.graphics.rectangle("fill", sx, sy, slotW, slotH, M.TASKBAR_SLOT_RADIUS, M.TASKBAR_SLOT_RADIUS)
end

local TASKBAR_KIND_SORT_RANK = {
  chr = 1,
  rom_window = 1,
  animated_sprite = 2,
  oam_animated = 2,
  animated_tile = 3,
  static_sprite = 4,
  static_tile = 5,
  ppu_frame = 6,
  palette = 7,
  rom_palette = 8,
  pattern_table = 9,
  sketch_canvas = 10,
  generic = 12,
}

-- One taskbar slot per window kind. Twelve kinds can appear; `generic` is only
-- added when a window does not match one of these.
M.TASKBAR_KIND_SLOT_ORDER = {
  "chr",
  "rom_window",
  "animated_sprite",
  "oam_animated",
  "animated_tile",
  "static_sprite",
  "static_tile",
  "ppu_frame",
  "palette",
  "rom_palette",
  "pattern_table",
  "sketch_canvas",
}

function M.pointInRect(px, py, x, y, w, h)
  return px >= x and px <= (x + w) and py >= y and py <= (y + h)
end

function M.appHasLoadedRom(app)
  if app and type(app.hasLoadedROM) == "function" then
    return app:hasLoadedROM()
  end

  local state = app and app.appEditState or nil
  if not state then
    return false
  end
  if type(state.romSha1) == "string" and state.romSha1 ~= "" then
    return true
  end
  return type(state.romRaw) == "string"
    and #state.romRaw > 0
    and type(state.romOriginalPath) == "string"
    and state.romOriginalPath ~= ""
end

--- True when the WM has at least one non-closed window (ROM optional).
function M.appHasAnyOpenWindow(app)
  local wm = app and app.wm
  if not (wm and wm.getWindows) then
    return false
  end
  for _, w in ipairs(wm:getWindows() or {}) do
    if w and w._closed ~= true then
      return true
    end
  end
  return false
end

function M.splitPath(path)
  if type(path) ~= "string" then
    return "", ""
  end
  local dir, base = path:match("^(.*)[/\\]([^/\\]+)$")
  if not dir then
    return "", path
  end
  return dir, base
end

function M.baseName(path)
  if type(path) ~= "string" then
    return ""
  end
  return path:match("([^/\\]+)$") or path
end

local function getWindowVisualContentKind(win)
  if not (win and win.layers) then
    return nil
  end

  local layer = nil
  if win.getActiveLayerIndex then
    local activeIndex = win:getActiveLayerIndex() or 1
    layer = win.layers[activeIndex]
  end
  layer = layer or win.layers[1]
  return layer and layer.kind or nil
end

function M.getTaskbarIconKeyForWindow(win)
  local kind = win and win.kind or nil
  if kind == "chr" and win and win.isRomWindow == true then
    return "rom_window"
  end

  if kind == "static_art" then
    local contentKind = getWindowVisualContentKind(win)
    if contentKind == "sprite" then
      return "static_sprite"
    end
    return "static_tile"
  end

  if kind == "animation" or kind == "oam_animation" then
    if kind == "oam_animation" then
      return "oam_animated"
    end
    local contentKind = getWindowVisualContentKind(win)
    if contentKind == "tile" then
      return "animated_tile"
    end
    return "animated_sprite"
  end

  if kind == "chr" then return "chr" end
  if kind == "ppu_frame" then return "ppu_frame" end
  if kind == "pattern_table" then return "pattern_table" end
  if kind == "sketch_canvas" then return "sketch_canvas" end
  if kind == "palette" then return "palette" end
  if kind == "rom_palette" then return "rom_palette" end
  return "generic"
end

function M.getTaskbarSortRankForWindow(win)
  local iconKey = M.getTaskbarIconKeyForWindow(win)
  return TASKBAR_KIND_SORT_RANK[iconKey] or TASKBAR_KIND_SORT_RANK.generic
end

function M.newTaskbarButton(opts)
  opts = opts or {}
  -- Taskbar icons stay white-multiply; do not auto-switch to black on light chrome.
  opts.skipIconContrastAdapt = true
  -- Hover/focus underlay is a sharp square (menu + minimized window buttons).
  if opts.underlayCornerRadius == nil then
    opts.underlayCornerRadius = 0
  end
  return Button.new(opts)
end

function M.fitStatusText(text, maxWidth)
  return Text.fitTextToPixelWidth(text, maxWidth, love.graphics.getFont(), M.STATUS_TRUNCATION_SUFFIX)
end

function M.formatStatusText(text)
  return Text.sanitizeForLoveFont(Text.limitChars(
    "" .. tostring(text or ""),
    M.STATUS_MAX_CHARS
  ))
end

function M.setLastEvent(app, text)
  if not (app and text) then return end
  app.statusText = text
  app.lastEventText = text
end

return M
