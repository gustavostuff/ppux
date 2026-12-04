local PaletteEdit = require("utils.palette_edit_helpers")
local Palettes = require("palettes")

describe("palette_edit_helpers.lua", function()
  it("uses the 64-color 16x4 NES grid", function()
    local palette = Palettes.smooth_fbx
    local count = 0
    for hi = 0, 3 do
      for lo = 0, 15 do
        local code = string.format("%02X", hi * 16 + lo)
        expect(palette[code]).toBeTruthy()
        count = count + 1
      end
    end
    expect(count).toBe(64)
  end)

  it("normalizes invalid blacks to 0F and leaves valid codes alone", function()
    expect(PaletteEdit.normalizeInvalidBlack("0D")).toBe("0F")
    expect(PaletteEdit.normalizeInvalidBlack("0e")).toBe("0F")
    expect(PaletteEdit.normalizeInvalidBlack("1F")).toBe("0F")
    expect(PaletteEdit.normalizeInvalidBlack("2E")).toBe("0F")
    expect(PaletteEdit.normalizeInvalidBlack("3F")).toBe("0F")
    expect(PaletteEdit.normalizeInvalidBlack("1D")).toBe("0F")
    expect(PaletteEdit.normalizeInvalidBlack("0F")).toBe("0F")
    expect(PaletteEdit.normalizeInvalidBlack("0C")).toBe("0C")
    expect(PaletteEdit.normalizeInvalidBlack("2D")).toBe("2D")
    expect(PaletteEdit.normalizeInvalidBlack("2A")).toBe("2A")
  end)

  it("steps one cell on the 16x4 grid and clamps on the outer edges", function()
    expect(PaletteEdit.nibbleAdjust("0C", 1, 0)).toBe("0D")
    expect(PaletteEdit.nibbleAdjust("0D", 1, 0)).toBe("0E")
    expect(PaletteEdit.nibbleAdjust("0E", 1, 0)).toBe("0F")
    -- Past the last column stays there. This is the shift+wheel bounce.
    expect(PaletteEdit.nibbleAdjust("0F", 1, 0)).toBe("0F")
    expect(PaletteEdit.nibbleAdjust("0F", -1, 0)).toBe("0E")
    expect(PaletteEdit.nibbleAdjust("00", -1, 0)).toBe("00")
    expect(PaletteEdit.nibbleAdjust("00", 0, -1)).toBe("00")
    expect(PaletteEdit.nibbleAdjust("0F", 0, 1)).toBe("1F")
    expect(PaletteEdit.nibbleAdjust("10", 0, -1)).toBe("00")
    expect(PaletteEdit.nibbleAdjust("3F", 0, 1)).toBe("3F")
    expect(PaletteEdit.nibbleAdjust("30", 0, 1)).toBe("30")
    expect(PaletteEdit.nibbleAdjust("2D", 1, 0)).toBe("2E")
    expect(PaletteEdit.nibbleAdjust("3D", 1, 0)).toBe("3E")
    expect(PaletteEdit.nibbleAdjust("1F", 0, -1)).toBe("0F")
  end)
end)
