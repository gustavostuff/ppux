local NametableHelpers = require("ui.windows_system.ppu_frame_nametable_helpers")
local PPUFrameWindow = require("ui.windows_system.ppu_frame_window")

describe("ppu_frame_nametable_helpers.lua", function()
  it("maps grid coordinates to linear indices", function()
    expect(NametableHelpers.lin(32, 0, 0)).toBe(1)
    expect(NametableHelpers.lin(32, 1, 0)).toBe(2)
    expect(NametableHelpers.lin(32, 0, 1)).toBe(33)
  end)

  it("finds the active nametable layer", function()
    local win = {
      activeLayer = 2,
      layers = {
        { kind = "sprite", items = {} },
        { kind = "tile", items = {} },
      },
    }
    local layer, idx = NametableHelpers.getNametableLayer(win)
    expect(layer.kind).toBe("tile")
    expect(idx).toBe(2)
  end)

  it("decodes palette numbers from attribute bytes", function()
    local win = {
      cols = 32,
      nametableAttrBytes = { 0x00 },
    }
    expect(NametableHelpers.decodePaletteNumberFromAttributes(win, 0, 0)).toBe(1)
  end)
end)

describe("ppu_frame_nametable_canvas.lua", function()
  it("installs canvas invalidation methods on PPU frame windows", function()
    local win = PPUFrameWindow.new(0, 0, 1, { title = "PPU" })
    expect(type(win.invalidateNametableLayerCanvas)).toBe("function")
    expect(type(win.drawNametableLayerCanvas)).toBe("function")
    expect(win:invalidateNametableLayerCanvas(1, 0, 0)).toBe(true)
  end)

  it("draws nametable layers in grayscale when the palette shader is off", function()
    local ShaderPaletteController = require("controllers.palette.shader_palette_controller")
    local PatternLayerGate = require("controllers.window.pattern_layer_gate")
    local prevLayer = ShaderPaletteController.applyNametableLayerShader
    local prevRaw = ShaderPaletteController.applyNametableRawPreview
    local prevRelease = ShaderPaletteController.releaseShader
    local prevShadow = PatternLayerGate.shouldDrawNametableShadow
    local calls = {}
    ShaderPaletteController.applyNametableLayerShader = function()
      calls[#calls + 1] = "palette"
    end
    ShaderPaletteController.applyNametableRawPreview = function()
      calls[#calls + 1] = "raw"
    end
    ShaderPaletteController.releaseShader = function() end
    PatternLayerGate.shouldDrawNametableShadow = function()
      return false
    end

    local win = PPUFrameWindow.new(0, 0, 1, { title = "PPU" })
    win.isPatternTableInteractionLocked = function()
      return false
    end
    win:invalidateNametableLayerCanvas(1)
    win._nametableLayerCanvas[1].dirtyAll = false
    win._nametableLayerCanvas[1].dirtyCells = {}

    local ok, err = pcall(function()
      expect(win:drawNametableLayerCanvas(1)).toBe(true)
      expect(calls[#calls]).toBe("palette")

      calls = {}
      win.layers[1].shaderEnabled = false
      expect(win:drawNametableLayerCanvas(1)).toBe(true)
      expect(calls[#calls]).toBe("raw")
    end)

    ShaderPaletteController.applyNametableLayerShader = prevLayer
    ShaderPaletteController.applyNametableRawPreview = prevRaw
    ShaderPaletteController.releaseShader = prevRelease
    PatternLayerGate.shouldDrawNametableShadow = prevShadow
    if not ok then
      error(err)
    end
  end)
end)
