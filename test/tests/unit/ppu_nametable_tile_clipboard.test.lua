local PPUFrameWindow = require("ui.windows_system.ppu_frame_window")
local KeyboardClipboardController = require("controllers.input.keyboard_clipboard_controller")
local ClipboardNative = require("utils.ppux_clipboard_native")

describe("PPU nametable tile clipboard paste", function()
  local COLS = 4
  local ROWS = 2
  local originalGetImageData

  local function makeTile(bank, index, marker)
    local pixels = {}
    for i = 1, 64 do
      pixels[i] = 0
    end
    pixels[1] = marker
    local tile = {
      _bankIndex = bank,
      index = index,
      pixels = pixels,
    }
    function tile:getPixel(x, y)
      return self.pixels[y * 8 + x + 1]
    end
    function tile:edit(x, y, color)
      self.pixels[y * 8 + x + 1] = color or 0
    end
    function tile:draw() end
    return tile
  end

  local function makePool()
    local empty = makeTile(16, 128, 1)
    local copied = makeTile(16, 138, 2)
    local other = makeTile(16, 133, 7)
    local visible = makeTile(16, 150, 3)
    local bank6SameIndex = makeTile(6, 128, 9)
    return {
      empty = empty,
      copied = copied,
      other = other,
      visible = visible,
      bank6SameIndex = bank6SameIndex,
      pool = {
        [16] = {
          [128] = empty,
          [133] = other,
          [138] = copied,
          [150] = visible,
        },
        [6] = {
          [64] = makeTile(6, 64, 4),
          [128] = bank6SameIndex,
        },
      },
    }
  end

  local function makeWin()
    local win = PPUFrameWindow.new(0, 0, 1, { title = "PPU" })
    win.cols = COLS
    win.rows = ROWS
    win.visibleCols = COLS
    win.visibleRows = ROWS
    local bytes = {}
    for i = 1, COLS * ROWS do
      bytes[i] = 0
    end
    win.nametableBytes = bytes
    win.updateCompressedBytesInROM = function()
      return true
    end
    win.invalidateNametableLayerCanvas = function()
      return true
    end

    local layer = win.layers[1]
    layer.patternTable = {
      ranges = {
        { bank = 16, from = 128, to = 191 },
        { bank = 6, from = 64, to = 255 },
      },
    }
    layer.nametableStartAddr = 0
    layer.nametableEndAddr = 1
    return win, layer
  end

  local function makeCtx(win, tiles)
    local ctx = { statusText = nil, toast = nil }
    function ctx.getMode()
      return "tile"
    end
    function ctx.getFocus()
      return win
    end
    function ctx.setStatus(text)
      ctx.statusText = text
    end
    ctx.app = {
      appEditState = {
        tilesPool = tiles.pool,
        chrBanksBytes = {
          [16] = {},
          [6] = {},
        },
      },
      showToast = function(_, kind, text)
        ctx.toast = kind .. ":" .. text
      end,
    }
    return ctx
  end

  local function selectCell(win, col, row)
    win.layers[1].multiTileSelection = nil
    win:setSelected(col, row, 1)
  end

  local function copyPaste(ctx, win, srcCol, srcRow, dstCol, dstRow)
    selectCell(win, srcCol, srcRow)
    KeyboardClipboardController.performClipboardAction(ctx, win, "copy")
    selectCell(win, dstCol, dstRow)
    KeyboardClipboardController.performClipboardAction(ctx, win, "paste")
  end

  beforeEach(function()
    KeyboardClipboardController.reset()
    originalGetImageData = ClipboardNative.getImageData
    ClipboardNative.getImageData = function()
      return nil, "no_image"
    end
  end)

  afterEach(function()
    ClipboardNative.getImageData = originalGetImageData
    KeyboardClipboardController.reset()
  end)

  it("pastes the copied CHR onto the blank nametable tile", function()
    local tiles = makePool()
    local win = makeWin()
    local ctx = makeCtx(win, tiles)
    win:setNametableByteAt(1, 1, 10, tiles.pool, 1)
    win:setNametableByteAt(2, 1, 0, tiles.pool, 1)

    copyPaste(ctx, win, 1, 1, 2, 1)

    expect(win.nametableBytes[1 * COLS + 2 + 1]).toBe(10)
    expect(win:get(2, 1, 1)).toBe(tiles.copied)
    expect(tiles.empty.pixels[1]).toBe(1)
    expect(ctx.statusText).toBe("Pasted 1 tile")
  end)

  it("pastes the blank tile as logical 0, not the other bank's same CHR index", function()
    local tiles = makePool()
    local win = makeWin()
    local ctx = makeCtx(win, tiles)
    win:setNametableByteAt(1, 1, 0, tiles.pool, 1)
    win:setNametableByteAt(2, 1, 10, tiles.pool, 1)

    copyPaste(ctx, win, 1, 1, 2, 1)

    expect(win.nametableBytes[1 * COLS + 2 + 1]).toBe(0)
    expect(win:get(2, 1, 1)).toBe(tiles.empty)
  end)

  it("pastes the visible CHR when the nametable byte points at a different tile", function()
    local tiles = makePool()
    local win = makeWin()
    local ctx = makeCtx(win, tiles)
    win:setNametableByteAt(1, 1, 5, tiles.pool, 1)
    win:setNametableByteAt(2, 1, 0, tiles.pool, 1)
    local srcIdx = 1 * COLS + 1 + 1
    win.layers[1].items[srcIdx] = tiles.visible
    win.nametableBytes[srcIdx] = 5

    copyPaste(ctx, win, 1, 1, 2, 1)

    expect(win.nametableBytes[1 * COLS + 2 + 1]).toBe(22)
    expect(win:get(2, 1, 1)).toBe(tiles.visible)
  end)

  it("pastes an OS image ahead of a copied nametable tile", function()
    local tiles = makePool()
    local win = makeWin()
    local ctx = makeCtx(win, tiles)
    win:setNametableByteAt(1, 1, 10, tiles.pool, 1)
    win:setNametableByteAt(2, 1, 0, tiles.pool, 1)
    local bank = {}
    for i = 1, 256 * 16 do
      bank[i] = 0
    end
    ctx.app.appEditState.chrBanksBytes[16] = bank
    ctx.app.undoRedo = {
      activeEvent = nil,
      startPaintEvent = function(self)
        self.activeEvent = { type = "paint", pixels = {} }
      end,
      finishPaintEvent = function(self)
        self.activeEvent = nil
        return true
      end,
      recordPixelChange = function() end,
    }
    local reads = 0
    ClipboardNative.getImageData = function()
      reads = reads + 1
      local img = love.image.newImageData(8, 8)
      img:mapPixel(function(_, y)
        if y == 0 then
          return 1, 1, 1, 1
        end
        return 0, 0, 0, 1
      end)
      return img
    end

    copyPaste(ctx, win, 1, 1, 2, 1)

    expect(reads).toBe(1)
    expect(win.nametableBytes[1 * COLS + 2 + 1]).toBe(0)
    expect(win:get(2, 1, 1)).toBe(tiles.empty)
    expect(tiles.empty.pixels[1]).toBe(1)
    expect(tiles.empty.pixels[2]).toBe(1)
    expect(tiles.empty.pixels[64]).toBe(0)
    expect(tiles.copied.pixels[1]).toBe(2)
    expect(ctx.statusText).toBe("Pasted image into 1 tile")
  end)

  it("pastes the copied tile when the OS image helper is unavailable", function()
    local tiles = makePool()
    local win = makeWin()
    local ctx = makeCtx(win, tiles)
    win:setNametableByteAt(1, 1, 10, tiles.pool, 1)
    win:setNametableByteAt(2, 1, 0, tiles.pool, 1)
    ClipboardNative.getImageData = function()
      return nil, "unavailable"
    end

    copyPaste(ctx, win, 1, 1, 2, 1)

    expect(win.nametableBytes[1 * COLS + 2 + 1]).toBe(10)
    expect(win:get(2, 1, 1)).toBe(tiles.copied)
    expect(ctx.statusText).toBe("Pasted 1 tile")
    expect(ctx.toast).toBeNil()
  end)

  it("copies a single tile in column 0 and row 0", function()
    local tiles = makePool()
    local win = makeWin()
    local ctx = makeCtx(win, tiles)
    win:setNametableByteAt(0, 0, 10, tiles.pool, 1)
    win:setNametableByteAt(2, 1, 0, tiles.pool, 1)

    copyPaste(ctx, win, 0, 0, 2, 1)

    expect(ctx.statusText).toBe("Pasted 1 tile")
    expect(win.nametableBytes[1 * COLS + 2 + 1]).toBe(10)
    expect(win:get(2, 1, 1)).toBe(tiles.copied)
  end)
end)
