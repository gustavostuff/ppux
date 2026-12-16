local chr = require("chr")
local AppCoreController = require("controllers.app.core_controller")
local ImageImport = require("controllers.rom.image_import_controller")
local KeyboardClipboardController = require("controllers.input.keyboard_clipboard_controller")
local ClipboardNative = require("utils.ppux_clipboard_native")

describe("PPU frame nametable OS clipboard image paste", function()
  local COLS = 32
  local ROWS = 30
  local originalGetImageData

  local function cellIndex(col, row)
    return row * COLS + col + 1
  end

  local function makeTile(index, fill)
    local pixels = {}
    for i = 1, 64 do
      pixels[i] = fill
    end
    local tile = {
      _bankIndex = 1,
      index = index,
      pixels = pixels,
    }
    function tile:getPixel(x, y)
      return self.pixels[y * 8 + x + 1]
    end
    function tile:edit(x, y, color)
      self.pixels[y * 8 + x + 1] = color or 0
    end
    return tile
  end

  local function makeUndo()
    local undo = {
      activeEvent = nil,
      stored = nil,
    }
    function undo:startPaintEvent()
      self.activeEvent = { type = "paint", pixels = {} }
    end
    function undo:finishPaintEvent()
      self.stored = self.activeEvent
      self.activeEvent = nil
      return true
    end
    function undo:recordPixelChange(bank, tileIndex, px, py, beforeValue, afterValue)
      if not self.activeEvent then
        return
      end
      local key = string.format("%d:%d:%d:%d", bank, tileIndex, px, py)
      local entry = self.activeEvent.pixels[key]
      if not entry then
        self.activeEvent.pixels[key] = { before = beforeValue, after = afterValue }
      else
        entry.after = afterValue
      end
    end
    return undo
  end

  local function makeApp(tileList)
    local bank = {}
    for i = 1, 16 * 8 do
      bank[i] = 0
    end
    local pool = {}
    for _, tile in ipairs(tileList or {}) do
      pool[tile.index] = tile
    end
    local app = {
      appEditState = {
        chrBanksBytes = { bank },
        tilesPool = { pool },
      },
      undoRedo = makeUndo(),
      unsavedReason = nil,
    }
    function app:markUnsaved(reason)
      self.unsavedReason = reason
    end
    return app, bank
  end

  local function makeWindow(opts)
    opts = opts or {}
    local ready = opts.ready ~= false
    local bytes = opts.nametableBytes
    if bytes == nil and ready then
      bytes = {}
      for i = 1, COLS * ROWS do
        bytes[i] = 0
      end
    end
    local layer = {
      kind = "tile",
      attrMode = opts.attrMode,
      multiTileSelection = opts.multiTileSelection,
      nametableStartAddr = opts.nametableStartAddr,
      nametableEndAddr = opts.nametableEndAddr,
      patternTable = opts.patternTable,
    }
    if ready then
      if layer.nametableStartAddr == nil then
        layer.nametableStartAddr = 0
      end
      if layer.nametableEndAddr == nil then
        layer.nametableEndAddr = 1
      end
      if layer.patternTable == nil then
        layer.patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } }
      end
    end
    local invalidated = {}
    local win = {
      kind = opts.kind or "ppu_frame",
      cols = COLS,
      rows = ROWS,
      nametableBytes = bytes,
      layers = { layer },
      cells = opts.cells or {},
      invalidated = invalidated,
      getActiveLayerIndex = function()
        return 1
      end,
      getSelected = opts.getSelected or function()
        return nil
      end,
    }
    function win:get(col, row)
      return self.cells[row * COLS + col]
    end
    function win:invalidateNametableLayerCanvas(layerIndex, col, row)
      invalidated[#invalidated + 1] = { layerIndex = layerIndex, col = col, row = row }
    end
    return win
  end

  local function fillRect(img, x, y, w, h, r, g, b, a)
    if a == nil then
      a = 1
    end
    for py = y, y + h - 1 do
      for px = x, x + w - 1 do
        img:setPixel(px, py, r, g, b, a)
      end
    end
  end

  local function fillQuad(img, qx, qy, r, g, b, a)
    fillRect(img, qx * 8, qy * 8, 8, 8, r, g, b, a)
  end

  local function expectSolid(pixels, color)
    for i = 1, 64 do
      expect(pixels[i]).toBe(color)
    end
  end

  local function makeCtx(win)
    local ctx = {
      statusText = nil,
      toast = nil,
      app = win and win._app or nil,
    }
    function ctx.getMode()
      return "tile"
    end
    function ctx.getFocus()
      return win
    end
    function ctx.setStatus(text)
      ctx.statusText = text
    end
    if ctx.app then
      ctx.app.showToast = function(_, kind, text)
        ctx.toast = kind .. ":" .. text
      end
    else
      ctx.app = {
        showToast = function(_, kind, text)
          ctx.toast = kind .. ":" .. text
        end,
      }
    end
    return ctx
  end

  beforeEach(function()
    KeyboardClipboardController.reset()
    originalGetImageData = ClipboardNative.getImageData
  end)

  afterEach(function()
    ClipboardNative.getImageData = originalGetImageData
  end)

  it("pastes only the top-left quad into the one selected cell", function()
    local selected = makeTile(0, 7)
    local neighbor = makeTile(1, 7)
    local app, bank = makeApp({ selected, neighbor })
    local win = makeWindow({
      cells = {
        [0] = neighbor,
        [4 * COLS + 3] = selected,
      },
      getSelected = function()
        return 3, 4, 1
      end,
    })
    local img = love.image.newImageData(16, 8)
    fillQuad(img, 0, 0, 1, 1, 1)
    fillQuad(img, 1, 0, 0, 0, 0)

    local ok, count = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(1)
    expectSolid(selected.pixels, 1)
    expectSolid(chr.decodeTile(bank, 0), 1)
    expectSolid(neighbor.pixels, 7)
    expect(app.unsavedReason).toBe("pixel_edit")
    expect(#win.invalidated).toBe(1)
    expect(win.invalidated[1].col).toBe(3)
    expect(win.invalidated[1].row).toBe(4)
  end)

  it("maps each selected cell to the quad at the same box offset and skips holes", function()
    local top = makeTile(0, 7)
    local below = makeTile(1, 7)
    local hole = makeTile(2, 7)
    local outside = makeTile(3, 7)
    local app, bank = makeApp({ top, below, hole, outside })
    local win = makeWindow({
      cells = {
        [5 * COLS + 4] = top,
        [6 * COLS + 4] = below,
        [6 * COLS + 5] = hole,
        [5 * COLS + 6] = outside,
      },
      multiTileSelection = {
        [cellIndex(4, 5)] = true,
        [cellIndex(5, 5)] = true,
        [cellIndex(4, 6)] = true,
        [cellIndex(6, 5)] = true,
      },
    })
    local img = love.image.newImageData(16, 16)
    fillQuad(img, 0, 0, 1, 1, 1)
    fillQuad(img, 1, 0, 0.4, 0.4, 0.4)
    fillQuad(img, 0, 1, 0.7, 0.7, 0.7)
    fillQuad(img, 1, 1, 0, 0, 0)

    local ok, count = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(2)
    expectSolid(top.pixels, 3)
    expectSolid(chr.decodeTile(bank, 0), 3)
    expectSolid(below.pixels, 2)
    expectSolid(chr.decodeTile(bank, 1), 2)
    expectSolid(hole.pixels, 7)
    expectSolid(outside.pixels, 7)
    expect(#win.invalidated).toBe(2)
  end)

  it("lets the later selected cell win when two cells share a CHR index", function()
    local shared = makeTile(0, 7)
    local app = makeApp({ shared })
    local win = makeWindow({
      cells = {
        [0] = shared,
        [1] = shared,
      },
      multiTileSelection = {
        [cellIndex(0, 0)] = true,
        [cellIndex(1, 0)] = true,
      },
    })
    local img = love.image.newImageData(16, 8)
    fillQuad(img, 0, 0, 0, 0, 0)
    fillQuad(img, 1, 0, 1, 1, 1)

    local ok, count = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(2)
    expectSolid(shared.pixels, 1)
    local entry = app.undoRedo.stored.pixels["1:0:0:0"]
    expect(entry.before).toBe(7)
    expect(entry.after).toBe(1)
  end)

  it("leaves selected cells outside a smaller image unchanged", function()
    local first = makeTile(0, 7)
    local second = makeTile(1, 7)
    local app = makeApp({ first, second })
    local win = makeWindow({
      cells = {
        [2 * COLS + 1] = first,
        [2 * COLS + 2] = second,
      },
      multiTileSelection = {
        [cellIndex(1, 2)] = true,
        [cellIndex(2, 2)] = true,
      },
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 1, 1, 1)
    fillRect(img, 0, 0, 1, 1, 0, 0, 0)

    local ok, count = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(1)
    expect(first.pixels[1]).toBe(0)
    expect(first.pixels[2]).toBe(1)
    expectSolid(second.pixels, 7)
  end)

  it("skips a selected cell that has no tile", function()
    local kept = makeTile(0, 7)
    local app = makeApp({ kept })
    local win = makeWindow({
      cells = {
        [COLS + 1] = kept,
      },
      multiTileSelection = {
        [cellIndex(0, 0)] = true,
        [cellIndex(1, 1)] = true,
      },
    })
    local img = love.image.newImageData(16, 16)
    fillQuad(img, 0, 0, 0, 0, 0)
    fillQuad(img, 1, 1, 1, 1, 1)

    local ok, count = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(1)
    -- Unfilled quads are transparent (index 0). Opaque black is 1 and white is 2.
    expectSolid(kept.pixels, 2)
  end)

  it("warns when every selected cell is empty", function()
    local app = makeApp({})
    local win = makeWindow({
      getSelected = function()
        return 1, 1, 1
      end,
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 1, 1, 1)

    local ok, err = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(false)
    expect(err).toBe("No selected tiles could take the image")
  end)

  it("rejects an image whose size is not a multiple of 8", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [0] = tile },
      getSelected = function()
        return 0, 0, 1
      end,
    })
    local img = love.image.newImageData(8, 7)
    fillRect(img, 0, 0, 8, 7, 1, 1, 1)

    local ok, err = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(false)
    expect(err).toBe("Image height (7) must be a multiple of 8")
    expectSolid(tile.pixels, 7)
  end)

  it("rejects an image with more than 4 colors", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [0] = tile },
      getSelected = function()
        return 0, 0, 1
      end,
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 0, 0, 0)
    img:setPixel(1, 0, 0.2, 0.2, 0.2, 1)
    img:setPixel(2, 0, 0.4, 0.4, 0.4, 1)
    img:setPixel(3, 0, 0.6, 0.6, 0.6, 1)
    img:setPixel(4, 0, 0.8, 0.8, 0.8, 1)

    local ok, err = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(false)
    expect(err).toBe("Image has more than 4 colors (5 found)")
    expectSolid(tile.pixels, 7)
  end)

  it("counts fully transparent pixels as black", function()
    local tile = makeTile(0, 7)
    local app, bank = makeApp({ tile })
    local win = makeWindow({
      cells = { [0] = tile },
      getSelected = function()
        return 0, 0, 1
      end,
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 4, 8, 1, 1, 1, 0)
    fillRect(img, 4, 0, 4, 8, 1, 1, 1, 1)

    local ok = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(true)
    expect(tile.pixels[1]).toBe(0)
    expect(tile.pixels[8]).toBe(1)
    local decoded = chr.decodeTile(bank, 0)
    expect(decoded[1]).toBe(0)
    expect(decoded[8]).toBe(1)
  end)

  it("warns and does not paint when nothing is selected", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [0] = tile },
    })
    win._app = app
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 1, 1, 1)
    ClipboardNative.getImageData = function()
      return img
    end
    local ctx = makeCtx(win)

    KeyboardClipboardController.performClipboardAction(ctx, win, "paste")
    expect(ctx.statusText).toBe("A selection is needed to paste the image data clipboard")
    expect(ctx.toast).toBe("warning:A selection is needed to paste the image data clipboard")
    expectSolid(tile.pixels, 7)
  end)

  it("refuses a nametable layer that is not ready to edit", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      ready = false,
      cells = { [0] = tile },
      getSelected = function()
        return 0, 0, 1
      end,
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 1, 1, 1)

    local ok, err = ImageImport.pasteImageDataToPpuNametableSelection(app, win, img)
    expect(ok).toBe(false)
    expect(err).toBe("nametableStartAddr is missing")
    expectSolid(tile.pixels, 7)
  end)

  it("enables PPU nametable paste without reading the OS clipboard", function()
    local reads = 0
    ClipboardNative.getImageData = function()
      reads = reads + 1
      return nil, "no_image"
    end
    local win = makeWindow({})
    local paste = KeyboardClipboardController.getActionAvailability(makeCtx(win), win, "paste")
    expect(paste.allowed).toBe(true)
    expect(paste.ppuNametableOsImage).toBe(true)
    expect(reads).toBe(0)
  end)

  it("pastes the OS image ahead of an in-app tile copy", function()
    local copied = makeTile(1, 2)
    local dest = makeTile(2, 7)
    local app, bank = makeApp({ copied, dest })
    local selected = { col = 0, row = 0 }
    local win = makeWindow({
      cells = {
        [0] = copied,
        [1] = dest,
      },
      getSelected = function()
        return selected.col, selected.row, 1
      end,
    })
    win._app = app
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 0, 0, 0, 1)
    fillRect(img, 0, 0, 8, 1, 1, 1, 1, 1)
    local reads = 0
    ClipboardNative.getImageData = function()
      reads = reads + 1
      return img
    end
    local ctx = makeCtx(win)
    ctx.app = app

    expect(KeyboardClipboardController.performClipboardAction(ctx, win, "copy")).toBe(true)
    selected.col = 1
    expect(KeyboardClipboardController.performClipboardAction(ctx, win, "paste")).toBe(true)
    expect(reads).toBe(1)
    expect(ctx.statusText).toBe("Pasted image into 1 tile")
    expect(dest.pixels[1]).toBe(1)
    expect(dest.pixels[64]).toBe(0)
    expectSolid(copied.pixels, 2)
    local decoded = chr.decodeTile(bank, 2)
    expect(decoded[1]).toBe(1)
    expect(decoded[64]).toBe(0)
  end)

  it("falls through to the tile clipboard when the OS clipboard has no image", function()
    ClipboardNative.getImageData = function()
      return nil, "no_image"
    end
    local win = makeWindow({})
    local ctx = makeCtx(win)
    KeyboardClipboardController.performClipboardAction(ctx, win, "paste")
    expect(ctx.statusText).toBe("Clipboard is empty")
    expect(ctx.toast).toBeNil()
  end)

  it("reports a missing image clipboard without pasting tiles", function()
    ClipboardNative.getImageData = function()
      return nil, "unavailable"
    end
    local win = makeWindow({})
    local ctx = makeCtx(win)
    KeyboardClipboardController.performClipboardAction(ctx, win, "paste")
    expect(ctx.statusText).toBe("Image clipboard is unavailable")
    expect(ctx.toast).toBe("warning:Image clipboard is unavailable")
  end)

  it("accepts Ctrl+V on a PPU nametable layer in edit mode", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [0] = tile },
      getSelected = function()
        return 0, 0, 1
      end,
    })
    win._app = app
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 0, 0, 0)
    fillRect(img, 0, 0, 8, 1, 1, 1, 1)
    ClipboardNative.getImageData = function()
      return img
    end
    local ctx = makeCtx(win)
    ctx.getMode = function()
      return "edit"
    end
    local utils = {
      ctrlDown = function() return true end,
      shiftDown = function() return false end,
      altDown = function() return false end,
    }

    expect(KeyboardClipboardController.handlePasteSelection(ctx, utils, "v", win)).toBe(true)
    expect(ctx.statusText).toBe("Pasted image into 1 tile")
    expect(tile.pixels[1]).toBe(1)
    expect(tile.pixels[64]).toBe(0)
  end)

  it("keeps the context-menu Paste row when only an OS image can be pasted", function()
    local win = makeWindow({})
    local app = setmetatable({}, AppCoreController)
    local items = {}
    app:_appendPasteContextMenuItem(items, {
      win = win,
      layerIndex = 1,
      layer = win.layers[1],
    })
    expect(#items).toBe(1)
    expect(items[1].text).toBe("Paste")
    expect(KeyboardClipboardController.hasClipboardData()).toBe(false)
  end)

  it("does not offer OS image paste on a PPU attribute layer", function()
    local reads = 0
    ClipboardNative.getImageData = function()
      reads = reads + 1
      return love.image.newImageData(8, 8)
    end
    local win = makeWindow({ attrMode = true })
    local paste = KeyboardClipboardController.getActionAvailability(makeCtx(win), win, "paste")
    expect(paste.ppuNametableOsImage).toBeNil()
    expect(paste.allowed).toBe(false)
    expect(paste.reason).toBe("Clipboard is empty")
    KeyboardClipboardController.performClipboardAction(makeCtx(win), win, "paste")
    expect(reads).toBe(0)
  end)
end)
