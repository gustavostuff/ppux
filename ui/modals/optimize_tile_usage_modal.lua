-- Result of nametable "Optimize tile usage": how many patterns were cloned,
-- and how many times each kept reference was used.

local Button = require("ui.button")
local Panel = require("ui.panel")
local ModalPanelUtils = require("ui.modals.panel_modal_utils")
local colors = require("app_colors")

local Dialog = {}
Dialog.__index = Dialog

local MAX_BODY_ROWS = 7

local function lineColor(self)
  local chromeWhite = self.panel and self.panel._modalChromeOverBlue == true
  if chromeWhite and colors.chromeTextIconsColorNonFocused then
    return colors:chromeTextIconsColorNonFocused()
  end
  return colors.textPrimary or colors.white
end

local function wrapWidth(self)
  local gap = self.buttonGap or 2
  return math.max(8, 3 * (self.cellW or 96) + 2 * gap - 16)
end

local function bodyRowsFor(self)
  local font = love.graphics.getFont()
  local fh = (font and font.getHeight and font:getHeight()) or 12
  local lineGap = 2
  local summaryLines = 1
  local summary = tostring(self.summary or "")
  if summary ~= "" and font and font.getWrap then
    local _, wrapped = font:getWrap(summary, wrapWidth(self))
    if type(wrapped) == "table" and #wrapped > 0 then
      summaryLines = #wrapped
    end
  end
  local detail = #(self.lines or {})
  local textH = 4 + summaryLines * (fh + lineGap)
  if detail > 0 then
    textH = textH + 2 + detail * (fh + lineGap)
  end
  textH = textH + 2
  local cellH = self.cellH or 15
  local rowGap = self.rowGap or 2
  local rows = math.ceil((textH + rowGap) / (cellH + rowGap))
  if rows < 2 then
    rows = 2
  end
  if rows > MAX_BODY_ROWS then
    rows = MAX_BODY_ROWS
  end
  return rows
end

local function rebuildPanel(self)
  local bodyRows = bodyRowsFor(self)
  self.panel = Panel.new({
    cols = 3,
    rows = 1 + bodyRows + 1,
    cellW = self.cellW,
    cellH = self.cellH,
    padding = self.padding,
    spacingX = self.buttonGap,
    spacingY = self.rowGap,
    cellPaddingX = self.cellPaddingX,
    cellPaddingY = self.cellPaddingY,
    visible = self.visible,
    title = self.title,
    titleH = self.titleH,
    bgColor = self.bgColor,
    titleBgColor = self.titleBgColor,
    _modalChromeOverBlue = self._modalChromeOverBlue == true,
  })

  self.panel:setCell(1, 1, {
    component = self.bodyComponent,
    colspan = 3,
    rowspan = bodyRows,
  })
  self.panel:setCell(3, 1 + bodyRows + 1, {
    component = self.okButton,
  })
end

function Dialog.new()
  local self = setmetatable({
    visible = false,
    title = "Optimize tile usage",
    summary = "",
    lines = {},
    padding = nil,
    rowGap = nil,
    buttonGap = nil,
    buttonW = 56,
    buttonH = ModalPanelUtils.MODAL_BUTTON_H,
    cellW = nil,
    cellH = nil,
    bgColor = nil,
    cellPaddingX = nil,
    cellPaddingY = nil,
    pressedButton = nil,
    onClose = nil,
    panel = nil,
  }, Dialog)

  self.okButton = Button.new({
    text = "OK",
    w = self.buttonW,
    h = self.buttonH,
    transparent = true,
    action = function()
      self:_close()
    end,
  })

  self.bodyComponent = {
    draw = function(component)
      local font = love.graphics.getFont()
      local fh = font and font:getHeight() or 12
      local gap = 2
      local padX = 8
      local y = component.y + 2
      local bottom = component.y + (component.h or 0)
      local wrapW = math.max(8, (component.w or 0) - padX * 2)
      local c = lineColor(self)
      love.graphics.setColor(c[1], c[2], c[3], c[4] or 1)

      local summaryLines = { tostring(self.summary or "") }
      if font and font.getWrap then
        local _, wrapped = font:getWrap(summaryLines[1], wrapW)
        if type(wrapped) == "table" and #wrapped > 0 then
          summaryLines = wrapped
        end
      end
      for _, line in ipairs(summaryLines) do
        if y + fh > bottom then
          return
        end
        love.graphics.print(line, component.x + padX, y)
        y = y + fh + gap
      end
      y = y + 2
      for _, line in ipairs(self.lines or {}) do
        if y + fh > bottom then
          break
        end
        love.graphics.print(line, component.x + padX, y)
        y = y + fh + gap
      end
    end,
  }

  ModalPanelUtils.applyPanelDefaults(self)
  self.buttonGap = self.colGap
  rebuildPanel(self)
  return self
end

function Dialog:isVisible()
  return self.visible
end

function Dialog:show(opts)
  opts = opts or {}
  self.title = "Optimize tile usage"
  self.summary = tostring(opts.summary or "")
  self.lines = {}
  if type(opts.lines) == "table" then
    for i, line in ipairs(opts.lines) do
      self.lines[i] = tostring(line)
    end
  end
  self.onClose = opts.onClose
  self.visible = true
  self.pressedButton = nil
  self.okButton.pressed = false
  self.okButton.hovered = false
  self.okButton.focused = true
  rebuildPanel(self)
end

function Dialog:hide()
  self.visible = false
  self.pressedButton = nil
  self.okButton.pressed = false
  self.okButton.hovered = false
  self.okButton.focused = false
  self.onClose = nil
  self.summary = ""
  self.lines = {}
  if self.panel then
    self.panel:setVisible(false)
  end
  self._boxX, self._boxY, self._boxW, self._boxH = nil, nil, nil, nil
end

function Dialog:_containsBox(x, y)
  if self.panel and self._boxX then
    return self.panel:contains(x, y)
  end
  return true
end

function Dialog:getTooltipAt()
  return nil
end

function Dialog:_close()
  local callback = self.onClose
  self:hide()
  if callback then
    callback()
  end
end

function Dialog:handleKey(key)
  if not self.visible then
    return false
  end
  if key == "escape" or key == "return" or key == "kpenter" or key == "space" then
    self:_close()
    return true
  end
  return false
end

function Dialog:mousepressed(x, y, button)
  if not self.visible then
    return false
  end
  if button ~= 1 then
    return true
  end
  if not self:_containsBox(x, y) then
    self:_close()
    return true
  end
  self.pressedButton = nil
  if self.okButton:contains(x, y) then
    self.okButton.pressed = true
    self.pressedButton = self.okButton
  end
  return true
end

function Dialog:mousereleased(x, y, button)
  if not self.visible then
    return false
  end
  if button ~= 1 then
    return true
  end
  local pressedButton = self.pressedButton
  self.pressedButton = nil
  self.okButton.pressed = false
  if pressedButton and pressedButton:contains(x, y) and pressedButton.action then
    pressedButton.action()
  end
  return true
end

function Dialog:mousemoved(x, y)
  if not self.visible then
    return false
  end
  self.okButton.hovered = self.okButton:contains(x, y)
  return true
end

function Dialog:draw(canvas)
  if not self.visible then
    return
  end
  rebuildPanel(self)
  self.panel:setVisible(true)
  ModalPanelUtils.drawBackdrop(canvas)
  self._boxX, self._boxY, self._boxW, self._boxH = ModalPanelUtils.centerPanel(self.panel, canvas, self)
  self.panel:draw()
end

return Dialog
