-- codecs/konami_text_0.lua
-- Konami text stream, variant 0. Contra's intro screens use this font.
-- The bytes are written over a nametable already on screen.
--
-- Each byte is a pattern-table slot. The game copies these slots onto the background
-- one tile at a time. This font lives at the top of the cutscene pattern table
-- (slot $00 is the empty tile).
--
-- Stream controls, confirmed against the three intro screens:
--   $00  space (the empty tile)
--   $FE  new line. It sits between lines. The last line is not followed by $FE.
--   $FF  end of the text block.
--
-- Primary alphabet, one contiguous run. J, Q, X, and Z do not appear in the three
-- sample screens; their slots are the gaps in that run (A is $12, so J is $1B).
--   $12-$2B  A-Z
--   $2C      .
--   $2D      ,
--   $30      1
--   $31      2
--   $32      3
--   $33      6
--   $34      "
--   $35      '
--   $2E      -     pattern-table slot 46. The intro screens' linked table uses this tile.
-- The pattern table only has the digits 1, 2, 3, and 6, in that order. There is
-- no tile for 0, 4, 5, 7, 8, or 9 in this font.
--
-- The same glyphs are stored a second time in earlier slots. The samples use both
-- copies, so the reader accepts either. The writer always emits the primary slot.
--   A $01 / $12    B $02 / $13    C $03 / $14    D $04 / $15
--   E $05 / $16    F $06 / $17    G $07 / $18
--   M $0A / $1E    R $0E / $23    T $0F / $25
--   " $36 / $34
-- $36 is the quote used before a quoted word in the ROM. $34 is the one used after it.
-- Both read as the same character. The writer emits $34.

local M = {}

M.NEWLINE = 0xFE
M.TERMINATOR = 0xFF

local DECODE = {}
local CANONICAL = {}

local function define(byte, char, canonical)
  DECODE[byte] = char
  if canonical then
    CANONICAL[char] = byte
  end
end

for i = 0, 25 do
  define(0x12 + i, string.char(string.byte("A") + i), true)
end

define(0x00, " ", true)
define(0x2C, ".", true)
define(0x2D, ",", true)
define(0x30, "1", true)
define(0x31, "2", true)
define(0x32, "3", true)
define(0x33, "6", true)
define(0x34, '"', true)
define(0x35, "'", true)
define(0x2E, "-", true)

define(0x01, "A")
define(0x02, "B")
define(0x03, "C")
define(0x04, "D")
define(0x05, "E")
define(0x06, "F")
define(0x07, "G")
define(0x0A, "M")
define(0x0E, "R")
define(0x0F, "T")
define(0x36, '"')

function M.char_for(byte)
  byte = math.floor(tonumber(byte) or -1)
  return DECODE[byte]
end

--- One stream command, for laying glyphs on a nametable.
--- "end" stops. "glyph" is one tile, then the cursor moves right.
--- "break" ends the line. $FE covers no cell, so `tile` is nil.
--- Returns kind, tile, nextIndex.
function M.read_command(bytes, index)
  local byte = math.floor(tonumber(bytes[index]) or -1)
  if byte == M.TERMINATOR then
    return "end"
  end
  if byte == M.NEWLINE then
    return "break", nil, index + 1
  end
  if byte < 0 then
    byte = 0
  end
  return "glyph", byte % 256, index + 1
end

function M.byte_for(char)
  if type(char) ~= "string" or #char ~= 1 then
    return nil
  end
  if char:match("%a") then
    char = char:upper()
  end
  return CANONICAL[char]
end

local function unknown_byte(byte, index)
  return string.format("unknown text byte $%02X at offset %d", byte % 256, index)
end

--- Read one text block. `bytes` is a 1-based array of numbers.
--- Returns the text, with a newline between lines and none after the last line.
function M.decode(bytes)
  if type(bytes) ~= "table" or #bytes == 0 then
    return nil, "text stream is missing"
  end

  local lines = {}
  local row = {}
  local sawEnd = false
  for i = 1, #bytes do
    local byte = math.floor(tonumber(bytes[i]) or -1)
    if byte == M.TERMINATOR then
      sawEnd = true
      break
    elseif byte == M.NEWLINE then
      lines[#lines + 1] = table.concat(row)
      row = {}
    else
      local char = DECODE[byte]
      if not char then
        return nil, unknown_byte(byte, i)
      end
      row[#row + 1] = char
    end
  end

  if not sawEnd then
    return nil, "text stream is missing the $FF terminator"
  end

  lines[#lines + 1] = table.concat(row)
  return table.concat(lines, "\n")
end

local function emit_line(bytes, line)
  for i = 1, #line do
    local char = line:sub(i, i)
    local key = char
    if char:match("%a") then
      key = char:upper()
    end
    local byte = CANONICAL[key]
    if not byte then
      return nil, string.format("no tile for character %q", char)
    end
    bytes[#bytes + 1] = byte
  end
  return true
end

--- Write one text block. Letters may be lower case; the font is upper case only.
--- A newline in `text` becomes $FE, including a trailing newline (an empty last line).
--- The block always ends with $FF.
function M.encode(text)
  if type(text) ~= "string" then
    return nil, "text must be a string"
  end

  local bytes = {}
  local startAt = 1
  local first = true
  while true do
    local newlineAt = text:find("\n", startAt, true)
    local line = newlineAt and text:sub(startAt, newlineAt - 1) or text:sub(startAt)
    if not first then
      bytes[#bytes + 1] = M.NEWLINE
    end
    first = false
    local ok, err = emit_line(bytes, line)
    if not ok then
      return nil, err
    end
    if not newlineAt then
      break
    end
    startAt = newlineAt + 1
  end

  bytes[#bytes + 1] = M.TERMINATOR
  return bytes
end

return M
