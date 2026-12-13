-- text_editor_window.lua
-- Read-only Konami text stream (konami_text_0) on a nametable-sized tile layer.
-- The grid is 32x30, the same size as a PPU frame nametable. Each byte is a
-- pattern-table slot. Drawing uses that slot's CHR tile from the linked pattern
-- table. The window does not check that the pixels look like a letter.

local Window = require("ui.windows_system.window")
local KonamiText = require("codecs.konami_text_0")
local PatternTableMapping = require("utils.pattern_table_mapping")
local TileInvalidationIndex = require("controllers.app.tile_invalidation_index")
local PpuRange = require("controllers.app.ppu_frame_range_helpers")

local TextEditorWindow = setmetatable({}, { __index = Window })
TextEditorWindow.__index = TextEditorWindow

TextEditorWindow.CODEC = "konami_text_0"
TextEditorWindow.COLS = 32
TextEditorWindow.ROWS = 30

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
function TextEditorWindow.bytesFromSpec(value)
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

local function linesFromBytes(bytes)
  local lines = { {} }
  for i = 1, #bytes do
    local byte = bytes[i]
    if byte == KonamiText.TERMINATOR then
      break
    end
    if byte == KonamiText.NEWLINE then
      lines[#lines + 1] = {}
    else
      local row = lines[#lines]
      -- Empty string when this variant has no character for the byte. The cell stays put.
      row[#row + 1] = KonamiText.char_for(byte) or ""
    end
  end
  if #lines > 1 and #lines[#lines] == 0 then
    lines[#lines] = nil
  end
  if #lines == 0 then
    lines[1] = {}
  end
  return lines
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

--- Stamp the stream onto a 32x30 nametable, starting at originX, originY.
--- Each glyph steps one column right. $FE steps down lineHeight rows and back to originX.
--- $FF stops. Cells the stream does not cover stay $00.
local function buildGridBytes(bytes, originX, originY, lineHeight)
  local cols = TextEditorWindow.COLS
  local rows = TextEditorWindow.ROWS
  local step = lineHeight or 1
  local grid = {}
  for i = 1, cols * rows do
    grid[i] = 0
  end
  local col = originX or 0
  local row = originY or 0
  for i = 1, #bytes do
    local byte = bytes[i]
    if byte == KonamiText.TERMINATOR then
      break
    end
    if byte == KonamiText.NEWLINE then
      row = row + step
      col = originX or 0
    else
      if col >= 0 and col < cols and row >= 0 and row < rows then
        grid[row * cols + col + 1] = byte
      end
      col = col + 1
    end
  end
  return grid
end

function TextEditorWindow.new(x, y, zoom, data)
  data = data or {}
  local cols = TextEditorWindow.COLS
  local rows = TextEditorWindow.ROWS
  local self = Window.new(x or 0, y or 0, data.cellW or 8, data.cellH or 8, cols, rows, zoom or 1, {
    title = data.title or "Text",
    resizable = true,
    visibleCols = data.visibleCols or cols,
    visibleRows = data.visibleRows or rows,
  })
  setmetatable(self, TextEditorWindow)

  self.kind = "text_editor"
  self.codec = TextEditorWindow.CODEC
  self.readOnly = true
  self.showGrid = "none"
  local layer = self.layers[1]
  layer.kind = "tile"
  layer.mode = "8x8"
  layer.name = "Text"
  layer.items = {}
  if type(data.linkedPatternTableWindowId) == "string" and data.linkedPatternTableWindowId ~= "" then
    layer.linkedPatternTableWindowId = data.linkedPatternTableWindowId
  end
  self.textX = clampTile(data.textX, cols)
  self.textY = clampTile(data.textY, rows)
  self.lineHeight = clampLineHeight(data.lineHeight)
  self.textMaxBytes = clampMaxBytes(data.textMaxBytes)
  self.textRomAddress = clampRomAddress(data.textRomAddress)
  -- Original slot stays textRomAddress. relocateTo is the write address when
  -- the stream needs a longer hole than that slot.
  self.relocateTo = clampRomAddress(data.relocateTo)
  self._textLines = { {} }
  self._gridBytes = buildGridBytes({}, self.textX, self.textY, self.lineHeight)
  self.textBytes = {}
  self:setTextBytes(data.textBytes)

  return self
end

function TextEditorWindow:setTextBytes(bytes)
  self.textBytes = copyBytes(bytes)
  self._textLines = linesFromBytes(self.textBytes)
  self._gridBytes = buildGridBytes(self.textBytes, self.textX, self.textY, self.lineHeight)
  self._patternTilesStamp = nil
end

--- One string per text line. A stream that cannot be read yields a single empty line.
function TextEditorWindow:getTextLines()
  local text = KonamiText.decode(self.textBytes or {})
  if type(text) ~= "string" then
    return { "" }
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
  return lines
end

--- Rebuild the preview from editor lines. Does not write the ROM.
--- Returns false when a character has no tile, or the encoded stream
--- (including the $FF terminator) is longer than textMaxBytes.
function TextEditorWindow:setTextLines(lines)
  if type(lines) ~= "table" then
    return false, "text lines are missing"
  end
  local bytes, err = KonamiText.encode(table.concat(lines, "\n"))
  if not bytes then
    return false, err
  end
  local maxBytes = self.textMaxBytes
  if maxBytes and #bytes > maxBytes then
    return false, string.format("text is %d bytes; this screen allows %d", #bytes, maxBytes)
  end
  self:setTextBytes(bytes)
  return true
end

--- Pattern-table slot for a 0-based nametable cell. Outside the grid returns nil.
function TextEditorWindow:byteAt(col, row)
  col = math.floor(tonumber(col) or -1)
  row = math.floor(tonumber(row) or -1)
  if col < 0 or row < 0 or col >= self.cols or row >= self.rows then
    return nil
  end
  local grid = self._gridBytes
  if not grid then
    return 0
  end
  return grid[row * self.cols + col + 1] or 0
end

--- Character for a 0-based cell of the text block. Space and unknown bytes return nil.
function TextEditorWindow:charAt(col, row)
  local line = self._textLines and self._textLines[(row or 0) + 1]
  if not line then
    return nil
  end
  local char = line[(col or 0) + 1]
  if char == nil or char == "" or char == " " then
    return nil
  end
  return char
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

local function clearPatternTiles(self, layer)
  if not layer then
    return
  end
  local hasItems = false
  if type(layer.items) == "table" then
    for _, item in pairs(layer.items) do
      if item ~= nil then
        hasItems = true
        break
      end
    end
  end
  if self._patternTilesStamp == nil and not hasItems then
    return
  end
  layer.items = {}
  self._patternTilesStamp = nil
  if self.invalidateTileLayerCanvas then
    self:invalidateTileLayerCanvas(1)
  end
  TileInvalidationIndex.markDirtyFromCtx()
end

--- Place the CHR tile for every nametable cell, taken from the linked pattern table.
function TextEditorWindow:syncTilesFromPatternTable(app)
  local layer = self.layers and self.layers[1]
  local linkedId = layer and layer.linkedPatternTableWindowId
  if type(linkedId) ~= "string" or linkedId == "" then
    clearPatternTiles(self, layer)
    return
  end
  local wm = app and app.wm
  local pt = wm and wm.findWindowById and wm:findWindowById(linkedId)
  local ptLayer = pt and pt.layers and pt.layers[1]
  local patternTable = ptLayer and ptLayer.patternTable
  if type(patternTable) ~= "table" then
    return
  end
  if self._patternTilesStamp == patternTable then
    return
  end

  ensurePatternBanks(app, patternTable)
  local map = PpuRange.buildPatternTableMapAllowPartial(patternTable)
  local pool = app and app.appEditState and app.appEditState.tilesPool
  local grid = self._gridBytes or {}
  local missing = false
  local changed = false
  for row = 0, self.rows - 1 do
    for col = 0, self.cols - 1 do
      local byte = grid[row * self.cols + col + 1] or 0
      local tile = nil
      if type(map) == "table" then
        tile = PatternTableMapping.resolveTileFromMap(pool, map, byte)
      end
      if tile == nil then
        missing = true
      end
      local idx = row * self.cols + col + 1
      if layer.items[idx] ~= tile then
        self:set(col, row, tile, 1)
        changed = true
      end
    end
  end
  if changed then
    -- CHR pixel edits find these cells through the shared tile index.
    TileInvalidationIndex.markDirtyFromCtx()
  end
  if not missing then
    self._patternTilesStamp = patternTable
  end
end

return TextEditorWindow
