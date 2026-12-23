local colors = require("app_colors")
local Text = require("utils.text_utils")
local Helpers = require("ui.taskbar.helpers")

local M = {}

local RADIUS = 2
local RIGHT_PAD = 2
local TILE_BG = { 0, 0.56, 0 }
local EDIT_BG = { 0.82, 0.64, 0.16 }

function M.install(Taskbar, HelpersModule)
  HelpersModule = HelpersModule or Helpers

  local function layout(self)
    local bw = HelpersModule.TASKBAR_MODE_SLOT_W
    local bh = HelpersModule.TASKBAR_MODE_SLOT_H
    local edit = self.app and self.app.mode == "edit"
    local label = edit and "Edit" or "Tile"
    local font = love.graphics.getFont()
    local tw = (font and font:getWidth(label)) or 0
    local th = (font and font:getHeight()) or 0
    local bx = math.floor((tonumber(self.x) or 0) + (tonumber(self.w) or 0) - RIGHT_PAD - bw)
    local by = math.floor((tonumber(self.y) or 0) + ((tonumber(self.h) or 0) - bh) / 2)
    return {
      x = bx,
      y = by,
      w = bw,
      h = bh,
      label = label,
      bg = edit and EDIT_BG or TILE_BG,
      fg = edit and colors.black or colors.white,
      tw = tw,
      th = th,
    }
  end

  function Taskbar:_modeIndicatorVisible()
    return HelpersModule.appHasLoadedRom(self.app) == true
  end

  function Taskbar:_modeIndicatorWidth()
    return HelpersModule.TASKBAR_MODE_SLOT_W
  end

  function Taskbar:_modeIndicatorRightPad()
    return RIGHT_PAD
  end

  function Taskbar:_modeIndicatorContains(px, py)
    if not self:_modeIndicatorVisible() then
      return false
    end
    local L = layout(self)
    return HelpersModule.pointInRect(px, py, L.x, L.y, L.w, L.h)
  end

  function Taskbar:_toggleMode()
    local app = self and self.app
    if not app then
      return
    end
    if app._buildCtx then
      local ctx = app:_buildCtx()
      if ctx and ctx.getMode and ctx.setMode then
        local nextMode = (ctx.getMode() == "edit") and "tile" or "edit"
        ctx.setMode(nextMode)
        return
      end
    end
    app.mode = (app.mode == "edit") and "tile" or "edit"
  end

  function Taskbar:_drawModeIndicator()
    local L = layout(self)
    if not self:_modeIndicatorVisible() then
      local c = HelpersModule.TASKBAR_SLOT_COLOR
      love.graphics.setColor(c[1], c[2], c[3], 1)
      love.graphics.rectangle("fill", L.x, L.y, L.w, L.h, RADIUS, RADIUS)
      love.graphics.setColor(colors.white)
      return
    end

    love.graphics.setColor(L.bg[1], L.bg[2], L.bg[3], 1)
    love.graphics.rectangle("fill", L.x, L.y, L.w, L.h, RADIUS, RADIUS)
    local tx = math.floor(L.x + (L.w - L.tw) * 0.5)
    local ty = math.floor(L.y + (L.h - L.th) * 0.5)
    Text.print(L.label, tx, ty, {
      color = { L.fg[1], L.fg[2], L.fg[3], 1 },
      literalColor = true,
    })
    love.graphics.setColor(colors.white)
  end
end

return M
