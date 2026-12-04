-- Collapse nametable cells that show the same 8x8 pattern through different references.
-- The first cell in reading order keeps its reference. Later clones are rewritten to it.
-- CHR tiles and pattern-table ranges are left in place.

local PatternTableMapping = require("utils.pattern_table_mapping")
local NametableTilesController = require("controllers.ppu.nametable_tiles_controller")

local M = {}

local MAX_REPORT_LINES = 4

local function pixelsKey(tile)
  local pixels = tile and tile.pixels
  if type(pixels) ~= "table" then
    return nil
  end
  local chars = {}
  for i = 1, 64 do
    local v = pixels[i]
    if type(v) ~= "number" then
      return nil
    end
    chars[i] = string.char(math.floor(v) % 256)
  end
  return table.concat(chars)
end

local function distinctByteCount(seen)
  local n = 0
  for _ in pairs(seen) do
    n = n + 1
  end
  return n
end

local function plural(n, one, many)
  if n == 1 then
    return one
  end
  return many
end

function M.formatReport(report)
  report = report or {}
  local patternCount = report.patternCount or 0
  local cellCount = report.cellCount or 0
  local rewrittenCount = report.rewrittenCount or 0
  if patternCount <= 0 or rewrittenCount <= 0 then
    return "No cloned patterns. Each image already uses a single tile reference.", {}
  end

  local summary = string.format(
    "%d %s cloned across %d %s. %d %s the first reference.",
    patternCount,
    plural(patternCount, "pattern was", "patterns were"),
    cellCount,
    plural(cellCount, "cell", "cells"),
    rewrittenCount,
    plural(rewrittenCount, "cell now uses", "cells now use")
  )

  local lines = {}
  local groups = report.groups or {}
  local shown = math.min(#groups, MAX_REPORT_LINES)
  for i = 1, shown do
    local group = groups[i]
    if i == MAX_REPORT_LINES and #groups > MAX_REPORT_LINES then
      lines[#lines + 1] = string.format("and %d more patterns", #groups - (MAX_REPORT_LINES - 1))
    else
      lines[#lines + 1] = string.format(
        "$%02X appears %d times, %d rewritten",
        group.byte or 0,
        group.count or 0,
        group.rewritten or 0
      )
    end
  end
  return summary, lines
end

--- Read-only scan. `groups` lists only patterns that use more than one nametable byte.
function M.analyze(win, layerIndex, tilesPool)
  if not (win and win.kind == "ppu_frame") then
    return nil, "Optimize tile usage applies to PPU frame nametable layers"
  end
  local layer = (win.getLayer and win:getLayer(layerIndex)) or (win.layers and win.layers[layerIndex])
  if not (layer and layer.kind == "tile") then
    return nil, "No nametable tile layer"
  end
  if layer._runtimePatternTableRefLayer == true then
    return nil, "Optimize tile usage applies to the nametable layer"
  end
  local bytes = win.nametableBytes
  if type(bytes) ~= "table" or #bytes == 0 then
    return nil, "This layer has no nametable"
  end
  if type(layer.patternTable) ~= "table" then
    return nil, "This layer has no pattern table"
  end

  local map, mapErr = PatternTableMapping.getMapForLayer(layer)
  if not map then
    return nil, tostring(mapErr or "Invalid pattern table")
  end

  local cols = win.cols or 32
  if cols <= 0 then
    return nil, "Invalid nametable width"
  end

  local groupsByKey = {}
  local groupOrder = {}

  for i = 1, #bytes do
    local byteVal = bytes[i]
    if type(byteVal) == "number" then
      local zero = i - 1
      local col = zero % cols
      local row = math.floor(zero / cols)
      if not NametableTilesController.isOnTheFlyReplacementCell(layer, col, row, cols) then
        local tileRef = PatternTableMapping.resolveTileFromMap(tilesPool, map, byteVal)
        local key = pixelsKey(tileRef)
        if key then
          local group = groupsByKey[key]
          if not group then
            group = {
              byte = math.floor(byteVal) % 256,
              cells = {},
              bytesSeen = {},
            }
            groupsByKey[key] = group
            groupOrder[#groupOrder + 1] = group
          end
          local byte = math.floor(byteVal) % 256
          group.cells[#group.cells + 1] = {
            col = col,
            row = row,
            byte = byte,
          }
          group.bytesSeen[byte] = true
        end
      end
    end
  end

  local report = {
    patternCount = 0,
    cellCount = 0,
    rewrittenCount = 0,
    groups = {},
    changes = {},
    cells = {},
  }

  for _, group in ipairs(groupOrder) do
    if distinctByteCount(group.bytesSeen) >= 2 then
      local pivot = group.cells[1] and group.cells[1].byte or group.byte
      local rewritten = 0
      for _, cell in ipairs(group.cells) do
        report.cells[#report.cells + 1] = { col = cell.col, row = cell.row }
        if cell.byte ~= pivot then
          rewritten = rewritten + 1
          report.changes[#report.changes + 1] = {
            col = cell.col,
            row = cell.row,
            byte = pivot,
          }
        end
      end
      if rewritten > 0 then
        report.patternCount = report.patternCount + 1
        report.cellCount = report.cellCount + #group.cells
        report.rewrittenCount = report.rewrittenCount + rewritten
        report.groups[#report.groups + 1] = {
          byte = pivot,
          count = #group.cells,
          rewritten = rewritten,
        }
      end
    end
  end

  report.summary, report.lines = M.formatReport(report)
  return report
end

local function selectCells(win, layerIndex, cells)
  local layer = (win.getLayer and win:getLayer(layerIndex)) or (win.layers and win.layers[layerIndex])
  if not layer then
    return
  end
  local cols = win.cols or 32
  local selected = {}
  for _, cell in ipairs(cells or {}) do
    local idx = cell.row * cols + cell.col + 1
    selected[idx] = true
  end
  layer.multiTileSelection = selected
  local first = cells and cells[1]
  if first and win.setSelected then
    win:setSelected(first.col, first.row, layerIndex)
  end
  if win.setActiveLayerIndex then
    win:setActiveLayerIndex(layerIndex)
  elseif first then
    win.activeLayer = layerIndex
  end
end

local function entryKey(entry, tilesPool)
  if type(entry) ~= "table" then
    return nil
  end
  local bank = entry.bank
  local tileIndex = entry.tileIndex
  local tile = nil
  if type(bank) == "number" and type(tileIndex) == "number" and type(tilesPool) == "table" then
    local bankTiles = tilesPool[bank]
    tile = bankTiles and bankTiles[tileIndex] or nil
  end
  local pixels = pixelsKey(tile)
  if pixels then
    return "px:" .. pixels
  end
  if type(bank) ~= "number" or type(tileIndex) ~= "number" then
    return nil
  end
  return "chr:" .. tostring(bank) .. ":" .. tostring(tileIndex)
end

local function itemKey(item)
  local pixels = pixelsKey(item)
  if pixels then
    return "px:" .. pixels
  end
  if type(item) ~= "table" or type(item.index) ~= "number" then
    return nil
  end
  local bank = item._bankIndex
  if type(bank) ~= "number" then
    return nil
  end
  return "chr:" .. tostring(bank) .. ":" .. tostring(math.floor(item.index))
end

--- Logical pattern-table slots that are not the nametable's first reference for that image.
--- On-the-fly cells count as the tile on screen. A later slot with the same image is
--- selected even when the nametable still points at it.
function M.unusedLogicalIndices(opts)
  opts = opts or {}
  local map = opts.map
  if type(map) ~= "table" then
    return {}
  end

  local bytes = opts.bytes or {}
  local cols = math.max(1, math.floor(tonumber(opts.cols) or 32))
  local rows = math.floor(tonumber(opts.rows) or 0)
  local layer = opts.layer
  local tilesPool = opts.tilesPool
  local cellCount = #bytes
  if rows > 0 then
    cellCount = math.min(cellCount, cols * rows)
  end

  local keeper = {}
  local function keep(key, logical)
    if key and keeper[key] == nil and type(logical) == "number" then
      keeper[key] = logical
    end
  end

  for i = 1, cellCount do
    local zero = i - 1
    local col = zero % cols
    local row = math.floor(zero / cols)
    local logical = nil
    if layer then
      logical = NametableTilesController.onTheFlyLogicalIndexAt(layer, col, row, cols)
    end
    if logical == nil then
      local byteVal = bytes[i]
      if type(byteVal) == "number" then
        logical = math.floor(byteVal) % 256
      end
    end

    local logicalKey = nil
    if logical ~= nil then
      logicalKey = entryKey(map[logical], tilesPool)
      keep(logicalKey, logical)
    end

    local items = layer and layer.items
    local drawnKey = itemKey(items and items[i])
    if drawnKey and drawnKey ~= logicalKey and keeper[drawnKey] == nil then
      for candidate = 0, 255 do
        if entryKey(map[candidate], tilesPool) == drawnKey then
          keeper[drawnKey] = candidate
          break
        end
      end
    end
  end

  local unused = {}
  for logical = 0, 255 do
    local key = entryKey(map[logical], tilesPool)
    if key and keeper[key] ~= logical then
      unused[logical] = true
    end
  end
  return unused
end

--- Rewrite cloned references. Selects only the cells whose reference changed.
function M.apply(win, layerIndex, tilesPool)
  local report, err = M.analyze(win, layerIndex, tilesPool)
  if not report then
    return nil, err
  end
  if report.rewrittenCount > 0 and win.setNametableByteAt then
    if win.beginNametableRomBatch then
      win:beginNametableRomBatch()
    end
    for _, change in ipairs(report.changes) do
      win:setNametableByteAt(change.col, change.row, change.byte, tilesPool, layerIndex)
    end
    if win.endNametableRomBatch then
      win:endNametableRomBatch()
    end
    selectCells(win, layerIndex, report.changes)
  end
  return report
end

return M
