local Factory = require("controllers.game_art.window_factory_controller")
local Builder = require("controllers.game_art.window_builder_controller")
local LayoutIO = require("controllers.game_art.layout_io_controller")
local Brush = require("controllers.input_support.brush_controller")
local TextEditorToolbar = require("ui.toolbars.text_editor_toolbar")
local TaskbarHelpers = require("ui.taskbar.helpers")

local EARTH = "31 33 32 30 00 01 2C 04 2C 00 00 00 00 00 FE 12 00 1E 2A 24 25 16 23 1A 20 26 24 00 1E 16 25 16 20 23 1A 25 16 00 FE 1D 12 1F 15 24 00 1A 1F 00 25 19 16 00 07 12 1D 26 18 12 00 FE 12 23 14 19 1A 21 16 1D 12 18 20 2C FF"

describe("text_editor_window.lua", function()
  it("lays the Konami stream on a 32x30 nametable", function()
    local win = Factory.createTextEditorWindow({
      id = "text_meteor",
      title = "Text: Meteorite",
      x = 8,
      y = 36,
      zoom = 2,
      textBytes = EARTH,
    })

    expect(win.kind).toBe("text_editor")
    expect(win.codec).toBe("konami_text_0")
    expect(win.readOnly).toBe(true)
    expect(win.cols).toBe(32)
    expect(win.rows).toBe(30)
    expect(win.layers[1].kind).toBe("tile")
    expect(win.textX).toBe(0)
    expect(win.textY).toBe(0)
    expect(win.lineHeight).toBe(1)
    expect(win:byteAt(0, 0)).toBe(0x31)
    expect(win:byteAt(0, 29)).toBe(0)
    expect(win:charAt(0, 0)).toBe("2")
    expect(win:charAt(4, 0)).toBe(nil)
    expect(win:charAt(5, 0)).toBe("A")
    expect(win:charAt(13, 2)).toBe("G")
    expect(win:charAt(18, 2)).toBe("A")
    expect(Brush.paintPixel({ brushSize = 1 }, win, 0, 0, 0, 0, false)).toBe(false)
    expect(TaskbarHelpers.getTaskbarIconKeyForWindow(win)).toBe("text_editor")
  end)

  it("starts the block at textX, textY and returns there on a new line", function()
    local win = Factory.createTextEditorWindow({
      textX = 4,
      textY = 6,
      textBytes = { 0x12, 0x13, 0xFE, 0x14, 0xFF },
    })
    expect(win.textX).toBe(4)
    expect(win.textY).toBe(6)
    expect(win:byteAt(4, 6)).toBe(0x12)
    expect(win:byteAt(5, 6)).toBe(0x13)
    expect(win:byteAt(4, 7)).toBe(0x14)
    expect(win:byteAt(0, 0)).toBe(0)
    expect(win:byteAt(5, 7)).toBe(0)
  end)

  it("steps down lineHeight rows on a new line", function()
    local win = Factory.createTextEditorWindow({
      textX = 1,
      textY = 2,
      lineHeight = 2,
      textBytes = { 0x12, 0xFE, 0x13, 0xFE, 0x14, 0xFF },
    })
    expect(win.lineHeight).toBe(2)
    expect(win:byteAt(1, 2)).toBe(0x12)
    expect(win:byteAt(1, 3)).toBe(0)
    expect(win:byteAt(1, 4)).toBe(0x13)
    expect(win:byteAt(1, 6)).toBe(0x14)
  end)

  it("keeps a blank cell for a byte this font does not define", function()
    local win = Factory.createTextEditorWindow({
      textBytes = { 0x12, 0x50, 0x13, 0xFF },
    })
    expect(win.cols).toBe(32)
    expect(win:byteAt(0, 0)).toBe(0x12)
    expect(win:byteAt(1, 0)).toBe(0x50)
    expect(win:byteAt(2, 0)).toBe(0x13)
    expect(win:charAt(0, 0)).toBe("A")
    expect(win:charAt(1, 0)).toBe(nil)
    expect(win:charAt(2, 0)).toBe("B")
  end)

  it("places the pattern table tile for each nametable cell", function()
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
    local win = Factory.createTextEditorWindow({
      textBytes = EARTH,
      linkedPatternTableWindowId = "pattern_table_id_cards",
    })
    local dirtyMarks = 0
    local prevCtx = rawget(_G, "ctx")
    rawset(_G, "ctx", {
      app = {
        markTileInvalidationIndexDirty = function()
          dirtyMarks = dirtyMarks + 1
        end,
      },
    })
    win:syncTilesFromPatternTable({
      wm = {
        findWindowById = function(_, id)
          if id == "pattern_table_id_cards" then
            return pt
          end
          return nil
        end,
      },
      appEditState = { tilesPool = pool },
    })

    expect(win.layers[1].linkedPatternTableWindowId).toBe("pattern_table_id_cards")
    expect(win:get(0, 0)).toBe(digit)
    expect(win:get(4, 0)).toBe(blank)
    expect(win:get(0, 29)).toBe(blank)
    expect(dirtyMarks).toBe(1)

    win:syncTilesFromPatternTable({
      wm = {
        findWindowById = function(_, id)
          if id == "pattern_table_id_cards" then
            return pt
          end
          return nil
        end,
      },
      appEditState = { tilesPool = pool },
    })
    expect(dirtyMarks).toBe(1)

    win.layers[1].linkedPatternTableWindowId = nil
    win:syncTilesFromPatternTable({
      wm = { findWindowById = function() return pt end },
      appEditState = { tilesPool = pool },
    })
    expect(win:get(0, 0)).toBe(nil)
    expect(dirtyMarks).toBe(2)
    rawset(_G, "ctx", prevCtx)
  end)

  it("ignores a stream that is not konami_text_0", function()
    local win = Factory.createTextEditorWindow({
      codec = "some_other_text",
      textBytes = EARTH,
    })
    expect(win.codec).toBe("konami_text_0")
    expect(#win.textBytes).toBe(0)
    expect(win:charAt(0, 0)).toBe(nil)
  end)

  it("saves the bytes and restores the same characters", function()
    local wm = require("controllers.window.window_controller").new()
    local win = Factory.createTextEditorWindow({
      id = "text_meteor",
      title = "Text: Meteorite",
      x = 8,
      y = 36,
      zoom = 1,
      textBytes = EARTH,
      linkedPatternTableWindowId = "pattern_table_id_cards",
    })
    wm:add(win)
    win.textMaxBytes = 90
    win.textRomAddress = 0x012B80
    win.relocateTo = 0x013026

    local snapshot = LayoutIO.snapshotLayout(wm, nil, 1)
    local entry = snapshot.windows[1]
    expect(entry.kind).toBe("text_editor")
    expect(entry.codec).toBe("konami_text_0")
    expect(entry.cols).toBe(32)
    expect(entry.rows).toBe(30)
    expect(entry.linkedPatternTableWindowId).toBe("pattern_table_id_cards")
    expect(entry.textX).toBe(0)
    expect(entry.textY).toBe(0)
    expect(entry.lineHeight).toBe(1)
    expect(entry.textMaxBytes).toBe(90)
    expect(entry.textRomAddress).toBe(0x012B80)
    expect(entry.relocateTo).toBe(0x013026)
    expect(entry.textBytes.kind).toBe("byte_blob")
    expect(entry.layers).toBe(nil)

    local built = Builder.buildWindowsFromLayout(snapshot, {
      wm = require("controllers.window.window_controller").new(),
      tilesPool = {},
      ensureTiles = function() end,
      romRaw = "",
    })
    local restored = built.windowsById.text_meteor
    expect(restored).toBeTruthy()
    expect(restored.rows).toBe(30)
    expect(restored.cols).toBe(32)
    expect(restored.layers[1].linkedPatternTableWindowId).toBe("pattern_table_id_cards")
    expect(restored.textX).toBe(0)
    expect(restored.textY).toBe(0)
    expect(restored.lineHeight).toBe(1)
    expect(restored.textMaxBytes).toBe(90)
    expect(restored.textRomAddress).toBe(0x012B80)
    expect(restored.relocateTo).toBe(0x013026)
    expect(restored:charAt(0, 0)).toBe("2")
    expect(restored:charAt(13, 2)).toBe("G")
    expect(restored:charAt(14, 2)).toBe("A")
    expect(restored:charAt(15, 2)).toBe("L")
    expect(restored:charAt(16, 2)).toBe("U")
    expect(restored:charAt(17, 2)).toBe("G")
    expect(restored:charAt(18, 2)).toBe("A")
  end)

  it("builds a one-button toolbar that opens the line editor", function()
    local win = Factory.createTextEditorWindow({ textBytes = { 0xFF } })
    local opened
    local toolbar = TextEditorToolbar.new(win, {
      app = {
        showTextEditorLinesModal = function(_, target)
          opened = target
        end,
      },
    }, {})
    expect(#toolbar.buttons).toBe(1)
    expect(toolbar.editButton).toBe(toolbar.buttons[1])
    expect(toolbar:_getToolbarHeight(15) > 0).toBe(true)
    toolbar.buttons[1].action()
    expect(opened).toBe(win)
  end)

  it("updates the tile preview from the line fields", function()
    local Modal = require("ui.modals.text_editor_lines_modal")
    local win = Factory.createTextEditorWindow({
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
    expect(win.textBytes[1]).toBe(0x01)

    modal.fields[1]:setText("AB")
    expect(modal:applyPreview()).toBe(true)
    expect(win:byteAt(0, 0)).toBe(0x12)
    expect(win:byteAt(1, 0)).toBe(0x13)
    expect(win:byteAt(0, 1)).toBe(0)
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

    win.textMaxBytes = 5
    modal.fields[1]:setText("ABC")
    expect(modal:applyPreview()).toBe(false)
    expect(status).toBe("text is 6 bytes; this screen allows 5")
    expect(win.textBytes[1]).toBe(0x12)
    expect(#win.textBytes).toBe(5)

    modal.fields[1]:setText("A")
    expect(modal:applyPreview()).toBe(true)
    expect(#win.textBytes).toBe(4)
    expect(win.textBytes[1]).toBe(0x12)
    expect(win.textBytes[2]).toBe(0xFE)
    expect(win.textBytes[4]).toBe(0xFF)
  end)
end)
