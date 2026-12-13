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

  it("shows row, column, pattern-table tile, and nametable cell index", function()
    local win = makeWin()
    -- Pattern table slots are 0-based. CHR for slot 33 starts at tile 128, so the
    -- tooltip must stay on the pattern-table index, not the CHR number 161.
    win.layers[1].patternTable = {
      ranges = {
        { bank = 1, from = 128, to = 383 },
      },
    }
    local tip = win:getTooltipAt(10, 10)
    expect(tip).toBeTruthy()
    expect(tip.text).toBe("Row 1, col 4, tile 33 (0x21), cell 36 (0x24)")
    expect(tip.immediate).toBe(false)
  end)

  it("uses an on-the-fly replacement as the pattern-table index", function()
    local win = makeWin()
    win.layers[1].onTheFlyReplacements = {
      { col = 4, row = 1, tileIndex = 7 },
    }
    local tip = win:getTooltipAt(10, 10)
    expect(tip.text).toBe("Row 1, col 4, tile 7 (0x07), cell 36 (0x24)")
  end)

  it("numbers nametable cells from 0 through 959", function()
    local win = makeWin()
    expect(win:nametableCellIndexAt(0, 0)).toBe(0)
    expect(win:nametableCellIndexAt(31, 29)).toBe(959)
    expect(win:nametableCellIndexAt(4, 1)).toBe(36)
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
