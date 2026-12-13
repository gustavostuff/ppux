local KonamiText = require("codecs.konami_text_0")

local function readSampleLines()
  local file = io.open("../codecs/test_bytes.txt", "r") or io.open("codecs/test_bytes.txt", "r")
  if not file then
    error("missing codecs/test_bytes.txt")
  end
  local text = file:read("*a")
  file:close()
  local lines = {}
  for line in text:gmatch("[^\r\n]+") do
    local bytes = {}
    for hex in line:gmatch("%x%x") do
      bytes[#bytes + 1] = tonumber(hex, 16)
    end
    if #bytes > 0 then
      lines[#lines + 1] = bytes
    end
  end
  return lines
end

describe("konami_text_0.lua", function()
  it("reads the three intro screens", function()
    local streams = readSampleLines()
    expect(#streams).toBe(3)

    expect(KonamiText.decode(streams[1])).toBe(table.concat({
      "2631 A.D.     ",
      "A MYSTERIOUS METEORITE ",
      "LANDS IN THE GALUGA ",
      "ARCHIPELAGO.",
    }, "\n"))

    expect(KonamiText.decode(streams[2])).toBe(table.concat({
      "TWO YEARS LATER,   ",
      "AN INVADER CALLING ",
      'ITSELF "RED FALCON"  ',
      "PLOTS THE FALL OF ",
      "MANKIND FROM THE NOW",
      "FORTIFIED ARCHIPELAGO.",
    }, "\n"))

    expect(KonamiText.decode(streams[3])).toBe(table.concat({
      "BELLA AND LANA OF THE",
      "EARTH MARINE CORPS' ",
      '"CONTRA" UNIT ARE',
      "ORDERED TO DESTROY ",
      "THE ENEMY BASE.",
    }, "\n"))
  end)

  it("keeps an empty last line", function()
    local encoded = KonamiText.encode("A\n")
    expect(encoded).toEqual({ 0x12, KonamiText.NEWLINE, KonamiText.TERMINATOR })
    expect(KonamiText.decode(encoded)).toBe("A\n")
  end)

  it("treats $FE as a new line and $FF as the end of the block", function()
    local text, err = KonamiText.decode({ 0x12, 0xFE, 0x13, 0xFF, 0x14 })
    expect(err).toBe(nil)
    expect(text).toBe("A\nB")

    local missingEnd, missingErr = KonamiText.decode({ 0x12, 0xFE, 0x13 })
    expect(missingEnd).toBe(nil)
    expect(missingErr).toBe("text stream is missing the $FF terminator")
  end)

  it("accepts the duplicate tiles and writes the primary slot", function()
    expect(KonamiText.char_for(0x01)).toBe("A")
    expect(KonamiText.char_for(0x12)).toBe("A")
    expect(KonamiText.char_for(0x04)).toBe("D")
    expect(KonamiText.char_for(0x36)).toBe('"')
    expect(KonamiText.byte_for("A")).toBe(0x12)
    expect(KonamiText.byte_for("d")).toBe(0x15)
    expect(KonamiText.byte_for('"')).toBe(0x34)

    local encoded = KonamiText.encode('A.D.\n"HI"')
    expect(encoded).toEqual({
      0x12, 0x2C, 0x15, 0x2C, KonamiText.NEWLINE,
      0x34, 0x19, 0x1A, 0x34, KonamiText.TERMINATOR,
    })
    expect(KonamiText.decode(encoded)).toBe('A.D.\n"HI"')
  end)

  it("round-trips the sample text through the primary tiles", function()
    local streams = readSampleLines()
    for _, bytes in ipairs(streams) do
      local text = KonamiText.decode(bytes)
      local encoded = KonamiText.encode(text)
      expect(KonamiText.decode(encoded)).toBe(text)
      expect(encoded[#encoded]).toBe(0xFF)
    end
  end)

  it("places J, Q, X, and Z in the gaps of the A-Z run", function()
    expect(KonamiText.byte_for("J")).toBe(0x1B)
    expect(KonamiText.byte_for("Q")).toBe(0x22)
    expect(KonamiText.byte_for("X")).toBe(0x29)
    expect(KonamiText.byte_for("Z")).toBe(0x2B)
  end)

  it("reads and writes the dash as pattern-table slot 46", function()
    expect(KonamiText.char_for(46)).toBe("-")
    expect(KonamiText.byte_for("-")).toBe(0x2E)
    local encoded = KonamiText.encode("A-B")
    expect(encoded).toEqual({ 0x12, 0x2E, 0x13, KonamiText.TERMINATOR })
    expect(KonamiText.decode(encoded)).toBe("A-B")
  end)

  it("rejects a byte that is not in the font", function()
    local text, err = KonamiText.decode({ 0x50, 0xFF })
    expect(text).toBe(nil)
    expect(err).toBe("unknown text byte $50 at offset 1")

    local bytes, encodeErr = KonamiText.encode("4")
    expect(bytes).toBe(nil)
    expect(encodeErr).toBe('no tile for character "4"')
  end)
end)
