-- ============================================================================
-- Mouse Input Handler
-- ============================================================================

local DebugController = require("controllers.dev.debug_controller")
local SpriteController = require("controllers.sprite.sprite_controller")
local MultiSelectController = require("controllers.input_support.multi_select_controller")
local WindowCaps = require("controllers.window.window_capabilities")
local MouseTileDropController = require("controllers.input.mouse_tile_drop_controller")
local MouseWheelController = require("controllers.input.mouse_wheel_controller")
local MouseOverlayController = require("controllers.input.mouse_overlay_controller")
local ChrBankUiHelpers = require("controllers.chr.chr_bank_ui_helpers")
local MouseWindowChromeController = require("controllers.input.mouse_window_chrome_controller")
local MouseClickController = require("controllers.input.mouse_click_controller")
local MouseMoveController = require("controllers.input.mouse_move_controller")
local SpriteOriginDrag = require("controllers.sprite.sprite_origin_drag_controller")
local PaletteLinkController = require("controllers.palette.palette_link_controller")
local ToolbarBase = require("ui.toolbars.toolbar_base")

local M = {}

--- Match Pattern table / palette link menus: prefer badge rect, else toolbar handle.
local function menuOptsFromLinkBadgeOrHandle(win, slot)
  local app = ctx and ctx.app or nil
  if app and win and type(slot) == "string" then
    local LinkVisual = require("controllers.window.window_link_visual_controller")
    local edges = LinkVisual.collectWindowLinkEdges(app)
    local layouts = select(1, LinkVisual.buildAnchorLayouts(app, edges))
    local entry = layouts and layouts[win] and layouts[win][slot]
    if entry and entry.cx and entry.cy then
      local ox, oy, ow, oh = LinkVisual.getPivotHandleRect(entry.cx, entry.cy)
      if ox then
        return ToolbarBase.menuOptsFromButton({ x = ox, y = oy, w = ow, h = oh })
      end
    end
  end
  local toolbar = win and win.specializedToolbar
  if not (toolbar and toolbar.getLinkHandleRect) then
    return nil
  end
  if toolbar.updatePosition then
    toolbar:updatePosition()
  end
  local x, y, w, h = toolbar:getLinkHandleRect()
  if not (x and y and w and h) then
    return nil
  end
  return ToolbarBase.menuOptsFromButton({ x = x, y = y, w = w, h = h })
end

local function menuOptsFromPaletteLinkHandle(win)
  return menuOptsFromLinkBadgeOrHandle(win, nil)
end

local ctx
local drag
local tilePaintState
local utils = {}
local tileClick = { active = false }
local spriteClick = { active = false }
local contextClick = { active = false }
local colorPickClick = { active = false }
-- Treat as "no movement" only when coordinates match within float noise (no pixel-level drag tolerance).
local CONTEXT_MENU_PRESS_RELEASE_EPS = 1e-6
-- Right-click color pick uses real (window) pixels, not canvas/PPUX pixels.
local COLOR_PICK_CLICK_TOLERANCE_REAL_PX = 2

local function fmtWin(win)
  if not win then return "nil" end
  return string.format("%s:%s", tostring(win.kind or "?"), tostring(win._id or win.title or "?"))
end

local function getFocusedWindowSafe()
  if not (ctx and ctx.wm) then return nil end
  local wm = ctx.wm()
  return wm and wm:getFocus() or nil
end

local function logRoute(eventName, route, x, y, buttonOrExtra, focusWin)
  DebugController.log(
    "debug",
    "INPUT_ROUTE",
    "event=%s route=%s x=%s y=%s arg=%s focus=%s",
    tostring(eventName),
    tostring(route),
    tostring(x),
    tostring(y),
    tostring(buttonOrExtra),
    fmtWin(focusWin)
  )
end

function M.setup(context, dragState, paintState, utilities)
  ctx = context
  drag = dragState
  tilePaintState = paintState
  utils = utilities or {}
  MultiSelectController.reset()
  tileClick = { active = false }
  spriteClick = { active = false }
  contextClick = { active = false }
  colorPickClick = { active = false }
end

function M.resetTransientState()
  if drag then
    drag.pending = false
    drag.active = false
    drag.item = nil
    drag.srcWin = nil
    drag.srcCol = nil
    drag.srcRow = nil
    drag.srcLayer = nil
    drag.srcStackIndex = nil
    drag.copyMode = false
    drag.tileGroup = nil
    drag.srcTemporarilyCleared = false
  end
  if tilePaintState then
    tilePaintState.active = false
    tilePaintState.lastCol = nil
    tilePaintState.lastRow = nil
  end
  tileClick = { active = false }
  spriteClick = { active = false }
  contextClick = { active = false }
  colorPickClick = { active = false }
  local app = ctx and ctx.app or nil
  if app and app.paletteLinkDrag then
    app.paletteLinkDrag.active = false
    app.paletteLinkDrag.sourceWin = nil
    app.paletteLinkDrag.sourceWinId = nil
    app.paletteLinkDrag.mode = nil
    app.paletteLinkDrag.originContentWin = nil
    app.paletteLinkDrag.originPaletteWin = nil
  end
  SpriteOriginDrag.clear()
  MultiSelectController.reset()
  if SpriteController and SpriteController.endDrag then
    SpriteController.endDrag()
  end
end

local function markUnsaved(eventType)
  local app = ctx and ctx.app
  if app and app.markUnsaved then
    app:markUnsaved(eventType)
  end
end

local function isSpriteLayerDropBlocked(dst, layer, srcWin)
  if not WindowCaps.isChrLike(srcWin) then return false end
  if not (dst and layer and layer.kind == "sprite") then return false end
  return WindowCaps.isPpuFrame(dst) or WindowCaps.isOamAnimation(dst)
end

local function handleToolbarClicks(button, x, y, win, wm)
  return MouseWindowChromeController.handleToolbarClicks(button, x, y, win, wm)
end

local function handleToolbarRelease(button, x, y, wm)
  return MouseWindowChromeController.handleToolbarRelease(button, x, y, wm)
end

local function updateToolbarHover(x, y, wm)
  return MouseWindowChromeController.updateToolbarHover(x, y, wm)
end

local function handleHeaderClick(button, x, y, win, wm)
  return MouseWindowChromeController.handleHeaderClick(button, x, y, win, wm)
end

local function handleResizeHandle(button, x, y, wm)
  return MouseWindowChromeController.handleResizeHandle(button, x, y, wm)
end

local function exceedsColorPickClickTolerance(x0, y0, x1, y1)
  local ResolutionController = require("controllers.app.resolution_controller")
  local sx = tonumber(ResolutionController.canvasScaleX) or 1
  local sy = tonumber(ResolutionController.canvasScaleY) or 1
  if sx < 1e-6 then sx = 1 end
  if sy < 1e-6 then sy = 1 end
  local dxReal = math.abs((x1 or 0) - (x0 or 0)) * sx
  local dyReal = math.abs((y1 or 0) - (y0 or 0)) * sy
  return dxReal > COLOR_PICK_CLICK_TOLERANCE_REAL_PX
    or dyReal > COLOR_PICK_CLICK_TOLERANCE_REAL_PX
end

local function beginColorPickClick(x, y, win, opts)
  opts = opts or {}
  colorPickClick = {
    active = true,
    button = 2,
    startX = x,
    startY = y,
    win = win,
    moved = false,
    clearMask = opts.clearMask == true,
  }
end

local function updateColorPickDragState(x, y)
  if not (colorPickClick and colorPickClick.active) then
    return
  end
  if colorPickClick.moved then
    return
  end
  local sx, sy = colorPickClick.startX or 0, colorPickClick.startY or 0
  if not exceedsColorPickClickTolerance(sx, sy, x, y) then
    return
  end
  colorPickClick.moved = true
  -- Past click tolerance: treat as window drag (same as immediate right/middle press).
  local win = colorPickClick.win
  if win and not win.dragging and win.contains and win:contains(sx, sy) then
    win.dragging = true
    win.dx = sx - (win.x or 0)
    win.dy = sy - (win.y or 0)
    local app = ctx and ctx.app or nil
    if app and app.wm then
      local WindowLinkVisibility = require("controllers.window.window_link_visibility")
      WindowLinkVisibility.refreshRevealForWindow(app, app.wm, win)
    end
  end
end

local function handleColorPickRelease(button, x, y)
  if not (colorPickClick and colorPickClick.active) then
    return false
  end
  local pending = colorPickClick
  colorPickClick = { active = false }

  if button ~= pending.button then
    return false
  end
  if pending.moved then
    return false
  end
  if exceedsColorPickClickTolerance(pending.startX or 0, pending.startY or 0, x, y) then
    return false
  end

  local win = pending.win
  if win and win.dragging then
    win.dragging = false
  end

  return MouseClickController.finishEditModeColorPickClick({
    ctx = ctx,
    utils = utils,
  }, x, y, win, { clearMask = pending.clearMask == true })
end

local function beginContextMenuClick(kind, x, y, button, win, extra)
  contextClick = {
    active = true,
    kind = kind,
    button = button,
    startX = x,
    startY = y,
    moved = false,
    win = win,
  }
  if type(extra) == "table" then
    for k, v in pairs(extra) do
      contextClick[k] = v
    end
  end
end

local function updateContextMenuDragState(x, y)
  if not (contextClick and contextClick.active) then
    return
  end

  local sx, sy = contextClick.startX or 0, contextClick.startY or 0
  if math.abs((x or 0) - sx) > CONTEXT_MENU_PRESS_RELEASE_EPS
      or math.abs((y or 0) - sy) > CONTEXT_MENU_PRESS_RELEASE_EPS then
    contextClick.moved = true
  end
end

local function handleContextMenuRelease(button, x, y)
  if not (contextClick and contextClick.active) then
    return false
  end

  local pending = contextClick
  contextClick = { active = false }

  if button ~= pending.button then
    return false
  end
  if pending.moved then
    return false
  end
  local sx, sy = pending.startX or 0, pending.startY or 0
  if math.abs((x or 0) - sx) > CONTEXT_MENU_PRESS_RELEASE_EPS
      or math.abs((y or 0) - sy) > CONTEXT_MENU_PRESS_RELEASE_EPS then
    return false
  end

  local app = ctx and ctx.app or nil
  if not app then
    return false
  end

  if pending.kind == "taskbar_kind_group" then
    if app.showKindGroupContextMenu and type(pending.windows) == "table" then
      app:showKindGroupContextMenu(pending.windows, x, y)
      return true
    end
    return false
  end

  if pending.kind == "window_header" then
    if app.showWindowHeaderContextMenu and pending.win then
      local opts = pending.forMinimizedTaskbarButton and { forMinimizedTaskbarButton = true } or nil
      app:showWindowHeaderContextMenu(pending.win, x, y, opts)
      return true
    end
    return false
  end

  if pending.kind == "empty_space" then
    if app.showEmptySpaceContextMenu then
      app:showEmptySpaceContextMenu(x, y)
      return true
    end
    return false
  end

  if pending.kind == "ppu_tile" then
    if app.showPpuTileContextMenu and pending.win then
      app:showPpuTileContextMenu(pending.win, pending.layerIndex, pending.col, pending.row, x, y)
      return true
    end
    return false
  end

  if pending.kind == "tile_empty" then
    if app.showTileLayerEmptySpaceContextMenu and pending.win then
      app:showTileLayerEmptySpaceContextMenu(
        pending.win,
        pending.layerIndex,
        pending.col,
        pending.row,
        x,
        y
      )
      return true
    end
    return false
  end

  if pending.kind == "select_in_chr" then
    if app.showSelectInChrContextMenu and pending.win then
      app:showSelectInChrContextMenu(
        pending.win,
        pending.layerIndex,
        pending.col,
        pending.row,
        pending.itemIndex,
        x,
        y
      )
      return true
    end
    return false
  end

  if pending.kind == "chr_bank_tile" then
    if app.showChrBankTileContextMenu and pending.win and type(pending.col) == "number" and type(pending.row) == "number" then
      app:showChrBankTileContextMenu(pending.win, pending.col, pending.row, x, y)
      return true
    end
    return false
  end

  if pending.kind == "sprite_empty" then
    if app.showSpriteEmptySpaceContextMenu and pending.win then
      app:showSpriteEmptySpaceContextMenu(
        pending.win,
        pending.layerIndex,
        x,
        y
      )
      return true
    end
    if app.showOamSpriteEmptySpaceContextMenu and pending.win then
      app:showOamSpriteEmptySpaceContextMenu(
        pending.win,
        pending.layerIndex,
        x,
        y
      )
      return true
    end
    return false
  end

  if pending.kind == "palette_link_source" then
    if app.showPaletteLinkSourceContextMenu and pending.win then
      app:showPaletteLinkSourceContextMenu(
        pending.win,
        x,
        y,
        menuOptsFromLinkBadgeOrHandle(pending.win, "palette_source")
      )
      return true
    end
    return false
  end

  if pending.kind == "palette_link_destination" then
    if app.showPaletteLinkDestinationContextMenu and pending.win then
      app:showPaletteLinkDestinationContextMenu(
        pending.win,
        x,
        y,
        menuOptsFromLinkBadgeOrHandle(pending.win, pending.slot or "layout_palette")
      )
      return true
    end
    return false
  end

  if pending.kind == "pattern_table_link_source" then
    if app.showPatternTableLinkSourceContextMenu and pending.win then
      app:showPatternTableLinkSourceContextMenu(
        pending.win,
        x,
        y,
        menuOptsFromLinkBadgeOrHandle(pending.win, "pattern_source")
      )
      return true
    end
    return false
  end

  if pending.kind == "pattern_table_link_destination" then
    if app.showPatternTableLinkDestinationContextMenu and pending.win then
      app:showPatternTableLinkDestinationContextMenu(
        pending.win,
        x,
        y,
        menuOptsFromLinkBadgeOrHandle(pending.win, pending.slot)
      )
      return true
    end
    return false
  end

  if pending.kind == "crt_viz" then
    if app.showCrtLayerVizContextMenu and pending.win then
      app:showCrtLayerVizContextMenu(pending.win, x, y)
      return true
    end
    return false
  end

  if pending.kind == "rom_palette_cell" then
    if app.showRomPaletteCellContextMenu and pending.win
        and type(pending.col) == "number" and type(pending.row) == "number" then
      app:showRomPaletteCellContextMenu(pending.win, pending.col, pending.row, x, y)
      return true
    end
    return false
  end

  return false
end

function M.beginTaskbarKindGroupContextMenu(windows, canvasX, canvasY, button)
  if button ~= 2 and button ~= 3 then
    return false
  end
  if not ctx or type(windows) ~= "table" or #windows < 2 then
    return false
  end
  local snapshot = {}
  for i = 1, #windows do
    snapshot[i] = windows[i]
  end
  beginContextMenuClick("taskbar_kind_group", canvasX, canvasY, button, nil, { windows = snapshot })
  return true
end

--- Palette link handle on the app-top docked toolbar (canvas coordinates throughout).
function M.beginTaskbarMinimizedWindowContextMenu(win, canvasX, canvasY, button)
  if button ~= 2 and button ~= 3 then
    return false
  end
  if not (win and ctx) then
    return false
  end
  beginContextMenuClick("window_header", canvasX, canvasY, button, win, { forMinimizedTaskbarButton = true })
  return true
end

function M.beginPaletteLinkContextFromAppTopBar(win, canvasX, canvasY, button)
  if button ~= 1 and button ~= 2 and button ~= 3 then
    return false
  end
  local wm = ctx and ctx.wm and ctx.wm() or nil
  if wm and wm.setFocus and win then
    wm:setFocus(win)
  end
  if button == 1 then
    local tb = win and win.specializedToolbar
    if tb and PaletteLinkController.tryHandleLinkHandleDoubleClickUnlink(tb, canvasX, canvasY, win, wm) then
      return true
    end
  end
  if WindowCaps.isRomPaletteWindow(win) then
    beginContextMenuClick("palette_link_source", canvasX, canvasY, button, win)
    return true
  end
  if WindowCaps.isAnyPaletteWindow(win) or WindowCaps.isChrLike(win) then
    return false
  end
  local layerIndex = (win.getActiveLayerIndex and win:getActiveLayerIndex()) or win.activeLayer or 1
  beginContextMenuClick("palette_link_destination", canvasX, canvasY, button, win, { layerIndex = layerIndex })
  return true
end

-- ===== Mouse =====
function M.mousepressed(x, y, button)
  local handled = MouseClickController.handleMousePressed({
    ctx = ctx,
    drag = drag,
    tilePaintState = tilePaintState,
    utils = utils,
    chrome = MouseWindowChromeController,
    getTileClick = function() return tileClick end,
    setTileClick = function(v) tileClick = v end,
    getSpriteClick = function() return spriteClick end,
    setSpriteClick = function(v) spriteClick = v end,
    beginContextMenuClick = beginContextMenuClick,
    beginColorPickClick = beginColorPickClick,
  }, x, y, button)
  logRoute("mousepressed", handled and "mouse_click_controller" or "unhandled", x, y, button, getFocusedWindowSafe())
  return handled == true
end

function M.mousemoved(x, y, dx, dy)
  updateContextMenuDragState(x, y)
  updateColorPickDragState(x, y)
  MouseMoveController.handleMouseMoved({
    ctx = ctx,
    drag = drag,
    tilePaintState = tilePaintState,
    utils = utils,
    chrome = MouseWindowChromeController,
    getTileClick = function() return tileClick end,
    getSpriteClick = function() return spriteClick end,
  }, x, y, dx, dy)
end

local function clearDragState(commitDrop)
  -- Restore temporarily-hidden move sources when canceling. Pattern tables are
  -- reference catalogs: always restore even on a successful drop commit.
  local restoreSrc = drag
    and drag.srcTemporarilyCleared
    and (
      (not commitDrop)
      or WindowCaps.isPatternTable(drag.srcWin)
    )
  if restoreSrc then
    local srcLayer = drag.srcLayer or (drag.srcWin and drag.srcWin.getActiveLayerIndex and drag.srcWin:getActiveLayerIndex()) or 1
    if drag.srcWin and drag.srcWin.set and drag.item then
      drag.srcWin:set(drag.srcCol, drag.srcRow, drag.item, srcLayer)
    end
  end

  drag.active = false
  drag.pending = false
  drag.item = nil
  drag.srcWin, drag.srcCol, drag.srcRow, drag.srcLayer = nil, nil, nil, nil
  drag.srcStackIndex = nil
  drag.copyMode = false
  drag.tileGroup = nil
  drag.srcTemporarilyCleared = false
  tileClick = { active = false }
end

local function handleResizeEnd(button, x, y, fwin)
  return MouseWindowChromeController.handleResizeEnd(button, x, y, fwin)
end

local function handleWindowDragEnd(button, x, y, fwin)
  return MouseWindowChromeController.handleWindowDragEnd(button, x, y, fwin)
end

local function handleSpriteDragEnd()
  if SpriteController.isDragging() then
    if spriteClick and spriteClick.active and not spriteClick.moved and spriteClick.ctrlSelection then
      -- Ctrl+click without drag is used for additive selection.
      -- Cancel copy-drag side effects (temporary clones) and keep the original selection.
      SpriteController.endDrag()

      local win = spriteClick.win
      local layerIndex = spriteClick.layerIndex
      local targetIndex = spriteClick.targetIndex
      local layer = win and win.layers and layerIndex and win.layers[layerIndex] or nil
      if layer and layer.kind == "sprite" then
        local indices = SpriteController.getSelectedSpriteIndicesInOrder(layer)
        local hasTarget = false
        for _, idx in ipairs(indices) do
          if idx == targetIndex then
            hasTarget = true
            break
          end
        end
        if not hasTarget and targetIndex then
          indices[#indices + 1] = targetIndex
          SpriteController.setSpriteSelection(layer, indices)
        end
        layer.selectedSpriteIndex = targetIndex
        layer.hoverSpriteIndex = targetIndex
      end

      spriteClick = { active = false }
      return true
    end

    -- Copy mode is decided when drag starts (Ctrl+click/drag).
    -- Releasing Ctrl before mouse-up should not cancel copy.
    local app = ctx and ctx.app
    local undoRedo = app and app.undoRedo
    SpriteController.finishDrag(nil, undoRedo)
    markUnsaved("sprite_move")

    if spriteClick and spriteClick.active and not spriteClick.moved then
      local win = spriteClick.win
      local layerIndex = spriteClick.layerIndex
      local targetIndex = spriteClick.targetIndex
      local layer = win and win.layers and layerIndex and win.layers[layerIndex] or nil
      if layer and layer.kind == "sprite" then
        local target = layer.items and layer.items[targetIndex]
        if target and target.removed ~= true then
          SpriteController.setSpriteSelection(layer, { targetIndex })
          layer.selectedSpriteIndex = targetIndex
          layer.hoverSpriteIndex = targetIndex
        end
      end
    end

    spriteClick = { active = false }
    return true
  end
  spriteClick = { active = false }
  return false
end

local function handleSpriteCtrlToggleDeselect()
  if spriteClick and spriteClick.active and not spriteClick.moved and spriteClick.ctrlToggleDeselect then
    local win = spriteClick.win
    local layerIndex = spriteClick.layerIndex
    local targetIndex = spriteClick.targetIndex
    local layer = win and win.layers and layerIndex and win.layers[layerIndex] or nil
    if layer and layer.kind == "sprite" then
      SpriteController.toggleSpriteSelection(layer, targetIndex)
      layer.hoverSpriteIndex = layer.selectedSpriteIndex
    end
    spriteClick = { active = false }
    return true
  end
  return false
end

local function handleClickCancel(button)
  if button == 1 and drag and drag.pending and not drag.active then
    if tileClick and tileClick.active and not tileClick.moved then
      if tileClick.ctrlToggleDeselect then
        MultiSelectController.toggleTileCellToSelection(
          tileClick.win, tileClick.layerIdx, tileClick.col, tileClick.row, false)
      else
        MultiSelectController.clearTileMultiSelection(tileClick.win, tileClick.layerIdx)
        if tileClick.win and tileClick.win.setSelected then
          tileClick.win:setSelected(tileClick.col, tileClick.row, tileClick.layerIdx)
        end
      end
    end
    clearDragState()
    return true
  end
  return false
end

local function handleTileDrop(x, y, wm)
  return MouseTileDropController.handleTileDrop({
    ctx = ctx,
    drag = drag,
    clearDragState = clearDragState,
    markUnsaved = markUnsaved,
    isSpriteLayerDropBlocked = isSpriteLayerDropBlocked,
  }, x, y, wm)
end

local function finishPixelSelection(x, y, button)
  if button ~= 1 then return false end
  local PixelSel = require("controllers.game_art.sketch_canvas_pixel_selection_controller")
  local win = ctx and ctx.wm and ctx.wm():getFocus() or nil
  local sel = PixelSel.getSelection(win)
  if not sel then
    return false
  end
  if sel.moveDrag then
    PixelSel.endMove(win)
    return true
  end
  if sel.dragging then
    PixelSel.commitDrag(win)
    return true
  end
  return false
end

local function setEditLastPointFromScreen(win, x, y)
  if not (win and win.toGridCoords) then
    return
  end
  local ok, col, row, lx, ly = win:toGridCoords(x, y)
  if not ok then
    return
  end
  win.editLastPoint = {
    x = col * (win.cellW or 8) + math.floor(lx or 0),
    y = row * (win.cellH or 8) + math.floor(ly or 0),
  }
end

local function finishEditShape(x, y, button)
  if button ~= 1 then return false end
  local win = ctx and ctx.wm and ctx.wm():getFocus() or nil
  if not (win and win.editShapeDrag) then
    return false
  end

  local shape = win.editShapeDrag
  win.editShapeDrag = nil
  local BrushController = require("controllers.input_support.brush_controller")
  local app = ctx and ctx.app or nil
  if not (app and app.undoRedo) then
    return false
  end

  if shape.kind ~= "rect_or_line" then
    return false
  end

  local endX = shape.currentX or shape.startX
  local endY = shape.currentY or shape.startY

  if shape.moved then
    app.undoRedo:startPaintEvent()
    local ok = BrushController.fillRect(app, win, shape.startX, shape.startY, endX, endY, false)
    if ok then
      app.undoRedo:finishPaintEvent()
    else
      app.undoRedo:cancelPaintEvent()
    end
    -- Anchor even when the fill changed no pixels (same-color fill).
    win.editLastPoint = { x = endX, y = endY }
    return true
  end

  if win.editLastPoint then
    app.undoRedo:startPaintEvent()
    local ok = BrushController.drawLine(app, win, win.editLastPoint.x, win.editLastPoint.y, endX, endY, false)
    if ok then
      app.undoRedo:finishPaintEvent()
    else
      app.undoRedo:cancelPaintEvent()
    end
  end
  -- Always update the Shift line/rect anchor to this click (including same-color / empty strokes).
  win.editLastPoint = { x = endX, y = endY }

  return true
end

function M.mousereleased(x, y, button)
  local wm = ctx.wm()
  local fwin = wm:getFocus()

  -- Handle toolbar releases first (for the focused window)
  if handleToolbarRelease(button, x, y, wm) then
    logRoute("mousereleased", "toolbar_release", x, y, button, fwin)
    return
  end

  if finishPixelSelection(x, y, button) then
    logRoute("mousereleased", "pixel_selection", x, y, button, fwin)
    return
  end

  if finishEditShape(x, y, button) then
    logRoute("mousereleased", "edit_shape", x, y, button, fwin)
    return
  end

  -- Finish undo/redo paint event if we were painting
  if ctx.getMode() == "edit" and ctx.getPainting() and ctx.app and ctx.app.undoRedo then
    if not ctx.app.undoRedo:finishPaintEvent() then
      -- No pixels changed (e.g. same-color click); drop the empty event.
      ctx.app.undoRedo:cancelPaintEvent()
    end
    -- Still register the click as the Shift line/rect anchor.
    setEditLastPointFromScreen(fwin, x, y)
    ctx.setPainting(false)
  end

  -- Clear tile paint state on mouse release
  if tilePaintState then
    tilePaintState.active = false
    tilePaintState.lastCol = nil
    tilePaintState.lastRow = nil
  end

  if handleSpriteCtrlToggleDeselect() then logRoute("mousereleased", "sprite_ctrl_toggle_deselect", x, y, button, fwin); return end
  if SpriteController.finishSpriteMarquee(x, y) then logRoute("mousereleased", "finish_sprite_marquee", x, y, button, fwin); return end
  if MultiSelectController.finishTileMarquee(x, y) then logRoute("mousereleased", "finish_tile_marquee", x, y, button, fwin); return end
  local resizeEnded = handleResizeEnd(button, x, y, fwin)
  local windowDragEnded = handleWindowDragEnd(button, x, y, fwin)
  local spriteDragEnded = handleSpriteDragEnd()
  if SpriteOriginDrag.finishRelease(ctx, button, x, y, ctx and ctx.app) then
    logRoute("mousereleased", "sprite_origin_drag", x, y, button, fwin)
    return
  end
  if handleColorPickRelease(button, x, y) then logRoute("mousereleased", "color_pick_click", x, y, button, fwin); return end
  if handleContextMenuRelease(button, x, y) then logRoute("mousereleased", "context_menu_release", x, y, button, fwin); return end
  if resizeEnded then logRoute("mousereleased", "resize_end", x, y, button, fwin); return end
  if windowDragEnded then logRoute("mousereleased", "window_drag_end", x, y, button, fwin); return end
  if spriteDragEnded then logRoute("mousereleased", "sprite_drag_end", x, y, button, fwin); return end
  if handleClickCancel(button) then logRoute("mousereleased", "click_cancel", x, y, button, fwin); return end
  if handleTileDrop(x, y, wm) then logRoute("mousereleased", "tile_drop", x, y, button, fwin); return end

  -- Forward regular releases to the window under cursor
  local win = wm:windowAt(x, y)
  if win and win.mousereleased then
    win:mousereleased(x, y, button)
    logRoute("mousereleased", "window_forward", x, y, button, win)
    return
  end
  logRoute("mousereleased", "unhandled", x, y, button, fwin)
end

function M.wheelmoved(dx, dy)
  local handled = MouseWheelController.handleWheel({ ctx = ctx, utils = utils }, dx, dy)
  logRoute("wheelmoved", handled and "mouse_wheel_controller" or "unhandled", dx, dy, "wheel", getFocusedWindowSafe())
  return handled
end

function M.drawOverlay()
  return MouseOverlayController.drawOverlay({
    ctx = ctx,
    drag = drag,
    isSpriteLayerDropBlocked = isSpriteLayerDropBlocked,
  })
end

function M.getTooltipCandidate(x, y)
  if not (ctx and ctx.wm and MouseTileDropController.getHoverTooltipCandidate) then
    return nil
  end
  local dropCand = MouseTileDropController.getHoverTooltipCandidate({
    ctx = ctx,
    drag = drag,
    isSpriteLayerDropBlocked = isSpriteLayerDropBlocked,
  }, x, y, ctx.wm())
  if dropCand then
    return dropCand
  end
  return ChrBankUiHelpers.hoverTooltipCandidate(ctx, drag, x, y)
end

function M.getTileMarquee()
  return MultiSelectController.getTileMarquee()
end

return M
