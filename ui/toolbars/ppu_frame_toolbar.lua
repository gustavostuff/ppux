-- ppu_frame_toolbar.lua
-- Toolbar for PPU frame windows: layer navigation, add/remove, layer counter

local ToolbarBase = require("ui.toolbars.toolbar_base")
local images = require("images")
local colors = require("app_colors")
local AnimationWindowUndo = require("controllers.input_support.animation_window_undo")
local StatusHelpers = require("utils.status_helpers")
local LoveCompat = require("utils.love_compat")

local PPUFrameToolbar = {}
PPUFrameToolbar.__index = PPUFrameToolbar
setmetatable(PPUFrameToolbar, { __index = ToolbarBase })

local function getNametableLayer(window)
  if not (window and window.layers) then return nil end
  local fallback = nil
  for _, layer in ipairs(window.layers) do
    if layer and layer.kind == "tile" and layer._runtimePatternTableRefLayer ~= true then
      fallback = fallback or layer
      if type(layer.nametableStartAddr) == "number" and type(layer.nametableEndAddr) == "number" then
        return layer
      end
    end
  end
  return fallback
end

--- Add/Remove sprite uses the first sprite layer. Drawing and layer switching
--- include every sprite layer on the frame.
local function frameHasTextLayer(window)
  if window and window.getTextLayer then
    return window:getTextLayer() ~= nil
  end
  if not (window and window.layers) then
    return false
  end
  for _, layer in ipairs(window.layers) do
    if layer and layer.kind == "text" then
      return true
    end
  end
  return false
end

local function getFirstSpriteLayer(window)
  if not (window and window.layers) then return nil, nil end
  for i, layer in ipairs(window.layers) do
    if layer and layer.kind == "sprite" then
      return layer, i
    end
  end
  return nil, nil
end

local function clamp(value, minValue, maxValue)
  value = math.floor(tonumber(value) or 0)
  if value < minValue then return minValue end
  if value > maxValue then return maxValue end
  return value
end

local function getLayerDisplayProgress(window)
  if not window then return 0, 0 end
  if window.getAllowedLayerIndicesForNavigation then
    local allowed = window:getAllowedLayerIndicesForNavigation() or {}
    local total = #allowed
    if total <= 0 then
      return 0, 0
    end
    local active = window:getActiveLayerIndex() or 1
    local pos = 1
    for i, idx in ipairs(allowed) do
      if idx == active then
        pos = i
        break
      end
    end
    return pos, total
  end
  local current = window:getActiveLayerIndex() or 1
  local total = window:getLayerCount() or 0
  return current, total
end

function PPUFrameToolbar.new(window, ctx, windowController)
  local self = setmetatable(ToolbarBase.new(window, {}), PPUFrameToolbar)
  
  self.ctx = ctx
  self.windowController = windowController
  
  -- Get header dimensions
  local hx, hy, hw, hh = window:getHeaderRect()
  self.h = hh  -- Toolbar height matches header height
  
  -- Layer counter label (N/M format) - rendered in window content area
  self.layerLabel = self:addLabel("", self.h * 3, function()
    if not self.window then return "0/0" end
    local current, total = getLayerDisplayProgress(self.window)
    return string.format("%d/%d", current, total)
  end)
  self.layerLabel.renderInContent = true
  
  -- Previous layer button (down icon)
  self:addButton(images.icons.chrome.icon_down, function()
    self:_onPrevLayer()
  end, "Previous layer")
  
  -- Next layer button (up icon)
  self:addButton(images.icons.chrome.icon_up, function()
    self:_onNextLayer()
  end, "Next layer")

  self.rangeButton = self:addButton(images.icons.actions.icon_nametable_range, function()
    self:_onConfigureRange()
  end, "Set start and end addresses for nametable")

  self.editTextButton = self:addButton(images.icons.actions.edit, function()
    self:_onEditText()
  end, "Edit text lines")

  self.addSpriteButton = self:addButton(images.icons.actions.icon_add_sprite, function()
    self:_onAddSprite()
  end, "Add a sprite on sprite layer")

  self.toggleOriginGuidesButton = self:addButton(images.icons.actions.icon_dotted_lines, function()
    self:_onToggleOriginGuides()
  end, "Toggle origin guides")

  self:updateRangeButton()
  self:updateEditTextButton()
  self:updateSpriteButton()
  self:updateOriginButtons()
  
  -- Update position
  self:updatePosition()
  
  return self
end

-- Handle previous layer
function PPUFrameToolbar:_onPrevLayer()
  if not self.window then return end
  
  self.window:prevLayer()
  self:updateOriginButtons()
  if self.triggerLayerLabelFlash then self:triggerLayerLabelFlash() end
  
  if self.window.isPatternTableInteractionLocked then
    local layerIdx = self.window:getActiveLayerIndex() or self.window.activeLayer or 1
    local locked, reason = self.window:isPatternTableInteractionLocked(layerIdx)
    if locked and reason then
      StatusHelpers.setStatus(self.ctx, reason)
    end
  end
end

-- Handle next layer
function PPUFrameToolbar:_onNextLayer()
  if not self.window then return end
  
  self.window:nextLayer()
  self:updateOriginButtons()
  if self.triggerLayerLabelFlash then self:triggerLayerLabelFlash() end
  
  if self.window.isPatternTableInteractionLocked then
    local layerIdx = self.window:getActiveLayerIndex() or self.window.activeLayer or 1
    local locked, reason = self.window:isPatternTableInteractionLocked(layerIdx)
    if locked and reason then
      StatusHelpers.setStatus(self.ctx, reason)
    end
  end
end

function PPUFrameToolbar:_onConfigureRange()
  local app = self.ctx and self.ctx.app or nil
  if app and app.showPpuFrameRangeModal then
    app:showPpuFrameRangeModal(self.window)
  end
end

function PPUFrameToolbar:_onEditText()
  local win = self.window
  if not win then
    return
  end
  local app = self.ctx and self.ctx.app or nil
  if app and app.showTextEditorLinesModal then
    app:showTextEditorLinesModal(win)
  end
end

local function normalizeSpriteMode(mode)
  return (mode == "8x16") and "8x16" or "8x8"
end

function PPUFrameToolbar:_getActiveSpriteLayer()
  if not self.window then return nil, nil end
  local activeIndex = self.window:getActiveLayerIndex() or self.window.activeLayer or 1
  local activeLayer = self.window.layers and self.window.layers[activeIndex] or nil
  if activeLayer and activeLayer.kind == "sprite" then
    activeLayer.items = activeLayer.items or {}
    activeLayer.originX = clamp(activeLayer.originX or 0, 0, 255)
    activeLayer.originY = clamp(activeLayer.originY or 0, 0, 239)
    return activeLayer, activeIndex
  end
  return nil, nil
end

function PPUFrameToolbar:_ensureSpriteLayer(mode, createIfMissing, targetWindow)
  local window = targetWindow or self.window
  if not window then return nil, nil, false end

  local activeIndex = window:getActiveLayerIndex()
  local activeLayer = window.layers and window.layers[activeIndex] or nil
  if activeLayer and activeLayer.kind == "sprite" then
    activeLayer.items = activeLayer.items or {}
    return activeLayer, activeIndex, false
  end

  local existingLayer, existingIndex = getFirstSpriteLayer(window)
  if existingLayer then
    existingLayer.items = existingLayer.items or {}
    if window.setActiveLayerIndex then
      window:setActiveLayerIndex(existingIndex)
    else
      window.activeLayer = existingIndex
    end
    return existingLayer, existingIndex, false
  end

  if createIfMissing == false then
    return nil, nil, false
  end

  local spriteMode = normalizeSpriteMode(mode)
  local newIndex = window:addLayer({
    name = "Sprites",
    kind = "sprite",
    mode = spriteMode,
    originX = 0,
    originY = 0,
  })
  local newLayer = window.layers and window.layers[newIndex] or nil
  if newLayer then
    newLayer.items = newLayer.items or {}
  end
  if window.setActiveLayerIndex then
    window:setActiveLayerIndex(newIndex)
  else
    window.activeLayer = newIndex
  end
  self:updateSpriteButton()
  return newLayer, newIndex, true
end

function PPUFrameToolbar:_onAddSprite()
  if not self.window then return end

  -- Shift+click: remove the sprite layer entirely (after confirm).
  local _, spriteLayerIndex = getFirstSpriteLayer(self.window)
  if LoveCompat.isShiftDown() and spriteLayerIndex then
    self:_promptRemoveSpriteLayer()
    return
  end

  local spriteLayer = self:_ensureSpriteLayer(nil, false)
  local app = self.ctx and self.ctx.app or nil
  if not spriteLayer then
    if app and app.showPpuFrameSpriteLayerModeModal then
      local opened = app:showPpuFrameSpriteLayerModeModal(self.window, {
        onConfirm = function(spriteMode, targetWindow)
          local layer = self:_ensureSpriteLayer(spriteMode, true, targetWindow)
          if not layer then
            StatusHelpers.setStatus(self.ctx, "Could not create sprite layer")
            return false
          end
          return true
        end,
      })
      if opened ~= false then
        return
      end
    end

    local fallbackLayer = self:_ensureSpriteLayer("8x8", true)
    if fallbackLayer and app and app.showPpuFrameAddSpriteModal then
      app:showPpuFrameAddSpriteModal(self.window)
      return
    end
  end

  spriteLayer = self:_ensureSpriteLayer(nil, false)
  if not spriteLayer then
    StatusHelpers.setStatus(self.ctx, "Could not resolve a sprite layer")
    return
  end

  if app and app.showPpuFrameAddSpriteModal then
    app:showPpuFrameAddSpriteModal(self.window)
  end
end

function PPUFrameToolbar:_promptRemoveSpriteLayer()
  if not self.window then
    return
  end
  local _, spriteLayerIndex = getFirstSpriteLayer(self.window)
  if not spriteLayerIndex then
    StatusHelpers.setStatus(self.ctx, "No sprite layer to remove")
    return
  end
  if (self.window:getLayerCount() or 0) <= 1 then
    StatusHelpers.setStatus(self.ctx, "Cannot remove the last layer")
    return
  end

  local app = self.ctx and self.ctx.app
  local modal = app and app.confirmModal
  if not (modal and modal.show) then
    self:_onRemoveSpriteLayer()
    return
  end

  modal:show({
    title = "Confirm action",
    message = "Remove the sprite layer entirely?",
    yesText = "Remove",
    noText = "Cancel",
    onYes = function()
      self:_onRemoveSpriteLayer()
    end,
  })
end

--- Remove the PPU frame's sprite layer (first sprite layer), with undo support.
function PPUFrameToolbar:_onRemoveSpriteLayer()
  if not self.window then
    return
  end

  local _, spriteIndex = getFirstSpriteLayer(self.window)
  if not spriteIndex then
    StatusHelpers.setStatus(self.ctx, "No sprite layer to remove")
    return
  end

  local numLayers = self.window:getLayerCount()
  if numLayers <= 1 then
    StatusHelpers.setStatus(self.ctx, "Cannot remove the last layer")
    return
  end

  self:_removeLayerAtIndex(spriteIndex, { toastLabel = "sprite layer" })
end

function PPUFrameToolbar:_removeLayerAtIndex(layerIndex, opts)
  opts = opts or {}
  if not self.window or type(layerIndex) ~= "number" then
    return false
  end

  local numLayers = self.window:getLayerCount() or 0
  if numLayers <= 1 then
    StatusHelpers.setStatus(self.ctx, "Cannot remove the last layer")
    return false
  end
  if layerIndex < 1 or layerIndex > numLayers then
    return false
  end

  local removedLayer = self.window.layers[layerIndex]
  local removedKind = removedLayer and removedLayer.kind or nil

  local app = self.ctx and self.ctx.app
  local undoRedo = app and app.undoRedo
  local snapBefore = AnimationWindowUndo.snapshot(self.window)

  local activeIdx = self.window:getActiveLayerIndex() or self.window.activeLayer or 1
  table.remove(self.window.layers, layerIndex)
  if self.window.selectedByLayer then
    self.window.selectedByLayer[layerIndex] = nil
    for li = layerIndex, #self.window.layers do
      self.window.selectedByLayer[li] = self.window.selectedByLayer[li + 1]
    end
    self.window.selectedByLayer[#self.window.layers + 1] = nil
  end

  if activeIdx == layerIndex then
    -- Prefer another remaining layer (usually the nametable).
    if activeIdx > #self.window.layers then
      self.window.activeLayer = #self.window.layers
    else
      self.window.activeLayer = math.max(1, activeIdx - 1)
    end
  elseif activeIdx > layerIndex then
    self.window.activeLayer = activeIdx - 1
  end
  if self.window.activeLayer > #self.window.layers then
    self.window.activeLayer = #self.window.layers
  end
  if self.window.activeLayer < 1 then
    self.window.activeLayer = 1
  end
  self.window.selected = self.window.selectedByLayer and self.window.selectedByLayer[self.window.activeLayer] or nil
  if self.window.updateLayerOpacities then
    self.window:updateLayerOpacities()
  end

  if not getFirstSpriteLayer(self.window) then
    self.window.showSpriteOriginGuides = false
  end

  local snapAfter = AnimationWindowUndo.snapshot(self.window)
  if undoRedo and undoRedo.addAnimationWindowStateEvent and not AnimationWindowUndo.snapshotsEqual(snapBefore, snapAfter) then
    undoRedo:addAnimationWindowStateEvent({
      type = "animation_window_state",
      win = self.window,
      beforeState = snapBefore,
      afterState = snapAfter,
    })
  end

  if self.ctx and self.ctx.showToast then
    local title = tostring((self.window and self.window.title) or "Untitled")
    local label = (opts.toastLabel)
      or ((removedKind == "sprite") and "sprite layer" or "layer")
    self.ctx.showToast("warning", string.format("Removed %s from %s", label, title))
  end

  self:updateSpriteButton()
  self:updateOriginButtons()
  return true
end

function PPUFrameToolbar:_onToggleOriginGuides()
  if not self.window then return end
  local _, spriteIdx = getFirstSpriteLayer(self.window)
  if not spriteIdx then
    return
  end
  self.window.showSpriteOriginGuides = not (self.window.showSpriteOriginGuides == true)
  self:updateOriginButtons()
end

-- Handle add layer
function PPUFrameToolbar:_onAddLayer()
  if not self.window then return end
  
  self.window:addLayer({
    name = "Layer " .. (#self.window.layers + 1),
  })
  
end

-- Handle remove active layer (legacy / tests). Prefer _onRemoveSpriteLayer for Shift+Add sprite.
function PPUFrameToolbar:_onRemoveLayer()
  if not self.window then return end

  local numLayers = self.window:getLayerCount()
  if numLayers <= 1 then
    StatusHelpers.setStatus(self.ctx, "Cannot remove the last layer")
    return
  end

  local activeIdx = self.window:getActiveLayerIndex()
  self:_removeLayerAtIndex(activeIdx)
end

-- Empty updateIcons method
function PPUFrameToolbar:updateIcons()
  self:updateRangeButton()
  self:updateEditTextButton()
  self:updateSpriteButton()
  self:updateOriginButtons()
end

function PPUFrameToolbar:updateEditTextButton()
  if not self.editTextButton then
    return
  end
  local hasText = frameHasTextLayer(self.window)
  self.editTextButton.icon = images.icons.actions.edit or self.editTextButton.icon
  self.editTextButton.hidden = not hasText
  self.editTextButton.enabled = hasText
  self.editTextButton.tooltip = "Edit text lines"
end

function PPUFrameToolbar:updateRangeButton()
  if not self.rangeButton then return end
  self.rangeButton.icon = images.icons.actions.icon_nametable_range or self.rangeButton.icon
  self.rangeButton.enabled = true
  self.rangeButton.bgColor = nil
  self.rangeButton.contentColor = colors.white
  self.rangeButton.tooltip = "Set start and end addresses for nametable"
end

function PPUFrameToolbar:updateSpriteButton()
  if not self.addSpriteButton then return end
  self.addSpriteButton.icon = images.icons.actions.icon_add_sprite or self.addSpriteButton.icon
  local _, spriteLayerIndex = getFirstSpriteLayer(self.window)
  local removeMode = LoveCompat.isShiftDown() and spriteLayerIndex ~= nil
  if removeMode then
    self.addSpriteButton.bgColor = colors.red
    self.addSpriteButton.contentColor = colors.white
    self.addSpriteButton.tooltip = "Remove sprite layer entirely"
  else
    self.addSpriteButton.bgColor = nil
    self.addSpriteButton.contentColor = nil
    if spriteLayerIndex then
      self.addSpriteButton.tooltip = "Add a sprite on sprite layer"
    else
      self.addSpriteButton.tooltip = "Create sprite layer"
    end
  end
end

function PPUFrameToolbar:updateOriginButtons()
  local _, spriteLayerIndex = getFirstSpriteLayer(self.window)
  local hasSpriteLayer = spriteLayerIndex ~= nil

  if self.toggleOriginGuidesButton then
    local guidesOn = self.window and self.window.showSpriteOriginGuides == true
    local enabledGuides = hasSpriteLayer and guidesOn
    self.toggleOriginGuidesButton.icon = images.icons.actions.icon_dotted_lines or self.toggleOriginGuidesButton.icon
    self.toggleOriginGuidesButton.enabled = hasSpriteLayer
    self.toggleOriginGuidesButton.hidden = not hasSpriteLayer
    if enabledGuides then
      self.toggleOriginGuidesButton.bgColor = nil
    else
      self.toggleOriginGuidesButton.bgColor = colors.gray20
    end
    self.toggleOriginGuidesButton.tooltip = guidesOn
      and "Hide sprite origin guides"
      or "Show sprite origin guides"
  end

end

return PPUFrameToolbar
