local PaletteWindow = require("ui.windows_system.palette_window")

describe("palette_window.lua - compact mode", function()
  it("builds row and column strip codes from the selected color", function()
    local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 1, 4, {
      title = "Generic Palette Strips",
      initCodes = { "0F", "30", "37", "2B" },
    })

    win:setSelected(3, 0)
    local strips = win:getSelectedStripCodes()

    expect(strips).toBeTruthy()
    expect(strips.code).toBe("2B")
    expect(strips.rowIndex).toBe(2)
    expect(strips.colIndex).toBe(11)
    expect(strips.rowCodes[1]).toBe("20")
    expect(strips.rowCodes[16]).toBe("2F")
    expect(strips.colCodes[1]).toBe("0B")
    expect(strips.colCodes[4]).toBe("3B")
  end)

  it("keeps nibble strip code but hides them while SHOW_SELECTION_STRIPS is off", function()
    local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 4, 4, {
      title = "Generic Palette Strip Metrics",
      initCodes = {
        "00", "01", "02", "03",
        "10", "11", "12", "13",
        "20", "21", "22", "23",
        "30", "31", "32", "33",
      },
    })

    win:setSelected(2, 1)
    expect(win:getSelectedStripCodes()).toBeTruthy()
    expect(win:getStripMetrics()).toBe(nil)
    expect(win:areSelectionStripsVisible()).toBe(false)
  end)

  it("keeps selection usable when not shader-active (strips currently hidden)", function()
    local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 1, 4, {
      title = "Inactive Global",
      activePalette = false,
      initCodes = { "0C", "14", "24", "34" },
    })
    win:setSelected(0, 0)

    local wm = {
      getFocus = function()
        return win
      end,
    }
    expect(win:getSelectionStripShadowRectsCanvas(wm)).toBe(nil)

    expect(win.selected).toBeTruthy()
    expect(win.selected.col).toBe(0)
    expect(win.codes2D[0][0]).toBe("0C")

    win.activePalette = true
    expect(win:getSelectionStripShadowRectsCanvas(wm)).toBe(nil)
  end)

  it("adjusts colors on inactive generic palettes without syncing the shader", function()
    local ShaderPaletteController = require("controllers.palette.shader_palette_controller")
    local before = { ShaderPaletteController.getCodes()[1], ShaderPaletteController.getCodes()[2], ShaderPaletteController.getCodes()[3], ShaderPaletteController.getCodes()[4] }

    local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 1, 4, {
      title = "Inactive Editable",
      activePalette = false,
      initCodes = { "0C", "14", "24", "34" },
    })
    win:setSelected(0, 0)
    win:adjustSelectedByArrows(1, 0)

    expect(win.codes2D[0][0]).toNotBe("0C")
    local after = ShaderPaletteController.getCodes()
    expect(after[1]).toBe(before[1])
    expect(after[2]).toBe(before[2])
    expect(after[3]).toBe(before[3])
    expect(after[4]).toBe(before[4])
  end)

  it("stores loaded black codes as 0F", function()
    local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 1, 4, {
      title = "Loaded blacks",
      activePalette = false,
      initCodes = { "1D", "0E", "30", "16" },
    })
    expect(win.codes2D[0][0]).toBe("0F")
    expect(win.codes2D[0][1]).toBe("0F")
    expect(win:get(0, 0)).toBe("0F")
    expect(win:get(2, 0)).toBe("30")
  end)

  it("walks the 16x4 grid one cell at a time and stays on the last column", function()
    local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 1, 4, {
      title = "Grid step",
      activePalette = false,
      initCodes = { "0C", "30", "37", "2B" },
    })
    win:setSelected(0, 0)
    win:adjustSelectedByArrows(1, 0)
    expect(win.codes2D[0][0]).toBe("0D")
    win:adjustSelectedByArrows(1, 0)
    expect(win.codes2D[0][0]).toBe("0E")
    win:adjustSelectedByArrows(1, 0)
    expect(win.codes2D[0][0]).toBe("0F")
    win:adjustSelectedByArrows(1, 0)
    expect(win.codes2D[0][0]).toBe("0F")
    win:adjustSelectedByArrows(-1, 0)
    expect(win.codes2D[0][0]).toBe("0E")
  end)

  it("scrolls the 16x4 grid with the wheel and shift+arrows without bouncing", function()
    local MouseWheelController = require("controllers.input.mouse_wheel_controller")
    local KeyboardNav = require("controllers.input.keyboard_navigation_controller")
    local ResolutionController = require("controllers.app.resolution_controller")
    local previousMouse = ResolutionController.getScaledMouse
    ResolutionController.getScaledMouse = function()
      return { x = 30, y = 40 }
    end

    local function fresh()
      local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 1, 4, {
        title = "Leave 0F input",
        activePalette = false,
        initCodes = { "0F", "30", "37", "2B" },
      })
      win:setSelected(0, 0)
      return win
    end

    local function wheel(win, dx, dy, shift)
      local wm = {
        getFocus = function()
          return win
        end,
        windowAt = function()
          return win
        end,
        setFocus = function() end,
      }
      return MouseWheelController.handleWheel({
        ctx = {
          wm = function()
            return wm
          end,
          getMode = function()
            return "tile"
          end,
          app = {},
        },
        utils = {
          ctrlDown = function()
            return false
          end,
          altDown = function()
            return false
          end,
          shiftDown = function()
            return shift == true
          end,
          pickByVisual = function()
            return nil
          end,
        },
      }, dx, dy)
    end

    local downWin = fresh()
    expect(wheel(downWin, 0, -1, false)).toBe(true)
    expect(downWin.codes2D[0][0]).toBe("1F")
    expect(wheel(downWin, 0, -1, false)).toBe(true)
    expect(downWin.codes2D[0][0]).toBe("2F")

    local upWin = fresh()
    expect(wheel(upWin, 0, 1, false)).toBe(true)
    expect(upWin.codes2D[0][0]).toBe("0F")

    local shiftWheel = fresh()
    shiftWheel.codes2D[0][0] = "0E"
    shiftWheel:set(0, 0, "0E")
    expect(wheel(shiftWheel, 0, -1, true)).toBe(true)
    expect(shiftWheel.codes2D[0][0]).toBe("0F")
    expect(wheel(shiftWheel, 0, -1, true)).toBe(true)
    expect(shiftWheel.codes2D[0][0]).toBe("0F")
    expect(wheel(shiftWheel, 0, 1, true)).toBe(true)
    expect(shiftWheel.codes2D[0][0]).toBe("0E")

    local keys = fresh()
    local shiftDown = function()
      return true
    end
    expect(KeyboardNav.handlePaletteKeys(nil, { shiftDown = shiftDown }, "down", keys)).toBe(true)
    expect(keys.codes2D[0][0]).toBe("1F")
    keys.codes2D[0][0] = "00"
    keys:set(0, 0, "00")
    expect(KeyboardNav.handlePaletteKeys(nil, { shiftDown = shiftDown }, "up", keys)).toBe(true)
    expect(keys.codes2D[0][0]).toBe("00")
    expect(KeyboardNav.handlePaletteKeys(nil, { shiftDown = shiftDown }, "left", keys)).toBe(true)
    expect(keys.codes2D[0][0]).toBe("00")
    keys.codes2D[0][0] = "3F"
    keys:set(0, 0, "3F")
    expect(KeyboardNav.handlePaletteKeys(nil, { shiftDown = shiftDown }, "down", keys)).toBe(true)
    expect(keys.codes2D[0][0]).toBe("3F")
    expect(KeyboardNav.handlePaletteKeys(nil, { shiftDown = shiftDown }, "right", keys)).toBe(true)
    expect(keys.codes2D[0][0]).toBe("3F")

    ResolutionController.getScaledMouse = previousMouse
  end)

  it("focuses the palette and edits the hovered cell on the first wheel event", function()
    local MouseWheelController = require("controllers.input.mouse_wheel_controller")
    local ResolutionController = require("controllers.app.resolution_controller")
    local previousMouse = ResolutionController.getScaledMouse
    ResolutionController.getScaledMouse = function()
      return { x = 30, y = 40 }
    end

    local win = PaletteWindow.new(0, 0, 1, "smooth_fbx", 1, 4, {
      title = "Hover wheel",
      activePalette = false,
      initCodes = { "0F", "10", "37", "2B" },
    })
    win:setSelected(0, 0)
    win.toGridCoords = function()
      return true, 1, 0
    end

    local order = {}
    local other = { title = "other" }
    local focused = other
    local wm = {
      getFocus = function()
        return focused
      end,
      windowAt = function()
        return win
      end,
      setFocus = function(_, target)
        order[#order + 1] = "focus"
        focused = target
      end,
    }
    local origSelect = win.setSelected
    win.setSelected = function(self, col, row, ...)
      order[#order + 1] = "select"
      return origSelect(self, col, row, ...)
    end
    local origAdjust = win.adjustSelectedByArrows
    win.adjustSelectedByArrows = function(self, dx, dy)
      order[#order + 1] = "adjust"
      return origAdjust(self, dx, dy)
    end

    local handled = MouseWheelController.handleWheel({
      ctx = {
        wm = function()
          return wm
        end,
        getMode = function()
          return "tile"
        end,
        app = {},
      },
      utils = {
        ctrlDown = function()
          return false
        end,
        altDown = function()
          return false
        end,
        shiftDown = function()
          return false
        end,
        pickByVisual = function()
          return nil
        end,
      },
    }, 0, -1)

    expect(handled).toBe(true)
    expect(order[1]).toBe("focus")
    expect(order[2]).toBe("select")
    expect(order[3]).toBe("adjust")
    expect(focused).toBe(win)
    expect(win.codes2D[0][1]).toBe("20")
    expect(win.codes2D[0][0]).toBe("0F")

    ResolutionController.getScaledMouse = previousMouse
  end)

  it("bypasses the shared minimum window size constraint", function()
    local win = PaletteWindow.new(0, 0, 2, "smooth_fbx", 1, 4, {
      title = "Generic Palette Small Compact",
      compactView = true,
    })

    expect(win.minWindowSize).toBe(0)
    expect(win.zoom).toBe(2)

    win:setZoomLevel(1)
    expect(win.zoom).toBe(1)
  end)
end)
