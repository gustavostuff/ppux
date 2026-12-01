local M = {}

local function clampByte(v)
  local n = math.floor(tonumber(v) or 0)
  if n < 0 then return 0 end
  if n > 255 then return 255 end
  return n
end

local function clampBank(v)
  local n = math.floor(tonumber(v) or 1)
  if n < 1 then return 1 end
  return n
end

local function clampPage(v)
  local n = math.floor(tonumber(v) or 1)
  if n < 1 then return 1 end
  if n > 2 then return 2 end
  return n
end

--- CHR index within one 8KiB bank: page-1 tiles 0..255, page-2 tiles 256..511.
local function clampChrTileIndex511(v)
  local n = math.floor(tonumber(v) or 0)
  if n < 0 then return 0 end
  if n > 511 then return 511 end
  return n
end

local function chrTileIndexToPageByte(ti)
  ti = clampChrTileIndex511(ti)
  local page = (ti >= 256) and 2 or 1
  local tileByte = ti % 256
  return page, tileByte
end

local function readGlobalChrFromTo(r)
  if type(r) ~= "table" then
    return nil, nil
  end
  local from = r.from
  local to = r.to
  if from == nil and r.start ~= nil then
    from = r.start
  end
  if to == nil and r["end"] ~= nil then
    to = r["end"]
  end
  if from == nil or to == nil then
    return nil, nil
  end
  from = math.floor(tonumber(from) or -1)
  to = math.floor(tonumber(to) or -1)
  if from < 0 or from > 511 or to < 0 or to > 511 or to < from then
    return nil, nil
  end
  return from, to
end

--- Global CHR bounds for one pattern-table range row: either raw `from`/`to` as 0..511 (no `page`),
--- or legacy rows with `page` 1 or 2 where `from`/`to` are 0..255 indices within that pattern page.
local function readPatternRangeGlobalChrBounds(r)
  if type(r) ~= "table" then
    return nil, nil
  end
  local rawFrom, rawTo = readGlobalChrFromTo(r)
  if rawFrom == nil or rawTo == nil then
    return nil, nil
  end
  local pageRaw = r.page
  if pageRaw == nil then
    return rawFrom, rawTo
  end
  local pn = math.floor(tonumber(pageRaw) or -1)
  if pn == 1 then
    if rawFrom > 255 or rawTo > 255 then
      return nil, nil
    end
    return rawFrom, rawTo
  elseif pn == 2 then
    if rawFrom > 255 or rawTo > 255 then
      return nil, nil
    end
    return rawFrom + 256, rawTo + 256
  end
  return nil, nil
end

local function rangeUsesGlobalChrFromTo(r)
  if type(r) ~= "table" then
    return false
  end
  if type(r.tiles) == "table" and #r.tiles > 0 then
    return false
  end
  local a, b = readPatternRangeGlobalChrBounds(r)
  return a ~= nil and b ~= nil
end

local function buildDefaultMap(fallbackBank, fallbackPage)
  local out = {}
  local bank = clampBank(fallbackBank)
  local page = clampPage(fallbackPage)
  for i = 0, 255 do
    out[i] = {
      bank = bank,
      page = page,
      tileByte = i,
      tileIndex = (page == 2) and (256 + i) or i,
    }
  end
  return out
end

function M.buildMap(patternTable, fallbackBank, fallbackPage)
  if type(patternTable) ~= "table" or type(patternTable.ranges) ~= "table" then
    return buildDefaultMap(fallbackBank, fallbackPage), nil
  end

  local function appendExplicitTilesRange(r, ri, out, nextIdx)
    if type(r.tiles) ~= "table" or #r.tiles == 0 then
      return nil, string.format("patternTable.ranges[%d] has empty tiles list", ri)
    end
    local defaultBank = clampBank(r.bank)
    for j, t in ipairs(r.tiles) do
      if type(t) ~= "table" then
        return nil, string.format("patternTable.ranges[%d].tiles[%d] invalid", ri, j)
      end
      local bank = clampBank(t.bank or defaultBank)
      local page, src
      if t.tileIndex ~= nil or t.startTileIndex ~= nil then
        local ti = t.tileIndex or t.startTileIndex
        page, src = chrTileIndexToPageByte(ti)
      else
        page = clampPage(t.page)
        local rawB = t.byte
        if rawB == nil and t.tileByte ~= nil then
          rawB = t.tileByte
        end
        src = clampByte(rawB)
      end
      if nextIdx > 255 then
        return nil, "patternTable ranges exceed 256 tiles"
      end
      out[nextIdx] = {
        bank = bank,
        page = page,
        tileByte = src,
        tileIndex = (page == 2) and (256 + src) or src,
      }
      nextIdx = nextIdx + 1
    end
    return nextIdx, nil
  end

  local out = {}
  local nextIdx = 0
  for i, r in ipairs(patternTable.ranges) do
    if type(r) == "table" and type(r.tiles) == "table" and #r.tiles > 0 then
      local nxt, terr = appendExplicitTilesRange(r, i, out, nextIdx)
      if terr ~= nil then
        return nil, terr
      end
      nextIdx = nxt
    elseif rangeUsesGlobalChrFromTo(r) then
      local fromTI, toTI = readPatternRangeGlobalChrBounds(r)
      if fromTI == nil then
        return nil, string.format("patternTable.ranges[%d] has invalid global from/to (0..511)", i)
      end
      local bank = clampBank(r.bank)
      if bank < 1 then
        return nil, string.format("patternTable.ranges[%d] is missing bank", i)
      end
      for ti = fromTI, toTI do
        if nextIdx > 255 then
          return nil, "patternTable ranges exceed 256 tiles"
        end
        local page, src = chrTileIndexToPageByte(ti)
        out[nextIdx] = {
          bank = bank,
          page = page,
          tileByte = src,
          tileIndex = ti,
        }
        nextIdx = nextIdx + 1
      end
    else
      return nil, string.format(
        "patternTable.ranges[%d] must use explicit `tiles` or contiguous `{ bank, from, to }` (CHR 0..511, no page on row)",
        i
      )
    end
  end

  if nextIdx ~= 256 then
    return nil, string.format("patternTable ranges must add up to 256 tiles (got %d)", nextIdx)
  end

  return out, nil
end

--- Drop a layer's cached pattern map (call when patternTable contents change in-place).
function M.invalidateMapCache(layer)
  if type(layer) == "table" then
    layer._ppuxPatternMapCache = nil
  end
end

--- Cached buildMap for a layer. Cache key is patternTable object identity + fallbacks.
function M.getMapForLayer(layer, fallbackBank, fallbackPage)
  fallbackBank = clampBank(fallbackBank)
  fallbackPage = clampPage(fallbackPage)
  local patternTable = layer and layer.patternTable or nil
  local cached = layer and layer._ppuxPatternMapCache or nil
  if cached
    and cached.patternTable == patternTable
    and cached.fallbackBank == fallbackBank
    and cached.fallbackPage == fallbackPage
  then
    return cached.map, cached.err
  end

  local map, err = M.buildMap(patternTable, fallbackBank, fallbackPage)
  if type(layer) == "table" then
    layer._ppuxPatternMapCache = {
      patternTable = patternTable,
      fallbackBank = fallbackBank,
      fallbackPage = fallbackPage,
      map = map,
      err = err,
    }
  end
  return map, err
end

function M.resolveTileFromMap(tilesPool, map, logicalIndex)
  if not tilesPool then
    return nil, "missing_tiles_pool"
  end
  if type(map) ~= "table" then
    return nil, "missing_map"
  end

  local idx = clampByte(logicalIndex)
  local entry = map[idx]
  if not entry then
    return nil, "pattern_table_index_out_of_range"
  end
  local bank = tilesPool[entry.bank]
  if not bank then
    return nil, string.format("missing_bank_%d", entry.bank)
  end
  return bank[entry.tileIndex], nil
end

function M.resolveTile(tilesPool, layer, logicalIndex, fallbackBank, fallbackPage)
  local map, err = M.getMapForLayer(layer, fallbackBank, fallbackPage)
  if not map then
    return nil, err
  end
  return M.resolveTileFromMap(tilesPool, map, logicalIndex)
end

function M.logicalIndexForTileRef(layer, tileRef, fallbackBank, fallbackPage)
  if type(tileRef) ~= "table" or type(tileRef.index) ~= "number" then
    return nil, "invalid_tile_ref"
  end
  local map, err = M.getMapForLayer(layer, fallbackBank, fallbackPage)
  if not map then
    return nil, err
  end

  local bank = clampBank(tileRef._bankIndex or fallbackBank)
  local tileIndex = math.floor(tonumber(tileRef.index) or 0)
  local page = (tileIndex >= 256) and 2 or 1
  local tileByte = clampByte(tileIndex % 256)

  for logicalIndex = 0, 255 do
    local entry = map[logicalIndex]
    if entry and entry.bank == bank then
      local sameChr = entry.tileIndex == tileIndex
      if not sameChr and entry.tileIndex == nil then
        sameChr = entry.page == page and entry.tileByte == tileByte
      end
      if sameChr then
        return logicalIndex, nil
      end
    end
  end

  return nil, "tile_not_mapped_in_pattern_table"
end

--- Layout / persistence validation: require an explicit `ranges` list that maps exactly 256 indices.
--- Do **not** treat nil or `{ ranges = nil }` as valid - `buildMap` would silently fall back to bank 1
--- for every tile and would mask linked-only nametable layers until after `resolveLinkedPatternTableLayers`.
function M.validate(patternTable)
  if type(patternTable) ~= "table" then
    return false, "pattern_table_missing"
  end
  if type(patternTable.ranges) ~= "table" then
    return false, "pattern_table_missing_ranges"
  end
  local _, err = M.buildMap(patternTable, 1, 1)
  if err then
    return false, err
  end
  return true, nil
end

--- Compact layout rows: `{ bank, from, to }` with CHR indices 0..511, optionally legacy `page` 1/2
--- (page-local 0..255 interpreted as global CHR as in `readPatternRangeGlobalChrBounds`).
function M.isGlobalChrFromToRange(r)
  return rangeUsesGlobalChrFromTo(r)
end

--- @return fromChr, toChr or nil, nil
function M.globalChrFromToBounds(r)
  if not rangeUsesGlobalChrFromTo(r) then
    return nil, nil
  end
  return readPatternRangeGlobalChrBounds(r)
end

return M
