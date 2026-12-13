-- nametable_tiles_controller.lua
-- Centralized handling of nametable / tilemap data for PPU frame windows.
-- Responsibilities:
--   * Decode compressed nametable bytes from ROM (using NametableUtils)
--   * Populate window grid cells with tile refs from tilesPool
--   * Track a compact diff map of tile swaps vs original bytes
--   * Re-encode current nametable/attribute bytes back into ROM
--
-- This is intentionally window-agnostic: it operates on any Window that:
--   * Has .cols / .rows fields (tile grid dimensions)
--   * Has :set(col,row,tileRef,layerIndex) and :clear(col,row,layerIndex)
--   * Has a layers[] array containing the layer table we pass in
--
-- It mirrors the behaviour that used to live inside ppu_frame_window.lua,
-- but is factored out so other code can call it without knowing details.

local chr            = require("chr")
local NametableUtils = require("utils.nametable_utils")
local TableUtils     = require("utils.table_utils")
local DebugController   = require("controllers.dev.debug_controller")
local WindowCaps = require("controllers.window.window_capabilities")
local PatternTableMapping = require("utils.pattern_table_mapping")
local PpuRange = require("controllers.app.ppu_frame_range_helpers")
local LoveCompat = require("utils.love_compat")

local M = {}

function M.updateOverflowToastForWindow(win, layer, compressedSize, originalSize)
  if type(win) ~= "table" then
    return false
  end

  if not (layer and layer.noOverflowSupported == true) then
    win._nametableOverflowWarned = false
    return false
  end

  if type(compressedSize) ~= "number" or type(originalSize) ~= "number" then
    return false
  end
  if originalSize <= 0 then
    return false
  end

  local overBudget = compressedSize > originalSize
  local warned = (win._nametableOverflowWarned == true)

  if overBudget then
    if warned then
      return false
    end
    local ctx = rawget(_G, "ctx")
    if ctx and ctx.showToast then
      ctx.showToast(
        "warning",
        string.format(
          "Nametable data (%d bytes) larger than original (%d bytes)",
          compressedSize,
          originalSize
        )
      )
    end
    win._nametableOverflowWarned = true
    return true
  end

  if warned then
    local ctx = rawget(_G, "ctx")
    if ctx and ctx.showToast then
      ctx.showToast(
        "info",
        string.format("Nametable size is valid again (%d bytes)", compressedSize)
      )
    end
    win._nametableOverflowWarned = false
    return true
  end

  win._nametableOverflowWarned = false
  return false
end

local function logPerf(label, startedAt, extra)
  local elapsed = LoveCompat.getTime() - (startedAt or LoveCompat.getTime())
  if extra and extra ~= "" then
    DebugController.log("info", "LOAD_PERF", "%s duration=%.3fs %s", tostring(label), elapsed, tostring(extra))
  else
    DebugController.log("info", "LOAD_PERF", "%s duration=%.3fs", tostring(label), elapsed)
  end
end

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

-- Linear index helpers (1-based indexes into nametableBytes array).
local function lin(cols, col, row)
  return row * cols + col + 1  -- (row, col) -> 1..N
end

local function ensurePatternTableBanks(patternTable, ensureTiles)
  if type(ensureTiles) ~= "function" then
    return
  end
  local ensured = {}
  local function ensureOne(bank)
    local b = math.floor(tonumber(bank) or 1)
    if b < 1 then b = 1 end
    if ensured[b] then return end
    ensured[b] = true
    ensureTiles(b)
  end

  if type(patternTable) == "table" and type(patternTable.ranges) == "table" then
    for _, r in ipairs(patternTable.ranges) do
      PpuRange.foreachBankInPatternRange(r, ensureOne)
    end
  end
end

local function copyBytes(src)
  local out = {}
  if type(src) ~= "table" then
    return out
  end
  for i = 1, #src do
    out[i] = src[i]
  end
  return out
end

local function attrsToHexString(attrBytes)
  if type(attrBytes) ~= "table" or #attrBytes < 64 then
    return nil
  end
  local hexParts = {}
  for i = 1, 64 do
    local byteVal = tonumber(attrBytes[i]) or 0x00
    if byteVal < 0 then byteVal = 0x00 elseif byteVal > 255 then byteVal = 255 end
    hexParts[i] = string.format("%02x", byteVal)
  end
  return table.concat(hexParts, "")
end

local function reportDecodeCoverageError(message, opts)
  if opts and opts.reportErrors == false then
    return
  end
  local ctx = rawget(_G, "ctx")
  local app = ctx and ctx.app or nil
  if app and app.setStatus then
    app:setStatus(message)
  end
  if app and app.showToast then
    app:showToast("error", message)
  end
end

local function bytesEqual(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

local function tileSwapsMapNonEmpty(win)
  local m = win and win._tileSwaps
  if type(m) ~= "table" then
    return false
  end
  for _ in pairs(m) do
    return true
  end
  return false
end

local function hasWindowNametableChanges(win)
  -- Project-loaded tileSwaps must always count as edits, even if some other
  -- path re-baselines nametableBytes against the swapped view.
  if tileSwapsMapNonEmpty(win) then
    return true
  end

  local nt = M.copyNametableBytesWithoutOnTheFly(win)
  local ntOrig = win and win._originalNametableBytes or nil
  local at = win and win.nametableAttrBytes or nil
  local atOrig = win and win._originalNametableAttrBytes or nil

  if type(nt) ~= "table" or type(ntOrig) ~= "table" then
    return true
  end

  if not bytesEqual(nt, ntOrig) then
    return true
  end

  if type(at) ~= "table" or type(atOrig) ~= "table" then
    return true
  end

  return not bytesEqual(at, atOrig)
end

function M.hasWindowNametableChanges(win)
  return hasWindowNametableChanges(win)
end

function M.encodeWindowNametableBytes(win, layer, opts)
  opts = opts or {}
  local nt = M.copyNametableBytesWithoutOnTheFly(win)
  local at = win and win.nametableAttrBytes or nil
  if type(nt) ~= "table" or #nt == 0 then
    return nil, "empty_nametableBytes"
  end

  local codec = (layer and layer.codec) or "konami"
  local original = nil
  if type(win._originalCompressedBytes) == "table" and #win._originalCompressedBytes > 0 then
    original = win._originalCompressedBytes
  end

  if (not opts.force) and (not hasWindowNametableChanges(win)) and original then
    return copyBytes(original)
  end

  return NametableUtils.encode_decompressed_nametable(nt, at or {}, codec, original)
end

--- Force-encode current nametable/attrs and write them to the layer write
--- address (relocateTo or nametableStartAddr). Used after hydrate applies
--- project overlays (tileSwaps / userDefinedAttrs) so romRaw reflects the
--- edited map even before the user saves.
---
--- Keeps win._originalNametableBytes as the ROM-decoded baseline so
--- win._tileSwaps still serializes correctly into the project file.
--- Updates win._originalCompressedBytes to the baked stream so a later
--- unchanged save reuses the overlay-aware compressed bytes.
function M.bakeLoadedNametableOverlaysToRom(win, layer)
  if not (win and layer) then
    return nil, "missing_args"
  end

  local compressed, encodeErr = M.encodeWindowNametableBytes(win, layer, { force = true })
  if not compressed then
    return nil, encodeErr or "encode_failed"
  end

  local romRaw = M.resolveWorkingRomRaw(win.romRaw, win)
  if type(romRaw) ~= "string" or #romRaw == 0 then
    return nil, "empty_rom"
  end

  local startAddr = (layer and layer.nametableStartAddr) or win.nametableStart
  local endAddr = (layer and layer.nametableEndAddr) or nil
  local noOverflowSupported = (layer and layer.noOverflowSupported == true)
  local writeStart = M.resolveNametableWriteStart(layer, win)

  local budget = nil
  if type(endAddr) == "number" and type(startAddr) == "number" then
    budget = math.abs(endAddr - startAddr) + 1
  elseif type(win.originalTotalByteNumber) == "number" and win.originalTotalByteNumber > 0 then
    budget = win.originalTotalByteNumber
  elseif type(win._originalCompressedBytes) == "table" and #win._originalCompressedBytes > 0 then
    budget = #win._originalCompressedBytes
  end

  if noOverflowSupported and budget and #compressed > budget then
    return nil, string.format(
      "nametable_overflow (%d bytes compressed, %d byte budget)",
      #compressed,
      budget
    )
  end

  local bytesToWrite = compressed
  if budget and #bytesToWrite < budget then
    bytesToWrite = copyBytes(compressed)
    for i = #bytesToWrite + 1, budget do
      bytesToWrite[i] = 0xFF
    end
  end

  local newRom, err
  if budget and (not noOverflowSupported) and #bytesToWrite > budget then
    newRom, err = chr.writeBytesStartingAt(romRaw, writeStart, bytesToWrite)
  elseif budget then
    newRom, err = chr.writeBytesToRange(romRaw, writeStart, budget, bytesToWrite)
  else
    newRom, err = chr.writeBytesStartingAt(romRaw, writeStart, bytesToWrite)
  end
  if not newRom then
    return nil, "[NametableTilesController] bake write failed: " .. tostring(err)
  end

  win._originalCompressedBytes = copyBytes(compressed)
  win._nametableCompressedSize = #compressed
  M.propagateRomRaw(newRom, win)

  DebugController.log(
    "info",
    "NTM",
    "Baked loaded nametable overlays into ROM at 0x%04X (%d compressed bytes)",
    writeStart or 0,
    #compressed
  )
  return newRom
end

-- RLE encode/decode helpers for tileSwaps (row-major, default 32x30 grid).
local function encodeTileSwapsRLE(swaps, cols, rows)
  if not swaps or #swaps == 0 then return nil end
  cols = cols or 32
  rows = rows or 30
  local total = cols * rows
  local cells = {}
  for i = 1, total do cells[i] = -1 end

  for _, s in ipairs(swaps) do
    local c, r, v = s.col, s.row, s.val
    if c and r and v ~= nil then
      local idx = r * cols + c + 1
      if idx >= 1 and idx <= total then
        cells[idx] = v
      end
    end
  end

  local parts = {}
  local cur = cells[1]
  local count = 1
  for i = 2, total do
    local v = cells[i]
    if v == cur then
      count = count + 1
    else
      parts[#parts + 1] = string.format("%d:%d", cur, count)
      cur = v
      count = 1
    end
  end
  parts[#parts + 1] = string.format("%d:%d", cur, count)

  local body = table.concat(parts, ";")
  local header = string.format("%dx%d|", cols, rows)
  local full = header .. body

  -- Split into multiple strings if very long to keep lines manageable (~128 chars each)
  local maxChunk = 128
  if #full <= maxChunk then
    return full
  end

  local chunks = {}
  local idx = 1
  local firstBodyLen = math.max(0, maxChunk - #header)
  if firstBodyLen > 0 then
    chunks[#chunks + 1] = header .. body:sub(1, firstBodyLen)
    idx = firstBodyLen + 1
  else
    chunks[#chunks + 1] = header
  end

  while idx <= #body do
    local chunkBody = body:sub(idx, idx + maxChunk - 1)
    chunks[#chunks + 1] = chunkBody
    idx = idx + #chunkBody
  end

  return chunks
end

local function decodeTileSwapsRLE(rle)
  if not rle then return nil end
  local full
  if type(rle) == "table" then
    -- Concatenate array-of-strings form; ignore non-string entries
    local parts = {}
    for i, v in ipairs(rle) do
      if type(v) == "string" then parts[#parts + 1] = v end
    end
    full = table.concat(parts, "")
  elseif type(rle) == "string" then
    full = rle
  else
    return nil
  end

  if full == "" then return nil end

  local cols, rows, body = full:match("^(%d+)x(%d+)%|(.*)$")
  cols = tonumber(cols) or 32
  rows = tonumber(rows) or 30
  body = body or ""
  local total = cols * rows
  local cells = {}
  for token in body:gmatch("([^;]+)") do
    local v, len = token:match("^(-?%d+):(%d+)$")
    v, len = tonumber(v), tonumber(len)
    if v and len then
      for _ = 1, len do
        if #cells < total then
          cells[#cells + 1] = v
        end
      end
    end
  end
  while #cells < total do cells[#cells + 1] = -1 end

  local swaps = {}
  for i = 1, total do
    local v = cells[i]
    if v and v >= 0 then
      local z = i - 1
      swaps[#swaps + 1] = { col = z % cols, row = math.floor(z / cols), val = v }
    end
  end

  if #swaps == 0 then return nil end
  return swaps
end

function M.countSerializedTileSwaps(tileSwaps)
  if tileSwaps == nil then
    return 0
  end

  if type(tileSwaps) == "table" and tileSwaps.rle then
    tileSwaps = tileSwaps.rle
  end

  local decoded
  if type(tileSwaps) == "string" or type(tileSwaps) == "table" then
    decoded = decodeTileSwapsRLE(tileSwaps)
  end

  if type(decoded) == "table" then
    return #decoded
  end
  return 0
end

-- Find index of a given layer table inside win.layers.
local function findLayerIndex(win, layer)
  if not (win and win.layers and layer) then return nil end
  for idx, L in ipairs(win.layers) do
    if L == layer then return idx end
  end
  return nil
end

-- Ensure internal structures exist on the window to track diffs.
local function ensureDiffState(win)
  win._originalNametableBytes = win._originalNametableBytes or {}
  win._tileSwaps              = win._tileSwaps or {}
end

-- Record that nametableBytes[idx] differs from original, or clear if back to original.
local function recordSwap(win, idx)
  if not win._originalNametableBytes then return end
  local orig = win._originalNametableBytes[idx]
  local cur  = win.nametableBytes[idx]
  if orig == nil then return end

  if cur == orig then
    -- Value matches original -> remove from diff map.
    if win._tileSwaps then
      win._tileSwaps[idx] = nil
    end
  else
    win._tileSwaps = win._tileSwaps or {}
    win._tileSwaps[idx] = cur
  end
end

--- Write the nametable byte hidden under an on-the-fly overlay.
--- The displayed byte stays the overlay tile. Returns false when the cell is not an overlay.
function M.setRealNametableByte(win, layer, col, row, byteVal)
  if not (win and layer and type(col) == "number" and type(row) == "number") then
    return false
  end
  local cols = win.cols or 32
  if not M.isOnTheFlyReplacementCell(layer, col, row, cols) then
    return false
  end
  local idx = row * cols + col + 1
  local v = math.max(0, math.min(255, math.floor(byteVal or 0)))
  win._onTheFlyBaseByIdx = win._onTheFlyBaseByIdx or {}
  win._onTheFlyBaseByIdx[idx] = v
  win.nametableBytes = win.nametableBytes or {}
  local display = win.nametableBytes[idx]
  win.nametableBytes[idx] = v
  recordSwap(win, idx)
  win.nametableBytes[idx] = display
  return true
end

-- Expand compact diff map into a pretty list of {col,row,val} swaps.
local function buildTileSwapsList(win)
  local swaps = {}
  local diff  = win._tileSwaps or {}
  local cols  = win.cols or 32

  for idx, val in pairs(diff) do
    local z   = idx - 1
    local col = z % cols
    local row = math.floor(z / cols)
    swaps[#swaps + 1] = { col = col, row = row, val = val }
  end

  if #swaps == 0 then
    return nil
  end

  table.sort(swaps, function(a, b)
    if a.row == b.row then return a.col < b.col end
    return a.row < b.row
  end)

  return swaps
end

----------------------------------------------------------------------
-- ROM address helpers (read vs write when relocateTo is set)
----------------------------------------------------------------------

--- Prefer the live in-memory ROM (app edit state) over a stale snapshot passed by callers.
function M.resolveWorkingRomRaw(fallbackRomRaw, win)
  local ctx = rawget(_G, "ctx")
  local app = ctx and ctx.app
  local live = app and app.appEditState and app.appEditState.romRaw
  if type(live) == "string" and #live > 0 then
    return live
  end
  if win and type(win.romRaw) == "string" and #win.romRaw > 0 then
    return win.romRaw
  end
  return fallbackRomRaw or ""
end

--- Compressed nametable bytes are written here when layer.relocateTo is set.
function M.resolveNametableWriteStart(layer, win)
  if layer and type(layer.relocateTo) == "number" then
    return layer.relocateTo
  end
  return (layer and layer.nametableStartAddr) or (win and win.nametableStart)
end

function M.propagateRomRaw(romRaw, win)
  if win then
    win.romRaw = romRaw
  end
  local ctx = rawget(_G, "ctx")
  local app = ctx and ctx.app
  if app and app.appEditState then
    app.appEditState.romRaw = romRaw
  end
end

----------------------------------------------------------------------
-- Hydration / decode
----------------------------------------------------------------------

--- Decode a compressed nametable+attribute stream from ROM and attach it
--  to a window + layer, populating:
--    win.nametableBytes        (960 entries)
--    win.nametableAttrBytes    (64 entries)
--    win._originalNametableBytes (copy of baseline bytes)
--    win._tileSwaps            (empty diff map)
--    win.nametableStart
--  and filling the window grid with tile refs from tilesPool.
--
--  win   : the PPU frame window (or compatible)
--  layer : the tile/nametable layer table on this window
--  opts  :
--    romRaw              : ROM string
--    tilesPool           : tilesPool[bankIndex][tileIndex] -> Tile
--    ensureTiles         : function(bankIndex) to lazily build tiles
--    nametableStartAddr  : 0-based ROM address of compressed stream start
--    nametableEndAddr    : 0-based ROM address of compressed stream end (inclusive)
--    tileSwaps           : optional list { {col,row,val}, ... } to apply after load
--    onTheFlyReplacements: optional list { {col,row,tileIndex}, ... } visual PT overrides
function M.hydrateWindowNametable(win, layer, opts)
  if not (win and layer and opts) then
    return nil, "missing_args"
  end
  local romRaw      = M.resolveWorkingRomRaw(opts.romRaw or "", win)
  local tilesPool   = opts.tilesPool
  local ensureTiles = opts.ensureTiles
  local startAddr   = opts.nametableStartAddr or layer.nametableStartAddr or win.nametableStart
  local endAddr     = opts.nametableEndAddr   or layer.nametableEndAddr
  local relocateTo  = opts.relocateTo or layer.relocateTo
  local tileSwaps   = opts.tileSwaps or layer.tileSwaps
  local noOverflowSupported = (opts.noOverflowSupported == true) or (layer.noOverflowSupported == true)

  if type(startAddr) ~= "number" or type(endAddr) ~= "number" then
    return nil, "missing_nametable_range"
  end
  if type(romRaw) ~= "string" or #romRaw == 0 then
    return nil, "empty_rom"
  end

  local readStartedAt = LoveCompat.getTime()
  local compressed, err = chr.readBytesFromRange(romRaw, startAddr, endAddr)
  if not compressed then
    return nil, "[NametableTilesController] readBytesFromRange failed: " .. tostring(err)
  end
  win._originalCompressedBytes = copyBytes(compressed)
  -- Keep the window pointed at the live ROM string so overlay baking / later
  -- writes do not resolve an empty romRaw when relocateTo is absent.
  if type(win.romRaw) ~= "string" or #win.romRaw == 0 then
    win.romRaw = romRaw
  end

  if type(relocateTo) == "number" then
    layer.relocateTo = relocateTo
    local relocatedRom, relocErr = chr.writeBytesStartingAt(romRaw, relocateTo, compressed)
    if not relocatedRom then
      return nil, "[NametableTilesController] relocateTo failed: " .. tostring(relocErr)
    end
    romRaw = relocatedRom
    M.propagateRomRaw(romRaw, win)
    DebugController.log(
      "info",
      "NTM",
      "Relocated %d compressed nametable bytes from 0x%06X-0x%06X to 0x%06X",
      #compressed,
      startAddr,
      endAddr,
      relocateTo
    )
  end
  logPerf("ntm.read_compressed", readStartedAt, string.format("title=%s", tostring(win.title or "")))

  -- Get codec from opts, layer, or default to "konami"
  local codec = opts.codec or layer.codec or "konami"
  
  local decodeStartedAt = LoveCompat.getTime()
  local ntBytes, attrBytes, decodeMeta = NametableUtils.decode_compressed_nametable(compressed, false, codec)
  if not ntBytes or not attrBytes then
    return nil, "[NametableTilesController] decode_compressed_nametable failed"
  end
  local totalPageWrites = decodeMeta and decodeMeta.totalPageWrites or nil
  if type(totalPageWrites) == "number" and totalPageWrites > 1024 then
    local message = string.format("PPU frame range expands to %d bytes, which exceeds 1024", totalPageWrites)
    reportDecodeCoverageError(message, opts)
    return nil, message
  end
  logPerf("ntm.decode_compressed", decodeStartedAt, string.format("title=%s", tostring(win.title or "")))

  -- Copy & clamp bytes to 0..255
  local byteCopyStartedAt = LoveCompat.getTime()
  win.nametableBytes = {}
  for i = 1, #ntBytes do
    local b = tonumber(ntBytes[i]) or 0
    if b < 0 then b = 0 elseif b > 255 then b = 255 end
    win.nametableBytes[i] = b
  end

  win.nametableAttrBytes = {}
  -- NES standard: attribute table is always exactly 64 bytes for standard nametables
  -- Only copy the first 64 bytes from ROM (ignore any extra bytes)
  local attrSizeToCopy = math.min(64, #attrBytes)
  for i = 1, attrSizeToCopy do
    local b = tonumber(attrBytes[i]) or 0
    if b < 0 then b = 0 elseif b > 255 then b = 255 end
    win.nametableAttrBytes[i] = b
  end
  -- Pad to 64 bytes if ROM had fewer than 64 bytes
  for i = attrSizeToCopy + 1, 64 do
    win.nametableAttrBytes[i] = 0x00
  end
  if #attrBytes ~= 64 then
    DebugController.log("info", "NTM", "ROM had %d attribute bytes, normalized to 64 bytes", #attrBytes)
  end
  -- Keep ROM-decoded attrs (pre-overlay) so we only persist userDefinedAttrs when
  -- they actually differ. Auto-stashing ROM bytes used to lock bad/zero first loads.
  local romDecodedAttrBytes = copyBytes(win.nametableAttrBytes)
  win._romDecodedNametableAttrBytes = romDecodedAttrBytes
  logPerf("ntm.copy_bytes", byteCopyStartedAt, string.format("title=%s", tostring(win.title or "")))

  -- Debug: Count unique attribute bytes loaded from ROM
  local uniqueAttrBytes = {}
  for i = 1, #win.nametableAttrBytes do
    local b = win.nametableAttrBytes[i]
    uniqueAttrBytes[b] = true
  end
  local uniqueCount = 0
  local uniqueList = {}
  for byteVal, _ in pairs(uniqueAttrBytes) do
    uniqueCount = uniqueCount + 1
    table.insert(uniqueList, byteVal)
  end
  table.sort(uniqueList)
  local hexList = {}
  for _, byteVal in ipairs(uniqueList) do
    table.insert(hexList, string.format("%02x", byteVal))
  end
  DebugController.log("info", "NTM", "Loaded %d attribute bytes from ROM, %d unique values: %s", 
    #win.nametableAttrBytes, uniqueCount, table.concat(hexList, ", "))

  -- Baseline for tileSwaps diffs. Rehydrate (range dialog, undo, pattern-table
  -- refresh) often runs against romRaw that already has overlays baked in.
  -- Keep a prior same-range baseline so project tileSwaps are not recomputed
  -- against the already-edited map (which would clear nearly all diffs).
  local previousOriginal = win._originalNametableBytes
  local previousStart = win.nametableStart
  local canPreserveOriginal =
    type(previousOriginal) == "table"
    and #previousOriginal == #win.nametableBytes
    and #previousOriginal > 0
    and type(previousStart) == "number"
    and previousStart == startAddr
  if not canPreserveOriginal then
    win._originalNametableBytes = {}
    for i = 1, #win.nametableBytes do
      win._originalNametableBytes[i] = win.nametableBytes[i]
    end
  end
  win._tileSwaps = {}

  win.nametableStart = startAddr
  if endAddr >= startAddr then
    win.originalTotalByteNumber = endAddr - startAddr + 1
  else
    win.originalTotalByteNumber = startAddr - endAddr + 1
  end
  win._nametableOriginalSize = win.originalTotalByteNumber
  win._nametableCompressedSize = win.originalTotalByteNumber

  -- Ensure grid dimensions are sane
  win.cols = win.cols or 32
  win.rows = win.rows or math.max(1, math.floor((#win.nametableBytes + win.cols - 1) / win.cols))

  -- Update layer metadata
  layer.kind  = layer.kind or "tile"
  layer.mode  = layer.mode or "8x8"
  layer.codec = layer.codec or codec or "konami"
  layer.nametableStartAddr = startAddr
  layer.nametableEndAddr   = endAddr
  layer.noOverflowSupported = noOverflowSupported

  -- Fill visual grid from nametableBytes
  local li = findLayerIndex(win, layer) or 1

  if type(opts.patternTable) == "table" then
    local linkedPtId =
      type(layer.linkedPatternTableWindowId) == "string" and layer.linkedPatternTableWindowId ~= ""
    if linkedPtId then
      -- Linked nametable layers must keep the same table object as the pattern_table window
      -- (see PatternTableDisplayController.resolveLinkedPatternTableLayers). Overwriting with
      -- opts.patternTable — always passed from hydrate callers — replaces the shared ref with a
      -- snapshot and breaks live updates from the linked editor.
      if type(layer.patternTable) ~= "table" then
        layer.patternTable = opts.patternTable
      end
    else
      layer.patternTable = TableUtils.deepcopy(opts.patternTable)
    end
  end
  if type(layer.patternTable) ~= "table" then
    layer.patternTable = {}
  end
  local mapOk, mapErr = PatternTableMapping.validate(layer.patternTable)
  local decodeOnly = not mapOk
  local appliedTileSwaps = false
  if decodeOnly then
    -- Keep decoded nametableBytes / attrs for frequency-shadow preview without CHR.
    -- Interaction stays gated until a complete pattern table is linked.
    DebugController.log(
      "info",
      "NTM",
      "Decode-only nametable hydrate for '%s' (%s)",
      tostring(win.title or ""),
      tostring(mapErr or "patternTable invalid")
    )
    layer.items = {}
    layer._ppuxNametableVisualsFresh = false
    if win.clearNametableLayerCanvasContents then
      win:clearNametableLayerCanvasContents(li)
    elseif win.invalidateNametableLayerCanvas then
      win:invalidateNametableLayerCanvas(li)
    end
  else
    ensurePatternTableBanks(layer.patternTable, ensureTiles)
    if tilesPool then
      local fillGridStartedAt = LoveCompat.getTime()
      -- Ranges may have been edited in place since any prior resolveTile cache.
      PatternTableMapping.invalidateMapCache(layer)
      if win.rebuildNametableLayerItems then
        win:rebuildNametableLayerItems(tilesPool, li)
      else
        for i = 1, #win.nametableBytes do
          local z   = i - 1
          local col = z % win.cols
          local row = math.floor(z / win.cols)
          local byteVal = win.nametableBytes[i]
          if win.syncNametableVisualCell then
            win:syncNametableVisualCell(col, row, byteVal, tilesPool, li)
          else
            local tileRef = PatternTableMapping.resolveTile(tilesPool, layer, byteVal)
            if tileRef then
              win:set(col, row, tileRef, li)
            else
              win:clear(col, row, li)
            end
          end
        end
      end
      layer._ppuxNametableVisualsFresh = true
      logPerf("ntm.fill_grid", fillGridStartedAt, string.format("title=%s", tostring(win.title or "")))
    end

    -- Apply any pre-existing tileSwaps from layout/project
    if tileSwaps then
      local swapsStartedAt = LoveCompat.getTime()
      local rawTileSwaps = tileSwaps
      if type(tileSwaps) == "string" then
        tileSwaps = decodeTileSwapsRLE(tileSwaps)
      elseif type(tileSwaps) == "table" and tileSwaps.rle then
        tileSwaps = decodeTileSwapsRLE(tileSwaps.rle)
      elseif type(tileSwaps) == "table" then
        -- Keep native { {col,row,val}, ... } swap lists; only decode when this is
        -- the chunked-RLE table representation.
        tileSwaps = decodeTileSwapsRLE(tileSwaps) or rawTileSwaps
      end
      if rawTileSwaps ~= nil then
        layer.tileSwaps = TableUtils.deepcopy(rawTileSwaps)
      end
      if tileSwaps and #tileSwaps > 0 then
        M.applyTileSwaps(win, layer, tileSwaps, tilesPool, { persistProjectDiffs = true })
        appliedTileSwaps = true
      end
      logPerf("ntm.apply_tile_swaps", swapsStartedAt, string.format("title=%s count=%d", tostring(win.title or ""), tileSwaps and #tileSwaps or 0))
    end

    -- On-the-fly replacements: patch nametableBytes with PT logical indexes, then
    -- let the normal syncNametableVisualCell / patternTable path render them.
    do
      local replacements = opts.onTheFlyReplacements or layer.onTheFlyReplacements
      if replacements ~= nil then
        layer.onTheFlyReplacements = TableUtils.deepcopy(replacements)
      end
      if tilesPool or layer.onTheFlyReplacements then
        local otfStartedAt = LoveCompat.getTime()
        local n = M.applyOnTheFlyReplacements(win, layer, tilesPool, {
          ensureTiles = ensureTiles,
          wm = opts.wm,
          appEditState = opts.appEditState,
        })
        logPerf("ntm.apply_on_the_fly", otfStartedAt, string.format("title=%s count=%d", tostring(win.title or ""), n or 0))
      end
    end
  end

  -- Load user-defined attribute bytes from project if they exist
  -- These override the attribute bytes loaded from ROM
  local userDefinedAttrs = (opts and opts.userDefinedAttrs) or nil
  local appliedUserDefinedAttrs = false
  if userDefinedAttrs and type(userDefinedAttrs) == "string" and #userDefinedAttrs >= 128 then
    -- Parse hex string: "0AF8B7..." -> array of bytes
    local userAttrBytes = {}
    for i = 1, 64 do
      local hexPair = userDefinedAttrs:sub((i - 1) * 2 + 1, i * 2)
      local byteVal = tonumber(hexPair, 16)
      if byteVal then
        userAttrBytes[i] = byteVal
      else
        userAttrBytes[i] = 0x00
      end
    end
    -- Overwrite all 64 attribute bytes with user-defined values
    -- Truncate array to exactly 64 bytes (remove any extra bytes from ROM)
    win.nametableAttrBytes = {}
    for i = 1, 64 do
      win.nametableAttrBytes[i] = userAttrBytes[i] or 0x00
    end
    appliedUserDefinedAttrs = true
    DebugController.log("info", "NTM", "Loaded userDefinedAttrs: %d bytes overwritten (array set to exactly 64 bytes)", 64)
  else
    -- Even if no userDefinedAttrs, ensure array is exactly 64 bytes
    if not win.nametableAttrBytes then
      win.nametableAttrBytes = {}
    end
    
    if #win.nametableAttrBytes > 64 then
      -- Truncate if ROM had more than 64 bytes
      local originalSize = #win.nametableAttrBytes
      local trimmed = {}
      for i = 1, 64 do
        trimmed[i] = win.nametableAttrBytes[i] or 0x00
      end
      win.nametableAttrBytes = trimmed
      DebugController.log("info", "NTM", "Truncated nametableAttrBytes from %d to 64 bytes (ROM had extra bytes)", originalSize)
    elseif #win.nametableAttrBytes < 64 then
      -- Pad with zeros if ROM had fewer than 64 bytes
      local originalSize = #win.nametableAttrBytes
      for i = #win.nametableAttrBytes + 1, 64 do
        win.nametableAttrBytes[i] = 0x00
      end
      DebugController.log("info", "NTM", "Padded nametableAttrBytes from %d to 64 bytes (ROM had fewer bytes)", originalSize)
    end
  end

  -- Baseline for save diffing must reflect the final loaded attrs (including userDefinedAttrs).
  win._originalNametableAttrBytes = copyBytes(win.nametableAttrBytes)

  -- Extract palette numbers from attribute bytes (either from ROM or user-defined)
  local paletteExtractStartedAt = LoveCompat.getTime()
  M.extractPaletteNumbersFromAttributes(win, layer, win.cols, win.rows)
  if win.invalidateNametableLayerCanvas then
    win:invalidateNametableLayerCanvas(li)
  end
  logPerf("ntm.extract_palette_numbers", paletteExtractStartedAt, string.format("title=%s", tostring(win.title or "")))

  -- Persist userDefinedAttrs only when they differ from the ROM decode. Always
  -- writing ROM bytes here made a zero/truncated first load sticky across later
  -- rehydrates (and project saves), masking real attribute data.
  local attrsHex = attrsToHexString(win.nametableAttrBytes)
  local romAttrsHex = attrsToHexString(romDecodedAttrBytes)
  local attrsDifferFromRom = attrsHex ~= nil and romAttrsHex ~= nil and attrsHex ~= romAttrsHex
  if attrsDifferFromRom then
    layer.userDefinedAttrs = attrsHex
  else
    layer.userDefinedAttrs = nil
  end

  -- Project overlays are applied to in-memory nametable/attr bytes above, but the
  -- compressed stream in romRaw (including relocateTo copies) still holds the
  -- vanilla decode. Bake overlays now so the edited ROM matches the UI, and so
  -- an unchanged save reuses overlay-aware compressed bytes.
  if appliedTileSwaps or attrsDifferFromRom then
    local bakeStartedAt = LoveCompat.getTime()
    local baked, bakeErr = M.bakeLoadedNametableOverlaysToRom(win, layer)
    if not baked then
      DebugController.log(
        "warning",
        "NTM",
        "Failed to bake loaded nametable overlays into ROM for '%s': %s",
        tostring(win.title or ""),
        tostring(bakeErr)
      )
    end
    logPerf(
      "ntm.bake_overlays",
      bakeStartedAt,
      string.format(
        "title=%s swaps=%s attrs=%s",
        tostring(win.title or ""),
        tostring(appliedTileSwaps),
        tostring(attrsDifferFromRom)
      )
    )
  end

  return true
end

----------------------------------------------------------------------
-- Tile swaps / edits
----------------------------------------------------------------------

--- Apply a list of swaps { {col,row,val}, ... } on top of the current
--  nametableBytes and grid, updating the diff map so that a future
--  snapshot can serialize only the changes.
--
--  opts.persistProjectDiffs:
--    When true (hydrate from project), always keep each swap in win._tileSwaps
--    even if the ROM-decoded baseline already equals val. That happens when
--    romRaw was previously bakeLoadedNametableOverlaysToRom'd; without this,
--    recordSwap clears the diffs and the next project save drops tileSwaps.
function M.applyTileSwaps(win, layer, swaps, tilesPool, opts)
  if not (win and layer and swaps) then return end
  opts = opts or {}
  if type(swaps) == "string" then
    swaps = decodeTileSwapsRLE(swaps) or {}
  elseif type(swaps) == "table" and swaps.rle then
    swaps = decodeTileSwapsRLE(swaps.rle) or {}
  elseif type(swaps) == "table" then
    swaps = decodeTileSwapsRLE(swaps) or swaps
  end
  if not swaps or #swaps == 0 then return end

  local li = findLayerIndex(win, layer) or 1
  local cols = win.cols or 32
  local persistProjectDiffs = opts.persistProjectDiffs == true
  ensureDiffState(win)

  for _, s in ipairs(swaps) do
    local col, row, val = s.col, s.row, s.val
    if col ~= nil and row ~= nil and val ~= nil then
      local idx = lin(cols, col, row)
      win.nametableBytes[idx] = val

      -- Update visual tile if we have a tilesPool
      if tilesPool then
        if win.syncNametableVisualCell then
          win:syncNametableVisualCell(col, row, val, tilesPool, li)
        else
          local tileRef = PatternTableMapping.resolveTile(tilesPool, layer, val)
          if tileRef then
            win:clear(col, row, li)
            win:set(col, row, tileRef, li)
          else
            win:clear(col, row, li)
          end
        end
      end

      if persistProjectDiffs then
        win._tileSwaps[idx] = val
      else
        -- Keep diff map consistent with original baseline
        recordSwap(win, idx)
      end
      if win.invalidateNametableLayerCanvas then
        win:invalidateNametableLayerCanvas(li, col, row)
      end
    end
  end
end

----------------------------------------------------------------------
-- On-the-fly nametable replacements (visual override; not baked to ROM)
----------------------------------------------------------------------

--- Normalize project list `{ {col,row,tileIndex}, ... }` into a clean array.
function M.normalizeOnTheFlyReplacements(list)
  if type(list) ~= "table" then
    return {}
  end
  local out = {}
  for _, entry in ipairs(list) do
    if type(entry) == "table" then
      local col = tonumber(entry.col)
      local row = tonumber(entry.row)
      local tileIndex = tonumber(entry.tileIndex)
      if col and row and tileIndex then
        out[#out + 1] = {
          col = math.floor(col),
          row = math.floor(row),
          tileIndex = math.max(0, math.min(255, math.floor(tileIndex))),
        }
      end
    end
  end
  return out
end

function M.rebuildOnTheFlyReplacementIndex(layer, cols)
  if not layer then
    return
  end
  cols = cols or 32
  local map = {}
  for _, entry in ipairs(layer.onTheFlyReplacements or {}) do
    if type(entry) == "table" then
      local col = tonumber(entry.col)
      local row = tonumber(entry.row)
      if col and row then
        local idx = math.floor(row) * cols + math.floor(col) + 1
        map[idx] = entry
      end
    end
  end
  layer._onTheFlyReplacementByIdx = map
end

function M.isOnTheFlyReplacementCell(layer, col, row, cols)
  if not (layer and type(col) == "number" and type(row) == "number") then
    return false
  end
  if type(layer._onTheFlyReplacementByIdx) ~= "table" then
    M.rebuildOnTheFlyReplacementIndex(layer, cols)
  end
  local map = layer._onTheFlyReplacementByIdx
  if type(map) ~= "table" then
    return false
  end
  cols = cols or 32
  local idx = math.floor(row) * cols + math.floor(col) + 1
  return map[idx] ~= nil
end

--- Pattern-table logical slot for an on-the-fly cell, or nil.
function M.onTheFlyLogicalIndexAt(layer, col, row, cols)
  if not (layer and type(col) == "number" and type(row) == "number") then
    return nil
  end
  if type(layer._onTheFlyReplacementByIdx) ~= "table" then
    M.rebuildOnTheFlyReplacementIndex(layer, cols)
  end
  local map = layer._onTheFlyReplacementByIdx
  if type(map) ~= "table" then
    return nil
  end
  cols = cols or 32
  local entry = map[math.floor(row) * cols + math.floor(col) + 1]
  if type(entry) ~= "table" then
    return nil
  end
  local tileIndex = tonumber(entry.tileIndex)
  if type(tileIndex) ~= "number" then
    return nil
  end
  return math.max(0, math.min(255, math.floor(tileIndex)))
end

--- Restore nametableBytes cells previously overridden by onTheFlyReplacements.
local function restoreOnTheFlyBaseBytes(win)
  if not win then
    return
  end
  local base = win._onTheFlyBaseByIdx
  if type(base) ~= "table" then
    return
  end
  win.nametableBytes = win.nametableBytes or {}
  for idx, val in pairs(base) do
    win.nametableBytes[idx] = val
  end
  win._onTheFlyBaseByIdx = nil
end

--- Copy of nametableBytes with on-the-fly overlays removed (for ROM / peer sync / diffs).
function M.copyNametableBytesWithoutOnTheFly(win)
  local nt = win and win.nametableBytes or nil
  if type(nt) ~= "table" then
    return {}
  end
  local out = copyBytes(nt)
  local base = win and win._onTheFlyBaseByIdx
  if type(base) == "table" then
    for idx, val in pairs(base) do
      out[idx] = val
    end
  end
  return out
end

--- After nametableBytes are built (decode + tileSwaps), overwrite cells with
--- onTheFlyReplacements.tileIndex (decimal PT logical 0..255) and refresh
--- visuals through the normal syncNametableVisualCell / patternTable path.
--- Overlays are kept out of ROM bake via _onTheFlyBaseByIdx.
function M.applyOnTheFlyReplacements(win, layer, tilesPool, opts)
  if not (win and layer and layer.kind == "tile") then
    return 0
  end
  if layer._runtimePatternTableRefLayer == true then
    return 0
  end

  -- Re-applying must start from the non-overlay bytes.
  restoreOnTheFlyBaseBytes(win)

  local list = M.normalizeOnTheFlyReplacements(layer.onTheFlyReplacements)
  layer.onTheFlyReplacements = list
  local cols = win.cols or 32
  local rows = win.rows or 30
  M.rebuildOnTheFlyReplacementIndex(layer, cols)

  if #list == 0 then
    return 0
  end

  opts = opts or {}
  ensurePatternTableBanks(layer.patternTable, opts.ensureTiles)

  win.nametableBytes = win.nametableBytes or {}
  win._onTheFlyBaseByIdx = {}
  local li = findLayerIndex(win, layer) or 1
  local applied = 0

  for _, entry in ipairs(list) do
    local col, row, tileIndex = entry.col, entry.row, entry.tileIndex
    if col >= 0 and col < cols and row >= 0 and row < rows then
      local idx = row * cols + col + 1
      if win._onTheFlyBaseByIdx[idx] == nil then
        win._onTheFlyBaseByIdx[idx] = win.nametableBytes[idx]
      end
      win.nametableBytes[idx] = tileIndex
      if tilesPool then
        if win.syncNametableVisualCell then
          win:syncNametableVisualCell(col, row, tileIndex, tilesPool, li)
        else
          local tileRef = PatternTableMapping.resolveTile(tilesPool, layer, tileIndex)
          local L = win.getLayer and win:getLayer(li) or (win.layers and win.layers[li])
          if L then
            L.items = L.items or {}
            L.items[idx] = tileRef
          end
        end
      end
      applied = applied + 1
      if win.invalidateNametableLayerCanvas then
        win:invalidateNametableLayerCanvas(li, col, row)
      end
    end
  end
  return applied
end

local function onTheFlyEntryAt(layer, col, row)
  for _, entry in ipairs(layer and layer.onTheFlyReplacements or {}) do
    if type(entry) == "table" and entry.col == col and entry.row == row then
      return entry
    end
  end
  return nil
end

local function realNametableByteAt(win, layer, col, row)
  local cols = (win and win.cols) or 32
  local idx = row * cols + col + 1
  local entry = onTheFlyEntryAt(layer, col, row)
  local base = win and win._onTheFlyBaseByIdx
  if entry and type(base) == "table" and base[idx] ~= nil then
    return idx, base[idx], entry
  end
  local bytes = win and win.nametableBytes
  return idx, bytes and bytes[idx], entry
end

--- The canvas draws layer.items. applyOnTheFlyReplacements only refreshes cells that
--- still have an overlay, so a vacated cell keeps the old pattern until we sync it
--- from the byte now stored there.
local function refreshCellVisual(win, layer, col, row, tilesPool)
  if not (win and tilesPool and type(win.syncNametableVisualCell) == "function") then
    return
  end
  if type(col) ~= "number" or type(row) ~= "number" then
    return
  end
  local cols = win.cols or 32
  local idx = row * cols + col + 1
  local byteVal = win.nametableBytes and win.nametableBytes[idx]
  if byteVal == nil then
    return
  end
  local li = findLayerIndex(win, layer) or 1
  win:syncNametableVisualCell(col, row, byteVal, tilesPool, li)
end

--- Snapshot of the replacement list plus the real (non-overlay) bytes at two cells.
function M.captureOnTheFlySwapState(win, layer, c1, r1, c2, r2)
  local i1, b1 = realNametableByteAt(win, layer, c1, r1)
  local i2, b2 = realNametableByteAt(win, layer, c2, r2)
  return {
    list = TableUtils.deepcopy(M.normalizeOnTheFlyReplacements(layer and layer.onTheFlyReplacements)),
    cells = {
      [i1] = b1,
      [i2] = b2,
    },
  }
end

--- Put a captured swap state back, then reapply overlays. Real bytes are recorded
--- before the overlay covers them again.
function M.restoreOnTheFlySwapState(win, layer, snap, tilesPool)
  if not (win and layer and type(snap) == "table") then
    return false
  end
  layer.onTheFlyReplacements = TableUtils.deepcopy(snap.list or {})
  layer._onTheFlyReplacementByIdx = nil
  win.nametableBytes = win.nametableBytes or {}
  for idx, byte in pairs(snap.cells or {}) do
    win.nametableBytes[idx] = byte
    if type(win._onTheFlyBaseByIdx) == "table" then
      win._onTheFlyBaseByIdx[idx] = nil
    end
    recordSwap(win, idx)
  end
  M.applyOnTheFlyReplacements(win, layer, tilesPool)
  local cols = win.cols or 32
  for idx, _ in pairs(snap.cells or {}) do
    if type(idx) == "number" then
      local z = idx - 1
      refreshCellVisual(win, layer, z % cols, math.floor(z / cols), tilesPool)
    end
  end
  return true
end

--- Move on-the-fly replacements onto new cells of this same layer.
--- Only col/row change. tileIndex and the entry count stay put, and the base
--- nametable bytes are not rewritten. A destination that already has a replacement
--- which is not part of this move is rejected. Returns nil when a source is not
--- an on-the-fly cell, false when the move is rejected, true when applied.
function M.moveOnTheFlyEntries(win, layer, moves, tilesPool)
  if not (win and layer and layer.kind == "tile") then
    return nil
  end
  if layer._runtimePatternTableRefLayer == true then
    return nil
  end
  if type(moves) ~= "table" or #moves == 0 then
    return false
  end

  local cols = win.cols or 32
  local rows = win.rows or 30
  local function inside(col, row)
    return type(col) == "number" and type(row) == "number"
      and col >= 0 and col < cols and row >= 0 and row < rows
  end

  layer.onTheFlyReplacements = M.normalizeOnTheFlyReplacements(layer.onTheFlyReplacements)

  local planned = {}
  local movingKey = {}
  for _, m in ipairs(moves) do
    if type(m) ~= "table"
      or type(m.srcCol) ~= "number" or type(m.srcRow) ~= "number"
      or type(m.dstCol) ~= "number" or type(m.dstRow) ~= "number"
    then
      return false
    end
    local srcCol = math.floor(m.srcCol)
    local srcRow = math.floor(m.srcRow)
    local dstCol = math.floor(m.dstCol)
    local dstRow = math.floor(m.dstRow)
    if not (inside(srcCol, srcRow) and inside(dstCol, dstRow)) then
      return false
    end
    local entry = onTheFlyEntryAt(layer, srcCol, srcRow)
    if not entry then
      return nil
    end
    local key = srcCol .. ":" .. srcRow
    if movingKey[key] then
      return false
    end
    movingKey[key] = entry
    planned[#planned + 1] = {
      entry = entry,
      srcCol = srcCol,
      srcRow = srcRow,
      dstCol = dstCol,
      dstRow = dstRow,
    }
  end

  local destKey = {}
  for _, p in ipairs(planned) do
    local key = p.dstCol .. ":" .. p.dstRow
    if destKey[key] then
      return false
    end
    destKey[key] = true
    if not (p.srcCol == p.dstCol and p.srcRow == p.dstRow) then
      local occupant = onTheFlyEntryAt(layer, p.dstCol, p.dstRow)
      if occupant and not movingKey[key] then
        return false
      end
    end
  end

  local any = false
  for _, p in ipairs(planned) do
    if p.srcCol ~= p.dstCol or p.srcRow ~= p.dstRow then
      any = true
      p.entry.col = p.dstCol
      p.entry.row = p.dstRow
    end
  end
  if not any then
    return false
  end

  layer._onTheFlyReplacementByIdx = nil
  M.applyOnTheFlyReplacements(win, layer, tilesPool)
  for _, p in ipairs(planned) do
    refreshCellVisual(win, layer, p.srcCol, p.srcRow, tilesPool)
    refreshCellVisual(win, layer, p.dstCol, p.dstRow, tilesPool)
  end
  return true
end

--- Move one on-the-fly replacement onto another cell of this same layer.
function M.moveOnTheFlyCell(win, layer, c1, r1, c2, r2, tilesPool)
  return M.moveOnTheFlyEntries(win, layer, {
    { srcCol = c1, srcRow = r1, dstCol = c2, dstRow = r2 },
  }, tilesPool)
end

--- List snapshot for undo. Real nametable bytes are unchanged by a move.
function M.captureOnTheFlyListState(layer)
  return {
    list = TableUtils.deepcopy(M.normalizeOnTheFlyReplacements(layer and layer.onTheFlyReplacements)),
    cells = {},
  }
end

----------------------------------------------------------------------
-- Snapshot / serialization helpers
----------------------------------------------------------------------

--- Build a project-ready table for a nametable layer.
--  We intentionally do NOT serialize the full 960-byte nametable;
--  instead we store:
--    * nametableStartAddr / nametableEndAddr
--    * relocateTo (optional ROM write destination)
--    * tileSwaps (list {col,row,val} for cells that differ from ROM)
function M.snapshotNametableLayer(win, layer)
  if not (win and layer and layer.kind == "tile" and layer.nametableStartAddr) then
    return nil
  end

  local linkedId = type(layer.linkedPatternTableWindowId) == "string" and layer.linkedPatternTableWindowId ~= ""

  local out = {
    name               = layer.name,
    kind               = "tile",
    opacity            = (layer.opacity ~= nil) and layer.opacity or 1.0,
    mode               = layer.mode or "8x8",
    nametableStartAddr = layer.nametableStartAddr,
    nametableEndAddr   = layer.nametableEndAddr,
    items              = {},  -- always empty: base tiles come from ROM
  }
  if type(layer.relocateTo) == "number" then
    out.relocateTo = layer.relocateTo
  end
  if layer.noOverflowSupported ~= nil then
    out.noOverflowSupported = (layer.noOverflowSupported == true)
  end
  if type(layer.codec) == "string" and layer.codec ~= "" then
    out.codec = layer.codec
  end

  if linkedId then
    out.linkedPatternTableWindowId = layer.linkedPatternTableWindowId
    -- patternTable ranges live only on linked kind=pattern_table window entries.
  else
    out.patternTable = TableUtils.deepcopy(layer.patternTable)
    out.patternTable = out.patternTable or {}
  end

  -- Swaps as pretty list { {col,row,val}, ... }
  local swaps = buildTileSwapsList(win)
  if swaps then
    local encoded = encodeTileSwapsRLE(swaps, win.cols, win.rows)
    out.tileSwaps = encoded or swaps
  end

  -- On-the-fly visual replacements (not part of nametableBytes / ROM bake).
  if type(layer.onTheFlyReplacements) == "table" and #layer.onTheFlyReplacements > 0 then
    out.onTheFlyReplacements = TableUtils.deepcopy(M.normalizeOnTheFlyReplacements(layer.onTheFlyReplacements))
  end

  -- User-defined attribute bytes as hex string (64 bytes = 128 hex characters).
  -- Only persist when attrs differ from a known ROM decode (same idea as tileSwaps).
  -- Without a ROM baseline, saving current bytes (often padded zeros) made a sticky
  -- all-zero overlay that forced every tile to palette 0 on reload.
  if win.nametableAttrBytes and #win.nametableAttrBytes >= 64 then
    local attrsHex = attrsToHexString(win.nametableAttrBytes)
    local romHex = attrsToHexString(win._romDecodedNametableAttrBytes)
    if attrsHex and romHex and attrsHex ~= romHex then
      out.userDefinedAttrs = attrsHex
      DebugController.log("info", "NTM", "snapshotNametableLayer: saving userDefinedAttrs (%d bytes as hex)", 64)
    end
  end

  return out
end

----------------------------------------------------------------------
-- ROM write-back
----------------------------------------------------------------------

--- Encode current nametableBytes + nametableAttrBytes back into a compressed
--  stream and overwrite the original range in romRaw.
--
--  win    : window holding nametableBytes/AttrBytes
--  layer  : nametable layer (used for metadata; may be nil if fields are on win)
--  romRaw : ROM string
--
--  Returns: newRomRaw (string) on success, or nil, errorMessage on failure.
function M.writeBackToROM(win, layer, romRaw)
  romRaw = M.resolveWorkingRomRaw(romRaw, win)
  if type(romRaw) ~= "string" then
    return nil, "romRaw must be a string"
  end

  local startAddr = (layer and layer.nametableStartAddr) or win.nametableStart
  if type(startAddr) ~= "number" then
    return nil, "missing_nametable_start"
  end

  local endAddr = (layer and layer.nametableEndAddr) or nil
  local noOverflowSupported = (layer and layer.noOverflowSupported == true)

  local nt  = win.nametableBytes or {}
  local at  = win.nametableAttrBytes or {}
  if #nt == 0 then
    return nil, "empty_nametableBytes"
  end

  local hasChanges = hasWindowNametableChanges(win)
  local budget = nil
  if type(endAddr) == "number" then
    budget = math.abs(endAddr - startAddr) + 1
  elseif type(win.originalTotalByteNumber) == "number" and win.originalTotalByteNumber > 0 then
    budget = win.originalTotalByteNumber
  elseif type(win._originalCompressedBytes) == "table" and #win._originalCompressedBytes > 0 then
    budget = #win._originalCompressedBytes
  end

  local writeStart = M.resolveNametableWriteStart(layer, win)
  if writeStart == startAddr and type(endAddr) == "number" and endAddr < startAddr then
    writeStart = endAddr
  end

  local bytesToWrite = nil
  if (not hasChanges) and type(win._originalCompressedBytes) == "table" and #win._originalCompressedBytes > 0 then
    bytesToWrite = copyBytes(win._originalCompressedBytes)
    DebugController.log(
      "info",
      "NTM",
      "writeBackToROM: unchanged nametable, reusing original compressed stream (%d bytes)",
      #bytesToWrite
    )
  else
    local compressed, encodeErr = M.encodeWindowNametableBytes(win, layer)
    if not compressed then
      return nil, encodeErr or "encode_failed"
    end

    local compressedSize = #compressed
    if noOverflowSupported and budget and compressedSize > budget then
      return nil, string.format(
        "nametable_overflow (%d bytes compressed, %d byte budget)",
        compressedSize,
        budget
      )
    end
    if budget and compressedSize > budget then
      DebugController.log(
        "warning",
        "NTM",
        "writeBackToROM: compressed nametable exceeds budget (%d > %d), writing with overflow",
        compressedSize,
        budget
      )
    end
    bytesToWrite = compressed
  end

  if budget and #bytesToWrite < budget then
    for i = #bytesToWrite + 1, budget do
      bytesToWrite[i] = 0xFF
    end
  end

  local newRom, err
  if budget and (not noOverflowSupported) and #bytesToWrite > budget then
    newRom, err = chr.writeBytesStartingAt(romRaw, writeStart, bytesToWrite)
    if not newRom then
      return nil, "[NametableTilesController] writeBytesStartingAt failed: " .. tostring(err)
    end
  elseif budget then
    newRom, err = chr.writeBytesToRange(romRaw, writeStart, budget, bytesToWrite)
    if not newRom then
      return nil, "[NametableTilesController] writeBytesToRange failed: " .. tostring(err)
    end
  else
    newRom, err = chr.writeBytesStartingAt(romRaw, writeStart, bytesToWrite)
    if not newRom then
      return nil, "[NametableTilesController] writeBytesStartingAt failed: " .. tostring(err)
    end
  end

  DebugController.log(
    "info",
    "NTM",
    "Wrote %d compressed bytes to ROM at 0x%04X%s",
    #bytesToWrite,
    writeStart,
    budget and string.format(" (budget=%d)", budget) or ""
  )
  M.propagateRomRaw(newRom, win)
  return newRom
end

--- NES attribute grid dimensions. A 32-column nametable always uses an 8x8
--- attribute table (64 bytes), covering 32x32 tiles — even when the visible
--- nametable is only 30 rows high (rows 28-29 share the last attribute row).
local function attributeGridDimensions(cols, rows, attrBytes)
  local attrCols = math.max(1, math.floor((cols or 32) / 4))
  local byteCount = (type(attrBytes) == "table" and #attrBytes > 0) and #attrBytes or (attrCols * 8)
  local attrRowsFromBytes = math.max(1, math.floor(byteCount / attrCols))
  local attrRowsFromVisible = math.ceil((rows or 30) / 4)
  return attrCols, math.max(attrRowsFromVisible, attrRowsFromBytes)
end

-- Given a PPUFrameWindow + its nametable layer, decode the 64 attribute bytes
-- into per-tile palette numbers (1..4) stored in layer.paletteNumbers[idx].
-- idx is 0-based: idx = row * cols + col (row/col also 0-based).
function M.extractPaletteNumbersFromAttributes(win, layer, cols, rows)
  layer.paletteNumbers = layer.paletteNumbers or {}

  local attrBytes = win.nametableAttrBytes or {}
  if #attrBytes == 0 then
    DebugController.log("info", "NTM", "extractPaletteNumbersFromAttributes: no attr bytes for %s", win.title or "(no title)")
    return
  end

  -- Debug header
  DebugController.log("info", "NTM", "=== extractPaletteNumbersFromAttributes ===")
  DebugController.log("info", "NTM", "  win.title: %s", win.title or "(no title)")
  DebugController.log("info", "NTM", "  layer.name: %s", layer.name or "(no name)")
  DebugController.log("info", "NTM", "  cols, rows: %d, %d", cols, rows)
  DebugController.log("info", "NTM", "  attr byte count: %d", #attrBytes)

  -- NES: attributes stored as an 8x8 table (for a 32x30 nametable).
  -- Each attribute byte covers a 4x4 tile area, split into 4 quadrants
  -- (2x2 tiles each), each quadrant picking a palette 0..3.
  local attrCols, attrRows = attributeGridDimensions(cols, rows, attrBytes)

  for attrIndex = 1, #attrBytes do
    local attrByte = attrBytes[attrIndex] or 0

    -- Position of this attribute byte in the 8x8 attr grid
    local z       = attrIndex - 1              -- 0-based
    local attrCol = (z % attrCols)            -- 0-based
    local attrRow = math.floor(z / attrCols)  -- 0-based

    -- Decode 4 quadrant palette indices (0..3) from the attribute byte
    local topLeft     =  attrByte        % 4
    local topRight    = math.floor((attrByte % 16)  / 4)   -- bits 2..3
    local bottomLeft  = math.floor((attrByte % 64)  / 16)  -- bits 4..5
    local bottomRight = math.floor( attrByte        / 64)  -- bits 6..7

    -- Convert to palette numbers (1..4) to match your paletteData.items[1..4]
    local palTL = topLeft     + 1
    local palTR = topRight    + 1
    local palBL = bottomLeft  + 1
    local palBR = bottomRight + 1

    -- Base tile coords (top-left of the 4x4 area this attribute covers)
    local baseCol = attrCol * 4
    local baseRow = attrRow * 4

    -- Helper to assign a 2x2 block, clamped to cols/rows
    local function assign2x2(startCol, startRow, palNum)
      for qRow = 0, 1 do
        for qCol = 0, 1 do
          local tileCol = startCol + qCol
          local tileRow = startRow + qRow
          if tileCol < cols and tileRow < rows then
            local idx = tileRow * cols + tileCol   -- 0-based linear index
            layer.paletteNumbers[idx] = palNum
          end
        end
      end
    end

    -- Top-left quadrant (2x2 tiles)
    assign2x2(baseCol,     baseRow,     palTL)
    -- Top-right quadrant
    assign2x2(baseCol + 2, baseRow,     palTR)
    -- Bottom-left quadrant
    assign2x2(baseCol,     baseRow + 2, palBL)
    -- Bottom-right quadrant
    assign2x2(baseCol + 2, baseRow + 2, palBR)
  end

  -- Sample a few indices for debugging
  local testIndices = { 0, 1, cols, cols + 1, cols * 4 + 4 }
  for _, idx in ipairs(testIndices) do
    local v = layer.paletteNumbers[idx]
    if v ~= nil then
      DebugController.log("info", "NTM", "  paletteNumbers[%d] = %d", idx, v)
    end
  end

  DebugController.log("info", "NTM", "=== end extractPaletteNumbersFromAttributes ===")
end

----------------------------------------------------------------------
-- Palette number assignment
----------------------------------------------------------------------

--- Set palette number for a tile at (col, row) on a layer.
--  For PPU frame windows: updates nametableAttrBytes and all 4 tiles in the 2x2 quadrant.
--  For regular tile layers: updates layer.paletteNumbers[idx].
--
--  win        : window object
--  layer      : layer table
--  col, row   : tile coordinates (0-based)
--  paletteNum : palette number (1-4)
--
--  Returns: true on success, false on failure
function M.setPaletteNumberForTile(win, layer, col, row, paletteNum)
  if not (win and layer) then return false end
  if not (col and row) then return false end
  if not paletteNum or paletteNum < 1 or paletteNum > 4 then return false end
  
  local cols = win.cols or 32
  local rows = win.rows or 30
  
  -- Validate coordinates
  if col < 0 or col >= cols or row < 0 or row >= rows then return false end
  
  -- For PPU frame windows, update attribute bytes
  if WindowCaps.isPpuFrame(win) and win.nametableAttrBytes then
    return M._setPaletteNumberForPPUFrame(win, layer, col, row, paletteNum, cols, rows)
  end

  -- Sketch Reflect: same NES attribute byte rules on nametableAttrBytes.
  if WindowCaps.isSketchReflectNametable(win) then
    local SketchPalette = require("controllers.game_art.sketch_canvas_palette_controller")
    SketchPalette.ensureAttrBytes(win)
    return M._setPaletteNumberForPPUFrame(win, layer, col, row, paletteNum, cols, rows)
  end
  
  -- For regular tile layers, just update paletteNumbers array
  layer.paletteNumbers = layer.paletteNumbers or {}
  local idx = row * cols + col  -- 0-based linear index
  layer.paletteNumbers[idx] = paletteNum
  return true
end

--- After `beginNametableRomBatch` / `endNametableRomBatch`, recompute per-tile palettes and refresh the nametable cache.
function M.syncPpuFrameLayerAfterPaletteBatch(win, layer, layerIndex)
  if not (win and layer and WindowCaps.isPpuFrame(win)) then
    return
  end
  local cols = win.cols or 32
  local rows = win.rows or 30
  M.extractPaletteNumbersFromAttributes(win, layer, cols, rows)
  if win.invalidateNametableLayerCanvas and layerIndex then
    win:invalidateNametableLayerCanvas(layerIndex)
  end
  if win.syncNametableLayerMetadata then
    win:syncNametableLayerMetadata()
  end
end

--- Set palette number for PPU frame window tile, updating attribute bytes.
--  This affects all 4 tiles in the 2x2 quadrant that share the same attribute byte.
--  Internal function (called by setPaletteNumberForTile).
function M._setPaletteNumberForPPUFrame(win, layer, col, row, paletteNum, cols, rows)
  local attrBytes = win.nametableAttrBytes
  if not attrBytes or #attrBytes == 0 then return false end
  
  -- Each attribute byte covers a 4x4 tile area
  local attrCols, attrRows = attributeGridDimensions(cols, rows, attrBytes)
  
  -- Which attribute byte covers this tile?
  local attrCol = math.floor(col / 4)
  local attrRow = math.floor(row / 4)
  
  if attrCol < 0 or attrCol >= attrCols or attrRow < 0 or attrRow >= attrRows then
    return false
  end
  
  local attrIndex = attrRow * attrCols + attrCol + 1  -- 1-based index
  if attrIndex < 1 or attrIndex > #attrBytes then return false end
  
  local attrByte = attrBytes[attrIndex] or 0
  
  -- Determine which quadrant of the 4x4 area this tile is in
  local localCol = col % 4  -- 0-3
  local localRow = row % 4  -- 0-3
  
  -- Convert palette number (1-4) to palette index (0-3)
  local palIndex = paletteNum - 1
  
  -- Update the appropriate bits in the attribute byte
  local topLeft     = attrByte % 4
  local topRight    = math.floor((attrByte % 16) / 4)
  local bottomLeft  = math.floor((attrByte % 64) / 16)
  local bottomRight = math.floor(attrByte / 64)
  
  if localRow < 2 then
    -- Top half
    if localCol < 2 then
      topLeft = palIndex  -- bits 0-1
    else
      topRight = palIndex  -- bits 2-3
    end
  else
    -- Bottom half
    if localCol < 2 then
      bottomLeft = palIndex  -- bits 4-5
    else
      bottomRight = palIndex  -- bits 6-7
    end
  end
  
  -- Reconstruct attribute byte from quadrants
  local newAttrByte = topLeft + (topRight * 4) + (bottomLeft * 16) + (bottomRight * 64)
  attrBytes[attrIndex] = newAttrByte
  
  -- Ensure attribute bytes array maintains correct size and all elements are initialized
  -- NES standard: attribute table is always 8x8 = 64 bytes for 32-column nametables
  -- Even if nametable has fewer rows (e.g., 30 rows), we still need 64 attribute bytes
  local expectedSize = math.min(64, attrCols * 8)  -- Cap at 64 bytes (NES standard)
  for i = 1, expectedSize do
    if attrBytes[i] == nil then
      attrBytes[i] = 0x00
    end
  end
  
  -- Safety: Ensure array doesn't exceed 64 bytes
  if #attrBytes > 64 then
    local originalSize = #attrBytes
    local trimmed = {}
    for i = 1, 64 do
      trimmed[i] = attrBytes[i] or 0x00
    end
    win.nametableAttrBytes = trimmed
    DebugController.log("warning", "NTM", "Truncated nametableAttrBytes to 64 bytes during palette update (was %d)", originalSize)
  end
  
  -- Heavy work (extract → canvas → ROM compress) once per user batch via
  -- beginNametableRomBatch / endNametableRomBatch + syncPpuFrameLayerAfterPaletteBatch.
  if (win._nametableRomBatchDepth or 0) <= 0 then
    -- Sync paletteNumbers from updated attribute bytes
    M.extractPaletteNumbersFromAttributes(win, layer, cols, rows)

    if win.invalidateNametableLayerCanvas and win.getActiveLayerIndex then
      local li = win:getActiveLayerIndex() or win.activeLayer or 1
      local baseCol = attrCol * 4
      local baseRow = attrRow * 4
      local qCol = (localCol < 2) and 0 or 2
      local qRow = (localRow < 2) and 0 or 2
      for dy = 0, 1 do
        for dx = 0, 1 do
          local c = baseCol + qCol + dx
          local r = baseRow + qRow + dy
          if c >= 0 and c < cols and r >= 0 and r < rows then
            win:invalidateNametableLayerCanvas(li, c, r)
          end
        end
      end
    end

    if win.updateCompressedBytesInROM then
      local ok, err = win:updateCompressedBytesInROM()
      if not ok then
        DebugController.log("warning", "NTM", "Failed to update ROM after palette assignment: %s", tostring(err))
      end
    end

    if win.syncNametableLayerMetadata then
      win:syncNametableLayerMetadata()
    end
  end

  -- Note: We no longer store paletteAssignments.
  -- User-defined attribute bytes are saved as userDefinedAttrs hex string in snapshotNametableLayer.
  
  return true
end

----------------------------------------------------------------------
-- Multi-window sync: same compressed nametable range in ROM
----------------------------------------------------------------------

local function collectPpuFrameWindows(sourceWin, opts)
  local out = {}
  local seen = {}

  local function add(win)
    if not win or seen[win] then
      return
    end
    seen[win] = true
    out[#out + 1] = win
  end

  opts = opts or {}
  if type(opts.windows) == "table" then
    for _, win in ipairs(opts.windows) do
      add(win)
    end
  else
    local ctx = rawget(_G, "ctx")
    local app = ctx and ctx.app or nil
    local wm = opts.wm
      or (sourceWin and sourceWin._wm)
      or (app and app.wm)
      or nil
    if wm and wm.getWindows then
      for _, win in ipairs(wm:getWindows() or {}) do
        add(win)
      end
    end
  end

  if #out == 0 then
    add(sourceWin)
  end

  local filtered = {}
  for _, win in ipairs(out) do
    if WindowCaps.isPpuFrame(win) and not win._closed then
      filtered[#filtered + 1] = win
    end
  end
  return filtered
end

local function findPeerNametableLayer(peer, startAddr, endAddr)
  for _, L in ipairs(peer.layers or {}) do
    if L
      and L.kind == "tile"
      and L._runtimePatternTableRefLayer ~= true
      and type(L.nametableStartAddr) == "number"
      and type(L.nametableEndAddr) == "number"
      and L.nametableStartAddr == startAddr
      and L.nametableEndAddr == endAddr
    then
      return L
    end
  end
  return nil
end

local function rebuildTileSwapsFromOriginals(win)
  local origTbl = win._originalNametableBytes
  if type(origTbl) ~= "table" or #origTbl == 0 then
    return
  end
  win._tileSwaps = {}
  for i = 1, #(win.nametableBytes or {}) do
    local orig = origTbl[i]
    local cur = win.nametableBytes[i]
    if orig ~= nil and cur ~= orig then
      win._tileSwaps[i] = cur
    end
  end
end

--- Give peer windows of this nametable the same replacement list, and drop their
--- stale overlay bases so the next refresh paints the new positions on the synced bytes.
function M.copyOnTheFlyListToPeerNametables(sourceWin, sourceLayer)
  if not (sourceWin and sourceLayer and sourceLayer.kind == "tile") then
    return 0
  end
  local startAddr = sourceLayer.nametableStartAddr
  local endAddr = sourceLayer.nametableEndAddr
  if type(startAddr) ~= "number" or type(endAddr) ~= "number" then
    return 0
  end
  local list = TableUtils.deepcopy(M.normalizeOnTheFlyReplacements(sourceLayer.onTheFlyReplacements))
  local copied = 0
  for _, peer in ipairs(collectPpuFrameWindows(sourceWin)) do
    if peer ~= sourceWin then
      local peerLayer = findPeerNametableLayer(peer, startAddr, endAddr)
      if peerLayer then
        peerLayer.onTheFlyReplacements = TableUtils.deepcopy(list)
        peerLayer._onTheFlyReplacementByIdx = nil
        peer._onTheFlyBaseByIdx = nil
        copied = copied + 1
      end
    end
  end
  return copied
end

--- After sourceWin writes compressed nametable bytes to ROM, push the same
--- uncompressed nametable + attribute state (and romRaw) into every other
--- PPU frame window that references the same nametableStartAddr/nametableEndAddr.
---
--- This mirrors SpriteTransformController.syncSharedOAMSpriteState: one edit
--- path updates ROM once; peers receive a byte-level snapshot so every UI
--- entry point stays covered without duplicating tool logic.
---
--- Returns the number of peer windows updated (excluding sourceWin).
function M.syncPeerPpuFrameNametableWindows(sourceWin, sourceLayer, opts)
  if not WindowCaps.isPpuFrame(sourceWin) then
    return 0
  end
  if not (sourceLayer and sourceLayer.kind == "tile") then
    return 0
  end
  if sourceLayer._runtimePatternTableRefLayer == true then
    return 0
  end
  local startAddr = sourceLayer.nametableStartAddr
  local endAddr = sourceLayer.nametableEndAddr
  if type(startAddr) ~= "number" or type(endAddr) ~= "number" then
    return 0
  end

  opts = opts or {}
  local srcNt = M.copyNametableBytesWithoutOnTheFly(sourceWin)
  local srcAt = sourceWin.nametableAttrBytes or {}
  if #srcNt == 0 then
    return 0
  end

  local ctx = rawget(_G, "ctx")
  local app = ctx and ctx.app or nil
  local tilesPool = opts.tilesPool
  if tilesPool == nil and app and app.appEditState then
    tilesPool = app.appEditState.tilesPool
  end

  local updated = 0
  for _, peer in ipairs(collectPpuFrameWindows(sourceWin, opts)) do
    if peer ~= sourceWin then
      local peerLayer = findPeerNametableLayer(peer, startAddr, endAddr)
      if peerLayer then
        if (peerLayer.codec or "konami") ~= (sourceLayer.codec or "konami") then
          DebugController.log(
            "warning",
            "NTM",
            "Nametable peer sync: codec mismatch on window '%s' (peer=%s source=%s); still copying bytes/ROM",
            tostring(peer.title or ""),
            tostring(peerLayer.codec or "konami"),
            tostring(sourceLayer.codec or "konami")
          )
        end

        if #srcNt ~= #(peer.nametableBytes or {}) then
          DebugController.log(
            "warning",
            "NTM",
            "Nametable peer sync: nametable length mismatch (%d vs %d), skip peer '%s'",
            #srcNt,
            #(peer.nametableBytes or {}),
            tostring(peer.title or "")
          )
        else
          peer.nametableBytes = peer.nametableBytes or {}
          for i = 1, #srcNt do
            peer.nametableBytes[i] = srcNt[i]
          end

          -- Attribute tables should match, but a length mismatch must not block
          -- nametable byte sync (tile swaps / rearrangements). Copy what we can.
          local peerAt = peer.nametableAttrBytes or {}
          if #srcAt ~= #peerAt then
            DebugController.log(
              "warning",
              "NTM",
              "Nametable peer sync: attribute length mismatch (%d vs %d) on '%s'; syncing nametable bytes and adopting source attrs",
              #srcAt,
              #peerAt,
              tostring(peer.title or "")
            )
            peer.nametableAttrBytes = {}
            for i = 1, #srcAt do
              peer.nametableAttrBytes[i] = srcAt[i]
            end
          else
            peer.nametableAttrBytes = peer.nametableAttrBytes or {}
            for i = 1, #srcAt do
              peer.nametableAttrBytes[i] = srcAt[i]
            end
          end

          peer.romRaw = sourceWin.romRaw
          if type(sourceWin._nametableCompressedSize) == "number" then
            peer._nametableCompressedSize = sourceWin._nametableCompressedSize
          end
          if type(sourceWin._nametableOriginalSize) == "number" then
            peer._nametableOriginalSize = sourceWin._nametableOriginalSize
          end
          if type(sourceWin.originalTotalByteNumber) == "number" then
            peer.originalTotalByteNumber = sourceWin.originalTotalByteNumber
          end

          rebuildTileSwapsFromOriginals(peer)

          if type(sourceWin._romDecodedNametableAttrBytes) == "table" then
            peer._romDecodedNametableAttrBytes = copyBytes(sourceWin._romDecodedNametableAttrBytes)
          end
          -- Prefer the source layer's explicit overlay string (undo/restore paths
          -- set it before sync). Otherwise only stamp when we know ROM baseline.
          if type(sourceLayer.userDefinedAttrs) == "string" and #sourceLayer.userDefinedAttrs >= 128 then
            peerLayer.userDefinedAttrs = sourceLayer.userDefinedAttrs
          else
            local attrsHex = attrsToHexString(peer.nametableAttrBytes)
            local romHex = attrsToHexString(peer._romDecodedNametableAttrBytes or sourceWin._romDecodedNametableAttrBytes)
            if attrsHex and romHex and attrsHex ~= romHex then
              peerLayer.userDefinedAttrs = attrsHex
            else
              peerLayer.userDefinedAttrs = nil
            end
          end

          local peerLi = findLayerIndex(peer, peerLayer) or 1
          if peer.refreshNametableVisuals then
            peer:refreshNametableVisuals(tilesPool, peerLi)
          else
            M.extractPaletteNumbersFromAttributes(peer, peerLayer, peer.cols or 32, peer.rows or 30)
          end

          if peer.syncNametableLayerMetadata then
            peer:syncNametableLayerMetadata()
          end

          updated = updated + 1
        end
      end
    end
  end

  return updated
end

return M
