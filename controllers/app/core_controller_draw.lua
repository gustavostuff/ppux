local ResolutionController = require("controllers.app.resolution_controller")
local AppTopToolbarController = require("controllers.app.app_top_toolbar_controller")
local DebugController = require("controllers.dev.debug_controller")
local PaletteLinkRenderController = require("controllers.palette.palette_link_render_controller")
local WindowLinkVisualController = require("controllers.window.window_link_visual_controller")
local WindowLinkBadgeController = require("controllers.window.window_link_badge_controller")
local ShaderPaletteController = require("controllers.palette.shader_palette_controller")
local SpriteController = require("controllers.sprite.sprite_controller")
local BrushController = require("controllers.input_support.brush_controller")
local CursorsController = require("controllers.input_support.cursors_controller")
local GridModeUtils = require("controllers.grid_mode_utils")
local WindowCaps = require("controllers.window.window_capabilities")
local UserInput = require("controllers.input")
local Text = require("utils.text_utils")
local Timer = require("utils.timer_utils")
local Draw = require("utils.draw_utils")
local colors = require("app_colors")
local images = require("images")
local CanvasSpace = require("utils.canvas_space")
local ChrCanvasOnlyMode = require("controllers.chr.chr_canvas_only_mode")
local CrtLayerViz = require("controllers.crt.crt_layer_viz")
local UiScale = require("ui.ui_scale")
local GridOverlayMetrics = require("controllers.window.grid_overlay_metrics")

--- Drop-shadow mask offset defaults (pixels, code-only). Positive X -> right, Y -> down.
--- Override at runtime: app.windowShadowOffsetX / app.windowShadowOffsetY.
local WINDOW_SHADOW_OFFSET_X = 2
local WINDOW_SHADOW_OFFSET_Y = 2

local function drawEmptyStatePrompt(app)
  if app:hasLoadedROM() then return end

  -- Text.printCenter("Drop an NES ROM here", {
  --   canvas = app.canvas,
  --   font = app.emptyStateFont or app.font,
  --   shadowColor = colors.transparent,
  --   color = colors.gray20
  -- })
end

return function(AppCoreController)
local Shared = require("controllers.app.core_controller_shared")

local function drawPaletteLinkOverlay(app)
  return PaletteLinkRenderController.drawOverlay(app)
end

local function drawActivePaletteLinkDrag(app)
  PaletteLinkRenderController.drawActiveDrag(app)
  WindowLinkBadgeController.drawActiveDrag(app)
end

local function drawPaletteLinks(app)
  drawActivePaletteLinkDrag(app)
end

-- Cached 1x1 image for pixel brush indicator (grayscale values encoding palette indices 0-3)
local pixelBrushImages = {}
local BRUSH_PREVIEW_SELECTION_RECT_ANIM = {
  stepPx = 1,
  intervalSeconds = 0.1,
}

--- Marching-ants outline for one brush preview pixel (same style as selection).
--- Exact pixel bounds (no pad) so each brush-shape pixel keeps its own rectangle.
local function drawBrushPreviewSelectionRect(x, y, size)
  local sx = math.floor(x)
  local sy = math.floor(y)
  local sw = size
  local sh = size
  if images and images.pattern_a then
    Draw.drawRepeatingImageAnimated(
      images.pattern_a,
      sx,
      sy,
      sw,
      sh,
      BRUSH_PREVIEW_SELECTION_RECT_ANIM
    )
    return
  end
  love.graphics.rectangle("line", sx, sy, sw, sh)
end

local function getPixelBrushImage(colorIndex)
  if not pixelBrushImages[colorIndex] then
    -- Create 1x1 image with grayscale value encoding the palette index
    -- Shader expects: 0, 1/3, 2/3, 1 for indices 0, 1, 2, 3
    local imgData = love.image.newImageData(1, 1)
    local gray = colorIndex / 3.0
    imgData:setPixel(0, 0, gray, gray, gray, 1)
    pixelBrushImages[colorIndex] = love.graphics.newImage(imgData)
    pixelBrushImages[colorIndex]:setFilter("nearest", "nearest")
  end
  return pixelBrushImages[colorIndex]
end

local function resolveTransparentPreviewColor(app, win, layer, paletteNum, romRaw)
  if layer and paletteNum then
    local paletteColors = ShaderPaletteController.getPaletteColors(layer, paletteNum, romRaw)
    if paletteColors and paletteColors[1] then
      return paletteColors[1]
    end
  end

  -- Unlinked sketch: default brown ramp color 0 (gallery default).
  if WindowCaps.isSketchCanvas(win) then
    local SketchPalette = require("controllers.game_art.sketch_canvas_palette_controller")
    if not SketchPalette.getLinkedSketchPalette(win, app and app.wm) then
      local code = SketchPalette.DEFAULT_BROWN_CODES[1] or "07"
      local Palettes = require("palettes")
      local p = Palettes.smooth_fbx or Palettes
      return (p and p[code]) or colors.black
    end
    local paletteColors = ShaderPaletteController.getPaletteColors(layer, 1, romRaw)
    if paletteColors and paletteColors[1] then
      return paletteColors[1]
    end
  end

  local wm = app and app.wm
  return app:getRomPaletteBgColorForWindow(win, wm)
    or (wm and app:getActiveGlobalPaletteBgColor(wm))
    or colors.black
end

--- Edit overlays are drawn outside `drawNormalWindow`'s horizontal flip; mirror screen X to match the
--- visible canvas when this window is focused with Mirror X on.
local function overlayMirrorXActiveForWindow(win)
  if not win or win._mirrorXPreview ~= true then
    return false
  end
  if WindowCaps.isAnyPaletteWindow(win) then
    return false
  end
  local ctx = rawget(_G, "ctx")
  local app = ctx and ctx.app
  local wm = app and app.wm
  if not (wm and wm.getFocus) then
    return false
  end
  return wm:getFocus() == win
end

local function mirrorBrushOverlayScreenX(win, screenX, elemW)
  if not overlayMirrorXActiveForWindow(win) then
    return screenX
  end
  local cx, _, cw = win:getInsetContentScreenRect()
  if not (type(screenX) == "number" and type(cx) == "number" and type(cw) == "number" and cw > 0) then
    return screenX
  end
  local ew = tonumber(elemW) or 0
  return cx + cw - (screenX - cx) - ew
end

local function contentPixelToScreen(win, px, py, zoom)
  local cw = win.cellW or 8
  local ch = win.cellH or 8
  local scrollX = (win.scrollCol or 0) * cw
  local scrollY = (win.scrollRow or 0) * ch
  local ox, oy = win.x, win.y
  if type(win.getContentScreenOrigin) == "function" then
    ox, oy = win:getContentScreenOrigin()
  end
  local sx = ox + (px - scrollX) * zoom
  local sy = oy + (py - scrollY) * zoom
  return sx, sy
end

local function drawPatternBuilderRectPreview(win, startX, startY, endX, endY, zoom, color)
  local minX = math.min(math.floor(startX or 0), math.floor(endX or 0))
  local maxX = math.max(math.floor(startX or 0), math.floor(endX or 0))
  local minY = math.min(math.floor(startY or 0), math.floor(endY or 0))
  local maxY = math.max(math.floor(startY or 0), math.floor(endY or 0))

  local sx, sy = contentPixelToScreen(win, minX, minY, zoom)
  local sw = (maxX - minX + 1) * zoom
  local sh = (maxY - minY + 1) * zoom
  sx = mirrorBrushOverlayScreenX(win, sx, sw)

  love.graphics.setColor(color[1] or 1, color[2] or 1, color[3] or 1, 0.35)
  love.graphics.rectangle("fill", sx, sy, sw, sh)
  love.graphics.setColor(colors.white[1], colors.white[2], colors.white[3], 0.85)
  love.graphics.rectangle("line", sx, sy, sw, sh)
  love.graphics.setColor(colors.white)
end

local function drawPatternBuilderPointPreview(win, brushScreenPoints, colorIndex, layer, hoveredItem, romRaw, paletteNum, backgroundColor)
  if colorIndex == 0 then
    love.graphics.setColor(backgroundColor[1] or 0, backgroundColor[2] or 0, backgroundColor[3] or 0, 1)
    for _, pt in ipairs(brushScreenPoints) do
      local xDraw = mirrorBrushOverlayScreenX(win, pt.x, pt.size)
      love.graphics.rectangle("fill", xDraw, pt.y, pt.size, pt.size)
    end
    love.graphics.setColor(colors.white)
    return
  end

  if layer and hoveredItem then
    local layerOpacity = (layer.opacity ~= nil) and layer.opacity or 1.0
    local sketchOpaqueZero = WindowCaps.isSketchCanvas(win) and paletteNum
      and { transparentZero = false }
      or nil
    ShaderPaletteController.applyLayerItemPalette(
      layer,
      hoveredItem,
      true,
      romRaw,
      paletteNum,
      layerOpacity,
      sketchOpaqueZero
    )
  elseif layer and paletteNum then
    local layerOpacity = (layer.opacity ~= nil) and layer.opacity or 1.0
    local codes = ShaderPaletteController.resolveLayerPaletteCodes(layer, paletteNum, romRaw)
    local sketchOpaqueZero = WindowCaps.isSketchCanvas(win) and { transparentZero = false } or nil
    ShaderPaletteController.applyShader(true, layer, codes, layerOpacity, sketchOpaqueZero)
  else
    ShaderPaletteController.applyShader(true)
  end

  local brushImg = getPixelBrushImage(colorIndex)
  for _, pt in ipairs(brushScreenPoints) do
    local xDraw = mirrorBrushOverlayScreenX(win, pt.x, pt.size)
    love.graphics.draw(brushImg, xDraw, pt.y, 0, pt.size, pt.size)
  end
  ShaderPaletteController.releaseShader()
  love.graphics.setColor(colors.white)
end

local function tryDrawGenericEditShapePreview(app, win, layer, hoveredItem, romRaw, paletteNum, colorIndex, mouse, zoom)
  if not (app and app.mode == "edit" and win and layer) then
    return false
  end

  local BrushController = require("controllers.input_support.brush_controller")
  local ok, col, row, lx, ly = win:toGridCoords(mouse.x, mouse.y)
  if not ok then
    return false
  end

  local pixelX = col * (win.cellW or 8) + math.floor(lx or 0)
  local pixelY = row * (win.cellH or 8) + math.floor(ly or 0)
  local bgPreviewColor = resolveTransparentPreviewColor(app, win, layer, paletteNum, romRaw)

  if win.editShapeDrag
    and win.editShapeDrag.kind == "rect_or_line"
    and win.editShapeDrag.moved then
    local shape = win.editShapeDrag
    drawPatternBuilderRectPreview(
      win,
      shape.startX,
      shape.startY,
      shape.currentX or shape.startX,
      shape.currentY or shape.startY,
      zoom,
      (colorIndex == 0) and bgPreviewColor or colors.white
    )
    return true
  end

  -- Sketch select remaps Shift (freeform lasso); do not show the line-from-last-point preview.
  local editTool = app.editTool
  if editTool == "rect_select" or editTool == "free_select" then
    return false
  end

  local shiftDown = love.keyboard.isDown("lshift") or love.keyboard.isDown("rshift")
  if shiftDown and win.editLastPoint then
    local points = BrushController.getLinePoints(win.editLastPoint.x, win.editLastPoint.y, pixelX, pixelY)
    local pattern = BrushController.getBrushPattern(app.brushSize or 1) or {{0, 0}}
    local previewPoints = {}
    local seen = {}

    for _, p in ipairs(points) do
      for _, offset in ipairs(pattern) do
        local px = p.x + offset[1]
        local py = p.y + offset[2]
        if px >= 0 and py >= 0 then
          local key = string.format("%d:%d", px, py)
          if not seen[key] then
            seen[key] = true
            local sx, sy = contentPixelToScreen(win, px, py, zoom)
            previewPoints[#previewPoints + 1] = {
              x = sx,
              y = sy,
              size = zoom,
            }
          end
        end
      end
    end

    drawPatternBuilderPointPreview(win, previewPoints, colorIndex, layer, hoveredItem, romRaw, paletteNum, bgPreviewColor)
    local anchorX, anchorY = contentPixelToScreen(win, win.editLastPoint.x, win.editLastPoint.y, zoom)
    anchorX = mirrorBrushOverlayScreenX(win, anchorX, zoom)
    love.graphics.setColor(colors.white[1], colors.white[2], colors.white[3], 0.9)
    love.graphics.rectangle("line", anchorX, anchorY, zoom, zoom)
    love.graphics.setColor(colors.white)
    return true
  end

  return false
end

local function drawEditModeColorIndicator(app)
  if app.mode ~= "edit" then return end
  
  local mouse = ResolutionController:getScaledMouse(true)
  if app.wm and app.wm.focusedResizeHandleAt and app.wm:focusedResizeHandleAt(mouse.x, mouse.y) then
    return
  end
  if Shared.modalBlocksWorkspaceInteractions(app) then
    return
  end
  if Shared.pointerOverOpenContextMenu(app, mouse.x, mouse.y) then
    return
  end
  local win = app.wm.getTopInteractiveSurfaceWindowAt and app.wm:getTopInteractiveSurfaceWindowAt(mouse.x, mouse.y)
    or app.wm:windowAt(mouse.x, mouse.y)
  
  -- Only show inside window content area (not header, chrome toolbars, not outside window)
  if not win or win.isPalette or win:isInHeader(mouse.x, mouse.y) then
    return
  end
  if win.specializedToolbar and win.specializedToolbar.contains and win.specializedToolbar:contains(mouse.x, mouse.y) then
    return
  end
  if win.headerToolbar and win.headerToolbar.contains and win.headerToolbar:contains(mouse.x, mouse.y) then
    return
  end

  -- Select tool / active sketch pixel selection: no brush stamp preview.
  do
    local editTool = app.editTool
    if editTool == "rect_select" or editTool == "free_select" then
      return
    end
    if WindowCaps.isSketchCanvas(win) then
      local PixelSel = require("controllers.game_art.sketch_canvas_pixel_selection_controller")
      if PixelSel.hasSelection(win) then
        return
      end
    end
  end

  -- Get window properties for pixel snapping and scaling
  local z = (win.getZoomLevel and win:getZoomLevel()) or win.zoom or 1
  local cw = win.cellW or 8
  local ch = win.cellH or 8
  local scol = win.scrollCol or 0
  local srow = win.scrollRow or 0

  local li = win:getActiveLayerIndex()
  local layer = win.layers and win.layers[li]
  if not layer then
    return
  end

  local hoveredItem = nil
  local paletteNum = nil
  if layer.kind == "sprite" then
    local SpriteController = require("controllers.sprite.sprite_controller")
    if not (SpriteController and SpriteController.pickSpriteAt) then
      return
    end
    local pickedLayer, itemIndex = SpriteController.pickSpriteAt(win, mouse.x, mouse.y, li)
    if pickedLayer == nil or itemIndex == nil then
      return
    end
    hoveredItem = layer.items and layer.items[itemIndex] or nil
    paletteNum = hoveredItem and hoveredItem.paletteNumber or nil
  elseif layer.kind == "tile" then
    local ok, col, row = win:toGridCoords(mouse.x, mouse.y)
    if not ok then
      return
    end

    if (not WindowCaps.isPpuFrame(win)) and layer.removedCells and win.cols then
      local idx = (row * win.cols + col) + 1
      if layer.removedCells[idx] then
        return
      end
    end

    hoveredItem = (win.getVirtualTileHandle and win:getVirtualTileHandle(col, row, li))
      or (win.get and win:get(col, row, li))
    if layer.paletteNumbers and win.cols then
      local idx = row * win.cols + col
      paletteNum = layer.paletteNumbers[idx]
    elseif WindowCaps.isPpuFrame(win) and win.nametableAttrBytes and win.cols then
      paletteNum = app:getPaletteFromAttrBytes(win.nametableAttrBytes, win.cols, col, row)
    end
  elseif layer.kind == "canvas" and layer.canvas then
    hoveredItem = layer.canvas
    -- Sketch: preview uses the palette row for the 2x2 attr section under the pointer.
    if WindowCaps.isSketchCanvas(win) then
      local SketchPalette = require("controllers.game_art.sketch_canvas_palette_controller")
      if SketchPalette.getLinkedSketchPalette(win, app.wm) then
        local ok, col, row = win:toGridCoords(mouse.x, mouse.y)
        if ok then
          paletteNum = SketchPalette.getTilePaletteNumber(win, col, row) or 1
        end
      end
    end
  else
    return
  end

  local pixelX, pixelY, screenX, screenY
  if layer.kind == "canvas" then
    -- Canvas brushes are 1:1 content pixels. Do not reuse tile-cell cw=1 with 8x8
    -- toGridCoords (that crushed the preview into the top-left and made it jitter).
    local BrushController = require("controllers.input_support.brush_controller")
    local sx, sy = BrushController.canvasBrushPreviewScreenPos(win, mouse.x, mouse.y)
    if sx == nil then
      return
    end
    screenX, screenY = sx, sy
  else
    -- Snap brush preview to logical grid cells (window pointer remap in `toGridCoords`;
    -- overlay X flip in `mirrorBrushOverlayScreenX`).
    local okGfx, gfxCol, gfxRow, glx, gly = win:toGridCoords(mouse.x, mouse.y)
    if not okGfx then
      return
    end

    pixelX = gfxCol * cw + math.floor(glx or 0)
    pixelY = gfxRow * ch + math.floor(gly or 0)

    -- Convert back to screen coordinates for drawing
    screenX = win.x + ((pixelX - scol * cw) * z)
    screenY = win.y + ((pixelY - srow * ch) * z)
  end
  
  local romRaw = app.appEditState and app.appEditState.romRaw
  local colorIndex = app.currentColor or 0
  local brushSize = app.brushSize or 1

  if tryDrawGenericEditShapePreview(app, win, layer, hoveredItem, romRaw, paletteNum, colorIndex, mouse, z) then
    return
  end

  if layer.kind == "tile" and not hoveredItem then
    return
  end
  
  -- Get brush pattern from BrushController
  local BrushController = require("controllers.input_support.brush_controller")
  local pattern = BrushController.getBrushPattern(brushSize) or {{0, 0}}
  local brushScreenPoints = {}
  for _, offset in ipairs(pattern) do
    local dx, dy = offset[1], offset[2]
    brushScreenPoints[#brushScreenPoints + 1] = {
      x = math.floor(screenX + dx * z),
      y = math.floor(screenY + dy * z),
      size = z,
    }
  end
  
  -- Draw each pixel in the brush pattern
  love.graphics.setColor(colors.white)
  -- show brush only in edit mode and when normal edit mode is set
  local shiftDown = love.keyboard.isDown("lshift") or love.keyboard.isDown("rshift")
  local ctrlDown = love.keyboard.isDown("lctrl") or love.keyboard.isDown("rctrl")
  local fillDown = love.keyboard.isDown("f")
  local grabDown = love.keyboard.isDown("g")
  local colorMaskDown = love.keyboard.isDown("c")
  local altDown = love.keyboard.isDown("lalt") or love.keyboard.isDown("ralt")
  local nothingDown = not shiftDown and not ctrlDown and not altDown and not fillDown and not grabDown and not colorMaskDown
  local showBrushPixels = (ctrlDown and altDown) or nothingDown

  if not showBrushPixels then
    ShaderPaletteController.releaseShader()
    love.graphics.setColor(colors.white)
    return
  end

  -- Fills first, then one marching-ants rect per brush pixel (on top; zoom >= 3).
  local showSelectionOutline = z >= 3
  ShaderPaletteController.releaseShader()

  love.graphics.setColor(colors.white)
  if colorIndex == 0 then
    local bgPreviewColor = resolveTransparentPreviewColor(app, win, layer, paletteNum, romRaw)
    love.graphics.setColor(bgPreviewColor[1] or 0, bgPreviewColor[2] or 0, bgPreviewColor[3] or 0, 1)
    for _, pt in ipairs(brushScreenPoints) do
      local zs = pt.size or z
      local xDraw = mirrorBrushOverlayScreenX(win, pt.x, zs)
      love.graphics.rectangle("fill", xDraw, pt.y, zs, zs)
    end
  else
    -- Apply palette shader matching hovered item / sketch attr section.
    local layerOpacity = (layer.opacity ~= nil) and layer.opacity or 1.0
    local opacityOverride = app:isAnimationKind(win) and layerOpacity or nil
    local sketchOpaqueZero = WindowCaps.isSketchCanvas(win) and paletteNum
      and { transparentZero = false }
      or nil
    if layer and hoveredItem then
      ShaderPaletteController.applyLayerItemPalette(
        layer,
        hoveredItem,
        true,  -- isActiveLayer
        romRaw,
        paletteNum,
        opacityOverride,
        sketchOpaqueZero
      )
    elseif layer and paletteNum then
      local codes = ShaderPaletteController.resolveLayerPaletteCodes(layer, paletteNum, romRaw)
      ShaderPaletteController.applyShader(true, layer, codes, opacityOverride, sketchOpaqueZero)
    else
      ShaderPaletteController.applyShader(true)
    end

    local brushImg = getPixelBrushImage(colorIndex)
    for _, pt in ipairs(brushScreenPoints) do
      local zs = pt.size or z
      local xDraw = mirrorBrushOverlayScreenX(win, pt.x, zs)
      love.graphics.draw(brushImg, xDraw, pt.y, 0, zs, zs)
    end
    ShaderPaletteController.releaseShader()
  end

  if showSelectionOutline then
    -- Match tile/sprite hover outline opacity (window_rendering_selection HOVER_OPACITY).
    local hoverOpacity = 0.4
    love.graphics.setColor(colors.white[1], colors.white[2], colors.white[3], hoverOpacity)
    for _, pt in ipairs(brushScreenPoints) do
      local zs = pt.size or z
      local xDraw = mirrorBrushOverlayScreenX(win, pt.x, zs)
      drawBrushPreviewSelectionRect(xDraw, pt.y, zs)
    end
  end

  love.graphics.setColor(colors.white)
end

local function drawTranslatedNonModalOverlays(app)
  ShaderPaletteController.applyShader(true)
  UserInput.drawOverlay()
  ShaderPaletteController.releaseShader()
  drawEditModeColorIndicator(app)
end

local function drawVisibleOverlayContextMenu(menu)
  if not menu or not menu:isVisible() then
    return
  end
  if menu.update then
    menu:update()
  end
  menu:draw()
end

local function drawNonModalOverlays(app)
  for _, key in ipairs(Shared.APP_OVERLAY_CONTEXT_MENU_KEYS) do
    drawVisibleOverlayContextMenu(app[key])
  end
end

local function drawToasts(app)
  if app.toastController and app.canvas then
    app.toastController:draw(app.canvas:getWidth(), app.canvas:getHeight())
  end
end

local function drawOverlays(app)
  app:drawAllModalShadows()
  if app.newWindowTypeModal then
    app.newWindowTypeModal:draw(app.canvas)
  end
  app.newWindowModal:draw(app.canvas)
  if app.openProjectModal then
    app.openProjectModal:draw(app.canvas)
  end
  if app.saveProjectFolderModal and app.saveProjectFolderModal:isVisible() then
    app.saveProjectFolderModal:draw(app.canvas)
  end
  if app.openReferencePngModal and app.openReferencePngModal:isVisible() then
    app.openReferencePngModal:draw(app.canvas)
  end
  if app.saveOptionsModal then
    app.saveOptionsModal:draw(app.canvas)
  end
  app.genericActionsModal:draw(app.canvas)
  if app.settingsModal then
    app.settingsModal:draw(app.canvas)
  end
  if app.renameWindowModal then
    app.renameWindowModal:draw(app.canvas)
  end
  if app.romPaletteAddressModal then
    app.romPaletteAddressModal:draw(app.canvas)
  end
  if app.ppuFrameSpriteLayerModeModal then
    app.ppuFrameSpriteLayerModeModal:draw(app.canvas)
  end
  if app.spriteBankOverrideModal then
    app.spriteBankOverrideModal:draw(app.canvas)
  end
  if app.ppuFrameAddSpriteModal then
    app.ppuFrameAddSpriteModal:draw(app.canvas)
  end
  if app.swapTwoColorsModal then
    app.swapTwoColorsModal:draw(app.canvas)
  end
  if app.ppuFrameRangeModal then
    app.ppuFrameRangeModal:draw(app.canvas)
  end
  if app.ppuFramePatternRangeModal then
    app.ppuFramePatternRangeModal:draw(app.canvas)
  end
  if app.textFieldDemoModal then
    app.textFieldDemoModal:draw(app.canvas)
  end
  if app.textEditorLinesModal then
    app.textEditorLinesModal:draw(app.canvas)
  end
  if app.relocationPointerCalculatorModal then
    app.relocationPointerCalculatorModal:draw(app.canvas)
  end
  if app.nametableBreakpointCalculatorModal then
    app.nametableBreakpointCalculatorModal:draw(app.canvas)
  end
  if app.galleryRomConfirmModal then
    app.galleryRomConfirmModal:draw(app.canvas)
  end
  if app.galleryRomResultModal then
    app.galleryRomResultModal:draw(app.canvas)
  end
  if app.optimizeTileUsageModal then
    app.optimizeTileUsageModal:draw(app.canvas)
  end
  if app.romPaletteRoleModal then
    app.romPaletteRoleModal:draw(app.canvas)
  end
  drawToasts(app)
end

-- F1 debug HUD: 2x app UI font size (16 -> 32), white fill + black outline (Text.print outline).
local HUD_DEBUG_FONT_PX = 32
local hudDebugFontCache

local function getHudDebugFont()
  if hudDebugFontCache then
    return hudDebugFontCache
  end
  local UiFont = require("ui.ui_font")
  local f = UiFont.load(HUD_DEBUG_FONT_PX)
  if f then
    f:setFilter("nearest", "nearest")
    hudDebugFontCache = f
    return f
  end
  f = love.graphics.newFont(HUD_DEBUG_FONT_PX)
  f:setFilter("nearest", "nearest")
  hudDebugFontCache = f
  return f
end

local function drawStatus(app)
  local eventText = app.lastEventText or app.statusText or ""
  if app.taskbar then
    app.taskbar:draw(eventText)
  else
    love.graphics.setColor(0.9, 0.9, 0.9)
    Text.print("" .. eventText, 12, app.canvas:getHeight() - 16, { outline = true })
    love.graphics.setColor(colors.white)
  end
end

local function drawHUD(app)
  local state = app.appEditState or {}
  local romLoaded = type(state.romRaw) == "string" and #state.romRaw > 0
  local bankCount = #(state.chrBanksBytes or {})
  local currentBank = tonumber(state.currentBank) or 1
  local windows = (app.wm and app.wm.getWindows and app.wm:getWindows()) or {}
  local visibleWindows = 0
  for _, win in ipairs(windows) do
    if win and not win._closed and not win._minimized and win._groupHidden ~= true then
      visibleWindows = visibleWindows + 1
    end
  end
  local focus = app.wm and app.wm.getFocus and app.wm:getFocus() or nil
  local focusLabel = "none"
  if focus then
    focusLabel = string.format("%s:%s",
      tostring(focus.kind or "?"),
      tostring(focus._id or focus.title or "?")
    )
  end
  local romLabel = "none"
  if romLoaded then
    local sha = tostring(state.romSha1 or "")
    if #sha > 8 then
      sha = sha:sub(1, 8)
    end
    romLabel = sha ~= "" and sha or "loaded"
  end
  local lines = {
    "FPS: " .. love.timer.getFPS(),
    "Mode: " .. app.mode:upper(),
    "ROM: " .. romLabel,
    string.format("Bank: %d/%d", currentBank, math.max(1, bankCount)),
    string.format("Windows: %d/%d", visibleWindows, #windows),
    "Focus: " .. focusLabel,
    "Unsaved: " .. ((app.unsavedChanges == true) and "yes" or "no"),
  }
  if DebugController.getHudMode and DebugController.getHudMode() ~= "off" then
    local hudLines = DebugController.getHudSummaryLines()
    for _, line in ipairs(hudLines) do
      lines[#lines + 1] = line
    end
  end
  Text.print(lines, 12, 12, {
    outline = true,
    color = colors.white,
    literalColor = true,
    font = getHudDebugFont(),
  })
end

function AppCoreController:draw()  
  WindowLinkVisualController.beginDrawPass(self)
  DebugController.perfBeginFrame()
  love.graphics.setCanvas({ self.canvas, depthstencil = true })
  if ChrCanvasOnlyMode.isActive(self) then
    ChrCanvasOnlyMode.draw(self)
    if self.tooltipController and self.canvas then
      self.tooltipController:draw(self.canvas:getWidth(), self.canvas:getHeight())
    end
    self:drawAllModalShadows()
    if self.pressEscAgainExitModal then
      self.pressEscAgainExitModal:draw(self.canvas)
    end
    self.quitConfirmModal:draw(self.canvas)
    if self.confirmModal then
      self.confirmModal:draw(self.canvas)
    end
    drawToasts(self)
    CursorsController.draw(self)
    love.graphics.setCanvas()
    love.graphics.setColor(colors.white)
    ResolutionController:renderCanvas()
    if ResolutionController.crtLensPostCanvasOverlayEnabled then
      ResolutionController:renderCrtLensOverlays(self)
    end
    if self.showDebugInfo then
      drawHUD(self)
    end
    DebugController.perfEndFrame()
    WindowLinkVisualController.endDrawPass(self)
    return
  end

  local bg = colors:appWorkspaceFill()
  -- Canvas uses depth/stencil; clear those too so UI draws are not partially rejected.
  love.graphics.clear(bg[1], bg[2], bg[3], 1, true, true)

  self:drawAllWindowShadows()
  -- Windows use full-canvas coordinates (y includes the top toolbar strip height).
  self:drawWindows()
  drawPaletteLinks(self)
  drawEmptyStatePrompt(self)
  -- Keep app top toolbar/status strip above all window content.
  AppTopToolbarController.draw(self)

  drawTranslatedNonModalOverlays(self)

  drawStatus(self)
  drawNonModalOverlays(self)
  drawOverlays(self)
  if self.tooltipController and self.canvas then
    self.tooltipController:draw(self.canvas:getWidth(), self.canvas:getHeight())
  end
  if self.splash and self.splash:isVisible() then
    self.splash:draw(self.canvas)
  end
  if self.pressEscAgainExitModal then
    self.pressEscAgainExitModal:draw(self.canvas)
  end
  self.quitConfirmModal:draw(self.canvas)
  if self.confirmModal then
    self.confirmModal:draw(self.canvas)
  end
  CursorsController.draw(self)

  love.graphics.setCanvas()
  love.graphics.setColor(colors.white)

  ResolutionController:renderCanvas()
  if ResolutionController.crtLensPostCanvasOverlayEnabled then
    ResolutionController:renderCrtLensOverlays(self)
  end
  if self.showDebugInfo then
    drawHUD(self)
  end
  DebugController.perfEndFrame()
  WindowLinkVisualController.endDrawPass(self)
end

function AppCoreController:resize(w, h)
  ResolutionController:recalculate()
  self:_persistWindowSnapshotIfNeeded(true)
  if self.taskbar and self.canvas then
    self.taskbar:updateLayout(self.canvas:getWidth(), self.canvas:getHeight())
  end
  if self.toastController and self.canvas then
    self.toastController:updateLayout(self.canvas:getWidth(), self.canvas:getHeight())
  end
end

end
