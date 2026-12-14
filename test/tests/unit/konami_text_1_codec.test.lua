local KonamiText = require("codecs.konami_text_1")

local FRIDGE = {
  0x04, 0x05, 0x06, 0x05, 0x01, 0x0F, 0x05, 0x04, 0x00, 0x0F, 0x19, 0x05,
  0xF0, 0x00,
  0x07, 0x08, 0x01, 0x0B, 0x0F, 0x00, 0x06, 0x0E, 0x08, 0x04, 0x07, 0x05, 0x2C,
  0xF0, 0x00,
  0xF0, 0x00,
  0x0B, 0x0C, 0x28, 0x00, 0x07, 0x0C, 0x08, 0x1F, 0x18,
  0xF0, 0x00,
  0x08, 0x0B, 0x24, 0x08, 0x04, 0x05, 0x2C, 0x2C, 0x2C,
  0xFF,
}

describe("konami_text_1.lua", function()
  it("reads the giant fridge block, including the blank line", function()
    local text, err = KonamiText.decode(FRIDGE)
    expect(err).toBe(nil)
    expect(text).toBe(table.concat({
      "DEFEATED THE",
      "GIANT FRIDGE.",
      "",
      "NOW GOING",
      "INSIDE...",
    }, "\n"))
  end)

  it("accepts the short tiles and the later copy of the same letters", function()
    expect(KonamiText.char_for(0x04)).toBe("D")
    expect(KonamiText.char_for(0x15)).toBe("D")
    expect(KonamiText.char_for(0x08)).toBe("I")
    expect(KonamiText.char_for(0x10)).toBe("W")
    expect(KonamiText.char_for(0x28)).toBe("W")
    expect(KonamiText.char_for(0x11)).toBe("Z")
    expect(KonamiText.char_for(0x2C)).toBe(".")
    expect(KonamiText.char_for(0x2F)).toBe("?")
    expect(KonamiText.byte_for("W")).toBe(0x28)
    expect(KonamiText.byte_for("i")).toBe(0x1A)
  end)

  it("writes a newline as $F0 $00 and keeps a glyph stuffed into that command", function()
    local encoded = KonamiText.encode("HI\n\nTHERE")
    expect(encoded).toEqual({
      0x19, 0x1A,
      0xF0, 0x00,
      0xF0, 0x00,
      0x25, 0x19, 0x16, 0x23, 0x16,
      0xFF,
    })

    local text, err = KonamiText.decode({ 0x19, 0x1A, 0xF0, 0x05, 0xFF })
    expect(err).toBe(nil)
    expect(text).toBe("HIE\n")
  end)

  it("seeks with $FE lo hi and stores no character", function()
    local text, err = KonamiText.decode({ 0x12, 0xFE, 0x4C, 0x22, 0x13, 0xFF })
    expect(err).toBe(nil)
    expect(text).toBe("A\nB")
    local kind, lo, hi, nextIndex = KonamiText.read_command({ 0xFE, 0x4C, 0x22 }, 1)
    expect(kind).toBe("seek")
    expect(lo).toBe(0x4C)
    expect(hi).toBe(0x22)
    expect(nextIndex).toBe(4)
    local missing, missingErr = KonamiText.decode({ 0x12, 0xFE, 0xFF })
    expect(missing).toBe(nil)
    expect(missingErr).toBe("seek at offset 2 is missing its address")
  end)
end)
