local Panel = require("ui.panel")
local UiScale = require("ui.ui_scale")
local colors = require("app_colors")
local LoveCompat = require("utils.love_compat")

local ContextualMenuController = {}
ContextualMenuController.__index = ContextualMenuController
ContextualMenuController.TEXT_PADDING_X = 4
-- Menu item text/icons: always full opacity (idle and hover).
ContextualMenuController.NORMAL_CONTENT_ALPHA = 1.0
ContextualMenuController.CHILD_HOVER_GRACE_SECONDS = 0.18
-- Space between a menu and its parent (submenus, taskbar strip) and minimum inset from the
-- clamp bounds edges (app canvas for core_controller menus; taskbar getBounds matches canvas BR).
ContextualMenuController.PARENT_GAP_PX = 2
-- Visible rows for a menu. Longer lists (grouped windows, recent projects, and
-- other menus built from a runtime list) scroll inside this window.
ContextualMenuController.MAX_VISIBLE_ROWS = 16
-- Same peak and fade as window content scrollbars (Window SCROLL_BAR_OPACITY_TIME, decay dt/3).
ContextualMenuController.SCROLL_BAR_OPACITY_TIME = 1.5
ContextualMenuController.SCROLL_BAR_THICKNESS_PX = 1

--[[ Menu chrome feature flags — set to false to revert without ripping out code paths.
     ENABLE_MENU_GROUP_SEPARATOR_LINES: horizontal rules between rows when `menuGroup` changes.
     ENABLE_MENU_PERIMETER_OUTLINE: rounded border around contextual menus (panel `menuOutline`). ]]
ContextualMenuController.ENABLE_MENU_GROUP_SEPARATOR_LINES = false
ContextualMenuController.ENABLE_MENU_PERIMETER_OUTLINE = false

local function clampPosition(menu, x, y)
  local bounds = menu.getBounds and menu.getBounds() or nil
  local maxW = bounds and bounds.w or nil
  local maxH = bounds and bounds.h or nil
  local inset = tonumber(ContextualMenuController.PARENT_GAP_PX) or 2
  local clampedX = math.floor(tonumber(x) or 0)
  local clampedY = math.floor(tonumber(y) or 0)

  if clampedX < inset then clampedX = inset end
  if clampedY < inset then clampedY = inset end

  if maxW and menu.panel then
    local maxX = maxW - inset - menu.panel.w
    if clampedX > maxX then
      clampedX = math.max(inset, maxX)
    end
  end
  if maxH and menu.panel then
    local maxY = maxH - inset - menu.panel.h
    if clampedY > maxY then
      clampedY = math.max(inset, maxY)
    end
  end

  return clampedX, clampedY
end

local function rectsOverlap(ax, ay, aw, ah, bx, by, bw, bh)
  return ax < (bx + bw) and (ax + aw) > bx and ay < (by + bh) and (ay + ah) > by
end

--- Place a root menu flush beside `anchor` (bottom → top → left → right).
--- Never overlaps the anchor when any side has room; child menus use resolveChildPosition.
local function resolveRootBesideAnchor(menu, anchor)
  local panel = menu and menu.panel or nil
  if not (panel and type(anchor) == "table") then
    return nil, nil
  end
  local gap = tonumber(ContextualMenuController.PARENT_GAP_PX) or 2
  local inset = gap
  local bounds = menu.getBounds and menu.getBounds() or nil
  local mw = math.max(1, math.floor(tonumber(panel.w) or 1))
  local mh = math.max(1, math.floor(tonumber(panel.h) or 1))
  local ax = math.floor(tonumber(anchor.x) or 0)
  local ay = math.floor(tonumber(anchor.y) or 0)
  local aw = math.max(0, math.floor(tonumber(anchor.w) or 0))
  local ah = math.max(0, math.floor(tonumber(anchor.h) or 0))

  local candidates = {
    { x = ax, y = ay + ah + gap },             -- bottom
    { x = ax + aw - mw, y = ay + ah + gap },   -- bottom, right-aligned
    { x = ax, y = ay - mh - gap },             -- top
    { x = ax + aw - mw, y = ay - mh - gap },   -- top, right-aligned
    { x = ax - mw - gap, y = ay },             -- left
    { x = ax - mw - gap, y = ay + ah - mh },   -- left, bottom-aligned
    { x = ax + aw + gap, y = ay },             -- right
    { x = ax + aw + gap, y = ay + ah - mh },   -- right, bottom-aligned
  }

  local function fits(x, y)
    if bounds then
      local maxW = tonumber(bounds.w) or 0
      local maxH = tonumber(bounds.h) or 0
      if x < inset or y < inset then
        return false
      end
      if maxW > 0 and (x + mw) > (maxW - inset) then
        return false
      end
      if maxH > 0 and (y + mh) > (maxH - inset) then
        return false
      end
    end
    if aw > 0 and ah > 0 and rectsOverlap(x, y, mw, mh, ax, ay, aw, ah) then
      return false
    end
    return true
  end

  for _, c in ipairs(candidates) do
    local x = math.floor(c.x)
    local y = math.floor(c.y)
    if fits(x, y) then
      return x, y
    end
  end

  -- Last resort: prefer below, then clamp (may sit near the button if the canvas is tiny).
  return clampPosition(menu, ax, ay + ah + gap)
end

local function hideChild(menu)
  if menu.childMenu then
    menu.childMenu:hide()
    menu.childMenu = nil
  end
  menu.activeChildItem = nil
  menu.childHoverGraceUntil = nil
  menu.pendingChildRow = nil
end

--- Clear row/button hover on one menu panel (used when a submenu overlaps parent geometry).
local function clearMenuPanelHover(menu)
  if not menu or not menu.panel then
    return
  end
  for _, cell in ipairs(menu.panel:_iterCells()) do
    if cell.button then
      cell.button.hovered = false
    end
  end
end

local function makeDisplayText(item)
  local text = tostring(item and item.text or "")
  if item and item.children then
    return text .. " >"
  end
  return text
end

local function iconWidth(icon)
  if not icon then return 0 end
  if type(icon.getWidth) == "function" then
    return tonumber(icon:getWidth()) or 0
  end
  return tonumber(icon.w) or 0
end

-- Items with enabled == false are omitted when the panel is built (same rule everywhere).
local function countRenderableMenuItems(items)
  local n = 0
  for _, item in ipairs(items or {}) do
    if item and item.enabled ~= false then
      n = n + 1
    end
  end
  return n
end

local function visibleItems(menu)
  local out = {}
  for _, item in ipairs(menu.items or {}) do
    if item and item.enabled ~= false then
      out[#out + 1] = item
    end
  end
  return out
end

--- Slice the enabled items to the visible row window. Updates menu.scrollOffset.
local function displayedItems(menu)
  local all = visibleItems(menu)
  local maxRows = math.floor(tonumber(menu.maxVisibleRows) or 0)
  local offset = math.floor(tonumber(menu.scrollOffset) or 0)
  if maxRows > 0 and #all > maxRows then
    local maxOffset = #all - maxRows
    if offset < 0 then
      offset = 0
    elseif offset > maxOffset then
      offset = maxOffset
    end
    menu.scrollOffset = offset
    local window = {}
    for i = 1, maxRows do
      window[i] = all[offset + i]
    end
    return window
  end
  menu.scrollOffset = 0
  return all
end

local function menuCanScroll(menu)
  local total = countRenderableMenuItems(menu.items)
  local maxRows = math.floor(tonumber(menu.maxVisibleRows) or 0)
  return maxRows > 0 and total > maxRows, total, maxRows
end

local function revealMenuScrollbar(menu)
  local canScroll = menuCanScroll(menu)
  if canScroll then
    menu.scrollbarOpacity = ContextualMenuController.SCROLL_BAR_OPACITY_TIME
  else
    menu.scrollbarOpacity = 0
  end
end

--- Menu thumb only. Sits 1px left of the window-scrollbar x, and stays inside the panel.
local function menuScrollbarThumbRect(panel, scrollOffset, total, maxRows)
  local x = tonumber(panel.x) or 0
  local y = tonumber(panel.y) or 0
  local w = tonumber(panel.w) or 0
  local h = math.max(1, tonumber(panel.h) or 0)
  local span = math.max(1, total)
  local vis = math.max(1, math.min(span, maxRows))
  local maxScroll = math.max(1, span - vis)
  local thumbH = math.max(1, math.floor(h * (vis / span)))
  if thumbH > h then
    thumbH = h
  end
  local thumbY = math.floor(y + ((tonumber(scrollOffset) or 0) / maxScroll) * (h - thumbH))
  if thumbY < y then
    thumbY = y
  end
  if thumbY + thumbH > y + h then
    thumbY = y + h - thumbH
  end
  return x + w - 1, thumbY, ContextualMenuController.SCROLL_BAR_THICKNESS_PX, thumbH
end

local function scrollStepFromWheel(dy)
  dy = tonumber(dy) or 0
  if dy == 0 then
    return 0
  end
  local mag = math.max(1, math.floor(math.abs(dy)))
  if dy > 0 then
    return -mag
  end
  return mag
end

local function menuUsesSplitIconCell(menu)
  if not ((menu.splitIconCell == true) and ((tonumber(menu.cols) or 1) > 1)) then
    return false
  end

  for _, item in ipairs(visibleItems(menu)) do
    if item and item.icon then
      return true
    end
  end
  return false
end

local function textWidth(text)
  local font = love.graphics and love.graphics.getFont and love.graphics.getFont() or nil
  if font and font.getWidth then
    return font:getWidth(text or "")
  end
  return #(tostring(text or "")) * 8
end

local function resolveCellWidth(menu)
  local items = visibleItems(menu)
  local splitIconCell = menuUsesSplitIconCell(menu)
  local defaultCell = UiScale.menuCellSize()
  if splitIconCell then
    local cols = math.max(2, math.floor(tonumber(menu.cols) or 8))
    local iconCols = 1
    local textCols = math.max(1, cols - iconCols)
    local baseCell = tonumber(menu.cellW) or tonumber(menu.cellH) or defaultCell
    local leftInset = ContextualMenuController.TEXT_PADDING_X
    local rightInset = ContextualMenuController.TEXT_PADDING_X
    local resolved = baseCell

    for _, item in ipairs(items) do
      local text = makeDisplayText(item)
      local requiredTextWidth = textWidth(text) + leftInset + rightInset
      local requiredTextCellWidth = math.ceil(requiredTextWidth / textCols)
      local iw = iconWidth(item.icon)
      local requiredIconCellWidth = math.max(baseCell, iw)
      resolved = math.max(resolved, requiredTextCellWidth, requiredIconCellWidth)
    end

    return resolved
  end

  local resolved = tonumber(menu.cellW) or tonumber(menu.cellH) or defaultCell
  local leftInset = ContextualMenuController.TEXT_PADDING_X
  local rightInset = leftInset

  for _, item in ipairs(items) do
    local text = makeDisplayText(item)
    local width
    if item.component and item.menuWidthFromComponentOnly then
      width = (type(item.component.getWidth) == "function" and tonumber(item.component:getWidth())) or 0
    else
      width = textWidth(text) + leftInset + rightInset
      local iw = iconWidth(item.icon)
      if iw > 0 then
        width = width + iw + 5
      end
      if item.component and type(item.component.getWidth) == "function" then
        width = math.max(width, tonumber(item.component:getWidth()) or 0)
      end
    end
    resolved = math.max(resolved, math.floor(width + 0.5))
  end

  return resolved
end

local function makeItemAction(menu, item, row)
  return function()
    if item.children then
      menu:_openChildForRow(row)
      return
    end
    if item.callback then
      item.callback()
    elseif item.action then
      item.action()
    end
    if item.keepMenuOpen == true then
      return
    end
    menu:hideRoot()
  end
end

local function rebuildPanel(menu)
  local items = displayedItems(menu)
  local rows = math.max(1, #items)
  local splitIconCell = menuUsesSplitIconCell(menu)
  local cols = splitIconCell and math.max(2, math.floor(tonumber(menu.cols) or 8)) or 1
  local cellW = resolveCellWidth(menu)
  local panelBg = menu.bgColor or colors:focusedChromeColor()
  local modalChrome = menu._modalChromeOverBlue
  if modalChrome == nil then
    modalChrome = true
  end
  local perimeterOn =
    ContextualMenuController.ENABLE_MENU_PERIMETER_OUTLINE == true and menu.menuOutline == true
  local panel

  if splitIconCell then
    panel = Panel.new({
      cols = cols,
      rows = rows,
      cellW = menu.cellH,
      cellH = menu.cellH,
      padding = menu.padding,
      spacingX = menu.colGap or 0,
      spacingY = menu.rowGap,
      cellPaddingX = menu.cellPaddingX,
      cellPaddingY = menu.cellPaddingY,
      visible = menu.visible,
      bgColor = panelBg,
      _modalChromeOverBlue = modalChrome,
      _modalControlOutline = false,
      _modalControlOutlineOnHover = true,
      _hitTestIncludeRowGaps = true,
      menuRowSeparators = menu.menuRowSeparators == true,
      menuOutline = perimeterOn,
    })
    panel.cellWidths = {}
    panel.cellWidths[1] = menu.cellH
    for col = 2, cols do
      panel.cellWidths[col] = cellW
    end
  else
    panel = Panel.new({
      cols = cols,
      rows = rows,
      cellW = cellW,
      cellH = menu.cellH,
      padding = menu.padding,
      spacingX = menu.colGap or 0,
      spacingY = menu.rowGap,
      cellPaddingX = menu.cellPaddingX,
      cellPaddingY = menu.cellPaddingY,
      visible = menu.visible,
      bgColor = panelBg,
      _modalChromeOverBlue = modalChrome,
      _modalControlOutline = false,
      _modalControlOutlineOnHover = true,
      _hitTestIncludeRowGaps = true,
      menuRowSeparators = menu.menuRowSeparators == true,
      menuOutline = perimeterOn,
    })
  end

  local leftInset = ContextualMenuController.TEXT_PADDING_X
  for i, item in ipairs(items) do
    if item.component then
      panel:setCell(1, i, {
        component = item.component,
        enabled = item.enabled ~= false,
        tooltip = item.tooltip,
      })
      local cell = panel:getCell(1, i)
      if cell then
        cell.menuItem = item
      end
    elseif splitIconCell then
      local action = makeItemAction(menu, item, i)
      panel:setCell(1, i, {
        kind = "button",
        icon = item.icon,
        text = nil,
        normalContentAlpha = ContextualMenuController.NORMAL_CONTENT_ALPHA,
        transparent = item.transparent ~= false,
        enabled = item.enabled ~= false,
        tooltip = item.tooltip,
        contentPaddingX = 0,
        action = action,
        skipHoverFocusUnderlay = true,
        skipIconContrastAdapt = item.skipIconContrastAdapt == true,
        iconOffsetX = item.iconOffsetX,
      })
      panel:setCell(2, i, {
        kind = "button",
        text = makeDisplayText(item),
        colspan = cols - 1,
        normalContentAlpha = ContextualMenuController.NORMAL_CONTENT_ALPHA,
        transparent = item.transparent ~= false,
        enabled = item.enabled ~= false,
        tooltip = item.tooltip,
        textAlign = "left",
        contentPaddingX = leftInset,
        action = action,
        skipHoverFocusUnderlay = true,
      })
      local iconCell = panel:getCell(1, i)
      local textCell = panel:getCell(2, i)
      if iconCell then
        iconCell.menuItem = item
      end
      if textCell then
        textCell.menuItem = item
      end
    else
      local action = makeItemAction(menu, item, i)
      panel:setCell(1, i, {
        kind = "button",
        icon = item.icon,
        text = makeDisplayText(item),
        normalContentAlpha = ContextualMenuController.NORMAL_CONTENT_ALPHA,
        transparent = item.transparent ~= false,
        enabled = item.enabled ~= false,
        tooltip = item.tooltip,
        textAlign = "left",
        contentPaddingX = leftInset,
        alignTextToContentPadding = true,
        action = action,
        skipIconContrastAdapt = item.skipIconContrastAdapt == true,
        iconOffsetX = item.iconOffsetX,
      })
      local cell = panel:getCell(1, i)
      if cell then
        cell.menuItem = item
      end
    end
  end

  local sepAfterRow = nil
  if menu.menuRowSeparators == true and #items > 1 then
    sepAfterRow = {}
    local groupSepEnabled = ContextualMenuController.ENABLE_MENU_GROUP_SEPARATOR_LINES == true
    for i = 1, #items - 1 do
      local prevIt, nextIt = items[i], items[i + 1]
      local wantSep = false
      if nextIt and nextIt.separatorBefore == true then
        wantSep = true
      elseif groupSepEnabled then
        local ga = prevIt and prevIt.menuGroup
        local gb = nextIt and nextIt.menuGroup
        if ga ~= nil and gb ~= nil and ga ~= gb then
          wantSep = true
        end
      end
      if wantSep then
        sepAfterRow[i] = true
      end
    end
  end

  panel._menuSeparatorAfterRow = sepAfterRow

  menu.visibleItems = items
  revealMenuScrollbar(menu)
  menu.activeSplitIconCell = splitIconCell
  menu.resolvedCellW = cellW
  menu.panel = panel
end

local function resolveChildPosition(parentMenu, anchorCell, childMenu)
  local childPanel = childMenu and childMenu.panel or nil
  if not (anchorCell and childPanel) then
    return 0, 0
  end

  local gap = tonumber(ContextualMenuController.PARENT_GAP_PX) or 2
  local inset = gap
  local bounds = parentMenu.getBounds and parentMenu.getBounds() or nil
  local x = anchorCell.x + anchorCell.w + gap
  local y = anchorCell.y

  if bounds then
    local maxRight = bounds.w - inset
    if (x + childPanel.w) > maxRight then
      x = anchorCell.x - childPanel.w - gap
    end
    local maxBottom = bounds.h - inset
    if (y + childPanel.h) > maxBottom then
      y = anchorCell.y + anchorCell.h - childPanel.h
    end
  end

  return x, y
end

function ContextualMenuController.new(opts)
  opts = opts or {}
  local defaultCell = UiScale.menuCellSize()
  local self = setmetatable({
    visible = false,
    x = 0,
    y = 0,
    items = {},
    panel = nil,
    childMenu = nil,
    activeChildItem = nil,
    parentMenu = opts.parentMenu,
    rootMenu = opts.rootMenu,
    getBounds = opts.getBounds,
    cols = opts.cols or 8,
    cellW = opts.cellW or defaultCell,
    cellH = opts.cellH or defaultCell,
    padding = (opts.padding ~= nil) and opts.padding or 0,
    colGap = (opts.colGap ~= nil) and opts.colGap or 0,
    rowGap = (opts.rowGap ~= nil) and opts.rowGap or 2,
    cellPaddingX = opts.cellPaddingX,
    cellPaddingY = opts.cellPaddingY,
    bgColor = opts.bgColor,
    _modalChromeOverBlue = opts._modalChromeOverBlue,
    splitIconCell = (opts.splitIconCell ~= false),
    menuRowSeparators = (opts.menuRowSeparators ~= false),
    menuOutline = (opts.menuOutline ~= false),
    maxVisibleRows = tonumber(opts.maxVisibleRows) or ContextualMenuController.MAX_VISIBLE_ROWS,
    scrollOffset = 0,
    scrollbarOpacity = 0,
    childHoverGraceSeconds = tonumber(opts.childHoverGraceSeconds) or ContextualMenuController.CHILD_HOVER_GRACE_SECONDS,
    childHoverGraceUntil = nil,
    pendingChildRow = nil,
  }, ContextualMenuController)

  self.rootMenu = self.rootMenu or self
  rebuildPanel(self)
  return self
end

function ContextualMenuController:isVisible()
  return self.visible == true
end

--- Collect this menu's panel and visible submenu panels for the shared drop-shadow mask (canvas coords).
function ContextualMenuController:accumulateVisiblePanelShadowRectsInto(list)
  if not list or not self:isVisible() or not self.panel then
    return
  end
  local p = self.panel
  local x, y, w, h = p:chromeEnvelopeRectPx()
  if w > 0 and h > 0 then
    list[#list + 1] = { x, y, w, h }
  end
  if self.childMenu and type(self.childMenu.accumulateVisiblePanelShadowRectsInto) == "function" then
    self.childMenu:accumulateVisiblePanelShadowRectsInto(list)
  end
end

function ContextualMenuController:hide()
  self.visible = false
  hideChild(self)
  if self.panel then
    self.panel:setVisible(false)
  end
end

function ContextualMenuController:hideRoot()
  if self.rootMenu and self.rootMenu ~= self then
    self.rootMenu:hideRoot()
    return
  end
  self:hide()
end

function ContextualMenuController:setItems(items)
  self.items = items or {}
  self.scrollOffset = 0
  self.childHoverGraceUntil = nil
  self.pendingChildRow = nil
  hideChild(self)
  if countRenderableMenuItems(self.items) == 0 then
    self:hide()
    return false
  end
  rebuildPanel(self)
  return true
end

function ContextualMenuController:setCellSize(cellW, cellH)
  local nextW = tonumber(cellW) or self.cellW
  local nextH = tonumber(cellH) or self.cellH
  local changed = (self.cellW ~= nextW) or (self.cellH ~= nextH)

  self.cellW = nextW
  self.cellH = nextH

  if self.childMenu and self.childMenu.setCellSize then
    self.childMenu:setCellSize(nextW, nextH)
  end

  if changed then
    self.childHoverGraceUntil = nil
    self.pendingChildRow = nil
    hideChild(self)
    rebuildPanel(self)
  end

  if self.visible and self.panel then
    self.panel:setVisible(true)
    self:setPosition(self.x, self.y)
  end

  return changed
end

function ContextualMenuController:showAt(x, y, items, opts)
  opts = opts or {}
  self.childHoverGraceUntil = nil
  self.pendingChildRow = nil
  hideChild(self)
  if items then
    self.items = items
    self.scrollOffset = 0
    rebuildPanel(self)
  end
  if countRenderableMenuItems(self.items) == 0 then
    self:hide()
    return false
  end
  self.visible = true
  if self.panel then
    self.panel:setVisible(true)
  end
  -- Root menus spawned from a toolbar button (or similar) pass anchorRect so the
  -- panel sits beside the trigger instead of covering it. Child menus keep their
  -- precomputed positions from resolveChildPosition.
  if self.parentMenu == nil and type(opts.anchorRect) == "table" then
    local ax, ay = resolveRootBesideAnchor(self, opts.anchorRect)
    if ax ~= nil and ay ~= nil then
      self:setPosition(ax, ay)
      return true
    end
  end
  self:setPosition(x, y)
  return true
end

function ContextualMenuController:setPosition(x, y)
  self.x, self.y = clampPosition(self, x, y)
  if self.panel then
    self.panel:setPosition(self.x, self.y)
  end
end

function ContextualMenuController:toggleAt(x, y, items)
  if self:isVisible() then
    self:hide()
    return false
  end
  self:showAt(x, y, items)
  return self:isVisible()
end

function ContextualMenuController:_childItemsFor(item)
  if not item then return nil end
  local children = item.children
  if type(children) == "function" then
    children = children(self, item)
  end
  if type(children) ~= "table" or #children == 0 then
    return nil
  end
  return children
end

function ContextualMenuController:_clearChildHoverGrace()
  self.childHoverGraceUntil = nil
  self.pendingChildRow = nil
end

function ContextualMenuController:_beginChildHoverGrace(pendingRow)
  if not self.childMenu then
    self.childHoverGraceUntil = nil
    self.pendingChildRow = nil
    return
  end
  self.pendingChildRow = pendingRow
  if self.childHoverGraceUntil == nil then
    self.childHoverGraceUntil = LoveCompat.getTime() + self.childHoverGraceSeconds
  end
end

function ContextualMenuController:_openChildForRow(row)
  if not (self.panel and self:isVisible()) then
    return false
  end

  local anchorCol = (self.activeSplitIconCell == true and self.cols > 1) and 2 or 1
  local cell = self.panel:getCell(anchorCol, row)
  local item = cell and cell.menuItem or nil
  local childItems = self:_childItemsFor(item)
  if not (cell and item and childItems) then
    hideChild(self)
    return false
  end

  if self.childMenu and self.activeChildItem == item then
    self:_clearChildHoverGrace()
    return true
  end

  hideChild(self)

  local childMenu = ContextualMenuController.new({
    parentMenu = self,
    rootMenu = self.rootMenu or self,
    getBounds = self.getBounds,
    cols = self.cols,
    cellW = self.cellW,
    cellH = self.cellH,
    padding = self.padding,
    colGap = self.colGap,
    rowGap = self.rowGap,
    cellPaddingX = self.cellPaddingX,
    cellPaddingY = self.cellPaddingY,
    bgColor = self.bgColor,
    _modalChromeOverBlue = self._modalChromeOverBlue,
    splitIconCell = self.splitIconCell,
    menuRowSeparators = self.menuRowSeparators,
    menuOutline = self.menuOutline,
    maxVisibleRows = self.maxVisibleRows,
  })
  if not childMenu:setItems(childItems) then
    return false
  end
  self.childMenu = childMenu
  self.activeChildItem = item
  self:_clearChildHoverGrace()
  local childX, childY = resolveChildPosition(self, cell, self.childMenu)
  if not self.childMenu:showAt(childX, childY) then
    hideChild(self)
    return false
  end

  return true
end

function ContextualMenuController:contains(px, py)
  -- Submenus are painted after parents; hit-test deepest-first so overlaps behave like higher z-index.
  if self.childMenu and self.childMenu:isVisible() and self.childMenu:contains(px, py) then
    return true
  end
  if self:isVisible() and self.panel and self.panel:contains(px, py) then
    return true
  end
  return false
end

function ContextualMenuController:getButtonAt(px, py)
  if self.childMenu and self.childMenu:contains(px, py) then
    return self.childMenu:getButtonAt(px, py)
  end
  if self.panel and self:isVisible() then
    return self.panel:getButtonAt(px, py)
  end
  return nil
end

function ContextualMenuController:isHoveringDisabledAt(px, py)
  if not self:isVisible() then
    return false
  end
  if self.childMenu and self.childMenu:contains(px, py) then
    return self.childMenu:isHoveringDisabledAt(px, py)
  end
  if self.panel and self.panel:contains(px, py) then
    return self.panel:isHoveringDisabledButtonAt(px, py)
  end
  return false
end

function ContextualMenuController:getTooltipAt(px, py)
  if self.childMenu and self.childMenu:contains(px, py) then
    return self.childMenu:getTooltipAt(px, py)
  end
  if self.panel and self:isVisible() then
    return self.panel:getTooltipAt(px, py)
  end
  return nil
end

function ContextualMenuController:hasPressedButton()
  if self.childMenu and self.childMenu:hasPressedButton() then
    return true
  end
  if self.panel and self.panel.pressedButton then
    return true
  end
  return false
end

function ContextualMenuController:mousepressed(x, y, button)
  if not self:isVisible() then
    return false
  end

  if self.childMenu and self.childMenu:isVisible() and self.childMenu:contains(x, y) then
    return self.childMenu:mousepressed(x, y, button)
  end

  if self.panel and self.panel:contains(x, y) then
    return self.panel:mousepressed(x, y, button)
  end

  if button == 1 then
    self:hideRoot()
  end
  return false
end

function ContextualMenuController:mousereleased(x, y, button)
  if not self:isVisible() then
    return false
  end

  if self.childMenu and (self.childMenu:contains(x, y) or (self.childMenu.panel and self.childMenu.panel.pressedButton)) then
    return self.childMenu:mousereleased(x, y, button)
  end

  if self.panel and (self.panel:contains(x, y) or self.panel.pressedButton) then
    return self.panel:mousereleased(x, y, button)
  end

  return false
end

function ContextualMenuController:update(now)
  if not self:isVisible() then
    return
  end

  if self.childMenu then
    self.childMenu:update(now)
  end

  local t = tonumber(now) or LoveCompat.getTime()
  local prev = self._scrollbarOpacityAt
  self._scrollbarOpacityAt = t
  if prev then
    local dt = t - prev
    if dt > 0 then
      -- Match Window:update: stored opacity is clamped to 1, then eases to 0.
      self.scrollbarOpacity = math.max(0, math.min(1, (self.scrollbarOpacity or 0) - dt / 3))
    end
  end
  if self.childMenu and self.childHoverGraceUntil and t >= self.childHoverGraceUntil then
    local pendingRow = self.pendingChildRow
    if pendingRow then
      self:_clearChildHoverGrace()
      if self:_openChildForRow(pendingRow) then
        return
      end
    end
    hideChild(self)
  end
end

function ContextualMenuController:wheelmoved(dx, dy, px, py)
  if not self:isVisible() then
    return false
  end
  if type(px) ~= "number" or type(py) ~= "number" then
    return false
  end

  if self.childMenu and self.childMenu:isVisible() and self.childMenu:contains(px, py) then
    return self.childMenu:wheelmoved(dx, dy, px, py)
  end
  if not self:contains(px, py) then
    return false
  end

  local canScroll, total, maxRows = menuCanScroll(self)
  local step = scrollStepFromWheel(dy)
  local maxOffset = canScroll and math.max(0, total - maxRows) or 0
  if canScroll then
    self.scrollbarOpacity = ContextualMenuController.SCROLL_BAR_OPACITY_TIME
  end
  if step ~= 0 and maxOffset > 0 then
    local nextOffset = math.max(0, math.min(maxOffset, (self.scrollOffset or 0) + step))
    if nextOffset ~= self.scrollOffset then
      self.scrollOffset = nextOffset
      hideChild(self)
      rebuildPanel(self)
      if self.panel then
        self.panel:setVisible(self.visible == true)
        self.panel:setPosition(self.x, self.y)
      end
    end
  end
  return true
end

function ContextualMenuController:mousemoved(x, y)
  if not self:isVisible() then
    return false
  end

  -- When a child is visible and the cursor is over it, only the child handles hover (it is drawn on top).
  if self.childMenu and self.childMenu:isVisible() and self.childMenu:contains(x, y) then
    clearMenuPanelHover(self)
    self:_clearChildHoverGrace()
    return self.childMenu:mousemoved(x, y)
  end

  if self.panel then
    self.panel:mousemoved(x, y)
  end

  local hoveredCell = self.panel and self.panel:getCellAt(x, y) or nil
  local hoveredItem = hoveredCell and hoveredCell.menuItem or nil
  if self.panel then
    for _, cell in ipairs(self.panel:_iterCells()) do
      if cell.button and cell.menuItem then
        cell.button.hovered = (hoveredItem ~= nil and cell.menuItem == hoveredItem)
      end
    end
  end

  local insideChild = self.childMenu and self.childMenu:contains(x, y) or false
  if hoveredItem and hoveredItem.children and hoveredItem == self.activeChildItem then
    self:_clearChildHoverGrace()
  elseif hoveredItem and hoveredItem.children and self.childMenu then
    self:_beginChildHoverGrace(hoveredCell.row)
  elseif hoveredItem and hoveredItem.children then
    self:_clearChildHoverGrace()
    self:_openChildForRow(hoveredCell.row)
  elseif self.childMenu then
    if insideChild then
      self:_clearChildHoverGrace()
    else
      self:_beginChildHoverGrace(nil)
    end
  end

  if self.childMenu then
    self.childMenu:mousemoved(x, y)
  end
  return true
end

function ContextualMenuController:draw()
  if not self:isVisible() then
    return
  end
  if self.panel then
    self.panel:draw()
  end
  local opacity = tonumber(self.scrollbarOpacity) or 0
  local canScroll, total, maxRows = menuCanScroll(self)
  local panel = self.panel
  if panel and canScroll and opacity > 0 and love.graphics and love.graphics.rectangle then
    local thumbX, thumbY, thumbW, thumbH = menuScrollbarThumbRect(panel, self.scrollOffset, total, maxRows)
    local ink = colors:chromeTextIconsColorNonFocused()
    love.graphics.setColor(ink[1], ink[2], ink[3], opacity)
    love.graphics.rectangle("fill", thumbX, thumbY, thumbW, thumbH)
    love.graphics.setColor(colors.white)
  end
  if self.childMenu then
    self.childMenu:draw()
  end
end

return ContextualMenuController
