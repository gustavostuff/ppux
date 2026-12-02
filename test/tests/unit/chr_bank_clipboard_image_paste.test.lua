local chr = require("chr")
local AppCoreController = require("controllers.app.core_controller")
local ImageImport = require("controllers.rom.image_import_controller")
local KeyboardClipboardController = require("controllers.input.keyboard_clipboard_controller")
local ClipboardNative = require("utils.ppux_clipboard_native")

describe("CHR and ROM bank OS clipboard image paste", function()
  local COLS = 16
  local ROWS = 4
  local originalGetImageData

  local function cellKey(col, row)
    return row * COLS + col
  end

  local function cellIndex(col, row)
    return cellKey(col, row) + 1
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
    function undo:cancelPaintEvent()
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
    local layer = {
      kind = "tile",
      attrMode = opts.attrMode,
      multiTileSelection = opts.multiTileSelection,
    }
    local selected = opts.selected
    local win = {
      kind = "chr",
      isRomWindow = opts.isRomWindow == true,
      orderMode = opts.orderMode or "normal",
      cols = COLS,
      rows = ROWS,
      layers = { layer },
      cells = opts.cells or {},
      getActiveLayerIndex = function()
        return 1
      end,
      getSelected = function()
        if not selected then
          return nil
        end
        return selected.col, selected.row, 1
      end,
    }
    function win:get(col, row)
      return self.cells[cellKey(col, row)]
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

  it("pastes only the top-left quad into the one selected CHR cell", function()
    local selected = makeTile(0, 7)
    local neighbor = makeTile(1, 7)
    local app, bank = makeApp({ selected, neighbor })
    local win = makeWindow({
      cells = {
        [cellKey(3, 1)] = selected,
        [cellKey(4, 1)] = neighbor,
      },
      selected = { col = 3, row = 1 },
    })
    local img = love.image.newImageData(16, 8)
    fillQuad(img, 0, 0, 1, 1, 1)
    fillQuad(img, 1, 0, 0, 0, 0)

    local ok, count = ImageImport.pasteImageDataToChrBankSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(1)
    expectSolid(selected.pixels, 1)
    expectSolid(chr.decodeTile(bank, 0), 1)
    expectSolid(neighbor.pixels, 7)
    expect(app.unsavedReason).toBe("pixel_edit")
  end)

  it("pastes the same way into a ROM bank window", function()
    local selected = makeTile(0, 7)
    local app, bank = makeApp({ selected })
    local win = makeWindow({
      isRomWindow = true,
      cells = { [cellKey(0, 0)] = selected },
      selected = { col = 0, row = 0 },
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 0, 0, 0)
    fillRect(img, 0, 0, 8, 1, 1, 1, 1)

    local ok, count = ImageImport.pasteImageDataToChrBankSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(1)
    expect(selected.pixels[1]).toBe(1)
    expect(selected.pixels[64]).toBe(0)
    expect(chr.decodeTile(bank, 0)[1]).toBe(1)
  end)

  it("maps each selected cell to the quad at the same box offset and skips holes", function()
    local top = makeTile(0, 7)
    local below = makeTile(1, 7)
    local hole = makeTile(2, 7)
    local outside = makeTile(3, 7)
    local app, bank = makeApp({ top, below, hole, outside })
    local win = makeWindow({
      cells = {
        [cellKey(4, 1)] = top,
        [cellKey(4, 2)] = below,
        [cellKey(5, 2)] = hole,
        [cellKey(6, 1)] = outside,
      },
      multiTileSelection = {
        [cellIndex(4, 1)] = true,
        [cellIndex(5, 1)] = true,
        [cellIndex(4, 2)] = true,
        [cellIndex(6, 1)] = true,
      },
    })
    local img = love.image.newImageData(16, 16)
    fillQuad(img, 0, 0, 1, 1, 1)
    fillQuad(img, 1, 0, 0.4, 0.4, 0.4)
    fillQuad(img, 0, 1, 0.7, 0.7, 0.7)
    fillQuad(img, 1, 1, 0, 0, 0)

    local ok, count = ImageImport.pasteImageDataToChrBankSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(2)
    expectSolid(top.pixels, 3)
    expectSolid(chr.decodeTile(bank, 0), 3)
    expectSolid(below.pixels, 2)
    expectSolid(chr.decodeTile(bank, 1), 2)
    expectSolid(hole.pixels, 7)
    expectSolid(outside.pixels, 7)
  end)

  it("paints both tiles of an 8x16 pair from the highlighted selection", function()
    local top = makeTile(0, 7)
    local bottom = makeTile(1, 7)
    local neighbor = makeTile(2, 7)
    local app = makeApp({ top, bottom, neighbor })
    local win = makeWindow({
      orderMode = "oddEven",
      cells = {
        [cellKey(2, 0)] = top,
        [cellKey(2, 1)] = bottom,
        [cellKey(3, 0)] = neighbor,
      },
      selected = { col = 2, row = 0 },
    })
    local img = love.image.newImageData(8, 16)
    fillQuad(img, 0, 0, 1, 1, 1)
    fillQuad(img, 0, 1, 0, 0, 0)

    local ok, count = ImageImport.pasteImageDataToChrBankSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(2)
    expectSolid(top.pixels, 1)
    expectSolid(bottom.pixels, 0)
    expectSolid(neighbor.pixels, 7)
  end)

  it("leaves the 8x16 partner alone when the image has no second quad", function()
    local top = makeTile(0, 7)
    local bottom = makeTile(1, 7)
    local app = makeApp({ top, bottom })
    local win = makeWindow({
      orderMode = "oddEven",
      cells = {
        [cellKey(0, 0)] = top,
        [cellKey(0, 1)] = bottom,
      },
      selected = { col = 0, row = 0 },
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 1, 1, 1)

    local ok, count = ImageImport.pasteImageDataToChrBankSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(1)
    expectSolid(top.pixels, 0)
    expectSolid(bottom.pixels, 7)
  end)

  it("keeps opaque black separate from transparency", function()
    local selected = makeTile(0, 7)
    local app, bank = makeApp({ selected })
    local win = makeWindow({
      cells = { [cellKey(0, 0)] = selected },
      selected = { col = 0, row = 0 },
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 2, 8, 0, 0, 0, 0)
    fillRect(img, 2, 0, 2, 8, 0, 0, 0, 1)
    fillRect(img, 4, 0, 2, 8, 0.5, 0.5, 0.5, 1)
    fillRect(img, 6, 0, 2, 8, 1, 1, 1, 1)

    local ok, count = ImageImport.pasteImageDataToChrBankSelection(app, win, img)
    expect(ok).toBe(true)
    expect(count).toBe(1)
    expect(selected.pixels[1]).toBe(0)
    expect(selected.pixels[3]).toBe(1)
    expect(selected.pixels[5]).toBe(2)
    expect(selected.pixels[7]).toBe(3)
    local decoded = chr.decodeTile(bank, 0)
    expect(decoded[1]).toBe(0)
    expect(decoded[3]).toBe(1)
    expect(decoded[5]).toBe(2)
    expect(decoded[7]).toBe(3)
  end)

  it("requires a selection and a tile-sized image", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [cellKey(0, 0)] = tile },
    })
    local img = love.image.newImageData(8, 8)
    fillRect(img, 0, 0, 8, 8, 1, 1, 1)

    local ok, err = ImageImport.pasteImageDataToChrBankSelection(app, win, img)
    expect(ok).toBe(false)
    expect(err).toBe("A selection is needed to paste the image data clipboard")
    expectSolid(tile.pixels, 7)

    win = makeWindow({
      cells = { [cellKey(0, 0)] = tile },
      selected = { col = 0, row = 0 },
    })
    local wide = love.image.newImageData(12, 8)
    ok, err = ImageImport.pasteImageDataToChrBankSelection(app, win, wide)
    expect(ok).toBe(false)
    expect(err).toBe("Image width (12) must be a multiple of 8")

    local colorful = love.image.newImageData(8, 8)
    fillRect(colorful, 0, 0, 8, 8, 0, 0, 0)
    colorful:setPixel(0, 0, 1, 0, 0, 1)
    colorful:setPixel(1, 0, 0, 1, 0, 1)
    colorful:setPixel(2, 0, 0, 0, 1, 1)
    colorful:setPixel(3, 0, 1, 1, 0, 1)
    ok, err = ImageImport.pasteImageDataToChrBankSelection(app, win, colorful)
    expect(ok).toBe(false)
    expect(err).toBe("Image has more than 4 colors (5 found)")
    expectSolid(tile.pixels, 7)
  end)

  it("rejects image paste on a window that is not a CHR or ROM bank", function()
    local win = makeWindow({
      selected = { col = 0, row = 0 },
    })
    win.kind = "static_art"
    local img = love.image.newImageData(8, 8)
    local ok, err = ImageImport.pasteImageDataToChrBankSelection(nil, win, img)
    expect(ok).toBe(false)
    expect(err).toBe("Image paste is only available for CHR and ROM bank windows")
  end)

  it("enables CHR bank paste without reading the OS clipboard", function()
    local reads = 0
    ClipboardNative.getImageData = function()
      reads = reads + 1
      return nil, "no_image"
    end
    local win = makeWindow({})
    local paste = KeyboardClipboardController.getActionAvailability(makeCtx(win), win, "paste")
    expect(paste.allowed).toBe(true)
    expect(paste.chrBankOsImage).toBe(true)
    expect(reads).toBe(0)
  end)

  it("falls through to an empty clipboard when the OS clipboard has no image", function()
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
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [cellKey(0, 0)] = tile },
      selected = { col = 0, row = 0 },
    })
    win._app = app
    local ctx = makeCtx(win)
    KeyboardClipboardController.performClipboardAction(ctx, win, "paste")
    expect(ctx.statusText).toBe("Image clipboard is unavailable")
    expect(ctx.toast).toBe("warning:Image clipboard is unavailable")
    expectSolid(tile.pixels, 7)
  end)

  it("warns when an image is pasted with no selection", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [cellKey(0, 0)] = tile },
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

  it("accepts Ctrl+V on a CHR bank in edit mode", function()
    local tile = makeTile(0, 7)
    local app = makeApp({ tile })
    local win = makeWindow({
      cells = { [cellKey(1, 1)] = tile },
      selected = { col = 1, row = 1 },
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

  it("keeps a same-window tile clipboard ahead of the OS image", function()
    local reads = 0
    ClipboardNative.getImageData = function()
      reads = reads + 1
      local img = love.image.newImageData(8, 8)
      fillRect(img, 0, 0, 8, 8, 1, 1, 1)
      return img
    end
    local source = makeTile(0, 2)
    local dest = makeTile(1, 0)
    local app = makeApp({ source, dest })
    local selected = { col = 0, row = 0 }
    local win = makeWindow({
      cells = {
        [cellKey(0, 0)] = source,
        [cellKey(1, 0)] = dest,
      },
      selected = selected,
      multiTileSelection = { [cellIndex(0, 0)] = true },
    })
    win._app = app
    local ctx = makeCtx(win)

    expect(KeyboardClipboardController.performClipboardAction(ctx, win, "copy")).toBe(true)
    win.layers[1].multiTileSelection = nil
    selected.col = 1
    local paste = KeyboardClipboardController.getActionAvailability(ctx, win, "paste")
    expect(paste.allowed).toBe(true)
    expect(paste.chrBankOsImage).toBeNil()

    expect(KeyboardClipboardController.performClipboardAction(ctx, win, "paste")).toBe(true)
    expect(reads).toBe(0)
    expectSolid(dest.pixels, 2)
    expect(ctx.statusText).toBe("Pasted 1 tile")
  end)

  it("still blocks a tile clipboard copied from another window", function()
    local reads = 0
    ClipboardNative.getImageData = function()
      reads = reads + 1
      return love.image.newImageData(8, 8)
    end
    local sourceTile = makeTile(0, 2)
    local sourceWin = makeWindow({
      cells = { [cellKey(0, 0)] = sourceTile },
      selected = { col = 0, row = 0 },
      multiTileSelection = { [cellIndex(0, 0)] = true },
    })
    local dest = makeTile(1, 0)
    local destWin = makeWindow({
      cells = { [cellKey(0, 0)] = dest },
      selected = { col = 0, row = 0 },
    })
    local ctx = makeCtx(destWin)
    expect(KeyboardClipboardController.performClipboardAction(ctx, sourceWin, "copy")).toBe(true)

    local paste = KeyboardClipboardController.getActionAvailability(ctx, destWin, "paste")
    expect(paste.allowed).toBe(false)
    expect(paste.reason).toBe("Pasting into CHR/ROM windows is only allowed from the same window")
    KeyboardClipboardController.performClipboardAction(ctx, destWin, "paste")
    expect(ctx.statusText).toBe("Pasting into CHR/ROM windows is only allowed from the same window")
    expect(reads).toBe(0)
    expectSolid(dest.pixels, 0)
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
end)
