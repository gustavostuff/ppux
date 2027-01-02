-- sprite_hydration_controller.lua
-- Sprite layer hydration and project snapshot/reapply helpers.

local chr = require("chr")
local Tile = require("ui.windows_system.tile_item")
local TableUtils = require("utils.table_utils")
local PatternTableMapping = require("utils.pattern_table_mapping")
local OamDisplacement = require("controllers.sprite.oam_displacement")

local M = {}

local function resolve8x16Pair(tileIndex, tileBelow)
  local topIndex = tonumber(tileIndex)
  if type(topIndex) ~= "number" then return nil, nil end
  topIndex = math.floor(topIndex)

  local belowIndex = tonumber(tileBelow)
  if type(belowIndex) == "number" then
    belowIndex = math.floor(belowIndex)
    if belowIndex ~= topIndex then
      return topIndex, belowIndex
    end
  end

  -- NES 8x16 sprite selection uses bit 0 to select the pattern table.
  -- The top tile index is always even, with the bottom tile at +1.
  topIndex = topIndex - (topIndex % 2)
  return topIndex, topIndex + 1
end

-- NES 8x16 OAM uses an even logical pattern index (0–255) with the bottom half at +1.
local function resolve8x16PairLogical(tileIndex, tileBelow)
  local topIdx = tonumber(tileIndex)
  if type(topIdx) ~= "number" then
    return nil, nil
  end
  topIdx = math.floor(topIdx % 256)
  if topIdx < 0 then topIdx = topIdx + 256 end

  local belowIdx = tonumber(tileBelow)
  if type(belowIdx) == "number" then
    belowIdx = math.floor(belowIdx % 256)
    if belowIdx < 0 then belowIdx = belowIdx + 256 end
    -- Duplicate / useless bottom index (often stale after switching to pattern-table OAM sprites):
    -- would map both halves to the same logical slot and repeat the top CHR.
    if belowIdx ~= topIdx then
      return topIdx, belowIdx
    end
  end

  local evenTop = topIdx - (topIdx % 2)
  local botLogical = evenTop + 1
  if botLogical > 255 then
    botLogical = 255
  end
  return evenTop, botLogical
end

local function getAppEditStateHint(overrideState)
  if overrideState then return overrideState end
  local ctx = rawget(_G, "ctx")
  local app = ctx and ctx.app or nil
  return app and app.appEditState or nil
end

local function normalizeBankOverride(value)
  local n = tonumber(value)
  if type(n) ~= "number" then
    return nil
  end
  n = math.floor(n)
  if n < 1 then
    return nil
  end
  return n
end

local function normalizePageOverride(value)
  local n = tonumber(value)
  if n == 2 then
    return 2
  end
  if n == 1 then
    return 1
  end
  return nil
end

local function logicalPatternIndex(tileIndex)
  local lg = tonumber(tileIndex) or 0
  lg = math.floor(lg % 256)
  if lg < 0 then
    lg = lg + 256
  end
  return lg
end

-- Page One starts at CHR 0, page Two at CHR 256. Legacy overrides without a page
-- keep the pattern-table half currently mapped for this logical index.
local function chrIndexForBankOverride(layer, logicalIndex, pageOverride)
  local logical = logicalPatternIndex(logicalIndex)
  local page = normalizePageOverride(pageOverride)
  if not page then
    page = 1
    if layer and PatternTableMapping.validate(layer.patternTable) then
      local map = PatternTableMapping.getMapForLayer(layer)
      local entry = map and map[logical]
      if entry then
        if type(entry.tileIndex) == "number" then
          page = (entry.tileIndex >= 256) and 2 or 1
        elseif type(entry.page) == "number" then
          page = (entry.page >= 2) and 2 or 1
        end
      end
    end
  end
  return ((page - 1) * 256) + logical
end

local function resolveTileRef(tilesPool, appEditState, bankIndex, tileIndex)
  if type(bankIndex) ~= "number" or type(tileIndex) ~= "number" then
    return nil
  end

  tilesPool[bankIndex] = tilesPool[bankIndex] or {}
  local bankPool = tilesPool[bankIndex]
  if bankPool[tileIndex] then
    return bankPool[tileIndex]
  end

  local state = getAppEditStateHint(appEditState)
  local bankBytes = state and state.chrBanksBytes and state.chrBanksBytes[bankIndex] or nil
  if not bankBytes then
    return nil
  end

  local created = Tile.fromCHR(bankBytes, tileIndex)
  created._bankBytesRef = bankBytes
  created._bankIndex = bankIndex
  bankPool[tileIndex] = created
  return created
end

-- Resolve tile refs: CHR/bank path uses tilesPool[bank][tileIndex] only when ROM OAM sprites have no
-- valid layer pattern map (legacy). Normal OAM + pattern-table layers: ROM byte 2 is the logical
-- pattern-table index (same 256-slot ordering as populateTileLayerItemsFromPatternTable).
function M.ensureTileRefsForSpriteItem(item, layerMode, tilesPool, appEditState, layer)
  if not (item and tilesPool) then
    return
  end

  local previewBank = normalizeBankOverride(item._bankOverridePreview)
  local bankOverride = previewBank or normalizeBankOverride(item.bankOverride)
  local pageOverride = previewBank
    and normalizePageOverride(item._pageOverridePreview)
    or normalizePageOverride(item.pageOverride)
  local usePatternTable = type(item.startAddr) == "number"
      and layer ~= nil
      and PatternTableMapping.validate(layer.patternTable)

  if bankOverride then
    if usePatternTable or pageOverride then
      if layerMode == "8x16" then
        local pairBelow =
          (type(item.startAddr) ~= "number") and item.tileBelow or nil
        local topLogical, botLogical = resolve8x16PairLogical(item.tile, pairBelow)
        if topLogical == nil then
          item.topRef = nil
          item.botRef = nil
          return
        end
        item.tile = topLogical
        item.tileBelow = botLogical
        item.topRef = resolveTileRef(
          tilesPool,
          appEditState,
          bankOverride,
          chrIndexForBankOverride(layer, topLogical, pageOverride)
        )
        item.botRef = resolveTileRef(
          tilesPool,
          appEditState,
          bankOverride,
          chrIndexForBankOverride(layer, botLogical, pageOverride)
        )
      else
        local lg = logicalPatternIndex(item.tile)
        item.tile = lg
        item.tileBelow = nil
        item.topRef = resolveTileRef(
          tilesPool,
          appEditState,
          bankOverride,
          chrIndexForBankOverride(layer, lg, pageOverride)
        )
        item.botRef = nil
      end
      return
    end

    local bank = bankOverride
    local tile = item.tile
    if type(tile) ~= "number" then
      return
    end
    if layerMode == "8x16" then
      local topIndex, belowIndex = resolve8x16Pair(tile, item.tileBelow)
      if topIndex == nil then
        item.topRef = nil
        item.botRef = nil
        return
      end
      item.tile = topIndex
      item.tileBelow = belowIndex
      item.topRef = resolveTileRef(tilesPool, appEditState, bank, topIndex)
      item.botRef = resolveTileRef(tilesPool, appEditState, bank, belowIndex)
    else
      item.topRef = resolveTileRef(tilesPool, appEditState, bank, tile)
      item.botRef = nil
    end
    return
  end

  if usePatternTable then
    if layerMode == "8x16" then
      local pairBelow =
        (type(item.startAddr) ~= "number") and item.tileBelow or nil
      local topLogical, botLogical = resolve8x16PairLogical(item.tile, pairBelow)
      if topLogical == nil then
        item.topRef = nil
        item.botRef = nil
        return
      end
      item.tile = topLogical
      item.tileBelow = botLogical
      item.topRef = select(1, PatternTableMapping.resolveTile(tilesPool, layer, topLogical))
      item.botRef = select(1, PatternTableMapping.resolveTile(tilesPool, layer, botLogical))
    else
      local lg = tonumber(item.tile) or 0
      lg = math.floor(lg % 256)
      if lg < 0 then lg = lg + 256 end
      item.tile = lg
      item.tileBelow = nil
      item.topRef = select(1, PatternTableMapping.resolveTile(tilesPool, layer, lg))
      item.botRef = nil
    end
    return
  end

  if not (item.bank and item.tile) then
    return
  end

  if layerMode == "8x16" then
    local topIndex, belowIndex = resolve8x16Pair(item.tile, item.tileBelow)
    if topIndex == nil then
      item.topRef = nil
      item.botRef = nil
      return
    end
    item.tile = topIndex
    item.tileBelow = belowIndex
    item.topRef = resolveTileRef(tilesPool, appEditState, item.bank, topIndex)
    item.botRef = resolveTileRef(tilesPool, appEditState, item.bank, belowIndex)
  else
    item.topRef = resolveTileRef(tilesPool, appEditState, item.bank, item.tile)
    item.botRef = nil
  end
end

function M.hydrateSpriteLayer(layer, opts)
  if not layer or layer.kind ~= "sprite" then return end
  opts = opts or {}
  local romRaw = opts.romRaw or ""
  local tilesPool = opts.tilesPool
  local keepWorld = opts.keepWorld

  local items = layer.items or {}
  local mode = layer.mode or "8x8"
  local onlySprites = opts.onlySprites
  if onlySprites then
    local filtered = {}
    for _, s in ipairs(items) do
      if onlySprites[s] then
        filtered[#filtered + 1] = s
      end
    end
    items = filtered
  end

  for _, s in ipairs(items) do
    if type(s.startAddr) == "number" then
      if s._mirrorXOverrideSet == nil then
        s._mirrorXOverrideSet = false
      end
      if s._mirrorYOverrideSet == nil then
        s._mirrorYOverrideSet = false
      end
      if s._paletteNumberOverrideSet == nil then
        s._paletteNumberOverrideSet = false
      end
      if s._behindBackgroundOverrideSet == nil then
        s._behindBackgroundOverrideSet = false
      end

      local bytes = chr.readBytesFromRange(romRaw, s.startAddr, s.startAddr + 3)
      if bytes and #bytes >= 4 then
        local baseY = bytes[1] or 0
        local baseTile = bytes[2] or 0
        local attr = bytes[3] or 0
        local baseX = bytes[4] or 0

        local palNumFromAttr = (attr % 4) + 1
        local palNumFromLayout = s.paletteNumber
        local palNum = palNumFromAttr
        -- Explicit project palette overrides win over ROM attr (like mirrors).
        -- Legacy layouts that stored a paletteNumber differing from attr also count.
        if s._paletteNumberOverrideSet == true and type(palNumFromLayout) == "number" then
          palNum = palNumFromLayout
        elseif type(palNumFromLayout) == "number" and palNumFromLayout ~= palNumFromAttr then
          palNum = palNumFromLayout
          s._paletteNumberOverrideSet = true
        else
          s._paletteNumberOverrideSet = false
        end
        local mirrorXFromAttr = (math.floor(attr / 64) % 2) == 1
        local mirrorYFromAttr = (math.floor(attr / 128) % 2) == 1
        local mirrorX = mirrorXFromAttr
        local mirrorY = mirrorYFromAttr

        -- For OAM-backed sprites, explicit project mirror flags (true or false)
        -- are authoritative UI overrides when present; otherwise we reflect ROM.
        if s._mirrorXOverrideSet == true and s.mirrorX ~= nil then
          mirrorX = (s.mirrorX == true)
        end
        if s._mirrorYOverrideSet == true and s.mirrorY ~= nil then
          mirrorY = (s.mirrorY == true)
        end
        local behindFromAttr = (math.floor(attr / 32) % 2) == 1
        local behind = behindFromAttr
        if s._behindBackgroundOverrideSet == true and s.behindBackground ~= nil then
          behind = (s.behindBackground == true)
        end

        -- baseX/Y are the original ROM bytes. Save bakes base+dx into romRaw, and the
        -- project file stores only dx. Adopting the baked bytes as a new base and then
        -- adding dx again throws every moved sprite (OAM windows and PPU frames) off
        -- by its own displacement. Keep an existing base unless the caller is
        -- explicitly re-reading OAM (Revert). Sprites with no base yet still take it
        -- from ROM, which is the original file on project load.
        local stickyBase = opts.resetBase ~= true
          and type(s.baseX) == "number"
          and type(s.baseY) == "number"
        if not stickyBase then
          s.baseX = baseX
          s.baseY = baseY
        end
        s.oamTile = baseTile
        local layerPtOk = PatternTableMapping.validate(layer.patternTable)
        if layerPtOk then
          -- Stale `{ bank, tile }` from Lua / old projects must not drive CHR once a sprite layer
          -- pattern map exists — ROM byte 2 selects the mapped tile grid slot.
          s.bank = nil
          s.tile = baseTile
          -- OAM only carries one tile byte; an explicit leftover `tileBelow` from CHR / layout can
          -- duplicate the top logical index in 8x16 + pattern-table mode (both halves resolve same).
          if mode == "8x16" then
            s.tileBelow = nil
          end
        else
          if s.bank == nil then
            s.tile = baseTile
            local db = opts and opts.defaultChrBank
            if type(db) == "number" then
              s.bank = db
            end
          elseif s.tile == nil then
            s.tile = baseTile
          end
        end
        -- Keep attr low bits aligned with the palette row we will draw.
        if s._paletteNumberOverrideSet == true then
          local palBits = (math.floor(palNum) - 1) % 4
          attr = (attr - (attr % 4)) + palBits
        end
        if s._behindBackgroundOverrideSet == true then
          local pow = 32
          local cur = math.floor(attr / pow) % 2
          if behind and cur == 0 then
            attr = attr + pow
          elseif (not behind) and cur == 1 then
            attr = attr - pow
          end
        end
        s.attr = attr
        s.paletteNumber = palNum
        s.mirrorX = mirrorX
        s.mirrorY = mirrorY
        s.behindBackground = behind

        local editBaseX = s.baseX
        local editBaseY = s.baseY
        local dx = s.dx or 0
        local dy = s.dy or 0
        if keepWorld and s.worldX and s.worldY then
          dx = s.worldX - editBaseX
          dy = s.worldY - editBaseY
        end

        s.dx = dx
        s.dy = dy
        s.worldX = editBaseX + dx
        s.worldY = editBaseY + dy
        s.x = s.worldX
        s.y = s.worldY
        OamDisplacement.applyNormalizedDisplacement(s)
      end
    elseif (s.x ~= nil or s.y ~= nil) and not s.startAddr then
      local worldX = s.x or 0
      local worldY = s.y or 0

      s.worldX = worldX
      s.worldY = worldY
      s.baseX = worldX
      s.baseY = worldY
      s.x = worldX
      s.y = worldY
      s.dx = 0
      s.dy = 0
      s.hasMoved = false
    end

    M.ensureTileRefsForSpriteItem(s, mode, tilesPool, opts.appEditState, layer)

    if s.mirrorX == nil then s.mirrorX = false end
    if s.mirrorY == nil then s.mirrorY = false end
    if s.behindBackground == nil then s.behindBackground = false end
  end
end

function M.hydrateWindowSpriteLayers(win, opts)
  if not win or not win.layers then return end
  for _, info in ipairs(win:getSpriteLayers()) do
    M.hydrateSpriteLayer(info.layer, opts)
  end
end

function M.snapshotSpriteLayer(layer, opts)
  if not (layer and layer.kind == "sprite") then return nil end

  local out = {
    name = layer.name,
    kind = "sprite",
    opacity = (layer.opacity ~= nil) and layer.opacity or 1.0,
    mode = layer.mode,
    originX = layer.originX,
    originY = layer.originY,
    items = {},
  }

  for _, s in ipairs(layer.items or {}) do
    if s.removed == true or s._addModalPreview == true then
      goto continue
    end

    local entry
    if s.startAddr then
      -- ROM OAM slots: startAddr, optional editor displacement vs ROM bytes,
      -- and explicit palette/mirror/priority overrides (ROM attr bits otherwise).
      entry = { startAddr = s.startAddr }
      -- Clone needs the in-memory ROM baseline. Project save must not persist it:
      -- reload applies dx to the original ROM, which is what puts sprites back
      -- after a bad in-session bake.
      if opts and opts.includeEditorBases == true then
        if type(s.baseX) == "number" then
          entry.baseX = s.baseX
        end
        if type(s.baseY) == "number" then
          entry.baseY = s.baseY
        end
      end
      if s._paletteNumberOverrideSet == true and s.paletteNumber ~= nil then
        entry.paletteNumber = s.paletteNumber
      end
      local dx = OamDisplacement.normalizeAxisDelta(s.dx or 0)
      local dy = OamDisplacement.normalizeAxisDelta(s.dy or 0)
      if dx ~= 0 then
        entry.dx = dx
      end
      if dy ~= 0 then
        entry.dy = dy
      end
      if s._mirrorXOverrideSet == true then
        entry.mirrorX = (s.mirrorX == true)
      end
      if s._mirrorYOverrideSet == true then
        entry.mirrorY = (s.mirrorY == true)
      end
      if s._behindBackgroundOverrideSet == true then
        entry.behindBackground = (s.behindBackground == true)
      end
      local bankOverride = normalizeBankOverride(s.bankOverride)
      if bankOverride then
        entry.bankOverride = bankOverride
        local pageOverride = normalizePageOverride(s.pageOverride)
        if pageOverride then
          entry.pageOverride = pageOverride
        end
      end
    else
      entry = {
        paletteNumber = s.paletteNumber,
        bank = s.bank,
        tile = s.tile,
        mirrorX = (s.mirrorX ~= nil) and s.mirrorX or nil,
        mirrorY = (s.mirrorY ~= nil) and s.mirrorY or nil,
        x = s.x or s.worldX or 0,
        y = s.y or s.worldY or 0,
      }
      if s._behindBackgroundOverrideSet == true then
        entry.behindBackground = (s.behindBackground == true)
      end
      local bankOverride = normalizeBankOverride(s.bankOverride)
      if bankOverride then
        entry.bankOverride = bankOverride
        local pageOverride = normalizePageOverride(s.pageOverride)
        if pageOverride then
          entry.pageOverride = pageOverride
        end
      end
    end

    table.insert(out.items, entry)
    ::continue::
  end

  local linkedPt =
    type(layer.linkedPatternTableWindowId) == "string" and layer.linkedPatternTableWindowId ~= ""

  if linkedPt then
    out.linkedPatternTableWindowId = layer.linkedPatternTableWindowId
  elseif type(layer.patternTable) == "table" then
    out.patternTable = TableUtils.deepcopy(layer.patternTable)
  end

  return out
end

function M.applySnapshotToSpriteLayer(layer, snapshot, opts)
  if not (layer and snapshot and layer.kind == "sprite" and snapshot.kind == "sprite") then
    return
  end

  layer.originX = snapshot.originX
  layer.originY = snapshot.originY
  layer.mode = snapshot.mode or layer.mode

  if snapshot.paletteData ~= nil then
    local TableUtils = require("utils.table_utils")
    layer.paletteData = TableUtils.deepcopy(snapshot.paletteData)
  end

  if type(snapshot.linkedPatternTableWindowId) == "string" and snapshot.linkedPatternTableWindowId ~= "" then
    layer.linkedPatternTableWindowId = snapshot.linkedPatternTableWindowId
  else
    layer.linkedPatternTableWindowId = nil
  end
  if snapshot.patternTable ~= nil then
    local TableUtils = require("utils.table_utils")
    layer.patternTable = TableUtils.deepcopy(snapshot.patternTable)
  end

  local romRaw = opts and opts.romRaw or ""
  local tilesPool = opts and opts.tilesPool

  local function applyMirrorsFromLayoutEntry(entry, target)
    if entry.mirrorX ~= nil then
      target.mirrorX = entry.mirrorX == true
      target._mirrorXOverrideSet = true
    else
      target.mirrorX = nil
      target._mirrorXOverrideSet = false
    end
    if entry.mirrorY ~= nil then
      target.mirrorY = entry.mirrorY == true
      target._mirrorYOverrideSet = true
    else
      target.mirrorY = nil
      target._mirrorYOverrideSet = false
    end
    if entry.behindBackground ~= nil then
      target.behindBackground = entry.behindBackground == true
      target._behindBackgroundOverrideSet = true
    else
      target.behindBackground = nil
      target._behindBackgroundOverrideSet = false
    end
  end

  local items = layer.items or {}
  for idx, entry in ipairs(snapshot.items or {}) do
    local s = items[idx]
    if entry.startAddr then
      local dx = entry.dx or 0
      local dy = entry.dy or 0
      local oam = {
        startAddr = entry.startAddr,
        paletteNumber = entry.paletteNumber,
        dx = dx,
        dy = dy,
      }
      if entry.paletteNumber ~= nil then
        oam._paletteNumberOverrideSet = true
      end
      local bankOverride = normalizeBankOverride(entry.bankOverride)
      local pageOverride = bankOverride and normalizePageOverride(entry.pageOverride) or nil
      if bankOverride then
        oam.bankOverride = bankOverride
        if pageOverride then
          oam.pageOverride = pageOverride
        end
      end
      applyMirrorsFromLayoutEntry(entry, oam)
      if s then
        s.startAddr = oam.startAddr
        s.paletteNumber = oam.paletteNumber
        s._paletteNumberOverrideSet = (entry.paletteNumber ~= nil)
        s.bank = nil
        s.tile = nil
        s.tileBelow = nil
        s.bankOverride = bankOverride
        s.pageOverride = pageOverride
        s.dx = dx
        s.dy = dy
        s.x = nil
        s.y = nil
        s.worldX = nil
        s.worldY = nil
        applyMirrorsFromLayoutEntry(entry, s)
      else
        items[idx] = oam
      end
    elseif s then
      s.bank = entry.bank
      s.tile = entry.tile
      s.tileBelow = nil
      s.bankOverride = normalizeBankOverride(entry.bankOverride)
      s.pageOverride = s.bankOverride and normalizePageOverride(entry.pageOverride) or nil
      s.paletteNumber = entry.paletteNumber
      s._mirrorXOverrideSet = (entry.mirrorX ~= nil)
      s._mirrorYOverrideSet = (entry.mirrorY ~= nil)
      s.mirrorX = entry.mirrorX
      s.mirrorY = entry.mirrorY
      if entry.behindBackground ~= nil then
        s.behindBackground = entry.behindBackground == true
        s._behindBackgroundOverrideSet = true
      else
        s.behindBackground = nil
        s._behindBackgroundOverrideSet = false
      end
      s.startAddr = nil
      s.x = entry.x or 0
      s.y = entry.y or 0
    else
      items[idx] = {
        bank = entry.bank,
        tile = entry.tile,
        bankOverride = normalizeBankOverride(entry.bankOverride),
        pageOverride = normalizeBankOverride(entry.bankOverride) and normalizePageOverride(entry.pageOverride) or nil,
        paletteNumber = entry.paletteNumber,
        mirrorX = (entry.mirrorX ~= nil) and entry.mirrorX or false,
        mirrorY = (entry.mirrorY ~= nil) and entry.mirrorY or false,
        behindBackground = (entry.behindBackground ~= nil) and (entry.behindBackground == true) or nil,
        _behindBackgroundOverrideSet = (entry.behindBackground ~= nil),
        x = entry.x or 0,
        y = entry.y or 0,
      }
    end
  end
  layer.items = items

  M.hydrateSpriteLayer(layer, {
    romRaw = romRaw,
    tilesPool = tilesPool,
    appEditState = opts and opts.appEditState or nil,
    keepWorld = false,
    defaultChrBank = opts and opts.defaultChrBank or nil,
  })
end

return M
