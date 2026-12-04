local Optimize = require("controllers.ppu.nametable_optimize_tile_usage_controller")
local AppCoreController = require("controllers.app.core_controller")

local function fillPixels(value)
  local pixels = {}
  for i = 1, 64 do
    pixels[i] = value
  end
  return pixels
end

local function tile(index, value)
  return {
    index = index,
    _bankIndex = 1,
    pixels = fillPixels(value),
  }
end

local function makeWin(bytes, tilesByIndex, opts)
  opts = opts or {}
  local bank = {}
  for index, value in pairs(tilesByIndex) do
    bank[index] = tile(index, value)
  end
  local layer = {
    kind = "tile",
    patternTable = {
      ranges = {
        { bank = 1, from = 0, to = 255 },
      },
    },
    onTheFlyReplacements = opts.onTheFly,
  }
  local win = {
    kind = "ppu_frame",
    cols = opts.cols or #bytes,
    rows = 1,
    nametableBytes = {},
    layers = { layer },
    activeLayer = 1,
    getLayer = function(self, i)
      return self.layers[i]
    end,
    setSelected = function(self, col, row, layerIndex)
      self.selected = { col = col, row = row, layer = layerIndex }
    end,
    setActiveLayerIndex = function(self, layerIndex)
      self.activeLayer = layerIndex
    end,
    setNametableByteAt = function(self, col, row, byteVal)
      local idx = row * self.cols + col + 1
      self.nametableBytes[idx] = byteVal
    end,
  }
  for i, byteVal in ipairs(bytes) do
    win.nametableBytes[i] = byteVal
  end
  return win, { [1] = bank }
end

describe("nametable optimize tile usage", function()
  it("rewrites later clones to the first reference and selects only the rewritten cells", function()
    local win, pool = makeWin({ 0, 1, 2, 0 }, { [0] = 1, [1] = 1, [2] = 2 })

    local report = Optimize.apply(win, 1, pool)

    expect(report.patternCount).toBe(1)
    expect(report.cellCount).toBe(3)
    expect(report.rewrittenCount).toBe(1)
    expect(win.nametableBytes[1]).toBe(0)
    expect(win.nametableBytes[2]).toBe(0)
    expect(win.nametableBytes[3]).toBe(2)
    expect(win.nametableBytes[4]).toBe(0)
    expect(report.summary).toBe("1 pattern was cloned across 3 cells. 1 cell now uses the first reference.")
    expect(report.lines[1]).toBe("$00 appears 3 times, 1 rewritten")
    expect(win.layers[1].multiTileSelection[1]).toBe(nil)
    expect(win.layers[1].multiTileSelection[2]).toBe(true)
    expect(win.layers[1].multiTileSelection[3]).toBe(nil)
    expect(win.layers[1].multiTileSelection[4]).toBe(nil)
    expect(win.selected.col).toBe(1)
    expect(win.selected.row).toBe(0)
  end)

  it("leaves a pattern alone when every copy already shares one reference", function()
    local win, pool = makeWin({ 4, 4, 7 }, { [4] = 1, [7] = 3 })
    win.layers[1].multiTileSelection = { [1] = true }

    local report = Optimize.apply(win, 1, pool)

    expect(report.patternCount).toBe(0)
    expect(report.rewrittenCount).toBe(0)
    expect(win.nametableBytes[1]).toBe(4)
    expect(win.nametableBytes[2]).toBe(4)
    expect(win.nametableBytes[3]).toBe(7)
    expect(win.layers[1].multiTileSelection[1]).toBe(true)
    expect(report.summary).toBe("No cloned patterns. Each image already uses a single tile reference.")
  end)

  it("does not retarget on-the-fly replacement cells", function()
    local win, pool = makeWin({ 0, 1, 1 }, { [0] = 1, [1] = 1 }, {
      onTheFly = { { col = 2, row = 0 } },
    })

    local report = Optimize.apply(win, 1, pool)

    expect(report.rewrittenCount).toBe(1)
    expect(win.nametableBytes[1]).toBe(0)
    expect(win.nametableBytes[2]).toBe(0)
    expect(win.nametableBytes[3]).toBe(1)
    expect(win.layers[1].multiTileSelection[1]).toBe(nil)
    expect(win.layers[1].multiTileSelection[2]).toBe(true)
    expect(win.layers[1].multiTileSelection[3]).toBe(nil)
  end)

  it("puts Optimize tile usage under Advanced on the PPU nametable menu", function()
    local app = setmetatable({}, AppCoreController)
    local items = app:_buildPpuTileContextMenuItems({
      win = { kind = "ppu_frame", nametableBytes = { 0 } },
      layer = {
        kind = "tile",
        patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } },
      },
      layerIndex = 1,
      tileIndex = 0,
    })
    local advanced = nil
    for _, item in ipairs(items) do
      if item.text == "Advanced" then
        advanced = item
      end
    end
    expect(advanced).toBeTruthy()
    expect(items[#items]).toBe(advanced)
    expect(advanced.menuGroup).toBe("ppt_advanced")
    expect(advanced.children[1].text).toBe("Optimize tile usage")
    expect(advanced.children[1].enabled).toBe(true)
    expect(advanced.children[2].text).toBe("Select unused in Pattern Table")
    expect(advanced.children[2].enabled).toBe(false)
  end)

  it("omits Advanced when the nametable has no pattern table and no linked window", function()
    local app = setmetatable({}, AppCoreController)
    local items = app:_buildPpuTileContextMenuItems({
      win = { kind = "ppu_frame", nametableBytes = { 0 } },
      layer = { kind = "tile" },
      layerIndex = 1,
      tileIndex = 0,
    })
    for _, item in ipairs(items) do
      expect(item.text).toNotBe("Advanced")
    end
  end)

  it("selects linked pattern table slots the nametable does not reference", function()
    local patternTable = { ranges = { { bank = 1, from = 0, to = 3 } } }
    local ptLayer = {
      kind = "tile",
      mode = "8x8",
      patternTable = patternTable,
    }
    local ptWin = {
      _id = "pt_unused",
      kind = "pattern_table",
      cols = 4,
      rows = 1,
      activeLayer = 1,
      layers = { ptLayer },
      getLayer = function(self, i)
        return self.layers[i]
      end,
      setSelected = function(self, col, row, layerIndex)
        self.selected = { col = col, row = row, layer = layerIndex }
      end,
      setActiveLayerIndex = function(self, layerIndex)
        self.activeLayer = layerIndex
      end,
    }
    local ntLayer = {
      kind = "tile",
      linkedPatternTableWindowId = "pt_unused",
      patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } },
      onTheFlyReplacements = { { col = 0, row = 0, tileIndex = 3 } },
    }
    local ppu = {
      kind = "ppu_frame",
      cols = 2,
      nametableBytes = { 0, 1 },
      layers = { ntLayer },
    }
    local focused = nil
    local app = setmetatable({
      wm = {
        getWindows = function()
          return { ptWin }
        end,
        setFocus = function(_, win)
          focused = win
        end,
        bringToFront = function() end,
      },
      setStatus = function(self, text)
        self.status = text
      end,
    }, AppCoreController)

    local ok = app:_selectUnusedInLinkedPatternTable({
      win = ppu,
      layer = ntLayer,
      layerIndex = 1,
    })

    expect(ok).toBe(true)
    expect(focused).toBe(ptWin)
    -- Cell 0 shows tile 3 via on-the-fly, so the underlying byte 0 is not on screen.
    expect(ptLayer.multiTileSelection[1]).toBe(true)
    expect(ptLayer.multiTileSelection[2]).toBe(nil)
    expect(ptLayer.multiTileSelection[3]).toBe(true)
    expect(ptLayer.multiTileSelection[4]).toBe(nil)
    expect(ptWin.selected.col).toBe(0)
    expect(ptWin.selected.row).toBe(0)
    expect(app.status).toBe("Selected 2 unused pattern table tiles")
  end)

  it("selects later copies of an image the nametable already shows", function()
    local map = {
      [0] = { bank = 1, tileIndex = 0 },
      [1] = { bank = 1, tileIndex = 1 },
      [2] = { bank = 1, tileIndex = 0 },
    }
    local samePixels = fillPixels(1)
    local unused = Optimize.unusedLogicalIndices({
      bytes = { 0, 2 },
      cols = 2,
      rows = 1,
      map = map,
      tilesPool = {
        [1] = {
          [0] = { index = 0, _bankIndex = 1, pixels = samePixels },
          [1] = { index = 1, _bankIndex = 1, pixels = fillPixels(2) },
        },
      },
    })

    expect(unused[0]).toBe(nil)
    expect(unused[1]).toBe(true)
    expect(unused[2]).toBe(true)
  end)

  it("leaves the 8x16 cell that shows a used logical slot unselected", function()
    local patternTable = { ranges = { { bank = 1, from = 0, to = 31 } } }
    local ptLayer = {
      kind = "tile",
      mode = "8x16",
      patternTable = patternTable,
    }
    local ptWin = {
      _id = "pt_8x16",
      kind = "pattern_table",
      cols = 16,
      rows = 2,
      activeLayer = 1,
      layers = { ptLayer },
      getLayer = function(self, i)
        return self.layers[i]
      end,
      setSelected = function(self, col, row, layerIndex)
        self.selected = { col = col, row = row, layer = layerIndex }
      end,
      setActiveLayerIndex = function(self, layerIndex)
        self.activeLayer = layerIndex
      end,
    }
    local ntLayer = {
      kind = "tile",
      linkedPatternTableWindowId = "pt_8x16",
      patternTable = patternTable,
    }
    local app = setmetatable({
      wm = {
        getWindows = function()
          return { ptWin }
        end,
        setFocus = function() end,
        bringToFront = function() end,
      },
      setStatus = function(self, text)
        self.status = text
      end,
    }, AppCoreController)

    local ok = app:_selectUnusedInLinkedPatternTable({
      win = {
        kind = "ppu_frame",
        cols = 1,
        rows = 1,
        nametableBytes = { 1 },
        layers = { ntLayer },
      },
      layer = ntLayer,
      layerIndex = 1,
    })

    expect(ok).toBe(true)
    -- 8x16 puts logical 1 on row 1 col 0, and logical 2 on row 0 col 1.
    expect(ptLayer.multiTileSelection[1]).toBe(true)
    expect(ptLayer.multiTileSelection[2]).toBe(true)
    expect(ptLayer.multiTileSelection[17]).toBe(nil)
    expect(ptWin.selected.col).toBe(0)
    expect(ptWin.selected.row).toBe(0)
  end)
end)
