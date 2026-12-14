-- codecs/konami_text_1.lua
-- Konami text stream, variant 1. The stage-clear lines use this.
-- Bank 4 routine at $A17D reads the stream. The cursor starts at PPU $20CF
-- (nametable column 15, row 6) and that origin is not stored in the bytes.
--
-- Each ordinary byte is a pattern-table slot, written to the current cell.
-- The cursor then moves one cell to the right. $00 is the blank tile, so it
-- reads as a space and does advance the cursor.
--
-- $F0 is a line command. The byte after it is a tile, drawn at the current
-- cell, and the cursor then returns to the line's starting column, lineHeight
-- rows lower. Every block in the ROM passes $00 there, so the drawn tile is
-- blank and the command is just a newline. A non-blank tile would be the last
-- character of the line. Two $F0 $00 commands in a row are a blank line.
--
-- $FE lo hi moves the cursor and the line origin to PPU $hi$lo and stores
-- nothing. The following line starts at that cell, and later $F0 lines keep
-- its column. $FF ends the block.
--
-- The font is the same pattern table as konami_text_0. Slots $12-$2B are A-Z.
-- A shorter copy of some letters sits at $01-$11 (no H, J, K, Q, S, U, V, X, Y).
-- The ROM mixes both copies. The reader accepts either. The writer emits the
-- $12 run, and $F0 $00 for a newline.
--   $00      space
--   $01-$0F  A B C D E F G I L M N O P R T
--   $10      W
--   $11      Z
--   $12-$2B  A-Z
--   $2C      .
--   $2D      ,
--   $2E      -
--   $2F      ?
--   $30-$33  1 2 3 6
--   $34, $36 "
--   $35      '

local M = {}

M.NEWLINE = 0xF0
M.NEWLINE_TILE = 0x00
M.SEEK = 0xFE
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
define(0x2E, "-", true)
define(0x2F, "?", true)
define(0x30, "1", true)
define(0x31, "2", true)
define(0x32, "3", true)
define(0x33, "6", true)
define(0x34, '"', true)
define(0x35, "'", true)

-- Short copy along the top of the pattern table. Same shapes, lower slots.
-- $01 A, $02 B, $03 C, $04 D, $05 E, $06 F, $07 G, $08 I, $09 L, $0A M,
-- $0B N, $0C O, $0D P, $0E R, $0F T, $10 W, $11 Z.
define(0x01, "A")
define(0x02, "B")
define(0x03, "C")
define(0x04, "D")
define(0x05, "E")
define(0x06, "F")
define(0x07, "G")
define(0x08, "I")
define(0x09, "L")
define(0x0A, "M")
define(0x0B, "N")
define(0x0C, "O")
define(0x0D, "P")
define(0x0E, "R")
define(0x0F, "T")
define(0x10, "W")
define(0x11, "Z")
define(0x36, '"')

function M.char_for(byte)
  byte = math.floor(tonumber(byte) or -1)
  return DECODE[byte]
end

--- One stream command, for laying glyphs on a nametable.
--- "end" stops. "glyph" is one tile, then the cursor moves right.
--- "break" ends the line. The $F0 argument is written at the cursor first.
--- "seek" stores nothing. Its low and high bytes are the new PPU address,
--- and that cell becomes the line origin.
--- Returns kind, tileOrLo, nextIndexOrHi, seekNextIndex.
function M.read_command(bytes, index)
  local byte = math.floor(tonumber(bytes[index]) or -1)
  if byte == M.TERMINATOR then
    return "end"
  end
  if byte == M.NEWLINE then
    local arg = bytes[index + 1]
    if arg == nil then
      return "end"
    end
    return "break", math.floor(tonumber(arg) or 0) % 256, index + 2
  end
  if byte == M.SEEK then
    local lo = bytes[index + 1]
    local hi = bytes[index + 2]
    if lo == nil or hi == nil then
      return "end"
    end
    return "seek", math.floor(tonumber(lo) or 0) % 256, math.floor(tonumber(hi) or 0) % 256, index + 3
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

local function push_glyph(row, byte, index)
  local char = DECODE[byte]
  if not char then
    return nil, unknown_byte(byte, index)
  end
  row[#row + 1] = char
  return true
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
  local i = 1
  while i <= #bytes do
    local byte = math.floor(tonumber(bytes[i]) or -1)
    if byte == M.TERMINATOR then
      sawEnd = true
      break
    elseif byte == M.SEEK then
      if bytes[i + 1] == nil or bytes[i + 2] == nil then
        return nil, string.format("seek at offset %d is missing its address", i)
      end
      if #row > 0 then
        lines[#lines + 1] = table.concat(row)
        row = {}
      end
      i = i + 3
    elseif byte == M.NEWLINE then
      local argIndex = i + 1
      local arg = bytes[argIndex]
      if arg == nil then
        return nil, string.format("newline at offset %d is missing its tile", i)
      end
      arg = math.floor(tonumber(arg) or -1)
      if arg ~= M.NEWLINE_TILE then
        local ok, err = push_glyph(row, arg, argIndex)
        if not ok then
          return nil, err
        end
      end
      lines[#lines + 1] = table.concat(row)
      row = {}
      i = argIndex + 1
    else
      local ok, err = push_glyph(row, byte, i)
      if not ok then
        return nil, err
      end
      i = i + 1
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
--- A newline in `text` becomes $F0 $00, including a trailing newline.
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
      bytes[#bytes + 1] = M.NEWLINE_TILE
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
