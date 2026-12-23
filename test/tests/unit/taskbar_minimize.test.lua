local Taskbar = require("ui.taskbar")
local WM = require("controllers.window.window_controller")
local ContextualMenuController = require("controllers.ui.contextual_menu_controller")
local images = require("images")

describe("taskbar.lua - minimized windows strip", function()
  local function countScrollButtons(toolbar)
    local n = 0
    for _, b in ipairs(toolbar.buttons or {}) do
      if b.isMinimizedScrollButton == true then
        n = n + 1
      end
    end
    return n
  end

  local function minimizedToolbarButtons(toolbar)
    local out = {}
    for _, b in ipairs(toolbar.buttons or {}) do
      if b.isMinimizedWindowButton == true then
        out[#out + 1] = b
      end
    end
    return out
  end

  local function buttonForWindow(toolbar, win)
    for _, b in ipairs(minimizedToolbarButtons(toolbar)) do
      if b.minimizedWindow == win then
        return b
      end
    end
    return nil
  end

  local function iconSource(icon)
    -- Taskbar may wrap icons in a katsudo animation object.
    if icon and icon.img then
      return icon.img
    end
    return icon
  end

  local function menuItemTexts(menu)
    local texts = {}
    for _, item in ipairs(menu.items or {}) do
      texts[#texts + 1] = item.text
    end
    return texts
  end

  local function mainMenuPanel(taskbar)
    return taskbar.menuController and taskbar.menuController.panel or nil
  end

  local function panelMenuTexts(panel)
    local texts = {}
    for row = 1, panel.rows or 0 do
      local rowCells = panel.cells[row] or {}
      for col = 1, panel.cols or 0 do
        local cell = rowCells[col]
        local text = cell and cell.button and cell.button.text or nil
        if text then
          texts[#texts + 1] = text
          break
        end
      end
    end
    return texts
  end

  it("shows minimized window button and restores window on click while preserving collapse", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local win = {
      title = "Palette",
      kind = "palette",
      _closed = false,
      _collapsed = true,
      _minimized = false,
      dragging = false,
      resizing = false,
    }
    wm:add(win)
    wm:setFocus(win)

    -- Window taskbar button exists before minimizing.
    taskbar:updateLayout(320, 240)
    expect(#taskbar.minimizedWindows).toBe(1)
    expect(#taskbar.buttons).toBe(15) -- Menu + 2 scroll placeholders + 12 kind slots
    expect(countScrollButtons(taskbar)).toBe(2)

    local minimized = wm:minimizeWindow(win)
    expect(minimized).toBeTruthy()
    expect(win._minimized).toBeTruthy()
    expect(win._collapsed).toBeTruthy()

    taskbar:updateLayout(320, 240)

    expect(#taskbar.minimizedWindows).toBe(1)
    expect(#taskbar.buttons).toBe(15) -- Menu + 2 scroll placeholders + 12 kind slots
    expect(countScrollButtons(taskbar)).toBe(2)

    local minis = minimizedToolbarButtons(taskbar)
    expect(#minis).toBe(1)
    local btn = minis[1]
    expect(btn).toBeTruthy()
    expect(btn.text).toBeNil()

    local clickX = btn.x + math.floor(btn.w / 2)
    local clickY = btn.y + math.floor(btn.h / 2)
    expect(taskbar:mousepressed(clickX, clickY, 1)).toBeTruthy()
    expect(taskbar:mousereleased(clickX, clickY, 1)).toBeTruthy()

    expect(win._minimized).toBeFalsy()
    expect(win._collapsed).toBeTruthy()
    expect(#taskbar.minimizedWindows).toBe(1)
    expect(#taskbar.buttons).toBe(15) -- Menu + 2 scroll placeholders + 12 kind slots
    expect(countScrollButtons(taskbar)).toBe(2)
    expect(wm:getFocus()).toBe(win)
  end)

  it("uses the ROM window icon for ROM-backed bank windows", function()
    images.windows_icons = images.windows_icons or {}
    local originalChrIcon = images.windows_icons.icon_chr_window
    local originalRomIcon = images.windows_icons.icon_rom_window
    local chrIcon = {
      getWidth = function() return 15 end,
      getHeight = function() return 15 end,
    }
    local romIcon = {
      getWidth = function() return 15 end,
      getHeight = function() return 15 end,
    }
    images.windows_icons.icon_chr_window = chrIcon
    images.windows_icons.icon_rom_window = romIcon

    local ok, err = pcall(function()
      local wm = WM.new()
      local app = {
        wm = wm,
        canvas = {
          getWidth = function() return 320 end,
          getHeight = function() return 240 end,
        },
      }
      local taskbar = Taskbar.new(app, { h = 15 })
      wm.taskbar = taskbar
      taskbar:updateLayout(320, 240)

      local chrWin = {
        title = "CHR Banks",
        kind = "chr",
        _closed = false,
        _minimized = false,
      }
      local romWin = {
        title = "ROM Banks",
        kind = "chr",
        isRomWindow = true,
        _closed = false,
        _minimized = false,
      }
      wm:add(chrWin)
      wm:add(romWin)

      taskbar:updateLayout(320, 240)

      local chrButton = buttonForWindow(taskbar, chrWin)
      local romButton = buttonForWindow(taskbar, romWin)
      expect(chrButton).toBeTruthy()
      expect(romButton).toBeTruthy()
      expect(iconSource(chrButton.icon)).toBe(chrIcon)
      expect(iconSource(romButton.icon)).toBe(romIcon)
    end)

    images.windows_icons.icon_chr_window = originalChrIcon
    images.windows_icons.icon_rom_window = originalRomIcon
    if not ok then
      error(err)
    end
  end)

  it("minimizes all windows and appends their buttons to the strip", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local w1 = { title = "Alpha", kind = "palette", _closed = false, _minimized = false, _collapsed = false }
    local w2 = { title = "Beta", kind = "chr", _closed = false, _minimized = false, _collapsed = true }
    wm:add(w1)
    wm:add(w2)
    wm:setFocus(w2)

    taskbar:updateLayout(320, 240)
    expect(#taskbar.minimizedWindows).toBe(2)
    expect(#taskbar.buttons).toBe(15) -- Menu + 2 scroll placeholders + 12 kind slots
    expect(countScrollButtons(taskbar)).toBe(2)

    expect(wm:minimizeAll()).toBeTruthy()
    taskbar:updateLayout(320, 240)

    expect(w1._minimized).toBeTruthy()
    expect(w2._minimized).toBeTruthy()
    expect(w2._collapsed).toBeTruthy()
    expect(#taskbar.minimizedWindows).toBe(2)
    expect(#taskbar.buttons).toBe(15) -- Menu + 2 scroll placeholders + 12 kind slots
    expect(countScrollButtons(taskbar)).toBe(2)
    local minis = minimizedToolbarButtons(taskbar)
    expect(#minis).toBe(2)
    expect(minis[1].text).toBeNil()
    expect(minis[2].text).toBeNil()
    expect(minis[1].minimizedWindow).toBe(w2)
    expect(minis[2].minimizedWindow).toBe(w1)
  end)

  it("maximizes all windows by restoring minimized state while preserving collapse", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local wins = {
      { title = "Alpha", kind = "palette", _closed = false, _minimized = false, _collapsed = true },
      { title = "Beta", kind = "chr", _closed = false, _minimized = false, _collapsed = false },
      { title = "Gamma", kind = "ppu_frame", _closed = false, _minimized = false, _collapsed = true },
      { title = "Delta", kind = "pattern_table", _closed = false, _minimized = false, _collapsed = false },
      { title = "Epsilon", kind = "sketch_canvas", _closed = false, _minimized = false, _collapsed = false },
    }
    for _, w in ipairs(wins) do
      wm:add(w)
    end
    wm:minimizeAll()
    taskbar:updateLayout(320, 240)
    expect(#taskbar.minimizedWindows).toBe(5)

    expect(wm:maximizeAll()).toBeTruthy()
    taskbar:updateLayout(320, 240)

    for _, w in ipairs(wins) do
      expect(w._minimized).toBeFalsy()
    end
    expect(wins[1]._collapsed).toBeTruthy()
    expect(wins[2]._collapsed).toBeFalsy()
    expect(wins[3]._collapsed).toBeTruthy()
    expect(#taskbar.minimizedWindows).toBe(5)
    expect(#taskbar.buttons).toBe(15) -- Menu + 2 scroll placeholders + 12 kind slots
    expect(countScrollButtons(taskbar)).toBe(2)
  end)

  it("shows recent projects in a submenu and disambiguates duplicate stems", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      recentProjects = {
        "/tmp/project_a/foo",
        "/tmp/project_b/foo",
        "/tmp/project_c/bar",
      },
      hasLoadedROM = function()
        return true
      end,
      getRecentProjects = function(self)
        return self.recentProjects
      end,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local items = taskbar:_buildMainMenuItems()
    local recentItem = nil
    for _, item in ipairs(items) do
      if item.text == "Recent Projects" then
        recentItem = item
        break
      end
    end

    expect(recentItem).toBeTruthy()
    expect(recentItem.enabled).toBe(true)
    expect(items[1].text).toBe("Recent Projects")
    expect(items[2].text).toBe("Windows")
    expect(items[3].text).toBe("Quit")
    expect(items[4].text).toBe("Close Project")
    expect(items[5].text).toBe("Settings")
    expect(items[6].text).toBe("Save")

    local children = recentItem.children()
    expect(menuItemTexts({ items = children })).toEqual({
      "project_a/foo",
      "project_b/foo",
      "bar",
    })
    expect(children[1].tooltip).toBe("/tmp/project_a/foo.lua")
    expect(children[2].tooltip).toBe("/tmp/project_b/foo.lua")
    expect(children[3].tooltip).toBe("/tmp/project_c/bar.lua")

    local opened = {}
    app.openRecentProject = function(_, path)
      opened[#opened + 1] = path
    end
    children[1].callback()
    children[2].callback()
    children[3].callback()
    expect(opened).toEqual({
      "/tmp/project_a/foo",
      "/tmp/project_b/foo",
      "/tmp/project_c/bar",
    })

    local windowsItem = items[2]
    expect(windowsItem.enabled).toBe(true)
    local windowsChildren = windowsItem.children()
    expect(menuItemTexts({ items = windowsChildren })).toEqual({
      "New Window",
      "Expand all",
      "Collapse all",
      "Sort by title",
      "Sort by kind",
      "Minimize all",
      "Maximize all",
    })
  end)

  it("keeps kind slots in place when a minimized button is dragged", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local wins = {
      { title = "Beta", kind = "static_art", _closed = false, _minimized = false },
      { title = "Alpha", kind = "palette", _closed = false, _minimized = false },
      { title = "Gamma", kind = "animation", _closed = false, _minimized = false },
    }
    for _, w in ipairs(wins) do
      wm:add(w)
      wm:minimizeWindow(w)
    end
    taskbar:updateLayout(320, 240)

    local minis = minimizedToolbarButtons(taskbar)
    -- Kind slots stay in kind order: animation, static tiles, palette.
    expect(minis[1].minimizedWindow).toBe(wins[3])
    expect(minis[2].minimizedWindow).toBe(wins[1])
    expect(minis[3].minimizedWindow).toBe(wins[2])

    local dragged = minis[1]
    local target = minis[3]
    local sx = dragged.x + math.floor(dragged.w / 2)
    local sy = dragged.y + math.floor(dragged.h / 2)
    local tx = target.x + math.floor(target.w / 2)
    local ty = target.y + math.floor(target.h / 2)

    expect(taskbar:mousepressed(sx, sy, 1)).toBeTruthy()
    taskbar:mousemoved(tx, ty)
    expect(taskbar:mousereleased(tx, ty, 1)).toBeTruthy()

    minis = minimizedToolbarButtons(taskbar)
    expect(minis[1].minimizedWindow).toBe(wins[3])
    expect(minis[2].minimizedWindow).toBe(wins[1])
    expect(minis[3].minimizedWindow).toBe(wins[2])
    -- Drag should not restore the dragged window, and kind slots keep their order.
    expect(wins[3]._minimized).toBeTruthy()
  end)

  it("marks the focused window button as focused for full-opacity content", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local w1 = { title = "Alpha", kind = "static_art", _closed = false, _minimized = false }
    local w2 = { title = "Beta", kind = "palette", _closed = false, _minimized = false }
    wm:add(w1)
    wm:add(w2)

    wm:setFocus(w2)
    taskbar:updateLayout(320, 240)

    local b1 = buttonForWindow(taskbar, w1)
    local b2 = buttonForWindow(taskbar, w2)
    expect(b1).toBeTruthy()
    expect(b2).toBeTruthy()
    expect(b1.underlayOnHoverOnly).toBe(true)
    expect(b2.underlayOnHoverOnly).toBe(true)
    expect(b1.bgColor).toBeNil()
    expect(b2.bgColor).toBeNil()
    expect(b1.focused).toBeFalsy()
    expect(b2.focused).toBeTruthy()

    wm:setFocus(w1)
    taskbar:updateLayout(320, 240)

    b1 = buttonForWindow(taskbar, w1)
    b2 = buttonForWindow(taskbar, w2)
    expect(b1.bgColor).toBeNil()
    expect(b2.bgColor).toBeNil()
    expect(b1.focused).toBeTruthy()
    expect(b2.focused).toBeFalsy()
  end)

  it("hides ROM-dependent menu actions when no ROM is loaded", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      appEditState = {},
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
      hasLoadedROM = function() return false end,
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar

    taskbar:updateLayout(320, 240)

    local panel = mainMenuPanel(taskbar)
    expect(panel).toBeTruthy()
    expect(panelMenuTexts(panel)).toEqual({
      "Windows >",
      "Quit",
      "Settings",
    })
  end)

  it("treats the bottom-right mode indicator as interactive", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      mode = "tile",
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
      hasLoadedROM = function() return true end,
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar

    taskbar:updateLayout(320, 240)

    local hoverY = taskbar.y + math.floor(taskbar.h / 2)
    local hoverX = nil
    for x = taskbar.x + taskbar.w, taskbar.x, -1 do
      if taskbar:isInteractiveAt(x, hoverY) and not taskbar:getButtonAt(x, hoverY) then
        hoverX = x
        break
      end
    end

    expect(hoverX ~= nil).toBe(true)
    expect(taskbar:isInteractiveAt(hoverX, hoverY)).toBe(true)
  end)

  it("keeps an inactive mode slot when no project is loaded", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      mode = "tile",
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
      hasLoadedROM = function() return false end,
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    wm:add({ title = "Alpha", kind = "palette", _closed = false, _minimized = false })
    wm:add({ title = "Zulu", kind = "palette", _closed = false, _minimized = false })
    taskbar:updateLayout(320, 240)

    expect(taskbar:_modeIndicatorVisible()).toBe(false)
    local hoverY = taskbar.y + math.floor(taskbar.h / 2)
    for x = math.floor(taskbar.x), math.floor(taskbar.x + taskbar.w) do
      expect(taskbar:_modeIndicatorContains(x, hoverY)).toBe(false)
    end

    local canvas = love.graphics.newCanvas(320, 240)
    love.graphics.push("all")
    local drew, drawErr = pcall(function()
      love.graphics.setCanvas({ canvas, depthstencil = true })
      love.graphics.origin()
      love.graphics.clear(0, 0, 0, 0)
      taskbar:draw()
    end)
    love.graphics.setStencilTest()
    love.graphics.setCanvas()
    love.graphics.pop()
    if not drew then
      error(drawErr, 0)
    end
    local img = canvas:newImageData()
    local paintedBadge = false
    local y0 = math.floor(taskbar.y)
    local y1 = math.floor(taskbar.y + taskbar.h - 1)
    for py = y0, y1 do
      for px = 0, 319 do
        local r, g, b = img:getPixel(px, py)
        if r < 0.05 and g > 0.4 and b < 0.05 then
          paintedBadge = true
          break
        end
      end
      if paintedBadge then
        break
      end
    end
    expect(paintedBadge).toBe(false)
    local last = taskbar.buttons[#taskbar.buttons]
    local modeSlotW = 27
    local rightPad = taskbar:_modeIndicatorRightPad()
    expect(math.floor(last.x + last.w)).toBe(math.floor(taskbar.x + taskbar.w - modeSlotW - rightPad - 1))
    local hiddenW = taskbar.w

    local slotLeft = math.floor(taskbar.x + taskbar.w - rightPad - modeSlotW)
    local slotX = slotLeft + math.floor(modeSlotW / 2)
    local slotY = math.floor(taskbar.y + taskbar.h / 2)
    local sr, sg, sb = img:getPixel(slotX, slotY)
    local expected = 0x36 / 255
    expect(math.abs(sr - expected) < 0.02).toBe(true)
    expect(math.abs(sg - expected) < 0.02).toBe(true)
    expect(math.abs(sb - expected) < 0.02).toBe(true)
    local painted = 0
    for px = slotLeft, slotLeft + modeSlotW - 1 do
      local r, g, b = img:getPixel(px, slotY)
      if math.abs(r - expected) < 0.02 and math.abs(g - expected) < 0.02 and math.abs(b - expected) < 0.02 then
        painted = painted + 1
      end
    end
    expect(painted).toBe(modeSlotW)
    expect(taskbar:isInteractiveAt(slotX, hoverY)).toBe(false)

    local clickX = slotX
    expect(taskbar:mousepressed(clickX, hoverY, 1)).toBe(true)
    expect(taskbar:mousereleased(clickX, hoverY, 1)).toBe(true)
    expect(app.mode).toBe("tile")

    app.hasLoadedROM = function() return true end
    taskbar:updateLayout(320, 240)
    expect(taskbar:_modeIndicatorVisible()).toBe(true)
    expect(taskbar.w).toBe(hiddenW)
    expect(taskbar:_modeIndicatorContains(taskbar.x + taskbar.w - taskbar:_modeIndicatorRightPad() - 1, hoverY)).toBe(true)

    local UiFont = require("ui.ui_font")
    local previousFont = love.graphics.getFont()
    local appFont = UiFont.load(16)
    if appFont then
      love.graphics.setFont(appFont)
    end
    local loadedCanvas = love.graphics.newCanvas(320, 240)
    love.graphics.push("all")
    local loadedDrew, loadedErr = pcall(function()
      love.graphics.setCanvas({ loadedCanvas, depthstencil = true })
      love.graphics.origin()
      love.graphics.clear(0, 0, 0, 0)
      taskbar:draw()
    end)
    love.graphics.setStencilTest()
    love.graphics.setCanvas()
    love.graphics.pop()
    if previousFont then
      love.graphics.setFont(previousFont)
    end
    if not loadedDrew then
      error(loadedErr, 0)
    end
    local loadedImg = loadedCanvas:newImageData()
    local tileR, tileG, tileB = loadedImg:getPixel(slotLeft + 2, slotY)
    expect(tileR < 0.05).toBe(true)
    expect(tileG > 0.4).toBe(true)
    expect(tileB < 0.05).toBe(true)
  end)

  it("sorts minimized windows by the defined visual kind order", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local wins = {
      {
        title = "Zulu Other",
        kind = "mystery",
        layers = {},
        _closed = false,
        _minimized = false,
      },
      {
        title = "Hotel ROM Palette",
        kind = "rom_palette",
        layers = {},
        _closed = false,
        _minimized = false,
      },
      {
        title = "Golf Palette",
        kind = "palette",
        layers = {},
        _closed = false,
        _minimized = false,
      },
      {
        title = "Foxtrot PPU",
        kind = "ppu_frame",
        layers = {},
        _closed = false,
        _minimized = false,
      },
      {
        title = "Echo Static Tile",
        kind = "static_art",
        layers = {
          { kind = "tile" },
        },
        getActiveLayerIndex = function() return 1 end,
        _closed = false,
        _minimized = false,
      },
      {
        title = "Delta Static Sprite",
        kind = "static_art",
        layers = {
          { kind = "sprite" },
        },
        getActiveLayerIndex = function() return 1 end,
        _closed = false,
        _minimized = false,
      },
      {
        title = "Charlie Animated Tile",
        kind = "animation",
        layers = {
          { kind = "tile" },
        },
        getActiveLayerIndex = function() return 1 end,
        _closed = false,
        _minimized = false,
      },
      {
        title = "Bravo Animated Sprite",
        kind = "animation",
        layers = {
          { kind = "sprite" },
        },
        getActiveLayerIndex = function() return 1 end,
        _closed = false,
        _minimized = false,
      },
      {
        title = "Alpha CHR",
        kind = "chr",
        layers = {},
        _closed = false,
        _minimized = false,
      },
    }

    for _, win in ipairs(wins) do
      wm:add(win)
      wm:minimizeWindow(win)
    end
    taskbar:updateLayout(320, 240)

    taskbar.sortKindButton.action()

    local minis = minimizedToolbarButtons(taskbar)
    local orderedTitles = {}
    for i, btn in ipairs(minis) do
      orderedTitles[i] = btn.minimizedWindow.title
    end

    expect(orderedTitles).toEqual({
      "Alpha CHR",
      "Bravo Animated Sprite",
      "Charlie Animated Tile",
      "Delta Static Sprite",
      "Echo Static Tile",
      "Foxtrot PPU",
      "Golf Palette",
      "Hotel ROM Palette",
      "Zulu Other",
    })
  end)

  it("sort by title also collapses and stacks non-minimized windows", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local function makeWin(title)
      return {
        title = title,
        kind = "ppu_frame",
        headerH = 15,
        x = 200,
        y = 180,
        _closed = false,
        _minimized = false,
        _collapsed = false,
        getScreenRect = function(self)
          return self.x, self.y, 20, 40
        end,
      }
    end
    local wB = makeWin("Beta")
    local wA = makeWin("Alpha")
    wm:add(wB)
    wm:add(wA)

    local prevCollapse = WM.LAYOUT_STACKS_COLLAPSE_WINDOWS
    WM.LAYOUT_STACKS_COLLAPSE_WINDOWS = true
    taskbar.sortAlphaButton.action()
    WM.LAYOUT_STACKS_COLLAPSE_WINDOWS = prevCollapse

    expect(wA._collapsed).toBe(true)
    expect(wB._collapsed).toBe(true)
    expect(wA.x).toBe(wB.x)
    expect(wA.x).toBe(30)
    expect(wA.y).toBeLessThan(wB.y)
  end)

  it("uses full-opacity button content by default; menus pass explicit normalContentAlpha", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    for _, button in ipairs(taskbar.buttons) do
      if not button.isMinimizedWindowButton then
        expect(button.normalContentAlpha).toBeNil()
      end
    end

    local panel = mainMenuPanel(taskbar)
    expect(panel).toBeTruthy()
    for row = 1, panel.rows do
      local cell = panel.cells[row][1]
      if cell and cell.button then
        expect(cell.button.normalContentAlpha).toBe(ContextualMenuController.NORMAL_CONTENT_ALPHA)
      end
    end
  end)

  it("groups taskbar buttons by kind and lists those windows after a click", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local zulu = { title = "Zulu", kind = "palette", _closed = false, _minimized = false }
    local banks = { title = "Banks", kind = "chr", _closed = false, _minimized = false }
    local alpha = { title = "Alpha", kind = "palette", _closed = false, _minimized = false }
    wm:add(zulu)
    wm:add(banks)
    wm:add(alpha)
    wm:setFocus(banks)
    taskbar:updateLayout(320, 240)

    local groups = {}
    for _, button in ipairs(taskbar.buttons) do
      if button.isKindGroupButton == true then
        groups[#groups + 1] = button
      end
    end
    expect(#groups).toBe(1)
    expect(groups[1].kindGroupKey).toBe("palette")
    expect(groups[1].kindGroupHasFocus).toBeFalsy()
    local banksButton = nil
    for _, button in ipairs(taskbar.buttons) do
      if button.minimizedWindow == banks then
        banksButton = button
      end
    end
    expect(banksButton).toBeTruthy()
    expect(banksButton.isKindGroupButton).toBeFalsy()
    expect(banksButton.focused).toBe(true)

    local px = groups[1].x + 1
    local py = groups[1].y + 1
    taskbar:mousemoved(px, py)
    expect(taskbar.kindGroupMenu == nil or taskbar.kindGroupMenu:isVisible() ~= true).toBeTruthy()

    expect(taskbar:mousepressed(px, py, 1)).toBeTruthy()
    expect(taskbar:mousereleased(px, py, 1)).toBeTruthy()
    local menu = taskbar.kindGroupMenu
    expect(menu).toBeTruthy()
    expect(menu:isVisible()).toBeTruthy()
    expect(menuItemTexts(menu)).toEqual({ "Alpha", "Zulu" })
    expect(menu.items[1].icon).toBe(groups[1].icon)
    expect(menu.items[2].icon).toBe(groups[1].icon)
    expect(menu.items[1].skipIconContrastAdapt).toBe(false)

    local panel = menu.panel
    local textButton = nil
    for row = 1, panel.rows do
      for col = 1, panel.cols do
        local cell = panel.cells[row][col]
        if cell and cell.button and cell.button.text == "Alpha" then
          textButton = cell.button
        end
      end
    end
    expect(textButton).toBeTruthy()
    local clickX = textButton.x + 2
    local clickY = textButton.y + 2
    expect(taskbar:mousepressed(clickX, clickY, 1)).toBeTruthy()
    expect(taskbar:mousereleased(clickX, clickY, 1)).toBeTruthy()
    expect(wm:getFocus()).toBe(alpha)
    expect(alpha._minimized).toBeFalsy()
  end)

  it("opens the group context menu on right click and leaves a single window on the header menu", function()
    local MouseInput = require("controllers.input.mouse_input")
    local wm = WM.new()
    local shownGroup = nil
    local shownHeader = nil
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
      hideAppContextMenus = function() end,
      showKindGroupContextMenu = function(_, windows)
        shownGroup = windows
      end,
      showWindowHeaderContextMenu = function(_, win)
        shownHeader = win
      end,
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar

    local zulu = { title = "Zulu", kind = "palette", _closed = false, _minimized = false }
    local banks = { title = "Banks", kind = "chr", _closed = false, _minimized = false }
    local alpha = { title = "Alpha", kind = "palette", _closed = false, _minimized = false }
    wm:add(zulu)
    wm:add(banks)
    wm:add(alpha)
    taskbar:updateLayout(320, 240)

    local groupButton = nil
    for _, button in ipairs(taskbar.buttons) do
      if button.isKindGroupButton == true then
        groupButton = button
        break
      end
    end
    expect(groupButton).toBeTruthy()

    MouseInput.setup({
      wm = function() return wm end,
      getMode = function() return "tile" end,
      getPainting = function() return false end,
      setPainting = function() end,
      app = app,
    }, { active = false, pending = false }, { active = false }, {})

    local px = groupButton.x + 1
    local py = groupButton.y + 1
    expect(taskbar:mousepressed(px, py, 2)).toBeTruthy()
    expect(taskbar.kindGroupMenu == nil or taskbar.kindGroupMenu:isVisible() ~= true).toBeTruthy()
    MouseInput.mousereleased(px, py, 2)
    expect(shownGroup).toBeTruthy()
    expect(#shownGroup).toBe(2)
    expect(shownHeader).toBeNil()

    shownGroup = nil
    local banksButton = nil
    for _, button in ipairs(taskbar.buttons) do
      if button.minimizedWindow == banks then
        banksButton = button
      end
    end
    expect(banksButton).toBeTruthy()
    expect(banksButton.isKindGroupButton).toBeFalsy()
    local bx = banksButton.x + 1
    local by = banksButton.y + 1
    expect(taskbar:mousepressed(bx, by, 2)).toBeTruthy()
    MouseInput.mousereleased(bx, by, 2)
    expect(shownGroup).toBeNil()
    expect(shownHeader).toBe(banks)
  end)

  it("minimizes, maximizes, and swaps only the windows passed in", function()
    local wm = WM.new()
    local openA = { title = "A", _closed = false, _minimized = false }
    local minimizedB = { title = "B", _closed = false, _minimized = true }
    local other = { title = "Other", _closed = false, _minimized = false }
    wm:add(openA)
    wm:add(minimizedB)
    wm:add(other)
    wm:setFocus(other)

    expect(wm:minimizeWindows({ openA, minimizedB })).toBe(true)
    expect(openA._minimized).toBe(true)
    expect(minimizedB._minimized).toBe(true)
    expect(other._minimized).toBe(false)
    expect(wm:getFocus()).toBe(other)

    expect(wm:maximizeWindows({ openA, minimizedB })).toBe(true)
    expect(openA._minimized).toBe(false)
    expect(minimizedB._minimized).toBe(false)
    expect(other._minimized).toBe(false)

    openA._minimized = false
    minimizedB._minimized = true
    other._minimized = false
    wm:setFocus(openA)
    expect(wm:swapMinimizedWindows({ openA, minimizedB })).toBe(true)
    expect(openA._minimized).toBe(true)
    expect(minimizedB._minimized).toBe(false)
    expect(other._minimized).toBe(false)
    expect(wm:getFocus()).toBe(minimizedB)

    wm:setFocus(other)
    expect(wm:swapMinimizedWindows({ openA, minimizedB })).toBe(true)
    expect(openA._minimized).toBe(false)
    expect(minimizedB._minimized).toBe(true)
    expect(wm:getFocus()).toBe(other)
  end)

  it("keeps grouped-window menu icons white in the light theme", function()
    local colors = require("app_colors")
    local previous = colors:getTheme()
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    wm:add({ title = "Alpha", kind = "palette", _closed = false, _minimized = false })
    wm:add({ title = "Zulu", kind = "palette", _closed = false, _minimized = false })
    taskbar:updateLayout(320, 240)

    local groupButton = nil
    for _, button in ipairs(taskbar.buttons) do
      if button.isKindGroupButton == true then
        groupButton = button
        break
      end
    end
    expect(groupButton).toBeTruthy()

    local function iconFlags()
      taskbar:_hideKindGroupMenu()
      taskbar:_showKindGroupMenu(groupButton)
      local flags = {}
      local panel = taskbar.kindGroupMenu.panel
      for row = 1, panel.rows do
        for col = 1, panel.cols do
          local cell = panel.cells[row] and panel.cells[row][col]
          local button = cell and cell.button
          if button and button.icon and (button.text == nil or button.text == "") then
            flags[#flags + 1] = button.skipIconContrastAdapt == true
            expect(button.iconOffsetX).toBe(1)
          end
        end
      end
      return flags
    end

    colors:setTheme("light")
    local lightFlags = iconFlags()
    colors:setTheme("dark")
    local darkFlags = iconFlags()
    colors:setTheme(previous)

    expect(#lightFlags).toBe(2)
    expect(lightFlags[1]).toBe(true)
    expect(lightFlags[2]).toBe(true)
    expect(#darkFlags).toBe(2)
    expect(darkFlags[1]).toBe(false)
    expect(darkFlags[2]).toBe(false)
  end)

  it("shrinks and centers the taskbar", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      mode = "tile",
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
      hasLoadedROM = function() return true end,
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar

    local zulu = { title = "Zulu", kind = "palette", _closed = false, _minimized = false }
    local banks = { title = "Banks", kind = "chr", _closed = false, _minimized = false }
    local alpha = { title = "Alpha", kind = "palette", _closed = false, _minimized = false }
    wm:add(zulu)
    wm:add(banks)
    wm:add(alpha)
    taskbar:updateLayout(320, 240)

    local contentW = taskbar:_groupedTaskbarContentWidth()
    expect(contentW < 320).toBe(true)
    expect(taskbar.w).toBe(contentW)
    expect(taskbar.x).toBe(math.floor((320 - contentW) / 2))
    expect(taskbar:contains(0, taskbar.y + 1)).toBe(false)
    expect(taskbar:contains(319, taskbar.y + 1)).toBe(false)
    expect(taskbar:contains(taskbar.x + 1, taskbar.y + 1)).toBe(true)

    expect(taskbar.menuButton.x).toBe(taskbar.x + taskbar.paddingX)
    local firstSlot = nil
    for _, button in ipairs(taskbar.buttons) do
      if button.isKindSlotPlaceholder == true or button.isMinimizedWindowButton == true then
        firstSlot = button
        break
      end
    end
    expect(firstSlot).toBeTruthy()
    expect(firstSlot.x).toBe(taskbar.menuButton.x + taskbar.menuButton.w + 1)
    local last = taskbar.buttons[#taskbar.buttons]
    expect(last.x > taskbar.menuButton.x).toBe(true)

    local hoverY = taskbar.y + math.floor(taskbar.h / 2)
    local modeLeft = nil
    for x = math.floor(last.x + last.w), math.floor(taskbar.x + taskbar.w) do
      if taskbar:_modeIndicatorContains(x, hoverY) then
        modeLeft = x
        break
      end
    end
    expect(modeLeft).toBe(math.floor(last.x + last.w + taskbar.spacing + 1))
    expect(taskbar:_modeIndicatorContains(taskbar.x + taskbar.w - taskbar:_modeIndicatorRightPad() - 1, hoverY)).toBe(true)

    taskbar:updateLayout(20, 240)
    expect(taskbar.x).toBe(0)
    expect(taskbar.w).toBe(20)

    taskbar:updateLayout(320, 240)
    expect(taskbar.w).toBe(taskbar:_groupedTaskbarContentWidth())
    expect(taskbar.x).toBe(math.floor((320 - taskbar.w) / 2))
  end)

  it("rounds only the taskbar's top corners using the title bar radius", function()
    local wm = WM.new()
    local app = {
      wm = wm,
      mode = "tile",
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    wm:add({ title = "Alpha", kind = "palette", _closed = false, _minimized = false })
    wm:add({ title = "Zulu", kind = "palette", _closed = false, _minimized = false })
    taskbar:updateLayout(320, 240)

    expect(taskbar:_groupedCornerRadius()).toBe(2)
    expect(taskbar:contains(taskbar.x, taskbar.y)).toBe(false)
    expect(taskbar:contains(taskbar.x + taskbar.w - 1, taskbar.y)).toBe(false)
    expect(taskbar:contains(taskbar.x, taskbar.y + taskbar.h - 1)).toBe(true)
    expect(taskbar:contains(taskbar.x + taskbar.w - 1, taskbar.y + taskbar.h - 1)).toBe(true)
    expect(taskbar:contains(taskbar.x + math.floor(taskbar.w / 2), taskbar.y)).toBe(true)

    local function drawToImage()
      local canvas = love.graphics.newCanvas(320, 240)
      love.graphics.push("all")
      local ok, err = pcall(function()
        love.graphics.setCanvas({ canvas, depthstencil = true })
        love.graphics.origin()
        love.graphics.clear(0, 0, 0, 0)
        taskbar:draw()
      end)
      love.graphics.setStencilTest()
      love.graphics.setCanvas()
      love.graphics.pop()
      if not ok then
        error(err, 0)
      end
      return canvas:newImageData()
    end

    local img = drawToImage()
    local x = math.floor(taskbar.x)
    local y = math.floor(taskbar.y)
    local w = math.floor(taskbar.w)
    local h = math.floor(taskbar.h)
    local _, _, _, topLeftA = img:getPixel(x, y)
    local _, _, _, topRightA = img:getPixel(x + w - 1, y)
    local _, _, _, bottomLeftA = img:getPixel(x, y + h - 1)
    local _, _, _, bottomRightA = img:getPixel(x + w - 1, y + h - 1)
    local _, _, _, topMidA = img:getPixel(x + math.floor(w / 2), y)
    expect(topLeftA).toBe(0)
    expect(topRightA).toBe(0)
    expect(bottomLeftA > 0).toBe(true)
    expect(bottomRightA > 0).toBe(true)
    expect(topMidA > 0).toBe(true)

    taskbar:updateLayout(320, 240)
    expect(taskbar:_groupedCornerRadius()).toBe(2)
  end)

  it("casts the taskbar shadow on the centered strip", function()
    local AppCoreController = require("controllers.app.core_controller")
    local canvas = love.graphics.newCanvas(320, 240)
    local wm = WM.new()
    local app = setmetatable({
      canvas = canvas,
      wm = wm,
      windowShadowEnabled = true,
      windowShadowStrength = 1,
      windowShadowBlur = 0,
      themeMode = "dark",
    }, AppCoreController)
    local taskbar = Taskbar.new(app, { h = 20 })
    wm.taskbar = taskbar
    app.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    local function shadowAlphaAt(px, py)
      love.graphics.push("all")
      love.graphics.setCanvas(canvas)
      love.graphics.origin()
      love.graphics.clear(0, 0, 0, 0)
      love.graphics.setCanvas()
      local ok, err = pcall(function()
        app:drawAllWindowShadows()
      end)
      love.graphics.setCanvas()
      love.graphics.setShader()
      love.graphics.setBlendMode("alpha")
      love.graphics.pop()
      if not ok then
        error(err, 0)
      end
      local img = canvas:newImageData()
      local _, _, _, a = img:getPixel(px, py)
      return a
    end

    local midX = math.floor(taskbar.x + taskbar.w / 2)
    local midY = math.floor(taskbar.y + taskbar.h / 2)
    expect(taskbar.x > 0).toBe(true)
    expect(taskbar.x + taskbar.w < 320).toBe(true)
    expect(shadowAlphaAt(midX, midY) > 0.05).toBe(true)
    expect(shadowAlphaAt(math.max(0, math.floor(taskbar.x) - 8), midY) < 0.02).toBe(true)
    expect(shadowAlphaAt(math.min(319, math.floor(taskbar.x + taskbar.w) + 8), midY) < 0.02).toBe(true)
  end)

  it("places the main menu and its submenu on the canvas", function()
    local wm = WM.new()
    local canvasW, canvasH = 640, 360
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return canvasW end,
        getHeight = function() return canvasH end,
      },
      hasLoadedROM = function() return true end,
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    wm:add({ title = "Alpha", kind = "palette", _closed = false, _minimized = false })
    wm:add({ title = "Zulu", kind = "palette", _closed = false, _minimized = false })
    taskbar:updateLayout(canvasW, canvasH)

    expect(taskbar.x > 0).toBe(true)
    expect(taskbar.x + taskbar.w < canvasW).toBe(true)
    expect(taskbar:toggleMenu()).toBe(true)

    local gap = 2
    local panel = taskbar.menuController.panel
    expect(panel.x).toBe(taskbar.menuButton.x)
    expect(panel.x >= gap).toBe(true)
    expect(panel.x + panel.w <= canvasW - gap).toBe(true)
    expect(panel.y + panel.h <= taskbar.y - gap).toBe(true)

    local windowsRow = nil
    for row = 1, panel.rows do
      for col = 1, panel.cols do
        local cell = panel.cells[row][col]
        local text = cell and cell.button and cell.button.text or ""
        if string.find(text, "Windows", 1, true) then
          windowsRow = row
        end
      end
    end
    expect(windowsRow).toBeTruthy()
    expect(taskbar.menuController:_openChildForRow(windowsRow)).toBe(true)

    local child = taskbar.menuController.childMenu.panel
    expect(child.x >= panel.x + panel.w).toBe(true)
    expect(child.x + child.w <= canvasW - gap).toBe(true)
    expect(child.y >= gap).toBe(true)
    expect(child.y + child.h <= canvasH - gap).toBe(true)
  end)

  it("keeps one slot per window kind and paints empty slots as placeholders", function()
    local Helpers = require("ui.taskbar.helpers")
    local wm = WM.new()
    local app = {
      wm = wm,
      canvas = {
        getWidth = function() return 320 end,
        getHeight = function() return 240 end,
      },
    }
    local taskbar = Taskbar.new(app, { h = 15 })
    wm.taskbar = taskbar
    taskbar:updateLayout(320, 240)

    expect(#Helpers.TASKBAR_KIND_SLOT_ORDER).toBe(12)
    expect(#taskbar._kindGroups).toBe(12)

    local placeholders = {}
    for _, button in ipairs(taskbar.buttons) do
      if button.isKindSlotPlaceholder == true then
        placeholders[#placeholders + 1] = button
      end
    end
    expect(#placeholders).toBe(12)
    expect(placeholders[1].kindSlotKey).toBe("chr")
    expect(placeholders[9].kindSlotKey).toBe("palette")

    local palette = { title = "Palette", kind = "palette", _closed = false, _minimized = false }
    wm:add(palette)
    taskbar:updateLayout(320, 240)

    expect(#taskbar._kindGroups).toBe(12)
    expect(taskbar._kindGroups[9].key).toBe("palette")
    expect(taskbar._kindGroups[9].windows[1]).toBe(palette)
    expect(buttonForWindow(taskbar, palette)).toBeTruthy()

    placeholders = {}
    for _, button in ipairs(taskbar.buttons) do
      if button.isKindSlotPlaceholder == true then
        placeholders[#placeholders + 1] = button
      end
    end
    expect(#placeholders).toBe(11)

    local empty = placeholders[1]
    expect(empty.kindSlotKey).toBe("chr")
    expect(taskbar:getButtonAt(empty.x + 1, empty.y + 1)).toBeNil()

    local canvas = love.graphics.newCanvas(320, 240)
    love.graphics.push("all")
    local ok, err = pcall(function()
      love.graphics.setCanvas({ canvas, depthstencil = true })
      love.graphics.origin()
      love.graphics.clear(0, 0, 0, 0)
      taskbar:draw()
    end)
    love.graphics.setStencilTest()
    love.graphics.setCanvas()
    love.graphics.pop()
    if not ok then
      error(err, 0)
    end

    local img = canvas:newImageData()
    local px = math.floor(empty.x + empty.w / 2)
    local py = math.floor(empty.y + empty.h / 2)
    local r, g, b, a = img:getPixel(px, py)
    local expected = 0x36 / 255
    expect(math.abs(r - expected) < 0.02).toBe(true)
    expect(math.abs(g - expected) < 0.02).toBe(true)
    expect(math.abs(b - expected) < 0.02).toBe(true)
    expect(a > 0.9).toBe(true)

    local mystery = { title = "Other", kind = "mystery", _closed = false, _minimized = false }
    wm:add(mystery)
    taskbar:updateLayout(320, 240)
    expect(#taskbar._kindGroups).toBe(13)
    expect(taskbar._kindGroups[13].key).toBe("generic")
    expect(#taskbar.buttons).toBe(16)
  end)
end)
