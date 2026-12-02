-- image_import_controller.lua
-- Handles importing indexed PNG images into CHR bank windows.
-- Converts 4-color indexed PNG images to NES tiles (8x8 patterns).

local chr = require("chr")
local BankCanvasSupport = require("controllers.chr.bank_canvas_support")
local Tile = require("ui.windows_system.tile_item")
local DebugController = require("controllers.dev.debug_controller")
local ChrDuplicateSync = require("controllers.chr.duplicate_sync_controller")
local PngPaletteMappingController = require("controllers.png.palette_mapping_controller")
local WindowCaps = require("controllers.window.window_capabilities")
local MultiSelectController = require("controllers.input_support.multi_select_controller")
local PatternLayerGate = require("controllers.window.pattern_layer_gate")

local M = {}

----------------------------------------------------------------------
-- Validation
----------------------------------------------------------------------

--- Validate that image dimensions are multiples of 8
--  Returns: true, nil on success, or false, errorMessage on failure
local function validateImageDimensions(width, height)
  if width % 8 ~= 0 then
    return false, string.format("Image width (%d) must be a multiple of 8", width)
  end
  if height % 8 ~= 0 then
    return false, string.format("Image height (%d) must be a multiple of 8", height)
  end
  return true
end

--- Validate that image has at most 4 colors (indexed)
--  imgData: LOVE2D ImageData object
--  Returns: true, nil on success, or false, errorMessage on failure
local function validateImageColors(imgData)
  local width, height = imgData:getWidth(), imgData:getHeight()
  local colorSet = {}
  local colorCount = 0
  
  -- Sample all pixels to count unique colors
  for y = 0, height - 1 do
    for x = 0, width - 1 do
      local r, g, b, a = imgData:getPixel(x, y)
      -- Skip fully transparent pixels (alpha = 0)
      if a > 0 then
        local key = string.format("%d_%d_%d", math.floor(r * 255), math.floor(g * 255), math.floor(b * 255))
        if not colorSet[key] then
          colorSet[key] = true
          colorCount = colorCount + 1
          if colorCount > 4 then
            return false, string.format("Image has more than 4 colors (%d found)", colorCount)
          end
        end
      end
    end
  end
  
  return true
end

----------------------------------------------------------------------
-- Image to indexed color conversion
----------------------------------------------------------------------

-- Build a mapping from unique colors (sorted darkest->lightest) to indices 0..3.
-- Returns: map[key]=index, uniqueCount
local function buildBrightnessIndexMap(imgData)
  return PngPaletteMappingController.buildBrightnessRankMap(imgData, {
    rankStart = 0,
    maxRank = 3,
  })
end

--- Convert image pixels to indexed 0-3 by brightness rank ((R+G+B)/3).
-- Fully transparent pixels are index 0 only. Opaque colors, including black,
-- rank from 1 so they stay separate from transparency. With no transparency,
-- the darkest opaque color is index 0. Does NOT remap through palette slot order.
-- uniqueCount includes transparency as one of the four slots.
local function convertToIndexedByBrightness(imgData)
  local width, height = imgData:getWidth(), imgData:getHeight()
  local hasTransparency = PngPaletteMappingController.imageHasTransparency(imgData)
  local brightnessToIndex, uniqueCount
  if hasTransparency then
    brightnessToIndex, uniqueCount = PngPaletteMappingController.buildBrightnessRankMap(imgData, {
      rankStart = 1,
      maxRank = 3,
    })
    uniqueCount = (tonumber(uniqueCount) or 0) + 1
  else
    brightnessToIndex, uniqueCount = buildBrightnessIndexMap(imgData)
  end
  local indexedData = {}

  for y = 0, height - 1 do
    indexedData[y + 1] = {}
    for x = 0, width - 1 do
      local r, g, b, a = imgData:getPixel(x, y)
      if a == 0 then
        indexedData[y + 1][x + 1] = 0
      else
        local key = PngPaletteMappingController.rgbKeyFromFloats(r, g, b)
        indexedData[y + 1][x + 1] = brightnessToIndex[key] or 0
      end
    end
  end

  return indexedData, brightnessToIndex, uniqueCount or 0
end

----------------------------------------------------------------------
-- Tile encoding
----------------------------------------------------------------------

--- Encode a single 8x8 tile from indexed pixel data
--  pixels: array of 64 values (0-3) in row-major order (pixels[y*8 + x + 1])
--  Returns: array of 16 bytes representing the tile in CHR format
local function encodeTile(pixels)
  local bytes, err = chr.encodeTile(pixels)
  if not bytes then
    error(err or "encodeTile failed")
  end
  return bytes
end

-- Tile pattern comparison (for PPU frame imports)
----------------------------------------------------------------------

--- Compare two 8x8 pixel patterns for exact match
--  pattern1, pattern2: arrays of 64 values (0-3) in row-major order
--  Returns: true if patterns match exactly, false otherwise
local function compareTilePatterns(pattern1, pattern2)
  if not pattern1 or not pattern2 or #pattern1 ~= 64 or #pattern2 ~= 64 then
    return false
  end
  
  for i = 1, 64 do
    if pattern1[i] ~= pattern2[i] then
      return false
    end
  end
  
  return true
end

--- Find matching tile index in CHR bank for a given 8x8 pattern
--  pattern: array of 64 values (0-3) in row-major order
--  bankBytes: CHR bank byte array
--  maxTiles: maximum number of tiles to search (default 512)
--  Returns: tileIndex (0-based) if match found, nil otherwise
local function findMatchingTile(pattern, bankBytes, maxTiles)
  maxTiles = maxTiles or 512
  
  for tileIndex = 0, maxTiles - 1 do
    -- Decode tile from CHR bank
    local tilePixels, err = chr.decodeTile(bankBytes, tileIndex)
    if tilePixels and #tilePixels == 64 then
      -- Compare patterns
      if compareTilePatterns(pattern, tilePixels) then
        return tileIndex
      end
    end
  end
  
  return nil
end

----------------------------------------------------------------------
-- Main import function
----------------------------------------------------------------------

--- Import an indexed PNG image into a CHR bank window
--  file: LOVE2D File object (PNG file)
--  win: CHR bank window object
--  startCol, startRow: starting tile coordinates (0-based) where to place the image
--  appEditState: application state containing tilesPool, chrBanksBytes, currentBank, etc.
--  edits: edits table to record changes (optional)
--  orderMode: optional order mode ("normal" or "8x16") - defaults to "normal"
--  app: optional app table (used for syncDuplicateTiles behavior)
--  Returns: success (boolean), message (string)
function M.importImageToCHRWindow(file, win, startCol, startRow, appEditState, edits, orderMode, undoRedo, app)
  -- Validate inputs
  if not file then
    return false, "No file provided"
  end
  
  if not WindowCaps.isChrLike(win) then
    return false, "Target window must be a CHR bank window"
  end
  
  if not appEditState then
    return false, "appEditState is required"
  end
  
  if not appEditState.chrBanksBytes or not appEditState.tilesPool then
    return false, "CHR banks or tiles pool not initialized"
  end
  
  local bankIdx = win.currentBank or appEditState.currentBank
  if not bankIdx or not appEditState.chrBanksBytes[bankIdx] then
    return false, "Current CHR bank not available"
  end
  
  -- Load image data from file
  -- First try to read file as binary data
  file:open("r")
  local fileData = file:read()
  file:close()
  
  if not fileData or #fileData == 0 then
    return false, "Could not read file data"
  end
  
  -- Create FileData object and load image
  local ok, fileDataObj = pcall(function()
    return love.filesystem.newFileData(fileData, file:getFilename() or "image.png")
  end)
  
  if not ok or not fileDataObj then
    return false, "Failed to create FileData: " .. (tostring(fileDataObj) or "unknown error")
  end
  
  local ok2, imgData = pcall(function()
    return love.image.newImageData(fileDataObj)
  end)
  
  if not ok2 or not imgData then
    return false, "Failed to decode image: " .. (tostring(imgData) or "unknown error")
  end
  
  local width, height = imgData:getWidth(), imgData:getHeight()
  
  -- Validate dimensions (must be multiple of 8)
  local validDims, dimError = validateImageDimensions(width, height)
  if not validDims then
    return false, dimError
  end
  
  -- Validate color count (must be <= 4)
  local validColors, colorError = validateImageColors(imgData)
  if not validColors then
    return false, colorError
  end
  
  -- Convert to indexed color data by PNG brightness rank ((R+G+B)/3).
  -- Palette is used for display only; do not remap ranks through palette slot order
  -- (that swaps mid indices when e.g. slot 1 is white and slot 2 is darker).
  local indexedData, _, uniqueCount = convertToIndexedByBrightness(imgData)
  if not indexedData then
    return false, "Could not map PNG colors"
  end
  uniqueCount = math.floor(tonumber(uniqueCount) or 0)
  if uniqueCount > 4 then
    return false, string.format("Image has more than 4 colors (%d found)", uniqueCount)
  end
  
  -- Calculate how many tiles we need
  local tilesWide = math.floor(width / 8)
  local tilesHigh = math.floor(height / 8)
  
  -- Validate that we have enough space in the bank
  local maxTiles = 512  -- Each CHR bank has 512 tiles (0-511)
  local bankBytes = appEditState.chrBanksBytes[bankIdx]
  
  -- Calculate starting tile index based on startCol, startRow
  -- The visual position in the window maps to a tile index based on order mode
  local bankCols = win.cols or 16
  local visualPos = startRow * bankCols + startCol
  
  -- Map visual position to actual tile index based on order mode
  orderMode = orderMode or "normal"
  local startTileIndex
  if orderMode == "normal" then
    startTileIndex = visualPos
  else
    -- 8x16 mode: reverse the mapping used in bank_view_controller
    local row = math.floor(visualPos / bankCols)
    local col = visualPos % bankCols
    local pair = math.floor(row / 2)
    local isOdd = (row % 2 == 1)
    startTileIndex = pair * 32 + col * 2 + (isOdd and 1 or 0)
  end
  
  if startTileIndex >= maxTiles then
    return false, string.format("Starting position (%d, %d) is out of bank bounds", startCol, startRow)
  end
  
  -- Note: We validate each tile position individually during the import loop
  -- since visual positions may not map to sequential tile indices in 8x16 mode
  
  -- Convert image to tiles and write to bank
  -- Calculate tile indices for each position, accounting for order mode
  local tilesWritten = 0
  local trackUndo = undoRedo
    and undoRedo.startPaintEvent
    and undoRedo.recordPixelChange
    and undoRedo.finishPaintEvent
    and (undoRedo.activeEvent == nil)
  if trackUndo then
    undoRedo:startPaintEvent()
  end
  local function finalizeUndo()
    if not trackUndo then return end
    if undoRedo.activeEvent then
      undoRedo:finishPaintEvent()
    end
  end
  local syncChangedTargets = { list = {}, _set = {} }
  
  for tileY = 0, tilesHigh - 1 do
    for tileX = 0, tilesWide - 1 do
      -- Calculate visual position for this tile
      local visualCol = startCol + tileX
      local visualRow = startRow + tileY
      local visualPos = visualRow * bankCols + visualCol
      
      -- Map visual position to actual tile index based on order mode
      local tileIndex
      if orderMode == "normal" then
        tileIndex = visualPos
      else
        -- 8x16 mode: reverse the mapping
        local row = math.floor(visualPos / bankCols)
        local col = visualPos % bankCols
        local pair = math.floor(row / 2)
        local isOdd = (row % 2 == 1)
        tileIndex = pair * 32 + col * 2 + (isOdd and 1 or 0)
      end
      
      -- Validate tile index is within bounds
      if tileIndex >= maxTiles then
        finalizeUndo()
        return false, string.format("Tile at visual position (%d, %d) maps to out-of-bounds tile index %d", 
          visualCol, visualRow, tileIndex)
      end
      
      -- Extract 8x8 pixel block for this tile
      local tilePixels = {}
      for y = 0, 7 do
        for x = 0, 7 do
          local imgX = tileX * 8 + x
          local imgY = tileY * 8 + y
          local color = indexedData[imgY + 1][imgX + 1] or 0
          tilePixels[y * 8 + x + 1] = color
        end
      end
      
      -- Encode tile to bytes
      local tileBytes = encodeTile(tilePixels)
      local syncTargets = ChrDuplicateSync.getSyncGroup(
        appEditState,
        bankIdx,
        tileIndex,
        ChrDuplicateSync.isEnabledForWindow(app, win)
      )
      if #syncTargets == 0 then
        syncTargets = { { bank = bankIdx, tileIndex = tileIndex } }
      end

      for _, target in ipairs(syncTargets) do
        local tBank = target.bank
        local tTileIndex = target.tileIndex
        local tBankBytes = appEditState.chrBanksBytes and appEditState.chrBanksBytes[tBank]
        if not tBankBytes or tTileIndex == nil then
          goto next_target
        end

        local beforePixels = nil
        if trackUndo then
          local decoded = chr.decodeTile(tBankBytes, tTileIndex)
          if decoded and #decoded == 64 then
            beforePixels = decoded
          end
        end

        -- Write tile bytes to target tile (16 bytes per tile)
        local base = tTileIndex * 16
        for i = 1, 16 do
          tBankBytes[base + i] = tileBytes[i]
        end

        if beforePixels then
          for y = 0, 7 do
            for x = 0, 7 do
              local pixelIndex = y * 8 + x + 1
              local beforeValue = beforePixels[pixelIndex] or 0
              local afterValue = tilePixels[pixelIndex] or 0
              if beforeValue ~= afterValue then
                undoRedo:recordPixelChange(tBank, tTileIndex, x, y, beforeValue, afterValue)
              end
            end
          end
        end

        -- Update tile in pool if it exists
        local tilesPool = appEditState.tilesPool[tBank]
        if tilesPool and tilesPool[tTileIndex] then
          tilesPool[tTileIndex]:loadFromCHR(tBankBytes, tTileIndex)
        end

        -- Record edits for this tile
        if edits then
          local GameArtController = require("controllers.game_art.game_art_controller")
          for y = 0, 7 do
            for x = 0, 7 do
              local pixelIndex = y * 8 + x + 1
              local color = tilePixels[pixelIndex]
              GameArtController.recordEdit(edits, tBank, tTileIndex, x, y, color)
            end
          end
        end

        do
          local keyId = string.format("%d:%d", tBank, tTileIndex)
          if not syncChangedTargets._set[keyId] then
            syncChangedTargets._set[keyId] = true
            syncChangedTargets.list[#syncChangedTargets.list + 1] = { bank = tBank, tileIndex = tTileIndex }
          end
        end

        ::next_target::
      end
      
      tilesWritten = tilesWritten + 1
    end
  end

  if appEditState then
    if #syncChangedTargets.list > 0 then
      ChrDuplicateSync.updateTiles(appEditState, syncChangedTargets.list)
    else
      ChrDuplicateSync.reindexBank(appEditState, bankIdx)
    end
  end

  if #syncChangedTargets.list > 0 then
    for _, target in ipairs(syncChangedTargets.list) do
      BankCanvasSupport.invalidateTile(app, target.bank, target.tileIndex)
    end
  else
    BankCanvasSupport.invalidateBank(app, bankIdx)
  end
  finalizeUndo()

  return true, string.format("Imported %d tiles (%dx%d) starting at tile (%d, %d)", 
    tilesWritten, tilesWide, tilesHigh, startCol, startRow)
end

--- Import an indexed PNG into a standalone Pattern table window.
--  Same decode/palette path as CHR import, but each 8x8 frame is written through
--  `patternTable.ranges` into the mapped bank + tileIndex (shared tilesPool refs).
--  Sketch-owned pattern tables are rejected.
--  Unmapped slots are skipped. Frames that fall outside the PT grid are clipped.
function M.importImageToPatternTableWindow(file, win, startCol, startRow, appEditState, edits, undoRedo, app)
  if not file then
    return false, "No file provided"
  end
  if not WindowCaps.isPatternTable(win) then
    return false, "Target window must be a Pattern table window"
  end
  if not appEditState then
    return false, "appEditState is required"
  end
  if not appEditState.chrBanksBytes or not appEditState.tilesPool then
    return false, "CHR banks or tiles pool not initialized"
  end

  local SketchCanvasPackController = require("controllers.game_art.sketch_canvas_pack_controller")
  local wm = app and app.wm or nil
  if SketchCanvasPackController.isSketchOwnedPatternTable(win, wm) then
    return false, SketchCanvasPackController.SKETCH_OWNED_PATTERN_TABLE_MSG
  end

  local layer = win.layers and win.layers[1] or nil
  if not (layer and layer.kind == "tile") then
    return false, "Pattern table has no tile layer"
  end

  local PpuRange = require("controllers.app.ppu_frame_range_helpers")
  local patternTable = layer.patternTable
  local map, mapErr = PpuRange.buildPatternTableMapAllowPartial(patternTable)
  if not map then
    return false, mapErr or "Invalid pattern table mapping"
  end
  local mapCount = 0
  for _ in pairs(map) do
    mapCount = mapCount + 1
  end
  if mapCount == 0 then
    return false, "Pattern table has no mapped tiles (add CHR/ROM ranges first)"
  end

  startCol = math.max(0, math.floor(tonumber(startCol) or 0))
  startRow = math.max(0, math.floor(tonumber(startRow) or 0))

  file:open("r")
  local fileData = file:read()
  file:close()
  if not fileData or #fileData == 0 then
    return false, "Could not read file data"
  end

  local ok, fileDataObj = pcall(function()
    return love.filesystem.newFileData(fileData, file:getFilename() or "image.png")
  end)
  if not ok or not fileDataObj then
    return false, "Failed to create FileData: " .. (tostring(fileDataObj) or "unknown error")
  end

  local ok2, imgData = pcall(function()
    return love.image.newImageData(fileDataObj)
  end)
  if not ok2 or not imgData then
    return false, "Failed to decode image: " .. (tostring(imgData) or "unknown error")
  end

  local width, height = imgData:getWidth(), imgData:getHeight()
  local validDims, dimError = validateImageDimensions(width, height)
  if not validDims then
    return false, dimError
  end
  local validColors, colorError = validateImageColors(imgData)
  if not validColors then
    return false, colorError
  end

  local indexedData, _, uniqueCount = convertToIndexedByBrightness(imgData)
  if not indexedData then
    return false, "Could not map PNG colors"
  end
  uniqueCount = math.floor(tonumber(uniqueCount) or 0)
  if uniqueCount > 4 then
    return false, string.format("Image has more than 4 colors (%d found)", uniqueCount)
  end

  local tilesWide = math.floor(width / 8)
  local tilesHigh = math.floor(height / 8)
  local ptCols = math.max(1, math.floor(tonumber(win.cols) or 16))
  local ptRows = math.max(1, math.floor(tonumber(win.rows) or 16))
  local layoutMode = layer.mode or "8x8"
  local BankViewController = require("controllers.chr.bank_view_controller")

  local trackUndo = undoRedo
    and undoRedo.startPaintEvent
    and undoRedo.recordPixelChange
    and undoRedo.finishPaintEvent
    and (undoRedo.activeEvent == nil)
  if trackUndo then
    undoRedo:startPaintEvent()
  end
  local function finalizeUndo()
    if not trackUndo then return end
    if undoRedo.activeEvent then
      undoRedo:finishPaintEvent()
    end
  end

  local syncChangedTargets = { list = {}, _set = {} }
  local tilesWritten = 0
  local tilesSkippedUnmapped = 0
  local tilesClipped = 0
  local ensuredBanks = {}

  for tileY = 0, tilesHigh - 1 do
    for tileX = 0, tilesWide - 1 do
      local visualCol = startCol + tileX
      local visualRow = startRow + tileY
      if visualCol < 0 or visualRow < 0 or visualCol >= ptCols or visualRow >= ptRows then
        tilesClipped = tilesClipped + 1
        goto next_frame
      end

      local visualPos = visualRow * ptCols + visualCol
      local logicalIndex = BankViewController.chrOrderingIndexForGridPos(layoutMode, visualPos)
      local entry = map[logicalIndex]
      if not entry then
        tilesSkippedUnmapped = tilesSkippedUnmapped + 1
        goto next_frame
      end

      local bankIdx = tonumber(entry.bank)
      local tileIndex = tonumber(entry.tileIndex)
      if not bankIdx or tileIndex == nil then
        tilesSkippedUnmapped = tilesSkippedUnmapped + 1
        goto next_frame
      end

      if not appEditState.chrBanksBytes[bankIdx] then
        finalizeUndo()
        return false, string.format("CHR bank %d is not available for mapped tile", bankIdx)
      end
      if not ensuredBanks[bankIdx] then
        ensuredBanks[bankIdx] = true
        BankViewController.ensureBankTiles(appEditState, bankIdx)
      end

      local tilePixels = {}
      for y = 0, 7 do
        for x = 0, 7 do
          local imgX = tileX * 8 + x
          local imgY = tileY * 8 + y
          tilePixels[y * 8 + x + 1] = indexedData[imgY + 1][imgX + 1] or 0
        end
      end

      local tileBytes = encodeTile(tilePixels)
      local syncTargets = ChrDuplicateSync.getSyncGroup(
        appEditState,
        bankIdx,
        tileIndex,
        ChrDuplicateSync.isEnabledForWindow(app, win)
      )
      if #syncTargets == 0 then
        syncTargets = { { bank = bankIdx, tileIndex = tileIndex } }
      end

      for _, target in ipairs(syncTargets) do
        local tBank = target.bank
        local tTileIndex = target.tileIndex
        local tBankBytes = appEditState.chrBanksBytes and appEditState.chrBanksBytes[tBank]
        if not tBankBytes or tTileIndex == nil then
          goto next_target
        end

        local beforePixels = nil
        if trackUndo then
          local decoded = chr.decodeTile(tBankBytes, tTileIndex)
          if decoded and #decoded == 64 then
            beforePixels = decoded
          end
        end

        local base = tTileIndex * 16
        for i = 1, 16 do
          tBankBytes[base + i] = tileBytes[i]
        end

        if beforePixels then
          for y = 0, 7 do
            for x = 0, 7 do
              local pixelIndex = y * 8 + x + 1
              local beforeValue = beforePixels[pixelIndex] or 0
              local afterValue = tilePixels[pixelIndex] or 0
              if beforeValue ~= afterValue then
                undoRedo:recordPixelChange(tBank, tTileIndex, x, y, beforeValue, afterValue)
              end
            end
          end
        end

        local tilesPool = appEditState.tilesPool[tBank]
        if tilesPool and tilesPool[tTileIndex] then
          tilesPool[tTileIndex]:loadFromCHR(tBankBytes, tTileIndex)
        end

        if edits then
          local GameArtController = require("controllers.game_art.game_art_controller")
          for y = 0, 7 do
            for x = 0, 7 do
              local pixelIndex = y * 8 + x + 1
              GameArtController.recordEdit(edits, tBank, tTileIndex, x, y, tilePixels[pixelIndex])
            end
          end
        end

        do
          local keyId = string.format("%d:%d", tBank, tTileIndex)
          if not syncChangedTargets._set[keyId] then
            syncChangedTargets._set[keyId] = true
            syncChangedTargets.list[#syncChangedTargets.list + 1] = { bank = tBank, tileIndex = tTileIndex }
          end
        end

        ::next_target::
      end

      tilesWritten = tilesWritten + 1
      ::next_frame::
    end
  end

  if #syncChangedTargets.list > 0 then
    ChrDuplicateSync.updateTiles(appEditState, syncChangedTargets.list)
    for _, target in ipairs(syncChangedTargets.list) do
      BankCanvasSupport.invalidateTile(app, target.bank, target.tileIndex)
    end
  end

  local PatternTableDisplayController = require("controllers.game_art.pattern_table_display_controller")
  PatternTableDisplayController.populateTileLayerItemsFromPatternTable(win, 1, {
    tilesPool = appEditState.tilesPool,
    wm = wm,
    ensureTiles = function(bank)
      BankViewController.ensureBankTiles(appEditState, bank)
    end,
  })
  if win.invalidateTileLayerCanvas then
    win:invalidateTileLayerCanvas(1)
  end

  finalizeUndo()

  if tilesWritten == 0 then
    return false, "No mapped Pattern table slots to write into from that start position"
  end

  local msg = string.format(
    "Imported %d tiles into Pattern table map starting at (%d, %d)",
    tilesWritten,
    startCol,
    startRow
  )
  if tilesSkippedUnmapped > 0 or tilesClipped > 0 then
    msg = msg .. string.format(
      " (skipped %d unmapped, clipped %d out of bounds)",
      tilesSkippedUnmapped,
      tilesClipped
    )
  end
  return true, msg
end

----------------------------------------------------------------------
-- Shared PNG decode (sketch canvas import and other callers)
----------------------------------------------------------------------

--- Load a LOVE File as ImageData after open/read/close.
--  Returns: imgData or nil, err
function M.loadImageDataFromFile(file)
  if not file then
    return nil, "No file provided"
  end

  file:open("r")
  local fileData = file:read()
  file:close()

  if not fileData or #fileData == 0 then
    return nil, "Could not read file data"
  end

  local ok, fileDataObj = pcall(function()
    return love.filesystem.newFileData(fileData, file:getFilename() or "image.png")
  end)
  if not ok or not fileDataObj then
    return nil, "Failed to create FileData: " .. (tostring(fileDataObj) or "unknown error")
  end

  local ok2, imgData = pcall(function()
    return love.image.newImageData(fileDataObj)
  end)
  if not ok2 or not imgData then
    return nil, "Failed to decode image: " .. (tostring(imgData) or "unknown error")
  end

  return imgData
end

--- Decode a PNG file to a flat 1-based indexed pixel array (0-3).
--  Indices are brightness ranks ((R+G+B)/3, transparent as black).
--  paletteColors is accepted for API compat but not used for remapping.
--  Returns: flatPixels, width, height or nil, err
function M.decodePngFileToIndexedPixels(file, paletteColors)
  local imgData, err = M.loadImageDataFromFile(file)
  if not imgData then
    return nil, err
  end

  local width, height = imgData:getWidth(), imgData:getHeight()
  local Native = require("utils.ppux_sketch_native")
  if Native.isAvailable() then
    local flat, w, h = Native.imageDataToIndexed(imgData, paletteColors)
    if flat then
      return flat, w, h
    end
    -- Fall through on native failure (e.g. >4 colors still reported via Lua).
  end

  local indexedData, _, uniqueCount = convertToIndexedByBrightness(imgData)
  if not indexedData then
    return nil, "Could not map PNG colors"
  end

  uniqueCount = math.floor(tonumber(uniqueCount) or 0)
  if uniqueCount > 4 then
    return nil, string.format("Image has more than 4 colors (%d found)", uniqueCount)
  end

  local flat = {}
  for y = 1, height do
    local row = indexedData[y]
    for x = 1, width do
      flat[(y - 1) * width + x] = math.floor(tonumber(row and row[x]) or 0)
    end
  end

  return flat, width, height
end

local IMAGE_PASTE_NEEDS_SELECTION = "A selection is needed to paste the image data clipboard"
local PPU_IMAGE_PASTE_LAYER = "Image paste is only available for PPU frame nametable layers"
local CHR_IMAGE_PASTE_LAYER = "Image paste is only available for CHR and ROM bank windows"

local function resolveImagePasteLayerIndex(win, layerIndex)
  if type(layerIndex) == "number" then
    return layerIndex
  end
  if type(win.getActiveLayerIndex) == "function" then
    return win:getActiveLayerIndex()
  end
  if type(win.activeLayer) == "number" then
    return win.activeLayer
  end
  if type(win.activeLayerIndex) == "number" then
    return win.activeLayerIndex
  end
  return nil
end

--- 8x16 CHR/ROM selection stores the top cell and highlights the pair.
--- Expand to both tiles so the image lines up with that highlight.
local function expandChr8x16ImagePasteCells(win, cells)
  if not (WindowCaps.isChrLike(win) and win.orderMode == "oddEven") then
    return cells
  end
  local rows = tonumber(win.rows)
  local seen = {}
  local expanded = {}
  for _, cell in ipairs(cells) do
    local col = cell.col
    local top = cell.row - (cell.row % 2)
    for _, row in ipairs({ top, top + 1 }) do
      if row >= 0 and not (rows and rows > 0 and row >= rows) then
        local key = col .. ":" .. row
        if not seen[key] then
          seen[key] = true
          expanded[#expanded + 1] = { col = col, row = row }
        end
      end
    end
  end
  return expanded
end

--- Paint clipboard image quads onto selected tile cells.
--- A single selected cell takes the image's top-left 8x8. A multi-selection uses the
--- enclosing box: each selected cell takes the quad at that same offset, and cells
--- that are not selected are left alone. Quads outside the image are ignored.
--- Returns true, writtenCount or false, message.
local function pasteImageDataOntoSelectedTiles(app, win, imgData, layerIndex, layerError)
  layerIndex = resolveImagePasteLayerIndex(win, layerIndex)
  local layer = win.layers and win.layers[layerIndex]
  if not (layer and layer.kind == "tile" and layer.attrMode ~= true) then
    return false, layerError
  end

  local locked, lockReason = PatternLayerGate.isLayerInteractionLocked(win, layerIndex)
  if locked then
    return false, lockReason or "This layer cannot be edited"
  end

  local fallbackCol, fallbackRow
  if type(win.getSelected) == "function" then
    local col, row, selectedLayer = win:getSelected()
    if type(col) == "number" and type(row) == "number" and (selectedLayer == nil or selectedLayer == layerIndex) then
      fallbackCol, fallbackRow = col, row
    end
  end

  local cells = MultiSelectController.getSelectedTileCells(win, layerIndex, fallbackCol, fallbackRow)
  if #cells == 0 then
    return false, IMAGE_PASTE_NEEDS_SELECTION
  end
  cells = expandChr8x16ImagePasteCells(win, cells)

  if not (imgData and imgData.getWidth and imgData.getHeight and imgData.getPixel) then
    return false, "Clipboard image is invalid"
  end

  local width, height = imgData:getWidth(), imgData:getHeight()
  local dimOk, dimErr = validateImageDimensions(width, height)
  if not dimOk then
    return false, dimErr
  end

  local colorOk, colorErr = validateImageColors(imgData)
  if not colorOk then
    return false, colorErr
  end

  local indexedData, _, uniqueCount = convertToIndexedByBrightness(imgData)
  if not indexedData then
    return false, "Could not map PNG colors"
  end
  uniqueCount = math.floor(tonumber(uniqueCount) or 0)
  if uniqueCount > 4 then
    return false, string.format("Image has more than 4 colors (%d found)", uniqueCount)
  end

  local tilesWide = math.floor(width / 8)
  local tilesHigh = math.floor(height / 8)
  local minCol, minRow = cells[1].col, cells[1].row
  for i = 2, #cells do
    local cell = cells[i]
    if cell.col < minCol then
      minCol = cell.col
    end
    if cell.row < minRow then
      minRow = cell.row
    end
  end

  local undoRedo = app and app.undoRedo
  local startedUndo = false
  if undoRedo and type(undoRedo.startPaintEvent) == "function" and undoRedo.activeEvent == nil then
    undoRedo:startPaintEvent()
    startedUndo = true
  end

  local function finishUndo()
    if startedUndo and type(undoRedo.finishPaintEvent) == "function" then
      startedUndo = false
      undoRedo:finishPaintEvent()
    end
  end

  local function quadPixels(qx, qy)
    local out = {}
    local n = 1
    local x0 = qx * 8
    local y0 = qy * 8
    for y = 1, 8 do
      local row = indexedData[y0 + y]
      for x = 1, 8 do
        out[n] = row and row[x0 + x] or 0
        n = n + 1
      end
    end
    return out
  end

  local BrushController = require("controllers.input_support.brush_controller")
  local written = 0
  for _, cell in ipairs(cells) do
    local qx = cell.col - minCol
    local qy = cell.row - minRow
    if qx >= 0 and qy >= 0 and qx < tilesWide and qy < tilesHigh then
      local ok, err = BrushController.writeIndexedTilePixels(
        app,
        win,
        layerIndex,
        cell.col,
        cell.row,
        quadPixels(qx, qy)
      )
      if not ok and err ~= "empty" then
        finishUndo()
        return false, err or "Paste failed"
      end
      if ok then
        written = written + 1
      end
    end
  end

  finishUndo()
  if written == 0 then
    return false, "No selected tiles could take the image"
  end
  if app and type(app.markUnsaved) == "function" then
    app:markUnsaved("pixel_edit")
  end
  return true, written
end

--- Paste clipboard image pixels onto the selected nametable cells of a PPU frame.
--- Returns true, writtenCount or false, message.
function M.pasteImageDataToPpuNametableSelection(app, win, imgData, layerIndex)
  if not WindowCaps.isPpuFrame(win) then
    return false, PPU_IMAGE_PASTE_LAYER
  end
  return pasteImageDataOntoSelectedTiles(app, win, imgData, layerIndex, PPU_IMAGE_PASTE_LAYER)
end

--- Paste clipboard image pixels onto the selected tiles of a CHR or ROM bank window.
--- Same selection box as PPU frame nametable paste. An 8x16 pair layout also paints
--- the highlighted partner tile under the selected top cell.
--- Returns true, writtenCount or false, message.
function M.pasteImageDataToChrBankSelection(app, win, imgData, layerIndex)
  if not WindowCaps.isChrLike(win) then
    return false, CHR_IMAGE_PASTE_LAYER
  end
  return pasteImageDataOntoSelectedTiles(app, win, imgData, layerIndex, CHR_IMAGE_PASTE_LAYER)
end

return M
