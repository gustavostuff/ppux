local SpriteController = require("controllers.sprite.sprite_controller")
local SpriteStateSnapshot = require("controllers.sprite.sprite_state_snapshot")
local MultiSelectController = require("controllers.input_support.multi_select_controller")
local WindowCaps = require("controllers.window.window_capabilities")
local PatternTableMapping = require("utils.pattern_table_mapping")
local PpuRange = require("controllers.app.ppu_frame_range_helpers")
local Shared = require("controllers.app.core_controller_shared")
local StatusHelpers = require("utils.status_helpers")
local SketchCanvasPackController = require("controllers.game_art.sketch_canvas_pack_controller")
local KeyboardClipboardController = require("controllers.input.keyboard_clipboard_controller")

local CHR_DROP_PPU_PATTERN_MSG = "CHR tiles must appear in this PPU frame pattern table"
local CHR_DROP_SKETCH_OWNED_MSG = SketchCanvasPackController.SKETCH_OWNED_PATTERN_TABLE_MSG

local M = {}

local function copyTilePixels(tile)
  if not (tile and tile.pixels and #tile.pixels == 64) then return nil end
  local out = {}
  for i = 1, 64 do
    out[i] = tile.pixels[i] or 0
  end
  return out
end

local function resolveChrTileItem(win, item, layerIndex)
  if item == nil then
    return nil
  end
  if win and win.materializeTileHandle then
    local resolved = win:materializeTileHandle(item, layerIndex)
    if resolved ~= nil then
      return resolved
    end
  end
  return item
end

local function notifyChrDropRejected(env, message)
  message = message or CHR_DROP_PPU_PATTERN_MSG
  local app = env and env.ctx and env.ctx.app
  if app and type(app.showToast) == "function" then
    app:showToast("warning", message)
  end
  StatusHelpers.setStatusFromEnv(env, message)
end

local function notifyChrDropPatternTableRejected(env)
  notifyChrDropRejected(env, CHR_DROP_PPU_PATTERN_MSG)
end

local function notifyChrDropSketchOwnedRejected(env)
  notifyChrDropRejected(env, CHR_DROP_SKETCH_OWNED_MSG)
end

local function chrTileMappedToDestinationPpuPatternTable(dst, dstLayerIdx, srcWin, rawItem, srcLayerIdx)
  if not (WindowCaps.isPpuFrame(dst) or WindowCaps.isOamAnimation(dst)) then
    return true
  end
  local layer = dst.layers and dst.layers[dstLayerIdx]
  if not (layer and (layer.kind == "tile" or layer.kind == "sprite")) then
    return true
  end
  if layer.kind == "tile" and layer._runtimePatternTableRefLayer == true then
    return true
  end
  if type(layer.patternTable) ~= "table" or type(layer.patternTable.ranges) ~= "table" or #layer.patternTable.ranges == 0 then
    return true
  end
  local item = resolveChrTileItem(srcWin, rawItem, srcLayerIdx)
  if type(item) ~= "table" or type(item.index) ~= "number" then
    return false
  end
  local bankFb = tonumber(srcWin and srcWin.currentBank) or 1
  local logicalIdx = PatternTableMapping.logicalIndexForTileRef(layer, item, bankFb, 1)
  return type(logicalIdx) == "number"
end

local function ppuNametableTileLayerAt(win, layerIdx)
  local L = win and win.layers and win.layers[layerIdx]
  if not (L and L.kind == "tile" and L._runtimePatternTableRefLayer ~= true) then
    return nil
  end
  return L
end

local function allowsPatternTableToPpuNametableDrop(src, dst)
  if not (WindowCaps.isPatternTable(src) and WindowCaps.isPpuFrame(dst)) then
    return false
  end
  local dl = (dst.getActiveLayerIndex and dst:getActiveLayerIndex()) or 1
  return ppuNametableTileLayerAt(dst, dl) ~= nil
end

local function normalizeSwapRowForOddEven(win, row)
  row = math.floor(tonumber(row) or 0)
  if win and win.orderMode == "oddEven" then
    return row - (row % 2)
  end
  return row
end

local function buildChrSwapUndoContext(win, layerIndex, c1, r1, c2, r2)
  if not (win and win.get and type(layerIndex) == "number") then
    return nil
  end

  local rowA = normalizeSwapRowForOddEven(win, r1)
  local rowB = normalizeSwapRowForOddEven(win, r2)
  local pairs = {}

  local function addPair(colA, rowA0, colB, rowB0)
    local tileA = win:get(colA, rowA0, layerIndex)
    local tileB = win:get(colB, rowB0, layerIndex)
    if not (tileA and tileB) then return false end
    if type(tileA.index) ~= "number" or type(tileB.index) ~= "number" then return false end

    local beforeA = copyTilePixels(tileA)
    local beforeB = copyTilePixels(tileB)
    if not (beforeA and beforeB) then return false end

    pairs[#pairs + 1] = {
      tileA = tileA,
      tileB = tileB,
      beforeA = beforeA,
      beforeB = beforeB,
    }
    return true
  end

  if not addPair(c1, rowA, c2, rowB) then
    return nil
  end

  if win.orderMode == "oddEven" then
    if not addPair(c1, rowA + 1, c2, rowB + 1) then
      return nil
    end
  end

  return pairs
end

local function appendChrSwapUndoPairs(dest, srcPairs)
  if not (dest and srcPairs and #srcPairs > 0) then
    return
  end
  for _, pair in ipairs(srcPairs) do
    dest[#dest + 1] = pair
  end
end

local function recordChrSwapAsPaintEvent(undoRedo, bankIdx, swapPairs)
  if not (
    undoRedo
    and undoRedo.startPaintEvent
    and undoRedo.recordPixelChange
    and undoRedo.finishPaintEvent
    and undoRedo.cancelPaintEvent
  ) then
    return false
  end
  if type(bankIdx) ~= "number" then
    return false
  end
  if not (swapPairs and #swapPairs > 0) then
    return false
  end
  if undoRedo.activeEvent ~= nil then
    return false
  end

  undoRedo:startPaintEvent()
  local changed = false

  local function recordTileDiff(tile, beforePixels)
    local afterPixels = tile and tile.pixels
    if not (afterPixels and #afterPixels == 64 and type(tile.index) == "number") then
      return
    end
    for i = 1, 64 do
      local beforeValue = beforePixels[i] or 0
      local afterValue = afterPixels[i] or 0
      if beforeValue ~= afterValue then
        local px = (i - 1) % 8
        local py = math.floor((i - 1) / 8)
        undoRedo:recordPixelChange(bankIdx, tile.index, px, py, beforeValue, afterValue)
        changed = true
      end
    end
  end

  for _, pair in ipairs(swapPairs) do
    recordTileDiff(pair.tileA, pair.beforeA)
    recordTileDiff(pair.tileB, pair.beforeB)
  end

  if not changed then
    -- Fallback for environments/tests where swapCells swaps cell references
    -- instead of mutating tile pixel arrays in-place.
    for _, pair in ipairs(swapPairs) do
      local tileA = pair.tileA
      local tileB = pair.tileB
      local beforeA = pair.beforeA
      local beforeB = pair.beforeB
      if tileA and tileB and beforeA and beforeB and type(tileA.index) == "number" and type(tileB.index) == "number" then
        for i = 1, 64 do
          local a = beforeA[i] or 0
          local b = beforeB[i] or 0
          if a ~= b then
            local px = (i - 1) % 8
            local py = math.floor((i - 1) / 8)
            undoRedo:recordPixelChange(bankIdx, tileA.index, px, py, a, b)
            undoRedo:recordPixelChange(bankIdx, tileB.index, px, py, b, a)
            changed = true
          end
        end
      end
    end
  end

  if not changed then
    undoRedo:cancelPaintEvent()
    return false
  end

  return undoRedo:finishPaintEvent() and true or false
end

local function ppuNametableTileLayer(win, layerIndex)
  if not WindowCaps.isPpuFrame(win) then
    return false
  end
  local L = win.layers and win.layers[layerIndex]
  return L and L.kind == "tile"
end

--- True when tile-drag undo must snapshot numeric nametable bytes (not win:get handles).
--- Sketch Tile-mode rearrange uses nametableBytes; get() returns ephemeral {kind=sketch_nt,...}
--- tables that must not be stored as before/after.
local function recordsNametableByteDrag(win, layerIndex)
  if ppuNametableTileLayer(win, layerIndex) then
    return true
  end
  if WindowCaps.isSketchCanvas(win)
    and type(win.nametableBytes) == "table"
    and type(win.setNametableByteAt) == "function"
  then
    return true
  end
  return false
end

local function ppuNametableByteAt(win, col, row, layerIndex)
  if not (win and win.nametableBytes) then
    return nil
  end
  local cols = tonumber(win.cols) or 0
  if cols <= 0 then
    return nil
  end
  local idx = row * cols + col + 1
  local layer = layerIndex and win.layers and win.layers[layerIndex]
  if layer then
    local NametableTilesController = require("controllers.ppu.nametable_tiles_controller")
    if NametableTilesController.isOnTheFlyReplacementCell(layer, col, row, cols) then
      local base = win._onTheFlyBaseByIdx
      if type(base) == "table" and base[idx] ~= nil then
        return base[idx]
      end
    end
  end
  return win.nametableBytes[idx]
end

local function makeTileDragRecorder(undoRedo, mode)
  if not (undoRedo and undoRedo.addDragEvent) then return nil end

  local byKey = {}
  local order = {}

  local function keyFor(win, li, col, row)
    return tostring(win) .. "|" .. tostring(li) .. "|" .. tostring(col) .. "|" .. tostring(row)
  end

  local function stageCell(win, layerIndex, col, row, beforeOverride)
    if not (win and layerIndex) then return end
    if type(col) ~= "number" or type(row) ~= "number" then return end

    local key = keyFor(win, layerIndex, col, row)
    if byKey[key] then return end

    local before
    if recordsNametableByteDrag(win, layerIndex) then
      before = ppuNametableByteAt(win, col, row, layerIndex)
      if before == nil then
        before = 0
      end
    else
      before = beforeOverride
      if before == nil and win.get then
        before = win:get(col, row, layerIndex)
      end
    end

    local rec = {
      win = win,
      layerIndex = layerIndex,
      col = col,
      row = row,
      before = before,
    }
    byKey[key] = rec
    order[#order + 1] = rec
  end

  local onTheFly = nil

  local function attachOnTheFly(info)
    onTheFly = info
  end

  local function commit()
    local changes = {}

    for _, rec in ipairs(order) do
      local after
      if recordsNametableByteDrag(rec.win, rec.layerIndex) then
        after = ppuNametableByteAt(rec.win, rec.col, rec.row, rec.layerIndex)
        if after == nil then
          after = 0
        end
      elseif rec.win and rec.win.get then
        after = rec.win:get(rec.col, rec.row, rec.layerIndex)
      end
      if rec.before ~= after then
        local ch = {
          win = rec.win,
          layerIndex = rec.layerIndex,
          col = rec.col,
          row = rec.row,
          before = rec.before,
          after = after,
        }
        if recordsNametableByteDrag(rec.win, rec.layerIndex) then
          ch.isNametableByte = true
        end
        changes[#changes + 1] = ch
      end
    end

    if #changes > 0 or (onTheFly and onTheFly.before and onTheFly.after) then
      local gctx = rawget(_G, "ctx")
      local tilesPool = gctx and gctx.app and gctx.app.appEditState and gctx.app.appEditState.tilesPool
      local event = {
        type = "tile_drag",
        mode = onTheFly and "on_the_fly" or (mode or "move"),
        tilesPool = (onTheFly and onTheFly.tilesPool) or tilesPool,
        changes = (#changes > 0) and changes or nil,
      }
      if onTheFly then
        event.win = onTheFly.win
        event.layerIndex = onTheFly.layerIndex
        event.before = onTheFly.before
        event.after = onTheFly.after
      end
      undoRedo:addDragEvent(event)
    end
  end

  return {
    stageCell = stageCell,
    attachOnTheFly = attachOnTheFly,
    commit = commit,
  }
end

local function canDropOnWindow(dst)
  if not dst then return false end
  if WindowCaps.isChrLike(dst) then return false end
  return true
end

local function buildChrPixelPaintPayloadFromDrag(drag)
  if not (drag and drag.chrPixelPaint == true) then
    return nil
  end

  local entries = {}
  local width, height = 1, 1
  local group = drag.tileGroup
  if group and group.entries and #group.entries > 0 then
    for _, entry in ipairs(group.entries) do
      entries[#entries + 1] = {
        offsetCol = entry.offsetCol or 0,
        offsetRow = entry.offsetRow or 0,
        item = entry.item,
      }
    end
    width = math.max(1, math.floor(tonumber(group.spanCols) or 1))
    height = math.max(1, math.floor(tonumber(group.spanRows) or 1))
  else
    entries[1] = {
      offsetCol = 0,
      offsetRow = 0,
      item = drag.item,
    }
  end

  if #entries == 0 then
    return nil
  end

  return {
    kind = "tile",
    chrPixelPaint = true,
    sourceWin = drag.srcWin,
    sourceSelectionMode = (group and group.sourceSelectionMode) or "8x8",
    entries = entries,
    width = width,
    height = height,
    count = #entries,
  }
end

local function handleSketchChrPixelPaintDrop(env, x, y, wm, dst)
  local drag = env and env.drag
  local payload = buildChrPixelPaintPayloadFromDrag(drag)
  if not payload then
    env.clearDragState(false)
    return true
  end

  local dstLayer = dst:getActiveLayerIndex() or drag.srcLayer or 1
  local layer = dst.layers and dst.layers[dstLayer]
  if not (layer and layer.kind == "tile") then
    env.clearDragState(false)
    return true
  end

  local ok, col, row = dst:toGridCoords(x, y)
  if not ok or type(col) ~= "number" or type(row) ~= "number" then
    col, row = MultiSelectController.getGridCoordsClamped(dst, x, y)
  end
  if type(col) ~= "number" or type(row) ~= "number" then
    env.clearDragState(false)
    return true
  end

  local result = KeyboardClipboardController.applyFrozenPixelPaintToChr(
    env.ctx,
    dst,
    dstLayer,
    payload,
    { anchorCol = col, anchorRow = row }
  )
  local count = tonumber(result and result.count) or 0
  if count > 0 then
    if env.markUnsaved then
      env.markUnsaved("tile_move")
    end
    if dst.setSelected and result.firstCol then
      wm:setFocus(dst)
      dst:setSelected(result.firstCol, result.firstRow, dstLayer)
    end
    StatusHelpers.setStatusFromEnv(
      env,
      (count == 1) and "Painted 1 CHR tile from sketch" or string.format("Painted %d CHR tiles from sketch", count)
    )
    env.clearDragState(true)
  else
    StatusHelpers.setStatusFromEnv(env, (result and result.reason) or "Nothing painted")
    env.clearDragState(false)
  end
  return true
end

local function getSpriteLayerGridSize(dst, layer)
  local cw = dst and dst.cellW or 8
  local ch = dst and dst.cellH or 8
  local cols = layer.cols or dst.cols or layer.visibleCols or dst.visibleCols
    or math.floor(SpriteController.SPRITE_X_RANGE / cw)
  local rows = layer.rows or dst.rows or layer.visibleRows or dst.visibleRows
    or math.floor(SpriteController.SPRITE_Y_RANGE / ch)
  return cols, rows
end

local function getEntryBounds(entries)
  local minOffsetCol, maxOffsetCol = 0, 0
  local minOffsetRow, maxOffsetRow = 0, 0

  for i, entry in ipairs(entries or {}) do
    local offsetCol = entry.offsetCol or 0
    local offsetRow = entry.offsetRow or 0
    if i == 1 then
      minOffsetCol, maxOffsetCol = offsetCol, offsetCol
      minOffsetRow, maxOffsetRow = offsetRow, offsetRow
    else
      if offsetCol < minOffsetCol then minOffsetCol = offsetCol end
      if offsetCol > maxOffsetCol then maxOffsetCol = offsetCol end
      if offsetRow < minOffsetRow then minOffsetRow = offsetRow end
      if offsetRow > maxOffsetRow then maxOffsetRow = offsetRow end
    end
  end

  return minOffsetCol, maxOffsetCol, minOffsetRow, maxOffsetRow
end

local function getEntriesSpan(entries)
  local minOffsetCol, maxOffsetCol, minOffsetRow, maxOffsetRow = getEntryBounds(entries)
  return (maxOffsetCol - minOffsetCol) + 1, (maxOffsetRow - minOffsetRow) + 1
end

local function windowHasMirrorXPreview(win)
  return win ~= nil and win._mirrorXPreview == true and not WindowCaps.isAnyPaletteWindow(win)
end

--- Group layout flip only when the source alone is Mirror-X.
--- Destination Mirror X remaps the drop point; the window transform mirrors the group as a whole.
--- Flipping offsets for a mirrored dest double-applies layout and looks like per-tile mirrors.
local function shouldMirrorGroupOffsetsForDrop(srcWin, dstWin)
  return windowHasMirrorXPreview(srcWin) and not windowHasMirrorXPreview(dstWin)
end

local function copyEntryWithMirroredOffsetCol(entry)
  local copy = {}
  for k, v in pairs(entry) do
    copy[k] = v
  end
  copy.offsetCol = -(entry.offsetCol or 0)
  return copy
end

local function mirrorEntriesOffsetColsAroundAnchor(entries)
  if not entries then
    return nil
  end
  local out = {}
  for i, entry in ipairs(entries) do
    out[i] = copyEntryWithMirroredOffsetCol(entry)
  end
  return out
end

--- Horizontally mirror a drag group's offsets around the hover anchor (offset 0 stays under the cursor).
local function mirrorTileGroupOffsetsAroundAnchor(group)
  if not group then
    return nil
  end
  local mirrored = {}
  for k, v in pairs(group) do
    mirrored[k] = v
  end
  mirrored.entries = mirrorEntriesOffsetColsAroundAnchor(group.entries)
  if group.spriteEntries then
    mirrored.spriteEntries = mirrorEntriesOffsetColsAroundAnchor(group.spriteEntries)
  end
  if group.minOffsetCol ~= nil or group.maxOffsetCol ~= nil then
    local minC = group.minOffsetCol or 0
    local maxC = group.maxOffsetCol or 0
    mirrored.minOffsetCol = -maxC
    mirrored.maxOffsetCol = -minC
  end
  if group.spriteMinOffsetCol ~= nil or group.spriteMaxOffsetCol ~= nil then
    local minC = group.spriteMinOffsetCol or 0
    local maxC = group.spriteMaxOffsetCol or 0
    mirrored.spriteMinOffsetCol = -maxC
    mirrored.spriteMaxOffsetCol = -minC
  end
  return mirrored
end

local function resolveDropTileGroup(group, srcWin, dstWin)
  if not group then
    return nil
  end
  if shouldMirrorGroupOffsetsForDrop(srcWin, dstWin) then
    return mirrorTileGroupOffsetsAroundAnchor(group)
  end
  return group
end

function M.resolveDropTileGroup(group, srcWin, dstWin)
  return resolveDropTileGroup(group, srcWin, dstWin)
end

local function getGroupSpriteFootprintRows(entries, layer)
  local spanRows = select(2, getEntriesSpan(entries))
  local mode = layer and layer.mode or "8x8"
  local spriteRows = (mode == "8x16") and 2 or 1
  return spanRows + spriteRows - 1, spriteRows
end

local function getTooltipTextForReason(reason)
  if reason == "out_of_bounds" then
    return "out of bounds"
  end
  if reason == "not_enough_area" then
    return "not enough area to drop"
  end
  if reason == "chr_8x8_multi_into_sprite_8x16" then
    return "8x8 tile payload cannot drop into 8x16 sprite layer"
  end
  if reason == "tile_not_in_pattern_table" then
    return CHR_DROP_PPU_PATTERN_MSG
  end
  if reason == "sketch_owned_pattern_table" then
    return CHR_DROP_SKETCH_OWNED_MSG
  end
  if reason == "pattern_table_overflow" then
    return "Would exceed pattern table CHR capacity (256 tiles, or 128× 8×16 pairs)"
  end
  if reason == "pattern_table_bad_ranges" then
    return "pattern table ranges are invalid"
  end
  return nil
end

local function getHoveredAnchorCell(dst, x, y)
  if not dst then return nil, nil end
  if dst.isInContentArea and not dst:isInContentArea(x, y) then
    return nil, nil
  end

  local ok, col, row = dst:toGridCoords(x, y)
  if ok and type(col) == "number" and type(row) == "number" then
    return col, row
  end
  return nil, nil
end

--- Layer/canvas pixel under the pointer (honors `_mirrorXPreview` via remap + inset origin).
local function screenToLayerPixel(dst, x, y)
  if not dst then
    return nil, nil
  end
  local sx, sy = x, y
  if dst.remapPreviewMirrorScreenXYIfNeeded then
    sx, sy = dst:remapPreviewMirrorScreenXYIfNeeded(x, y)
  end
  if dst.screenToAbsoluteCanvasXY then
    local px, py = dst:screenToAbsoluteCanvasXY(sx, sy)
    if type(px) == "number" and type(py) == "number" then
      return math.floor(px + 0.5), math.floor(py + 0.5)
    end
  end

  local z = (dst.getZoomLevel and dst:getZoomLevel()) or dst.zoom or 1
  local cw = dst.cellW or 8
  local ch = dst.cellH or 8
  local scol = dst.scrollCol or 0
  local srow = dst.scrollRow or 0
  local originX, originY = dst.x, dst.y
  if type(dst.getInsetContentScreenRect) == "function" then
    local ox, oy = dst:getInsetContentScreenRect()
    if type(ox) == "number" and type(oy) == "number" then
      originX, originY = ox, oy
    end
  end
  local cx = (sx - originX) / z
  local cy = (sy - originY) / z
  return math.floor((cx + scol * cw) + 0.5), math.floor((cy + srow * ch) + 0.5)
end

local function getHoveredAnchorPixel(dst, x, y)
  if not dst then return nil, nil end
  if dst.isInContentArea and not dst:isInContentArea(x, y) then
    return nil, nil
  end
  return screenToLayerPixel(dst, x, y)
end

local function getChrGroupEntriesForDestination(group, layer)
  if not (group and layer) then return nil end
  if layer.kind ~= "sprite" then
    return group.entries
  end
  if (layer.mode or "8x8") ~= "8x16" then
    return group.entries
  end
  if group.sourceSelectionMode == "8x16" and group.spriteEntries and #group.spriteEntries > 0 then
    return group.spriteEntries
  end
  return group.entries
end

local function isBlockedChr8x8ToSprite8x16(group, layer)
  return layer
    and layer.kind == "sprite"
    and (layer.mode or "8x8") == "8x16"
    and group
    and group.sourceSelectionMode ~= "8x16"
end

local function buildChrGroupPlacements(dst, entries, anchorCol, anchorRow, anchorPixelX, anchorPixelY)
  local cw = dst.cellW or 8
  local ch = dst.cellH or 8
  local placements = {}

  for _, entry in ipairs(entries or {}) do
    local placement = {
      item = entry.item,
      bottomItem = entry.bottomItem,
      offsetCol = entry.offsetCol or 0,
      offsetRow = entry.offsetRow or 0,
    }
    if type(anchorCol) == "number" and type(anchorRow) == "number" then
      placement.col = anchorCol + placement.offsetCol
      placement.row = anchorRow + placement.offsetRow
    end
    if type(anchorPixelX) == "number" and type(anchorPixelY) == "number" then
      placement.pixelX = anchorPixelX + placement.offsetCol * cw
      placement.pixelY = anchorPixelY + placement.offsetRow * ch
    end
    placements[#placements + 1] = placement
  end

  return placements
end

local function getChrPatternTableGroupDropState(env, dst, x, y, drag, wm)
  if not (WindowCaps.isPatternTable(dst) and drag and drag.tileGroup) then
    return nil
  end

  if dst.isInContentArea and not dst:isInContentArea(x, y) then
    return nil
  end

  local state = {
    dst = dst,
    dstLayer = 1,
    layer = dst.layers and dst.layers[1],
    valid = false,
    reason = nil,
    patternTableAppend = true,
    anchorCol = nil,
    anchorRow = nil,
    planErrText = nil,
    placements = nil,
  }

  local layer = state.layer
  if not (layer and layer.kind == "tile") then
    state.reason = "pattern_table_bad_ranges"
    return state
  end

  wm = wm or (env and env.wm) or (env and env.ctx and env.ctx.app and env.ctx.app.wm) or nil
  if SketchCanvasPackController.isSketchOwnedPatternTable(dst, wm) then
    state.reason = "sketch_owned_pattern_table"
    state.planErrText = CHR_DROP_SKETCH_OWNED_MSG
    return state
  end

  if type(dst.isPatternTableInteractionLocked) == "function" then
    local locked = select(1, dst:isPatternTableInteractionLocked(1))
    if locked then
      state.reason = "pattern_layer_not_ready"
      return state
    end
  end

  local previewLayer = PpuRange.patternTableLayerEffectiveForChrDropPreview(layer, drag.srcWin)

  local tg = drag.tileGroup
  if PpuRange.chrUses8x16TileLayout(drag.srcWin) then
    if not (tg.spriteEntries and #tg.spriteEntries > 0) then
      return nil
    end
  else
    if not (tg.entries and #tg.entries > 0) then
      return nil
    end
  end

  local planned, addCount, planErr, orderedRefs = PpuRange.planPatternRangesFromChrTileGroup(
    drag.srcWin,
    drag.srcLayer or 1,
    drag.tileGroup
  )

  layer.patternTable = type(layer.patternTable) == "table" and layer.patternTable or {}
  layer.patternTable.ranges = type(layer.patternTable.ranges) == "table" and layer.patternTable.ranges or {}
  local currentTotal, cerr = PpuRange.patternTableLogicalSize(layer.patternTable)
  if cerr then
    state.reason = "pattern_table_bad_ranges"
    return state
  end

  if planErr then
    state.reason = "pattern_table_plan_failed"
    state.planErrText = planErr
    return state
  end

  local parityOk, parityErr = PpuRange.patternTableAppendChrParityOk(previewLayer, currentTotal, addCount)
  if not parityOk then
    state.reason = "pattern_table_plan_failed"
    state.planErrText = parityErr or "8×16 pattern table parity check failed"
    return state
  end

  if type(addCount) ~= "number" or currentTotal + addCount > 256 then
    state.reason = "pattern_table_overflow"
    return state
  end

  for ri, rng in ipairs(planned or {}) do
    local verr = PpuRange.validatePatternRangeAppendShape(rng, ri)
    if verr then
      state.reason = "pattern_table_plan_failed"
      state.planErrText = verr
      return state
    end
  end

  state.valid = true
  local firstCol, firstRow
  local synthetic = {}
  local li = currentTotal
  for _, ref in ipairs(orderedRefs or {}) do
    local col, row = PpuRange.patternTableGridCellForLogicalIndex(dst, previewLayer, li)
    if type(col) ~= "number" or type(row) ~= "number" then
      state.valid = false
      state.reason = "pattern_table_overflow"
      state.placements = nil
      return state
    end
    if not firstCol then
      firstCol = col
      firstRow = row
    end
    synthetic[#synthetic + 1] = {
      item = ref.item,
      offsetCol = col - firstCol,
      offsetRow = row - firstRow,
    }
    li = li + 1
  end

  state.anchorCol = firstCol
  state.anchorRow = firstRow
  state.placements = buildChrGroupPlacements(dst, synthetic, firstCol, firstRow)
  return state
end

local function getChrGroupDropState(env, x, y, wm)
  local drag = env and env.drag
  if not (drag and drag.active and drag.tileGroup and WindowCaps.isChrLike(drag.srcWin)) then
    return nil
  end

  local dst = wm and wm:windowAt(x, y) or nil
  if not dst or dst.isPalette or not canDropOnWindow(dst) then
    return nil
  end
  if WindowCaps.isPatternTable(dst) then
    return getChrPatternTableGroupDropState(env, dst, x, y, drag, wm)
  end
  if not (WindowCaps.isStaticOrAnimationArt(dst) or WindowCaps.isPpuFrame(dst)) then
    return nil
  end

  local dstLayer = (dst.getActiveLayerIndex and dst:getActiveLayerIndex()) or drag.srcLayer or 1
  local layer = dst.layers and dst.layers[dstLayer] or nil
  if not (layer and (layer.kind == "tile" or layer.kind == "sprite")) then
    return nil
  end

  if layer.kind == "sprite" and env.isSpriteLayerDropBlocked and env.isSpriteLayerDropBlocked(dst, layer, drag.srcWin) then
    return nil
  end

  local cols, rows
  if layer.kind == "sprite" then
    cols, rows = getSpriteLayerGridSize(dst, layer)
  else
    cols, rows = dst.cols or 0, dst.rows or 0
  end
  if cols <= 0 or rows <= 0 then
    return nil
  end

  local state = {
    dst = dst,
    dstLayer = dstLayer,
    srcWin = drag.srcWin,
    srcLayer = drag.srcLayer,
    layer = layer,
    anchorCol = nil,
    anchorRow = nil,
    anchorPixelX = nil,
    anchorPixelY = nil,
    placements = nil,
    footprintCols = 0,
    footprintRows = 0,
    spriteRows = 1,
    valid = false,
    reason = nil,
  }

  if type(dst.isPatternTableInteractionLocked) == "function" then
    local locked = select(1, dst:isPatternTableInteractionLocked(dstLayer))
    if locked then
      state.reason = "pattern_layer_not_ready"
      return state
    end
  end

  if isBlockedChr8x8ToSprite8x16(drag.tileGroup, layer) then
    state.reason = "chr_8x8_multi_into_sprite_8x16"
    return state
  end

  local dropTileGroup = resolveDropTileGroup(drag.tileGroup, drag.srcWin, dst)
  state.dropTileGroup = dropTileGroup

  local placementEntries = getChrGroupEntriesForDestination(dropTileGroup, layer)
  if not placementEntries or #placementEntries == 0 then
    return state
  end

  local skipPatternCheck = (layer.kind == "tile" and layer._runtimePatternTableRefLayer == true)
  if not skipPatternCheck and (WindowCaps.isPpuFrame(dst) or WindowCaps.isOamAnimation(dst)) then
    for _, entry in ipairs(placementEntries) do
      if not chrTileMappedToDestinationPpuPatternTable(dst, dstLayer, drag.srcWin, entry.item, drag.srcLayer) then
        state.reason = "tile_not_in_pattern_table"
        return state
      end
    end
  end

  local spanCols, spanRows = getEntriesSpan(placementEntries)
  local minOffsetCol, maxOffsetCol, minOffsetRow, maxOffsetRow = getEntryBounds(placementEntries)

  local footprintRows, spriteRows = spanRows, 1
  if layer.kind == "sprite" then
    footprintRows, spriteRows = getGroupSpriteFootprintRows(placementEntries, layer)
  end

  state.footprintCols = spanCols
  state.footprintRows = footprintRows
  state.spriteRows = spriteRows

  if spanCols > cols or footprintRows > rows then
    state.reason = "not_enough_area"
    return state
  end

  if layer.kind == "sprite" then
    local anchorPixelX, anchorPixelY = getHoveredAnchorPixel(dst, x, y)
    state.anchorPixelX = anchorPixelX
    state.anchorPixelY = anchorPixelY
    if type(anchorPixelX) ~= "number" or type(anchorPixelY) ~= "number" then
      return state
    end

    local cw = dst.cellW or 8
    local ch = dst.cellH or 8
    local spriteW = cw
    local spriteH = spriteRows * ch
    local originX = layer.originX or 0
    local originY = layer.originY or 0
    local minWorldX = -originX
    local minWorldY = -originY
    local maxWorldX = cols * cw - spriteW - originX
    local maxWorldY = rows * ch - spriteH - originY

    state.placements = buildChrGroupPlacements(dst, placementEntries, nil, nil, anchorPixelX, anchorPixelY)
    for _, placement in ipairs(state.placements or {}) do
      if placement.pixelX < minWorldX
        or placement.pixelX > maxWorldX
        or placement.pixelY < minWorldY
        or placement.pixelY > maxWorldY
      then
        state.reason = "out_of_bounds"
        return state
      end
    end

    state.valid = true
    return state
  end

  local anchorCol, anchorRow = getHoveredAnchorCell(dst, x, y)
  state.anchorCol = anchorCol
  state.anchorRow = anchorRow
  if type(anchorCol) ~= "number" or type(anchorRow) ~= "number" then
    return state
  end

  local minCol = anchorCol + minOffsetCol
  local maxCol = anchorCol + maxOffsetCol
  local minRow = anchorRow + minOffsetRow
  local maxRow = anchorRow + maxOffsetRow + spriteRows - 1
  if minCol < 0 or maxCol >= cols or minRow < 0 or maxRow >= rows then
    state.reason = "out_of_bounds"
    state.placements = buildChrGroupPlacements(dst, placementEntries, anchorCol, anchorRow)
    return state
  end

  state.valid = true
  state.placements = buildChrGroupPlacements(dst, placementEntries, anchorCol, anchorRow)
  return state
end

local function recordSpriteLayerChrDropUndo(app, win, layerIndex, itemIndices)
  local undoRedo = app and app.undoRedo
  if not (undoRedo and undoRedo.addDragEvent and itemIndices and #itemIndices > 0) then
    return
  end
  local layer = win and win.layers and win.layers[layerIndex]
  if not (layer and layer.kind == "sprite") then
    return
  end
  local actions = {}
  for _, itemIdx in ipairs(itemIndices) do
    local sprite = layer.items and layer.items[itemIdx]
    if sprite then
      local afterState = SpriteStateSnapshot.captureSpriteState(sprite)
      if afterState then
        local beforeState = {
          worldX = afterState.worldX,
          worldY = afterState.worldY,
          x = afterState.x,
          y = afterState.y,
          dx = afterState.dx,
          dy = afterState.dy,
          hasMoved = afterState.hasMoved,
          removed = true,
        }
        if not SpriteStateSnapshot.statesEqual(beforeState, afterState) then
          actions[#actions + 1] = {
            win = win,
            layerIndex = layerIndex,
            sprite = sprite,
            created = true,
            before = beforeState,
            after = afterState,
          }
        end
      end
    end
  end
  if #actions > 0 then
    undoRedo:addDragEvent({
      type = "sprite_drag",
      mode = "copy",
      actions = actions,
    })
  end
end

local function applyChrGroupToSpriteLayer(state, tilesPool)
  if not (state and state.valid and state.layer and state.layer.kind == "sprite" and tilesPool) then
    return nil
  end

  local itemIndices = {}
  for _, placement in ipairs(state.placements or {}) do
    local item = resolveChrTileItem(state.srcWin, placement.item, state.srcLayer)
    local itemIndex = SpriteController.addSpriteToLayer(
      state.layer,
      item,
      placement.pixelX,
      placement.pixelY,
      tilesPool
    )
    if itemIndex then
      itemIndices[#itemIndices + 1] = itemIndex
    end
  end

  if #itemIndices == 0 then
    return nil
  end

  SpriteController.setSpriteSelection(state.layer, itemIndices)
  state.layer.selectedSpriteIndex = itemIndices[1]
  return itemIndices
end

local function getPpuNametableByte(win, col, row)
  if not ((WindowCaps.isPpuFrame(win) or WindowCaps.isSketchReflectNametable(win)) and win.nametableBytes) then
    return nil, false
  end

  local cols = tonumber(win.cols) or 0
  local rows = tonumber(win.rows) or 0
  if cols <= 0 or rows <= 0 then
    return nil, false
  end
  if col < 0 or col >= cols or row < 0 or row >= rows then
    return nil, false
  end

  local idx = (row * cols + col) + 1
  if idx < 1 or idx > #win.nametableBytes then
    return nil, false
  end

  local byte = win.nametableBytes[idx]
  if type(byte) ~= "number" then
    return nil, false
  end

  return byte, true
end

local function setPpuNametableByte(win, col, row, byteVal, app, layerIdx)
  if not ((WindowCaps.isPpuFrame(win) or WindowCaps.isSketchReflectNametable(win)) and win.setNametableByteAt) then
    return false
  end

  local tilesPool = app and app.appEditState and app.appEditState.tilesPool
  win:setNametableByteAt(col, row, byteVal, tilesPool, layerIdx)
  return true
end

local function getTransparentPpuByte(win, layerIdx)
  return 0x00
end

local function handleSameCellDrop(dst, col, row, drag, wm, dstLayer)
  if drag.srcWin == dst and col == drag.srcCol and row == drag.srcRow then
    if dst.setSelected then
      wm:setFocus(dst)
      dst:setSelected(col, row, dstLayer)
    end
    return true
  end
  return false
end

local function handleChrBankCopy(dst, col, row, drag, dstLayer)
  if WindowCaps.isChrLike(drag.srcWin) then
    if dst.set then
      dst:set(col, row, resolveChrTileItem(drag.srcWin, drag.item, drag.srcLayer), dstLayer)
    end
    return true
  end
  return false
end

local function handleChrBankCopyToSpriteLayer(env, dst, x, y, drag, dstLayer)
  if not (WindowCaps.isChrLike(drag.srcWin) and drag.item) then
    return false
  end

  if not (dst and dst.layers and dstLayer) then
    return false
  end

  local layer = dst.layers[dstLayer]
  if not (layer and layer.kind == "sprite") then
    return false
  end

  if (layer.mode or "8x8") == "8x16" and ((drag.srcWin and drag.srcWin.orderMode) ~= "oddEven") then
    StatusHelpers.setStatusFromEnv(env, "8x8 tile payload cannot drop into 8x16 sprite layer")
    return false
  end

  if env.isSpriteLayerDropBlocked and env.isSpriteLayerDropBlocked(dst, layer, drag.srcWin) then
    StatusHelpers.setStatusFromEnv(env, "Cannot drop CHR tiles onto sprite layers in this window")
    return false
  end

  local pixelX, pixelY = screenToLayerPixel(dst, x, y)
  if type(pixelX) ~= "number" or type(pixelY) ~= "number" then
    return false
  end

  local cw = dst.cellW or 8
  local ch = dst.cellH or 8
  local cols, rows = getSpriteLayerGridSize(dst, layer)
  local spriteRows = ((layer.mode or "8x8") == "8x16") and 2 or 1
  local spriteW = cw
  local spriteH = spriteRows * ch
  local originX = layer.originX or 0
  local originY = layer.originY or 0
  local minWorldX = -originX
  local minWorldY = -originY
  local maxWorldX = cols * cw - spriteW - originX
  local maxWorldY = rows * ch - spriteH - originY

  if pixelX < minWorldX or pixelX > maxWorldX or pixelY < minWorldY or pixelY > maxWorldY then
    StatusHelpers.setStatusFromEnv(env, "out of bounds")
    return false
  end

  local app = env.ctx and env.ctx.app
  local tilesPool = app and app.appEditState and app.appEditState.tilesPool
  if not tilesPool then
    return false
  end

  local item = resolveChrTileItem(drag.srcWin, drag.item, drag.srcLayer)
  local itemIndex = SpriteController.addSpriteToLayer(layer, item, pixelX, pixelY, tilesPool)
  if itemIndex then
    SpriteController.setSpriteSelection(layer, { itemIndex })
    layer.selectedSpriteIndex = itemIndex
    recordSpriteLayerChrDropUndo(app, dst, dstLayer, { itemIndex })
    StatusHelpers.setStatusFromEnv(env, "")
    return true
  end

  return false
end

local function handleTileMove(src, dst, col, row, drag, dstLayer)
  if not drag.srcWin or WindowCaps.isChrLike(drag.srcWin) then return false end

  if src == dst then
    local srcLayer = drag.srcLayer or (src.getActiveLayerIndex and src:getActiveLayerIndex()) or 1
    local L = src:getLayer(srcLayer)
    if L then
      local srcIdx = (drag.srcRow * src.cols + drag.srcCol) + 1
      L.items[srcIdx] = nil
    end
  else
    if src.removeAt then
      src:removeAt(drag.srcCol, drag.srcRow, drag.srcLayer, drag.srcStackIndex)
    end
  end

  if dst.set then
    dst:set(col, row, drag.item, dstLayer)
  end
  return true
end

local function handleTileSwap(src, dst, col, row, drag, dstLayer, dstItem)
  if not drag.srcWin or WindowCaps.isChrLike(drag.srcWin) then return false end

  local srcLayer = drag.srcLayer or (src.getActiveLayerIndex and src:getActiveLayerIndex()) or 1
  local srcCol = drag.srcCol
  local srcRow = drag.srcRow
  local srcItem = drag.item

  if src and src.set then
    src:set(srcCol, srcRow, dstItem, srcLayer)
  end
  if dst and dst.set then
    dst:set(col, row, srcItem, dstLayer)
  end
  return true
end

function M.handleTileDrop(env, x, y, wm)
  local drag = env and env.drag
  if not (drag and drag.active and drag.item) then return false end

  local src = drag.srcWin
  local srcIsChr = WindowCaps.isChrLike(src)
  local srcIsPatternTable = WindowCaps.isPatternTable(src)
  local dst = wm:windowAt(x, y)
  local app = env.ctx and env.ctx.app
  local undoRedo = app and app.undoRedo
  -- Pattern tables are tile catalogs (like CHR): drops out of them are always copies.
  local recorder = makeTileDragRecorder(
    undoRedo,
    ((drag.copyMode or srcIsChr or srcIsPatternTable) and "copy") or "move"
  )

  local sketchChrPaintDrop = drag.chrPixelPaint == true and dst and WindowCaps.isChrLike(dst)

  if src and dst and src ~= dst and (not srcIsChr) and not sketchChrPaintDrop then
    if not allowsPatternTableToPpuNametableDrop(src, dst) then
      env.clearDragState(false)
      return true
    end
  end

  if sketchChrPaintDrop then
    return handleSketchChrPixelPaintDrop(env, x, y, wm, dst)
  end

  if src and dst and src == dst and WindowCaps.isChrLike(dst) and dst.swapCells then
    local ok, col, row = dst:toGridCoords(x, y)
    if ok and type(col) == "number" and type(row) == "number" then
      local dstLayer = dst:getActiveLayerIndex() or drag.srcLayer or 1
      local edits = app and app.edits
      local bankIdx = dst.currentBank
      local swapUndoContext = {}
      local swapped = false
      local cols = tonumber(dst.cols) or 0
      local rows = tonumber(dst.rows) or 0

      local function isInBounds(c, r)
        if cols <= 0 or rows <= 0 then
          return true
        end
        return c >= 0 and c < cols and r >= 0 and r < rows
      end

      local function swapPair(srcCol, srcRow, dstCol, dstRow)
        if not (
          type(srcCol) == "number"
          and type(srcRow) == "number"
          and type(dstCol) == "number"
          and type(dstRow) == "number"
        ) then
          return
        end
        if (srcCol == dstCol and srcRow == dstRow) then
          return
        end
        if not (isInBounds(srcCol, srcRow) and isInBounds(dstCol, dstRow)) then
          return
        end

        appendChrSwapUndoPairs(
          swapUndoContext,
          buildChrSwapUndoContext(dst, dstLayer, srcCol, srcRow, dstCol, dstRow)
        )
        dst:swapCells(srcCol, srcRow, dstCol, dstRow, edits, bankIdx, app and app.appEditState)
        swapped = true
      end

      if drag.tileGroup and drag.tileGroup.entries and #drag.tileGroup.entries > 0 then
        local swapEntries = drag.tileGroup.entries
        if drag.tileGroup.sourceSelectionMode == "8x16"
          and drag.tileGroup.spriteEntries
          and #drag.tileGroup.spriteEntries > 0
        then
          -- 8x16 pair swaps are performed from top-half entries only;
          -- swapCells handles both halves for oddEven mode.
          swapEntries = drag.tileGroup.spriteEntries
        end

        for _, entry in ipairs(swapEntries) do
          local srcCol = entry.srcCol
          if type(srcCol) ~= "number" then
            srcCol = (drag.srcCol or 0) + (entry.offsetCol or 0)
          end
          local srcRow = entry.srcRow
          if type(srcRow) ~= "number" then
            srcRow = (drag.srcRow or 0) + (entry.offsetRow or 0)
          end
          local dstCol = col + (entry.offsetCol or 0)
          local dstRow = row + (entry.offsetRow or 0)
          swapPair(srcCol, srcRow, dstCol, dstRow)
        end
      else
        swapPair(drag.srcCol, drag.srcRow, col, row)
      end

      local recordedSwapPaint = swapped and recordChrSwapAsPaintEvent(undoRedo, bankIdx, swapUndoContext) or false
      if (not recordedSwapPaint) and env.markUnsaved then
        env.markUnsaved("tile_move")
      end
      if dst.setSelected then
        wm:setFocus(dst)
        dst:setSelected(col, row, dstLayer)
      end
      env.clearDragState(true)
      return true
    end
  end

  if srcIsChr and drag.tileGroup then
    local chrGroupState = getChrGroupDropState(env, x, y, wm)
    if not (chrGroupState and chrGroupState.valid) then
      if chrGroupState and chrGroupState.reason == "tile_not_in_pattern_table" then
        notifyChrDropPatternTableRejected(env)
      elseif chrGroupState and chrGroupState.reason == "sketch_owned_pattern_table" then
        notifyChrDropSketchOwnedRejected(env)
      else
        local reasonText = chrGroupState and (chrGroupState.planErrText or getTooltipTextForReason(chrGroupState.reason)) or nil
        if reasonText and env.ctx and env.ctx.app then
          if env.ctx.app.setStatus then
            StatusHelpers.setStatusFromEnv(env, reasonText)
          end
        end
      end
      env.clearDragState(false)
      return true
    end

    dst = chrGroupState.dst
    local dstLayer = chrGroupState.dstLayer
    local layer = chrGroupState.layer

    if chrGroupState.patternTableAppend and WindowCaps.isPatternTable(dst) then
      if app and app.applyChrTileGroupToPatternTableWindow then
        local ok = app:applyChrTileGroupToPatternTableWindow(dst, drag)
        if ok and env.markUnsaved then
          env.markUnsaved("tile_move")
        end
        wm:setFocus(dst)
        env.clearDragState(ok == true)
        return true
      end
      env.clearDragState(false)
      return true
    end

    if layer.kind == "sprite" then
      local tilesPool = app and app.appEditState and app.appEditState.tilesPool
      local itemIndices = applyChrGroupToSpriteLayer(chrGroupState, tilesPool)
      if itemIndices and #itemIndices > 0 then
        recordSpriteLayerChrDropUndo(app, dst, dstLayer, itemIndices)
        wm:setFocus(dst)
        StatusHelpers.setStatusFromEnv(env, "")
        env.clearDragState(true)
        return true
      end
      env.clearDragState(false)
      return true
    end

    if recorder then
      for _, placement in ipairs(chrGroupState.placements or {}) do
        recorder.stageCell(dst, dstLayer, placement.col, placement.row)
      end
    end

    local applyResult = MultiSelectController.applyTileDragGroup(dst, dstLayer, chrGroupState.dropTileGroup or drag.tileGroup, chrGroupState.anchorCol, chrGroupState.anchorRow, {
      copyMode = true,
      srcWin = src,
      srcLayer = drag.srcLayer,
      tilesPool = app and app.appEditState and app.appEditState.tilesPool,
    })
    if applyResult and applyResult.count and applyResult.count > 0 and dst.setSelected and applyResult.firstCol then
      wm:setFocus(dst)
      dst:setSelected(applyResult.firstCol, applyResult.firstRow, dstLayer)
    end
    if recorder then recorder.commit() end
    env.clearDragState(true)
    return true
  end

  if not dst or dst.isPalette then
    env.clearDragState(false)
    return true
  end

  local dstLayer = dst:getActiveLayerIndex() or drag.srcLayer or 1

  if not canDropOnWindow(dst) then
    env.clearDragState(false)
    return true
  end

  local layer = dst.layers and dst.layers[dstLayer]
  local isSpriteLayer = layer and layer.kind == "sprite"
  if isSpriteLayer and (WindowCaps.isPpuFrame(dst) or WindowCaps.isOamAnimation(dst)) then
    StatusHelpers.setStatusFromEnv(env, "Cannot drop items onto sprite layers in this window")
    env.clearDragState(false)
    return true
  end

  if isSpriteLayer and srcIsChr then
    if handleChrBankCopyToSpriteLayer(env, dst, x, y, drag, dstLayer) then
      wm:setFocus(dst)
      env.clearDragState(true)
      return true
    end
    env.clearDragState(false)
    return true
  end

  local ok, col, row = dst:toGridCoords(x, y)
  if not ok or type(col) ~= "number" or type(row) ~= "number" then
    col, row = MultiSelectController.getGridCoordsClamped(dst, x, y)
  end
  if type(col) ~= "number" or type(row) ~= "number" then
    env.clearDragState(false)
    return true
  end

  if drag.tileGroup then
    if not WindowCaps.isNametableTileEditableLayer(dst, layer) then
      env.clearDragState(false)
      return true
    end

    if WindowCaps.isPatternTable(dst) then
      StatusHelpers.setStatusFromEnv(env, "Pattern table: paint pixels or adjust ranges only")
      env.clearDragState(false)
      return true
    end

    local dropTileGroup = resolveDropTileGroup(drag.tileGroup, src, dst)
    local anchorCol, anchorRow = MultiSelectController.clampTileDropAnchor(dst, dropTileGroup, col, row)
    if type(anchorCol) ~= "number" or type(anchorRow) ~= "number" then
      env.clearDragState(false)
      return true
    end

    local effectiveCopyMode = drag.copyMode == true or srcIsPatternTable
    if srcIsPatternTable and WindowCaps.isPpuFrame(dst) then
      for _, entry in ipairs(dropTileGroup.entries or {}) do
        if not chrTileMappedToDestinationPpuPatternTable(dst, dstLayer, src, entry.item, drag.srcLayer) then
          notifyChrDropPatternTableRejected(env)
          env.clearDragState(false)
          return true
        end
      end
    end

    local srcLayer = drag.srcLayer or dstLayer
    local NametableTilesController = require("controllers.ppu.nametable_tiles_controller")
    local srcLayerTbl = src.layers and src.layers[srcLayer]
    local hasOnTheFly = false
    if WindowCaps.isPpuFrame(src) then
      for _, entry in ipairs(dropTileGroup.entries or {}) do
        if NametableTilesController.isOnTheFlyReplacementCell(srcLayerTbl, entry.srcCol, entry.srcRow, src.cols) then
          hasOnTheFly = true
          break
        end
      end
    end
    if hasOnTheFly and (effectiveCopyMode or src ~= dst) then
      StatusHelpers.setStatusFromEnv(env, "On-the-fly replacement tiles can only be moved onto a normal tile")
      env.clearDragState(false)
      return true
    end
    local otfBefore = nil
    if hasOnTheFly then
      otfBefore = NametableTilesController.captureOnTheFlyListState(srcLayerTbl)
    end

    if recorder then
      if not effectiveCopyMode then
        for _, entry in ipairs(dropTileGroup.entries or {}) do
          recorder.stageCell(src, srcLayer, entry.srcCol, entry.srcRow, entry.item)
        end
      end
      for _, entry in ipairs(dropTileGroup.entries or {}) do
        local dstCol = anchorCol + (entry.offsetCol or 0)
        local dstRow = anchorRow + (entry.offsetRow or 0)
        recorder.stageCell(dst, dstLayer, dstCol, dstRow)
      end
    end

    local tilesPool = app and app.appEditState and app.appEditState.tilesPool
    local applyResult = MultiSelectController.applyTileDragGroup(dst, dstLayer, dropTileGroup, anchorCol, anchorRow, {
      copyMode = effectiveCopyMode,
      srcWin = src,
      srcLayer = srcLayer,
      tilesPool = tilesPool,
    })
    if not applyResult then
      if hasOnTheFly then
        StatusHelpers.setStatusFromEnv(env, "On-the-fly replacement tiles can only be moved onto a normal tile")
      end
      env.clearDragState(false)
      return true
    end
    if applyResult.count and applyResult.count > 0 and dst.setSelected and applyResult.firstCol then
      wm:setFocus(dst)
      dst:setSelected(applyResult.firstCol, applyResult.firstRow, dstLayer)
    end
    if hasOnTheFly and otfBefore and recorder and recorder.attachOnTheFly then
      recorder.attachOnTheFly({
        win = src,
        layerIndex = srcLayer,
        tilesPool = tilesPool,
        before = otfBefore,
        after = NametableTilesController.captureOnTheFlyListState(srcLayerTbl),
      })
    end
    if recorder then recorder.commit() end
    env.clearDragState(true)
    return true
  end

  local dstItem = dst.get and dst:get(col, row, dstLayer)

  if handleSameCellDrop(dst, col, row, drag, wm, dstLayer) then
    env.clearDragState(false)
    return true
  end

  if WindowCaps.isPatternTable(dst) then
    if srcIsChr then
      notifyChrDropPatternTableRejected(env)
    else
      StatusHelpers.setStatusFromEnv(env, "Pattern table: paint pixels or adjust ranges only")
    end
    env.clearDragState(false)
    return true
  end

  if not srcIsChr and WindowCaps.isPatternTable(src) and not drag.copyMode then
    local allowPpuNametablePlace = WindowCaps.isPpuFrame(dst) and ppuNametableTileLayerAt(dst, dstLayer)
    if not allowPpuNametablePlace then
      StatusHelpers.setStatusFromEnv(env, "Cannot move tiles out of pattern tables (copy-drag still works)")
      env.clearDragState(false)
      return true
    end
  end

  if (WindowCaps.isPpuFrame(src) and WindowCaps.isPpuFrame(dst))
    or (WindowCaps.isSketchReflectNametable(src) and WindowCaps.isSketchReflectNametable(dst))
  then
    local srcLayer = drag.srcLayer or (src.getActiveLayerIndex and src:getActiveLayerIndex()) or 1

    -- Same-window PPU/sketch tile move should use the native swap path so we only
    -- recompress/write once (avoids transient intermediate budget states).
    local srcLayerTbl = src.layers and src.layers[srcLayer]
    local dstLayerTbl = dst.layers and dst.layers[dstLayer]
    local NametableTilesController = require("controllers.ppu.nametable_tiles_controller")
    local srcOnTheFly = NametableTilesController.isOnTheFlyReplacementCell(srcLayerTbl, drag.srcCol, drag.srcRow, src.cols)
    local dstOnTheFly = NametableTilesController.isOnTheFlyReplacementCell(dstLayerTbl, col, row, dst.cols)
    if srcOnTheFly or dstOnTheFly then
      if drag.copyMode or src ~= dst or not src.swapCells or not srcOnTheFly or dstOnTheFly then
        StatusHelpers.setStatusFromEnv(env, "On-the-fly replacement tiles can only be moved onto a normal tile")
        env.clearDragState(false)
        return true
      end
      local moved = src:swapCells(drag.srcCol, drag.srcRow, col, row)
      if moved ~= true then
        env.clearDragState(false)
        return true
      end
      if env.markUnsaved then env.markUnsaved("tile_move") end
      if dst.setSelected then
        wm:setFocus(dst)
        dst:setSelected(col, row, dstLayer)
      end
      env.clearDragState(true)
      return true
    end

    if not drag.copyMode and src == dst and (src.swapCells or src.swapNametableBytesAt) then
      if recorder then
        recorder.stageCell(src, srcLayer, drag.srcCol, drag.srcRow)
        recorder.stageCell(dst, dstLayer, col, row)
      end

      if src.swapCells then
        src:swapCells(drag.srcCol, drag.srcRow, col, row)
      else
        src:swapNametableBytesAt(drag.srcCol, drag.srcRow, col, row)
      end
      if env.markUnsaved then env.markUnsaved("tile_move") end

      if dst.setSelected then
        wm:setFocus(dst)
        dst:setSelected(col, row, dstLayer)
      end
      if recorder then recorder.commit() end

      env.clearDragState(true)
      return true
    end

    local srcByte, srcValid = getPpuNametableByte(src, drag.srcCol, drag.srcRow)
    local dstByte, dstValid = getPpuNametableByte(dst, col, row)

    if not (srcValid and dstValid) then
      env.clearDragState(false)
      return true
    end

    if recorder then
      if not drag.copyMode then
        recorder.stageCell(src, srcLayer, drag.srcCol, drag.srcRow)
      end
      recorder.stageCell(dst, dstLayer, col, row)
    end

    if drag.copyMode then
      setPpuNametableByte(dst, col, row, srcByte, app, dstLayer)
    else
      setPpuNametableByte(dst, col, row, srcByte, app, dstLayer)
      if src == dst then
        setPpuNametableByte(src, drag.srcCol, drag.srcRow, dstByte, app, srcLayer)
      else
        local transparentByte = getTransparentPpuByte(src, srcLayer)
        setPpuNametableByte(src, drag.srcCol, drag.srcRow, transparentByte, app, srcLayer)
      end
      if env.markUnsaved then env.markUnsaved("tile_move") end
    end

    if dst.setSelected then
      wm:setFocus(dst)
      dst:setSelected(col, row, dstLayer)
    end
    if recorder then recorder.commit() end

    env.clearDragState(true)
    return true
  end

  if srcIsChr then
    if not chrTileMappedToDestinationPpuPatternTable(dst, dstLayer, src, drag.item, drag.srcLayer) then
      notifyChrDropPatternTableRejected(env)
      env.clearDragState(false)
      return true
    end
    if recorder then recorder.stageCell(dst, dstLayer, col, row) end
    handleChrBankCopy(dst, col, row, drag, dstLayer)
  else
    local patternToPpuNametable = WindowCaps.isPatternTable(src) and WindowCaps.isPpuFrame(dst)
      and ppuNametableTileLayerAt(dst, dstLayer) ~= nil
    if patternToPpuNametable then
      if not chrTileMappedToDestinationPpuPatternTable(dst, dstLayer, src, drag.item, drag.srcLayer) then
        notifyChrDropPatternTableRejected(env)
        env.clearDragState(false)
        return true
      end
      if recorder then recorder.stageCell(dst, dstLayer, col, row) end
      if dst.set then
        dst:set(col, row, drag.item, dstLayer)
      end
    elseif drag.copyMode then
      if recorder then recorder.stageCell(dst, dstLayer, col, row) end
      if dst.set then
        dst:set(col, row, drag.item, dstLayer)
      end
    else
      if not dstItem then
        if recorder then
          local srcLayer = drag.srcLayer or (src and src.getActiveLayerIndex and src:getActiveLayerIndex()) or 1
          recorder.stageCell(src, srcLayer, drag.srcCol, drag.srcRow, drag.item)
          recorder.stageCell(dst, dstLayer, col, row)
        end
        handleTileMove(src, dst, col, row, drag, dstLayer)
      else
        if recorder then
          local srcLayer = drag.srcLayer or (src and src.getActiveLayerIndex and src:getActiveLayerIndex()) or 1
          recorder.stageCell(src, srcLayer, drag.srcCol, drag.srcRow, drag.item)
          recorder.stageCell(dst, dstLayer, col, row)
        end
        handleTileSwap(src, dst, col, row, drag, dstLayer, dstItem)
      end
    end
  end

  if dst.setSelected then
    wm:setFocus(dst)
    dst:setSelected(col, row, dstLayer)
  end
  if recorder then recorder.commit() end

  env.clearDragState(true)
  return true
end

function M.getHoverDropState(env, x, y, wm)
  return getChrGroupDropState(env, x, y, wm)
end

function M.getHoverTooltipCandidate(env, x, y, wm)
  local state = getChrGroupDropState(env, x, y, wm)
  local text = state and (state.planErrText or getTooltipTextForReason(state.reason)) or nil
  if not text then
    return nil
  end
  return {
    text = text,
    immediate = true,
    key = table.concat({
      text,
      tostring(state and state.dst),
      tostring(state and state.dstLayer),
      tostring(state and state.anchorCol),
      tostring(state and state.anchorRow),
    }, "|"),
  }
end

return M
