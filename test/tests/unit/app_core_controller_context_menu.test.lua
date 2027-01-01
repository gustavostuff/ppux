local AppCoreController = require("controllers.app.core_controller")
local ChrBankUiHelpers = require("controllers.chr.chr_bank_ui_helpers")
local KeyboardClipboardController = require("controllers.input.keyboard_clipboard_controller")

describe("core_controller.lua - contextual menu helpers", function()
  it("shows the shared new window modal when a ROM is loaded", function()
    local typeTitle = nil
    local typeOptions = nil
    local app = setmetatable({
      hasLoadedROM = function() return true end,
      newWindowTypeModal = {
        show = function(_, title, options)
          typeTitle = title
          typeOptions = options
        end,
      },
      newWindowModal = {
        show = function()
          error("newWindowModal should open only after a window type is chosen")
        end,
      },
    }, AppCoreController)

    local ok = app:showNewWindowModal()

    expect(ok).toBe(true)
    expect(typeTitle).toBe("New Window")
    expect(type(typeOptions)).toBe("table")
    expect(#typeOptions).toBe(10)
    expect(typeOptions[1].text).toBe("Static Art window (tiles)")
    expect(typeOptions[4].text).toBe("Animation window  (sprites)")
    expect(typeOptions[5].text).toBe("Palette window")
    expect(typeOptions[6].text).toBe("ROM Palette window")
    expect(typeOptions[7].text).toBe("PPU Frame window")
    expect(typeOptions[8].text).toBe("OAM animation")
    expect(typeOptions[9].text).toBe("Sketch canvas window")
    expect(typeOptions[10].text).toBe("Pattern table window")
    expect(type(typeOptions[1].callback)).toBe("function")
  end)

  it("shows sketch/pattern-table/ROM-palette new-window options when no ROM is loaded", function()
    local status = nil
    local shownTitle = nil
    local shownOptions = nil
    local app = setmetatable({
      hasLoadedROM = function() return false end,
      setStatus = function(_, text)
        status = text
      end,
      newWindowTypeModal = {
        show = function(_, title, options)
          shownTitle = title
          shownOptions = options
        end,
      },
      newWindowModal = {
        show = function()
        end,
      },
    }, AppCoreController)

    local ok = app:showNewWindowModal()

    expect(ok).toBe(true)
    expect(status).toBe(nil)
    expect(shownTitle).toBe("New Window (no ROM)")
    expect(#shownOptions).toBe(3)
    expect(shownOptions[1].text).toBe("ROM Palette window")
    expect(shownOptions[2].text).toBe("Sketch canvas window")
    expect(shownOptions[3].text).toBe("Pattern table window")
  end)

  it("builds the window header context menu entries in the expected order", function()
    local renameCalls = 0
    local app = setmetatable({
      hideAppContextMenus = function() end,
      showRenameWindowModal = function(_, w)
        renameCalls = renameCalls + 1
        expect(w.title).toBe("My window")
      end,
    }, AppCoreController)
    local win = {
      _closed = false,
      _minimized = false,
      title = "My window",
    }
    local items = app:_buildWindowHeaderContextMenuItems(win)

    expect(#items).toBe(7)
    expect(items[1].text).toBe("Rename")
    expect(items[2].text).toBe("Close")
    expect(items[3].text).toBe("Collapse")
    expect(items[4].text).toBe("Minimize")
    expect(items[5].text).toBe("Minimize others")
    expect(items[6].text).toBe("Minimize other (not linked)")
    expect(items[7].text).toBe("Keep always on top")
    expect(items[1].enabled).toBe(true)
    expect(items[2].enabled).toBe(true)
    expect(items[3].enabled).toBe(true)
    expect(items[4].enabled).toBe(true)
    expect(items[5].enabled).toBe(false)
    expect(items[6].enabled).toBe(false)
    expect(items[7].enabled).toBe(true)

    items[1].callback()
    expect(renameCalls).toBe(1)
  end)

  it("enables Minimize other (not linked) when another unlinked window can be minimized", function()
    local app = setmetatable({
      hideAppContextMenus = function() end,
    }, AppCoreController)
    local winA = { _closed = false, _minimized = false, title = "A", layers = {} }
    local winB = { _closed = false, _minimized = false, title = "B" }
    app.wm = {
      getWindows = function()
        return { winA, winB }
      end,
      collectLinkedMinimizeKeepSet = function(_, anchor)
        return { [anchor] = true }
      end,
    }
    local items = app:_buildWindowHeaderContextMenuItems(winA)
    expect(items[5].text).toBe("Minimize others")
    expect(items[5].enabled).toBe(true)
    expect(items[6].text).toBe("Minimize other (not linked)")
    expect(items[6].enabled).toBe(true)
  end)

  it("enables Minimize others when another window can be minimized", function()
    local app = setmetatable({
      hideAppContextMenus = function() end,
    }, AppCoreController)
    local winA = { _closed = false, _minimized = false, title = "A" }
    local winB = { _closed = false, _minimized = false, title = "B" }
    app.wm = {
      getWindows = function()
        return { winA, winB }
      end,
    }
    local items = app:_buildWindowHeaderContextMenuItems(winA)
    expect(items[5].text).toBe("Minimize others")
    expect(items[5].enabled).toBe(true)
  end)

  it("disables Minimize other (not linked) when only unlinked windows are minimized", function()
    local WM = require("controllers.window.window_controller")
    local wm = WM.new()
    local palette = { kind = "rom_palette", _id = "pal1", title = "Palette", _closed = false, _minimized = false }
    local winA = {
      _closed = false,
      _minimized = false,
      title = "A",
      layers = {
        { kind = "tile", paletteData = { winId = "pal1" } },
      },
    }
    local winB = { _closed = false, _minimized = true, title = "B" }
    wm:add(palette)
    wm:add(winA)
    wm:add(winB)

    local app = setmetatable({}, AppCoreController)
    app.wm = wm
    local items = app:_buildWindowHeaderContextMenuItems(winA)
    expect(items[6].enabled).toBe(false)
  end)

  it("labels always-on-top menu item when window is already pinned", function()
    local app = setmetatable({}, AppCoreController)
    local win = {
      _closed = false,
      _minimized = false,
      _alwaysOnTop = true,
      title = "Pinned",
    }
    local items = app:_buildWindowHeaderContextMenuItems(win)
    expect(items[7].text).toBe("Don't keep always on top")
  end)

  it("disables Rename in header menu when window title is locked", function()
    local app = setmetatable({}, AppCoreController)
    local win = {
      _closed = false,
      _minimized = false,
      titleLocked = true,
      title = "Bank 1/2",
    }
    local items = app:_buildWindowHeaderContextMenuItems(win)
    expect(items[1].text).toBe("Rename")
    expect(items[1].enabled).toBe(false)
  end)

  it("does not open rename modal for title-locked windows", function()
    local modalShown = 0
    local app = setmetatable({
      renameWindowModal = {
        show = function()
          modalShown = modalShown + 1
        end,
      },
    }, AppCoreController)
    local win = { titleLocked = true, title = "Bank 1/1" }
    expect(app:showRenameWindowModal(win)).toBe(false)
    expect(modalShown).toBe(0)
  end)

  it("builds taskbar minimized header menu with Maximize replacing Minimize", function()
    local app = setmetatable({}, AppCoreController)
    local win = { kind = "static_art", title = "T", _minimized = true, _closed = false }
    local items = app:_buildWindowHeaderContextMenuItems(win, { forMinimizedTaskbarButton = true })
    expect(#items).toBe(7)
    expect(items[3].text).toBe("Collapse")
    expect(items[3].enabled).toBe(false)
    expect(items[4].text).toBe("Maximize")
    expect(items[4].enabled).toBe(true)
    expect(items[5].text).toBe("Minimize others")
    expect(items[6].text).toBe("Minimize other (not linked)")
    expect(items[7].text).toBe("Keep always on top")
  end)

  it("builds the grouped taskbar context menu and runs it on that group only", function()
    local calls = {}
    local windows = {
      { title = "Alpha" },
      { title = "Zulu" },
    }
    local app = setmetatable({
      wm = {
        maximizeWindows = function(_, list)
          calls[#calls + 1] = { "max", list }
        end,
        minimizeWindows = function(_, list)
          calls[#calls + 1] = { "min", list }
        end,
        swapMinimizedWindows = function(_, list)
          calls[#calls + 1] = { "swap", list }
        end,
      },
      hideAppContextMenus = function() end,
    }, AppCoreController)

    local items = app:_buildKindGroupContextMenuItems(windows)
    expect(#items).toBe(3)
    expect(items[1].text).toBe("Maximize all")
    expect(items[2].text).toBe("Minimize all")
    expect(items[3].text).toBe("Swap minimized and maximized")
    items[1].callback()
    items[2].callback()
    items[3].callback()
    expect(calls[1][1]).toBe("max")
    expect(calls[2][1]).toBe("min")
    expect(calls[3][1]).toBe("swap")
    expect(calls[1][2][1]).toBe(windows[1])
    expect(calls[3][2][2]).toBe(windows[2])
  end)

  it("shows the grouped taskbar context menu only for a group", function()
    local shown = nil
    local app = setmetatable({
      contentPointToCanvasPoint = function(_, x, y)
        return x, y
      end,
      _hideAllContextMenus = function() end,
      kindGroupContextMenu = {
        showAt = function(_, x, y, items)
          shown = { x = x, y = y, items = items }
        end,
        isVisible = function()
          return true
        end,
      },
      wm = {},
      hideAppContextMenus = function() end,
    }, AppCoreController)

    expect(app:showKindGroupContextMenu({ { title = "Only" } }, 4, 5)).toBe(false)
    expect(shown).toBeNil()
    expect(app:showKindGroupContextMenu({ { title = "A" }, { title = "B" } }, 4, 5)).toBe(true)
    expect(shown.x).toBe(4)
    expect(shown.y).toBe(5)
    expect(shown.items[1].text).toBe("Maximize all")
    expect(shown.items[3].text).toBe("Swap minimized and maximized")
  end)

  it("builds the empty-space context menu entries in the expected order", function()
    local app = setmetatable({
      hasLoadedROM = function() return true end,
      wm = {
        getWindows = function()
          return {
            { title = "A" },
          }
        end,
      },
    }, AppCoreController)

    local items = app:_buildEmptySpaceContextMenuItems()

    expect(#items).toBe(7)
    expect(items[1].text).toBe("New Window")
    expect(items[2].text).toBe("Expand all")
    expect(items[3].text).toBe("Collapse all")
    expect(items[4].text).toBe("Sort by title")
    expect(items[5].text).toBe("Sort by kind")
    expect(items[6].text).toBe("Minimize all")
    expect(items[7].text).toBe("Maximize all")
    for i = 1, 7 do
      expect(items[i].enabled).toBe(true)
      expect(items[i].icon).toBeTruthy()
    end
  end)

  it("shows empty-space menu without a ROM with only New Window enabled", function()
    local shownItems = nil
    local app = setmetatable({
      hasLoadedROM = function() return false end,
      wm = {
        getWindows = function()
          return {}
        end,
      },
      contentPointToCanvasPoint = function(_, x, y)
        return x, y
      end,
      _hideAllContextMenus = function() end,
      emptySpaceContextMenu = {
        showAt = function(_, _x, _y, items)
          shownItems = items
        end,
        isVisible = function()
          return true
        end,
      },
    }, AppCoreController)

    expect(app:showEmptySpaceContextMenu(10, 20)).toBe(true)
    expect(shownItems).toBeTruthy()
    expect(shownItems[1].text).toBe("New Window")
    expect(shownItems[1].enabled).toBe(true)
    local enabledCount = 0
    for _, item in ipairs(shownItems) do
      if item.enabled ~= false then
        enabledCount = enabledCount + 1
      end
    end
    expect(enabledCount).toBe(1)
  end)

  it("enables window management empty-space items when at least one window exists without a ROM", function()
    local app = setmetatable({
      hasLoadedROM = function() return false end,
      wm = {
        getWindows = function()
          return {
            { title = "Sketch", _closed = false },
          }
        end,
      },
    }, AppCoreController)

    local items = app:_buildEmptySpaceContextMenuItems()
    expect(#items).toBe(7)
    for i = 1, 7 do
      expect(items[i].enabled).toBe(true)
    end
  end)

  it("builds OAM empty-space sprite context menu with add action", function()
    local addCalls = 0
    local app = setmetatable({
      showPpuFrameAddSpriteModal = function(_, win)
        addCalls = addCalls + 1
        expect(win.kind).toBe("oam_animation")
        return true
      end,
    }, AppCoreController)

    -- A previous copy must not add the in-app Paste row. OAM image paste is Ctrl+V / the toolbar.
    KeyboardClipboardController.reset()
    local tileLayer = {
      kind = "tile",
      items = { [1] = { id = 77 } },
      multiTileSelection = { [1] = true },
    }
    KeyboardClipboardController.performClipboardAction({
      app = {},
      setStatus = function() end,
    }, {
      kind = "static_art",
      cols = 1,
      rows = 1,
      layers = { tileLayer },
      getActiveLayerIndex = function() return 1 end,
      getSelected = function() return 0, 0, 1 end,
      get = function() return { id = 77 } end,
    }, "copy")
    expect(KeyboardClipboardController.hasClipboardData()).toBe(true)

    local context = app:_buildOamSpriteEmptySpaceContext({
      kind = "oam_animation",
      layers = {
        { kind = "sprite", items = {} },
      },
    }, 1)

    local items = app:_buildOamSpriteEmptySpaceContextMenuItems(context)
    expect(#items).toBe(2)
    expect(items[1].text).toBe("Add new sprite")
    expect(items[1].enabled).toBe(true)
    expect(items[2].text).toBe("Generate sprite sheet")
    expect(items[2].enabled).toBe(true)
    KeyboardClipboardController.reset()

    local ok = items[1].callback()
    expect(ok).toBe(true)
    expect(addCalls).toBe(1)
  end)

  it("copies a sprite sheet from OAM and non-OAM sprite context menus", function()
    local toasts = {}
    local app = setmetatable({
      hideAppContextMenus = function() end,
      showToast = function(_, kind, text)
        toasts[#toasts + 1] = kind .. ":" .. text
      end,
    }, AppCoreController)
    local SpriteSheet = require("controllers.sprite.sprite_sheet_controller")
    local original = SpriteSheet.copyWindowSpriteSheet
    local copiedKind = nil
    SpriteSheet.copyWindowSpriteSheet = function(win)
      copiedKind = win.kind
      return true
    end

    local function findItem(items, text)
      for _, item in ipairs(items or {}) do
        if item.text == text then
          return item
        end
      end
      return nil
    end

    local staticWin = {
      kind = "static_art",
      layers = {
        { kind = "sprite", items = {} },
      },
    }
    local staticItems = app:_buildOamSpriteEmptySpaceContextMenuItems(
      app:_buildOamSpriteEmptySpaceContext(staticWin, 1)
    )
    local staticSheet = findItem(staticItems, "Generate sprite sheet")
    expect(staticSheet).toBeTruthy()
    staticSheet.callback()
    expect(copiedKind).toBe("static_art")

    local spriteHit = app:_buildSelectInChrContextMenuItems({
      win = staticWin,
      layerIndex = 1,
      layer = staticWin.layers[1],
      itemIndex = 1,
      item = { tile = 1 },
      tileIndex = 1,
    })
    expect(findItem(spriteHit, "Generate sprite sheet")).toBeTruthy()

    local tileItems = app:_buildSelectInChrContextMenuItems({
      win = { kind = "static_art", layers = {} },
      layerIndex = 1,
      layer = { kind = "tile" },
      col = 0,
      row = 0,
      item = { index = 1 },
      tileIndex = 1,
    })
    expect(findItem(tileItems, "Generate sprite sheet")).toBeNil()

    SpriteSheet.copyWindowSpriteSheet = original
    expect(toasts[1]).toBe("info:Spritesheet copied to clipboard")
  end)

  it("adds Remove selected sprites to OAM empty-space menu when sprites are selected", function()
    local app = setmetatable({
      showPpuFrameAddSpriteModal = function()
        return true
      end,
      undoRedo = {
        addRemovalEvent = function() end,
      },
      setStatus = function() end,
    }, AppCoreController)

    local layer = {
      kind = "sprite",
      items = {
        { bank = 0, tile = 1 },
      },
      selectedSpriteIndex = 1,
    }
    local context = app:_buildOamSpriteEmptySpaceContext({
      kind = "oam_animation",
      layers = { layer },
    }, 1)

    local items = app:_buildOamSpriteEmptySpaceContextMenuItems(context)
    expect(#items).toBeGreaterThanOrEqual(2)
    expect(items[1].text).toBe("Add new sprite")
    expect(items[2].text).toBe("Remove selected sprites")
    expect(items[2].enabled).toBe(true)
    items[2].callback()
    expect(layer.items[1].removed).toBe(true)
  end)

  it("empty-space Revert all resets every OAM sprite on the layer, not only the selection", function()
    local status = nil
    local rom = string.rep("\0", 0x210)
    rom = rom:sub(1, 0x200) .. string.char(11, 7, 0x00, 22) .. rom:sub(0x205)
    rom = rom:sub(1, 0x204) .. string.char(33, 8, 0x00, 44) .. rom:sub(0x209)

    local app = setmetatable({
      appEditState = {
        romRaw = rom,
        tilesPool = {
          [1] = {
            [7] = { _bankIndex = 1, index = 7, pixels = {} },
            [8] = { _bankIndex = 1, index = 8, pixels = {} },
          },
        },
      },
      undoRedo = {
        addDragEvent = function() end,
      },
      markUnsaved = function() end,
      setStatus = function(_, msg)
        status = msg
      end,
      showPpuFrameAddSpriteModal = function()
        return true
      end,
    }, AppCoreController)

    local layer = {
      kind = "sprite",
      -- Selection is the unmoved sprite; moved peer must still revert from empty-space.
      selectedSpriteIndex = 1,
      items = {
        {
          startAddr = 0x200,
          baseX = 22,
          baseY = 11,
          worldX = 22,
          worldY = 11,
          x = 22,
          y = 11,
          dx = 0,
          dy = 0,
          hasMoved = false,
          tile = 7,
          bank = 1,
        },
        {
          startAddr = 0x204,
          baseX = 44,
          baseY = 33,
          worldX = 90,
          worldY = 80,
          x = 90,
          y = 80,
          dx = 46,
          dy = 47,
          hasMoved = true,
          tile = 8,
          bank = 1,
        },
      },
    }
    local context = app:_buildOamSpriteEmptySpaceContext({
      kind = "oam_animation",
      layers = { layer },
    }, 1)

    local items = app:_buildOamSpriteEmptySpaceContextMenuItems(context)
    local revertItem
    for _, it in ipairs(items) do
      if it.text == "Revert all" then
        revertItem = it
        break
      end
    end
    expect(revertItem ~= nil).toBe(true)
    revertItem.callback()

    expect(layer.items[2].dx).toBe(0)
    expect(layer.items[2].dy).toBe(0)
    expect(layer.items[2].worldX).toBe(44)
    expect(layer.items[2].worldY).toBe(33)
    expect(status == "Reverted sprite to ROM OAM" or status == "Reverted 2 sprites to ROM OAM").toBe(true)
  end)

  it("puts Edit sprite first on OAM sprite select-in-CHR context menu", function()
    local editCalls = 0
    local app = setmetatable({
      showPpuFrameAddSpriteModal = function(_, targetWin, opts)
        editCalls = editCalls + 1
        expect(targetWin.kind).toBe("oam_animation")
        expect(opts and opts.editSprite).toBeTruthy()
        expect(opts.editSprite.layerIndex).toBe(1)
        expect(opts.editSprite.itemIndex).toBe(2)
        return true
      end,
    }, AppCoreController)

    local win = { kind = "oam_animation", layers = {} }
    local layer = {
      kind = "sprite",
      items = {
        { bank = 1, tile = 0, startAddr = 0x200 },
        { bank = 1, tile = 3, startAddr = 0x204 },
      },
    }
    local context = {
      win = win,
      layerIndex = 1,
      layer = layer,
      itemIndex = 2,
      item = layer.items[2],
      tileIndex = 3,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    expect(items[1].text).toBe("Edit sprite")
    expect(items[1].enabled).toBe(true)
    expect(items[2].text).toBe("Reset position")
    expect(items[2].enabled).toBe(false)
    expect(items[3].text).toBe("Revert all")
    expect(items[3].enabled).toBe(true)
    items[1].callback()
    expect(editCalls).toBe(1)
  end)

  it("toggles OAM sprite background priority from the context menu", function()
    local status = nil
    local app = setmetatable({
      setStatus = function(_, message)
        status = message
      end,
      markUnsaved = function() end,
      undoRedo = { addDragEvent = function() end },
    }, AppCoreController)

    local sprite = { bank = 1, tile = 3, startAddr = 0x204, attr = 0x02, behindBackground = false }
    local layer = {
      kind = "sprite",
      items = {
        { bank = 1, tile = 0, startAddr = 0x200 },
        sprite,
      },
    }
    local win = { kind = "oam_animation", layers = { layer } }
    local context = {
      win = win,
      layerIndex = 1,
      layer = layer,
      itemIndex = 2,
      item = sprite,
      tileIndex = 3,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    expect(items[4].text).toBe("Put behind background")
    items[4].callback()
    expect(sprite.behindBackground).toBe(true)
    expect(sprite._behindBackgroundOverrideSet).toBe(true)
    expect((math.floor(sprite.attr / 32) % 2)).toBe(1)
    expect(status).toBe("Sprite put behind background")

    local again = app:_buildSelectInChrContextMenuItems(context)
    expect(again[4].text).toBe("Put on top of background")
    again[4].callback()
    expect(sprite.behindBackground).toBe(false)
    expect((math.floor(sprite.attr / 32) % 2)).toBe(0)
    expect(status).toBe("Sprite put on top of background")
  end)

  it("shows Override bank index or Remove bank override on OAM sprite menus", function()
    local shown = nil
    local status = nil
    local sprite = { bank = 1, tile = 3, startAddr = 0x204 }
    local layer = {
      kind = "sprite",
      items = {
        { bank = 1, tile = 0, startAddr = 0x200 },
        sprite,
      },
    }
    local win = { kind = "ppu_frame", layers = { layer } }
    local app = setmetatable({
      appEditState = { chrBanksBytes = { "a", "b", "c" } },
      showSpriteBankOverrideModal = function(_, targetWin, layerIndex, itemIndex)
        shown = { win = targetWin, layerIndex = layerIndex, itemIndex = itemIndex }
        return true
      end,
      setStatus = function(_, message)
        status = message
      end,
      _applySpriteBankOverride = function(_, _, _, _, bankOverride)
        sprite.bankOverride = bankOverride
        return 1
      end,
    }, AppCoreController)
    local context = {
      win = win,
      layerIndex = 1,
      layer = layer,
      itemIndex = 2,
      item = sprite,
      tileIndex = 3,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    expect(items[5].text).toBe("Override bank index")
    expect(items[5].enabled).toBe(true)
    items[5].callback()
    expect(shown.win).toBe(win)
    expect(shown.itemIndex).toBe(2)

    sprite.bankOverride = 2
    local marked = app:_buildSelectInChrContextMenuItems(context)
    expect(marked[5].text).toBe("Remove bank override")
    marked[5].callback()
    expect(sprite.bankOverride).toBeNil()
    expect(status).toBe("Removed sprite bank override")
  end)

  it("enables Reset position on OAM select-in-CHR menu when sprite is offset from ROM base", function()
    local undoAdded = false
    local marked = nil
    local app = setmetatable({
      undoRedo = {
        addDragEvent = function(_, ev)
          undoAdded = true
          expect(ev.type).toBe("sprite_drag")
          expect(ev.mode).toBe("move")
        end,
      },
      markUnsaved = function(_, t)
        marked = t
      end,
      setStatus = function() end,
    }, AppCoreController)

    local layer = {
      kind = "sprite",
      selectedSpriteIndex = 1,
      items = {
        {
          bank = 1,
          tile = 0,
          startAddr = 0x200,
          baseX = 10,
          baseY = 20,
          worldX = 50,
          worldY = 60,
          x = 50,
          y = 60,
          dx = 40,
          dy = 40,
          hasMoved = true,
        },
      },
    }
    local win = { kind = "oam_animation", layers = { layer } }
    local context = {
      win = win,
      layerIndex = 1,
      layer = layer,
      itemIndex = 1,
      item = layer.items[1],
      tileIndex = 0,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    local resetItem
    for _, it in ipairs(items) do
      if it.text == "Reset position" then
        resetItem = it
        break
      end
    end
    expect(resetItem ~= nil).toBe(true)
    expect(resetItem.enabled).toBe(true)
    resetItem.callback()
    expect(layer.items[1].worldX).toBe(10)
    expect(layer.items[1].worldY).toBe(20)
    expect(layer.items[1].dx).toBe(0)
    expect(layer.items[1].hasMoved).toBe(false)
    expect(undoAdded).toBe(true)
    expect(marked).toBe("sprite_move")
  end)

  it("enables Reset position when editor base matches world but both disagree with romRaw OAM", function()
    local status = nil
    local rom = string.rep("\0", 0x210)
    -- ROM OAM at 0x200: Y=11, tile=7, attr=0, X=22
    rom = rom:sub(1, 0x200) .. string.char(11, 7, 0x00, 22) .. rom:sub(0x205)

    local app = setmetatable({
      appEditState = { romRaw = rom, tilesPool = {} },
      undoRedo = {
        addDragEvent = function() end,
      },
      markUnsaved = function() end,
      setStatus = function(_, msg)
        status = msg
      end,
    }, AppCoreController)

    local layer = {
      kind = "sprite",
      selectedSpriteIndex = 1,
      items = {
        {
          startAddr = 0x200,
          -- Stale session base/world (desynced from ROM) with dx=0 — old Reset hid itself.
          baseX = 50,
          baseY = 60,
          worldX = 50,
          worldY = 60,
          x = 50,
          y = 60,
          dx = 0,
          dy = 0,
          hasMoved = false,
          tile = 7,
          bank = 1,
        },
      },
    }
    local win = { kind = "oam_animation", layers = { layer } }
    local context = {
      win = win,
      layerIndex = 1,
      layer = layer,
      itemIndex = 1,
      item = layer.items[1],
      tileIndex = 7,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    local resetItem
    for _, it in ipairs(items) do
      if it.text == "Reset position" then
        resetItem = it
        break
      end
    end
    expect(resetItem ~= nil).toBe(true)
    expect(resetItem.enabled).toBe(true)
    resetItem.callback()

    local s = layer.items[1]
    expect(s.baseX).toBe(22)
    expect(s.baseY).toBe(11)
    expect(s.worldX).toBe(22)
    expect(s.worldY).toBe(11)
    expect(s.dx).toBe(0)
    expect(s.dy).toBe(0)
    expect(status).toBe("Reset sprite position")
  end)

  it("Revert all clears OAM sprite editor overlays and rehydrates from romRaw", function()
    local undoEv = nil
    local status = nil
    local rom = string.rep("\0", 0x210)
    -- OAM at 0x200: Y=11, tile=7, attr=0xC2 (pal 3, both mirrors), X=22
    rom = rom:sub(1, 0x200) .. string.char(11, 7, 0xC2, 22) .. rom:sub(0x205)

    local app = setmetatable({
      appEditState = {
        romRaw = rom,
        tilesPool = {
          [1] = {
            [7] = { _bankIndex = 1, index = 7, pixels = {} },
          },
        },
      },
      undoRedo = {
        addDragEvent = function(_, ev)
          undoEv = ev
        end,
      },
      markUnsaved = function() end,
      setStatus = function(_, msg)
        status = msg
      end,
    }, AppCoreController)

    local layer = {
      kind = "sprite",
      mode = "8x8",
      selectedSpriteIndex = 1,
      items = {
        {
          startAddr = 0x200,
          baseX = 10,
          baseY = 20,
          worldX = 50,
          worldY = 60,
          x = 50,
          y = 60,
          dx = 40,
          dy = 40,
          hasMoved = true,
          paletteNumber = 1,
          _paletteNumberOverrideSet = true,
          mirrorX = false,
          mirrorY = false,
          _mirrorXOverrideSet = true,
          _mirrorYOverrideSet = true,
          attr = 0x00,
          tile = 0,
          bank = 1,
        },
      },
    }
    local win = { kind = "ppu_frame", layers = { layer } }
    local context = {
      win = win,
      layerIndex = 1,
      layer = layer,
      itemIndex = 1,
      item = layer.items[1],
      tileIndex = 0,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    local revertItem
    for _, it in ipairs(items) do
      if it.text == "Revert all" then
        revertItem = it
        break
      end
    end
    expect(revertItem ~= nil).toBe(true)
    expect(revertItem.enabled).toBe(true)
    revertItem.callback()

    local s = layer.items[1]
    expect(s.dx).toBe(0)
    expect(s.dy).toBe(0)
    expect(s.hasMoved).toBe(false)
    expect(s.worldX).toBe(22)
    expect(s.worldY).toBe(11)
    expect(s.baseX).toBe(22)
    expect(s.baseY).toBe(11)
    expect(s.paletteNumber).toBe(3)
    expect(s._paletteNumberOverrideSet).toBe(false)
    expect(s.mirrorX).toBe(true)
    expect(s.mirrorY).toBe(true)
    expect(s._mirrorXOverrideSet).toBe(false)
    expect(s._mirrorYOverrideSet).toBe(false)
    expect(s.attr).toBe(0xC2)
    expect(s.tile).toBe(7)
    expect(undoEv).toBeTruthy()
    expect(undoEv.sync.syncVisual).toBe(true)
    expect(status).toBe("Reverted sprite to ROM OAM")
  end)

  it("reverts an OAM animation sprite to the load-time ROM when romRaw is already baked", function()
    local base = string.rep("\0", 0x210)
    -- Base OAM at 0x200: Y=11, tile=7, attr=0, X=22
    base = base:sub(1, 0x200) .. string.char(11, 7, 0x00, 22) .. base:sub(0x205)
    -- Different bytes at the peer address, so a whole-layer rehydrate would move it.
    base = base:sub(1, 0x204) .. string.char(9, 1, 0x00, 9) .. base:sub(0x209)
    local baked = base:sub(1, 0x200) .. string.char(40, 9, 0x40, 30) .. base:sub(0x205)

    local app = setmetatable({
      appEditState = {
        romRaw = baked,
        romOamBaseline = base,
        tilesPool = {
          [1] = {
            [7] = { _bankIndex = 1, index = 7, pixels = {} },
          },
        },
      },
      undoRedo = { addDragEvent = function() end },
      markUnsaved = function() end,
      setStatus = function() end,
    }, AppCoreController)

    local layer = {
      kind = "sprite",
      mode = "8x8",
      items = {
        {
          startAddr = 0x200,
          baseX = 22,
          baseY = 11,
          worldX = 30,
          worldY = 40,
          x = 30,
          y = 40,
          dx = 8,
          dy = 29,
          hasMoved = true,
          tile = 9,
          oamTile = 9,
          attr = 0x40,
          mirrorX = true,
          _mirrorXOverrideSet = true,
          bank = 1,
        },
        {
          startAddr = 0x204,
          baseX = 1,
          baseY = 2,
          worldX = 5,
          worldY = 6,
          x = 5,
          y = 6,
          dx = 4,
          dy = 4,
          hasMoved = true,
          tile = 3,
          bank = 1,
        },
      },
    }
    local win = { kind = "oam_animation", layers = { layer } }
    local context = {
      win = win,
      layerIndex = 1,
      layer = layer,
      itemIndex = 1,
      item = layer.items[1],
      tileIndex = 9,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    local revertItem
    for _, it in ipairs(items) do
      if it.text == "Revert all" then
        revertItem = it
        break
      end
    end
    expect(revertItem ~= nil).toBe(true)
    revertItem.callback()

    local s = layer.items[1]
    expect(s.dx).toBe(0)
    expect(s.dy).toBe(0)
    expect(s.worldX).toBe(22)
    expect(s.worldY).toBe(11)
    expect(s.baseX).toBe(22)
    expect(s.baseY).toBe(11)
    expect(s.tile).toBe(7)
    expect(s.oamTile).toBe(7)
    expect(s.attr).toBe(0)
    expect(s.mirrorX).toBe(false)
    expect(s._mirrorXOverrideSet).toBe(false)

    local peer = layer.items[2]
    expect(peer.dx).toBe(4)
    expect(peer.dy).toBe(4)
    expect(peer.baseX).toBe(1)
    expect(peer.baseY).toBe(2)
    expect(peer.worldX).toBe(5)
    expect(peer.worldY).toBe(6)
    expect(peer.tile).toBe(3)
  end)

  it("puts Edit sprite first on PPU frame sprite select-in-CHR context menu", function()
    local editCalls = 0
    local app = setmetatable({
      showPpuFrameAddSpriteModal = function(_, targetWin, opts)
        editCalls = editCalls + 1
        expect(targetWin.kind).toBe("ppu_frame")
        expect(opts and opts.editSprite).toBeTruthy()
        expect(opts.editSprite.layerIndex).toBe(2)
        expect(opts.editSprite.itemIndex).toBe(1)
        return true
      end,
    }, AppCoreController)

    local win = { kind = "ppu_frame", layers = {} }
    local layer = {
      kind = "sprite",
      items = {
        { bank = 1, tile = 5, startAddr = 0x300 },
      },
    }
    local context = {
      win = win,
      layerIndex = 2,
      layer = layer,
      itemIndex = 1,
      item = layer.items[1],
      tileIndex = 5,
    }

    local items = app:_buildSelectInChrContextMenuItems(context)
    expect(items[1].text).toBe("Edit sprite")
    items[1].callback()
    expect(editCalls).toBe(1)
    expect(items[2].text).toBe("Reset position")
    expect(items[2].enabled).toBe(false)
    expect(items[3].text).toBe("Revert all")
  end)

  it("builds tile-layer empty-space context menu with palette link actions when linked", function()
    local paletteWin = { kind = "rom_palette", _id = 42, title = "P" }
    local app = setmetatable({
      wm = {
        findWindowById = function(_, id)
          if id == 42 then
            return paletteWin
          end
          return nil
        end,
      },
    }, AppCoreController)

    local win = {
      kind = "static_art",
      _id = "w1",
      layers = {
        { kind = "tile", paletteData = { winId = 42 } },
      },
    }
    local context = app:_buildTileLayerEmptySpaceContext(win, 1, 2, 3)
    expect(context).toBeTruthy()
    expect(context.layerIndex).toBe(1)
    local items = app:_buildTileLayerEmptySpaceContextMenuItems(context)
    expect(#items).toBeGreaterThanOrEqual(2)
    expect(items[1].text).toBe("Jump to linked palette")
    expect(items[2].text).toBe("Remove ROM palette link")
  end)

  it("keeps palette link context actions when the linked ROM palette is minimized", function()
    local paletteWin = { kind = "rom_palette", _id = 42, title = "P", _minimized = true }
    local app = setmetatable({
      wm = {
        findWindowById = function(_, id)
          if id == 42 then
            return paletteWin
          end
          return nil
        end,
      },
    }, AppCoreController)

    local win = {
      kind = "oam_animation",
      _id = "w1",
      layers = {
        { kind = "sprite", paletteData = { winId = 42 } },
      },
    }
    local context = {
      win = win,
      layerIndex = 1,
      layer = win.layers[1],
    }
    local items = app:_buildPaletteLinkDestinationContextMenuItems(win)
    expect(#items).toBeGreaterThanOrEqual(3)
    expect(items[1].text).toBe("Link To Palette")
    expect(items[2].text).toBe("Jump to linked palette")
    expect(items[3].text).toBe("Remove ROM palette link")
  end)

  it("un-minimizes linked ROM palette when jumping from context menu", function()
    local paletteWin = { kind = "rom_palette", _id = 42, title = "P", _minimized = true, _closed = false }
    local restored = false
    local app = setmetatable({
      groupedPaletteWindows = false,
      wm = {
        findWindowById = function(_, id)
          if id == 42 then
            return paletteWin
          end
          return nil
        end,
        restoreMinimizedWindow = function(_, win, opts)
          restored = true
          expect(opts and opts.focus).toBe(false)
          win._minimized = false
          return true
        end,
        setFocus = function() end,
      },
    }, AppCoreController)

    local win = {
      kind = "oam_animation",
      _id = "w1",
      layers = {
        { kind = "sprite", paletteData = { winId = 42 } },
      },
    }
    local items = app:_buildPaletteLinkDestinationContextMenuItems(win)
    local jumpItem = nil
    for _, item in ipairs(items) do
      if item.text == "Jump to linked palette" then
        jumpItem = item
        break
      end
    end
    expect(jumpItem).toBeTruthy()
    jumpItem.callback()
    expect(restored).toBe(true)
    expect(paletteWin._minimized).toBe(false)
  end)

  it("adds Paste to PPU/select/CHR context menus only when clipboard paste is allowed", function()
    local oldHasClipboardData = KeyboardClipboardController.hasClipboardData
    local oldGetActionAvailability = KeyboardClipboardController.getActionAvailability
    KeyboardClipboardController.hasClipboardData = function()
      return true
    end
    KeyboardClipboardController.getActionAvailability = function()
      return { allowed = true }
    end

    local pasteCall = nil
    local app = setmetatable({
      performClipboardToolbarAction = function(_, action, win, layerIndex, opts)
        pasteCall = {
          action = action,
          win = win,
          layerIndex = layerIndex,
          opts = opts,
        }
      end,
    }, AppCoreController)

    local win = {
      kind = "chr",
      title = "ROM Banks",
      layers = {
        [1] = { kind = "tile" },
      },
    }
    local context = {
      win = win,
      layerIndex = 1,
      layer = win.layers[1],
      col = 3,
      row = 4,
      item = { _bankIndex = 1, index = 7 },
      tileIndex = 7,
    }

    local ppuItems = app:_buildPpuTileContextMenuItems(context)
    local chrItems = app:_buildChrBankTileContextMenuItems(context)
    local selectItems = app:_buildSelectInChrContextMenuItems(context)

    local function findMenuText(items, text)
      for _, item in ipairs(items or {}) do
        if item.text == text then
          return item
        end
      end
      return nil
    end

    expect(findMenuText(ppuItems, "Swap 2 colors")).toBeTruthy()
    expect(findMenuText(chrItems, "Swap 2 colors")).toBeTruthy()
    expect(findMenuText(selectItems, "Swap 2 colors")).toBeTruthy()

    local function findPaste(items)
      for _, item in ipairs(items or {}) do
        if item.text == "Paste" then
          return item
        end
      end
      return nil
    end

    local ppuPaste = findPaste(ppuItems)
    local chrPaste = findPaste(chrItems)
    local selectPaste = findPaste(selectItems)
    expect(ppuPaste ~= nil).toBe(true)
    expect(chrPaste ~= nil).toBe(true)
    expect(selectPaste ~= nil).toBe(true)

    chrPaste.callback()
    expect(pasteCall.action).toBe("paste")
    expect(pasteCall.win).toBe(win)
    expect(pasteCall.layerIndex).toBe(1)
    expect(pasteCall.opts.anchorCol).toBe(3)
    expect(pasteCall.opts.anchorRow).toBe(4)

    KeyboardClipboardController.hasClipboardData = oldHasClipboardData
    KeyboardClipboardController.getActionAvailability = oldGetActionAvailability
  end)

  it("CHR bank tile menu includes Copy tile bytes (hex) when bank bytes exist", function()
    local bank = {}
    for i = 1, 112 do
      bank[i] = 0
    end
    bank[97] = 0xAB

    local statuses = {}
    local win = {
      kind = "chr",
      layers = {
        [1] = { kind = "tile" },
      },
    }
    local app = setmetatable({
      appEditState = { chrBanksBytes = { bank } },
      performClipboardToolbarAction = function() end,
      setStatus = function(_, t)
        statuses[#statuses + 1] = t
      end,
    }, AppCoreController)

    local context = {
      win = win,
      layerIndex = 1,
      layer = win.layers[1],
      col = 0,
      row = 0,
      item = { _bankIndex = 1, index = 6 },
      sourceBank = 1,
      tileIndex = 6,
    }

    local oldLove = rawget(_G, "love")
    local captured = nil
    rawset(_G, "love", {
      system = {
        setClipboardText = function(t)
          captured = t
        end,
      },
    })

    local chrItems = app:_buildChrBankTileContextMenuItems(context)
    local hexItem
    for _, item in ipairs(chrItems or {}) do
      if item.text == "Copy tile bytes (hex)" then
        hexItem = item
        break
      end
    end
    expect(hexItem ~= nil).toBe(true)
    expect(hexItem.enabled).toBe(true)
    hexItem.callback()

    rawset(_G, "love", oldLove)

    expect(captured).toBe(
      ChrBankUiHelpers.formatTileChrBytesHexSpaceSeparated(bank, 6)
    )
    expect(statuses[#statuses] ~= nil).toBe(true)
  end)

  it("keeps Paste hidden when clipboard is empty", function()
    local oldHasClipboardData = KeyboardClipboardController.hasClipboardData
    local oldGetActionAvailability = KeyboardClipboardController.getActionAvailability
    KeyboardClipboardController.hasClipboardData = function()
      return false
    end
    KeyboardClipboardController.getActionAvailability = function()
      return { allowed = true }
    end

    local app = setmetatable({}, AppCoreController)
    local context = {
      win = {
        kind = "ppu_frame",
        layers = {
          [1] = { kind = "tile" },
        },
      },
      layerIndex = 1,
      layer = { kind = "tile" },
      col = 1,
      row = 2,
      tileIndex = 5,
    }
    local items = app:_buildPpuTileContextMenuItems(context)
    local hasPaste = false
    for _, item in ipairs(items) do
      if item.text == "Paste" then
        hasPaste = true
      end
    end
    expect(hasPaste).toBe(false)

    KeyboardClipboardController.hasClipboardData = oldHasClipboardData
    KeyboardClipboardController.getActionAvailability = oldGetActionAvailability
  end)

  it("resolves clipboard action focus from winBank fallback when WM focus is nil", function()
    local oldGetActionAvailability = KeyboardClipboardController.getActionAvailability
    local capturedFocus = nil
    KeyboardClipboardController.getActionAvailability = function(_, focus, action)
      capturedFocus = focus
      return { allowed = true, action = action }
    end

    local winBank = {
      kind = "chr",
      layers = {
        [1] = { kind = "tile" },
      },
      getActiveLayerIndex = function() return 1 end,
    }
    local app = setmetatable({
      wm = {
        getFocus = function() return nil end,
      },
      winBank = winBank,
      appEditState = {},
    }, AppCoreController)

    local state = app:getClipboardToolbarActionState("paste")
    expect(state.allowed).toBe(true)
    expect(capturedFocus).toBe(winBank)

    KeyboardClipboardController.getActionAvailability = oldGetActionAvailability
  end)

  it("detects PPU range changes when pattern-table ranges are updated", function()
    local didChange = AppCoreController.didPpuFrameRangeSettingsChange
    expect(type(didChange)).toBe("function")

    local beforeState = {
      layerState = {
        nametableStartAddr = 0x2000,
        nametableEndAddr = 0x23BF,
        patternTable = {
          ranges = {
            { bank = 1, page = 1, from = 0, to = 31 },
          },
        },
      },
    }
    local afterState = {
      layerState = {
        nametableStartAddr = 0x2000,
        nametableEndAddr = 0x23BF,
        patternTable = {
          ranges = {
            { bank = 1, page = 1, from = 0, to = 31 },
            { bank = 1, page = 2, from = 64, to = 79 },
          },
        },
      },
    }

    local changed = didChange(beforeState, afterState)
    expect(changed).toBe(true)
  end)

  it("PPU nametable and OAM use pattern-table jump menu; standalone pattern_table keeps CHR jump", function()
    local fullPattern256 = {
      ranges = {
        { bank = 1, page = 1, from = 0, to = 255 },
      },
    }

    local ptWin = {
      kind = "pattern_table",
      _id = "pt_unit",
      _closed = nil,
      cols = 16,
      rows = 16,
      activeLayer = 1,
      layers = {
        { kind = "tile", mode = "8x8", patternTable = fullPattern256 },
      },
      getActiveLayerIndex = function() return 1 end,
    }

    local app = setmetatable({
      wm = {
        getWindows = function()
          return { ptWin }
        end,
      },
    }, AppCoreController)

    local function findNavigateLabel(items)
      for _, it in ipairs(items or {}) do
        if it.menuGroup == "sel_chr_navigate" and type(it.text) == "string" and it.text:find("^[Ss]elect in ") then
          return it.text
        end
      end
      return nil
    end

    local ptTileItems = app:_buildSelectInChrContextMenuItems({
      win = { kind = "pattern_table", layers = {} },
      layerIndex = 1,
      layer = { kind = "tile" },
      col = 1,
      row = 2,
      item = { index = 5, _bankIndex = 1 },
      tileIndex = 5,
    })
    expect(findNavigateLabel(ptTileItems)).toBe("Select in CHR/ROM window")

    local oamItems = app:_buildSelectInChrContextMenuItems({
      win = { kind = "oam_animation", layers = {} },
      layerIndex = 1,
      layer = {
        kind = "sprite",
        linkedPatternTableWindowId = "pt_unit",
        patternTable = fullPattern256,
      },
      itemIndex = 1,
      item = { tile = 9 },
      tileIndex = 40,
    })
    expect(findNavigateLabel(oamItems)).toBe("Select in pattern table window")

    local ppuNtItems = app:_buildPpuTileContextMenuItems({
      win = { kind = "ppu_frame" },
      layer = {
        kind = "tile",
        linkedPatternTableWindowId = "pt_unit",
        patternTable = fullPattern256,
      },
      byteVal = 9,
      tileIndex = 12,
      col = 0,
      row = 0,
    })
    local function findPpuNav(items)
      for _, it in ipairs(items or {}) do
        if it.menuGroup == "ppt_selection" and type(it.text) == "string" and it.text:find("^[Ss]elect in ") then
          return it.text
        end
      end
      return nil
    end
    expect(findPpuNav(ppuNtItems)).toBe("Select in pattern table window")
  end)

  it("shows Select all references on PPU nametable tile menu from nametable byte when tile ref lacks CHR index", function()
    local app = setmetatable({}, AppCoreController)
    local fullPattern256 = {
      ranges = {
        { bank = 1, page = 1, from = 0, to = 255 },
      },
    }
    local win = {
      kind = "ppu_frame",
      cols = 32,
      rows = 30,
      nametableBytes = { [1] = 12 },
      layers = {
        { kind = "tile", patternTable = fullPattern256 },
      },
      getLayer = function(self, i)
        return self.layers[i]
      end,
      get = function()
        return { id = "tile" }
      end,
    }

    local context = app:_buildPpuTileContext(win, 1, 0, 0)
    expect(context).toBeTruthy()
    expect(context.tileIndex).toBe(12)

    local items = app:_buildPpuTileContextMenuItems(context)
    local selectAllRefs = nil
    for _, it in ipairs(items) do
      if it.text == "Select all references" then
        selectAllRefs = it
      end
    end
    expect(selectAllRefs ~= nil).toBe(true)
    expect(selectAllRefs.enabled).toBe(true)
  end)

  it("jumps on-the-fly nametable cells to replacement PT slot instead of underlying NT byte", function()
    local app = setmetatable({
      wm = {
        getWindows = function()
          return {
            {
              _id = "pt_cutscene",
              kind = "pattern_table",
              cols = 16,
              rows = 16,
              layers = {
                {
                  kind = "tile",
                  mode = "8x8",
                  patternTable = {
                    ranges = {
                      { bank = 16, from = 128, to = 191 },
                      { bank = 6, from = 64, to = 255 },
                    },
                  },
                },
              },
            },
          }
        end,
      },
    }, AppCoreController)

    local patternTable = {
      ranges = {
        { bank = 16, from = 128, to = 191 },
        { bank = 6, from = 64, to = 255 },
      },
    }
    local win = {
      kind = "ppu_frame",
      cols = 32,
      rows = 30,
      nametableBytes = {},
      layers = {
        {
          kind = "tile",
          linkedPatternTableWindowId = "pt_cutscene",
          patternTable = patternTable,
          onTheFlyReplacements = {
            { col = 8, row = 8, tileIndex = 160 },
          },
        },
      },
      getLayer = function(self, i)
        return self.layers[i]
      end,
      get = function()
        -- Normal shared PT tile ref after byte-patch + syncNametableVisualCell.
        return { index = 160, _bankIndex = 6 }
      end,
    }
    for i = 1, 32 * 30 do
      win.nametableBytes[i] = 0x05
    end
    -- Simulate applyOnTheFlyReplacements having patched the display byte.
    win.nametableBytes[8 * 32 + 8 + 1] = 160

    local context = app:_buildPpuTileContext(win, 1, 8, 8)
    expect(context).toBeTruthy()
    expect(context.byteVal).toBe(160)
    expect(app:_patternLogicalSlotForJump(context)).toBe(160)
    expect(app:_nametablePatternTableNavigateEnabled(context)).toBe(true)
  end)

  it("un-minimizes linked pattern table when selecting in pattern table window", function()
    local ptWin = {
      kind = "pattern_table",
      _id = "pt_min",
      _minimized = true,
      _closed = false,
      cols = 16,
      rows = 16,
      activeLayer = 1,
      layers = {
        { kind = "tile", mode = "8x8" },
      },
      getActiveLayerIndex = function()
        return 1
      end,
      getLayer = function(self, i)
        return self.layers[i]
      end,
      setSelected = function() end,
    }
    local restored = false
    local broughtFront = false
    local app = setmetatable({
      appEditState = { tilesPool = {}, chrBanksBytes = {} },
      setStatus = function() end,
      wm = {
        getWindows = function()
          return { ptWin }
        end,
        restoreMinimizedWindow = function(_, win, opts)
          restored = true
          expect(win).toBe(ptWin)
          expect(opts and opts.recordUndo).toBe(false)
          win._minimized = false
          return true
        end,
        setFocus = function()
          error("setFocus should not be used while minimized; restore first")
        end,
        bringToFront = function(_, win)
          broughtFront = true
          expect(win).toBe(ptWin)
        end,
      },
    }, AppCoreController)

    app._patternTableJumpNavigateEnabled = function()
      return true
    end
    app._resolveLinkedPatternTableWindow = function()
      return ptWin
    end
    app._patternLogicalSlotForJump = function()
      return 5
    end
    app._gridCellForPatternLogicalIndex = function()
      return 5, 0
    end

    local PatternTableDisplayController = require("controllers.game_art.pattern_table_display_controller")
    local origResolve = PatternTableDisplayController.resolveLinkedPatternTableLayers
    local origPopulate = PatternTableDisplayController.populateTileLayerItemsFromPatternTable
    PatternTableDisplayController.resolveLinkedPatternTableLayers = function() end
    PatternTableDisplayController.populateTileLayerItemsFromPatternTable = function() end

    local ok, err = pcall(function()
      local result = app:_selectInLinkedPatternTableWindow({
        win = { kind = "oam_animation" },
        layer = {
          kind = "sprite",
          linkedPatternTableWindowId = "pt_min",
          patternTable = { ranges = { { bank = 1, from = 0, to = 255 } } },
        },
        item = { tile = 5 },
      })
      expect(result).toBe(true)
      expect(restored).toBe(true)
      expect(ptWin._minimized).toBe(false)
      expect(broughtFront).toBe(true)
    end)

    PatternTableDisplayController.resolveLinkedPatternTableLayers = origResolve
    PatternTableDisplayController.populateTileLayerItemsFromPatternTable = origPopulate
    if not ok then
      error(err)
    end
  end)

  it("un-minimizes the CHR/ROM window when selecting a tile there", function()
    local winBank = {
      kind = "chr",
      _minimized = true,
      _closed = false,
      cols = 16,
      rows = 16,
      layers = { {} },
      getVirtualTileHandle = function(_, col, row)
        if col == 3 and row == 1 then
          return { index = 19 }
        end
        return nil
      end,
      setCurrentBank = function() end,
      setSelected = function() end,
    }
    local restored = false
    local broughtFront = false
    local app = setmetatable({
      setStatus = function() end,
      winBank = winBank,
      wm = {
        restoreMinimizedWindow = function(_, win, opts)
          restored = true
          expect(win).toBe(winBank)
          expect(opts and opts.recordUndo).toBe(false)
          win._minimized = false
          return true
        end,
        setFocus = function()
          error("setFocus should not be used while minimized; restore first")
        end,
        bringToFront = function(_, win)
          broughtFront = true
          expect(win).toBe(winBank)
        end,
      },
    }, AppCoreController)

    local result = app:_selectPpuTileInChrWindow({
      tileIndex = 19,
      sourceBank = 1,
    })
    expect(result).toBe(true)
    expect(restored).toBe(true)
    expect(winBank._minimized).toBe(false)
    expect(broughtFront).toBe(true)
  end)
end)
