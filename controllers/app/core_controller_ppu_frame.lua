local Shared = require("controllers.app.core_controller_shared")
local BankViewController = require("controllers.chr.bank_view_controller")
local NametableTilesController = require("controllers.ppu.nametable_tiles_controller")
local SpriteController = require("controllers.sprite.sprite_controller")
local SpriteStateSnapshot = require("controllers.sprite.sprite_state_snapshot")
local TableUtils = require("utils.table_utils")
local WindowCaps = require("controllers.window.window_capabilities")
local PpuRange = require("controllers.app.ppu_frame_range_helpers")
local PatternTableDisplayController = require("controllers.game_art.pattern_table_display_controller")
local PatternTableMapping = require("utils.pattern_table_mapping")
local OamDisplacement = require("controllers.sprite.oam_displacement")

return function(AppCoreController)

local function isNametableLayerRangeReady(layer)
  if type(layer) ~= "table" then
    return false, "Missing nametable layer"
  end
  if type(layer.nametableStartAddr) ~= "number" then
    return false, "nametableStartAddr is not set"
  end
  if type(layer.nametableEndAddr) ~= "number" then
    return false, "nametableEndAddr is not set"
  end
  return true, nil
end

local function readRomOamXY(romRaw, startAddr)
  if type(romRaw) ~= "string" or romRaw == "" or type(startAddr) ~= "number" then
    return nil, nil
  end
  local chr = require("chr")
  local bytes = chr.readBytesFromRange(romRaw, startAddr, startAddr + 3)
  if not (bytes and #bytes >= 4) then
    return nil, nil
  end
  return tonumber(bytes[4]) or 0, tonumber(bytes[1]) or 0
end

--- True when editor pose differs from the sprite's sticky ROM baseline (baseX/Y).
--- Also true when that baseline itself drifted from live romRaw OAM bytes.
local function spriteNeedsPositionReset(s, romRaw)
  if not s or s.removed == true or s._addModalPreview == true then
    return false
  end
  local dx = OamDisplacement.normalizeAxisDelta(s.dx)
  local dy = OamDisplacement.normalizeAxisDelta(s.dy)
  if s.hasMoved == true or dx ~= 0 or dy ~= 0 then
    return true
  end
  local wx = math.floor((tonumber(s.worldX) or tonumber(s.x) or 0) + 0.5)
  local wy = math.floor((tonumber(s.worldY) or tonumber(s.y) or 0) + 0.5)
  local bx = s.baseX
  local by = s.baseY
  if type(bx) == "number" and type(by) == "number" then
    if wx ~= math.floor(bx + 0.5) or wy ~= math.floor(by + 0.5) then
      return true
    end
  end
  local romX, romY = readRomOamXY(romRaw, s.startAddr)
  if romX ~= nil and romY ~= nil and type(bx) == "number" and type(by) == "number" then
    if math.floor(bx + 0.5) ~= romX or math.floor(by + 0.5) ~= romY then
      return true
    end
  end
  return false
end

local function collectSelectedSpriteIndices(layer, opts)
  opts = opts or {}
  local indices = opts.indices
  if not indices then
    indices = SpriteController.getSelectedSpriteIndices(layer)
    if #indices == 0 and layer.selectedSpriteIndex then
      indices = { layer.selectedSpriteIndex }
    end
  end
  return indices or {}
end

--- All non-removed, non-draft sprite item indices on a layer (empty-space "all").
local function collectAllLayerSpriteIndices(layer)
  local indices = {}
  for i, s in ipairs((layer and layer.items) or {}) do
    if s and s.removed ~= true and s._addModalPreview ~= true then
      indices[#indices + 1] = i
    end
  end
  return indices
end

local function layerHasOamSpriteNeedingPositionReset(layer, romRaw)
  for _, s in ipairs((layer and layer.items) or {}) do
    if spriteNeedsPositionReset(s, romRaw) then
      return true
    end
  end
  return false
end

local function layerHasRevertableOamSprite(layer)
  for _, s in ipairs((layer and layer.items) or {}) do
    if s and s.removed ~= true and s._addModalPreview ~= true and type(s.startAddr) == "number" then
      return true
    end
  end
  return false
end

local function clearOamSpriteEditorOverrides(s)
  s._mirrorXOverrideSet = false
  s._mirrorYOverrideSet = false
  s._paletteNumberOverrideSet = false
  s._behindBackgroundOverrideSet = false
  s.mirrorX = nil
  s.mirrorY = nil
  s.paletteNumber = nil
  s.behindBackground = nil
  s.dx = 0
  s.dy = 0
  s.hasMoved = false
  s.worldX = nil
  s.worldY = nil
  s.x = nil
  s.y = nil
  s.bank = nil
  s.tile = nil
  s.tileBelow = nil
end

local function hydrateNametableLayerIfReady(app, win, layer, layerIndex)
  local ready, reason = isNametableLayerRangeReady(layer)
  if not ready then
    if layer then
      layer.items = {}
    end
    if win and win.invalidateNametableLayerCanvas then
      win:invalidateNametableLayerCanvas(layerIndex)
    end
    return false, reason
  end

  local state = app and app.appEditState or {}
  local romRaw = state.romRaw
  if type(romRaw) ~= "string" or romRaw == "" then
    return false, "Open a ROM before loading a PPU frame range"
  end

  if type(layer.userDefinedAttrs) ~= "string"
    and type(win.nametableAttrBytes) == "table"
    and #win.nametableAttrBytes >= 64
  then
    -- Preserve in-memory attr edits across rehydrate, but do not treat a pure
    -- ROM decode (including an all-zero truncated first load) as an overlay.
    local hexParts = {}
    for i = 1, 64 do
      local byteVal = tonumber(win.nametableAttrBytes[i]) or 0x00
      if byteVal < 0 then byteVal = 0x00 elseif byteVal > 255 then byteVal = 255 end
      hexParts[i] = string.format("%02x", byteVal)
    end
    local currentHex = table.concat(hexParts, "")
    local romHex = nil
    local romAttrs = win._romDecodedNametableAttrBytes
    if type(romAttrs) == "table" and #romAttrs >= 64 then
      local romParts = {}
      for i = 1, 64 do
        local byteVal = tonumber(romAttrs[i]) or 0x00
        if byteVal < 0 then byteVal = 0x00 elseif byteVal > 255 then byteVal = 255 end
        romParts[i] = string.format("%02x", byteVal)
      end
      romHex = table.concat(romParts, "")
    end
    -- Only stamp an overlay when we know the ROM baseline and it differs.
    -- `not romHex` used to treat padded/empty pre-hydrate zeros as a user overlay,
    -- which then wiped real attribute bytes on the next hydrate (all palette 0).
    if romHex and currentHex ~= romHex then
      layer.userDefinedAttrs = currentHex
    end
  end

  local tilesPool = state.tilesPool
  local ok, err = NametableTilesController.hydrateWindowNametable(win, layer, {
    romRaw = romRaw,
    tilesPool = tilesPool,
    ensureTiles = function(bank)
      if not (state.chrBanksBytes and state.chrBanksBytes[bank]) then
        return false
      end
      BankViewController.ensureBankTiles(state, bank)
      return true
    end,
    nametableStartAddr = layer.nametableStartAddr,
    nametableEndAddr = layer.nametableEndAddr,
    patternTable = layer.patternTable,
    tileSwaps = layer.tileSwaps,
    userDefinedAttrs = layer.userDefinedAttrs,
    onTheFlyReplacements = layer.onTheFlyReplacements,
    codec = layer.codec,
    reportErrors = false,
    wm = app and app.wm,
    appEditState = state,
  })
  if not ok then
    return false, err or "Failed to load PPU frame range"
  end
  return true, nil
end

function AppCoreController:hydrateNametableLayerIfReady(win, layer, layerIndex)
  return hydrateNametableLayerIfReady(self, win, layer, layerIndex)
end

local getPpuPatternTableTargetLayer = function(win)
  if not (win and win.kind == "ppu_frame" and win.layers) then
    return nil, nil
  end
  local fallbackLayer, fallbackIndex = nil, nil
  for i, layer in ipairs(win.layers) do
    if layer and layer.kind == "tile" and layer._runtimePatternTableRefLayer ~= true then
      if not fallbackLayer then
        fallbackLayer, fallbackIndex = layer, i
      end
      if type(layer.nametableStartAddr) == "number" and type(layer.nametableEndAddr) == "number" then
        return layer, i
      end
    end
  end
  return fallbackLayer, fallbackIndex
end

-- Exposed for unit tests (implementation in ppu_frame_range_helpers.lua).
AppCoreController.didPpuFrameRangeSettingsChange = PpuRange.didPpuFrameRangeSettingsChange

local function copyNumberArray(values)
  local out = {}
  if type(values) ~= "table" then
    return out
  end
  for i = 1, #values do
    out[i] = values[i]
  end
  return out
end

local function numberArrayDiffers(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return a ~= b
  end
  if #a ~= #b then
    return true
  end
  for i = 1, #a do
    if (a[i] or 0) ~= (b[i] or 0) then
      return true
    end
  end
  return false
end

local function didPpuFrameNametableSnapshotDiffer(beforeState, afterState)
  if not beforeState or not afterState then
    return false
  end
  return numberArrayDiffers(beforeState.nametableBytes, afterState.nametableBytes)
    or numberArrayDiffers(beforeState.nametableAttrBytes, afterState.nametableAttrBytes)
end

function AppCoreController:snapshotPpuFrameUndoState(win, layerIndex)
  return PpuRange.snapshotPpuFrameRangeState(win, layerIndex)
end

function AppCoreController:pushPpuFrameNametableUndoIfChanged(win, layerIndex, beforeState, afterState)
  if not (self.undoRedo and self.undoRedo.addPpuFrameRangeEvent) then
    return
  end
  if not (win and win.kind == "ppu_frame" and beforeState and afterState) then
    return
  end
  if not didPpuFrameNametableSnapshotDiffer(beforeState, afterState) then
    return
  end
  self.undoRedo:addPpuFrameRangeEvent({
    type = "ppu_frame_range",
    win = win,
    layerIndex = layerIndex,
    beforeState = beforeState,
    afterState = afterState,
  })
end

--- Add sprite on a PPU frame inserts into the first sprite layer. Other sprite
--- layers are edited by selecting them; each has its own origin.
local function getFirstPpuSpriteLayer(win)
  if not (win and win.getSpriteLayers) then return nil, nil end
  local spriteLayers = win:getSpriteLayers() or {}
  local first = spriteLayers[1]
  if not first then
    return nil, nil
  end
  return first.layer, first.index
end

local function getTargetSpriteLayerForAddSprite(win)
  if not win then
    return nil, nil
  end

  if win.kind == "ppu_frame" then
    return getFirstPpuSpriteLayer(win)
  end

  if win.kind == "oam_animation" then
    local activeIndex = (win.getActiveLayerIndex and win:getActiveLayerIndex()) or win.activeLayer or 1
    local activeLayer = win.layers and win.layers[activeIndex] or nil
    if activeLayer and activeLayer.kind == "sprite" then
      return activeLayer, activeIndex
    end

    if win.layers then
      for i, layer in ipairs(win.layers) do
        if layer and layer.kind == "sprite" then
          return layer, i
        end
      end
    end
  end

  return nil, nil
end

--- Add/Edit sprite modal requires a linked, layout-valid sprite pattern table.
local function spriteLayerHasLinkedValidPatternTable(layer)
  if not (layer and layer.kind == "sprite") then
    return false
  end
  local linkedId = layer.linkedPatternTableWindowId
  if type(linkedId) ~= "string" or linkedId == "" then
    return false
  end
  return PatternTableMapping.validate(layer.patternTable) == true
end

-- After changing `item.tile` (or bank), drop explicit bottom index so 8x16 hydration
-- recomputes the NES pair (even top + top+1) instead of keeping a stale tileBelow.
local function reset8x16SpriteTilePairAfterChrEdit(layer, item)
  if layer and layer.kind == "sprite" and layer.mode == "8x16" and item then
    item.tileBelow = nil
  end
end

local function hydrateUniqueSpriteLayers(layersSet, romRaw, tilesPool, appEditState)
  for layer in pairs(layersSet) do
    if layer and layer.kind == "sprite" then
      SpriteController.hydrateSpriteLayer(layer, {
        romRaw = romRaw,
        tilesPool = tilesPool,
        appEditState = appEditState,
        keepWorld = true,
      })
    end
  end
end

local function collectSpritesSharingOamStartAddr(app, oldStartAddr)
  local entries = {}
  if type(oldStartAddr) ~= "number" then
    return entries
  end
  local wm = app and app.wm
  if not (wm and wm.getWindows) then
    return entries
  end
  for _, w in ipairs(wm:getWindows() or {}) do
    if WindowCaps.isStartAddrSpriteSyncWindow(w) and not w._closed then
      for li, layer in ipairs(w.layers or {}) do
        if layer and layer.kind == "sprite" then
          for _, it in ipairs(layer.items or {}) do
            if it and it.removed ~= true
                and type(it.startAddr) == "number"
                and it.startAddr == oldStartAddr then
              entries[#entries + 1] = {
                win = w,
                layerIndex = li,
                layer = layer,
                sprite = it,
              }
            end
          end
        end
      end
    end
  end
  return entries
end

-- Updates every non-removed sprite item sharing oldStartAddr (PPU frame + OAM windows).
-- Add/Edit sprite modal is OAM-address-only: set `startAddr`, clear `bank` so hydrate
-- reads the tile byte from ROM (+ linked pattern table).
local function patchSharedOamSpriteBinding(app, oldStartAddr, oamStart)
  local layersToHydrate = {}
  for _, e in ipairs(collectSpritesSharingOamStartAddr(app, oldStartAddr)) do
    if type(oamStart) == "number" then
      e.sprite.startAddr = oamStart
    end
    e.sprite.bank = nil
    reset8x16SpriteTilePairAfterChrEdit(e.layer, e.sprite)
    layersToHydrate[e.layer] = true
  end
  return layersToHydrate
end

function AppCoreController:showPpuFrameSpriteLayerModeModal(win, opts)
  if not (self.ppuFrameSpriteLayerModeModal and win and win.kind == "ppu_frame") then
    return false
  end

  opts = opts or {}
  self.ppuFrameSpriteLayerModeModal:show({
    title = opts.title or "Create sprite layer",
    window = win,
    initialMode = opts.initialMode or "8x8",
    onConfirm = opts.onConfirm,
    onCancel = opts.onCancel,
  })
  return true
end

function AppCoreController:showPpuFrameAddSpriteModal(win, modalOpts)
  if not (self.ppuFrameAddSpriteModal and win and (win.kind == "ppu_frame" or win.kind == "oam_animation")) then
    return false
  end

  modalOpts = modalOpts or {}
  local editSprite = modalOpts.editSprite
  local editLayerIndex, editItemIndex = nil, nil
  local isEdit = false
  if (win.kind == "oam_animation" or win.kind == "ppu_frame")
      and editSprite
      and type(editSprite.layerIndex) == "number"
      and type(editSprite.itemIndex) == "number" then
    editLayerIndex = editSprite.layerIndex
    editItemIndex = editSprite.itemIndex
    isEdit = true
  end

  local spriteLayerForGate, spriteLayerIndexForGate
  if isEdit then
    spriteLayerForGate = win.layers and win.layers[editLayerIndex] or nil
    spriteLayerIndexForGate = editLayerIndex
  else
    spriteLayerForGate, spriteLayerIndexForGate = getTargetSpriteLayerForAddSprite(win)
  end
  if not spriteLayerForGate then
    local message = "PPU frame window is missing a sprite layer"
    if win.kind == "oam_animation" then
      message = "OAM animation window is missing a sprite layer"
    end
    self:setStatus(message)
    self:showToast("error", message)
    return false
  end
  if not spriteLayerHasLinkedValidPatternTable(spriteLayerForGate) then
    local message = "Link a sprite pattern table before adding sprites"
    self:setStatus(message)
    self:showToast("error", message)
    return false
  end

  local initialOamStart = ""
  if isEdit then
    local editLayer = win.layers and win.layers[editLayerIndex] or nil
    local editItem = editLayer and editLayer.items and editLayer.items[editItemIndex] or nil
    if not (editLayer and editLayer.kind == "sprite" and editItem and editItem.removed ~= true) then
      return false
    end
    initialOamStart = (type(editItem.startAddr) == "number")
        and string.format("0x%06X", editItem.startAddr) or ""
  end
  -- Add mode: modal picks the group after the last disabled start in the target layer.

  local modalTitle = modalOpts.title or (isEdit and "Edit sprite" or "Add sprite")
  local primaryButtonText = modalOpts.primaryButtonText or (isEdit and "Save" or "Add")
  local state = self.appEditState or {}
  local appearanceSprite = nil
  if isEdit then
    local editLayer = win.layers and win.layers[editLayerIndex] or nil
    appearanceSprite = editLayer and editLayer.items and editLayer.items[editItemIndex] or nil
  end

  self.ppuFrameAddSpriteModal:show({
    title = modalTitle,
    primaryButtonText = primaryButtonText,
    isEdit = isEdit,
    window = win,
    initialOamStart = initialOamStart,
    romRaw = state.romRaw,
    spriteLayer = spriteLayerForGate,
    spriteLayerIndex = spriteLayerIndexForGate,
    tilesPool = state.tilesPool,
    appEditState = state,
    appearanceSprite = appearanceSprite,
    onConfirm = function(oamStartText, targetWindow, confirmOpts)
      confirmOpts = confirmOpts or {}
      local spriteLayer, spriteLayerIndex = getTargetSpriteLayerForAddSprite(targetWindow)
      if not spriteLayer then
        local message = "PPU frame window is missing a sprite layer"
        if targetWindow and targetWindow.kind == "oam_animation" then
          message = "OAM animation window is missing a sprite layer"
        end
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end

      local trimmedOam = tostring(oamStartText or ""):match("^%s*(.-)%s*$")
      local oamStart, oamErr
      if isEdit and trimmedOam == "" then
        oamStart = nil
      else
        oamStart, oamErr = Shared.parseHexAddress(oamStartText)
        if not oamStart then
          self:setStatus(oamErr)
          self:showToast("error", oamErr)
          return false
        end
      end

      local state = self.appEditState or {}
      local romRaw = state.romRaw
      local tilesPool = state.tilesPool
      if type(romRaw) ~= "string" or romRaw == "" then
        local message = "Open a ROM before adding an OAM-backed sprite"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end

      if isEdit then
        local layer = targetWindow.layers and targetWindow.layers[editLayerIndex] or nil
        local sprite = layer and layer.items and layer.items[editItemIndex] or nil
        if not (layer and layer.kind == "sprite" and sprite and sprite.removed ~= true) then
          self:setStatus("Could not find sprite to update")
          return false
        end

        local oldStartAddr = sprite.startAddr
        local entries
        if type(oldStartAddr) == "number" then
          entries = collectSpritesSharingOamStartAddr(self, oldStartAddr)
        else
          entries = {
            {
              win = targetWindow,
              layerIndex = editLayerIndex,
              layer = layer,
              sprite = sprite,
            },
          }
        end

        local beforeBySprite = {}
        for _, e in ipairs(entries) do
          beforeBySprite[e.sprite] = SpriteStateSnapshot.captureSpriteBindingState(e.sprite)
        end

        local layersToHydrate = {}
        if type(oldStartAddr) == "number" then
          layersToHydrate = patchSharedOamSpriteBinding(self, oldStartAddr, oamStart)
        else
          if type(oamStart) == "number" then
            sprite.startAddr = oamStart
          end
          sprite.bank = nil
          reset8x16SpriteTilePairAfterChrEdit(layer, sprite)
          layersToHydrate[layer] = true
        end

        hydrateUniqueSpriteLayers(layersToHydrate, romRaw, tilesPool, state)

        local bindingActions = {}
        for _, e in ipairs(entries) do
          local spr = e.sprite
          local before = beforeBySprite[spr]
          local after = SpriteStateSnapshot.captureSpriteBindingState(spr)
          if before and after and not SpriteStateSnapshot.bindingStatesEqual(before, after) then
            bindingActions[#bindingActions + 1] = {
              win = e.win,
              layerIndex = e.layerIndex,
              sprite = spr,
              before = before,
              after = after,
            }
          end
        end
        if #bindingActions > 0 and self.undoRedo and self.undoRedo.addDragEvent then
          self.undoRedo:addDragEvent({
            type = "sprite_drag",
            mode = "sprite_binding",
            actions = bindingActions,
          })
        end

        layer.selectedSpriteIndex = editItemIndex
        layer.multiSpriteSelection = nil
        layer.multiSpriteSelectionOrder = nil
        layer.hoverSpriteIndex = editItemIndex

        if targetWindow.setActiveLayerIndex then
          targetWindow:setActiveLayerIndex(editLayerIndex)
        else
          targetWindow.activeLayer = editLayerIndex
        end

        self:markUnsaved("sprite_move")
        if type(oamStart) == "number" then
          self:setStatus(string.format(
            "Updated OAM-backed sprite binding at 0x%06X (tile from ROM + pattern table)",
            oamStart
          ))
        else
          self:setStatus("Updated OAM-backed sprite binding")
        end
        return true
      end

      -- Add mode: insert every selected 4-byte OAM group (field text is the primary).
      local startsToAdd = {}
      local seenStart = {}
      local occupiedList = {}
      for _, item in ipairs(spriteLayer.items or {}) do
        if item and item.removed ~= true and item._addModalPreview ~= true and type(item.startAddr) == "number" then
          occupiedList[#occupiedList + 1] = math.floor(item.startAddr)
        end
      end
      local function overlapsOccupied(addr)
        for _, occ in ipairs(occupiedList) do
          if addr < occ + 4 and occ < addr + 4 then
            return true
          end
        end
        return false
      end
      if type(confirmOpts.starts) == "table" then
        for _, addr in ipairs(confirmOpts.starts) do
          addr = math.floor(tonumber(addr) or -1)
          if addr >= 0 and not seenStart[addr] and not overlapsOccupied(addr) then
            seenStart[addr] = true
            startsToAdd[#startsToAdd + 1] = addr
          end
        end
      end
      if #startsToAdd == 0 and type(oamStart) == "number" and not overlapsOccupied(oamStart) then
        startsToAdd[1] = oamStart
      end
      if #startsToAdd == 0 then
        local message = "Select at least one OAM start address"
        if type(oamStart) == "number" and overlapsOccupied(oamStart) then
          message = "Sprite already in layer"
        end
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end
      if #startsToAdd > 8 then
        local trimmed = {}
        for i = 1, 8 do
          trimmed[i] = startsToAdd[i]
        end
        startsToAdd = trimmed
      end

      spriteLayer.items = spriteLayer.items or {}
      local existingCount = 0
      for _, item in ipairs(spriteLayer.items) do
        if item.removed ~= true and item._addModalPreview ~= true then
          existingCount = existingCount + 1
        end
      end
      if existingCount + #startsToAdd > 64 then
        local message = "64 sprites allowed (NES limit)"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end

      local firstNewIndex = #spriteLayer.items + 1
      for _, startAddr in ipairs(startsToAdd) do
        table.insert(spriteLayer.items, {
          startAddr = startAddr,
        })
      end

      -- keepWorld=true: existing sprites may still carry dx/dy after ROM write-back
      -- already baked those displacements into romRaw; rewriting from base+dx would
      -- double-apply and scatter them. New items have no worldX and still land at ROM base.
      SpriteController.hydrateSpriteLayer(spriteLayer, {
        romRaw = romRaw,
        tilesPool = tilesPool,
        appEditState = state,
        keepWorld = true,
      })

      local lastIndex = #spriteLayer.items
      local newIndices = {}
      for i = firstNewIndex, lastIndex do
        newIndices[#newIndices + 1] = i
      end

      -- If this OAM slot already exists on another PPU/OAM window, pull that
      -- peer's dx/dy/mirror/palette onto the new item (do not push ROM-fresh zeros out).
      for _, itemIndex in ipairs(newIndices) do
        local newSprite = spriteLayer.items[itemIndex]
        local addr = newSprite and newSprite.startAddr
        if type(addr) == "number" then
          for _, e in ipairs(collectSpritesSharingOamStartAddr(self, addr)) do
            if e.sprite and e.sprite ~= newSprite and e.win then
              SpriteController.syncSharedOAMSpriteState(e.win, e.sprite, {
                syncPosition = true,
                syncVisual = true,
                syncAttr = true,
              })
              break
            end
          end
        end
      end

      if #newIndices > 1 then
        SpriteController.setSpriteSelection(spriteLayer, newIndices)
      else
        spriteLayer.selectedSpriteIndex = newIndices[1]
        spriteLayer.multiSpriteSelection = nil
        spriteLayer.multiSpriteSelectionOrder = nil
      end
      spriteLayer.hoverSpriteIndex = nil

      if targetWindow.setActiveLayerIndex then
        targetWindow:setActiveLayerIndex(spriteLayerIndex)
      else
        targetWindow.activeLayer = spriteLayerIndex
      end

      if self.undoRedo and self.undoRedo.addDragEvent then
        local actions = {}
        for _, itemIndex in ipairs(newIndices) do
          local sprite = spriteLayer.items[itemIndex]
          local afterState = sprite and SpriteStateSnapshot.captureSpriteState(sprite) or nil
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
                win = targetWindow,
                layerIndex = spriteLayerIndex,
                sprite = sprite,
                created = true,
                before = beforeState,
                after = afterState,
              }
            end
          end
        end
        if #actions > 0 then
          self.undoRedo:addDragEvent({
            type = "sprite_drag",
            mode = "copy",
            actions = actions,
          })
        end
      end

      self:markUnsaved("sprite_move")
      if #startsToAdd == 1 then
        self:setStatus(string.format(
          "Added OAM-backed sprite at 0x%06X (CHR from ROM tile byte + pattern table)",
          startsToAdd[1]
        ))
      else
        self:setStatus(string.format(
          "Added %d OAM-backed sprites (CHR from ROM tile byte + pattern table)",
          #startsToAdd
        ))
      end
      return true
    end,
  })

  return true
end

function AppCoreController:_oamSpriteSelectionNeedsPositionReset(win, layerIndex)
  if not (win and type(layerIndex) == "number") then
    return false
  end
  if win.kind ~= "oam_animation" and win.kind ~= "ppu_frame" then
    return false
  end
  local layer = win.getLayer and win:getLayer(layerIndex) or (win.layers and win.layers[layerIndex])
  if not (layer and layer.kind == "sprite") then
    return false
  end
  local romRaw = self.appEditState and self.appEditState.romRaw or nil
  for _, idx in ipairs(collectSelectedSpriteIndices(layer)) do
    local s = layer.items and layer.items[idx]
    if s and spriteNeedsPositionReset(s, romRaw) then
      return true
    end
  end
  return false
end

function AppCoreController:_oamSpriteSelectionCanRevertAll(win, layerIndex)
  if not (win and type(layerIndex) == "number") then
    return false
  end
  if win.kind ~= "oam_animation" and win.kind ~= "ppu_frame" then
    return false
  end
  local layer = win.getLayer and win:getLayer(layerIndex) or (win.layers and win.layers[layerIndex])
  if not (layer and layer.kind == "sprite") then
    return false
  end
  for _, idx in ipairs(collectSelectedSpriteIndices(layer)) do
    local s = layer.items and layer.items[idx]
    if s and s.removed ~= true and type(s.startAddr) == "number" then
      return true
    end
  end
  return false
end

--- Snap selected sprites' editor positions back to ROM OAM base (dx/dy = 0). Returns count updated.
function AppCoreController:_resetOamLinkedSpritePositions(win, layerIndex, opts)
  opts = opts or {}
  if not (win and type(layerIndex) == "number") then
    return 0
  end
  if win.kind ~= "oam_animation" and win.kind ~= "ppu_frame" then
    return 0
  end

  local layer = win.getLayer and win:getLayer(layerIndex) or (win.layers and win.layers[layerIndex])
  if not (layer and layer.kind == "sprite") then
    return 0
  end

  local capture = SpriteStateSnapshot.captureSpriteState
  local statesEqual = SpriteStateSnapshot.statesEqual

  local indices = collectSelectedSpriteIndices(layer, opts)
  local romRaw = self.appEditState and self.appEditState.romRaw or nil

  local tracked = {}
  for _, idx in ipairs(indices) do
    local s = layer.items and layer.items[idx]
    if s and s.removed ~= true and spriteNeedsPositionReset(s, romRaw) then
      tracked[#tracked + 1] = s
    end
  end
  if #tracked == 0 then
    return 0
  end

  local beforeBySprite = {}
  for _, s in ipairs(tracked) do
    beforeBySprite[s] = capture(s)
  end

  for _, s in ipairs(tracked) do
    local romX, romY = readRomOamXY(romRaw, s.startAddr)
    local ndx = OamDisplacement.normalizeAxisDelta(s.dx)
    local ndy = OamDisplacement.normalizeAxisDelta(s.dy)
    local bx = s.baseX
    local by = s.baseY
    -- Moved: snap to sticky editor baseline. Unmoved but desynced: adopt live ROM.
    if not ((ndx ~= 0 or ndy ~= 0) and type(bx) == "number" and type(by) == "number") then
      if romX ~= nil then bx = romX end
      if romY ~= nil then by = romY end
    end
    if bx == nil then
      bx = s.worldX or s.x or 0
    end
    if by == nil then
      by = s.worldY or s.y or 0
    end
    bx = math.floor(tonumber(bx) + 0.5)
    by = math.floor(tonumber(by) + 0.5)
    s.baseX = bx
    s.baseY = by
    s.worldX = bx
    s.worldY = by
    s.x = bx
    s.y = by
    s.dx = 0
    s.dy = 0
    s.hasMoved = false
    SpriteController.syncSharedOAMSpriteState(win, s, {
      syncPosition = true,
      syncVisual = false,
      syncAttr = false,
    })
  end

  local actions = {}
  for _, s in ipairs(tracked) do
    local beforeState = beforeBySprite[s]
    local afterState = capture(s)
    if beforeState and afterState and not statesEqual(beforeState, afterState) then
      actions[#actions + 1] = {
        win = win,
        layerIndex = layerIndex,
        sprite = s,
        before = beforeState,
        after = afterState,
      }
    end
  end
  if #actions == 0 then
    return 0
  end

  if self.undoRedo and self.undoRedo.addDragEvent then
    self.undoRedo:addDragEvent({
      type = "sprite_drag",
      mode = "move",
      sync = {
        syncPosition = true,
        syncVisual = false,
        syncAttr = false,
      },
      actions = actions,
    })
  end

  if self.markUnsaved then
    self:markUnsaved("sprite_move")
  end

  return #actions
end

--- Clear editor overlays and re-read OAM bytes from the load-time ROM.
--- That is the base file plus project patches, not romRaw after a save has baked dx/dy.
function AppCoreController:_revertOamLinkedSprites(win, layerIndex, opts)
  opts = opts or {}
  if not (win and type(layerIndex) == "number") then
    return 0
  end
  if win.kind ~= "oam_animation" and win.kind ~= "ppu_frame" then
    return 0
  end

  local layer = win.getLayer and win:getLayer(layerIndex) or (win.layers and win.layers[layerIndex])
  if not (layer and layer.kind == "sprite") then
    return 0
  end

  local capture = SpriteStateSnapshot.captureSpriteState
  local statesEqual = SpriteStateSnapshot.statesEqual
  local captureBinding = SpriteStateSnapshot.captureSpriteBindingState
  local bindingsEqual = SpriteStateSnapshot.bindingStatesEqual
  local indices = collectSelectedSpriteIndices(layer, opts)

  local tracked = {}
  for _, idx in ipairs(indices) do
    local s = layer.items and layer.items[idx]
    if s and s.removed ~= true and s._addModalPreview ~= true and type(s.startAddr) == "number" then
      tracked[#tracked + 1] = { idx = idx, sprite = s }
    end
  end
  if #tracked == 0 then
    return 0
  end

  local beforeBySprite = {}
  local beforeBindingBySprite = {}
  for _, entry in ipairs(tracked) do
    beforeBySprite[entry.sprite] = capture(entry.sprite)
    beforeBindingBySprite[entry.sprite] = captureBinding(entry.sprite)
  end

  for _, entry in ipairs(tracked) do
    clearOamSpriteEditorOverrides(entry.sprite)
  end

  local state = self.appEditState or {}
  -- Prefer the ROM captured at project load. Live romRaw is replaced on save with
  -- bytes that already include editor dx/dy, which makes revert look like a no-op.
  local baseline = state.romOamBaseline
  if type(baseline) ~= "string" or baseline == "" then
    baseline = state.romRaw or ""
  end
  local onlySprites = {}
  for _, entry in ipairs(tracked) do
    onlySprites[entry.sprite] = true
  end
  SpriteController.hydrateSpriteLayer(layer, {
    romRaw = baseline,
    tilesPool = state.tilesPool,
    appEditState = state,
    keepWorld = false,
    resetBase = true,
    onlySprites = onlySprites,
  })

  for _, entry in ipairs(tracked) do
    SpriteController.syncSharedOAMSpriteState(win, entry.sprite, {
      syncPosition = true,
      syncVisual = true,
      syncAttr = true,
      syncTile = true,
    })
  end

  local actions = {}
  for _, entry in ipairs(tracked) do
    local s = entry.sprite
    local beforeState = beforeBySprite[s]
    local afterState = capture(s)
    local bindingChanged = not bindingsEqual(beforeBindingBySprite[s], captureBinding(s))
    if beforeState and afterState and (bindingChanged or not statesEqual(beforeState, afterState)) then
      actions[#actions + 1] = {
        win = win,
        layerIndex = layerIndex,
        sprite = s,
        before = beforeState,
        after = afterState,
      }
    end
  end
  if #actions == 0 then
    return 0
  end

  if self.undoRedo and self.undoRedo.addDragEvent then
    self.undoRedo:addDragEvent({
      type = "sprite_drag",
      mode = "move",
      sync = {
        syncPosition = true,
        syncVisual = true,
        syncAttr = true,
      },
      actions = actions,
    })
  end

  if self.markUnsaved then
    self:markUnsaved("sprite_move")
  end

  return #actions
end

function AppCoreController:_buildOamSpriteEmptySpaceContext(win, layerIndex)
  if not (win and type(layerIndex) == "number") then
    return nil
  end

  local layer = win.getLayer and win:getLayer(layerIndex) or (win.layers and win.layers[layerIndex])
  if not (layer and layer.kind == "sprite") then
    return nil
  end

  return {
    win = win,
    layerIndex = layerIndex,
    layer = layer,
    isOam = (win.kind == "oam_animation"),
  }
end

function AppCoreController:_appendGenerateSpriteSheetMenuItem(items, win)
  if type(items) ~= "table" or not win then
    return items
  end
  items[#items + 1] = {
    text = "Generate sprite sheet",
    menuGroup = "spr_sheet_export",
    enabled = true,
    callback = function()
      if self.hideAppContextMenus then
        self:hideAppContextMenus()
      end
      local SpriteSheet = require("controllers.sprite.sprite_sheet_controller")
      local ok, err = SpriteSheet.copyWindowSpriteSheet(win, self)
      if not self.showToast then
        return ok
      end
      if ok then
        self:showToast("info", "Spritesheet copied to clipboard")
      else
        self:showToast("error", tostring(err or "Could not copy sprite sheet"))
      end
      return ok
    end,
  }
  return items
end

function AppCoreController:_buildOamSpriteEmptySpaceContextMenuItems(context)
  local items = {}
  if context and context.isOam then
    items[#items + 1] = {
      text = "Add new sprite",
      menuGroup = "spr_sheet_insert",
      enabled = true,
      callback = function()
        return self:showPpuFrameAddSpriteModal(context.win)
      end,
    }

    local layer = context.layer
    if layer and layer.kind == "sprite" then
      local SpriteController = require("controllers.sprite.sprite_controller")
      local selected = SpriteController and SpriteController.getSelectedSpriteIndices(layer) or {}
      if #selected == 0 and layer.selectedSpriteIndex then
        selected = { layer.selectedSpriteIndex }
      end
      local hasRemovable = false
      for _, idx in ipairs(selected) do
        local s = layer.items and layer.items[idx]
        if s and s.removed ~= true then
          hasRemovable = true
          break
        end
      end
      if hasRemovable then
        items[#items + 1] = {
          text = "Remove selected sprites",
          menuGroup = "spr_sheet_remove",
          enabled = true,
          callback = function()
            local MultiSelectController = require("controllers.input_support.multi_select_controller")
            local result = MultiSelectController.deleteSpriteSelection(
              context.win,
              context.layerIndex,
              self.undoRedo
            )
            if result and result.status then
              self:setStatus(result.status)
            end
          end,
        }
      end
    end
  end

  local win = context and context.win
  local layer = context and context.layer
  local li = context and context.layerIndex
  local romRaw = self.appEditState and self.appEditState.romRaw or nil
  -- Empty-space Reset/Revert apply to the whole sprite layer (menu says "all").
  if win and layer and layer.kind == "sprite" and type(li) == "number"
      and (win.kind == "oam_animation" or win.kind == "ppu_frame")
      and layerHasOamSpriteNeedingPositionReset(layer, romRaw) then
    items[#items + 1] = {
      text = "Reset position",
      menuGroup = "spr_sheet_reset",
      enabled = true,
      callback = function()
        local n = self:_resetOamLinkedSpritePositions(win, li, {
          indices = collectAllLayerSpriteIndices(layer),
        })
        if n <= 0 then
          self:setStatus("Sprites already at ROM positions")
        else
          self:setStatus((n == 1) and "Reset sprite position" or string.format("Reset %d sprite positions", n))
        end
      end,
    }
  end
  if win and layer and layer.kind == "sprite" and type(li) == "number"
      and (win.kind == "oam_animation" or win.kind == "ppu_frame")
      and layerHasRevertableOamSprite(layer) then
    items[#items + 1] = {
      text = "Revert all",
      menuGroup = "spr_sheet_reset",
      enabled = true,
      callback = function()
        local n = self:_revertOamLinkedSprites(win, li, {
          indices = collectAllLayerSpriteIndices(layer),
        })
        if n <= 0 then
          self:setStatus("Sprites already match base ROM OAM")
        else
          self:setStatus((n == 1) and "Reverted sprite to ROM OAM" or string.format("Reverted %d sprites to ROM OAM", n))
        end
      end,
    }
  end

  if win and layer and layer.kind == "sprite" then
    self:_appendGenerateSpriteSheetMenuItem(items, win)
  end

  if context and context.win and context.layerIndex then
    self:_appendJumpToLinkedPaletteMenuItem(items, context.win, context.layerIndex)
    self:_appendRemoveRomPaletteLinkMenuItem(items, context.win, context.layerIndex)
    self:_appendPasteContextMenuItem(items, context)
  end
  return items
end

function AppCoreController:showOamSpriteEmptySpaceContextMenu(win, layerIndex, x, y)
  return self:showSpriteEmptySpaceContextMenu(win, layerIndex, x, y)
end

function AppCoreController:showSpriteEmptySpaceContextMenu(win, layerIndex, x, y)
  if not (self.ppuTileContextMenu and type(x) == "number" and type(y) == "number") then
    return false
  end

  local context = self:_buildOamSpriteEmptySpaceContext(win, layerIndex)
  if not context then
    return false
  end
  local items = self:_buildOamSpriteEmptySpaceContextMenuItems(context)
  if not (type(items) == "table" and #items > 0) then
    return false
  end

  self:_hideAllContextMenus()
  local cx, cy = self:contentPointToCanvasPoint(x, y)
  self.ppuTileContextMenu:showAt(cx, cy, items)
  return self.ppuTileContextMenu:isVisible()
end

function AppCoreController:_buildTileLayerEmptySpaceContext(win, layerIndex, col, row)
  if not (win and WindowCaps.isStaticOrAnimationArt(win) and type(layerIndex) == "number") then
    return nil
  end
  local layer = win.getLayer and win:getLayer(layerIndex) or (win.layers and win.layers[layerIndex])
  if not (layer and layer.kind == "tile") then
    return nil
  end
  return {
    win = win,
    layerIndex = layerIndex,
    layer = layer,
    col = col,
    row = row,
  }
end

function AppCoreController:_buildTileLayerEmptySpaceContextMenuItems(context)
  local items = {}
  if context and context.win and type(context.layerIndex) == "number" then
    self:_appendJumpToLinkedPaletteMenuItem(items, context.win, context.layerIndex)
    self:_appendRemoveRomPaletteLinkMenuItem(items, context.win, context.layerIndex)
    self:_appendPasteContextMenuItem(items, context)
  end
  return items
end

function AppCoreController:showTileLayerEmptySpaceContextMenu(win, layerIndex, col, row, x, y)
  if not (self.ppuTileContextMenu and type(x) == "number" and type(y) == "number") then
    return false
  end

  local context = self:_buildTileLayerEmptySpaceContext(win, layerIndex, col, row)
  if not context then
    return false
  end
  local items = self:_buildTileLayerEmptySpaceContextMenuItems(context)
  if not (type(items) == "table" and #items > 0) then
    return false
  end

  self:_hideAllContextMenus()
  local cx, cy = self:contentPointToCanvasPoint(x, y)
  self.ppuTileContextMenu:showAt(cx, cy, items)
  return self.ppuTileContextMenu:isVisible()
end

function AppCoreController:showPpuFrameRangeModal(win)
  if not (self.ppuFrameRangeModal and win and win.kind == "ppu_frame") then
    return false
  end

  local layer = PpuRange.getPpuNametableLayer(win)
  local initialStart = (layer and type(layer.nametableStartAddr) == "number")
    and string.format("0x%06X", layer.nametableStartAddr) or ""
  local initialEnd = (layer and type(layer.nametableEndAddr) == "number")
    and string.format("0x%06X", layer.nametableEndAddr) or ""
  local romRaw = (self.appEditState and self.appEditState.romRaw) or ""
  local codec = (layer and layer.codec) or "konami"
  self.ppuFrameRangeModal:show({
    title = "Set nametable range",
    window = win,
    romRaw = romRaw,
    codec = codec,
    initialStartAddress = initialStart,
    initialEndAddress = initialEnd,
    onConfirm = function(startText, endText, targetWindow)
      local startAddr, startErr = Shared.parseHexAddress(startText)
      if not startAddr then
        self:setStatus(startErr)
        self:showToast("error", startErr)
        return false
      end

      local endAddr, endErr = Shared.parseHexAddress(endText)
      if not endAddr then
        self:setStatus(endErr)
        self:showToast("error", endErr)
        return false
      end

      if endAddr < startAddr then
        local message = "End address must be greater than or equal to start address"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end

      local targetLayer, targetLayerIndex = PpuRange.getPpuNametableLayer(targetWindow)
      if not targetLayer then
        local message = "PPU frame window is missing a tile layer"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end
      local beforeRangeState = PpuRange.snapshotPpuFrameRangeState(targetWindow, targetLayerIndex)

      targetLayer.codec = targetLayer.codec or "konami"
      targetLayer.nametableStartAddr = startAddr
      targetLayer.nametableEndAddr = endAddr
      local hydrated, hydrateErr = hydrateNametableLayerIfReady(self, targetWindow, targetLayer, targetLayerIndex)
      if not hydrated and targetWindow.invalidateNametableLayerCanvas then
        targetWindow:invalidateNametableLayerCanvas(targetLayerIndex)
      end
      if targetWindow.syncNametableLayerMetadata then
        targetWindow:syncNametableLayerMetadata()
      end
      if targetWindow.specializedToolbar and targetWindow.specializedToolbar.updateIcons then
        targetWindow.specializedToolbar:updateIcons()
      end
      local afterRangeState = PpuRange.snapshotPpuFrameRangeState(targetWindow, targetLayerIndex)
      if self.undoRedo and self.undoRedo.addPpuFrameRangeEvent
        and PpuRange.didPpuFrameRangeSettingsChange(beforeRangeState, afterRangeState)
      then
        self.undoRedo:addPpuFrameRangeEvent({
          type = "ppu_frame_range",
          win = targetWindow,
          layerIndex = targetLayerIndex,
          beforeState = beforeRangeState,
          afterState = afterRangeState,
        })
      end

      if hydrated then
        self:setStatus(string.format("Set nametable address range 0x%06X-0x%06X", startAddr, endAddr))
      else
        self:setStatus(string.format(
          "Set nametable address range 0x%06X-0x%06X (waiting: %s)",
          startAddr,
          endAddr,
          tostring(hydrateErr or "incomplete setup")
        ))
      end
      return true
    end,
  })

  return true
end

function AppCoreController:showPpuFramePatternRangeModal(win)
  if not (self.ppuFramePatternRangeModal and win and (win.kind == "ppu_frame" or win.kind == "pattern_table")) then
    return false
  end

  if win.kind == "pattern_table" then
    local SketchCanvasPackController = require("controllers.game_art.sketch_canvas_pack_controller")
    if SketchCanvasPackController.isSketchOwnedPatternTable(win, self.wm) then
      local message = SketchCanvasPackController.SKETCH_OWNED_PATTERN_TABLE_MSG
      self:setStatus(message)
      self:showToast("warning", message)
      return false
    end
  end

  local targetLayer
  if win.kind == "pattern_table" then
    targetLayer = win.layers and win.layers[1]
  else
    targetLayer = select(1, getPpuPatternTableTargetLayer(win))
  end
  if not targetLayer then
    local message = (win.kind == "pattern_table")
      and "Pattern table window is missing its tile layer"
      or "PPU frame window is missing a target tile layer"
    self:setStatus(message)
    self:showToast("error", message)
    return false
  end
  local existingPatternTable = type(targetLayer.patternTable) == "table" and targetLayer.patternTable or {}
  local existingRanges = type(existingPatternTable.ranges) == "table" and existingPatternTable.ranges or {}

  local lastRange = existingRanges[#existingRanges]
  local initialBank, initialPage, initialFrom, initialTo = PpuRange.patternRangeModalInitialValues(lastRange)
  initialBank = tostring(initialBank)
  initialFrom = tostring(initialFrom)
  initialTo = tostring(initialTo)

  self.ppuFramePatternRangeModal:show({
    title = "Add tile range",
    window = win,
    initialBank = initialBank,
    initialPage = initialPage,
    initialFrom = initialFrom,
    initialTo = initialTo,
    onConfirm = function(bankText, pageValue, fromText, toText, targetWindow)
      local isPatternOnly = (targetWindow and targetWindow.kind == "pattern_table")

      local function activatePatternLayerView()
        if isPatternOnly then
          return
        end
        if targetWindow and targetWindow.setPatternLayerSoloMode then
          targetWindow:setPatternLayerSoloMode(true)
        end
        if targetWindow and targetWindow.specializedToolbar and targetWindow.specializedToolbar.updateIcons then
          targetWindow.specializedToolbar:updateIcons()
        end
      end

      local layer, layerIndex
      if isPatternOnly then
        layer = targetWindow.layers and targetWindow.layers[1]
        layerIndex = 1
      else
        layer, layerIndex = getPpuPatternTableTargetLayer(targetWindow)
      end
      if not layer then
        local message = isPatternOnly
          and "Pattern table window is missing its tile layer"
          or "PPU frame window is missing a target tile layer"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end

      local bankIndex, bankErr = Shared.parsePositiveDecimalInteger(bankText, "Bank")
      if not bankIndex then
        self:setStatus(bankErr)
        self:showToast("error", bankErr)
        return false
      end
      local pageIndex = math.floor(tonumber(pageValue) or 1)
      if pageIndex ~= 1 and pageIndex ~= 2 then
        local message = "Page must be 1 or 2"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end
      local fromTile, fromErr = Shared.parseNonNegativeInteger(fromText, "From")
      if not fromTile then
        self:setStatus(fromErr)
        self:showToast("error", fromErr)
        return false
      end
      local toTile, toErr = Shared.parseNonNegativeInteger(toText, "To")
      if not toTile then
        self:setStatus(toErr)
        self:showToast("error", toErr)
        return false
      end
      if fromTile > 255 or toTile > 255 then
        local message = "From/To must be between 0 and 255"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end
      if toTile < fromTile then
        local message = "To must be greater than or equal to From"
        self:setStatus(message)
        self:showToast("error", message)
        return false
      end

      local beforeState = (not isPatternOnly) and PpuRange.snapshotPpuFrameRangeState(targetWindow, layerIndex) or nil
      layer.patternTable = type(layer.patternTable) == "table" and layer.patternTable or {}
      layer.patternTable.ranges = type(layer.patternTable.ranges) == "table" and layer.patternTable.ranges or {}
      local currentTotal = PpuRange.patternTableLogicalSize(layer.patternTable) or 0
      local span = (toTile - fromTile + 1)
      local parityOkModal, parityErrModal = PpuRange.patternTableAppendChrParityOk(layer, currentTotal, span)
      if not parityOkModal then
        local message = parityErrModal or "Pattern table tiling check failed"
        self:setStatus(message)
        self:showToast("error", message)
        activatePatternLayerView()
        return false
      end
      local nextTotal = currentTotal + span
      if nextTotal > 256 then
        local message = string.format("Range exceeds pattern table CHR capacity (%d/256 tiles)", nextTotal)
        self:setStatus(message)
        self:showToast("error", message)
        activatePatternLayerView()
        return false
      end
      local startChrTileIndex = (pageIndex == 2) and (256 + fromTile) or fromTile
      local endChrTileIndex = startChrTileIndex + span - 1
      layer.patternTable.ranges[#layer.patternTable.ranges + 1] = {
        bank = bankIndex,
        from = startChrTileIndex,
        to = endChrTileIndex,
      }
      if isPatternOnly then
        PatternTableDisplayController.populateTileLayerItemsFromPatternTable(targetWindow, 1, {
          tilesPool = self.appEditState and self.appEditState.tilesPool,
          ensureTiles = function(bankIdx)
            local st = self.appEditState
            if st and st.chrBanksBytes and st.chrBanksBytes[bankIdx] then
              BankViewController.ensureBankTiles(st, bankIdx)
            end
          end,
          appEditState = self.appEditState,
        })
        PatternTableDisplayController.invalidateConsumersUsingPatternTable(self, layer.patternTable)
        if targetWindow.invalidateNametableLayerCanvas then
          targetWindow:invalidateNametableLayerCanvas(layerIndex)
        end
      else
        local hydrated, hydrateErr = hydrateNametableLayerIfReady(self, targetWindow, layer, layerIndex)
        if not hydrated and targetWindow.invalidateNametableLayerCanvas then
          targetWindow:invalidateNametableLayerCanvas(layerIndex)
        end
        activatePatternLayerView()
        if targetWindow.patternLayerSoloMode == true then
          self:_ensurePpuPatternTableReferenceLayer({
            win = targetWindow,
            layer = layer,
            layerIndex = layerIndex,
          }, {
            keepActiveLayer = true,
            allowReferenceLayer = true,
          })
        end

        local hydratedNt = hydrated
        local hydrateErrNt = hydrateErr
        local totalNt = PpuRange.patternTableLogicalSize(layer.patternTable)
        if totalNt == 256 then
          self:showToast("success", "Pattern table ranges complete (256/256).")
        end
        if targetWindow.specializedToolbar and targetWindow.specializedToolbar.updateIcons then
          targetWindow.specializedToolbar:updateIcons()
        end

        local afterState = PpuRange.snapshotPpuFrameRangeState(targetWindow, layerIndex)
        if self.undoRedo and self.undoRedo.addPpuFrameRangeEvent
          and PpuRange.didPpuFrameRangeSettingsChange(beforeState, afterState)
        then
          self.undoRedo:addPpuFrameRangeEvent({
            type = "ppu_frame_range",
            win = targetWindow,
            layerIndex = layerIndex,
            beforeState = beforeState,
            afterState = afterState,
          })
        end

        if hydratedNt then
          self:setStatus(string.format(
            "Added tile range [%d..%d] bank %d page %d (%d/256)",
            fromTile,
            toTile,
            bankIndex,
            pageIndex,
            tonumber(totalNt) or 0
          ))
        else
          self:setStatus(string.format(
            "Added tile range [%d..%d] bank %d page %d (%d/256, waiting: %s)",
            fromTile,
            toTile,
            bankIndex,
            pageIndex,
            tonumber(totalNt) or 0,
            tostring(hydrateErrNt or "incomplete setup")
          ))
        end
        return true
      end

      local total = PpuRange.patternTableLogicalSize(layer.patternTable)
      if total == 256 then
        self:showToast("success", "Pattern table ranges complete (256/256).")
      end
      if targetWindow.specializedToolbar and targetWindow.specializedToolbar.updateIcons then
        targetWindow.specializedToolbar:updateIcons()
      end
      self:setStatus(string.format(
        "Added tile range [%d..%d] bank %d page %d (%d/256)",
        fromTile,
        toTile,
        bankIndex,
        pageIndex,
        tonumber(total) or 0
      ))
      return true
    end,
  })

  return true
end

function AppCoreController:applyPpuFrameRangeState(rangeState)
  if not (rangeState and rangeState.win and rangeState.win.kind == "ppu_frame") then
    return false
  end

  local win = rangeState.win
  local li = tonumber(rangeState.layerIndex) or select(2, PpuRange.getPpuNametableLayer(win)) or win.activeLayer or 1
  local layer = win.layers and win.layers[li] or nil
  local layerState = rangeState.layerState or nil
  if not (layer and layerState) then
    return false
  end

  win.cols = tonumber(rangeState.cols) or win.cols
  win.rows = tonumber(rangeState.rows) or win.rows
  win.nametableStart = rangeState.nametableStart
  win.nametableBytes = copyNumberArray(rangeState.nametableBytes)
  win.nametableAttrBytes = copyNumberArray(rangeState.nametableAttrBytes)
  win._romDecodedNametableAttrBytes = copyNumberArray(rangeState.romDecodedNametableAttrBytes)
  win._originalNametableBytes = copyNumberArray(rangeState.originalNametableBytes)
  win._originalNametableAttrBytes = copyNumberArray(rangeState.originalNametableAttrBytes)
  win._originalCompressedBytes = copyNumberArray(rangeState.originalCompressedBytes)
  win._tileSwaps = TableUtils.deepcopy(rangeState.tileSwapsMap)
  win.originalTotalByteNumber = rangeState.originalTotalByteNumber
  win._nametableOriginalSize = rangeState.nametableOriginalSize
  win._nametableCompressedSize = rangeState.nametableCompressedSize

  layer.kind = layerState.kind
  layer.mode = layerState.mode
  layer.codec = layerState.codec
  layer.nametableStartAddr = layerState.nametableStartAddr
  layer.nametableEndAddr = layerState.nametableEndAddr
  layer.relocateTo = layerState.relocateTo
  layer.noOverflowSupported = layerState.noOverflowSupported
  layer.patternTable = TableUtils.deepcopy(layerState.patternTable)
  layer.attrMode = layerState.attrMode
  layer.tileSwaps = TableUtils.deepcopy(layerState.tileSwaps)
  layer.items = {}

  -- Attribute undo/redo snapshots restore nametableAttrBytes, but hydrate prefers
  -- layer.userDefinedAttrs when present. Rebuild that hex only when the restored
  -- bytes differ from the ROM baseline (or when legacy snapshots lack a baseline).
  do
    local attrs = win.nametableAttrBytes
    if type(attrs) == "table" and #attrs >= 64 then
      local hexParts = {}
      for i = 1, 64 do
        local byteVal = tonumber(attrs[i]) or 0x00
        if byteVal < 0 then byteVal = 0x00 elseif byteVal > 255 then byteVal = 255 end
        hexParts[i] = string.format("%02x", byteVal)
      end
      local currentHex = table.concat(hexParts, "")
      local romHex = nil
      local romAttrs = win._romDecodedNametableAttrBytes
      if type(romAttrs) == "table" and #romAttrs >= 64 then
        local romParts = {}
        for i = 1, 64 do
          local byteVal = tonumber(romAttrs[i]) or 0x00
          if byteVal < 0 then byteVal = 0x00 elseif byteVal > 255 then byteVal = 255 end
          romParts[i] = string.format("%02x", byteVal)
        end
        romHex = table.concat(romParts, "")
      end
      if not romHex or currentHex ~= romHex then
        layer.userDefinedAttrs = currentHex
      else
        layer.userDefinedAttrs = nil
      end
    else
      layer.userDefinedAttrs = nil
    end
  end

  local state = self.appEditState or {}
  if state.chrBanksBytes and type(layer.patternTable) == "table" and type(layer.patternTable.ranges) == "table" then
    local ensuredBanks = {}
    for _, range in ipairs(layer.patternTable.ranges) do
      PpuRange.foreachBankInPatternRange(range, function(bankIndex)
        local b = tonumber(bankIndex)
        if b and b >= 1 and not ensuredBanks[b] and state.chrBanksBytes[b] then
          ensuredBanks[b] = true
          BankViewController.ensureBankTiles(state, b)
        end
      end)
    end
  end

  if NametableTilesController.extractPaletteNumbersFromAttributes then
    NametableTilesController.extractPaletteNumbersFromAttributes(win, layer, win.cols, win.rows)
  end

  local hydrated, _ = hydrateNametableLayerIfReady(self, win, layer, li)
  if not hydrated and win.invalidateNametableLayerCanvas then
    win:invalidateNametableLayerCanvas(li)
  end

  -- Keep runtime pattern-table reference layer in sync when pattern solo mode is active.
  if self._ensurePpuPatternTableReferenceLayer
    and type(layer.patternTable) == "table"
    and win.patternLayerSoloMode == true
  then
    self:_ensurePpuPatternTableReferenceLayer({
      win = win,
      layer = layer,
      layerIndex = li,
    }, {
      keepActiveLayer = true,
      allowReferenceLayer = true,
    })
  elseif win.removePatternReferenceLayers then
    win:removePatternReferenceLayers(li)
  end

  if win.syncNametableLayerMetadata then
    win:syncNametableLayerMetadata()
  end
  if win.specializedToolbar and win.specializedToolbar.updateIcons then
    win.specializedToolbar:updateIcons()
  end

  -- Live palette/tile edits peer-sync via updateCompressedBytesInROM; undo/redo
  -- restores only the event window and must sync siblings that share the range.
  if NametableTilesController.syncPeerPpuFrameNametableWindows then
    local tilesPool = self.appEditState and self.appEditState.tilesPool
    NametableTilesController.syncPeerPpuFrameNametableWindows(win, layer, {
      tilesPool = tilesPool,
      wm = self.wm,
    })
  end

  return true
end

function AppCoreController:_refreshPatternTableWindowLayer(dstWin, layerIndex)
  if not WindowCaps.isPatternTable(dstWin) then
    return false
  end
  layerIndex = math.floor(tonumber(layerIndex) or 1)
  local layerRef = dstWin.layers and dstWin.layers[layerIndex]
  if not (layerRef and layerRef.kind == "tile") then
    return false
  end
  PatternTableDisplayController.populateTileLayerItemsFromPatternTable(dstWin, layerIndex, {
    tilesPool = self.appEditState and self.appEditState.tilesPool,
    ensureTiles = function(bankIdx)
      local st = self.appEditState
      if st and st.chrBanksBytes and st.chrBanksBytes[bankIdx] then
        BankViewController.ensureBankTiles(st, bankIdx)
      end
    end,
    appEditState = self.appEditState,
  })
  PatternTableDisplayController.invalidateConsumersUsingPatternTable(self, layerRef.patternTable)
  if dstWin.invalidateTileLayerCanvas then
    dstWin:invalidateTileLayerCanvas(layerIndex)
  end
  if dstWin.specializedToolbar and dstWin.specializedToolbar.updateIcons then
    dstWin.specializedToolbar:updateIcons()
  end
  return true
end

--- Restore standalone pattern-table window tile mapping from a persisted snapshot (undo/redo).
--- @param opts? { applyTileLayerMode?: boolean, tileLayerMode?: any }
function AppCoreController:applyPatternTableWindowPatternSnapshot(dstWin, layerIndex, patternTableSnapshot, opts)
  if not WindowCaps.isPatternTable(dstWin) then
    return false
  end
  layerIndex = math.floor(tonumber(layerIndex) or 1)
  local layerRef = dstWin.layers and dstWin.layers[layerIndex]
  if not (layerRef and layerRef.kind == "tile") then
    return false
  end
  layerRef.patternTable = TableUtils.deepcopy(patternTableSnapshot)
  if opts and opts.applyTileLayerMode then
    layerRef.mode = opts.tileLayerMode
  end
  local ok = self:_refreshPatternTableWindowLayer(dstWin, layerIndex)
  local total = select(1, PpuRange.patternTableLogicalSize(layerRef.patternTable))
  if type(total) == "number" then
    self:setStatus(string.format("Pattern table: %d/256 CHR slots", total))
  end
  return ok
end

--- Append CHR/ROM grouped selection as pattern-table ranges (drag-drop). Validates like the Add tile range modal.
function AppCoreController:applyChrTileGroupToPatternTableWindow(dstWin, drag)
  if not (WindowCaps.isPatternTable(dstWin) and drag and drag.tileGroup and drag.srcWin) then
    return false
  end

  local SketchCanvasPackController = require("controllers.game_art.sketch_canvas_pack_controller")
  if SketchCanvasPackController.isSketchOwnedPatternTable(dstWin, self.wm) then
    local message = SketchCanvasPackController.SKETCH_OWNED_PATTERN_TABLE_MSG
    self:setStatus(message)
    self:showToast("warning", message)
    return false
  end

  local layerIndex = 1
  local layer = dstWin.layers and dstWin.layers[layerIndex]
  if not (layer and layer.kind == "tile") then
    local message = "Pattern table window is missing its tile layer"
    self:setStatus(message)
    self:showToast("error", message)
    return false
  end

  local plannedRanges, addCount, planErr = PpuRange.planPatternRangesFromChrTileGroup(
    drag.srcWin,
    drag.srcLayer or 1,
    drag.tileGroup
  )
  if planErr then
    self:setStatus(planErr)
    self:showToast("error", planErr)
    return false
  end
  if not (plannedRanges and #plannedRanges > 0 and type(addCount) == "number" and addCount > 0) then
    local message = "No CHR tiles to add"
    self:setStatus(message)
    self:showToast("error", message)
    return false
  end

  layer.patternTable = type(layer.patternTable) == "table" and layer.patternTable or {}
  layer.patternTable.ranges = type(layer.patternTable.ranges) == "table" and layer.patternTable.ranges or {}

  local beforeUndoRanges = TableUtils.deepcopy(layer.patternTable)

  local currentTotal, cerr = PpuRange.patternTableLogicalSize(layer.patternTable)
  if cerr then
    self:setStatus(cerr)
    self:showToast("error", cerr)
    return false
  end

  local previewLayerForParity = PpuRange.patternTableLayerEffectiveForChrDropPreview(layer, drag.srcWin)
  local parityOk, parityErr = PpuRange.patternTableAppendChrParityOk(previewLayerForParity, currentTotal, addCount)
  if not parityOk then
    self:setStatus(parityErr)
    self:showToast("error", parityErr or "")
    return false
  end

  local nextTotal = currentTotal + addCount
  if nextTotal > 256 then
    local message = string.format("Range exceeds pattern table CHR capacity (%d/256 tiles)", nextTotal)
    self:setStatus(message)
    self:showToast("error", message)
    return false
  end

  for ri, rng in ipairs(plannedRanges) do
    local verr = PpuRange.validatePatternRangeAppendShape(rng, ri)
    if verr then
      self:setStatus(verr)
      self:showToast("error", verr)
      return false
    end
  end

  local modeBeforeSync = layer.mode
  local modeSynced = PpuRange.syncPatternTableTileLayerModeToChr(drag.srcWin, layer)
  if modeSynced then
    self:_refreshPatternTableWindowLayer(dstWin, layerIndex)
  end

  for _, rng in ipairs(plannedRanges) do
    layer.patternTable.ranges[#layer.patternTable.ranges + 1] = TableUtils.deepcopy(rng)
  end

  self:_refreshPatternTableWindowLayer(dstWin, layerIndex)

  if self.undoRedo and type(self.undoRedo.addPatternTableAppendEvent) == "function" then
    local ev = {
      type = "pattern_table_append",
      win = dstWin,
      layerIndex = layerIndex,
      beforePatternTable = beforeUndoRanges,
      afterPatternTable = TableUtils.deepcopy(layer.patternTable),
    }
    if modeSynced then
      ev.patternTableTileModes = {
        before = modeBeforeSync,
        after = layer.mode,
      }
    end
    self.undoRedo:addPatternTableAppendEvent(ev)
  end

  local total = select(1, PpuRange.patternTableLogicalSize(layer.patternTable))
  if total == 256 then
    self:showToast("success", "Pattern table ranges complete (256/256).")
  end

  self:setStatus(string.format("Appended %d CHR tile(s) to pattern table (%d/256)", addCount, tonumber(total) or 0))
  return true
end

local function chrBankCount(app)
  local banks = app and app.appEditState and app.appEditState.chrBanksBytes
  if type(banks) ~= "table" then
    return 0
  end
  local n = #banks
  if n > 0 then
    return n
  end
  local maxBank = 0
  for k, v in pairs(banks) do
    if type(k) == "number" and v ~= nil and k > maxBank then
      maxBank = k
    end
  end
  return maxBank
end

local function collectOamSpriteMenuTargets(win, layer, itemIndex)
  local SpriteController = require("controllers.sprite.sprite_controller")
  local indices = SpriteController.getSelectedSpriteIndices(layer)
  local includesClicked = false
  for _, idx in ipairs(indices) do
    if idx == itemIndex then
      includesClicked = true
      break
    end
  end
  if not includesClicked or #indices == 0 then
    indices = { itemIndex }
  end
  local sprites = {}
  local layerItems = layer and layer.items or {}
  for _, idx in ipairs(indices) do
    local sprite = layerItems[idx]
    if sprite and sprite.removed ~= true then
      sprites[#sprites + 1] = sprite
    end
  end
  return sprites, indices
end

local function spriteHasBankOverride(sprite)
  return sprite and type(sprite.bankOverride) == "number" and sprite.bankOverride >= 1
end

function AppCoreController:_oamSpriteSelectionHasBankOverride(win, layer, itemIndex)
  local sprites = collectOamSpriteMenuTargets(win, layer, itemIndex)
  if #sprites == 0 then
    return false
  end
  for _, sprite in ipairs(sprites) do
    if not spriteHasBankOverride(sprite) then
      return false
    end
  end
  return true
end

function AppCoreController:_defaultSpriteBankOverrideSpinnerValue(sprite)
  if spriteHasBankOverride(sprite) then
    return sprite.bankOverride - 1
  end
  local topRef = sprite and sprite.topRef
  local bank = topRef and tonumber(topRef._bankIndex) or tonumber(sprite and sprite.bank)
  if type(bank) == "number" and bank >= 1 then
    return math.floor(bank) - 1
  end
  return 0
end

function AppCoreController:_defaultSpriteBankOverridePage(sprite)
  if sprite and sprite.pageOverride == 2 then
    return 2
  end
  if sprite and sprite.pageOverride == 1 then
    return 1
  end
  local topRef = sprite and sprite.topRef
  local tileIndex = topRef and tonumber(topRef.index)
  if type(tileIndex) == "number" and tileIndex >= 256 then
    return 2
  end
  return 1
end

local function hydrateSpriteBankOverridePreview(app, layer, sprites)
  local SpriteController = require("controllers.sprite.sprite_controller")
  local state = app and app.appEditState or {}
  local onlySprites = {}
  for _, sprite in ipairs(sprites or {}) do
    onlySprites[sprite] = true
  end
  SpriteController.hydrateSpriteLayer(layer, {
    romRaw = state.romRaw or "",
    tilesPool = state.tilesPool,
    appEditState = state,
    keepWorld = true,
    onlySprites = onlySprites,
  })
end

function AppCoreController:_beginSpriteBankOverridePreview(win, layerIndex, itemIndex)
  local layer = win and win.layers and win.layers[layerIndex]
  if not (layer and layer.kind == "sprite") then
    self._spriteBankOverridePreview = nil
    return
  end
  local sprites = collectOamSpriteMenuTargets(win, layer, itemIndex)
  self._spriteBankOverridePreview = {
    win = win,
    layerIndex = layerIndex,
    layer = layer,
    sprites = sprites,
  }
end

function AppCoreController:_previewSpriteBankOverride(spinnerBank, page)
  local preview = self._spriteBankOverridePreview
  if not (preview and preview.layer) then
    return
  end
  local bankOverride = math.floor(tonumber(spinnerBank) or 0) + 1
  local pageOverride = (tonumber(page) == 2) and 2 or 1
  for _, sprite in ipairs(preview.sprites or {}) do
    sprite._bankOverridePreview = bankOverride
    sprite._pageOverridePreview = pageOverride
  end
  hydrateSpriteBankOverridePreview(self, preview.layer, preview.sprites)
end

function AppCoreController:_endSpriteBankOverridePreview()
  local preview = self._spriteBankOverridePreview
  self._spriteBankOverridePreview = nil
  if not (preview and preview.layer) then
    return
  end
  for _, sprite in ipairs(preview.sprites or {}) do
    sprite._bankOverridePreview = nil
    sprite._pageOverridePreview = nil
  end
  hydrateSpriteBankOverridePreview(self, preview.layer, preview.sprites)
end

function AppCoreController:_applySpriteBankOverride(win, layerIndex, itemIndex, bankOverride, pageOverride)
  if not (win and (win.kind == "ppu_frame" or win.kind == "oam_animation")) then
    return 0
  end
  local layer = win.layers and win.layers[layerIndex]
  if not (layer and layer.kind == "sprite") then
    return 0
  end

  local sprites = collectOamSpriteMenuTargets(win, layer, itemIndex)
  if #sprites == 0 then
    return 0
  end

  local normalized = nil
  local normalizedPage = nil
  if type(bankOverride) == "number" then
    normalized = math.floor(bankOverride)
    if normalized < 1 then
      normalized = nil
    else
      normalizedPage = (tonumber(pageOverride) == 2) and 2 or 1
    end
  end

  local actions = {}
  local changed = 0
  for _, sprite in ipairs(sprites) do
    local beforeBank = sprite.bankOverride
    local beforePage = sprite.pageOverride
    if beforeBank ~= normalized or beforePage ~= normalizedPage then
      sprite.bankOverride = normalized
      sprite.pageOverride = normalizedPage
      changed = changed + 1
      actions[#actions + 1] = {
        win = win,
        layerIndex = layerIndex,
        sprite = sprite,
        before = { bankOverride = beforeBank, pageOverride = beforePage },
        after = { bankOverride = normalized, pageOverride = normalizedPage },
      }
    end
  end

  if changed <= 0 then
    return 0
  end

  local SpriteController = require("controllers.sprite.sprite_controller")
  local state = self.appEditState or {}
  SpriteController.hydrateSpriteLayer(layer, {
    romRaw = state.romRaw or "",
    tilesPool = state.tilesPool,
    appEditState = state,
    keepWorld = true,
  })

  if self.undoRedo and self.undoRedo.addDragEvent then
    self.undoRedo:addDragEvent({
      type = "sprite_drag",
      mode = "bank_override",
      actions = actions,
    })
  end
  if self.markUnsaved then
    self:markUnsaved("sprite_bank_override")
  end
  return changed
end

function AppCoreController:showSpriteBankOverrideModal(win, layerIndex, itemIndex)
  if not (self.spriteBankOverrideModal and win and (win.kind == "ppu_frame" or win.kind == "oam_animation")) then
    return false
  end
  local layer = win.layers and win.layers[layerIndex]
  if not (layer and layer.kind == "sprite") then
    return false
  end
  local bankCount = chrBankCount(self)
  if bankCount < 1 then
    self:setStatus("No CHR banks available")
    return false
  end

  local sprites = collectOamSpriteMenuTargets(win, layer, itemIndex)
  local clicked = layer.items and layer.items[itemIndex]
  local targetSprite = clicked or sprites[1]
  local initialBank = self:_defaultSpriteBankOverrideSpinnerValue(targetSprite)
  local initialPage = self:_defaultSpriteBankOverridePage(targetSprite)
  local maxBank = bankCount - 1
  if initialBank > maxBank then
    initialBank = maxBank
  end

  self:_beginSpriteBankOverridePreview(win, layerIndex, itemIndex)
  self.spriteBankOverrideModal:show({
    title = "Override bank index",
    initialBank = initialBank,
    initialPage = initialPage,
    maxBank = maxBank,
    onChange = function(spinnerBank, page)
      self:_previewSpriteBankOverride(spinnerBank, page)
    end,
    onCancel = function()
      self:_endSpriteBankOverridePreview()
    end,
    onConfirm = function(spinnerBank, page)
      self:_endSpriteBankOverridePreview()
      local bankOverride = math.floor(tonumber(spinnerBank) or 0) + 1
      local pageOverride = (tonumber(page) == 2) and 2 or 1
      local changed = self:_applySpriteBankOverride(win, layerIndex, itemIndex, bankOverride, pageOverride)
      local pageLabel = (pageOverride == 2) and "Two" or "One"
      if changed <= 0 then
        self:setStatus("Sprite bank override already set")
      elseif changed == 1 then
        self:setStatus(string.format("Overrode sprite bank index to %d, page %s", spinnerBank, pageLabel))
      else
        self:setStatus(string.format("Overrode %d sprite bank indexes to %d, page %s", changed, spinnerBank, pageLabel))
      end
      return true
    end,
  })
  return true
end

end

