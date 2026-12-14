local GameArtWindowFactoryController = require("controllers.game_art.window_factory_controller")
local WindowCaps = require("controllers.window.window_capabilities")
local DebugController = require("controllers.dev.debug_controller")
local LoveCompat = require("utils.love_compat")

local M = {}

local function describeWindowSpec(w)
  if not w then
    return "kind=? id=? title=?"
  end
  return string.format(
    "kind=%s id=%s title=%s",
    tostring(w.kind or "normal"),
    tostring(w.id or ""),
    tostring(w.title or "")
  )
end

--- Bottom-to-front IDs persisted on layout entries (omit windows whose snapshot had blank `id`).
local function flattenedLayoutWindowIds(specs)
  local out = {}
  local seen = {}
  for _, ws in ipairs(specs or {}) do
    local id = type(ws.id) == "string" and ws.id ~= "" and ws.id
    if id and not seen[id] then
      seen[id] = true
      out[#out + 1] = id
    end
  end
  return out
end

--- Deduped wm stack IDs in strict layout-build order — matches `snapshotLayout` iteration over `wm:getWindows()`.
local function constructionStackIdsDedupedInOrder(builtOrderedWins)
  local out = {}
  local seen = {}
  for _, win in ipairs(builtOrderedWins or {}) do
    local id = win and type(win._id) == "string" and win._id ~= "" and win._id
    if id and not seen[id] then
      seen[id] = true
      out[#out + 1] = id
    end
  end
  return out
end

--- Visual z-order for `WM:reorderWindowsByStableIds`. Must match saved render stack (`layout.windows` order),
--- not `windowOrderIds` (which lists taskbar minimized-strip first, then wm ids — wrong for compositing).
local function wmRenderStackIdsForRestore(layout, builtOrderedWins)
  local constructionIds = constructionStackIdsDedupedInOrder(builtOrderedWins)
  if #constructionIds > 0 then
    return constructionIds
  end
  local flat = flattenedLayoutWindowIds(layout and layout.windows)
  if #flat > 0 then
    return flat
  end
  return nil
end

function M.buildWindowsFromLayout(layout, opts)
  if not layout or type(layout) ~= "table" then return nil, "invalid-layout" end

  local wm = opts.wm
  local tilesPool = opts.tilesPool
  local ensureTiles = opts.ensureTiles
  local romRaw = opts.romRaw or ""
  local chrBackingMode = opts.chrBackingMode
  local romTileViewMode = (chrBackingMode == "rom_raw") or (opts.romTileViewMode == true)
  local decodeUserDefinedCodes = opts.decodeUserDefinedCodes
  local decodePatternCanvasSnapshot = opts.decodePatternCanvasSnapshot
  local onPatternCanvasRestoreError = opts.onPatternCanvasRestoreError
  local lastPaletteWindow = nil
  local builders = {
    palette = function(w)
      local win = GameArtWindowFactoryController.createPaletteWindow(w)
      lastPaletteWindow = win
      return win
    end,
    rom_palette = function(w)
      local win = GameArtWindowFactoryController.createRomPaletteWindow(w, romRaw, decodeUserDefinedCodes)
      lastPaletteWindow = win
      return win
    end,
    chr = function(w)
      if romTileViewMode and w.isRomWindow == nil then
        w.isRomWindow = true
      end
      return GameArtWindowFactoryController.createChrBankWindow(w)
    end,
    static_art = function(w)
      return GameArtWindowFactoryController.createStaticArtWindow(w, tilesPool, ensureTiles)
    end,
    ppu_frame = function(w)
      return GameArtWindowFactoryController.createPPUFrameWindow(w, tilesPool, ensureTiles, romRaw)
    end,
    animation = function(w)
      return GameArtWindowFactoryController.createAnimationWindow(w, tilesPool, ensureTiles)
    end,
    -- Free paint buffer for background / nametable art; ROM-backed PT uses kind "pattern_table".
    sketch_canvas = function(w)
      return GameArtWindowFactoryController.createSketchCanvasWindow(
        w,
        decodePatternCanvasSnapshot,
        onPatternCanvasRestoreError
      )
    end,
    pattern_table = function(w)
      return GameArtWindowFactoryController.createPatternTableWindow(w, tilesPool, ensureTiles)
    end,
    oam_animation = function(w)
      return GameArtWindowFactoryController.createOamAnimationWindow(w, tilesPool, ensureTiles)
    end,
  }

  local windowsById = {}

  --- Same order as `wm:add` during this load; used to rebuild z-order when persisted ids omit entries (often pattern_table).
  local builtOrderedWins = {}

  local specs = layout.windows or {}
  local total = #specs
  local onProgress = opts.onProgress
  local onPhase = opts.onPhase
  local function phase(message, force)
    if type(onPhase) == "function" then
      onPhase(message, force)
    end
  end

  for i, w in ipairs(specs) do
    local kind = w.kind or "normal"
    if kind == "text_editor" then
      DebugController.log(
        "warning",
        "LOAD",
        "Text window '%s' was skipped. Text is stored as a layer on its PPU frame.",
        tostring(w.title or w.id or "")
      )
    end
    local builder = builders[kind]
    local buildStartedAt = LoveCompat.getTime()
    local win = builder and builder(w) or nil
    local buildElapsed = LoveCompat.getTime() - buildStartedAt

    local finalizeStartedAt = LoveCompat.getTime()
    GameArtWindowFactoryController.finalizeWindow(win, w, windowsById, wm, romRaw, tilesPool, layout.currentBank)
    if win then
      builtOrderedWins[#builtOrderedWins + 1] = win
    end
    local finalizeElapsed = LoveCompat.getTime() - finalizeStartedAt

    DebugController.log(
      "info",
      "LOAD_PERF",
      "window_builder window %s create=%.3fs finalize=%.3fs",
      describeWindowSpec(w),
      buildElapsed,
      finalizeElapsed
    )

    if type(onProgress) == "function" then
      onProgress(i, total, w, win)
    end
  end

  phase("Activating palettes...")
  local paletteSyncStartedAt = LoveCompat.getTime()
  local activePaletteFound = false
  local allWindows = wm:getWindows()
  for _, win in ipairs(allWindows) do
    if win.isPalette then
      if activePaletteFound and win.activePalette then
        win.activePalette = false
      elseif win.activePalette then
        activePaletteFound = true
        if win.syncToGlobalPalette then
          win:syncToGlobalPalette()
        end
      end
    end
  end

  if not activePaletteFound and lastPaletteWindow then
    lastPaletteWindow.activePalette = true
    if lastPaletteWindow.syncToGlobalPalette then
      lastPaletteWindow:syncToGlobalPalette()
    end
  end
  DebugController.log("info", "LOAD_PERF", "window_builder palette_activation duration=%.3fs", LoveCompat.getTime() - paletteSyncStartedAt)

  local patternTableStartedAt = LoveCompat.getTime()
  GameArtWindowFactoryController.afterLayoutPatternTablesHydrate(wm, tilesPool, ensureTiles, {
    romRaw = romRaw,
    appEditState = opts.appEditState,
    onPhase = onPhase,
  })
  DebugController.log("info", "LOAD_PERF", "window_builder pattern_table_hydrate duration=%.3fs", LoveCompat.getTime() - patternTableStartedAt)

  local bankWin = windowsById["bank"]
  if WindowCaps.isChrLike(bankWin) then
    layout.currentBank = bankWin.currentBank or layout.currentBank or 1
  end

  local focusRestoreStartedAt = LoveCompat.getTime()
  local focusWin = nil
  if layout.focusedWindowId and wm then
    focusWin = windowsById[layout.focusedWindowId]
    if focusWin and not focusWin._closed then
      wm:setFocus(focusWin)
    end
  end
  DebugController.log("info", "LOAD_PERF", "window_builder restore_focus duration=%.3fs focused=%s", LoveCompat.getTime() - focusRestoreStartedAt, tostring(layout.focusedWindowId))

  local wmStackIds = wmRenderStackIdsForRestore(layout, builtOrderedWins)
  if wm and type(wmStackIds) == "table" and #wmStackIds > 0 and wm.reorderWindowsByStableIds then
    wm:reorderWindowsByStableIds(wmStackIds)
  end

  local taskbarOrderIds = type(layout.windowOrderIds) == "table" and layout.windowOrderIds or {}
  if wm and wm.taskbar and wm.taskbar.restorePersistedWindowOrder and #taskbarOrderIds > 0 then
    wm.taskbar:restorePersistedWindowOrder(taskbarOrderIds, wm)
  end

  return {
    windowsById = windowsById,
    bankWindow = bankWin,
    currentBank = layout.currentBank or 1,
    focusedWindow = focusWin,
  }
end

return M
