-- text_editor_toolbar.lua
-- Scaffold for the text editor. With no buttons the strip is not drawn.

local ToolbarBase = require("ui.toolbars.toolbar_base")

local TextEditorToolbar = setmetatable({}, { __index = ToolbarBase })
TextEditorToolbar.__index = TextEditorToolbar

local function visibleButtonCount(self)
  local count = 0
  for _, button in ipairs(self.buttons or {}) do
    if button and button.visible ~= false then
      count = count + 1
    end
  end
  return count
end

function TextEditorToolbar.new(window, ctx, windowController)
  local self = setmetatable(ToolbarBase.new(window, {}), TextEditorToolbar)
  self.ctx = ctx
  self.windowController = windowController
  local _, _, _, hh = window:getHeaderRect()
  self.h = hh
  self:updatePosition()
  return self
end

function TextEditorToolbar:_getToolbarHeight(fallbackHeight)
  if visibleButtonCount(self) == 0 then
    return 0
  end
  return ToolbarBase._getToolbarHeight(self, fallbackHeight)
end

function TextEditorToolbar:draw()
  if visibleButtonCount(self) == 0 then
    return
  end
  ToolbarBase.draw(self)
end

return TextEditorToolbar
