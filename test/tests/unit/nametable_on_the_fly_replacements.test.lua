local NametableTilesController = require("controllers.ppu.nametable_tiles_controller")
local PatternTableMapping = require("utils.pattern_table_mapping")

describe("nametable onTheFlyReplacements", function()
  local function makeWin(layer)
    return {
      kind = "ppu_frame",
      cols = 32,
      rows = 30,
      nametableBytes = {},
      layers = { layer },
      getLayer = function(self, li)
        return self.layers[li]
      end,
      syncNametableVisualCell = function(self, col, row, byteVal, tilesPool, li)
        local L = self.layers[li or 1]
        L.items = L.items or {}
        local tileRef = PatternTableMapping.resolveTile(tilesPool, L, byteVal)
        L.items[row * self.cols + col + 1] = tileRef
      end,
      invalidateNametableLayerCanvas = function() end,
    }
  end

  local function makeTile(fill, opts)
    opts = opts or {}
    local pixels = {}
    for i = 1, 64 do
      pixels[i] = fill
    end
    return {
      pixels = pixels,
      index = opts.index,
      _bankIndex = opts.bank,
    }
  end

  it("patches nametableBytes and resolves visuals through the normal patternTable path", function()
    -- Contra-style multi-range PT: logical 160 → bank 6 CHR 160 (not bank 16 CHR 160).
    local patternTable = {
      ranges = {
        { bank = 16, from = 128, to = 191 },
        { bank = 6, from = 64, to = 255 },
      },
    }
    local map = assert(select(1, PatternTableMapping.buildMap(patternTable)))
    expect(map[160].bank).toBe(6)
    expect(map[160].tileIndex).toBe(160)

    local tilesPool = {
      [6] = {
        [160] = makeTile(2, { bank = 6, index = 160 }),
        [161] = makeTile(3, { bank = 6, index = 161 }),
      },
      [16] = {
        [160] = makeTile(1, { bank = 16, index = 160 }),
      },
    }

    local layer = {
      kind = "tile",
      items = {},
      onTheFlyReplacements = {
        { col = 8, row = 8, tileIndex = 160 },
        { col = 9, row = 8, tileIndex = 161 },
      },
      patternTable = patternTable,
    }
    local win = makeWin(layer)
    for i = 1, 32 * 30 do
      win.nametableBytes[i] = 0x05
    end
    local idx = 8 * 32 + 8 + 1
    expect(win.nametableBytes[idx]).toBe(0x05)

    local n = NametableTilesController.applyOnTheFlyReplacements(win, layer, tilesPool)
    expect(n).toBe(2)
    expect(win.nametableBytes[idx]).toBe(160)
    expect(win.nametableBytes[8 * 32 + 9 + 1]).toBe(161)
    expect(win._onTheFlyBaseByIdx[idx]).toBe(0x05)

    local tile = layer.items[idx]
    expect(tile).toBeTruthy()
    expect(tile._bankIndex).toBe(6)
    expect(tile.index).toBe(160)
    expect(tile.pixels[1]).toBe(2)

    expect(NametableTilesController.isOnTheFlyReplacementCell(layer, 8, 8, 32)).toBe(true)
    expect(NametableTilesController.onTheFlyLogicalIndexAt(layer, 8, 8, 32)).toBe(160)

    local forRom = NametableTilesController.copyNametableBytesWithoutOnTheFly(win)
    expect(forRom[idx]).toBe(0x05)
    expect(win.nametableBytes[idx]).toBe(160)
  end)

  it("re-apply restores prior overlay bases before patching again", function()
    local patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } }
    local tilesPool = {
      [1] = {
        [10] = makeTile(1, { bank = 1, index = 10 }),
        [20] = makeTile(2, { bank = 1, index = 20 }),
      },
    }
    local layer = {
      kind = "tile",
      items = {},
      onTheFlyReplacements = {
        { col = 0, row = 0, tileIndex = 10 },
      },
      patternTable = patternTable,
    }
    local win = makeWin(layer)
    win.nametableBytes[1] = 7

    NametableTilesController.applyOnTheFlyReplacements(win, layer, tilesPool)
    expect(win.nametableBytes[1]).toBe(10)
    expect(win._onTheFlyBaseByIdx[1]).toBe(7)

    layer.onTheFlyReplacements = {
      { col = 0, row = 0, tileIndex = 20 },
    }
    NametableTilesController.applyOnTheFlyReplacements(win, layer, tilesPool)
    expect(win.nametableBytes[1]).toBe(20)
    expect(win._onTheFlyBaseByIdx[1]).toBe(7)
  end)

  it("snapshots onTheFlyReplacements on nametable layers", function()
    local layer = {
      kind = "tile",
      name = "nt",
      nametableStartAddr = 0x1000,
      nametableEndAddr = 0x10FF,
      onTheFlyReplacements = {
        { col = 8, row = 8, tileIndex = 160 },
      },
      patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } },
    }
    local win = {
      cols = 32,
      rows = 30,
      nametableBytes = {},
      _tileSwaps = {},
    }
    for i = 1, 960 do
      win.nametableBytes[i] = 0
    end
    win._originalNametableBytes = {}
    for i = 1, 960 do
      win._originalNametableBytes[i] = 0
    end

    local snap = NametableTilesController.snapshotNametableLayer(win, layer)
    expect(snap).toBeTruthy()
    expect(snap.onTheFlyReplacements).toBeTruthy()
    expect(#snap.onTheFlyReplacements).toBe(1)
    expect(snap.onTheFlyReplacements[1].tileIndex).toBe(160)
  end)

  it("moves an on-the-fly tile onto a normal cell and leaves the base nametable bytes in place", function()
    local patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } }
    local tilesPool = {
      [1] = {
        [1] = makeTile(3, { bank = 1, index = 1 }),
        [10] = makeTile(1, { bank = 1, index = 10 }),
        [4] = makeTile(2, { bank = 1, index = 4 }),
      },
    }
    local layer = {
      kind = "tile",
      items = {},
      onTheFlyReplacements = {
        { col = 1, row = 0, tileIndex = 10 },
      },
      patternTable = patternTable,
    }
    local win = makeWin(layer)
    for i = 1, 32 * 30 do
      win.nametableBytes[i] = 1
    end
    win.nametableBytes[2] = 1
    win.nametableBytes[3] = 4
    win._originalNametableBytes = {}
    for i = 1, 32 * 30 do
      win._originalNametableBytes[i] = win.nametableBytes[i]
    end

    NametableTilesController.applyOnTheFlyReplacements(win, layer, tilesPool)
    expect(#layer.onTheFlyReplacements).toBe(1)

    local before = NametableTilesController.captureOnTheFlySwapState(win, layer, 1, 0, 2, 0)
    expect(NametableTilesController.moveOnTheFlyCell(win, layer, 1, 0, 2, 0, tilesPool)).toBe(true)

    expect(#layer.onTheFlyReplacements).toBe(1)
    expect(layer.onTheFlyReplacements[1].col).toBe(2)
    expect(layer.onTheFlyReplacements[1].row).toBe(0)
    expect(layer.onTheFlyReplacements[1].tileIndex).toBe(10)
    expect(NametableTilesController.isOnTheFlyReplacementCell(layer, 1, 0, 32)).toBe(false)
    expect(NametableTilesController.isOnTheFlyReplacementCell(layer, 2, 0, 32)).toBe(true)
    expect(win.nametableBytes[2]).toBe(1)
    expect(win.nametableBytes[3]).toBe(10)
    expect(layer.items[2].index).toBe(1)
    expect(layer.items[3].index).toBe(10)
    expect(win._onTheFlyBaseByIdx[2]).toBeNil()
    expect(win._onTheFlyBaseByIdx[3]).toBe(4)
    expect(win._tileSwaps).toBeNil()
    local forRom = NametableTilesController.copyNametableBytesWithoutOnTheFly(win)
    expect(forRom[2]).toBe(1)
    expect(forRom[3]).toBe(4)

    NametableTilesController.restoreOnTheFlySwapState(win, layer, before, tilesPool)
    expect(layer.onTheFlyReplacements[1].col).toBe(1)
    expect(layer.onTheFlyReplacements[1].tileIndex).toBe(10)
    expect(win.nametableBytes[2]).toBe(10)
    expect(layer.items[2].index).toBe(10)
    expect(layer.items[3].index).toBe(4)
    expect(win._onTheFlyBaseByIdx[2]).toBe(1)
    expect(NametableTilesController.copyNametableBytesWithoutOnTheFly(win)[3]).toBe(4)
  end)

  it("refuses to move an on-the-fly tile onto another on-the-fly tile", function()
    local patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } }
    local tilesPool = {
      [1] = {
        [10] = makeTile(1, { bank = 1, index = 10 }),
        [20] = makeTile(2, { bank = 1, index = 20 }),
      },
    }
    local layer = {
      kind = "tile",
      items = {},
      onTheFlyReplacements = {
        { col = 0, row = 0, tileIndex = 10 },
        { col = 1, row = 0, tileIndex = 20 },
      },
      patternTable = patternTable,
    }
    local win = makeWin(layer)
    for i = 1, 32 * 30 do
      win.nametableBytes[i] = 3
    end
    win.nametableBytes[1] = 5
    win.nametableBytes[2] = 6
    NametableTilesController.applyOnTheFlyReplacements(win, layer, tilesPool)

    expect(NametableTilesController.moveOnTheFlyCell(win, layer, 0, 0, 1, 0, tilesPool)).toBe(false)
    expect(#layer.onTheFlyReplacements).toBe(2)
    expect(NametableTilesController.onTheFlyLogicalIndexAt(layer, 0, 0, 32)).toBe(10)
    expect(NametableTilesController.onTheFlyLogicalIndexAt(layer, 1, 0, 32)).toBe(20)
    expect(layer.items[1].index).toBe(10)
    expect(layer.items[2].index).toBe(20)
    expect(win.nametableBytes[1]).toBe(10)
    expect(win.nametableBytes[2]).toBe(20)
    expect(win._onTheFlyBaseByIdx[1]).toBe(5)
    expect(win._onTheFlyBaseByIdx[2]).toBe(6)
    local forRom = NametableTilesController.copyNametableBytesWithoutOnTheFly(win)
    expect(forRom[1]).toBe(5)
    expect(forRom[2]).toBe(6)
  end)

  it("moves a multi-selection of on-the-fly tiles and leaves the base nametable bytes in place", function()
    local MultiSelectController = require("controllers.input_support.multi_select_controller")
    local patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } }
    local tilesPool = {
      [1] = {
        [10] = makeTile(1, { bank = 1, index = 10 }),
        [20] = makeTile(2, { bank = 1, index = 20 }),
        [4] = makeTile(3, { bank = 1, index = 4 }),
      },
    }
    local layer = {
      kind = "tile",
      items = {},
      onTheFlyReplacements = {
        { col = 0, row = 0, tileIndex = 10 },
        { col = 1, row = 0, tileIndex = 20 },
      },
      patternTable = patternTable,
      multiTileSelection = { [1] = true, [2] = true },
    }
    local win = makeWin(layer)
    for i = 1, 32 * 30 do
      win.nametableBytes[i] = 3
    end
    win.nametableBytes[1] = 5
    win.nametableBytes[2] = 6
    win.nametableBytes[3] = 4
    win.get = function(self, col, row, li)
      local L = self.layers[li or 1]
      return L.items and L.items[row * self.cols + col + 1]
    end
    win.setNametableByteAt = function(self, col, row, byteVal)
      self.nametableBytes[row * self.cols + col + 1] = byteVal
    end

    local group = MultiSelectController.buildTileDragGroup(win, 1, 0, 0)
    expect(group).toBeTruthy()
    expect(#group.entries).toBe(2)

    expect(MultiSelectController.applyTileDragGroup(win, 1, group, 2, 0, {
      copyMode = true,
      srcWin = win,
      srcLayer = 1,
      tilesPool = tilesPool,
    })).toBeNil()
    expect(layer.onTheFlyReplacements[1].col).toBe(0)
    expect(#layer.onTheFlyReplacements).toBe(2)

    local result = MultiSelectController.applyTileDragGroup(win, 1, group, 2, 0, {
      copyMode = false,
      srcWin = win,
      srcLayer = 1,
      tilesPool = tilesPool,
    })
    expect(result).toBeTruthy()
    expect(result.count).toBe(2)
    expect(NametableTilesController.onTheFlyLogicalIndexAt(layer, 2, 0, 32)).toBe(10)
    expect(NametableTilesController.onTheFlyLogicalIndexAt(layer, 3, 0, 32)).toBe(20)
    expect(NametableTilesController.isOnTheFlyReplacementCell(layer, 0, 0, 32)).toBe(false)
    expect(NametableTilesController.isOnTheFlyReplacementCell(layer, 1, 0, 32)).toBe(false)
    expect(win.nametableBytes[1]).toBe(5)
    expect(win.nametableBytes[2]).toBe(6)
    expect(win.nametableBytes[3]).toBe(10)
    expect(win.nametableBytes[4]).toBe(20)
    expect(layer.items[1]).toBeNil()
    expect(layer.items[3].index).toBe(10)
    expect(layer.items[4].index).toBe(20)
    local forRom = NametableTilesController.copyNametableBytesWithoutOnTheFly(win)
    expect(forRom[1]).toBe(5)
    expect(forRom[2]).toBe(6)
    expect(forRom[3]).toBe(4)
    expect(forRom[4]).toBe(3)
    expect(layer.multiTileSelection[3]).toBe(true)
    expect(layer.multiTileSelection[4]).toBe(true)
  end)
end)
