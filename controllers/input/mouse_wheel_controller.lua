local WindowCaps = require("controllers.window.window_capabilities")
local ResolutionController = require("controllers.app.resolution_controller")
local AppTopToolbarController = require("controllers.app.app_top_toolbar_controller")

local M = {}

local function stepSign(v)
  if v > 0 then return 1 elseif v < 0 then return -1 else return 0 end
end

-- Cell under the pointer, from the layout the user is looking at.
local function hoveredPaletteCell(env, win, mouse)
  if win.toGridCoords then
    local ok, col, row = win:toGridCoords(mouse.x, mouse.y)
    if ok and type(col) == "number" and type(row) == "number" then
      return col, row
    end
  end
  local utils = env.utils or {}
  if utils.pickByVisual then
    local hit, col, row, item = utils.pickByVisual(win, mouse.x, mouse.y)
    if hit and item and type(col) == "number" and type(row) == "number" then
      return col, row
    end
  end
  return nil, nil
end

-- Focus the palette and select the hovered cell before the wheel delta is applied.
local function preparePaletteForWheel(env, win, mouse, wm)
  if not WindowCaps.isAnyPaletteWindow(win) then return nil end

  local col, row = hoveredPaletteCell(env, win, mouse)
  if wm and wm.setFocus and (not wm.getFocus or wm:getFocus() ~= win) then
    wm:setFocus(win)
  end
  if col == nil or row == nil then
    return true
  end
  if WindowCaps.isRomPaletteWindow(win) and win.isCellEditable and not win:isCellEditable(col, row) then
    return false
  end
  win:setSelected(col, row)
  return true
end

local function handleZoom(env, win, mouse, wm, dy)
  local utils = env.utils or {}
  if not (utils.ctrlDown and utils.ctrlDown()) or not win then return false end
  if WindowCaps.isAnyPaletteWindow(win) then return false end
  if win._collapsed then return false end

  wm:setFocus(win)
  local zstep = stepSign(dy)
  if zstep ~= 0 and win.addZoomLevel then
    win:addZoomLevel(zstep, mouse.x, mouse.y)
  end
  return true
end

local function handleHorizontalScroll(env, win, dx, dy)
  local utils = env.utils or {}
  if not (utils.shiftDown and utils.shiftDown()) then return false end

  if WindowCaps.isAnyPaletteWindow(win) then
    local raw = (dy ~= 0) and dy or dx
    local s = stepSign(raw)
    if s ~= 0 then
      -- One wheel event moves one hue column. Shift+wheel down walks toward column F.
      win:adjustSelectedByArrows(-s, 0)
    end
    return true
  end

  local raw = (dy ~= 0) and dy or dx
  local s = stepSign(raw)
  if s ~= 0 and win.scrollBy then
    -- Wheel-up already scrolls toward lower columns. A mirrored view flips that
    -- axis, so the same wheel direction has to move scroll the other way.
    local dcol = (win._mirrorXPreview == true) and s or -s
    win:scrollBy(dcol, 0)
  end
  return true
end

local function handleVerticalScroll(env, win, dy)
  local utils = env.utils or {}
  if (utils.shiftDown and utils.shiftDown()) or (utils.ctrlDown and utils.ctrlDown()) then
    return false
  end

  if WindowCaps.isAnyPaletteWindow(win) then
    local s = stepSign(dy)
    if s ~= 0 then
      -- One wheel event moves one brightness row. Wheel down walks toward row 3.
      win:adjustSelectedByArrows(0, -s)
    end
    return true
  end

  local s = stepSign(dy)
  if s ~= 0 and win and win.scrollBy then
    win:scrollBy(0, -s)
  end
  return true
end

function M.handleWheel(env, dx, dy)
  local ctx = env.ctx
  local utils = env.utils or {}
  local wm = ctx.wm()
  local mouse = ResolutionController:getScaledMouse(true)
  local app = ctx.app
  local mx, my = mouse.x, mouse.y
  if app and AppTopToolbarController.containsPointer(app, mx, my) then
    return false
  end
  local winBelowMouse = wm:windowAt(mx, my)
  local focusedWindow = wm:getFocus()

  if (utils.ctrlDown and utils.ctrlDown())
    and (utils.altDown and utils.altDown())
    and ctx.getMode() == "edit"
  then
    if app and utils.changeBrushSize then
      local currentSize = app.brushSize or 1
      if dy > 0 then
        utils.changeBrushSize(app, currentSize + 1)
      elseif dy < 0 then
        utils.changeBrushSize(app, currentSize - 1)
      end
      return true
    end
  end

  if app and app.taskbar and app.taskbar.wheelmoved then
    if app.taskbar:wheelmoved(dx, dy) then
      return true
    end
  end

  local targetWin = winBelowMouse or focusedWindow
  if not targetWin then return false end

  if WindowCaps.isAnyPaletteWindow(targetWin) then
    -- Remember the hovered cell, focus, select it, then let the scroll handlers edit it.
    local paletteCellInteractive = preparePaletteForWheel(env, targetWin, mouse, wm)
    if paletteCellInteractive == false then
      return true
    end
  elseif winBelowMouse and focusedWindow ~= winBelowMouse then
    wm:setFocus(winBelowMouse)
  end

  if handleZoom(env, targetWin, mouse, wm, dy) then return true end
  if handleHorizontalScroll(env, targetWin, dx, dy) then return true end
  if handleVerticalScroll(env, targetWin, dy) then return true end
  return false
end

return M
