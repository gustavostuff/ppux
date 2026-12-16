local colors = require("app_colors")
local images = require("images")
local UiScale = require("ui.ui_scale")
local UiPulse = require("utils.ui_pulse")

local UserInput = require("controllers.input.input")
local Helpers = require("ui.taskbar.helpers")
local BrushIndicator = require("ui.taskbar.brush_indicator")
local ModeIndicator = require("ui.taskbar.mode_indicator")
local Minimized = require("ui.taskbar.minimized")
local Menu = require("ui.taskbar.menu")

local Taskbar = {}
Taskbar.__index = Taskbar

local DEFAULT_CANVAS_W = 640
local DEFAULT_CANVAS_H = 360

-- Window:drawHeader rounds the title bar with this radius.
local TITLE_BAR_CORNER_RADIUS = 2

local function fillTopRoundedRect(x, y, w, h, radius)
  local r = math.min(tonumber(radius) or 0, math.floor(math.min(w, h) / 2))
  if r <= 0 then
    love.graphics.rectangle("fill", x, y, w, h)
    return
  end
  love.graphics.rectangle("fill", x, y, w, h, r, r)
  if h > r then
    love.graphics.rectangle("fill", x, y + r, w, h - r)
  end
end

local function missesTopRoundedCorner(px, py, x, y, w, h, radius)
  local r = math.min(tonumber(radius) or 0, math.floor(math.min(w, h) / 2))
  if r <= 0 then
    return false
  end
  local cx = px + 0.5
  local cy = py + 0.5
  if cy >= y + r then
    return false
  end
  if cx < x + r then
    local dx = cx - (x + r)
    local dy = cy - (y + r)
    return (dx * dx + dy * dy) > (r * r)
  end
  if cx > x + w - r then
    local dx = cx - (x + w - r)
    local dy = cy - (y + r)
    return (dx * dx + dy * dy) > (r * r)
  end
  return false
end

-- Backdrop behind the focused minimized window's taskbar icon: same ω as edit-mode pencil (utils/ui_pulse.lua + cursor shader).
local WINDOW_ICON_BACKDROP_PX = 15

local function windowIconBackdropLuminance()
  return UiPulse.luminanceBackdrop01(UiPulse.nowSeconds())
end

local function drawWindowIconBlinkBackdrop(button, luminance, focusedWin)
  if button.isMinimizedWindowButton ~= true or focusedWin == nil then
    return
  end
  local showsFocus = false
  if button.isKindGroupButton == true then
    showsFocus = button.kindGroupHasFocus == true
  else
    showsFocus = button.minimizedWindow == focusedWin
  end
  if not showsFocus then
    return
  end
  local x, y, w, h = button.x, button.y, button.w, button.h
  local size = WINDOW_ICON_BACKDROP_PX
  local cx = math.floor(x + (w - size) / 2)
  local cy = math.floor(y + (h - size) / 2)
  love.graphics.setColor(luminance, luminance, luminance, 1)
  love.graphics.rectangle("fill", cx, cy, size, size)
end

BrushIndicator.install(Taskbar, Helpers)
ModeIndicator.install(Taskbar, Helpers)
Minimized.install(Taskbar, Helpers)
Menu.install(Taskbar, Helpers)

function Taskbar.new(app, data)
  data = data or {}
  local self = setmetatable({
    app = app,
    x = 0,
    y = 0,
    w = 0,
    h = data.h or UiScale.taskbarHeight(),
    paddingX = 0,
    paddingY = 0,
    spacing = 0,
    pressedButton = nil,
    buttons = {},
    minimizedWindows = {},
    minimizedButtonsByWindow = {},
    minimizedScrollOffset = 0,
    menuController = nil,
    menuButton = nil,
    sortAlphaAscending = true,
    sortKindAscending = true,
    sortAlphaButton = nil,
    sortKindButton = nil,
    minimizedScrollLeftButton = nil,
    minimizedScrollRightButton = nil,
    showSortButtons = false,
    minimizedScrollbarOpacity = 0,
    visibleMinimizedButtons = {},
    minimizedStripX = nil,
    minimizedStripW = 0,
    minimizedDrag = {
      button = nil,
      win = nil,
      startX = 0,
      startY = 0,
      active = false,
      reordered = false,
    },
    modeIndicatorPressed = false,
  }, Taskbar)

  local menuButton = Helpers.newTaskbarButton({
    icon = images.menu_button,
    iconRespectTheme = false,
    tooltip = "Menu",
    action = function()
      self:toggleMenu()
    end,
  })
  menuButton.fitIconWidth = true
  self.menuButton = menuButton

  self:_initWindowControls()
  self:_initMenu()

  self.buttons = {
    menuButton,
    self.sortAlphaButton,
    self.sortKindButton,
  }
  self:_refreshMenuItems()
  return self
end

function Taskbar:_groupedTaskbarContentWidth()
  local buttonSize = self.h
  local spacing = tonumber(self.spacing) or 0
  local width = tonumber(self.paddingX) or 0
  local buttons = self.buttons or {}
  for i, button in ipairs(buttons) do
    local bw = self:_toolbarButtonDimensions(button, buttonSize)
    width = width + bw
    if i < #buttons then
      width = width + spacing
    end
  end
  local showMode = self._modeIndicatorVisible and self:_modeIndicatorVisible()
  if showMode then
    if #buttons > 0 then
      width = width + spacing
    end
    local modeW = self._modeIndicatorWidth and self:_modeIndicatorWidth() or 0
    local rightPad = self._modeIndicatorRightPad and self:_modeIndicatorRightPad() or 0
    width = width + modeW + rightPad
  end
  return width
end

function Taskbar:updateLayout(canvasW, canvasH)
  local resolvedW = tonumber(canvasW)
  local resolvedH = tonumber(canvasH)
  if (not resolvedW or resolvedW <= 0) or (not resolvedH or resolvedH <= 0) then
    local canvas = self.app and self.app.canvas or nil
    if canvas and canvas.getWidth and canvas.getHeight then
      resolvedW = tonumber(canvas:getWidth()) or resolvedW
      resolvedH = tonumber(canvas:getHeight()) or resolvedH
    end
  end
  if not resolvedW or resolvedW <= 0 then
    resolvedW = (self.w and self.w > 0) and self.w or DEFAULT_CANVAS_W
  end
  if not resolvedH or resolvedH <= 0 then
    resolvedH = (self.y and self.h and self.y >= 0) and (self.y + self.h) or DEFAULT_CANVAS_H
  end

  self.x = 0
  self.w = resolvedW
  self.y = resolvedH - self.h
  if not (self.menuController and (self.menuController:isVisible() or self.menuController:hasPressedButton())) then
    self:_refreshMenuAvailability()
  end

  self:_buildVisibleToolbarButtons()

  if self._isTaskbarGroupedByKind and self:_isTaskbarGroupedByKind() then
    local contentW = self:_groupedTaskbarContentWidth()
    if contentW > 0 and contentW < resolvedW then
      self.w = contentW
      self.x = math.floor((resolvedW - contentW) / 2)
    end
  end

  for _, btn in pairs(self.minimizedButtonsByWindow or {}) do
    btn._linkAnchorX = nil
    btn._linkAnchorY = nil
  end

  local buttonSize = self.h
  local x = self.x + self.paddingX
  local y = self.y + self.paddingY
  self.visibleMinimizedButtons = {}
  self.minimizedStripX = nil
  self.minimizedStripW = 0

  for _, button in ipairs(self.buttons) do
    local isMinimizedButton = (button.isMinimizedWindowButton == true)
    local isIconOnly = (button.icon ~= nil) and (button.text == nil)
    local buttonW = buttonSize
    local buttonH = buttonSize
    if isIconOnly then
      if button._explicitW then
        buttonW = button.w
      elseif button.icon and button.icon.getWidth then
        local mappedW = UiScale.mapStandardButtonSize(button.icon:getWidth())
        buttonW = mappedW or button.icon:getWidth()
      end
      if button._explicitH then
        buttonH = button.h
      elseif button.icon and button.icon.getHeight then
        local mappedH = UiScale.mapStandardButtonSize(button.icon:getHeight())
        buttonH = mappedH or button.icon:getHeight()
      end
    elseif button.fitIconWidth and button.icon and button.icon.getWidth then
      local iconW = UiScale.mapStandardButtonSize(button.icon:getWidth()) or button.icon:getWidth()
      buttonW = math.max(buttonSize, iconW)
    end
    button:setSize(buttonW, buttonH)
    button:setPosition(x, y)
    if isMinimizedButton then
      button._linkAnchorX = x + buttonW * 0.5
      button._linkAnchorY = y + buttonH
      self.visibleMinimizedButtons[#self.visibleMinimizedButtons + 1] = button
      if not self.minimizedStripX then
        self.minimizedStripX = x
      end
      self.minimizedStripW = (x + buttonW) - (self.minimizedStripX or x)
    end
    x = x + buttonW + self.spacing
  end

  self:_assignMinimizedLinkAnchorsOffStrip(buttonSize, y)

  for _, btn in pairs(self.minimizedButtonsByWindow) do
    local isVisible = false
    for _, visibleBtn in ipairs(self.buttons) do
      if visibleBtn == btn then
        isVisible = true
        break
      end
    end
    if not isVisible then
      btn.hovered = false
      btn.pressed = false
    end
  end

  if self.menuController and self.menuController:isVisible() then
    local panelX, panelY = self:_getMenuAnchor()
    self.menuController:setPosition(panelX, panelY)
  end

  if self._isTaskbarGroupedByKind and not self:_isTaskbarGroupedByKind() then
    if self._hideKindGroupMenu then
      self:_hideKindGroupMenu()
    end
  elseif self.kindGroupMenu and self.kindGroupMenu:isVisible() and self.kindGroupMenuButton then
    local anchor = self.kindGroupMenuButton
    local stillVisible = false
    for _, button in ipairs(self.buttons) do
      if button == anchor then
        stillVisible = true
        break
      end
    end
    if stillVisible and self._showKindGroupMenu then
      self:_showKindGroupMenu(anchor)
    elseif self._hideKindGroupMenu then
      self:_hideKindGroupMenu()
    end
  end
end

--- Icon button width/height using the same rules as `updateLayout`.
function Taskbar:_toolbarButtonDimensions(button, buttonSize)
  buttonSize = tonumber(buttonSize) or tonumber(self.h) or 0
  local buttonW = buttonSize
  local buttonH = buttonSize
  if not button then
    return buttonW, buttonH
  end
  local isIconOnly = (button.icon ~= nil) and (button.text == nil)
  if isIconOnly then
    if button._explicitW then
      buttonW = button.w
    elseif button.icon and button.icon.getWidth then
      local mappedW = UiScale.mapStandardButtonSize(button.icon:getWidth())
      buttonW = mappedW or button.icon:getWidth()
    end
    if button._explicitH then
      buttonH = button.h
    elseif button.icon and button.icon.getHeight then
      local mappedH = UiScale.mapStandardButtonSize(button.icon:getHeight())
      buttonH = mappedH or button.icon:getHeight()
    end
  elseif button.fitIconWidth and button.icon and button.icon.getWidth then
    local iconW = UiScale.mapStandardButtonSize(button.icon:getWidth()) or button.icon:getWidth()
    buttonW = math.max(buttonSize, iconW)
  end
  return buttonW, buttonH
end

function Taskbar:_minimizedStripOriginX(buttonSize)
  local x = (tonumber(self.x) or 0) + (tonumber(self.paddingX) or 0)
  if self.menuButton then
    local mw = self:_toolbarButtonDimensions(self.menuButton, buttonSize)
    x = x + mw + (tonumber(self.spacing) or 0)
  end
  if self.showSortButtons and self.sortAlphaButton then
    local aw = self:_toolbarButtonDimensions(self.sortAlphaButton, buttonSize)
    x = x + aw + (tonumber(self.spacing) or 0)
  end
  if self.showSortButtons and self.sortKindButton then
    local kw = self:_toolbarButtonDimensions(self.sortKindButton, buttonSize)
    x = x + kw + (tonumber(self.spacing) or 0)
  end
  if #(self.minimizedWindows or {}) > 0 and self.minimizedScrollLeftButton then
    local lw = self:_toolbarButtonDimensions(self.minimizedScrollLeftButton, buttonSize)
    x = x + lw + (tonumber(self.spacing) or 0)
  end
  return x
end

--- Assign stable anchors for scrolled-off strip buttons (visible ones set in the main layout loop).
function Taskbar:_assignMinimizedLinkAnchorsOffStrip(buttonSize, stripY)
  local list = self.minimizedWindows or {}
  if #list == 0 then
    return
  end
  buttonSize = tonumber(buttonSize) or tonumber(self.h) or 0
  stripY = tonumber(stripY) or 0
  if buttonSize <= 0 then
    return
  end

  local spacing = tonumber(self.spacing) or 0
  local x = self:_minimizedStripOriginX(buttonSize)
  if self._isTaskbarGroupedByKind and self:_isTaskbarGroupedByKind() then
    for _, group in ipairs(self._kindGroups or {}) do
      local windows = group.windows or {}
      local btn = nil
      if #windows >= 2 then
        btn = self.kindGroupButtonsByKey and self.kindGroupButtonsByKey[group.key] or nil
      else
        local win = windows[1]
        btn = win and self.minimizedButtonsByWindow and self.minimizedButtonsByWindow[win] or nil
      end
      if btn then
        local bw, bh = self:_toolbarButtonDimensions(btn, buttonSize)
        if type(btn._linkAnchorX) == "number" and type(btn._linkAnchorY) == "number" then
          x = btn._linkAnchorX + bw * 0.5 + spacing
        else
          btn._linkAnchorX = x + bw * 0.5
          btn._linkAnchorY = stripY + bh
          x = x + bw + spacing
        end
        if #windows >= 2 then
          for _, win in ipairs(windows) do
            local windowButton = self.minimizedButtonsByWindow and self.minimizedButtonsByWindow[win]
            if windowButton then
              windowButton._linkAnchorX = btn._linkAnchorX
              windowButton._linkAnchorY = btn._linkAnchorY
            end
          end
        end
      end
    end
    return
  end
  for idx = 1, #list do
    local win = list[idx]
    local btn = win and self.minimizedButtonsByWindow and self.minimizedButtonsByWindow[win]
    if not btn then
      goto continue_idx
    end
    local bw, bh = self:_toolbarButtonDimensions(btn, buttonSize)
    if type(btn._linkAnchorX) == "number" and type(btn._linkAnchorY) == "number" then
      x = btn._linkAnchorX + bw * 0.5 + spacing
    else
      btn._linkAnchorX = x + bw * 0.5
      btn._linkAnchorY = stripY + bh
      x = x + bw + spacing
    end
    ::continue_idx::
  end
end

--- Bottom-center of the taskbar icon for link lines (set during `updateLayout`).
function Taskbar:getMinimizedWindowLinkAnchor(win)
  if not win then
    return nil, nil
  end
  local btn = self.minimizedButtonsByWindow and self.minimizedButtonsByWindow[win]
  if btn and type(btn._linkAnchorX) == "number" and type(btn._linkAnchorY) == "number" then
    return btn._linkAnchorX, btn._linkAnchorY
  end
  return nil, nil
end

function Taskbar:getTopY()
  return self.y
end

--- Screen rectangle menus may occupy. The taskbar used to span the canvas, so its right and
--- bottom edges were the canvas edges. Grouped mode shrinks and centers the bar; menus still
--- need the full canvas or submenus clamp against the strip.
function Taskbar:_menuClampBounds()
  local canvas = self.app and self.app.canvas
  local w, h
  if canvas and canvas.getWidth and canvas.getHeight then
    w = tonumber(canvas:getWidth())
    h = tonumber(canvas:getHeight())
  end
  if not w or w <= 0 then
    w = (tonumber(self.x) or 0) + (tonumber(self.w) or 0)
  end
  if not h or h <= 0 then
    h = (tonumber(self.y) or 0) + (tonumber(self.h) or 0)
  end
  return { w = w, h = h }
end

function Taskbar:_ensureKindGroupMenu()
  if self.kindGroupMenu then
    return self.kindGroupMenu
  end
  local ContextualMenuController = require("controllers.ui.contextual_menu_controller")
  local menuCell = UiScale.menuCellSize()
  self.kindGroupMenu = ContextualMenuController.new({
    getBounds = function()
      return self:_menuClampBounds()
    end,
    cols = 8,
    cellW = menuCell,
    cellH = menuCell,
    padding = 0,
    colGap = 0,
    splitIconCell = true,
  })
  return self.kindGroupMenu
end

function Taskbar:_hideKindGroupMenu()
  if self.kindGroupMenu and self.kindGroupMenu:isVisible() then
    self.kindGroupMenu:hide()
  end
  self.kindGroupMenuButton = nil
  self.kindGroupMenuSignature = nil
  self.kindGroupMenuAnchorX = nil
  self.kindGroupMenuAnchorY = nil
end

function Taskbar:_showKindGroupMenu(btn)
  if not (btn and btn.isKindGroupButton == true and self._kindGroupMenuItems) then
    self:_hideKindGroupMenu()
    return
  end
  local items, signature = self:_kindGroupMenuItems(btn)
  if #items == 0 then
    self:_hideKindGroupMenu()
    return
  end
  local menu = self:_ensureKindGroupMenu()
  local anchor = { x = btn.x, y = btn.y, w = btn.w, h = btn.h }
  local same = menu:isVisible()
    and self.kindGroupMenuButton == btn
    and self.kindGroupMenuSignature == signature
  self.kindGroupMenuButton = btn
  self.kindGroupMenuSignature = signature
  if same and self.kindGroupMenuAnchorX == btn.x and self.kindGroupMenuAnchorY == btn.y then
    return
  end
  self.kindGroupMenuAnchorX = btn.x
  self.kindGroupMenuAnchorY = btn.y
  if same then
    menu:showAt(btn.x, btn.y, nil, { anchorRect = anchor })
  else
    menu:showAt(btn.x, btn.y, items, { anchorRect = anchor })
  end
end

function Taskbar:_toggleKindGroupMenu(btn)
  if self.kindGroupMenu and self.kindGroupMenu:isVisible() and self.kindGroupMenuButton == btn then
    self:_hideKindGroupMenu()
    return
  end
  if self.menuController and self.menuController:isVisible() then
    self.menuController:hide()
  end
  self:_showKindGroupMenu(btn)
end

function Taskbar:_groupedCornerRadius()
  if self._isTaskbarGroupedByKind and self:_isTaskbarGroupedByKind() then
    return TITLE_BAR_CORNER_RADIUS
  end
  return 0
end

function Taskbar:contains(px, py)
  local inBar = px >= self.x and px <= self.x + self.w and
    py >= self.y and py <= self.y + self.h
  if inBar and missesTopRoundedCorner(px, py, self.x, self.y, self.w, self.h, self:_groupedCornerRadius()) then
    inBar = false
  end
  if inBar then return true end
  if self.kindGroupMenu and self.kindGroupMenu:isVisible() and self.kindGroupMenu:contains(px, py) then
    return true
  end
  if self.menuController and self.menuController:isVisible() and self.menuController:contains(px, py) then
    return true
  end
  return false
end

function Taskbar:getButtonAt(px, py)
  for _, button in ipairs(self.buttons) do
    if button.isMinimizedScrollButton and button.scrollEnabled == false then
      goto continue
    end
    if button:contains(px, py) then
      return button
    end
    ::continue::
  end
  return nil
end

function Taskbar:getTooltipAt(px, py)
  if self.kindGroupMenu and self.kindGroupMenu:isVisible() and self.kindGroupMenu:contains(px, py) then
    return nil
  end
  if self.menuController and self.menuController:isVisible() and self.menuController:contains(px, py) then
    local panelBtn = self.menuController:getButtonAt(px, py)
    if panelBtn and panelBtn.tooltip and panelBtn.tooltip ~= "" then
      return {
        text = panelBtn.tooltip,
        immediate = (panelBtn.tooltipImmediate == true),
        key = panelBtn,
      }
    end
  end

  local btn = self:getButtonAt(px, py)
  if not btn or btn.isKindGroupButton == true or not btn.tooltip or btn.tooltip == "" then
    return nil
  end

  local text = btn.tooltip
  local immediate = (btn.tooltipImmediate == true)
  if btn.isMinimizedWindowButton then
    local win = btn.minimizedWindow
    if win and win.title and tostring(win.title) ~= "" then
      text = tostring(win.title)
    end
    immediate = true
  end

  return {
    text = text,
    immediate = immediate,
    key = btn,
  }
end

function Taskbar:isInteractiveAt(px, py)
  if self.kindGroupMenu and self.kindGroupMenu:isVisible() and self.kindGroupMenu:contains(px, py) then
    return self.kindGroupMenu:getButtonAt(px, py) ~= nil
  end
  if self.menuController and self.menuController:isVisible() and self.menuController:contains(px, py) then
    return self.menuController:getButtonAt(px, py) ~= nil
  end

  if self:getButtonAt(px, py) then
    return true
  end

  return self:_modeIndicatorContains(px, py)
end

function Taskbar:mousepressed(x, y, button)
  if self.kindGroupMenu and self.kindGroupMenu:isVisible() and self.kindGroupMenu:contains(x, y) then
    return self.kindGroupMenu:mousepressed(x, y, button)
  end
  if self.menuController and self.menuController:isVisible() and self.menuController:contains(x, y) then
    return self.menuController:mousepressed(x, y, button)
  end

  if (not self:contains(x, y)) then
    if button == 1 then
      if self.kindGroupMenu and self.kindGroupMenu:isVisible() then
        self:_hideKindGroupMenu()
      end
      if self.menuController and self.menuController:isVisible() then
        self.menuController:hide()
      end
    end
    return false
  end

  if button == 2 or button == 3 then
    local btn = self:getButtonAt(x, y)
    if btn and btn.isKindGroupButton == true then
      if self._hideKindGroupMenu then
        self:_hideKindGroupMenu()
      end
      if self.app and self.app.hideAppContextMenus then
        self.app:hideAppContextMenus()
      end
      if UserInput.beginTaskbarKindGroupContextMenu(btn.kindGroupWindows, x, y, button) then
        return true
      end
    end
    if btn and btn.isMinimizedWindowButton and btn.minimizedWindow then
      if self.app and self.app.hideAppContextMenus then
        self.app:hideAppContextMenus()
      end
      if UserInput.beginTaskbarMinimizedWindowContextMenu(btn.minimizedWindow, x, y, button) then
        return true
      end
    end
  end

  if button == 1 then
    local btn = self:getButtonAt(x, y)
    if btn and btn.isKindGroupButton ~= true and self.kindGroupMenu and self.kindGroupMenu:isVisible() then
      self:_hideKindGroupMenu()
    end
    if btn then
      self.modeIndicatorPressed = false
      btn.pressed = true
      self.pressedButton = btn
      if btn.isMinimizedWindowButton then
        self.minimizedDrag = {
          button = btn,
          win = btn.minimizedWindow,
          startX = x,
          startY = y,
          active = false,
          reordered = false,
        }
      else
        self.minimizedDrag = {
          button = nil, win = nil, startX = 0, startY = 0, active = false, reordered = false
        }
      end
    else
      self.pressedButton = nil
      self.modeIndicatorPressed = self:_modeIndicatorContains(x, y)
      self.minimizedDrag = {
        button = nil, win = nil, startX = 0, startY = 0, active = false, reordered = false
      }
    end
  end

  return true
end

function Taskbar:mousereleased(x, y, button)
  if self.kindGroupMenu and self.kindGroupMenu:isVisible()
    and (self.kindGroupMenu:contains(x, y) or self.kindGroupMenu:hasPressedButton()) then
    return self.kindGroupMenu:mousereleased(x, y, button)
  end
  if self.menuController and self.menuController:isVisible()
    and (self.menuController:contains(x, y) or self.menuController:hasPressedButton()) then
    return self.menuController:mousereleased(x, y, button)
  end

  local consumed = false
  local dragState = self.minimizedDrag or {}
  local modeIndicatorClicked = false

  if button == 1 and self.pressedButton then
    consumed = true
    local pressedBtn = self.pressedButton
    local releasedBtn = self:getButtonAt(x, y)
    local cancelClick = (dragState.button == pressedBtn) and (dragState.active or dragState.reordered)
    if (not cancelClick) and releasedBtn == pressedBtn and pressedBtn.action then
      pressedBtn.action()
    end
  elseif button == 1 and self.modeIndicatorPressed then
    consumed = true
    modeIndicatorClicked = self:_modeIndicatorContains(x, y)
  elseif self:contains(x, y) then
    consumed = true
  end

  for _, b in ipairs(self.buttons) do
    b.pressed = false
  end
  self.pressedButton = nil
  self.modeIndicatorPressed = false
  self.minimizedDrag = {
    button = nil, win = nil, startX = 0, startY = 0, active = false, reordered = false
  }
  if modeIndicatorClicked then
    self:_toggleMode()
  end

  return consumed
end

function Taskbar:mousemoved(x, y)
  self:_handleMinimizedDrag(x, y)

  local inBar = self:contains(x, y)
  local hovered = inBar and self:getButtonAt(x, y) or nil
  for _, b in ipairs(self.buttons) do
    b.hovered = (b == hovered)
      or (self.kindGroupMenu and self.kindGroupMenu:isVisible() and b == self.kindGroupMenuButton)
  end
  if self.kindGroupMenu then
    self.kindGroupMenu:mousemoved(x, y)
  end
  if self.menuController then
    self.menuController:mousemoved(x, y)
  end
end

function Taskbar:draw(eventText)
  local cornerRadius = self:_groupedCornerRadius()
  local clipped = false
  if cornerRadius > 0 and self.w > 0 and self.h > 0 then
    love.graphics.stencil(function()
      fillTopRoundedRect(self.x, self.y, self.w, self.h, cornerRadius)
    end, "replace", 1)
    love.graphics.setStencilTest("greater", 0)
    clipped = true
  end

  local c = colors:focusedChromeColor()
  love.graphics.setColor(c[1], c[2], c[3], 1)
  if cornerRadius > 0 then
    fillTopRoundedRect(self.x, self.y, self.w, self.h, cornerRadius)
  else
    love.graphics.rectangle("fill", self.x, self.y, self.w, self.h)
  end

  local blinkLuminance = windowIconBackdropLuminance()
  local focusedWin = self.app and self.app.wm and self.app.wm.getFocus and self.app.wm:getFocus() or nil
  for _, b in ipairs(self.buttons) do
    local hot = b.enabled ~= false and (b.hovered or b.pressed)
    b.contentColor = hot and colors:chromeTextIconsColorFocused() or colors:chromeTextIconsColorNonFocused()
    b.literalContentColor = true
    b.iconRespectTheme = false
    drawWindowIconBlinkBackdrop(b, blinkLuminance, focusedWin)
    b:draw()
  end

  self:_drawModeIndicator()

  if self:_hasMinimizedOverflow()
      and (self.minimizedScrollbarOpacity or 0) > 0
      and (self.minimizedStripX and self.minimizedStripW and self.minimizedStripW > 0) then
    local total = #self.minimizedWindows
    local visible = math.min(Minimized.MINIMIZED_VISIBLE_MAX, total)
    local maxScroll = math.max(1, total - visible)
    local frac = visible / total
    local trackX = self.minimizedStripX
    local trackW = self.minimizedStripW
    local thumbW = math.max(2, math.floor(trackW * frac))
    local posFrac = (self.minimizedScrollOffset or 0) / maxScroll
    local thumbX = math.floor(trackX + posFrac * math.max(0, trackW - thumbW))
    local thumbY = self.y + self.h - 2
    local wc = colors:chromeTextIconsColorNonFocused()
    love.graphics.setColor(wc[1], wc[2], wc[3], self.minimizedScrollbarOpacity or 0)
    love.graphics.rectangle("fill", thumbX, thumbY, thumbW, 2)
    love.graphics.setColor(colors.white)
  end

  if clipped then
    love.graphics.setStencilTest()
  end

  if self.menuController then
    if self.menuController.update then
      self.menuController:update()
    end
    self.menuController:draw()
  end
  if self.kindGroupMenu then
    if self.kindGroupMenu.update then
      self.kindGroupMenu:update()
    end
    self.kindGroupMenu:draw()
  end

  self:_drawStatusWithBrushIndicator(eventText, { drawStatusText = false, drawBrush = false })
  love.graphics.setColor(colors.white)
end

return Taskbar
