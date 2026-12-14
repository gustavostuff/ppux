local Factory = require("controllers.game_art.window_factory_controller")
local Builder = require("controllers.game_art.window_builder_controller")
local LayoutIO = require("controllers.game_art.layout_io_controller")
local Brush = require("controllers.input_support.brush_controller")
local Keyboard = require("controllers.input.keyboard_art_actions_controller")
local PPUFrameToolbar = require("ui.toolbars.ppu_frame_toolbar")

local EARTH = "31 33 32 30 00 01 2C 04 2C 00 00 00 00 00 FE 12 00 1E 2A 24 25 16 23 1A 20 26 24 00 1E 16 25 16 20 23 1A 25 16 00 FE 1D 12 1F 15 24 00 1A 1F 00 25 19 16 00 07 12 1D 26 18 12 00 FE 12 23 14 19 1A 21 16 1D 12 18 20 2C FF"

local function frameWithText(opts)
  opts = opts or {}
  local textLayer = {
    kind = "text",
    name = "Text",
    textX = opts.textX,
    textY = opts.textY,
    lineHeight = opts.lineHeight,
    textMaxBytes = opts.textMaxBytes,
    textRomAddress = opts.textRomAddress,
    relocateTo = opts.relocateTo,
    textBytes = opts.textBytes,
    codec = opts.codec,
  }
  return Factory.createPPUFrameWindow({
    id = opts.id or "ppu_meteor",
    title = opts.title or "PPU: Meteorite",
    x = opts.x or 8,
    y = opts.y or 36,
    zoom = opts.zoom or 1,
    activeLayer = opts.activeLayer,
    layers = {
      {
        kind = "tile",
        name = "Layer 1",
        codec = "konami",
        nametableStartAddr = opts.nametableStartAddr or 0x1000,
        nametableEndAddr = opts.nametableEndAddr or 0x1100,
        linkedPatternTableWindowId = opts.linkedPatternTableWindowId,
      },
      textLayer,
    },
  }, {}, function() end, "")
end

describe("ppu frame text layer", function()
  it("lays the Konami stream on the frame and keeps glyphs out of the nametable bytes", function()
    local win = frameWithText({
      id = "ppu_meteor",
      title = "PPU: Meteorite",
      zoom = 2,
      textBytes = EARTH,
    })
    local textLayer = win:getTextLayer()

    expect(win.kind).toBe("ppu_frame")
    expect(textLayer.kind).toBe("text")
    expect(textLayer.codec).toBe("konami_text_0")
    expect(win.cols).toBe(32)
    expect(win.rows).toBe(30)
    expect(textLayer.textX).toBe(0)
    expect(textLayer.textY).toBe(0)
    expect(textLayer.lineHeight).toBe(1)
    expect(win:byteAt(0, 0)).toBe(0x31)
    expect(win:byteAt(0, 29)).toBe(0)
    expect(win:textCellCovered(0, 0)).toBe(true)
    expect(win:textCellCovered(0, 29)).toBe(false)
    expect(win:charAt(0, 0)).toBe("2")
    expect(win:charAt(4, 0)).toBe(nil)
    expect(win:charAt(5, 0)).toBe("A")
    expect(win:charAt(13, 2)).toBe("G")
    expect(win:charAt(18, 2)).toBe("A")
    local _, textIndex = win:getTextLayer()
    win.activeLayer = textIndex
    expect(Brush.paintPixel({ brushSize = 1 }, win, 0, 0, 0, 0, false)).toBe(false)
  end)

  it("starts the block at textX, textY and returns there on a new line", function()
    local win = frameWithText({
      textX = 4,
      textY = 6,
      textBytes = { 0x12, 0x13, 0xFE, 0x14, 0xFF },
    })
    local textLayer = win:getTextLayer()
    expect(textLayer.textX).toBe(4)
    expect(textLayer.textY).toBe(6)
    expect(win:byteAt(4, 6)).toBe(0x12)
    expect(win:byteAt(5, 6)).toBe(0x13)
    expect(win:byteAt(4, 7)).toBe(0x14)
    expect(win:byteAt(0, 0)).toBe(0)
    expect(win:textCellCovered(0, 0)).toBe(false)
    expect(win:byteAt(5, 7)).toBe(0)
    expect(win:textCellCovered(5, 7)).toBe(false)
  end)

  it("steps down lineHeight rows on a new line", function()
    local win = frameWithText({
      textX = 1,
      textY = 2,
      lineHeight = 2,
      textBytes = { 0x12, 0xFE, 0x13, 0xFE, 0x14, 0xFF },
    })
    expect(win:getTextLayer().lineHeight).toBe(2)
    expect(win:byteAt(1, 2)).toBe(0x12)
    expect(win:byteAt(1, 3)).toBe(0)
    expect(win:textCellCovered(1, 3)).toBe(false)
    expect(win:byteAt(1, 4)).toBe(0x13)
    expect(win:byteAt(1, 6)).toBe(0x14)
  end)

  it("keeps a blank cell for a byte this font does not define", function()
    local win = frameWithText({
      textBytes = { 0x12, 0x50, 0x13, 0xFF },
    })
    expect(win:byteAt(0, 0)).toBe(0x12)
    expect(win:byteAt(1, 0)).toBe(0x50)
    expect(win:textCellCovered(1, 0)).toBe(true)
    expect(win:byteAt(2, 0)).toBe(0x13)
    expect(win:charAt(0, 0)).toBe("A")
    expect(win:charAt(1, 0)).toBe(nil)
    expect(win:charAt(2, 0)).toBe("B")
  end)

  it("places the pattern table tile for each covered cell", function()
    local digit = { marker = "chr-2631" }
    local blank = { marker = "chr-blank" }
    local pool = { [16] = {} }
    for chrIndex = 128, 191 do
      pool[16][chrIndex] = blank
    end
    pool[16][128 + 0x31] = digit

    local pt = {
      layers = {
        {
          patternTable = {
            ranges = {
              { bank = 16, from = 128, to = 191 },
            },
          },
        },
      },
    }
    local win = frameWithText({
      textBytes = EARTH,
      linkedPatternTableWindowId = "pattern_table_id_cards",
    })
    local app = {
      wm = {
        findWindowById = function(_, id)
          if id == "pattern_table_id_cards" then
            return pt
          end
          return nil
        end,
      },
      appEditState = { tilesPool = pool },
    }
    win:syncTextLayerTiles(app)

    expect(win.layers[1].linkedPatternTableWindowId).toBe("pattern_table_id_cards")
    expect(win:get(0, 0, 2)).toBe(digit)
    expect(win:get(4, 0, 2)).toBe(blank)
    expect(win:get(0, 29, 2)).toBe(nil)

    local textLayer = win:getTextLayer()
    textLayer.linkedPatternTableWindowId = nil
    win.layers[1].linkedPatternTableWindowId = nil
    win.layers[1].patternTable = nil
    win:syncTextLayerTiles(app)
    expect(win:get(0, 0, 2)).toBe(nil)
  end)

  it("draws glyphs from the text layer font when the nametable uses other CHR", function()
    local fontTile = { marker = "font" }
    local sceneTile = { marker = "scene" }
    local fontPt = {
      layers = {
        {
          patternTable = {
            ranges = { { bank = 16, from = 0, to = 255 } },
          },
        },
      },
    }
    local scenePt = {
      layers = {
        {
          patternTable = {
            ranges = { { bank = 17, from = 0, to = 255 } },
          },
        },
      },
    }
    local pool = {
      [16] = { [0x12] = fontTile },
      [17] = { [0x12] = sceneTile },
    }
    local win = frameWithText({
      textBytes = { 0x12, 0xFF },
      linkedPatternTableWindowId = "pattern_table_meteorite",
    })
    win:getTextLayer().linkedPatternTableWindowId = "pattern_table_id_cards"
    local app = {
      wm = {
        findWindowById = function(_, id)
          if id == "pattern_table_id_cards" then
            return fontPt
          end
          if id == "pattern_table_meteorite" then
            return scenePt
          end
          return nil
        end,
      },
      appEditState = { tilesPool = pool },
    }
    win:syncTextLayerTiles(app)
    expect(win:get(0, 0, 2)).toBe(fontTile)
  end)

  it("copies a text edit onto the other frame that shares the ROM address", function()
    local wm = require("controllers.window.window_controller").new()
    local function cutscene(id, title)
      return frameWithText({
        id = id,
        title = title,
        codec = "konami_text_1",
        textX = 16,
        textY = 6,
        lineHeight = 2,
        textRomAddress = 77024,
        textBytes = { 0x04, 0xFF },
      })
    end
    local lana = cutscene("ppu_lana", "Cutscene 1 - Lana")
    local bella = cutscene("ppu_bella", "Cutscene 1 - Bella")
    wm:add(lana)
    wm:add(bella)

    local ok, err = lana:setTextLines({ "DE" })
    expect(err).toBe(nil)
    expect(ok).toBe(true)
    expect(bella:getTextLines()[1]).toBe("DE")
    expect(bella:byteAt(16, 6)).toBe(0x15)
    expect(bella:charAt(16, 6)).toBe("D")
    expect(bella:getTextLayer().textBytes).toEqual(lana:getTextLayer().textBytes)
  end)

  it("lays konami_text_1 at the cutscene origin and wraps on $F0", function()
    local win = frameWithText({
      codec = "konami_text_1",
      textX = 15,
      textY = 6,
      lineHeight = 2,
      textBytes = { 0x04, 0x05, 0xF0, 0x00, 0xF0, 0x00, 0x07, 0xFF },
    })
    local textLayer = win:getTextLayer()
    expect(textLayer.codec).toBe("konami_text_1")
    expect(win:byteAt(15, 6)).toBe(0x04)
    expect(win:byteAt(16, 6)).toBe(0x05)
    expect(win:byteAt(17, 6)).toBe(0x00)
    expect(win:textCellCovered(17, 6)).toBe(true)
    expect(win:charAt(15, 6)).toBe("D")
    expect(win:charAt(17, 6)).toBe(nil)
    expect(win:textCellCovered(15, 8)).toBe(true)
    expect(win:byteAt(15, 8)).toBe(0x00)
    expect(win:byteAt(15, 10)).toBe(0x07)
    expect(win:charAt(15, 10)).toBe("G")
    local lines = win:getTextLines()
    expect(lines[1]).toBe("DE")
    expect(lines[2]).toBe("")
    expect(lines[3]).toBe("G")

    local ok, err = win:setTextLines({ "HI", "", "THERE" })
    expect(err).toBe(nil)
    expect(ok).toBe(true)
    expect(textLayer.textBytes).toEqual({
      0x19, 0x1A, 0xF0, 0x00, 0xF0, 0x00, 0x25, 0x19, 0x16, 0x23, 0x16, 0xFF,
    })
    expect(win:charAt(15, 6)).toBe("H")
    expect(win:byteAt(15, 10)).toBe(0x25)
  end)

  it("starts at the pivot and seeks to row 18 column 12 without covering the pivot", function()
    local win = frameWithText({
      codec = "konami_text_1",
      textX = 13,
      textY = 3,
      lineHeight = 1,
      textBytes = { 0xFE, 0x4C, 0x22, 0x04, 0xF0, 0x00, 0x05, 0xFF },
    })
    expect(win:textCellCovered(13, 3)).toBe(false)
    expect(win:byteAt(12, 18)).toBe(0x04)
    expect(win:charAt(12, 18)).toBe("D")
    expect(win:byteAt(12, 19)).toBe(0x05)
    expect(win:charAt(12, 19)).toBe("E")
    expect(win:getTextLines()).toEqual({ "D", "E" })

    local ok, err = win:setTextLines({ "HI", "YO" })
    expect(err).toBe(nil)
    expect(ok).toBe(true)
    expect(win:getTextLayer().textBytes).toEqual({
      0xFE, 0x4C, 0x22, 0x19, 0x1A, 0xF0, 0x00, 0x2A, 0x20, 0xFF,
    })
    expect(win:textCellCovered(13, 3)).toBe(false)
    expect(win:charAt(12, 18)).toBe("H")
    expect(win:charAt(12, 19)).toBe("Y")
  end)

  it("ignores a stream that is not konami_text_0", function()
    local win = frameWithText({
      codec = "some_other_text",
      textBytes = EARTH,
    })
    local textLayer = win:getTextLayer()
    expect(textLayer.codec).toBe("konami_text_0")
    expect(#textLayer.textBytes).toBe(0)
    expect(win:charAt(0, 0)).toBe(nil)
  end)

  it("saves the bytes on the frame and restores the same characters", function()
    local wm = require("controllers.window.window_controller").new()
    local win = frameWithText({
      id = "ppu_meteor",
      title = "PPU: Meteorite",
      textBytes = EARTH,
      linkedPatternTableWindowId = "pattern_table_id_cards",
    })
    local textLayer = win:getTextLayer()
    textLayer.textMaxBytes = 90
    textLayer.textRomAddress = 0x012B80
    textLayer.relocateTo = 0x013026
    textLayer.linkedPatternTableWindowId = "pattern_table_id_cards"
    wm:add(win)

    local snapshot = LayoutIO.snapshotLayout(wm, nil, 1)
    local entry = snapshot.windows[1]
    expect(entry.kind).toBe("ppu_frame")
    local savedText = nil
    for _, layer in ipairs(entry.layers) do
      if layer.kind == "text" then
        savedText = layer
      end
    end
    expect(savedText).toBeTruthy()
    expect(savedText.codec).toBe("konami_text_0")
    expect(savedText.textX).toBe(0)
    expect(savedText.textY).toBe(0)
    expect(savedText.lineHeight).toBe(1)
    expect(savedText.textMaxBytes).toBe(90)
    expect(savedText.textRomAddress).toBe(0x012B80)
    expect(savedText.relocateTo).toBe(0x013026)
    expect(savedText.linkedPatternTableWindowId).toBe("pattern_table_id_cards")
    expect(savedText.textBytes.kind).toBe("byte_blob")

    local built = Builder.buildWindowsFromLayout(snapshot, {
      wm = require("controllers.window.window_controller").new(),
      tilesPool = {},
      ensureTiles = function() end,
      romRaw = "",
    })
    local restored = built.windowsById.ppu_meteor
    expect(restored).toBeTruthy()
    expect(restored.kind).toBe("ppu_frame")
    expect(restored:charAt(0, 0)).toBe("2")
    expect(restored:charAt(13, 2)).toBe("G")
    expect(restored:charAt(14, 2)).toBe("A")
    expect(restored:charAt(15, 2)).toBe("L")
    expect(restored:charAt(16, 2)).toBe("U")
    expect(restored:charAt(17, 2)).toBe("G")
    expect(restored:charAt(18, 2)).toBe("A")
    expect(restored:getTextLayer().textRomAddress).toBe(0x012B80)
    expect(restored:getTextLayer().relocateTo).toBe(0x013026)
    expect(restored:getTextLayer().linkedPatternTableWindowId).toBe("pattern_table_id_cards")
  end)

  it("loads a text layer stored on the PPU frame", function()
    local built = Builder.buildWindowsFromLayout({
      windows = {
        {
          id = "ppu_meteor",
          kind = "ppu_frame",
          title = "PPU: Meteorite scene",
          x = 0,
          y = 0,
          zoom = 1,
          layers = {
            {
              kind = "tile",
              nametableStartAddr = 0x1000,
              nametableEndAddr = 0x1100,
              linkedPatternTableWindowId = "pattern_table_meteorite",
            },
            {
              kind = "text",
              name = "Text: Meteorite",
              codec = "konami_text_0",
              textBytes = { 0x12, 0xFF },
              textX = 4,
              textY = 15,
              lineHeight = 2,
              textMaxBytes = 150,
              textRomAddress = 76672,
              relocateTo = 0x013026,
              linkedPatternTableWindowId = "pattern_table_id_cards",
            },
          },
        },
      },
    }, {
      wm = require("controllers.window.window_controller").new(),
      tilesPool = {},
      ensureTiles = function() end,
      romRaw = "",
    })
    local restored = built.windowsById.ppu_meteor
    expect(restored:getTextLayer().codec).toBe("konami_text_0")
    expect(restored:getTextLayer().name).toBe("Text: Meteorite")
    expect(restored:byteAt(4, 15)).toBe(0x12)
    expect(restored:charAt(4, 15)).toBe("A")
    expect(restored:getTextLayer().lineHeight).toBe(2)
    expect(restored:getTextLayer().textMaxBytes).toBe(150)
    expect(restored:getTextLayer().textRomAddress).toBe(76672)
    expect(restored:getTextLayer().relocateTo).toBe(0x013026)
    expect(restored:getTextLayer().linkedPatternTableWindowId).toBe("pattern_table_id_cards")
    expect(restored.layers[1].linkedPatternTableWindowId).toBe("pattern_table_meteorite")
  end)

  it("leaves a separate text window unloaded", function()
    local built = Builder.buildWindowsFromLayout({
      windows = {
        {
          id = "ppu_meteor",
          kind = "ppu_frame",
          title = "PPU: Meteorite scene",
          x = 0,
          y = 0,
          zoom = 1,
          layers = {
            {
              kind = "tile",
              nametableStartAddr = 0x1000,
              nametableEndAddr = 0x1100,
            },
          },
        },
        {
          id = "text_meteor",
          kind = "text_editor",
          title = "Text: Meteorite",
          textBytes = { 0x12, 0xFF },
          textX = 4,
          textY = 15,
        },
      },
    }, {
      wm = require("controllers.window.window_controller").new(),
      tilesPool = {},
      ensureTiles = function() end,
      romRaw = "",
    })
    expect(built.windowsById.text_meteor).toBeNil()
    expect(built.windowsById.ppu_meteor:getTextLayer()).toBeNil()
  end)

  it("shows an edit button that opens the line editor", function()
    local win = frameWithText({ textBytes = { 0xFF } })
    local opened
    local toolbar = PPUFrameToolbar.new(win, {
      app = {
        showTextEditorLinesModal = function(_, target)
          opened = target
        end,
      },
    }, {})
    expect(toolbar.editTextButton.hidden).toBe(false)
    toolbar.editTextButton.action()
    expect(opened).toBe(win)

    local bare = Factory.createPPUFrameWindow({
      title = "PPU",
      x = 8,
      y = 36,
      zoom = 1,
      layers = {
        {
          kind = "tile",
          nametableStartAddr = 0x1000,
          nametableEndAddr = 0x1100,
        },
      },
    }, {}, function() end, "")
    local bareToolbar = PPUFrameToolbar.new(bare, { app = {} }, {})
    expect(bareToolbar.editTextButton.hidden).toBe(true)
  end)

  it("draws every text layer and edits the active one without switching layers", function()
    local fontTile = { marker = "font" }
    local otherTile = { marker = "other" }
    local fontPt = {
      layers = {
        {
          patternTable = {
            ranges = { { bank = 16, from = 0, to = 255 } },
          },
        },
      },
    }
    local win = Factory.createPPUFrameWindow({
      id = "ppu_two_texts",
      title = "Two texts",
      x = 8,
      y = 36,
      zoom = 1,
      layers = {
        {
          kind = "tile",
          name = "Layer 1",
          codec = "konami",
          nametableStartAddr = 0x1000,
          nametableEndAddr = 0x1100,
        },
        {
          kind = "text",
          name = "Text: Cutscene 1",
          codec = "konami_text_1",
          textX = 0,
          textY = 0,
          textBytes = { 0x12, 0xFF },
          textRomAddress = 1,
          linkedPatternTableWindowId = "pattern_table_cutscene_nametable",
        },
        {
          kind = "text",
          name = "Text: Cutscene 2",
          codec = "konami_text_1",
          textX = 2,
          textY = 0,
          textBytes = { 0x13, 0xFF },
          textRomAddress = 2,
          linkedPatternTableWindowId = "pattern_table_cutscene_nametable",
        },
        {
          kind = "sprite",
          name = "Sprites",
          items = {},
        },
      },
    }, {}, function() end, "")
    local app = {
      wm = {
        findWindowById = function()
          return fontPt
        end,
      },
      appEditState = {
        tilesPool = {
          [16] = { [0x12] = fontTile, [0x13] = otherTile },
        },
      },
    }
    win:syncTextLayerTiles(app)
    expect(win:get(0, 0, 2)).toBe(fontTile)
    expect(win:get(2, 0, 3)).toBe(otherTile)

    win.activeLayer = 4
    local toolbar = PPUFrameToolbar.new(win, {
      app = {
        showTextEditorLinesModal = function() end,
      },
    }, {})
    toolbar.editTextButton.action()
    expect(win:getActiveLayerIndex()).toBe(4)

    win:setActiveLayerIndex(3)
    expect(win:getTextLines()).toEqual({ "B" })
    expect(win:setTextLines({ "C" })).toBe(true)
    expect(win:getActiveLayerIndex()).toBe(3)
    expect(win.layers[2].textBytes[1]).toBe(0x12)
    expect(win.layers[3].textBytes[1]).toBe(0x14)
  end)

  it("edits the number of lines stored on the text layer", function()
    local win = frameWithText({
      codec = "konami_text_1",
      textX = 0,
      textY = 0,
      textBytes = { 0x12, 0xFF },
    })
    local layer = win:getTextLayer()
    layer.textLineCount = 5
    expect(win:getTextLines()).toEqual({ "A", "", "", "", "" })

    local Modal = require("ui.modals.text_editor_lines_modal")
    local modal = Modal.new()
    modal:show({ window = win })
    expect(#modal.fields).toBe(5)
    expect(modal.fields[1]:getText()).toBe("A")
    expect(modal.fields[5]:getText()).toBe("")
    modal.fields[2]:setText("B")
    expect(modal:applyPreview()).toBe(true)
    expect(win:getTextLines()).toEqual({ "A", "B", "", "", "" })
    expect(layer.textBytes).toEqual({
      0x12, 0xF0, 0x00,
      0x13, 0xF0, 0x00,
      0xF0, 0x00,
      0xF0, 0x00,
      0xFF,
    })

    layer.textLineCount = nil
    expect(win:setTextLines({ "A", "B", "C", "D", "E", "F" })).toBe(true)
    layer.textLineCount = 5
    expect(win:getTextLines()).toEqual({ "A", "B", "C", "D", "E" })
    expect(win:setTextLines({ "A", "B", "C", "D", "Z", "NOPE" })).toBe(true)
    expect(win:getTextLines()).toEqual({ "A", "B", "C", "D", "Z" })

    local built = Builder.buildWindowsFromLayout({
      windows = {
        {
          id = "ppu_lines",
          kind = "ppu_frame",
          title = "Lines",
          x = 0,
          y = 0,
          zoom = 1,
          layers = {
            {
              kind = "tile",
              nametableStartAddr = 0x1000,
              nametableEndAddr = 0x1100,
            },
            {
              kind = "text",
              codec = "konami_text_1",
              textBytes = { 0x12, 0xFF },
              textX = 0,
              textY = 0,
              textLineCount = 5,
            },
          },
        },
      },
    }, {
      wm = require("controllers.window.window_controller").new(),
      tilesPool = {},
      ensureTiles = function() end,
      romRaw = "",
    })
    local restored = built.windowsById.ppu_lines
    expect(restored:getTextLayer().textLineCount).toBe(5)
    expect(restored:getTextLines()).toEqual({ "A", "", "", "", "" })
  end)

  it("updates the tile preview from the line fields", function()
    local Modal = require("ui.modals.text_editor_lines_modal")
    local win = frameWithText({
      textX = 0,
      textY = 0,
      lineHeight = 2,
      textBytes = { 0x01, 0xFE, 0x13, 0xFF },
    })
    local modal = Modal.new()
    local status
    modal:show({
      window = win,
      onStatus = function(message)
        status = message
      end,
    })
    expect(#modal.fields).toBe(2)
    expect(modal.fields[1]:getText()).toBe("A")
    expect(modal.fields[2]:getText()).toBe("B")
    modal:applyPreview()
    expect(win:getTextLayer().textBytes[1]).toBe(0x01)

    modal.fields[1]:setText("AB")
    expect(modal:applyPreview()).toBe(true)
    expect(win:byteAt(0, 0)).toBe(0x12)
    expect(win:byteAt(1, 0)).toBe(0x13)
    expect(win:byteAt(0, 1)).toBe(0)
    expect(win:textCellCovered(0, 1)).toBe(false)
    expect(win:byteAt(0, 2)).toBe(0x13)

    modal.fields[2]:setText("4")
    expect(modal:applyPreview()).toBe(false)
    expect(win:byteAt(0, 2)).toBe(0x13)
    expect(status).toBe('no tile for character "4"')

    modal.fields[2]:setText("B")
    modal:handleKey("return")
    expect(#modal.fields).toBe(2)
    expect(modal:applyPreview()).toBe(true)
    expect(win:byteAt(0, 2)).toBe(0x13)

    win:getTextLayer().textMaxBytes = 5
    modal.fields[1]:setText("ABC")
    expect(modal:applyPreview()).toBe(false)
    expect(status).toBe("text is 6 bytes; this screen allows 5")
    expect(win:getTextLayer().textBytes[1]).toBe(0x12)
    expect(#win:getTextLayer().textBytes).toBe(5)

    modal.fields[1]:setText("A")
    expect(modal:applyPreview()).toBe(true)
    expect(#win:getTextLayer().textBytes).toBe(4)
    expect(win:getTextLayer().textBytes[1]).toBe(0x12)
    expect(win:getTextLayer().textBytes[2]).toBe(0xFE)
    expect(win:getTextLayer().textBytes[4]).toBe(0xFF)
  end)

  it("keys 1-4 recolor the nametable attribute under a glyph", function()
    local win = frameWithText({
      textBytes = { 0x12, 0xFF },
    })
    win.nametableAttrBytes = {}
    for i = 1, 64 do
      win.nametableAttrBytes[i] = 0
    end
    local _, textIndex = win:getTextLayer()
    win.activeLayer = textIndex
    win:setSelected(0, 0, textIndex)

    local ctx = {
      getMode = function() return "tile" end,
      app = {},
    }
    expect(Keyboard.handlePaletteNumberAssignment(ctx, "3", win, {})).toBe(true)
    expect(win:nametablePaletteNumberAt(0, 0)).toBe(3)

    win:setSelected(0, 29, textIndex)
    expect(Keyboard.handlePaletteNumberAssignment(ctx, "2", win, {})).toBe(false)
    expect(win:nametablePaletteNumberAt(0, 0)).toBe(3)
  end)
end)
