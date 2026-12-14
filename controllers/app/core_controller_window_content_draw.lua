-- core_controller_window_content_draw.lua
-- Window tile/layer content, drop shadows, and workspace window drawing.

local ResolutionController = require("controllers.app.resolution_controller")
local AppTopToolbarController = require("controllers.app.app_top_toolbar_controller")
local PaletteLinkRenderController = require("controllers.palette.palette_link_render_controller")
local WindowLinkVisualController = require("controllers.window.window_link_visual_controller")
local ShaderPaletteController = require("controllers.palette.shader_palette_controller")
local SpriteController = require("controllers.sprite.sprite_controller")
local GridModeUtils = require("controllers.grid_mode_utils")
local WindowCaps = require("controllers.window.window_capabilities")
local UserInput = require("controllers.input")
local colors = require("app_colors")
local CanvasSpace = require("utils.canvas_space")
local CrtLayerViz = require("controllers.crt.crt_layer_viz")
local UiScale = require("ui.ui_scale")
local GridOverlayMetrics = require("controllers.window.grid_overlay_metrics")
local ReferenceBackgroundController = require("controllers.window.reference_background_controller")
local Shared = require("controllers.app.core_controller_shared")
local ModalPanelUtils = require("ui.modals.panel_modal_utils")
local PpuRange = require("controllers.app.ppu_frame_range_helpers")
local BankViewController = require("controllers.chr.bank_view_controller")
local PaletteActivationController = require("controllers.palette.palette_activation_controller")
local SpriteLayerDraw = require("ui.windows_system.sprite_layer_draw")
local NametableHelpers = require("ui.windows_system.ppu_frame_nametable_helpers")

local WINDOW_SHADOW_OFFSET_X = 2
local WINDOW_SHADOW_OFFSET_Y = 2

return function(AppCoreController)
local function getActiveGlobalPaletteBgColor(wm)
  return PaletteActivationController.getBackgroundColor(wm)
end

local function getRomPaletteBgColorForWindow(win, wm)
  local layers = win.layers
  if not layers then
    return nil
  end

  -- Find the first layer with paletteData.winId
  for _, L in ipairs(layers) do
    local pd = L.paletteData
    if pd and pd.winId then
      local paletteWin = wm:findWindowById(pd.winId)
      if paletteWin and paletteWin.getFirstColor then
        local c = paletteWin:getFirstColor()
        -- getFirstColor() already returns a color table consistent with app_colors
        return c
      end
      -- We only expect one such layer, so we can stop looking
      break
    end
  end

  return nil
end

-- One quad per window instead of 2 fill rects per visible cell (12k+ draws on large chess grids).
local chessGridShader = love.graphics.newShader([[
extern vec2 u_origin;
extern vec2 u_step;

vec4 effect(vec4 color, Image tex, vec2 texCoord, vec2 screenCoord)
{
    float stepx = max(u_step.x, 1.0);
    float stepy = max(u_step.y, 1.0);
    vec2 rel = screenCoord - u_origin;
    float cx = floor(rel.x / stepx);
    float cy = floor(rel.y / stepy);
    float parity = mod(cx + cy, 2.0);
    if (parity < 0.0) {
        parity += 2.0;
    }
    if (parity < 0.5) {
        return color;
    }
    return vec4(0.0, 0.0, 0.0, 0.0);
}
]])

local function renderWindowChessPattern(window)
  if not window or window._collapsed then
    return
  end
  local grid = (window.getDisplayGridMetrics and window:getDisplayGridMetrics()) or {
    baseCellW = window.cellW or 8,
    baseCellH = window.cellH or 8,
    cellW = window.cellW or 8,
    cellH = window.cellH or 8,
    rowStride = 1,
  }
  local zoom = (window.getZoomLevel and window:getZoomLevel()) or window.zoom or 1
  local stepX = (grid.cellW or 8) * zoom
  local stepY = GridOverlayMetrics.overlayVerticalPeriodNes(window, grid) * zoom
  if stepX <= 0 or stepY <= 0 then
    return
  end

  local sx, sy, sw, sh = window:getInsetContentScreenRect()
  if not (sx and sy and sw and sh) or sw <= 0 or sh <= 0 then
    return
  end

  -- Match drawGrid: origin is inset content minus full scroll (not modulo) so cell
  -- parity follows grid indices when scrolling 8x16 bands by half a checker cell.
  local cellW = grid.cellW or 8
  local cellH = grid.cellH or 8
  local originX = sx - (window.scrollCol or 0) * cellW * zoom
  local originY = sy - (window.scrollRow or 0) * cellH * zoom

  local checkerAlpha = 0.1
  if ResolutionController.canvasCrtShaderEnabled == true
      and (ResolutionController.canvasCrtFilterKind or "crt") == "composite" then
    checkerAlpha = 0.2
  end

  love.graphics.push("all")
  CanvasSpace.setScissorFromContentRect(sx, sy, sw, sh)
  love.graphics.setShader(chessGridShader)
  local ox, oy = love.graphics.transformPoint(originX, originY)
  chessGridShader:send("u_origin", { ox, oy })
  chessGridShader:send("u_step", { stepX, stepY })
  love.graphics.setColor(1, 1, 1, checkerAlpha)
  love.graphics.rectangle("fill", sx, sy, sw, sh)
  love.graphics.pop()
end

local linesGridShader = love.graphics.newShader([[
extern vec2 u_origin;
extern vec2 u_step;
extern number u_thickness;

vec4 effect(vec4 color, Image tex, vec2 texCoord, vec2 screenCoord)
{
    float stepx = max(u_step.x, 1.0);
    float stepy = max(u_step.y, 1.0);
    float t = max(u_thickness, 1.0);
    vec2 rel = screenCoord - u_origin;
    float mx = mod(rel.x, stepx);
    float my = mod(rel.y, stepy);

    bool onLine = (mx <= t) || (stepx - mx <= t) || (my <= t) || (stepy - my <= t);
    if (!onLine) {
        return vec4(0.0, 0.0, 0.0, 0.0);
    }
    return Texel(tex, texCoord) * color;
}
]])

local function renderWindowLinesGrid(window)
  if not window or window._collapsed then return end
  local grid = (window.getDisplayGridMetrics and window:getDisplayGridMetrics()) or {
    baseCellW = window.cellW or 8,
    baseCellH = window.cellH or 8,
    cellW = window.cellW or 8,
    cellH = window.cellH or 8,
  }
  local zoom = window.zoom or 1
  local stepX = grid.cellW * zoom
  local vertPeriod = GridOverlayMetrics.overlayVerticalPeriodNes(window, grid)
  local stepY = vertPeriod * zoom
  if stepX <= 0 or stepY <= 0 then return end

  local x, y, w, h = window:getScreenRect()
  local thickness = 1
  local scrollOffsetX = ((window.scrollCol or 0) * (grid.baseCellW or grid.cellW) * zoom) % stepX
  local baseStepY = grid.baseCellH or grid.cellH or 8
  local scrollOffsetY = ((window.scrollRow or 0) * baseStepY * zoom) % stepY

  love.graphics.push("all")
  love.graphics.setShader(linesGridShader)
  local ox, oy = love.graphics.transformPoint(x - scrollOffsetX, y - scrollOffsetY)
  linesGridShader:send("u_origin", { ox, oy })
  linesGridShader:send("u_step", { stepX, stepY })
  linesGridShader:send("u_thickness", thickness)
  local c = colors.gray50
  love.graphics.setColor(c[1], c[2], c[3], 0.5)
  love.graphics.rectangle("fill", x, y, w, h)
  love.graphics.pop()
end

-- Attribute-region grid for PPU frames: gray every 2 tiles (2x2), green every 4 tiles
-- (attr byte 4x4). Major (green) lines replace minor (gray) — never stacked.
local attrGridShader = love.graphics.newShader([[
extern vec2 u_origin;
extern vec2 u_minorStep;
extern vec2 u_majorStep;
extern number u_thickness;
extern vec4 u_minorColor;
extern vec4 u_majorColor;

vec4 effect(vec4 color, Image tex, vec2 texCoord, vec2 screenCoord)
{
    float minx = max(u_minorStep.x, 1.0);
    float miny = max(u_minorStep.y, 1.0);
    float majx = max(u_majorStep.x, 1.0);
    float majy = max(u_majorStep.y, 1.0);
    float t = max(u_thickness, 1.0);
    vec2 rel = screenCoord - u_origin;

    float mx = mod(rel.x, minx);
    float my = mod(rel.y, miny);
    bool onMinor = (mx <= t) || (minx - mx <= t) || (my <= t) || (miny - my <= t);
    if (!onMinor) {
        return vec4(0.0, 0.0, 0.0, 0.0);
    }

    float Mx = mod(rel.x, majx);
    float My = mod(rel.y, majy);
    bool onMajor = (Mx <= t) || (majx - Mx <= t) || (My <= t) || (majy - My <= t);
    return onMajor ? u_majorColor : u_minorColor;
}
]])

local function renderWindowAttrGrid(window)
  if not window or window._collapsed then return end
  local grid = (window.getDisplayGridMetrics and window:getDisplayGridMetrics()) or {
    baseCellW = window.cellW or 8,
    baseCellH = window.cellH or 8,
    cellW = window.cellW or 8,
    cellH = window.cellH or 8,
  }
  local zoom = window.zoom or 1
  local vertPeriod = GridOverlayMetrics.overlayVerticalPeriodNes(window, grid)
  local cellStepX = (grid.cellW or 8) * zoom
  local cellStepY = vertPeriod * zoom
  local minorStepX = cellStepX * 2
  local minorStepY = cellStepY * 2
  local majorStepX = cellStepX * 4
  local majorStepY = cellStepY * 4
  if minorStepX <= 0 or minorStepY <= 0 then return end

  local x, y, w, h = window:getScreenRect()
  local thickness = 1
  local baseStepY = grid.baseCellH or grid.cellH or 8
  local scrollOffsetX = ((window.scrollCol or 0) * (grid.baseCellW or grid.cellW) * zoom) % majorStepX
  local scrollOffsetY = ((window.scrollRow or 0) * baseStepY * zoom) % majorStepY

  local gray = colors.gray50
  local green = colors.green

  love.graphics.push("all")
  love.graphics.setShader(attrGridShader)
  local ox, oy = love.graphics.transformPoint(x - scrollOffsetX, y - scrollOffsetY)
  attrGridShader:send("u_origin", { ox, oy })
  attrGridShader:send("u_minorStep", { minorStepX, minorStepY })
  attrGridShader:send("u_majorStep", { majorStepX, majorStepY })
  attrGridShader:send("u_thickness", thickness)
  attrGridShader:send("u_minorColor", { gray[1], gray[2], gray[3], 0.5 })
  attrGridShader:send("u_majorColor", { green[1], green[2], green[3], 0.65 })
  love.graphics.setColor(1, 1, 1, 1)
  love.graphics.rectangle("fill", x, y, w, h)
  love.graphics.pop()
end

-- Helper to decode palette number from PPU attribute bytes for a given tile position
local function getPaletteFromAttrBytes(attrBytes, cols, tileCol, tileRow)
  if not attrBytes or #attrBytes == 0 then return nil end
  
  -- Each attribute byte covers a 4x4 tile area
  local attrCols = math.floor(cols / 4)  -- typically 8 for 32 cols
  
  -- Which attribute byte covers this tile?
  local attrCol = math.floor(tileCol / 4)
  local attrRow = math.floor(tileRow / 4)
  local attrIndex = attrRow * attrCols + attrCol + 1  -- 1-based index
  
  if attrIndex < 1 or attrIndex > #attrBytes then return nil end
  
  local attrByte = attrBytes[attrIndex] or 0
  
  -- Determine which quadrant of the 4x4 area this tile is in
  local localCol = tileCol % 4  -- 0-3
  local localRow = tileRow % 4  -- 0-3
  
  local quadrant
  if localRow < 2 then
    -- Top half
    if localCol < 2 then
      quadrant = "topLeft"      -- bits 0-1
    else
      quadrant = "topRight"     -- bits 2-3
    end
  else
    -- Bottom half
    if localCol < 2 then
      quadrant = "bottomLeft"   -- bits 4-5
    else
      quadrant = "bottomRight"  -- bits 6-7
    end
  end
  
  -- Extract palette index (0-3) from the attribute byte
  local palIndex = 0
  if quadrant == "topLeft" then
    palIndex = attrByte % 4
  elseif quadrant == "topRight" then
    palIndex = math.floor((attrByte % 16) / 4)
  elseif quadrant == "bottomLeft" then
    palIndex = math.floor((attrByte % 64) / 16)
  else -- bottomRight
    palIndex = math.floor(attrByte / 64)
  end
  
  -- Convert 0-based palette index to 1-based palette number (1-4)
  return palIndex + 1
end

-- Draw attribute mode visualization for PPU frames and sketch canvases.
-- Shows colored squares based on attribute bytes where each 2x2 quadrant shares a palette
local function drawTileInAttrMode(app, w, layer, col, row, x, y, cw, ch, layerOpacity)
  if not (w.nametableAttrBytes and layer) then
    return false
  end

  local palNum = getPaletteFromAttrBytes(w.nametableAttrBytes, w.cols, col, row)
  if not palNum then
    return false
  end

  -- Get all 4 RGB colors from the palette
  local paletteColors = ShaderPaletteController.getPaletteColors(
    layer,
    palNum,
    app.appEditState and app.appEditState.romRaw
  )
  
  if not paletteColors then
    return false
  end

  -- Determine position within the 2x2 quadrant that shares this palette
  -- The 4x4 attribute area is divided into 4 quadrants of 2x2 tiles each
  local localColIn4x4 = col % 4  -- 0-3
  local localRowIn4x4 = row % 4  -- 0-3
  
  -- Position within the 2x2 quadrant (0-1 for both)
  local posInQuadX = localColIn4x4 % 2  -- 0 or 1
  local posInQuadY = localRowIn4x4 % 2  -- 0 or 1
  
  -- Color index within the palette (1-4)
  -- Top-left (0,0): 1, Top-right (1,0): 2, Bottom-left (0,1): 3, Bottom-right (1,1): 4
  local colorIndex = posInQuadY * 2 + posInQuadX + 1
  
  -- Get the RGB color for this position
  local rgb = paletteColors[colorIndex]
  if rgb then
    love.graphics.setColor(rgb[1] or 0, rgb[2] or 0, rgb[3] or 0, layerOpacity or 1.0)
    love.graphics.rectangle("fill", x, y, cw - 1, ch - 1)
    love.graphics.setColor(colors.white)
    return true
  end

  return false
end

local function windowUsesAttrMode(w, layer)
  return layer and layer.attrMode == true
    and (WindowCaps.isPpuFrame(w) or WindowCaps.isSketchCanvas(w))
end

-- Draw a single tile item with palette application
local function drawTileStackItem(app, w, layer, item, col, row, x, y, idx, li, isPalWindow, layerOpacity)
  if not (item and item.draw) then
    return
  end

  love.graphics.setColor(colors.white)

  if not isPalWindow then
    local layerOpacityOverride = (layer and layer.opacity ~= nil) and layer.opacity or nil
    -- Text glyphs sit on the nametable, so they take that cell's attribute slot
    -- and the nametable layer's palette (ROM link or the active generic palette).
    if layer and layer.kind == "text" and WindowCaps.isPpuFrame(w) then
      local palNum = (w.nametablePaletteNumberAt and w:nametablePaletteNumberAt(col, row)) or 1
      local ntLayer = select(1, NametableHelpers.getNametableLayer(w))
      local paletteLayer = NametableHelpers.getPaletteLayerForRender(w, ntLayer) or ntLayer or layer
      local romRaw = app and app.appEditState and app.appEditState.romRaw
      local codes = ShaderPaletteController.nametableSubpaletteCodes(paletteLayer, palNum, romRaw)
      ShaderPaletteController.applyShader(
        li == w.activeLayer,
        paletteLayer,
        codes,
        layerOpacityOverride,
        { transparentZero = true }
      )
    else
      local overridePalNum = nil
      if layer and layer.paletteNumbers then
        overridePalNum = layer.paletteNumbers[idx]
      end

      ShaderPaletteController.applyLayerItemPalette(
        layer,
        item,
        li == w.activeLayer,
        app.appEditState and app.appEditState.romRaw,
        overridePalNum,
        layerOpacityOverride
      )
    end
  end

  -- Draw the tile itself
  item:draw(x, y, 1)

  if not isPalWindow then
    -- Turn off palette shader before drawing debug text
    ShaderPaletteController.releaseShader()
  end

  ----------------------------------------------------------------
  -- DEBUG: show paletteNumber (1-4) over each tile if present
  ----------------------------------------------------------------
  -- if layer and layer.paletteNumbers then
  --   local palNum = layer.paletteNumbers[idx]
  --   if palNum ~= nil then
  --     -- Small white number with black outline for readability
  --     Text.print(
  --       tostring(palNum),
  --       x + 1,
  --       y + 1,
  --       { outline = true }
  --     )
  --   end
  -- end
  ----------------------------------------------------------------
end

local function drawTileLayerCell(app, w, layer, col, row, x, y, cw, ch, idx, li, isPalWindow, layerOpacity, item)
  local attrMode = windowUsesAttrMode(w, layer)

  if attrMode then
    if drawTileInAttrMode(app, w, layer, col, row, x, y, cw, ch, layerOpacity) then
      return
    end
  end

  if item ~= nil then
    drawTileStackItem(app, w, layer, item, col, row, x, y, idx, li, isPalWindow, layerOpacity)
    love.graphics.setColor(colors.white)
    return
  end

  local stack = w:getStack(col, row, li)
  if stack and #stack > 0 then
    for i = 1, #stack do
      drawTileStackItem(app, w, layer, stack[i], col, row, x, y, idx, li, isPalWindow, layerOpacity)
    end
    love.graphics.setColor(colors.white)
  end
end

local function drawPatternTableRangeHoverOverlay(app, w, layerIndex)
  if not (WindowCaps.isPatternTable(w) and app and app.wm) then
    return
  end
  local layer = w.layers and w.layers[layerIndex]
  local pt = layer and layer.patternTable
  if type(pt) ~= "table" or type(pt.ranges) ~= "table" or #pt.ranges == 0 then
    return
  end

  local gctx = rawget(_G, "ctx")
  local scaledMouse = gctx and gctx.scaledMouse and gctx.scaledMouse() or nil
  if not scaledMouse then
    return
  end
  if Shared.modalBlocksWorkspaceInteractions(app) then
    return
  end
  if Shared.pointerOverOpenContextMenu(app, scaledMouse.x, scaledMouse.y) then
    return
  end 
  local topWin = (app.wm.getTopInteractiveSurfaceWindowAt and app.wm:getTopInteractiveSurfaceWindowAt(scaledMouse.x, scaledMouse.y))
    or (app.wm.windowAt and app.wm:windowAt(scaledMouse.x, scaledMouse.y))
  if topWin ~= w then
    return
  end

  local ok, hoverCol, hoverRow = w:toGridCoords(scaledMouse.x, scaledMouse.y)
  if not ok then
    return
  end

  local cols = math.max(1, math.floor(tonumber(w.cols) or 16))
  local rows = math.max(1, math.floor(tonumber(w.rows) or 16))
  local hoverPos = hoverRow * cols + hoverCol
  local layoutMode = layer and layer.mode or "8x8"
  local hoverLogical = BankViewController.chrOrderingIndexForGridPos(layoutMode, hoverPos)
  local startL, endL = PpuRange.patternLogicalSpanContainingIndex(pt, hoverLogical)
  if startL == nil or endL == nil then
    return
  end

  local cw = w.cellW or 8
  local ch = w.cellH or 8
  local grid = w.getDisplayGridMetrics and w:getDisplayGridMetrics(layerIndex) or {}
  cw = grid.cellW or cw
  ch = grid.cellH or ch
  local baseCh = grid.baseCellH or w.cellH or 8
  local pattern16 = PpuRange.patternTableUses8x16TileLayout(layer)
  local sx, sy, sw, sh = w:getInsetContentScreenRect()
  local z = (w.getZoomLevel and w:getZoomLevel()) or w.zoom or 1
  local vC0 = w.scrollCol or 0
  local vR0 = w.scrollRow or 0
  local vC1 = math.min(cols - 1, vC0 + (w.visibleCols or cols) - 1)
  local vR1 = math.min(rows - 1, vR0 + (w.visibleRows or rows) - 1)

  love.graphics.push()
  local ox, oy = w:getContentScreenOrigin()
  love.graphics.translate(ox, oy)
  love.graphics.scale(z, z)
  CanvasSpace.setScissorFromContentRect(sx, sy, sw, sh)
  love.graphics.translate(-(w.scrollCol or 0) * cw, -(w.scrollRow or 0) * baseCh)

  love.graphics.setColor(1, 1, 1, 0.14)
  if pattern16 then
    -- Nominal grid stays 8×8 CHR lines; 8×16 mode shows one translucent band per column pair (matches chess/lines).
    local r = vR0
    if r % 2 == 1 then
      for col = vC0, vC1 do
        local gridPos = r * cols + col
        local logical = BankViewController.chrOrderingIndexForGridPos(layoutMode, gridPos)
        if logical >= startL and logical <= endL then
          love.graphics.rectangle("fill", col * cw, r * baseCh, cw, baseCh)
        end
      end
      r = r + 1
    end
    while r + 1 <= vR1 do
      for col = vC0, vC1 do
        local log0 = BankViewController.chrOrderingIndexForGridPos(layoutMode, r * cols + col)
        local log1 = BankViewController.chrOrderingIndexForGridPos(layoutMode, (r + 1) * cols + col)
        if (log0 >= startL and log0 <= endL) or (log1 >= startL and log1 <= endL) then
          love.graphics.rectangle("fill", col * cw, r * baseCh, cw, 2 * baseCh)
        end
      end
      r = r + 2
    end
    if r == vR1 then
      for col = vC0, vC1 do
        local gridPos = r * cols + col
        local logical = BankViewController.chrOrderingIndexForGridPos(layoutMode, gridPos)
        if logical >= startL and logical <= endL then
          love.graphics.rectangle("fill", col * cw, r * baseCh, cw, baseCh)
        end
      end
    end
  else
    for row = vR0, vR1 do
      for col = vC0, vC1 do
        local gridPos = row * cols + col
        local logical = BankViewController.chrOrderingIndexForGridPos(layoutMode, gridPos)
        if logical >= startL and logical <= endL then
          love.graphics.rectangle("fill", col * cw, row * baseCh, cw, baseCh)
        end
      end
    end
  end
  love.graphics.setColor(colors.white)

  love.graphics.pop()
  love.graphics.setScissor()
end

local function drawTileLayer(app, w, layerIndex, isFocused)
  local isPalWindow = WindowCaps.isGlobalPaletteWindow(w)
  local isPPUFrame = WindowCaps.isPpuFrame(w)
  local layer = w.layers and w.layers[layerIndex]
  if layer and layer.kind == "text" and w.syncTextLayerTiles then
    w:syncTextLayerTiles(app, layerIndex)
  end
  local attrMode = windowUsesAttrMode(w, layer)
  if isPPUFrame and not attrMode then
    local PatternLayerGate = require("controllers.window.pattern_layer_gate")
    -- Prefer frequency shadow whenever CHR pattern mapping is unusable (unlinked,
    -- incomplete, or linked window closed). Do not blit a stale nametable canvas.
    if PatternLayerGate.shouldDrawNametableShadow(w, layerIndex) then
      if w.drawNametableFrequencyShadow then
        w:drawNametableFrequencyShadow(layerIndex)
      end
      return
    end
    if w.isPatternTableInteractionLocked and w:isPatternTableInteractionLocked(layerIndex) then
      return
    end
  end

  if isPPUFrame and not attrMode and w.drawNametableLayerCanvas then
    local handledCanvas = w:drawNametableLayerCanvas(layerIndex)
    if handledCanvas then
      return
    end
  end

  if not isPPUFrame and layer and layer.kind == "tile" and w.drawTileLayerCanvas then
    local handledLayoutCanvas = w:drawTileLayerCanvas(app, layerIndex)
    if handledLayoutCanvas then
      local activeLi = (w.getActiveLayerIndex and w:getActiveLayerIndex()) or w.activeLayer or 1
      if WindowCaps.isPatternTable(w) and layerIndex == activeLi then
        drawPatternTableRangeHoverOverlay(app, w, layerIndex)
      end
      return
    end
  end

  if isPPUFrame and not attrMode and w.drawVisibleNametableCells then
    local handled = w:drawVisibleNametableCells(function(col, row, x, y, cw, ch, li, layerOpacity, item, zeroBasedIdx)
      drawTileLayerCell(app, w, layer, col, row, x, y, cw, ch, zeroBasedIdx, li, isPalWindow, layerOpacity, item)
    end, layerIndex)
    if handled then
      return
    end
  end

  w:drawGrid(function(col, row, x, y, cw, ch, li, layerOpacity)
    local idx = row * w.cols + col
    local currentLayer = w.layers and w.layers[li]
    drawTileLayerCell(app, w, currentLayer, col, row, x, y, cw, ch, idx, li, isPalWindow, layerOpacity)
  end, isFocused, layerIndex)
end

local function drawCanvasLayer(app, w, layerIndex, isFocused)
  local layer = w.layers and w.layers[layerIndex]
  local canvas = layer and layer.canvas or nil
  if not canvas then
    return false
  end

  -- Sketch attribute view (A): same quadrant color map as PPU nametable attr mode.
  if WindowCaps.isSketchCanvas(w) and windowUsesAttrMode(w, layer) then
    local SketchPalette = require("controllers.game_art.sketch_canvas_palette_controller")
    SketchPalette.ensureAttrBytes(w)
    w:drawGrid(function(col, row, x, y, cw, ch, li, layerOpacity)
      drawTileInAttrMode(app, w, layer, col, row, x, y, cw, ch, layerOpacity)
    end, isFocused, layerIndex)
    return true
  end

  local SketchCanvasPackController = nil
  local sketchTileModeUnlinked = false
  if WindowCaps.isSketchCanvas(w) then
    SketchCanvasPackController = require("controllers.game_art.sketch_canvas_pack_controller")
    local mode = (app and app.mode) or "tile"
    if mode == "tile"
      and not SketchCanvasPackController.resolveLinkedPatternTable(w, app and app.wm)
    then
      -- Unlinked in tile mode: empty view (paint is Edit-mode only).
      sketchTileModeUnlinked = true
    end
  end

  -- Sketch tile mode: compose from packed nametable + pool samples; keep paint canvas intact.
  if (not sketchTileModeUnlinked) and WindowCaps.isSketchReflectNametable(w) then
    SketchCanvasPackController = SketchCanvasPackController
      or require("controllers.game_art.sketch_canvas_pack_controller")
    local reflectCanvas = SketchCanvasPackController.getReflectDisplayCanvas(w)
    if reflectCanvas then
      canvas = reflectCanvas
    end
  end

  local layerOpacity = (layer and layer.opacity ~= nil) and layer.opacity or 1.0
  local sx, sy, sw, sh = w:getInsetContentScreenRect()

  love.graphics.push()
  local ox, oy = w:getContentScreenOrigin()
  love.graphics.translate(ox, oy)
  local z = (w.getZoomLevel and w:getZoomLevel()) or w.zoom or 1
  love.graphics.scale(z, z)
  local scrollPxX, scrollPxY = 0, 0
  if type(w.getCanvasScrollPixels) == "function" then
    scrollPxX, scrollPxY = w:getCanvasScrollPixels()
  else
    scrollPxX = (w.scrollCol or 0) * (w.cellW or 8)
    scrollPxY = (w.scrollRow or 0) * (w.cellH or 8)
  end
  if scrollPxX ~= 0 or scrollPxY ~= 0 then
    love.graphics.translate(-scrollPxX, -scrollPxY)
  end
  CanvasSpace.setScissorFromContentRect(sx, sy, sw, sh)

  local romRaw = app.appEditState and app.appEditState.romRaw
  local useAttrPalette = false
  if WindowCaps.isSketchCanvas(w) and not sketchTileModeUnlinked then
    local SketchPalette = require("controllers.game_art.sketch_canvas_palette_controller")
    useAttrPalette = SketchPalette.getLinkedSketchPalette(w, app.wm) ~= nil
  end

  if sketchTileModeUnlinked then
    local SketchPalette = require("controllers.game_art.sketch_canvas_palette_controller")
    local Palettes = require("palettes")
    local code = SketchPalette.DEFAULT_BROWN_CODES[1] or "07"
    local linkedPal = SketchPalette.getLinkedSketchPalette(w, app and app.wm)
    if linkedPal and linkedPal.codes2D and linkedPal.codes2D[0] and linkedPal.codes2D[0][0] then
      code = linkedPal.codes2D[0][0]
    end
    local rgb = (Palettes.smooth_fbx and Palettes.smooth_fbx[code]) or { 0.33, 0.2, 0.08 }
    love.graphics.setColor(rgb[1] or 1, rgb[2] or 1, rgb[3] or 1, layerOpacity)
    love.graphics.rectangle(
      "fill",
      0,
      0,
      canvas.width or (w.cols or 32) * (w.cellW or 8),
      canvas.height or (w.rows or 30) * (w.cellH or 8)
    )
    love.graphics.setColor(colors.white)
  elseif useAttrPalette and canvas.drawRegion then
    local SketchDisplay = require("controllers.game_art.sketch_canvas_display_controller")
    SketchDisplay.drawAttrPalettized(app, w, canvas, layer, layerOpacity, romRaw)
  elseif WindowCaps.isSketchCanvas(w) then
    -- No linked sketch palette (unlinked or closed): default brown ramp in edit and tile mode.
    local SketchPalette = require("controllers.game_art.sketch_canvas_palette_controller")
    local brown = SketchPalette.DEFAULT_BROWN_CODES
    ShaderPaletteController.applyShader(true, layer, brown, layerOpacity, { transparentZero = false })
    canvas:draw(0, 0, 1)
    ShaderPaletteController.releaseShader()
  else
    ShaderPaletteController.applyLayerItemPalette(
      layer,
      canvas,
      true,
      romRaw,
      nil,
      layerOpacity
    )
    canvas:draw(0, 0, 1)
    ShaderPaletteController.releaseShader()
  end

  love.graphics.pop()
  love.graphics.setScissor()
  love.graphics.setColor(colors.white)
  return true
end

local function drawChrBankLayer(app, w, layerIndex)
  local controller = app and app.chrBankCanvasController
  if not controller then
    return false
  end

  local layer = w.layers and w.layers[layerIndex]
  local layerOpacity = (layer and layer.opacity ~= nil) and layer.opacity or 1.0
  if layerOpacity <= 0.001 then
    return true
  end

  ShaderPaletteController.applyShader(true, layer, nil, layerOpacity)
  local okImg = controller:drawWindowImage(app.appEditState, w, layerOpacity)
  ShaderPaletteController.releaseShader()
  local okOv = controller:drawWindowDiffOverlay(app.appEditState, w, layerOpacity)
  return okImg and okOv
end

local function isAnimationKind(win)
  return WindowCaps.isAnimationLike(win)
end

local shadowMaskCanvas = nil
local shadowBlurTempCanvas = nil
local shadowCanvasW = 0
local shadowCanvasH = 0

local SHADOW_BLUR_ZERO_EPS = 1e-5

local shadowBlurHShaderCached = nil
local shadowBlurVShaderCached = nil
local shadowBlurShadersAttempted = false

local shadowMaskCompositeShaderCached = nil
local shadowMaskCompositeShaderAttempted = false

local function normalizedWindowShadowBlurT(app)
  local blurT = tonumber(app.windowShadowBlur)
  if blurT == nil then
    blurT = 0.2
  end
  return math.max(0, math.min(1, blurT))
end

local function resolveShadowBlurShaders()
  if shadowBlurShadersAttempted then
    return shadowBlurHShaderCached, shadowBlurVShaderCached
  end
  shadowBlurShadersAttempted = true
  local ok = pcall(require, "shaders")
  if not ok then
    return nil, nil
  end
  shadowBlurHShaderCached = rawget(_G, "windowShadowBlurHShader")
  shadowBlurVShaderCached = rawget(_G, "windowShadowBlurVCompositeShader")
  return shadowBlurHShaderCached, shadowBlurVShaderCached
end

local function resolveWindowShadowMaskCompositeShader()
  if shadowMaskCompositeShaderAttempted then
    return shadowMaskCompositeShaderCached
  end
  shadowMaskCompositeShaderAttempted = true
  local ok = pcall(require, "shaders")
  if not ok then
    return nil
  end
  shadowMaskCompositeShaderCached = rawget(_G, "windowShadowMaskCompositeShader")
  return shadowMaskCompositeShaderCached
end

local function ensureShadowMaskCanvases(app)
  local cw = app.canvas:getWidth()
  local ch = app.canvas:getHeight()
  if shadowMaskCanvas and shadowBlurTempCanvas and shadowCanvasW == cw and shadowCanvasH == ch then
    return true
  end
  if shadowMaskCanvas then
    shadowMaskCanvas:release()
    shadowMaskCanvas = nil
  end
  if shadowBlurTempCanvas then
    shadowBlurTempCanvas:release()
    shadowBlurTempCanvas = nil
  end
  shadowCanvasW = cw
  shadowCanvasH = ch
  shadowMaskCanvas = love.graphics.newCanvas(cw, ch)
  shadowBlurTempCanvas = love.graphics.newCanvas(cw, ch)
  if shadowMaskCanvas and shadowBlurTempCanvas then
    -- Hard mask: nearest avoids bilinear fringe when blitting 1:1 to the blur temp canvas.
    shadowMaskCanvas:setFilter("nearest", "nearest")
    -- Blurred intermediate: keep linear so soft shadows composite smoothly.
    shadowBlurTempCanvas:setFilter("linear", "linear")
    shadowMaskCanvas:setWrap("clamp", "clamp")
    shadowBlurTempCanvas:setWrap("clamp", "clamp")
    return true
  end
  return false
end

--- Header + content + bottom border line (drawBorder uses h+1). Collapsed -> header strip only
--- (`drawBorder` is not used collapsed, so `hh` matches chrome - see branch below).
local function computeWindowChromeShadowRect(w)
  if w._collapsed and type(w.getHeaderRect) == "function" then
    local hx, hy, hw, hh = w:getHeaderRect()
    return hx - 1, hy, hw + 2, hh
  end

  local cx, cy, cw, ch = w:getScreenRect()
  local hx, hy, hw, hh = w:getHeaderRect()
  local left = hx - 1
  local right = cx + cw + 1
  local width = right - left
  -- Match window_rendering_chrome.drawBorder: rectangle("line", cx, cy, cw + 1, ch + 1).
  local height = (cy + ch + 1) - hy
  return left, hy, width, height
end

--- Specialized toolbar bounds when docked on the window (narrow strip above header). Nil if N/A.
local function computeSpecializedToolbarShadowRect(app, w, wm)
  if w._collapsed then
    return nil
  end
  local isFocused = wm and ((wm.windowIsFocused and wm:windowIsFocused(w)) or (wm.getFocus and w == wm:getFocus()))
  if not isFocused or app.separateToolbar == true then
    return nil
  end
  local tb = w.specializedToolbar
  if not tb then
    return nil
  end
  if tb.updateIcons then
    tb:updateIcons()
  end
  if tb.updatePosition then
    tb:updatePosition()
  end
  local drawX = (tonumber(tb.x) or 0) - 1
  local drawY = tonumber(tb.y) or 0
  local drawW = math.max(0, tonumber(tb.w) or 0)
  local drawH = math.max(0, tonumber(tb.h) or 0)
  if drawW <= 0 or drawH <= 0 then
    return nil
  end
  return drawX, drawY, drawW, drawH
end

local function shadowRoundedRadiusForRect(ww, wh)
  local cell = UiScale.menuCellSize()
  local radius = math.min(4, math.floor(cell * 0.25))
  radius = math.min(radius, math.floor(math.min(ww, wh) * 0.5))
  return radius
end

--- Pixel offset for the drop-shadow mask (defaults above; optional app overrides).
local function windowShadowPixelOffsets(app)
  local ox = WINDOW_SHADOW_OFFSET_X
  local oy = WINDOW_SHADOW_OFFSET_Y
  if app then
    if app.windowShadowOffsetX ~= nil then
      ox = tonumber(app.windowShadowOffsetX) or ox
    end
    if app.windowShadowOffsetY ~= nil then
      oy = tonumber(app.windowShadowOffsetY) or oy
    end
  end
  return ox, oy
end

--- Hard-edged rounded rects into the shadow mask (overlap stays opaque via max blend).
local function drawHardShadowRoundedFill(x, y, ww, wh)
  local r = shadowRoundedRadiusForRect(ww, wh)
  love.graphics.rectangle("fill", x, y, ww, wh, r, r)
end

--- Title-bar strip (window header slab): rounded **top** corners only; bottom edge stays sharp so it meets the body
--- (and so blur does not inherit rounded bottom corners from `rectangle(..., r, r)` on the full strip).
--- LOVE angles: 0 = right, clockwise; pie slices use quadrants at top-left / top-right arc centers.
local function drawHardShadowTopRoundedStripFill(x, y, ww, wh)
  if ww <= 0 or wh <= 0 then
    return
  end
  local r = shadowRoundedRadiusForRect(ww, wh)
  if r <= 0 then
    love.graphics.rectangle("fill", x, y, ww, wh)
    return
  end
  r = math.min(r, math.floor(math.min(ww, wh) * 0.5))
  if ww <= 2 * r then
    love.graphics.rectangle("fill", x, y, ww, wh)
    return
  end
  -- Thin strip: avoid `rectangle(..., r, r)` (rounds bottom corners too); blur then corrupts distant corners.
  if wh <= r then
    love.graphics.rectangle("fill", x, y, ww, wh)
    return
  end
  love.graphics.rectangle("fill", x + r, y + r, ww - 2 * r, wh - r)
  love.graphics.rectangle("fill", x, y + r, r, wh - r)
  love.graphics.rectangle("fill", x + ww - r, y + r, r, wh - r)
  love.graphics.rectangle("fill", x + r, y, ww - 2 * r, r)
  love.graphics.arc("fill", "pie", x + r, y + r, r, math.pi, math.pi * 1.5)
  love.graphics.arc("fill", "pie", x + ww - r, y + r, r, math.pi * 1.5, math.pi * 2)
end

--- Integer pixel bounds for shadow mask geometry (fractional window rects blur badly at corners).
local function pixelEnvelope(left, top, width, height)
  local L = math.floor(left + 1e-6)
  local T = math.floor(top + 1e-6)
  local R = math.ceil(left + width - 1e-6)
  local B = math.ceil(top + height - 1e-6)
  return L, T, math.max(0, R - L), math.max(0, B - T)
end

--- Expanded windows: one silhouette = top-rounded header slab + sharp body slab.
--- Header height follows content top (`cy - hy`) so the split matches real chrome; optional 1px vertical
--- overlap removes a twin-rectangle seam after blur (max blend keeps alpha 1).
local function drawExpandedWindowChromeShadowMask(ox, oy, w)
  local left, top, width, fullHeight = computeWindowChromeShadowRect(w)
  local cy = select(2, w:getScreenRect())
  local _, hy = w:getHeaderRect()
  local L, T, W, FH = pixelEnvelope(left, top, width, fullHeight)
  local headerSpanPx = cy - hy
  local hhPx = math.min(FH, math.max(0, math.ceil(headerSpanPx - 1e-9)))
  local bodyPx = FH - hhPx
  local x0 = L + ox
  local y0 = T + oy
  drawHardShadowTopRoundedStripFill(x0, y0, W, hhPx)
  if bodyPx > 0 then
    local overlap = (hhPx > 0) and 1 or 0
    love.graphics.rectangle("fill", x0, y0 + hhPx - overlap, W, bodyPx + overlap)
  end
end

local function drawHardShadowRectsForWindow(app, w, wm)
  local ox, oy = windowShadowPixelOffsets(app)
  ox = math.floor(ox + 1e-6)
  oy = math.floor(oy + 1e-6)
  if w._collapsed and type(w.getHeaderRect) == "function" then
    local left, top, width, height = computeWindowChromeShadowRect(w)
    local L, T, W, H = pixelEnvelope(left, top, width, height)
    drawHardShadowRoundedFill(L + ox, T + oy, W, H)
  else
    drawExpandedWindowChromeShadowMask(ox, oy, w)
  end

  local tx, ty, tw, th = computeSpecializedToolbarShadowRect(app, w, wm)
  if tx then
    local L, T, W, H = pixelEnvelope(tx, ty, tw, th)
    drawHardShadowRoundedFill(L + ox, T + oy, W, H)
  end

  if WindowCaps.isAnyPaletteWindow(w) then
    local stripRects = w:getSelectionStripShadowRectsCanvas(wm)
    local r1 = stripRects and stripRects[1]
    local r2 = stripRects and stripRects[2]
    if r1 and r2 then
      local L2, T2, W2, H2 = pixelEnvelope(r2[1], r2[2], r2[3], r2[4])
      local L1, T1, W1, H1 = pixelEnvelope(r1[1], r1[2], r1[3], r1[4])
      love.graphics.rectangle("fill", L2 + ox, T2 + oy - 1, W2 + 1, H2 + 2)
      love.graphics.rectangle("fill", L1 + ox - 1, T1 + oy, W1 + 2, H1 + 1)
    end
  end
end

--- Used only when blur slider > 0 (separable Gaussian). At blur 0 we skip blur passes entirely.
local function computeShadowBlurSigma(app)
  local cell = UiScale.menuCellSize()
  local blurT = normalizedWindowShadowBlurT(app)
  local featherMax = math.max(22, math.floor(cell * 2.0))
  -- Map blurT 0->1 to sigma min->max. Do not floor at a large "featherMin": the old
  -- featherMin + (featherMax - featherMin) * blurT made any tiny blurT land near
  -- featherMin * 0.38 (~1+ px sigma), so the first slider tick looked heavily blurred.
  local sigmaMax = math.min(featherMax * 0.38, 12)
  local sigmaMin = 0.25
  return sigmaMin + (sigmaMax - sigmaMin) * blurT
end

local function computeShadowCompositeAlpha(app)
  local themeLight = app.themeMode == "light"
  local baseAlpha = themeLight and 0.26 or 0.4
  local strength = tonumber(app.windowShadowStrength)
  if strength == nil then
    strength = 1
  end
  strength = math.max(0, math.min(1, strength))
  return baseAlpha * strength
end

--- Collect open ContextualMenuController trees (app menus, taskbar main menu, submenus) into the shared mask.
local function drawHardShadowMasksForOpenContextMenus(app, ox, oy)
  local rects = {}
  local function addFrom(menu)
    if menu
      and menu.isVisible
      and menu:isVisible()
      and menu.accumulateVisiblePanelShadowRectsInto
    then
      menu:accumulateVisiblePanelShadowRectsInto(rects)
    end
  end
  for _, key in ipairs(Shared.APP_OVERLAY_CONTEXT_MENU_KEYS) do
    addFrom(app[key])
  end
  if app.taskbar and app.taskbar.menuController then
    addFrom(app.taskbar.menuController)
  end
  if app.taskbar and app.taskbar.kindGroupMenu then
    addFrom(app.taskbar.kindGroupMenu)
  end
  for _, r in ipairs(rects) do
    drawHardShadowRoundedFill(r[1] + ox, r[2] + oy, r[3], r[4])
  end
end

--- Hard mask -> separable blur -> single premultiplied composite (no extra darkening where silhouettes overlap).
local function runBlurredShadowMaskPass(app, maskDrawerFn)
  if app.windowShadowEnabled == false then
    return false
  end

  local strength = tonumber(app.windowShadowStrength)
  if strength == nil then
    strength = 1
  end
  strength = math.max(0, math.min(1, strength))
  if strength <= 0 then
    return false
  end

  local blurT = normalizedWindowShadowBlurT(app)
  local useGaussianBlur = blurT > SHADOW_BLUR_ZERO_EPS

  local blurH, blurV
  local maskComposite
  if useGaussianBlur then
    blurH, blurV = resolveShadowBlurShaders()
    if not blurH or not blurV then
      return false
    end
  else
    maskComposite = resolveWindowShadowMaskCompositeShader()
    if not maskComposite then
      return false
    end
  end

  if not ensureShadowMaskCanvases(app) then
    return false
  end

  local cw, ch = shadowCanvasW, shadowCanvasH
  local sigma = useGaussianBlur and computeShadowBlurSigma(app) or 0
  local shadowAlpha = computeShadowCompositeAlpha(app)

  love.graphics.push("all")
  love.graphics.origin()
  love.graphics.setScissor()
  if love.graphics.setDepthMode then
    love.graphics.setDepthMode("always", false)
  end

  love.graphics.setCanvas(shadowMaskCanvas)
  love.graphics.clear(0, 0, 0, 0)
  if not pcall(function()
    love.graphics.setBlendMode("max", "premultiplied")
  end) then
    love.graphics.setBlendMode("alpha", "premultiplied")
  end
  -- Premultiplied silhouette: RGB stays (0,0,0); only alpha feeds blur/composite (see shaders.lua).
  love.graphics.setColor(0, 0, 0, 1)
  local shadowOx, shadowOy = windowShadowPixelOffsets(app)
  shadowOx = math.floor(shadowOx + 1e-6)
  shadowOy = math.floor(shadowOy + 1e-6)
  maskDrawerFn(shadowOx, shadowOy, cw, ch)

  love.graphics.setBlendMode("alpha", "alphamultiply")

  if useGaussianBlur then
    love.graphics.setCanvas(shadowBlurTempCanvas)
    love.graphics.clear(0, 0, 0, 0)
    love.graphics.setShader(blurH)
    blurH:send("textureSize", { cw, ch })
    blurH:send("sigma", sigma)
    love.graphics.setColor(1, 1, 1, 1)
    love.graphics.draw(shadowMaskCanvas, 0, 0)
    love.graphics.setShader()

    love.graphics.setCanvas(app.canvas)
    love.graphics.setShader(blurV)
    blurV:send("textureSize", { cw, ch })
    blurV:send("sigma", sigma)
    blurV:send("shadowAlpha", shadowAlpha)
    love.graphics.setBlendMode("alpha", "premultiplied")
    love.graphics.setColor(1, 1, 1, 1)
    love.graphics.draw(shadowBlurTempCanvas, 0, 0)
    love.graphics.setShader()
    love.graphics.setBlendMode("alpha", "alphamultiply")
  else
    love.graphics.setCanvas(app.canvas)
    love.graphics.setShader(maskComposite)
    maskComposite:send("shadowAlpha", shadowAlpha)
    love.graphics.setBlendMode("alpha", "premultiplied")
    love.graphics.setColor(1, 1, 1, 1)
    love.graphics.draw(shadowMaskCanvas, 0, 0)
    love.graphics.setShader()
    love.graphics.setBlendMode("alpha", "alphamultiply")
  end

  love.graphics.pop()
  return true
end

--- Grouped taskbar is a centered strip with square bottom corners. Its shadow must follow that
--- rect; the full-canvas bar is only the ungrouped silhouette.
local function drawTaskbarShadowMask(app, shadowOx, shadowOy, cw, ch)
  local tb = app.taskbar
  local tbH = (tb and tonumber(tb.h)) or UiScale.taskbarHeight()
  tbH = math.max(0, tbH)
  if tbH <= 0 then
    return
  end
  local grouped = tb and tb._isTaskbarGroupedByKind and tb:_isTaskbarGroupedByKind()
  local tbW = tb and tonumber(tb.w) or 0
  if grouped and tbW > 0 then
    local L, T, W, H = pixelEnvelope(tb.x or 0, tb.y or (ch - tbH), tbW, tonumber(tb.h) or tbH)
    if W > 0 and H > 0 then
      drawHardShadowTopRoundedStripFill(L + shadowOx, T + shadowOy, W, H)
    end
    return
  end
  local tbY = ch - tbH
  if tbY >= 0 then
    drawHardShadowRoundedFill(shadowOx, tbY + shadowOy, cw, tbH)
  end
end

--- All base silhouettes are rasterized into shadowMaskCanvas first; menus use the same pass as windows/chrome.
local function drawAllWindowShadows(app)
  local wm = app.wm
  if not wm or not wm.getWindows then
    return
  end

  runBlurredShadowMaskPass(app, function(shadowOx, shadowOy, cw, ch)
    for _, w in ipairs(wm:getWindows()) do
      if not w or w._closed or w._minimized or w._groupHidden == true then
        goto shadow_continue
      end
      if WindowCaps.isCrtLens(w) then
        goto shadow_continue
      end
      drawHardShadowRectsForWindow(app, w, wm)
      ::shadow_continue::
    end

    local topH = AppTopToolbarController.getContentOffsetY(app)
    if type(topH) == "number" and topH > 0 then
      drawHardShadowRoundedFill(shadowOx, shadowOy, cw, topH)
    end
    drawTaskbarShadowMask(app, shadowOx, shadowOy, cw, ch)

    drawHardShadowMasksForOpenContextMenus(app, shadowOx, shadowOy)
    WindowLinkVisualController.drawHardShadowMasksForVisibleHandles(app, shadowOx, shadowOy)
  end)
end

local function drawHardShadowMasksForVisibleModals(app, canvas, shadowOx, shadowOy)
  for _, key in ipairs(Shared.APP_MODAL_KEYS_IN_ORDER) do
    local modal = app[key]
    local x, y, w, h = ModalPanelUtils.modalPanelShadowRect(modal, canvas)
    if x then
      local L, T, W, H = pixelEnvelope(x, y, w, h)
      if W > 0 and H > 0 then
        drawHardShadowRoundedFill(L + shadowOx, T + shadowOy, W, H)
      end
    end
  end
end

--- Blurred drop shadows for centered modals (same settings as window shadows; drawn above workspace content).
local function drawAllModalShadows(app)
  if not Shared.anyModalVisible(app) then
    return
  end
  local canvas = app.canvas
  if not canvas then
    return
  end
  runBlurredShadowMaskPass(app, function(shadowOx, shadowOy)
    drawHardShadowMasksForVisibleModals(app, canvas, shadowOx, shadowOy)
  end)
end

local crtLensDrawShaderCached = nil
local crtLensDrawShaderLoadAttempted = false

local function resolveCrtLensDrawShader()
  if crtLensDrawShaderCached ~= nil or crtLensDrawShaderLoadAttempted then
    return crtLensDrawShaderCached
  end
  crtLensDrawShaderLoadAttempted = true
  local ok = pcall(require, "shaders")
  if not ok then
    return nil
  end
  crtLensDrawShaderCached = rawget(_G, "crtShader")
  return crtLensDrawShaderCached
end

--- Full in-canvas CRT visualization (default). Legacy post-render sampling uses chrome-only + overlay flag.
local function drawCrtLensVisualizerWindow(app, w, wm)
  PaletteLinkRenderController.drawSourcePaletteProxyForWindow(app, w)

  local isFocused = (wm.windowIsFocused and wm:windowIsFocused(w)) or (w == wm:getFocus())
  local isCollapsed = w._collapsed or false

  if isCollapsed then
    w:drawHeader(isFocused)
    if w.headerToolbar then
      w.headerToolbar:draw()
    end
    return
  end

  local sx, sy, sw, sh = w:getScreenRect()
  local refs = w.crtRefLayers or {}
  if #refs == 0 then
    local bg = isFocused and colors:focusedChromeColor() or colors:chromeBackgroundUnfocused()
    love.graphics.setColor(bg)
    love.graphics.rectangle("fill", sx, sy, sw, sh)
    love.graphics.setColor(isFocused and colors:chromeTextIconsColorFocused() or colors:chromeTextIconsColorNonFocused())
    if app.font then
      love.graphics.setFont(app.font)
    end
    love.graphics.print("Right-click to add a layer", sx + 8, sy + 10)
    love.graphics.setColor(colors.white)
  else
    local scratch = ResolutionController:_ensureCrtLensScratchCanvas()
    if scratch then
      CrtLayerViz.compositeRefsOntoScratch(app, wm, scratch, w)
      local shader = resolveCrtLensDrawShader()
      local dist
      if ResolutionController.canvasCrtFlat then
        dist = 0
      elseif type(w.crtVizDistortion) == "number" then
        dist = w.crtVizDistortion
      elseif type(app.crtDistortionSetting) == "number" then
        dist = app.crtDistortionSetting
      else
        dist = ResolutionController:getCanvasCrtDistortion() or 0.1
      end

      if shader then
        love.graphics.setShader(shader)
        shader:send("inputSize", { 256, 240 })
        shader:send("textureSize", { 256, 240 })
        shader:send("outputSize", { sw, sh })
        shader:send("distortion", dist)
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(scratch, sx, sy, 0, sw / 256, sh / 240)
        love.graphics.setShader()
      else
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(scratch, sx, sy, 0, sw / 256, sh / 240)
      end
      love.graphics.setColor(colors.white)
    end
  end

  w:drawResizeHandle(isFocused, ResolutionController:getScaledMouse(true), app.neverShowResizeHandle == true)

  if w.drawSelectionOverlays then
    w:drawSelectionOverlays(isFocused)
  end

  w:drawLayerLabelInContent(isFocused)

  w:drawBorder(isFocused)

  w:drawScrollBars(isFocused)

  w:drawHeader(isFocused)

  if w.specializedToolbar
    and not (app.separateToolbar == true and w == wm:getFocus()) then
    w.specializedToolbar:draw()
  end

  if w.headerToolbar then
    w.headerToolbar:draw()
  end
end

local function drawCrtLensWindowChromeOnly(app, w, wm)
  PaletteLinkRenderController.drawSourcePaletteProxyForWindow(app, w)

  local isFocused = (wm.windowIsFocused and wm:windowIsFocused(w)) or (w == wm:getFocus())
  local isCollapsed = w._collapsed or false

  if isCollapsed then
    w:drawHeader(isFocused)
    if w.headerToolbar then
      w.headerToolbar:draw()
    end
    return
  end

  -- Legacy: post-render "lens" samples the composed workspace; use only when crtLensPostCanvasOverlayEnabled.
  w:drawResizeHandle(isFocused, ResolutionController:getScaledMouse(true), app.neverShowResizeHandle == true)

  if w.drawSelectionOverlays then
    w:drawSelectionOverlays(isFocused)
  end

  w:drawLayerLabelInContent(isFocused)

  w:drawBorder(isFocused)

  w:drawScrollBars(isFocused)

  w:drawHeader(isFocused)

  if w.specializedToolbar
    and not (app.separateToolbar == true and w == wm:getFocus()) then
    w.specializedToolbar:draw()
  end

  if w.headerToolbar then
    w.headerToolbar:draw()
  end
end

-- Forward declaration: drawWindows calls this; a later `local function` would be out of scope here (Lua resolves it as global).
local drawNormalWindow

local function eligibleWindowLinkOverlay(w)
  return w
    and not w._closed
    and not w._minimized
    and w._groupHidden ~= true
    and not WindowCaps.isCrtLens(w)
end

local function drawWindows(app)
  local wm = app.wm
  local linkDrawState = WindowLinkVisualController.prepareLinkDrawState(app)

  for _, w in ipairs(wm:getWindows()) do
    if w._closed or w._minimized or w._groupHidden == true then
      goto continue
    end

    if WindowCaps.isCrtLens(w) then
      if not w._crtLensVisible then
        goto continue
      end
      if ResolutionController.crtLensPostCanvasOverlayEnabled then
        drawCrtLensWindowChromeOnly(app, w, wm)
      else
        drawCrtLensVisualizerWindow(app, w, wm)
      end
      goto continue
    end

    drawNormalWindow(app, w, wm)
    if linkDrawState and eligibleWindowLinkOverlay(w) then
      WindowLinkVisualController.drawWindowLinkOverlay(app, w, linkDrawState)
    end

    ::continue::
  end

  if linkDrawState then
    WindowLinkVisualController.drawWindowLinkLinesFrontmostOverlay(app, linkDrawState)
    WindowLinkVisualController.drawWindowLinkLinesToTaskbar(app, linkDrawState)
  end
end

drawNormalWindow = function(app, w, wm)
  local isFocused = (wm.windowIsFocused and wm:windowIsFocused(w)) or (w == wm:getFocus())
  if w.specializedToolbar and app.separateToolbar ~= true then
    if isFocused then
      w.specializedToolbar:updatePosition()
    else
      w._toolbarInsetLeft = 0
      w._toolbarInsetRight = 0
      w._toolbarInsetTop = 0
      w._toolbarInsetBottom = 0
    end
  end

  PaletteLinkRenderController.drawSourcePaletteProxyForWindow(app, w)

  local isCollapsed = w._collapsed or false

  if isCollapsed then
    w:drawHeader(isFocused)
    if w.headerToolbar then
      w.headerToolbar:draw()
    end
    return
  end

  local bgColor = getRomPaletteBgColorForWindow(w, wm) or getActiveGlobalPaletteBgColor(wm) or colors.black
  local x, y, ww, wh = w:getScreenRect()
  love.graphics.setColor(bgColor)
  love.graphics.rectangle("fill", x, y, ww, wh)
  love.graphics.setColor(colors.white)

  local isPaletteWindow = WindowCaps.isAnyPaletteWindow(w)
  -- Per-window Mirror X reflects layer data for any window that has it on (even when unfocused).
  local mirrorLayerPreview = (not isPaletteWindow) and w._mirrorXPreview == true

  if mirrorLayerPreview then
    love.graphics.push()
    love.graphics.translate(x + ww, y)
    love.graphics.scale(-1, 1)
    love.graphics.translate(-x, -y)
  end

  local gridMode = GridModeUtils.normalize(w.showGrid)
  w.showGrid = gridMode

  if (not isPaletteWindow) and gridMode == "chess" then
    renderWindowChessPattern(w, wm)
  end

  local refOnly = (not isPaletteWindow) and ReferenceBackgroundController.isReferenceTracingViewActive(w)

  if refOnly then
    ReferenceBackgroundController.drawReferenceBehindLayers(w)
  elseif isPaletteWindow then
    if w.drawGrid then
      w:drawGrid()
    end
  elseif WindowCaps.isChrLike(w) and drawChrBankLayer(app, w, w:getActiveLayerIndex() or 1) then
  else
    local layers = w.layers or {}
    local drawOrder

    if w.drawOnlyActiveLayer == true then
      local activeIdx = w:getActiveLayerIndex() or w.activeLayer or 1
      drawOrder = { activeIdx }
    elseif isAnimationKind(w) then
      local activeIdx = w:getActiveLayerIndex() or w.activeLayer or 1
      drawOrder = {}
      for li = 1, #layers do
        if li ~= activeIdx then table.insert(drawOrder, li) end
      end
      table.insert(drawOrder, activeIdx)
    else
      drawOrder = {}
      if WindowCaps.isPpuFrame(w) then
        -- Nametable, then text (written over that nametable), then sprites in front.
        local nametableOrder, textOrder, otherOrder, spriteOrder = {}, {}, {}, {}
        for li = 1, #layers do
          local L = layers[li]
          if L and L.kind == "sprite" then
            spriteOrder[#spriteOrder + 1] = li
          elseif L and L.kind == "text" then
            textOrder[#textOrder + 1] = li
          elseif NametableHelpers.isNametableLayer(L) and L.attrMode ~= true then
            nametableOrder[#nametableOrder + 1] = li
          else
            otherOrder[#otherOrder + 1] = li
          end
        end
        for _, li in ipairs(nametableOrder) do drawOrder[#drawOrder + 1] = li end
        for _, li in ipairs(textOrder) do drawOrder[#drawOrder + 1] = li end
        for _, li in ipairs(otherOrder) do drawOrder[#drawOrder + 1] = li end
        for _, li in ipairs(spriteOrder) do drawOrder[#drawOrder + 1] = li end
      else
        for li = 1, #layers do table.insert(drawOrder, li) end
      end
    end

    local drawSteps = SpriteLayerDraw.planLayerDrawSteps(layers, drawOrder, function(L)
      return NametableHelpers.isNametableLayer(L) and L.attrMode ~= true
    end)
    for _, step in ipairs(drawSteps) do
      local li = step.layerIndex
      local L = layers[li]
      if L then
        if WindowCaps.isPpuFrame(w) and w.isLayerVisibleInMode and not w:isLayerVisibleInMode(li) then
          goto continue_layer
        end
        local layerOpacity = (L.opacity ~= nil) and L.opacity or 1.0
        if layerOpacity > 0.001 then
          if step.kind == "sprite" then
            local skipSprites = w.isPatternTableInteractionLocked
              and select(1, w:isPatternTableInteractionLocked(li))
            if not skipSprites then
              w:drawSprites(nil, isFocused, li, app.appEditState.romRaw, {
                spritePriority = step.spritePriority,
                skipOriginGuides = step.spritePriority == "behind",
              })
            end
          elseif step.kind == "canvas" then
            drawCanvasLayer(app, w, li, isFocused)
          else
            drawTileLayer(app, w, li, isFocused)
          end
        end
      end
      ::continue_layer::
    end
  end

  if (not isPaletteWindow) and gridMode == "lines" then
    renderWindowLinesGrid(w)
  elseif (not isPaletteWindow) and gridMode == "attr"
      and (WindowCaps.isPpuFrame(w) or WindowCaps.isSketchCanvas(w)) then
    renderWindowAttrGrid(w)
  end

  if WindowCaps.isSketchCanvas(w) and not WindowCaps.isSketchReflectNametable(w) then
    local PixelSel = require("controllers.game_art.sketch_canvas_pixel_selection_controller")
    PixelSel.drawOverlay(w, isFocused)
    PixelSel.drawColorPaintMaskOverlay(w)
  end

  if w.drawSelectionOverlays then
    w:drawSelectionOverlays(isFocused)
  end
  local marquee = SpriteController.getSpriteMarquee()
  if marquee and marquee.win == w then
    local x1, y1 = marquee.startX, marquee.startY
    local x2, y2 = marquee.currentX, marquee.currentY
    if mirrorLayerPreview and w.remapPreviewMirrorScreenXYIfNeeded then
      x1, y1 = w:remapPreviewMirrorScreenXYIfNeeded(x1, y1)
      x2, y2 = w:remapPreviewMirrorScreenXYIfNeeded(x2, y2)
    end
    local rx = math.min(x1, x2)
    local ry = math.min(y1, y2)
    local rw = math.abs(x2 - x1)
    local rh = math.abs(y2 - y1)
    love.graphics.setColor(colors.white[1], colors.white[2], colors.white[3], 0.2)
    love.graphics.rectangle("fill", rx, ry, rw, rh)
    love.graphics.setColor(colors.white)
    love.graphics.rectangle("line", rx, ry, rw, rh)
  end
  local tileMarquee = UserInput.getTileMarquee and UserInput.getTileMarquee()
  if tileMarquee and tileMarquee.win == w then
    local x1, y1 = tileMarquee.startX, tileMarquee.startY
    local x2, y2 = tileMarquee.currentX, tileMarquee.currentY
    if mirrorLayerPreview and w.remapPreviewMirrorScreenXYIfNeeded then
      x1, y1 = w:remapPreviewMirrorScreenXYIfNeeded(x1, y1)
      x2, y2 = w:remapPreviewMirrorScreenXYIfNeeded(x2, y2)
    end
    local rx = math.min(x1, x2)
    local ry = math.min(y1, y2)
    local rw = math.abs(x2 - x1)
    local rh = math.abs(y2 - y1)
    love.graphics.setColor(colors.white[1], colors.white[2], colors.white[3], 0.2)
    love.graphics.rectangle("fill", rx, ry, rw, rh)
    love.graphics.setColor(colors.white)
    love.graphics.rectangle("line", rx, ry, rw, rh)
  end

  w:drawLayerLabelInContent(isFocused)

  if mirrorLayerPreview then
    love.graphics.pop()
  end

  if w._contentLoading == true then
    local SimpleLoadingScreen = require("controllers.app.simple_loading_screen")
    local cx, cy, cw, ch = w:getInsetContentScreenRect()
    SimpleLoadingScreen.drawContentOverlay(cx, cy, cw, ch, w._contentLoadingMessage or "Loading...")
  end

  -- Border, scrollbars, and resize handle use 1px line math tied to screen axes; drawing them inside a
  -- horizontal flip duplicates/skews edge pixels. Chrome stays unmirrored like the window header.
  w:drawResizeHandle(isFocused, ResolutionController:getScaledMouse(true), app.neverShowResizeHandle == true)
  w:drawBorder(isFocused)
  w:drawScrollBars(isFocused)

  w:drawHeader(isFocused)

  if w.specializedToolbar
    and not (app.separateToolbar == true and w == wm:getFocus()) then
    w.specializedToolbar:draw()
  end

  if w.headerToolbar then
    w.headerToolbar:draw()
  end
end

function AppCoreController:drawAllWindowShadows()
  drawAllWindowShadows(self)
end

function AppCoreController:drawAllModalShadows()
  drawAllModalShadows(self)
end

function AppCoreController:drawWindows()
  drawWindows(self)
end

function AppCoreController:getActiveGlobalPaletteBgColor(wm)
  return getActiveGlobalPaletteBgColor(wm)
end

function AppCoreController:getRomPaletteBgColorForWindow(win, wm)
  return getRomPaletteBgColorForWindow(win, wm)
end

function AppCoreController:getPaletteFromAttrBytes(attrBytes, cols, tileCol, tileRow)
  return getPaletteFromAttrBytes(attrBytes, cols, tileCol, tileRow)
end

function AppCoreController:isAnimationKind(win)
  return isAnimationKind(win)
end

end
