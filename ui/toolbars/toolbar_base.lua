-- toolbar_base.lua
-- Base class for all toolbars

local colors = require("app_colors")
local Button = require("ui.button")
local UiScale = require("ui.ui_scale")
local Text = require("utils.text_utils")

local images = require("images")
local DebugController = require("controllers.dev.debug_controller")
local SpaceHighlightController = require("controllers.window.space_highlight_controller")
local WindowCaps = require("controllers.window.window_capabilities")
local Timer = require("utils.timer_utils")
local AppTopToolbarController = require("controllers.app.app_top_toolbar_controller")
local LoveCompat = require("utils.love_compat")

local ToolbarBase = {}
ToolbarBase.__index = ToolbarBase

-- Outside gap (screen px) used as viewport inset when clamping attached toolbars.
local TOOLBAR_OUTSIDE_GAP = 1

local function specializedToolbarIsFocused(self)
  local win = self.window
  local wm = self.windowController
  if not win or not wm then
    return false
  end
  if win._captureSkipToolbar == true then
    return false
  end
  if wm.windowIsFocused then
    return wm:windowIsFocused(win)
  end
  return wm.getFocus and win == wm:getFocus()
end

local function resolveCanvasWidth(app)
  if app and app.canvas and type(app.canvas.getWidth) == "function" then
    local w = app.canvas:getWidth()
    if type(w) == "number" and w > 0 then
      return w
    end
  end
  local ok, ResolutionController = pcall(require, "controllers.app.resolution_controller")
  if ok and ResolutionController then
    local w = ResolutionController.canvasWidth
    if type(w) == "number" and w > 0 then
      return w
    end
  end
  if love and love.graphics and love.graphics.getWidth then
    local w = love.graphics.getWidth()
    if type(w) == "number" and w > 0 then
      return w
    end
  end
  return nil
end

local _layerLabelId = 0

local function isButtonVisible(button)
  return button and button.hidden ~= true
end

--- Use Appearance "Text/Icons" on focused chrome unless the button uses a semantic fill (yellow/green).
local function shouldUseChromeTextTint(button)
  if not button then
    return false
  end
  -- Semantic fills keep default icon color (white); skip Appearance chrome tint.
  if button.bgColor == colors.yellow
    or button.bgColor == colors.green
    or button.bgColor == colors.red
    or button.bgColor == colors.gray20
  then
    return false
  end
  if button.skipChromeTextTint == true then
    return false
  end
  if button.contentColor == colors.black then
    return false
  end
  return button.contentColor == nil or button.contentColor == colors.white
end

local function drawRoundedToolbarStencil(x, y, w, h)
  if w <= 0 or h <= 0 then
    return false
  end
  love.graphics.stencil(function()
    love.graphics.rectangle("fill", x, y, w, h, 2, 2)
  end, "replace", 1, true)
  love.graphics.setStencilTest("greater", 0)
  return true
end

--- App-bar dock strip (Detached Window Toolbar): match sharp rectangular scissor; no rounded stencil.
local function drawSharpToolbarStencil(x, y, w, h)
  if w <= 0 or h <= 0 then
    return false
  end
  love.graphics.stencil(function()
    love.graphics.rectangle("fill", x, y, w, h)
  end, "replace", 1, true)
  love.graphics.setStencilTest("greater", 0)
  return true
end

--- Tight pixel scissor so translucent hover underlays / rounded-rect AA cannot affect
--- content or other windows beside this toolbar strip.
function ToolbarBase.beginClipForToolbarRect(x, y, w, h)
  local ix = math.floor(tonumber(x) or 0)
  local iy = math.floor(tonumber(y) or 0)
  local iw = math.max(0, math.floor(tonumber(w) or 0))
  local ih = math.max(0, math.floor(tonumber(h) or 0))
  if iw < 1 or ih < 1 then
    return false
  end
  love.graphics.push("all")
  love.graphics.intersectScissor(ix, iy, iw, ih)
  return true
end

function ToolbarBase.endClipForToolbarRect(pushed)
  if pushed then
    love.graphics.pop()
  end
end

function ToolbarBase.new(window, data)
  data = data or {}
  _layerLabelId = _layerLabelId + 1
  local layerLabelShowDuration = 1.0
  local layerLabelFadeDuration = 1.0
  local itemCountLabelShowDuration = 0.0
  local itemCountLabelFadeDuration = 1.0
  if type(data.layerLabelShowDuration) == "number" then
    layerLabelShowDuration = data.layerLabelShowDuration
  end
  if type(data.layerLabelFadeDuration) == "number" then
    layerLabelFadeDuration = data.layerLabelFadeDuration
  end
  if type(data.itemCountLabelShowDuration) == "number" then
    itemCountLabelShowDuration = data.itemCountLabelShowDuration
  end
  if type(data.itemCountLabelFadeDuration) == "number" then
    itemCountLabelFadeDuration = data.itemCountLabelFadeDuration
  end

  local self = setmetatable({
    window = window,  -- Reference to the window this toolbar belongs to
    x = data.x or 0,
    y = data.y or 0,
    w = data.w or 0,
    h = data.h or 0,
    visible = data.visible ~= false,  -- Default to visible
    enabled = data.enabled ~= false,  -- Default to enabled
    buttons = {},  -- Array of button objects
    labels = {},   -- Array of label objects
    pressedButton = nil,  -- Track which button is currently pressed
    layerLabelMarkName = "layerLabel_" .. tostring(_layerLabelId),
    layerLabelOverrideText = nil,
    layerLabelShowDuration = layerLabelShowDuration,
    layerLabelFadeDuration = layerLabelFadeDuration,
    itemCountLabelMarkName = "itemCountLabel_" .. tostring(_layerLabelId),
    itemCountLabelShowDuration = itemCountLabelShowDuration,
    itemCountLabelFadeDuration = itemCountLabelFadeDuration,
    itemCountLabelSpaceDown = false,
    rowHeight = data.rowHeight or 0,
    buttonsPerRow = tonumber(data.buttonsPerRow) or nil,
    useButtonRows = (data.useButtonRows ~= false),
    _layoutRowWidths = {},
    _verticalLayout = false,
    _verticalReserveW = nil,
    _layoutCenterWidth = nil,
  }, ToolbarBase)
  
  return self
end

function ToolbarBase:_resolveButtonRow(button, visibleIndex)
  if self.useButtonRows == false then
    local buttonsPerRow = tonumber(self.buttonsPerRow) or 0
    if buttonsPerRow > 0 then
      return math.floor((visibleIndex - 1) / buttonsPerRow) + 1
    end
    return 1
  end

  if button and tonumber(button.toolbarRow) then
    return math.max(1, math.floor(tonumber(button.toolbarRow)))
  end

  local buttonsPerRow = tonumber(self.buttonsPerRow) or 0
  if buttonsPerRow > 0 then
    return math.floor((visibleIndex - 1) / buttonsPerRow) + 1
  end

  return 1
end

function ToolbarBase:_getRowHeight(fallbackHeight)
  local rowHeight = tonumber(self.rowHeight) or 0
  if rowHeight <= 0 then
    rowHeight = tonumber(fallbackHeight) or 0
  end
  return rowHeight
end

function ToolbarBase:_getButtonRowCount()
  local visibleCount = 0
  local maxRow = 1
  for _, button in ipairs(self.buttons) do
    if isButtonVisible(button) then
      visibleCount = visibleCount + 1
      local row = self:_resolveButtonRow(button, visibleCount)
      if row > maxRow then
        maxRow = row
      end
    end
  end

  if visibleCount <= 0 then
    return 1
  end
  return maxRow
end

function ToolbarBase:_getToolbarHeight(fallbackHeight)
  local rowHeight = self:_getRowHeight(fallbackHeight)
  local rowCount = self:_getButtonRowCount()
  if rowHeight <= 0 then
    return tonumber(fallbackHeight) or 0
  end
  return rowHeight * rowCount
end

-- Y for a window-attached strip: just above the title bar, or just below it when
-- the above slot would enter the app top bar. Never on top of the title bar.
local function attachedToolbarY(headerY, headerH, toolbarH, minY)
  local gap = TOOLBAR_OUTSIDE_GAP
  local aboveY = math.floor(headerY - toolbarH - gap)
  local headerBottom = math.floor(headerY + headerH)
  if aboveY >= minY then
    return aboveY
  end
  local belowY = headerBottom + gap
  if belowY < minY and minY >= headerBottom then
    return minY
  end
  return belowY
end

-- Update toolbar position based on window header.
-- Specialized toolbars sit above the title bar. When that would run into the app
-- top bar, they move below the title bar instead of covering its buttons.
-- Header toolbars (right-aligned) override this method.
function ToolbarBase:updatePosition()
  if not self.window then
    return
  end

  local dock = self._dockLayout
  if dock and type(dock.leftX) == "number" and type(dock.topY) == "number" then
    self._verticalLayout = false
    self._layoutCenterWidth = nil
    self._verticalReserveW = nil
    local rowH = self:_getRowHeight(dock.rowHeight or dock.topY)
    self.rowHeight = rowH
    self.h = self:_getToolbarHeight(rowH)
    self.y = dock.topY
    self:_layoutButtons()
    return
  end

  local app = rawget(_G, "ctx") and _G.ctx.app
  local wnd = self.window
  wnd._toolbarInsetLeft = 0
  wnd._toolbarInsetRight = 0
  wnd._toolbarInsetTop = 0
  wnd._toolbarInsetBottom = 0

  if app and app.separateToolbar == true then
    self._verticalLayout = false
    self._layoutCenterWidth = nil
    self._verticalReserveW = nil
    return
  end

  local wm = self.windowController
  if not wm or not specializedToolbarIsFocused(self) then
    self._verticalLayout = false
    self._layoutCenterWidth = nil
    self._verticalReserveW = nil
    return
  end

  local hy, hh = 0, 0
  if type(wnd.getHeaderRect) == "function" then
    local _hx, headerY, _hw, headerH = wnd:getHeaderRect()
    hy, hh = headerY, headerH
  end

  self._verticalLayout = false
  self._layoutCenterWidth = nil
  self._verticalReserveW = nil
  self.rowHeight = self:_getRowHeight(hh)
  self.h = self:_getToolbarHeight(hh)
  -- Without an app (unit mocks), do not invent a top-bar floor.
  local minY = 0
  if app then
    minY = AppTopToolbarController.getContentOffsetY(app) + TOOLBAR_OUTSIDE_GAP
  end
  self.y = attachedToolbarY(hy, hh, self.h, minY)
  self:_layoutButtons()
  self:_clampAttachedToolbarHorizontally(app)
end

--- Keep the drawn strip inside the canvas with TOOLBAR_OUTSIDE_GAP on left/right.
function ToolbarBase:_clampAttachedToolbarHorizontally(app)
  if self._dockLayout then
    return
  end
  local canvasW = resolveCanvasWidth(app)
  if not canvasW then
    return
  end

  local gap = TOOLBAR_OUTSIDE_GAP
  local drawW = math.max(0, math.floor(tonumber(self.w) or 0))
  local drawLeft = math.floor((tonumber(self.x) or 0) - 1)
  local minLeft = gap
  local maxRight = canvasW - gap
  local maxLeft = maxRight - drawW
  local clampedLeft = drawLeft
  if maxLeft < minLeft then
    -- Strip wider than the usable span: pin to the left inset.
    clampedLeft = minLeft
  else
    if clampedLeft < minLeft then
      clampedLeft = minLeft
    elseif clampedLeft > maxLeft then
      clampedLeft = maxLeft
    end
  end

  local dx = clampedLeft - drawLeft
  if dx == 0 then
    return
  end

  self.x = math.floor((tonumber(self.x) or 0) + dx)
  for _, button in ipairs(self.buttons) do
    if button.setPosition then
      button:setPosition((button.x or 0) + dx, button.y or 0)
    else
      button.x = (button.x or 0) + dx
    end
  end
  for _, label in ipairs(self.labels) do
    if not label.renderInContent then
      label.x = (label.x or 0) + dx
    end
  end
end

function ToolbarBase:_layoutButtonsVertical(placement, bx, by, bw, bh, hh)
  local gap = TOOLBAR_OUTSIDE_GAP
  local rowHeight = self:_getRowHeight(hh)
  local colW = rowHeight
  for _, button in ipairs(self.buttons) do
    if isButtonVisible(button) then
      colW = math.max(colW, button.w)
    end
  end
  for _, label in ipairs(self.labels) do
    if not label.renderInContent then
      colW = math.max(colW, label.width)
    end
  end

  local xLeft
  if placement == "left" then
    xLeft = bx - gap - colW
  else
    xLeft = bx + bw + gap
  end
  xLeft = math.floor(xLeft)

  local labelStackH = 0
  for _, label in ipairs(self.labels) do
    if not label.renderInContent then
      labelStackH = labelStackH + rowHeight
    end
  end
  local btnStackH = 0
  for _, button in ipairs(self.buttons) do
    if isButtonVisible(button) then
      btnStackH = btnStackH + button.h
    end
  end
  local totalStackH = labelStackH + btnStackH
  local y0 = math.floor(by + math.max(0, (bh - totalStackH) * 0.5))
  local curY = y0

  for _, label in ipairs(self.labels) do
    if not label.renderInContent then
      label.x = xLeft
      label.y = curY
      label.h = rowHeight
      curY = curY + rowHeight
    end
  end

  for _, button in ipairs(self.buttons) do
    if isButtonVisible(button) then
      button:setPosition(xLeft, curY)
      curY = curY + button.h
    end
  end

  self.w = colW
  self.h = math.max(0, math.floor(curY - y0))
  self.x = math.floor(xLeft + 1)
  self.y = y0
  self._layoutRowWidths = { [1] = colW }
  self._verticalReserveW = nil
end

-- Add a button to the toolbar
function ToolbarBase:addButton(icon, action, tooltip, opts)
  opts = opts or {}
  local buttonSize = self:_getRowHeight(self.h)
  local button = Button.new({
    icon = icon,  -- Image object
    action = action,  -- Function to call when clicked
    tooltip = tooltip or "",
    x = 0,  -- Will be set by layout
    y = 0,
    w = opts.w or buttonSize,
    h = opts.h or buttonSize,
    bgColor = opts.bgColor,
    bgAlpha = opts.bgAlpha,
    transparent = opts.transparent,
    -- Square hover fill; ToolbarBase:draw clips with rounded stencil + scissor.
    underlayCornerRadius = 0,
  })
  button.toolbarRow = tonumber(opts.row) or nil

  table.insert(self.buttons, button)
  self:_layoutButtons()
  
  return button
end

function ToolbarBase:addTextButton(text, action, tooltip, opts)
  opts = opts or {}
  local buttonSize = self:_getRowHeight(self.h)
  local button = Button.new({
    text = text or "",
    action = action,
    tooltip = tooltip or "",
    x = 0,
    y = 0,
    w = opts.w or buttonSize,
    h = opts.h or buttonSize,
    bgColor = opts.bgColor,
    bgAlpha = opts.bgAlpha,
    transparent = opts.transparent,
    textAlign = opts.textAlign,
    contentPaddingX = opts.contentPaddingX,
    contentPaddingRight = opts.contentPaddingRight,
    -- Square hover fill; ToolbarBase:draw clips with rounded stencil + scissor.
    underlayCornerRadius = 0,
  })
  button.toolbarRow = tonumber(opts.row) or nil

  table.insert(self.buttons, button)
  self:_layoutButtons()
  return button
end

-- Add a label to the toolbar
function ToolbarBase:addLabel(text, width, updateFn)
  local rowHeight = self:_getRowHeight(self.h)
  local label = {
    text = text or "",
    width = width or rowHeight * 2,  -- Default width is 2x button size
    updateFn = updateFn,  -- Optional function to update text dynamically
    x = 0,  -- Will be set by layout
    y = 0,
    h = rowHeight,  -- Label height = toolbar row height
    renderInContent = false,  -- If true, label will be drawn in window content instead of toolbar
  }
  
  table.insert(self.labels, label)
  self:_layoutButtons()
  
  return label
end

-- Layout buttons and labels (labels on top row, buttons can wrap into multiple rows)
function ToolbarBase:_layoutButtons()
  if not self.window then return end

  local dock = self._dockLayout
  local hx, hy, hw, hh
  if dock and type(dock.leftX) == "number" and type(dock.topY) == "number" then
    hx = dock.leftX + 1
    hy = dock.topY
    hh = tonumber(dock.rowHeight) or 24
  else
    hx, hy, hw, hh = self.window:getHeaderRect()
  end
  local rowHeight = self:_getRowHeight(hh)

  local totalLabelWidth = 0
  for _, label in ipairs(self.labels) do
    if not label.renderInContent then
      totalLabelWidth = totalLabelWidth + label.width
      label.h = rowHeight
    end
  end

  local visibleIndex = 0
  local rowWidths = {}
  local rowCount = 1
  for _, button in ipairs(self.buttons) do
    if isButtonVisible(button) then
      visibleIndex = visibleIndex + 1
      local rowIndex = self:_resolveButtonRow(button, visibleIndex)
      rowWidths[rowIndex] = (rowWidths[rowIndex] or 0) + button.w
      if rowIndex > rowCount then
        rowCount = rowIndex
      end
    end
  end

  local totalWidth = totalLabelWidth + (rowWidths[1] or 0)
  for rowIndex = 2, rowCount do
    totalWidth = math.max(totalWidth, rowWidths[rowIndex] or 0)
  end
  self._layoutRowWidths = rowWidths

  -- Window-attached toolbars: center in the window header. Detached dock strip (app top bar slot,
  -- CHR full-canvas bar): left-align at dock.leftX (3px after quick actions; see app_top_toolbar).
  -- Drawing uses self.x - 1 as the left edge, so self.x = contentLeft + 1.
  local headerW = tonumber(self._layoutCenterWidth) or tonumber(hw) or 0
  local contentLeft
  if dock and type(dock.leftX) == "number" and type(dock.topY) == "number" then
    contentLeft = dock.leftX
  else
    contentLeft = hx + math.floor((headerW - totalWidth) / 2)
  end

  local itemY = self.y or hy
  local topRowX = contentLeft
  local labelEndX = topRowX

  for _, label in ipairs(self.labels) do
    if not label.renderInContent then
      label.x = labelEndX
      label.y = itemY
      labelEndX = labelEndX + label.width
    end
  end

  visibleIndex = 0
  local currentRowIndex = 1
  local currentRowX = labelEndX
  for _, button in ipairs(self.buttons) do
    if isButtonVisible(button) then
      visibleIndex = visibleIndex + 1
      local rowIndex = self:_resolveButtonRow(button, visibleIndex)
      if rowIndex ~= currentRowIndex then
        currentRowIndex = rowIndex
        currentRowX = (rowIndex == 1) and labelEndX or contentLeft
      end
      local rowY = itemY + ((rowIndex - 1) * rowHeight)
      button:setPosition(currentRowX, rowY)
      currentRowX = currentRowX + button.w
    end
  end

  self.x = contentLeft + 1
  self.w = totalWidth
end

-- Check if a point is inside the toolbar chrome (full strip bounds, matching draw).
-- Uses the whole bar so hover/clicks cannot fall through gaps onto window content.
function ToolbarBase:contains(px, py)
  if not self.visible then return false end

  -- For specialized toolbars, check if window is focused
  if not self.window or not self.windowController then return false end
  local isFocused = (self.window == self.windowController:getFocus())
  if not isFocused then return false end

  local drawX = math.floor((tonumber(self.x) or 0) - 1)
  local drawY = math.floor(tonumber(self.y) or 0)
  local drawW = math.max(0, math.floor(tonumber(self.w) or 0))
  local drawH = math.max(0, math.floor(tonumber(self.h) or 0))
  if drawW <= 0 or drawH <= 0 then
    return false
  end
  return px >= drawX and px <= drawX + drawW and py >= drawY and py <= drawY + drawH
end

-- Get button at a point
function ToolbarBase:getButtonAt(px, py)
  if not self:contains(px, py) then return nil end
  
  for _, button in ipairs(self.buttons) do
    if isButtonVisible(button) and button:contains(px, py) then
      return button
    end
  end
  
  return nil
end

function ToolbarBase:getTooltipAt(px, py)
  local btn = self:getButtonAt(px, py)
  if not btn then return nil end
  if not btn.tooltip or btn.tooltip == "" then return nil end
  return {
    text = btn.tooltip,
    immediate = (btn.tooltipImmediate == true),
    key = btn,
  }
end

-- Get label at a point
function ToolbarBase:getLabelAt(px, py)
  if not self:contains(px, py) then return nil end
  
  for _, label in ipairs(self.labels) do
    if px >= label.x and px <= label.x + label.width and
       py >= label.y and py <= label.y + label.h then
      return label
    end
  end
  
  return nil
end

-- Handle mouse press
function ToolbarBase:mousepressed(x, y, button)
  if not self.enabled or not self.visible then
    DebugController.log("info", "UI", "ToolbarBase:mousepressed - toolbar not enabled/visible (enabled: %s, visible: %s)", tostring(self.enabled), tostring(self.visible))
    return false
  end
  
  -- For specialized toolbars, check if window is focused
  if not self.window or not self.windowController then return false end
  local isFocused = (self.window == self.windowController:getFocus())
  if not isFocused then return false end
  
  -- Update position before checking (toolbar might have moved)
  self:updateIcons()
  self:updatePosition()
  
  DebugController.log("info", "UI", "ToolbarBase:mousepressed - mouse: (%.1f, %.1f), toolbar: (%.1f, %.1f, %.1f, %.1f), button: %d", x, y, self.x, self.y, self.w, self.h, button)
  DebugController.log("info", "UI", "ToolbarBase:contains? %s", tostring(self:contains(x, y)))
  
  local btn = self:getButtonAt(x, y)
  if btn and button == 1 then
    DebugController.log("info", "UI", "ToolbarBase:mousepressed - button found! x: %.1f, y: %.1f, w: %.1f, h: %.1f", btn.x, btn.y, btn.w, btn.h)
    btn.pressed = true
    self.pressedButton = btn  -- Remember which button was pressed
    return true  -- Consume the event
  end
  
  -- Check if click is on a label - consume the event to prevent focus loss
  local label = self:getLabelAt(x, y)
  if label and button == 1 then
    DebugController.log("info", "UI", "ToolbarBase:mousepressed - label clicked, consuming event to maintain focus")
    return true  -- Consume the event to prevent focus loss
  end

  DebugController.log("info", "UI", "ToolbarBase:mousepressed - no button found. Button count: %d", #self.buttons)
  for i, b in ipairs(self.buttons) do
    if isButtonVisible(b) then
      DebugController.log("info", "UI", "  Button %d: (%.1f, %.1f, %.1f, %.1f)", i, b.x, b.y, b.w, b.h)
    end
  end

  self.pressedButton = nil
  -- Empty chrome still consumes so events do not hit window content under a clamped strip.
  if self:contains(x, y) then
    return true
  end
  return false
end

-- Handle mouse release
function ToolbarBase:mousereleased(x, y, button)
  if not self.enabled or not self.visible then
    DebugController.log("info", "UI", "ToolbarBase:mousereleased - toolbar not enabled/visible")
    return false
  end
  
  -- Update position before checking (toolbar might have moved)
  self:updateIcons()
  self:updatePosition()
  
  DebugController.log("info", "UI", "ToolbarBase:mousereleased - mouse: (%.1f, %.1f), pressedButton: %s, button: %d", x, y, self.pressedButton and "set" or "nil", button)
  
  -- If we have a pressed button tracked, only trigger on release inside the same button.
  if self.pressedButton and button == 1 then
    local pressedBtn = self.pressedButton
    local releasedInside = pressedBtn:contains(x, y)
    DebugController.log("info", "UI", "ToolbarBase:mousereleased - pressed button release inside? %s", tostring(releasedInside))
    pressedBtn.pressed = false
    self.pressedButton = nil
    
    -- Trigger the action only when the mouse is released over the same button.
    if releasedInside and pressedBtn.action then
      DebugController.log("info", "UI", "ToolbarBase:mousereleased - calling button action")
      pressedBtn.action()
      DebugController.log("info", "UI", "ToolbarBase:mousereleased - button action completed")
    elseif not releasedInside then
      DebugController.log("info", "UI", "ToolbarBase:mousereleased - release outside button, action canceled")
    else
      DebugController.log("info", "UI", "ToolbarBase:mousereleased - button has no action!")
    end
    
    -- Reset all button states
    for _, b in ipairs(self.buttons) do
      b.pressed = false
    end
    return true  -- Consume the event
  end
  
  DebugController.log("info", "UI", "ToolbarBase:mousereleased - no pressed button or wrong button (%d)", button)

  -- Reset pressed state for all buttons
  for _, b in ipairs(self.buttons) do
    b.pressed = false
  end
  self.pressedButton = nil

  -- Do not consume empty-chrome releases: press already ate the event, and
  -- swallowing release here blocks deferred context menus (palette link handle).
  return false
end

-- Handle mouse move (for hover state)
function ToolbarBase:mousemoved(x, y)
  if not self.enabled or not self.visible then return false end
  
  -- For specialized toolbars, check if window is focused
  if not self.window or not self.windowController then return false end
  local isFocused = (self.window == self.windowController:getFocus())
  if not isFocused then 
    -- Clear hover states if not focused
    for _, b in ipairs(self.buttons) do
      b.hovered = false
    end
    return false
  end

  self:updateIcons()
  self:updatePosition()
  local btn = self:getButtonAt(x, y)
  
  -- Update hover states
  for _, b in ipairs(self.buttons) do
    b.hovered = (b == btn)
  end
  
  return btn ~= nil
end

-- Draw the toolbar
function ToolbarBase:draw()
  if not self.visible then return end
  
  -- Check if window is focused (specialized toolbars only show when focused)
  if not specializedToolbarIsFocused(self) then return end
  
  -- Update position before drawing (this also re-layouts buttons)
  self:updateIcons()
  self:updatePosition()
  
  local drawX = math.floor((tonumber(self.x) or 0) - 1)
  local drawY = math.floor(tonumber(self.y) or 0)
  local drawW = math.max(0, math.floor(tonumber(self.w) or 0))
  local drawH = math.max(0, math.floor(tonumber(self.h) or 0))
  local dockedOnAppStrip = self._dockLayout ~= nil
  local usingStencil = dockedOnAppStrip
    and drawSharpToolbarStencil(drawX, drawY, drawW, drawH)
    or drawRoundedToolbarStencil(drawX, drawY, drawW, drawH)

  local clipPushed = ToolbarBase.beginClipForToolbarRect(drawX, drawY, drawW, drawH)

  local function drawToolbarContents()
    -- Draw background only behind occupied row spans.
    local focusedColor = colors:focusedChromeColor()
    love.graphics.setColor(focusedColor)
    local rowHeight = self:_getRowHeight(self.h)
    local rowWidths = self._layoutRowWidths or {}
    local drewRow = false
    if self._verticalLayout then
      love.graphics.rectangle("fill", drawX, drawY, drawW, drawH)
      drewRow = true
    else
      for rowIndex, rowWidth in pairs(rowWidths) do
        if rowWidth and rowWidth > 0 then
          local bgWidth = rowWidth
          if rowIndex == 1 then
            local labelWidth = 0
            for _, label in ipairs(self.labels) do
              if not label.renderInContent then
                labelWidth = labelWidth + label.width
              end
            end
            bgWidth = labelWidth + rowWidth
          end
          bgWidth = math.floor(bgWidth)
          love.graphics.rectangle("fill",
            drawX,
            drawY + math.floor((rowIndex - 1) * rowHeight),
            bgWidth,
            rowHeight
          )
          drewRow = true
        end
      end
    end
    if not drewRow then
      love.graphics.rectangle("fill", drawX, drawY, drawW, drawH)
    end

    local chromeInk = colors:chromeTextIconsColorNonFocused()
    love.graphics.setColor(chromeInk[1], chromeInk[2], chromeInk[3], chromeInk[4] or 1)

    -- Update label text if update function is provided
    for _, label in ipairs(self.labels) do
      if label.updateFn then
        label.text = label.updateFn() or label.text or ""
      end
    end

    -- Draw labels first (skip labels that render in content area)
    for _, label in ipairs(self.labels) do
      if not label.renderInContent then
        self:_drawLabel(label)
      end
    end

    -- Draw buttons (focused chrome strip: tint icons/text from Appearance)
    for _, button in ipairs(self.buttons) do
      if isButtonVisible(button) then
        local prevIr = button.iconRespectTheme
        local prevCc = button.contentColor
        local prevLit = button.literalContentColor
        if shouldUseChromeTextTint(button) then
          local hot = button.enabled ~= false
            and (button.hovered or button.pressed or button.focused)
          button.contentColor = hot and colors:chromeTextIconsColorFocused()
            or colors:chromeTextIconsColorNonFocused()
          button.literalContentColor = true
        end
        button.iconRespectTheme = false
        button:draw()
        button.iconRespectTheme = prevIr
        button.contentColor = prevCc
        button.literalContentColor = prevLit
      end
    end
  end

  drawToolbarContents()
  ToolbarBase.endClipForToolbarRect(clipPushed)
  if usingStencil then
    love.graphics.setStencilTest()
  end
end

-- Draw a label
function ToolbarBase:_drawLabel(label)
  local x, y, w, h = label.x, label.y, label.width, label.h
  
  -- All labels get gray10 background with exact size 45x13
  local labelW = 45
  local labelH = 15
  
  local labelX = x + (w - labelW) / 2  -- Center horizontally within allocated width
  local labelY = y + (h - labelH) / 2  -- Center vertically
  
  local textColor = colors:chromeTextIconsColorNonFocused()
  local literal = true
  if self.window and self.windowController and self.windowController.getFocus then
    if self.windowController:getFocus() ~= self.window then
      textColor = colors.textPrimary or textColor
      literal = false
    else
      textColor = colors:chromeTextIconsColorNonFocused()
    end
  else
    textColor = colors:chromeTextIconsColorNonFocused()
  end

  love.graphics.setColor(textColor[1], textColor[2], textColor[3], textColor[4] or 1)
  -- Draw label text (centered within the box)
  if label.text and label.text ~= "" then
    local font = love.graphics.getFont()
    local textW = font:getWidth(label.text)
    local textH = font:getHeight()
    local textX = labelX + (labelW - textW) / 2  -- Center horizontally
    local textY = labelY + (labelH - textH) / 2  -- Center vertically
    Text.print(label.text, textX, textY, { color = textColor, literalColor = literal })
  end
  
  love.graphics.setColor(colors.white)
end

-- Note: Button drawing is now handled by Button:draw() method in ui/button.lua

-- Draw layer label in window content area (called from Window:draw)
function ToolbarBase:drawLayerLabelInContent()
  -- Layer/item labels rendered over window content are intentionally disabled:
  -- these overlays obstruct editing and the same information is shown in status.
  return
end

function ToolbarBase:triggerLayerLabelFlash(options)
  if type(options) == "string" then
    self.layerLabelOverrideText = options
  elseif type(options) == "table" then
    if options.text ~= nil then
      self.layerLabelOverrideText = options.text
    elseif options.clearOverride ~= false then
      self.layerLabelOverrideText = nil
    end
  else
    self.layerLabelOverrideText = nil
  end

  Timer.mark(self.layerLabelMarkName)
end

function ToolbarBase:triggerLayerLabelTextFlash(text)
  if type(text) ~= "string" or text == "" then return end
  self:triggerLayerLabelFlash({ text = text })
end

local function windowShowsAllContent(win)
  if not win or win._collapsed == true then
    return false
  end
  local cols = math.max(1, math.floor(tonumber(win.cols) or 1))
  local rows = math.max(1, math.floor(tonumber(win.rows) or 1))
  local visibleCols = tonumber(win.visibleCols) or cols
  local visibleRows = tonumber(win.visibleRows) or rows
  return visibleCols >= cols and visibleRows >= rows
end

local function headerExpandAllowed(win)
  if not win or WindowCaps.isAnyPaletteWindow(win) then
    return false
  end
  return not windowShowsAllContent(win)
end

function ToolbarBase:updateCollapseIcon()
  if not self.collapseButton or not self.window then
    return
  end
  local chrome = images.icons and images.icons.chrome
  if not chrome then
    return
  end
  local expandMode = LoveCompat.isShiftDown() and not WindowCaps.isAnyPaletteWindow(self.window)
  if expandMode then
    self.collapseButton.icon = chrome.icon_expand or self.collapseButton.icon
    self.collapseButton.tooltip = "Expand window"
    self.collapseButton.enabled = headerExpandAllowed(self.window)
    return
  end
  self.collapseButton.enabled = true
  if self.window._collapsed then
    self.collapseButton.icon = chrome.icon_down or self.collapseButton.icon
  else
    self.collapseButton.icon = chrome.icon_up or self.collapseButton.icon
  end
  self.collapseButton.tooltip = "Collapse window"
end

function ToolbarBase:_onExpand()
  local win = self.window
  if not headerExpandAllowed(win) then
    return
  end
  local wm = self.windowController
  if wm and type(wm.expandWindow) == "function" then
    wm:expandWindow(win)
  else
    if win._collapsed == true then
      win._collapsed = false
    end
    if type(win.expandContent) == "function" then
      win:expandContent()
    end
  end
  self:updateCollapseIcon()
end

function ToolbarBase:_onCollapse()
  if not self.window then
    return
  end
  if LoveCompat.isShiftDown() and not WindowCaps.isAnyPaletteWindow(self.window) then
    self:_onExpand()
    return
  end
  self.window._collapsed = not self.window._collapsed
  self:updateCollapseIcon()
end

-- Empty updateIcons method - can be overridden by subclasses to update button icons
function ToolbarBase:updateIcons()
  -- Default implementation does nothing
end

--- Opts for context menus opened from a toolbar button (keeps the root menu off the button).
function ToolbarBase.menuOptsFromButton(btn)
  if not btn then
    return nil
  end
  return {
    anchorRect = {
      x = math.floor(tonumber(btn.x) or 0),
      y = math.floor(tonumber(btn.y) or 0),
      w = math.floor(tonumber(btn.w) or 0),
      h = math.floor(tonumber(btn.h) or 0),
    },
  }
end

return ToolbarBase
