local NumericSpinner = require("ui.numeric_spinner")
local Button = require("ui.button")
local Panel = require("ui.panel")
local ModalPanelUtils = require("ui.modals.panel_modal_utils")

local Dialog = {}
Dialog.__index = Dialog

local function rebuildPanel(self)
  self.panel = Panel.new({
    cols = 2,
    rows = 4,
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

  self.panel:setCell(1, 1, { text = "Bank:" })
  self.panel:setCell(2, 1, { component = self.bankSpinner })
  self.panel:setCell(1, 2, { text = "Page:" })
  self.panel:setCell(2, 2, { component = self.pageButton })
  self.panel:setCell(1, 3, { component = self.applyButton })
  self.panel:setCell(2, 3, { component = self.cancelButton })
  self.panel:setCell(1, 4, { text = "Esc) Close", colspan = 2 })
end

function Dialog.new()
  local self = setmetatable({
    visible = false,
    title = "Override bank index",
    padding = nil,
    rowGap = nil,
    buttonGap = nil,
    cellW = nil,
    cellH = nil,
    buttonW = 68,
    buttonH = ModalPanelUtils.MODAL_BUTTON_H,
    bgColor = nil,
    cellPaddingX = nil,
    cellPaddingY = nil,
    onConfirm = nil,
    onCancel = nil,
    onChange = nil,
    page = 1,
    panel = nil,
  }, Dialog)

  self.bankSpinner = NumericSpinner.new({
    value = 0,
    min = 0,
    max = 0,
    step = 1,
    valueWidth = 32,
    onChange = function()
      self:_notifyChange()
    end,
  })

  self.pageButton = Button.new({
    text = "One",
    tooltip = "Page: One",
    w = self.buttonW,
    h = self.buttonH,
    transparent = true,
    textAlign = "left",
    contentPaddingX = 4,
    action = function()
      self:togglePage()
    end,
  })

  self.applyButton = Button.new({
    text = "Apply",
    w = self.buttonW,
    h = self.buttonH,
    transparent = true,
    action = function()
      self:_confirm()
    end,
  })

  self.cancelButton = Button.new({
    text = "Cancel",
    w = self.buttonW,
    h = self.buttonH,
    transparent = true,
    action = function()
      self:_cancel()
    end,
  })

  ModalPanelUtils.applyPanelDefaults(self)
  self.buttonGap = self.colGap
  rebuildPanel(self)
  return self
end

function Dialog:getBankIndex()
  return math.floor(tonumber(self.bankSpinner.value) or 0)
end

function Dialog:getPage()
  return (self.page == 2) and 2 or 1
end

function Dialog:_updatePageButtonVisual()
  local page = self:getPage()
  self.pageButton.text = (page == 2) and "Two" or "One"
  self.pageButton.tooltip = "Page: " .. self.pageButton.text
end

function Dialog:togglePage()
  self.page = (self:getPage() == 2) and 1 or 2
  self:_updatePageButtonVisual()
  self:_notifyChange()
  return self.page
end

function Dialog:_notifyChange()
  if type(self.onChange) == "function" then
    self.onChange(self:getBankIndex(), self:getPage())
  end
end

function Dialog:isVisible()
  return self.visible
end

function Dialog:show(opts)
  opts = opts or {}
  self.title = opts.title or "Override bank index"
  self.onConfirm = opts.onConfirm
  self.onCancel = opts.onCancel
  self.onChange = opts.onChange
  self.visible = true

  local maxBank = math.max(0, math.floor(tonumber(opts.maxBank) or 0))
  local initial = math.floor(tonumber(opts.initialBank) or 0)
  if initial < 0 then
    initial = 0
  end
  if initial > maxBank then
    initial = maxBank
  end
  self.bankSpinner.min = 0
  self.bankSpinner.max = maxBank
  self.bankSpinner:setValue(initial)
  if self.bankSpinner.value ~= initial then
    self.bankSpinner.value = initial
  end

  self.page = (tonumber(opts.initialPage) == 2) and 2 or 1
  self:_updatePageButtonVisual()

  self.pageButton.pressed = false
  self.pageButton.hovered = false
  self.applyButton.pressed = false
  self.cancelButton.pressed = false
  self.applyButton.hovered = false
  self.cancelButton.hovered = false
  rebuildPanel(self)
  self:_notifyChange()
end

function Dialog:hide()
  self.visible = false
  self.pageButton.pressed = false
  self.pageButton.hovered = false
  self.applyButton.pressed = false
  self.cancelButton.pressed = false
  self.applyButton.hovered = false
  self.cancelButton.hovered = false
  self.onConfirm = nil
  self.onCancel = nil
  self.onChange = nil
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

function Dialog:getTooltipAt(x, y)
  if not self.visible or not self.panel or not self:_containsBox(x, y) then
    return nil
  end
  return self.panel:getTooltipAt(x, y)
end

function Dialog:_confirm()
  local callback = self.onConfirm
  if callback then
    local ok = callback(self:getBankIndex(), self:getPage())
    if ok == false then
      return false
    end
  end
  self:hide()
  return true
end

function Dialog:_cancel()
  local callback = self.onCancel
  self:hide()
  if callback then
    callback()
  end
  return true
end

function Dialog:handleKey(key)
  if not self.visible then return false end
  if key == "escape" then
    self:_cancel()
    return true
  end
  if key == "return" or key == "kpenter" then
    self:_confirm()
    return true
  end
  if key == "left" or key == "down" then
    self.bankSpinner:adjust(-1)
    return true
  end
  if key == "right" or key == "up" then
    self.bankSpinner:adjust(1)
    return true
  end
  if key == "tab" or key == "space" then
    self:togglePage()
    return true
  end
  return false
end

function Dialog:textinput(_text)
  return false
end

function Dialog:mousepressed(x, y, button)
  if not self.visible then return false end
  if button ~= 1 then return true end
  if not self:_containsBox(x, y) then
    self:_cancel()
    return true
  end
  return self.panel and self.panel:mousepressed(x, y, button) or true
end

function Dialog:mousereleased(x, y, button)
  if not self.visible then return false end
  return self.panel and self.panel:mousereleased(x, y, button) or true
end

function Dialog:mousemoved(x, y)
  if not self.visible then return false end
  if self.panel then
    self.panel:mousemoved(x, y)
  end
  return true
end

function Dialog:draw(canvas)
  if not self.visible then return end
  ModalPanelUtils.refreshTargetMetrics(self)
  if not self.panel then
    rebuildPanel(self)
  else
    self.panel.cellW = self.cellW
    self.panel.cellH = self.cellH
    self.panel.padding = self.padding
    self.panel.spacingX = self.buttonGap
    self.panel.spacingY = self.rowGap
    self.panel.cellPaddingX = self.cellPaddingX
    self.panel.cellPaddingY = self.cellPaddingY
    self.panel.title = self.title
    self.panel.titleH = self.titleH
    self.panel.bgColor = self.bgColor
    self.panel.titleBgColor = self.titleBgColor
    ModalPanelUtils.syncPanelChrome(self.panel, self)
    self.panel:setVisible(true)
  end
  ModalPanelUtils.drawBackdrop(canvas)
  self._boxX, self._boxY, self._boxW, self._boxH = ModalPanelUtils.centerPanel(self.panel, canvas, self)
  self.panel:draw()
end

return Dialog
