-- managers/save_controller.lua
-- Saving ROM: nametables, sprites, palettes, Konami text streams, CHR banks.

local NametableTilesController = require("controllers.ppu.nametable_tiles_controller")
local SpriteController         = require("controllers.sprite.sprite_controller")
local ChrBackingController     = require("controllers.rom.chr_backing_controller")
local RomSave               = require("romsave")
local DebugController          = require("controllers.dev.debug_controller")
local PaletteEdit              = require("utils.palette_edit_helpers")

local M = {}

local function applyNametableEditsToROM(app, baseRom)
  local wm = app.wm
  local romWithNametables = baseRom
  local ppuFrameWindows   = wm:getWindowsOfKind("ppu_frame")

  if NametableTilesController and NametableTilesController.writeBackToROM then
    for _, win in ipairs(ppuFrameWindows) do
      -- Closed windows stay in the list for undo. They are not part of the
      -- project snapshot, so a removed empty PPU frame must not block save/quit.
      if win and win._closed ~= true then
        local ntLayer
        if win.layers then
          for _, L in ipairs(win.layers) do
            if L.kind == "tile" and L.nametableStartAddr then
              ntLayer = L
              break
            end
          end
        end

        if ntLayer then
          local updated, err = NametableTilesController.writeBackToROM(win, ntLayer, romWithNametables)
          if not updated then
            local title = tostring((win and win.title) or "ppu_frame")
            local msg = string.format("Nametable save error (%s): %s", title, tostring(err))
            print("Nametable save error:" .. tostring(err))
            app:setStatus(msg)
            return nil, msg
          end
          romWithNametables = updated
        end
      end
    end
  end

  return romWithNametables, nil
end

local function applySpriteEditsToROM(app, romAfterNT)
  local romWithSprites = romAfterNT

  if SpriteController and SpriteController.applyDisplacementsToROMForWindows then
    local updated, err = SpriteController.applyDisplacementsToROMForWindows(
      app.wm:getWindows(),
      romAfterNT
    )
    if updated then
      romWithSprites = updated
    elseif err then
      app:setStatus("Sprite save error: " .. tostring(err))
    end
  end

  return romWithSprites
end

local function applyPaletteEditsToROM(app, romAfterSpr)
  local romWithPalettes = romAfterSpr
  local romPaletteWindows = app.wm:getWindowsOfKind("rom_palette")
  local chr = require("chr")

  if not romPaletteWindows or #romPaletteWindows == 0 then
    return romWithPalettes
  end

  -- Live edit sync keeps shared addresses consistent across windows. Write each
  -- address once (first window in WM order) so aliasing never multi-writes.
  local written = {}
  local writeCount = 0

  for _, win in ipairs(romPaletteWindows) do
    if win.paletteRole ~= "sketch"
      and win.paletteData and win.paletteData.romColors and win.codes2D
    then
      local romColors = win.paletteData.romColors
      local codes2D = win.codes2D
      local editCount = 0

      for row = 0, 3 do
        local rowIndex = row + 1
        if codes2D[row] and romColors[rowIndex] then
          for col = 0, 3 do
            local colIndex = col + 1
            local romAddr = romColors[rowIndex][colIndex]
            local hexCode = codes2D[row][col]
            if type(romAddr) == "number" and type(hexCode) == "string" then
              hexCode = PaletteEdit.normalizeInvalidBlack(hexCode)
              local byteValue = tonumber(hexCode, 16) or 0x0F
              if written[romAddr] ~= nil then
                if written[romAddr] ~= byteValue then
                  DebugController.log(
                    "warning",
                    "ROM_SAVE",
                    "Shared palette addr 0x%X disagrees during save (%s vs %02X from '%s'); live sync should prevent this",
                    romAddr,
                    hexCode,
                    written[romAddr],
                    tostring(win.title or win._id or "palette")
                  )
                end
              else
                local newRom, err = chr.writeByteToAddress(romWithPalettes, romAddr, byteValue)
                if newRom then
                  romWithPalettes = newRom
                  written[romAddr] = byteValue
                  writeCount = writeCount + 1
                  editCount = editCount + 1
                else
                  DebugController.log(
                    "warning",
                    "ROM_SAVE",
                    "Failed to write palette color at 0x%X: %s",
                    romAddr,
                    tostring(err)
                  )
                end
              end
            end
          end
        end
      end

      if editCount > 0 then
        DebugController.log(
          "info",
          "ROM_SAVE",
          "Applied %d palette colors from ROM palette window '%s'",
          editCount,
          win.title or "untitled"
        )
      end
    end
  end

  if writeCount > 0 then
    DebugController.log("info", "ROM_SAVE", "Applied %d palette color byte(s) to ROM", writeCount)
  end

  return romWithPalettes
end

local function textSpanFinish(startAddr, byteCount, maxBytes)
  local reserved = byteCount
  if type(maxBytes) == "number" and maxBytes > reserved then
    reserved = maxBytes
  end
  return startAddr + reserved
end

local function rangesOverlap(startA, finishA, startB, finishB)
  return startA < finishB and startB < finishA
end

--- Where the stream is written. textRomAddress is the original slot; relocateTo is an
--- empty hole used when that slot is too short. textMaxBytes is still the cap.
local function textWriteStart(win)
  if type(win.relocateTo) == "number" then
    return math.floor(win.relocateTo)
  end
  return math.floor(win.textRomAddress)
end

--- Write each text editor's stream at its file offset. Bytes after the $FF stay as they are.
--- A stream longer than its cap, or two reserved ranges that overlap, aborts the save.
local function applyTextEditsToROM(app, romAfterPal)
  local windows = app.wm:getWindowsOfKind("text_editor") or {}
  if #windows == 0 then
    return romAfterPal, nil
  end

  local chr = require("chr")
  local rom = romAfterPal
  local spans = {}
  local writeCount = 0

  for _, win in ipairs(windows) do
    if win and win._closed ~= true and type(win.textRomAddress) == "number" then
      local title = tostring(win.title or win._id or "text")
      local bytes = win.textBytes
      if type(bytes) ~= "table" or #bytes == 0 then
        local msg = string.format("Text save error (%s): text stream is empty", title)
        app:setStatus(msg)
        return nil, msg
      end
      local maxBytes = win.textMaxBytes
      if type(maxBytes) == "number" and #bytes > maxBytes then
        local msg = string.format(
          "Text save error (%s): %d bytes exceeds the %d byte limit",
          title,
          #bytes,
          maxBytes
        )
        app:setStatus(msg)
        return nil, msg
      end
      if bytes[#bytes] ~= 0xFF then
        local msg = string.format("Text save error (%s): text stream is missing the $FF terminator", title)
        app:setStatus(msg)
        return nil, msg
      end

      local startAddr = textWriteStart(win)
      local finish = textSpanFinish(startAddr, #bytes, maxBytes)
      if startAddr < 0 or finish > #rom then
        local msg = string.format("Text save error (%s): text address is outside the ROM", title)
        app:setStatus(msg)
        return nil, msg
      end
      for _, span in ipairs(spans) do
        if rangesOverlap(startAddr, finish, span.startAddr, span.finish) then
          local msg = string.format(
            "Text save error (%s): reserved bytes overlap %s",
            title,
            span.title
          )
          app:setStatus(msg)
          return nil, msg
        end
      end
      spans[#spans + 1] = { startAddr = startAddr, finish = finish, title = title }

      local updated, err = chr.writeBytesStartingAt(rom, startAddr, bytes)
      if not updated then
        local msg = string.format("Text save error (%s): %s", title, tostring(err))
        app:setStatus(msg)
        return nil, msg
      end
      rom = updated
      writeCount = writeCount + 1
    end
  end

  if writeCount > 0 then
    DebugController.log("info", "ROM_SAVE", "Applied %d text stream(s) to ROM", writeCount)
  end
  return rom, nil
end

local function writeFinalROM(app, romWithSprites)
  local state = app.appEditState
  local okRom, pathOrErr = pcall(function()
    local ok2, result
    if ChrBackingController.isRomRawMode(state) then
      ok2, result = RomSave.saveRawROM(state.romOriginalPath, romWithSprites)
    else
      ok2, result = RomSave.saveEditedROM(
        state.romOriginalPath,
        romWithSprites,
        state.meta,
        state.chrBanksBytes
      )
    end
    if not ok2 then error(result) end
    return result
  end)

  if okRom then
    app:setStatus("Saved ROM & edits: " .. tostring(pathOrErr))
    state.romRaw     = romWithSprites
    -- Do not rehydrate OAM sprites here: keepWorld against baked romRaw collapses
    -- editor dx (often to 0/±256). Project reload uses base ROM + project dx.
    return true
  else
    app:setStatus("Save failed: " .. tostring(pathOrErr or ""))
    return false
  end
end

-- app is AppCoreController instance (needs .appEditState, .wm, .statusText)
function M.saveEdited(app)
  local state  = app.appEditState
  local baseRom = state.romRaw

  if ChrBackingController.isRomRawMode(state) then
    local rebuilt, err = ChrBackingController.rebuildROMFromBacking(state)
    if not rebuilt then
      app:setStatus("No ROM loaded to save: " .. tostring(err or "unknown"))
      return false
    end
    baseRom = rebuilt
  end

  if type(baseRom) ~= "string" or #baseRom == 0 then
    app:setStatus("No ROM loaded to save.")
    return false
  end

  local romAfterNT, ntErr = applyNametableEditsToROM(app, baseRom)
  if not romAfterNT then
    DebugController.log("warning", "ROM_SAVE", "Aborting save due to nametable error: %s", tostring(ntErr))
    return false
  end
  local romAfterSpr = applySpriteEditsToROM(app, romAfterNT)
  local romAfterPal = applyPaletteEditsToROM(app, romAfterSpr)
  local romAfterText, textErr = applyTextEditsToROM(app, romAfterPal)
  if not romAfterText then
    DebugController.log("warning", "ROM_SAVE", "Aborting save due to text error: %s", tostring(textErr))
    return false
  end
  return writeFinalROM(app, romAfterText)
end

return M
