-- One text field per line. Typing updates the text window preview and does not write the ROM.

local Button = require("ui.button")
local Panel = require("ui.panel")
local TextField = require("ui.text_field")
local ModalPanelUtils = require("ui.modals.panel_modal_utils")

local Dialog = {}
Dialog.__index = Dialog

local MAX_LINES = 16
local FIELD_CELL_W = 284

local function joinedText(lines)
  return table.concat(lines or {}, "\n")
end

local function fieldText(field)
  return (field and field.getText and field:getText()) or ""
end

function Dialog:_linesFromFields()
  local lines = {}
  for i, field in ipairs(self.fields or {}) do
    lines[i] = fieldText(field)
  end
  return lines
end

local function rebuildPanel(self)
  local lineCount = math.max(1, #(self.fields or {}))
  self.panel = Panel.new({
    cols = 1,
    rows = lineCount + 1,
    cellW = self.cellW,
    cellH = self.cellH,
    padding = self.padding,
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

  for i, field in ipairs(self.fields or {}) do
    self.panel:setCell(1, i, {
      component = field,
    })
  end
  self.panel:setCell(1, lineCount + 1, {
    component = self.closeButton,
  })
end

function Dialog.new()
  local self = setmetatable({
    visible = false,
    title = "Text lines",
    padding = nil,
    rowGap = nil,
    cellW = FIELD_CELL_W,
    cellH = nil,
    fieldH = nil,
    buttonH = nil,
    bgColor = nil,
    cellPaddingX = nil,
    cellPaddingY = nil,
    fields = {},
    window = nil,
    onStatus = nil,
    _appliedText = nil,
    _statusErr = nil,
    panel = nil,
    _boxX = nil,
    _boxY = nil,
    _boxW = nil,
    _boxH = nil,
  }, Dialog)

  ModalPanelUtils.applyPanelDefaults(self)
  self.cellW = FIELD_CELL_W
  self.fieldH = ModalPanelUtils.MODAL_BUTTON_H
  self.buttonH = ModalPanelUtils.MODAL_BUTTON_H
  self.closeButton = Button.new({
    text = "Close",
    w = FIELD_CELL_W,
    h = self.buttonH,
    transparent = true,
    action = function()
      self:hide()
    end,
  })
  self:_setLines({ "" }, 1)
  return self
end

function Dialog:isVisible()
  return self.visible
end

function Dialog:_focusedIndex()
  local current = self.panel and self.panel.focusedComponent or nil
  for i, field in ipairs(self.fields or {}) do
    if field == current or field.focused == true then
      return i
    end
  end
  return 1
end

function Dialog:_setLines(lines, focusIndex)
  if type(lines) ~= "table" or #lines == 0 then
    lines = { "" }
  end
  if #lines > MAX_LINES then
    local trimmed = {}
    for i = 1, MAX_LINES do
      trimmed[i] = lines[i] or ""
    end
    lines = trimmed
  end
  local fields = {}
  for i, line in ipairs(lines) do
    fields[i] = TextField.new({
      width = FIELD_CELL_W,
      height = self.fieldH,
      text = line or "",
    })
  end
  self.fields = fields
  rebuildPanel(self)
  focusIndex = math.max(1, math.min(#fields, math.floor(tonumber(focusIndex) or 1)))
  if self.panel then
    self.panel:setFocusedComponent(fields[focusIndex])
  end
end

function Dialog:show(opts)
  opts = opts or {}
  self.window = opts.window
  self.onStatus = opts.onStatus
  self.title = opts.title or "Text lines"
  self.visible = true
  self._statusErr = nil
  local lines = { "" }
  if self.window and self.window.getTextLines then
    lines = self.window:getTextLines()
  end
  self._appliedText = joinedText(lines)
  self:_setLines(lines, 1)
end

function Dialog:hide()
  self.visible = false
  for _, field in ipairs(self.fields or {}) do
    field:setFocused(false)
  end
  self.window = nil
  self.onStatus = nil
  self._appliedText = nil
  self._statusErr = nil
  if self.panel then
    self.panel:setVisible(false)
  end
  self._boxX, self._boxY, self._boxW, self._boxH = nil, nil, nil, nil
end

--- Push the current fields into the window when the text changed and every character has a tile.
function Dialog:applyPreview()
  if not (self.visible and self.window and self.window.setTextLines and self.window._closed ~= true) then
    return false
  end
  local lines = self:_linesFromFields()
  local text = joinedText(lines)
  if text == self._appliedText then
    return true
  end
  local ok, err = self.window:setTextLines(lines)
  if ok then
    self._appliedText = text
    if self._statusErr and self.onStatus then
      self.onStatus("")
    end
    self._statusErr = nil
    return true
  end
  if err ~= self._statusErr and self.onStatus then
    self.onStatus(err or "Text preview failed")
  end
  self._statusErr = err
  return false
end

function Dialog:insertLineAfter(index)
  local lines = self:_linesFromFields()
  if #lines >= MAX_LINES then
    return false
  end
  index = math.max(1, math.min(#lines, math.floor(tonumber(index) or #lines)))
  table.insert(lines, index + 1, "")
  self:_setLines(lines, index + 1)
  self:applyPreview()
  return true
end

function Dialog:removeLine(index)
  local lines = self:_linesFromFields()
  if #lines <= 1 then
    return false
  end
  index = math.floor(tonumber(index) or 0)
  if index < 1 or index > #lines then
    return false
  end
  table.remove(lines, index)
  self:_setLines(lines, math.min(index, #lines))
  self:applyPreview()
  return true
end

function Dialog:_cycleFocus(backwards)
  local count = #(self.fields or {})
  if count == 0 or not self.panel then
    return false
  end
  local index = self:_focusedIndex()
  if backwards then
    index = ((index - 2) % count) + 1
  else
    index = (index % count) + 1
  end
  self.panel:setFocusedComponent(self.fields[index])
  return true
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

function Dialog:handleKey(key)
  if not self.visible then
    return false
  end
  if key == "escape" then
    self:hide()
    return true
  end
  if key == "tab" then
    return self:_cycleFocus(false)
  end
  if key == "return" or key == "kpenter" then
    self:insertLineAfter(self:_focusedIndex())
    return true
  end
  if key == "backspace" then
    local index = self:_focusedIndex()
    local field = self.fields[index]
    if field and fieldText(field) == "" and (field.cursorPos or 1) <= 1 and not field.selectionStart then
      if self:removeLine(index) then
        return true
      end
    end
  end
  local handled = self.panel and self.panel:handleKey(key) == true
  if handled then
    self:applyPreview()
  end
  return handled
end

function Dialog:textinput(text)
  if not self.visible or not self.panel then
    return false
  end
  local handled = self.panel:textinput(text) == true
  if handled then
    self:applyPreview()
  end
  return handled
end

function Dialog:mousepressed(x, y, button)
  if not self.visible then
    return false
  end
  if button ~= 1 then
    return true
  end
  if not self:_containsBox(x, y) then
    self:hide()
    return true
  end
  return self.panel and self.panel:mousepressed(x, y, button) == true
end

function Dialog:mousereleased(x, y, button)
  if not self.visible or not self.panel then
    return false
  end
  return self.panel:mousereleased(x, y, button) == true
end

function Dialog:mousemoved(x, y)
  if not self.visible or not self.panel then
    return false
  end
  self.panel:mousemoved(x, y)
  return true
end

function Dialog:draw(canvas)
  if not self.visible then
    return
  end
  self:applyPreview()
  self.panel:setVisible(true)
  ModalPanelUtils.drawBackdrop(canvas)
  self._boxX, self._boxY, self._boxW, self._boxH = ModalPanelUtils.centerPanel(self.panel, canvas, self)
  self.panel:draw()
end

return Dialog
