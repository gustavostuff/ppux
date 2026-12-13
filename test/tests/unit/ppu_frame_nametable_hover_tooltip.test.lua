local PPUFrameWindow = require("ui.windows_system.ppu_frame_window")

describe("PPU frame nametable hover tooltip", function()
  local function makeWin()
    local win = PPUFrameWindow.new(0, 0, 1, { title = "PPU" })
    win.cols = 32
    win.rows = 30
    win.nametableBytes = {}
    for i = 1, 32 * 30 do
      win.nametableBytes[i] = 0
    end
    win.nametableBytes[1 * 32 + 4 + 1] = 33
    win.isInContentArea = function()
      return true
    end
    win.isLayerVisibleInMode = function()
      return true
    end
    win.toGridCoords = function()
      return true, 4, 1
    end
    return win
  end

  it("shows row, column, and tile index in decimal and hex", function()
    local win = makeWin()
    local tip = win:getTooltipAt(10, 10)
    expect(tip).toBeTruthy()
    expect(tip.text).toBe("Row 1, col 4, tile 33 (0x21)")
    expect(tip.immediate).toBe(false)
  end)

  it("uses an on-the-fly replacement as the tile index", function()
    local win = makeWin()
    win.layers[1].onTheFlyReplacements = {
      { col = 4, row = 1, tileIndex = 7 },
    }
    local tip = win:getTooltipAt(10, 10)
    expect(tip.text).toBe("Row 1, col 4, tile 7 (0x07)")
  end)

  it("stays quiet when the nametable is not the visible layer", function()
    local win = makeWin()
    win.layers[#win.layers + 1] = { kind = "sprite", items = {} }
    win.drawOnlyActiveLayer = true
    win.activeLayer = 2
    expect(win:getTooltipAt(10, 10)).toBeNil()
  end)

  it("stays quiet in attribute view", function()
    local win = makeWin()
    win.layers[1].attrMode = true
    expect(win:getTooltipAt(10, 10)).toBeNil()
  end)

  it("stays quiet outside the nametable byte grid", function()
    local win = makeWin()
    win.nametableBytes = { 9 }
    win.toGridCoords = function()
      return true, 3, 0
    end
    expect(win:getTooltipAt(10, 10)).toBeNil()
  end)
end)
