-- Text drawn on a PPU frame, as a layer over the nametable.
-- A layer names its codec. konami_text_0 is the intro stream ($FE newline).
-- konami_text_1 is the stage-clear stream ($F0 plus a tile, then two rows down).
-- Fixed lines, line height, origin, and byte cap stay on the layer.
-- Glyph slots come from the layer's font, or the nametable pattern table.
-- Palette comes from the nametable attribute at the same cell.

local KonamiText0 = require("codecs.konami_text_0")
local KonamiText1 = require("codecs.konami_text_1")
local PatternTableMapping = require("utils.pattern_table_mapping")
local PpuRange = require("controllers.app.ppu_frame_range_helpers")
local TileInvalidationIndex = require("controllers.app.tile_invalidation_index")

local M = {}

M.CODEC = "konami_text_0"

local CODECS = {
  konami_text_0 = KonamiText0,
  konami_text_1 = KonamiText1,
}

local function codecFor(layer)
  local codec = CODECS[layer and layer.codec]
  if codec then
    return codec
  end
  return KonamiText0
end

local function copyBytes(bytes)
  local out = {}
  if type(bytes) ~= "table" then
    return out
  end
  for i = 1, #bytes do
    local n = tonumber(bytes[i])
    if n then
      out[#out + 1] = math.floor(n) % 256
    end
  end
  return out
end

--- Project field: hex text, a 1-based byte array, or a layout byte_blob.
function M.bytesFromSpec(value)
  if type(value) == "string" then
    local bytes = {}
    for hex in value:gmatch("%x%x") do
      bytes[#bytes + 1] = tonumber(hex, 16)
    end
    return bytes
  end
  if type(value) ~= "table" then
    return {}
  end
  if value.kind == "byte_blob" then
    local LayoutIO = require("controllers.game_art.layout_io_controller")
    local decoded = LayoutIO.decodeByteBlob(value)
    return copyBytes(decoded)
  end
  return copyBytes(value)
end

local function clampTile(value, limit)
  local n = math.floor(tonumber(value) or 0)
  if n < 0 then
    return 0
  end
  if n >= limit then
    return limit - 1
  end
  return n
end

local function clampLineHeight(value)
  local n = math.floor(tonumber(value) or 1)
  if n < 1 then
    return 1
  end
  return n
end

--- How many lines the editor keeps for this layer. Nil means "whatever the stream has".
local function clampTextLineCount(value)
  local n = tonumber(value)
  if not n then
    return nil
  end
  n = math.floor(n)
  if n < 1 then
    return nil
  end
  if n > 16 then
    return 16
  end
  return n
end

local function fitLineCount(lines, count)
  if not count then
    return lines
  end
  local out = {}
  for i = 1, count do
    out[i] = (lines and lines[i]) or ""
  end
  return out
end

--- Reserved stream size, including the $FF terminator. Nil means no cap.
local function clampMaxBytes(value)
  local n = tonumber(value)
  if not n then
    return nil
  end
  n = math.floor(n)
  if n < 1 then
    return nil
  end
  return n
end

--- 0-based file offset where this stream is written on ROM save. Nil skips the write.
local function clampRomAddress(value)
  local n = tonumber(value)
  if not n then
    return nil
  end
  n = math.floor(n)
  if n < 0 then
    return nil
  end
  return n
end

--- Stamp the stream onto a nametable grid.
--- Each glyph steps one column right. A line break steps down lineHeight rows
--- and back to originX. $FF stops. `covered` is true only where the stream
--- wrote a tile, including spaces. A break with a tile (konami_text_1's $F0
--- argument) covers the cursor cell before the wrap. A seek ($FE lo hi)
--- covers nothing and moves the cursor and the line column.
local function buildGrid(bytes, originX, originY, lineHeight, cols, rows, codec)
  local step = lineHeight or 1
  local grid = {}
  local covered = {}
  for i = 1, cols * rows do
    grid[i] = 0
    covered[i] = false
  end
  local read = codec and codec.read_command
  if not read then
    return grid, covered
  end
  local col = originX or 0
  local row = originY or 0
  local lineCol = col
  local index = 1
  while index <= #bytes do
    local kind, a, b, c = read(bytes, index)
    if kind == nil or kind == "end" then
      break
    end
    local nextIndex
    if kind == "seek" then
      local offset = a + b * 256 - 0x2000
      col = offset % 32
      row = math.floor(offset / 32)
      lineCol = col
      nextIndex = c
    elseif kind == "break" then
      nextIndex = b
      if a ~= nil and col >= 0 and col < cols and row >= 0 and row < rows then
        local idx = row * cols + col + 1
        grid[idx] = a
        covered[idx] = true
      end
      row = row + step
      col = lineCol
    else
      nextIndex = b
      if col >= 0 and col < cols and row >= 0 and row < rows then
        local idx = row * cols + col + 1
        grid[idx] = a or 0
        covered[idx] = true
      end
      col = col + 1
    end
    if type(nextIndex) ~= "number" or nextIndex <= index then
      break
    end
    index = nextIndex
  end
  return grid, covered
end

local function gridSize(win)
  local cols = math.max(1, math.floor(tonumber(win and win.cols) or 32))
  local rows = math.max(1, math.floor(tonumber(win and win.rows) or 30))
  return cols, rows
end

function M.rebuildGrid(layer, cols, rows)
  if not layer then
    return
  end
  cols = math.max(1, math.floor(tonumber(cols) or 32))
  rows = math.max(1, math.floor(tonumber(rows) or 30))
  layer._gridBytes, layer._covered = buildGrid(
    layer.textBytes or {},
    layer.textX,
    layer.textY,
    layer.lineHeight,
    cols,
    rows,
    codecFor(layer)
  )
  layer._patternTilesStamp = nil
end

function M.setBytes(layer, bytes, cols, rows)
  if not layer then
    return
  end
  layer.textBytes = copyBytes(bytes)
  M.rebuildGrid(layer, cols, rows)
end

function M.layerFromSpec(spec, cols, rows)
  spec = spec or {}
  cols = math.max(1, math.floor(tonumber(cols) or 32))
  rows = math.max(1, math.floor(tonumber(rows) or 30))
  local codecId = M.CODEC
  local bytes = {}
  local requested = spec.codec
  if requested == nil or CODECS[requested] then
    if type(requested) == "string" and CODECS[requested] then
      codecId = requested
    end
    bytes = M.bytesFromSpec(spec.textBytes)
  end
  local layer = {
    kind = "text",
    name = spec.name or spec.title or "Text",
    opacity = 1.0,
    mode = "8x8",
    codec = codecId,
    items = {},
    textX = clampTile(spec.textX, cols),
    textY = clampTile(spec.textY, rows),
    lineHeight = clampLineHeight(spec.lineHeight),
    textLineCount = clampTextLineCount(spec.textLineCount),
    textMaxBytes = clampMaxBytes(spec.textMaxBytes),
    textRomAddress = clampRomAddress(spec.textRomAddress),
    relocateTo = clampRomAddress(spec.relocateTo),
    textOriginLoRomAddress = clampRomAddress(spec.textOriginLoRomAddress),
    textOriginHiRomAddress = clampRomAddress(spec.textOriginHiRomAddress),
    textLineStrideRomAddress = clampRomAddress(spec.textLineStrideRomAddress),
  }
  if type(spec.linkedPatternTableWindowId) == "string" and spec.linkedPatternTableWindowId ~= "" then
    layer.linkedPatternTableWindowId = spec.linkedPatternTableWindowId
  end
  M.setBytes(layer, bytes, cols, rows)
  return layer
end

function M.snapshot(layer, encodeByteBlob)
  if not (layer and layer.kind == "text") then
    return nil
  end
  local out = {
    name = layer.name or "Text",
    kind = "text",
    opacity = 1.0,
    mode = layer.mode or "8x8",
    codec = CODECS[layer.codec] and layer.codec or M.CODEC,
    textX = math.floor(tonumber(layer.textX) or 0),
    textY = math.floor(tonumber(layer.textY) or 0),
    lineHeight = math.max(1, math.floor(tonumber(layer.lineHeight) or 1)),
    items = {},
  }
  local textLineCount = clampTextLineCount(layer.textLineCount)
  if textLineCount then
    out.textLineCount = textLineCount
  end
  local textMaxBytes = math.floor(tonumber(layer.textMaxBytes) or 0)
  if textMaxBytes > 0 then
    out.textMaxBytes = textMaxBytes
  end
  local textRomAddress = math.floor(tonumber(layer.textRomAddress) or -1)
  if textRomAddress >= 0 then
    out.textRomAddress = textRomAddress
  end
  local relocateTo = math.floor(tonumber(layer.relocateTo) or -1)
  if relocateTo >= 0 then
    out.relocateTo = relocateTo
  end
  local textOriginLoRomAddress = math.floor(tonumber(layer.textOriginLoRomAddress) or -1)
  if textOriginLoRomAddress >= 0 then
    out.textOriginLoRomAddress = textOriginLoRomAddress
  end
  local textOriginHiRomAddress = math.floor(tonumber(layer.textOriginHiRomAddress) or -1)
  if textOriginHiRomAddress >= 0 then
    out.textOriginHiRomAddress = textOriginHiRomAddress
  end
  local textLineStrideRomAddress = math.floor(tonumber(layer.textLineStrideRomAddress) or -1)
  if textLineStrideRomAddress >= 0 then
    out.textLineStrideRomAddress = textLineStrideRomAddress
  end
  if type(layer.linkedPatternTableWindowId) == "string" and layer.linkedPatternTableWindowId ~= "" then
    out.linkedPatternTableWindowId = layer.linkedPatternTableWindowId
  end
  if type(layer.textBytes) == "table" and #layer.textBytes > 0 and type(encodeByteBlob) == "function" then
    local blob = encodeByteBlob(layer.textBytes, #layer.textBytes)
    out.textBytes = blob or copyBytes(layer.textBytes)
  else
    out.textBytes = copyBytes(layer.textBytes)
  end
  return out
end

--- One string per text line. A stream that cannot be read yields a single empty line.
function M.getTextLines(layer)
  local text = codecFor(layer).decode(layer and layer.textBytes or {})
  if type(text) ~= "string" then
    return fitLineCount({ "" }, clampTextLineCount(layer and layer.textLineCount))
  end
  local lines = {}
  local startAt = 1
  while true do
    local newlineAt = text:find("\n", startAt, true)
    if not newlineAt then
      lines[#lines + 1] = text:sub(startAt)
      break
    end
    lines[#lines + 1] = text:sub(startAt, newlineAt - 1)
    startAt = newlineAt + 1
  end
  if #lines == 0 then
    lines[1] = ""
  end
  return fitLineCount(lines, clampTextLineCount(layer and layer.textLineCount))
end

--- PPU address bytes for the cursor. Low byte is the nametable offset, high byte
--- starts at $20. The stage-clear routine loads these as two immediates.
function M.originBytes(textX, textY)
  local x = math.floor(tonumber(textX) or 0)
  local y = math.floor(tonumber(textY) or 0)
  if x < 0 then
    x = 0
  end
  if y < 0 then
    y = 0
  end
  local offset = y * 32 + x
  return offset % 256, 0x20 + math.floor(offset / 256)
end

--- Nametable bytes added on a newline. One row is $20. The stage-clear routine
--- adds this immediate after $F0.
function M.lineStrideByte(lineHeight)
  local rows = math.floor(tonumber(lineHeight) or 1)
  if rows < 1 then
    rows = 1
  end
  return rows * 32
end

--- Rebuild the preview from editor lines. Does not write the ROM.
--- Returns false when a character has no tile, or the encoded stream
--- (including the $FF terminator) is longer than textMaxBytes.
--- A layer with textLineCount always encodes that many lines. Shorter
--- edits are padded with blank lines, and extra lines are dropped.
function M.setTextLines(layer, lines, cols, rows)
  if not layer or type(lines) ~= "table" then
    return false, "text lines are missing"
  end
  lines = fitLineCount(lines, clampTextLineCount(layer.textLineCount))
  local codec = codecFor(layer)
  local bytes, err = codec.encode(table.concat(lines, "\n"))
  if not bytes then
    return false, err
  end
  -- A leading $FE lo hi is the jump from the cursor pivot to the next
  -- paragraph. The line editor edits the paragraph after that jump.
  local old = layer.textBytes
  if layer.codec == "konami_text_1" and type(old) == "table" and old[1] == 0xFE and old[2] ~= nil and old[3] ~= nil then
    table.insert(bytes, 1, math.floor(old[3]) % 256)
    table.insert(bytes, 1, math.floor(old[2]) % 256)
    table.insert(bytes, 1, 0xFE)
  end
  local maxBytes = layer.textMaxBytes
  if maxBytes and #bytes > maxBytes then
    return false, string.format("text is %d bytes; this screen allows %d", #bytes, maxBytes)
  end
  M.setBytes(layer, bytes, cols, rows)
  return true
end

function M.cellIndex(col, row, cols)
  col = math.floor(tonumber(col) or -1)
  row = math.floor(tonumber(row) or -1)
  cols = math.max(1, math.floor(tonumber(cols) or 32))
  if col < 0 or row < 0 then
    return nil
  end
  return row * cols + col + 1
end

function M.covers(layer, col, row, cols)
  local idx = M.cellIndex(col, row, cols)
  if not idx or not layer or type(layer._covered) ~= "table" then
    return false
  end
  return layer._covered[idx] == true
end

function M.byteAt(layer, col, row, cols, rows)
  col = math.floor(tonumber(col) or -1)
  row = math.floor(tonumber(row) or -1)
  cols = math.max(1, math.floor(tonumber(cols) or 32))
  rows = math.max(1, math.floor(tonumber(rows) or 30))
  if col < 0 or row < 0 or col >= cols or row >= rows then
    return nil
  end
  local grid = layer and layer._gridBytes
  if not grid then
    return 0
  end
  return grid[row * cols + col + 1] or 0
end

--- Character for a covered cell. Space and unknown bytes return nil.
function M.charAt(layer, col, row, cols, rows)
  if not M.covers(layer, col, row, cols) then
    return nil
  end
  local byte = M.byteAt(layer, col, row, cols, rows)
  local char = codecFor(layer).char_for(byte)
  if char == nil or char == "" or char == " " then
    return nil
  end
  return char
end

local function patternTableFromLayerLink(app, layer)
  if type(layer) ~= "table" then
    return nil
  end
  local linkedId = layer.linkedPatternTableWindowId
  if type(linkedId) == "string" and linkedId ~= "" then
    local wm = app and app.wm
    local pt = wm and wm.findWindowById and wm:findWindowById(linkedId)
    local ptLayer = pt and pt.layers and pt.layers[1]
    if ptLayer and type(ptLayer.patternTable) == "table" then
      return ptLayer.patternTable
    end
    -- The font link is set, but that window is not available yet. Leave the
    -- cells empty so a later draw can resolve the font instead of the scene CHR.
    return nil
  end
  if type(layer.patternTable) == "table" then
    return layer.patternTable
  end
  return nil
end

--- Glyphs use the text layer's font. Palette still comes from the nametable.
local function patternTableForText(app, textLayer, nametableLayer)
  local linkedId = textLayer and textLayer.linkedPatternTableWindowId
  if type(linkedId) == "string" and linkedId ~= "" then
    return patternTableFromLayerLink(app, textLayer)
  end
  return patternTableFromLayerLink(app, nametableLayer)
end

local function ensurePatternBanks(app, patternTable)
  local state = app and app.appEditState
  if not (state and state.chrBanksBytes and type(patternTable) == "table") then
    return
  end
  local BankViewController = require("controllers.chr.bank_view_controller")
  for _, range in ipairs(patternTable.ranges or {}) do
    PpuRange.foreachBankInPatternRange(range, function(bank)
      bank = tonumber(bank)
      if bank and state.chrBanksBytes[bank] then
        BankViewController.ensureBankTiles(state, bank)
      end
    end)
  end
end

local function clearItems(win, layer, layerIndex)
  local hasItems = false
  if type(layer.items) == "table" then
    for _, item in pairs(layer.items) do
      if item ~= nil then
        hasItems = true
        break
      end
    end
  end
  if layer._patternTilesStamp == nil and not hasItems then
    return false
  end
  layer.items = {}
  layer._patternTilesStamp = nil
  if win.invalidateTileLayerCanvas then
    win:invalidateTileLayerCanvas(layerIndex)
  end
  TileInvalidationIndex.markDirtyFromCtx()
  return true
end

--- Place the CHR tile for every covered cell, from the nametable's pattern table.
function M.syncTiles(win, layer, layerIndex, nametableLayer, app)
  if not (win and layer and layer.kind == "text") then
    return
  end
  local cols, rows = gridSize(win)
  if type(layer._gridBytes) ~= "table" or type(layer._covered) ~= "table" then
    M.rebuildGrid(layer, cols, rows)
  end
  local patternTable = patternTableForText(app, layer, nametableLayer)
  if type(patternTable) ~= "table" then
    clearItems(win, layer, layerIndex)
    return
  end
  if layer._patternTilesStamp == patternTable then
    return
  end

  ensurePatternBanks(app, patternTable)
  local map = PpuRange.buildPatternTableMapAllowPartial(patternTable)
  local pool = app and app.appEditState and app.appEditState.tilesPool
  local grid = layer._gridBytes or {}
  local covered = layer._covered or {}
  local missing = false
  local changed = false
  layer.items = layer.items or {}
  for row = 0, rows - 1 do
    for col = 0, cols - 1 do
      local idx = row * cols + col + 1
      if covered[idx] ~= true then
        if layer.items[idx] ~= nil and win.clear then
          win:clear(col, row, layerIndex)
          changed = true
        end
      else
        local byte = grid[idx] or 0
        local tile = nil
        if type(map) == "table" then
          tile = PatternTableMapping.resolveTileFromMap(pool, map, byte)
        end
        if tile == nil then
          missing = true
        end
        if layer.items[idx] ~= tile then
          if tile == nil and win.clear then
            win:clear(col, row, layerIndex)
          elseif win.set then
            win:set(col, row, tile, layerIndex)
          else
            layer.items[idx] = tile
          end
          changed = true
        end
      end
    end
  end
  if changed then
    TileInvalidationIndex.markDirtyFromCtx()
  end
  if not missing then
    layer._patternTilesStamp = patternTable
  end
end

return M
