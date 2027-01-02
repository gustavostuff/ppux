local AppCoreController = require("controllers.app.core_controller")
local UndoRedoController = require("controllers.input_support.undo_redo_controller")
local Hydration = require("controllers.sprite.hydration_controller")

describe("sprite bank override", function()
  local function identityPatternTable()
    return {
      ranges = {
        { from = 0, to = 255, bank = 1 },
      },
    }
  end

  local function makeApp(layer, tilesPool)
    local undoRedo = UndoRedoController.new(10)
    local app = setmetatable({
      appEditState = {
        romRaw = ("\0"):rep(0x0210),
        tilesPool = tilesPool,
        chrBanksBytes = { "bank1", "bank2", "bank3" },
      },
      undoRedo = undoRedo,
      setStatus = function() end,
      markUnsaved = function() end,
    }, AppCoreController)
    return app, undoRedo
  end

  it("applies a bank override to every selected OAM sprite and rehydrates tile refs", function()
    local bank1 = { id = "b1" }
    local bank2 = { id = "b2" }
    local bank1b = { id = "b1b" }
    local bank2b = { id = "b2b" }
    local tilesPool = {
      [1] = { [4] = bank1, [5] = bank1b },
      [2] = { [4] = bank2, [5] = bank2b },
    }
    local layer = {
      kind = "sprite",
      mode = "8x8",
      patternTable = identityPatternTable(),
      multiSpriteSelection = { [1] = true, [2] = true },
      items = {
        { startAddr = 0x0200, tile = 4 },
        { startAddr = 0x0204, tile = 5 },
      },
    }
    local win = { kind = "ppu_frame", layers = { layer } }
    local app = makeApp(layer, tilesPool)
    app.appEditState.romRaw = ("\0"):rep(0x0200)
      .. string.char(0, 4, 0, 0)
      .. string.char(0, 5, 0, 0)
      .. ("\0"):rep(8)

    Hydration.hydrateSpriteLayer(layer, {
      romRaw = app.appEditState.romRaw,
      tilesPool = tilesPool,
      appEditState = app.appEditState,
    })
    expect(layer.items[1].topRef).toBe(bank1)

    local changed = app:_applySpriteBankOverride(win, 1, 1, 2, 1)
    expect(changed).toBe(2)
    expect(layer.items[1].bankOverride).toBe(2)
    expect(layer.items[2].bankOverride).toBe(2)
    expect(layer.items[1].pageOverride).toBe(1)
    expect(layer.items[1].topRef).toBe(bank2)
    expect(layer.items[2].topRef).toBe(bank2b)
  end)

  it("loads sprites from CHR 256 when the override page is Two", function()
    local pageTwo = { id = "b2p2" }
    local tilesPool = {
      [1] = { [4] = { id = "b1" } },
      [2] = { [4] = { id = "b2p1" }, [260] = pageTwo },
    }
    local layer = {
      kind = "sprite",
      mode = "8x8",
      patternTable = identityPatternTable(),
      items = {
        { startAddr = 0x0200, tile = 4 },
      },
    }
    local win = { kind = "ppu_frame", layers = { layer } }
    local app = makeApp(layer, tilesPool)
    app.appEditState.romRaw = ("\0"):rep(0x0200) .. string.char(0, 4, 0, 0) .. ("\0"):rep(12)

    local changed = app:_applySpriteBankOverride(win, 1, 1, 2, 2)
    expect(changed).toBe(1)
    expect(layer.items[1].pageOverride).toBe(2)
    expect(layer.items[1].topRef).toBe(pageTwo)
  end)

  it("undoes and redoes sprite bank overrides", function()
    local tilesPool = {
      [1] = { [0] = { id = "b1" } },
      [2] = { [0] = { id = "b2" } },
    }
    local layer = {
      kind = "sprite",
      mode = "8x8",
      patternTable = identityPatternTable(),
      items = {
        { startAddr = 0x0200, tile = 0 },
      },
    }
    local win = { kind = "oam_animation", layers = { layer } }
    local app, undoRedo = makeApp(layer, tilesPool)

    app:_applySpriteBankOverride(win, 1, 1, 2, 1)
    expect(layer.items[1].bankOverride).toBe(2)
    expect(layer.items[1].pageOverride).toBe(1)
    expect(layer.items[1].topRef.id).toBe("b2")

    expect(undoRedo:undo(app)).toBe(true)
    expect(layer.items[1].bankOverride).toBeNil()
    expect(layer.items[1].pageOverride).toBeNil()
    expect(layer.items[1].topRef.id).toBe("b1")

    expect(undoRedo:redo(app)).toBe(true)
    expect(layer.items[1].bankOverride).toBe(2)
    expect(layer.items[1].pageOverride).toBe(1)
    expect(layer.items[1].topRef.id).toBe("b2")
  end)

  it("previews bank and page on the OAM sprites and restores them on cancel", function()
    local bank1 = { id = "b1" }
    local bank2Page1 = { id = "b2p1" }
    local bank2Page2 = { id = "b2p2" }
    local tilesPool = {
      [1] = { [4] = bank1 },
      [2] = { [4] = bank2Page1, [260] = bank2Page2 },
    }
    local sprite = { startAddr = 0x0200, tile = 4 }
    local layer = {
      kind = "sprite",
      mode = "8x8",
      patternTable = identityPatternTable(),
      items = { sprite },
    }
    local win = { kind = "ppu_frame", layers = { layer } }
    local app = makeApp(layer, tilesPool)
    app.appEditState.romRaw = ("\0"):rep(0x0200) .. string.char(0, 4, 0, 0) .. ("\0"):rep(12)
    app.spriteBankOverrideModal = require("ui.modals.sprite_bank_override_modal").new()

    Hydration.hydrateSpriteLayer(layer, {
      romRaw = app.appEditState.romRaw,
      tilesPool = tilesPool,
      appEditState = app.appEditState,
    })
    expect(sprite.topRef).toBe(bank1)

    expect(app:showSpriteBankOverrideModal(win, 1, 1)).toBe(true)
    expect(sprite.topRef).toBe(bank1)
    expect(sprite.bankOverride).toBeNil()

    app.spriteBankOverrideModal.bankSpinner:setValue(1)
    expect(sprite.topRef).toBe(bank2Page1)
    expect(sprite.bankOverride).toBeNil()

    app.spriteBankOverrideModal:togglePage()
    expect(sprite.topRef).toBe(bank2Page2)
    expect(sprite._bankOverridePreview).toBe(2)
    expect(sprite._pageOverridePreview).toBe(2)

    app.spriteBankOverrideModal:handleKey("escape")
    expect(sprite.topRef).toBe(bank1)
    expect(sprite._bankOverridePreview).toBeNil()
    expect(sprite.bankOverride).toBeNil()
    expect(app.undoRedo:canUndo()).toBe(false)
  end)
end)
