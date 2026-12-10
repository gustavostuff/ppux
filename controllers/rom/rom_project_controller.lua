-- managers/rom_project_controller.lua
-- Handles ROM load, project/layout load, and project save.

local chr             = require("chr")
local WindowController   = require("controllers.window.window_controller")
local GameArtController  = require("controllers.game_art.game_art_controller")
local PaletteWindow   = require("ui.windows_system.palette_window")
local RomWindow       = require("ui.windows_system.rom_window")
local StaticArtWindow = require("ui.windows_system.static_art_window")
local AnimationWindow = require("ui.windows_system.animation_window")
local BankViewController = require("controllers.chr.bank_view_controller")
local BankCanvasSupport = require("controllers.chr.bank_canvas_support")
local ChrDuplicateSync = require("controllers.chr.duplicate_sync_controller")
local ChrBackingController = require("controllers.rom.chr_backing_controller")
local ResolutionController = require("controllers.app.resolution_controller")
local SpriteController = require("controllers.sprite.sprite_controller")
local UserInput = require("controllers.input")
local DebugController    = require("controllers.dev.debug_controller")
local WindowCaps = require("controllers.window.window_capabilities")
local TableUtils = require("utils.table_utils")
local LoveCompat = require("utils.love_compat")
local FilesystemPath = require("utils.filesystem_path")

------------------------------------------------------------
-- Helpers: sha1 + path + edits merge
------------------------------------------------------------

-- OAM revert must read the ROM from project load (base file plus patches), not the
-- buffer save bakes sprite dx/dy into. Strings are immutable, so this keeps the
-- load-time bytes after romRaw is replaced.
local function captureRomOamBaseline(state)
  if type(state) == "table" and type(state.romRaw) == "string" and state.romRaw ~= "" then
    state.romOamBaseline = state.romRaw
  end
end

local function sha1_hex(bytes)
  local digest = love.data.hash("sha1", bytes)
  return love.data.encode("string", "hex", digest)
end

local function sha1_file(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local bytes = f:read("*a"); f:close()
  if not bytes then return nil, "read failed" end
  return sha1_hex(bytes)
end

local function splitPath(p)
  local d,b = p:match("^(.*)[/\\]([^/\\]+)$")
  if not d then return "", p end
  return d, b
end

-- Only strip known project/ROM suffixes. Generic "%.[^%.]+$" would treat names like
-- "Super Mario Bros. (World)" as having extension " (World)" and corrupt the stem.
local KNOWN_PROJECT_EXTS = {
  nes = true,
  lua = true,
  ppux = true,
}

local function stripExt(name)
  name = tostring(name or "")
  local ext = name:match("%.([^%.\\/]+)$")
  if ext and KNOWN_PROJECT_EXTS[ext:lower()] then
    return name:sub(1, #name - (#ext + 1))
  end
  return name
end

local function canonicalProjectStem(name)
  local stem = stripExt(name or "project")
  stem = stem:gsub("_edited$", "")
  stem = stem:gsub("_project$", "")
  return stem
end

local function fileExt(path)
  if type(path) ~= "string" then return nil end
  local ext = path:match("%.([^%.\\/]+)$")
  return ext and ext:lower() or nil
end

local function isEditedRomPath(path)
  if type(path) ~= "string" then return false end
  return path:lower():match("_edited%.nes$") ~= nil
end

local function fileExists(path)
  if type(path) ~= "string" or path == "" then return false end
  local f = io.open(path, "rb")
  if not f then return false end
  f:close()
  return true
end

local function fileExistsWithErr(path)
  if type(path) ~= "string" or path == "" then
    return false, "empty path"
  end
  local f, err = io.open(path, "rb")
  if not f then
    return false, err or "open failed"
  end
  f:close()
  return true, nil
end

local function joinPath(dir, name)
  local sep = (package.config:sub(1,1) == "\\" and "\\") or "/"
  if dir == "" then return name end
  if dir:sub(-1) == "/" or dir:sub(-1) == "\\" then return dir .. name end
  return dir .. sep .. name
end

local function logPerf(label, startedAt, extra)
  local elapsed = LoveCompat.getTime() - (startedAt or LoveCompat.getTime())
  if extra and extra ~= "" then
    DebugController.log("info", "LOAD_PERF", "%s duration=%.3fs %s", tostring(label), elapsed, tostring(extra))
  else
    DebugController.log("info", "LOAD_PERF", "%s duration=%.3fs", tostring(label), elapsed)
  end
end

local function pulseLoading(app, message, opts)
  if app and app.pulseSimpleLoading then
    app:pulseSimpleLoading(message, opts)
  end
end

--- Same present path as phase labels (honors LOADING_PRESENT_DELAY_SECONDS).
local function pulseLoadingProgress(app, message)
  pulseLoading(app, message)
end

local function formatLoadToast(seconds)
  seconds = math.max(0, tonumber(seconds) or 0)
  return string.format("Loaded in %.1f seconds", seconds)
end

local function projectPathForRom(romPath, ext)
  local dir, base = splitPath(romPath or "")
  local stem = canonicalProjectStem(base or "project")
  return joinPath(dir, stem .. "." .. tostring(ext))
end

local function normalizeRecentProjectBasePath(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  path = FilesystemPath.toAbsolutePath(path) or path
  local dir, base = splitPath(path)
  local stem = canonicalProjectStem(base or "")
  if stem == "" then
    return nil
  end
  local joined = joinPath(dir, stem)
  return FilesystemPath.toAbsolutePath(joined) or joined
end

local function resolveRecentProjectLoadPath(basePath, opts)
  opts = opts or {}
  local log = opts.log == true
  local normalized = normalizeRecentProjectBasePath(basePath)
  if not normalized then
    if log then
      DebugController.log("info", "RECENT_PROJECT", "resolve: normalize returned nil for %q", tostring(basePath))
    end
    return nil
  end

  local candidates = {
    normalized .. ".nes",
    normalized .. ".lua",
    normalized .. ".ppux",
    normalized .. "_edited.nes",
  }

  if log then
    DebugController.log(
      "info",
      "RECENT_PROJECT",
      "resolve: basePath=%q normalized=%q cwd=%q",
      tostring(basePath),
      tostring(normalized),
      tostring(FilesystemPath.getWorkingDirectory())
    )
  end

  for i, candidate in ipairs(candidates) do
    local absoluteCandidate = FilesystemPath.toAbsolutePath(candidate) or candidate
    local exists, err = fileExistsWithErr(absoluteCandidate)
    if log then
      DebugController.log(
        "info",
        "RECENT_PROJECT",
        "resolve: candidate[%d]=%q exists=%s err=%s",
        i,
        tostring(absoluteCandidate),
        tostring(exists),
        tostring(err)
      )
    end
    if exists then
      return absoluteCandidate
    end
  end

  return nil
end

--- Human-readable project file path for recent-menu tooltips (prefers .lua / .ppux sidecars).
local function resolveRecentProjectTooltipPath(basePath)
  local normalized = normalizeRecentProjectBasePath(basePath)
  if not normalized then
    return tostring(basePath or "")
  end

  for _, ext in ipairs({ ".lua", ".ppux" }) do
    local candidate = FilesystemPath.toAbsolutePath(normalized .. ext) or (normalized .. ext)
    if fileExists(candidate) then
      return candidate
    end
  end

  local loadPath = resolveRecentProjectLoadPath(normalized)
  if loadPath then
    return loadPath
  end

  return normalized .. ".lua"
end

local function pushUniquePath(list, seen, path)
  if type(path) ~= "string" or path == "" then return end
  if seen[path] then return end
  seen[path] = true
  list[#list + 1] = path
end

local function projectPathCandidatesForRom(romPath, ext)
  local candidates = {}
  local seen = {}
  local dir, base = splitPath(romPath or "")
  local stem = canonicalProjectStem(base or "project")
  local normalizedExt = tostring(ext or "")

  pushUniquePath(candidates, seen, projectPathForRom(romPath, normalizedExt))
  if stem ~= "" then
    pushUniquePath(candidates, seen, joinPath(dir, stem .. "." .. normalizedExt))
  end

  return candidates
end

local function setDefaultProjectPaths(app, romPath)
  app.projectPath = projectPathForRom(romPath, "lua")
  app.encodedProjectPath = projectPathForRom(romPath, "ppux")
  _G.projectPath = app.projectPath
end

local function normalizeArtifactPath(path, romPath, ext)
  local currentExt = fileExt(path)
  if type(path) == "string" and path ~= "" and currentExt == ext then
    return path
  end

  if type(romPath) == "string" and romPath ~= "" then
    return projectPathForRom(romPath, ext)
  end

  if type(path) == "string" and path ~= "" then
    local dir, base = splitPath(path)
    local stem = canonicalProjectStem(base or ("project." .. ext))
    if stem == "" then
      stem = "untitled"
    end
    return joinPath(dir, stem .. "." .. tostring(ext))
  end

  return nil
end

--- Default paths when saving a sketch-only workspace (no ROM on disk).
local function defaultUntitledProjectPaths(ext)
  local cwd = "."
  if love and love.filesystem and love.filesystem.getWorkingDirectory then
    local dir = love.filesystem.getWorkingDirectory()
    if type(dir) == "string" and dir ~= "" then
      cwd = dir
    end
  end
  return joinPath(cwd, "untitled." .. tostring(ext))
end

local function ensureProjectSavePaths(app, state)
  if not app then return end
  state = state or app.appEditState or {}
  local romPath = state.romOriginalPath

  if (type(romPath) ~= "string" or romPath == "") then
    if type(app.projectPath) ~= "string" or app.projectPath == "" then
      app.projectPath = defaultUntitledProjectPaths("lua")
    end
    if type(app.encodedProjectPath) ~= "string" or app.encodedProjectPath == "" then
      app.encodedProjectPath = defaultUntitledProjectPaths("ppux")
    end
  end

  app.projectPath = normalizeArtifactPath(app.projectPath, romPath, "lua")
  app.encodedProjectPath = normalizeArtifactPath(app.encodedProjectPath, romPath, "ppux")
  _G.projectPath = app.projectPath

  if app.projectPath and app.encodedProjectPath and app.projectPath == app.encodedProjectPath then
    app.projectPath = normalizeArtifactPath(nil, romPath, "lua")
      or normalizeArtifactPath(app.projectPath, nil, "lua")
      or defaultUntitledProjectPaths("lua")
    app.encodedProjectPath = normalizeArtifactPath(nil, romPath, "ppux")
      or normalizeArtifactPath(app.encodedProjectPath, nil, "ppux")
      or defaultUntitledProjectPaths("ppux")
    _G.projectPath = app.projectPath
  end
end

local function chooseAdjacentProjectPath(app)
  local candidates = {}
  local seen = {}
  local romPath = app and app.appEditState and app.appEditState.romOriginalPath or nil

  pushUniquePath(candidates, seen, app and app.projectPath or nil)
  pushUniquePath(candidates, seen, app and app.encodedProjectPath or nil)

  for _, path in ipairs(projectPathCandidatesForRom(romPath, "lua")) do
    pushUniquePath(candidates, seen, path)
  end
  for _, path in ipairs(projectPathCandidatesForRom(romPath, "ppux")) do
    pushUniquePath(candidates, seen, path)
  end

  for _, candidate in ipairs(candidates) do
    if fileExists(candidate) then
      return candidate, fileExt(candidate)
    end
  end

  return nil, nil
end

------------------------------------------------------------
-- RomProjectController
------------------------------------------------------------

local M = {}
local function fmtWin(win)
  if not win then return "<nil>" end
  return string.format(
    "%s(kind=%s,id=%s,title=%s,layers=%s)",
    tostring(win),
    tostring(win.kind),
    tostring(win._id),
    tostring(win.title),
    tostring(win.layers and #win.layers or 0)
  )
end

local function bindWindowManager(app)
  if not app or not app.wm then return end
  if app.taskbar then
    app.wm.taskbar = app.taskbar
  end
end

local function appHasLoadedRom(app)
  if app and type(app.hasLoadedROM) == "function" then
    return app:hasLoadedROM()
  end

  local state = app and app.appEditState or nil
  if not state then
    return false
  end
  if type(state.romSha1) == "string" and state.romSha1 ~= "" then
    return true
  end
  return type(state.romRaw) == "string"
    and #state.romRaw > 0
    and type(state.romOriginalPath) == "string"
    and state.romOriginalPath ~= ""
end

local function appHasOpenWindows(app)
  local wm = app and app.wm
  if not (wm and wm.getWindows) then
    return false
  end
  for _, w in ipairs(wm:getWindows() or {}) do
    if w and w._closed ~= true then
      return true
    end
  end
  return false
end

--- Windows that can be authored without a base .nes (sketch workflow / gallery).
local ROM_OPTIONAL_WINDOW_KINDS = {
  sketch_canvas = true,
  pattern_table = true,
  rom_palette = true,
  palette = true,
}

local function projectNeedsBaseRom(project)
  for _, w in ipairs((project and project.windows) or {}) do
    local kind = w and w.kind
    if not ROM_OPTIONAL_WINDOW_KINDS[kind] then
      return true
    end
  end
  return false
end

local function appCanSaveProject(app)
  return appHasLoadedRom(app) or appHasOpenWindows(app)
end

local function resetStateForNewROM(app)
  if UserInput and UserInput.resetRuntimeState then
    UserInput.resetRuntimeState()
  elseif SpriteController and SpriteController.endDrag then
    SpriteController.endDrag()
  end

  app.wm                      = WindowController.new()
  bindWindowManager(app)
  if app and app.taskbar and app.taskbar.resetWindowButtons then
    app.taskbar:resetWindowButtons()
  end
  app.winBank                 = nil
  app.edits                   = { banks = {} }
  app.projectPath             = nil
  app.encodedProjectPath      = nil
  app.currentBank             = 1
  app.syncDuplicateTiles      = false
  app.skipOverwriteConfirm    = false
  if app.undoRedo and app.undoRedo.clear then
    app.undoRedo:clear()
  end
  if app.tooltipController then
    app.tooltipController.visible = false
    app.tooltipController.candidateText = nil
    app.tooltipController.candidateKey = nil
    app.tooltipController.candidateImmediate = false
    app.tooltipController.lastMouseX = nil
    app.tooltipController.lastMouseY = nil
    app.tooltipController.stillSeconds = 0
  end
  if app.toastController then
    app.toastController.toasts = {}
    app.toastController.pressedToast = nil
    app.toastController.layoutDirty = true
  end
  if app.genericActionsModal and app.genericActionsModal.hide then
    app.genericActionsModal:hide()
  end
  if app.quitConfirmModal and app.quitConfirmModal.hide then
    app.quitConfirmModal:hide()
  end
  if app.pressEscAgainExitModal and app.pressEscAgainExitModal.hide then
    app.pressEscAgainExitModal:hide()
  end
  if app.saveOptionsModal and app.saveOptionsModal.hide then
    app.saveOptionsModal:hide()
  end
  if app.settingsModal and app.settingsModal.hide then
    app.settingsModal:hide()
  end
  if app.newWindowModal and app.newWindowModal.hide then
    app.newWindowModal:hide()
  end
  if app.renameWindowModal and app.renameWindowModal.hide then
    app.renameWindowModal:hide()
  end
  app._windowSnapshot         = nil
  app._windowSnapshotTimer    = 0
  app.appEditState.romRaw     = nil
  app.appEditState.romOriginalPath = nil
  app.appEditState.meta       = nil
  app.appEditState.chrBanksBytes = nil
  app.appEditState.originalChrBanksBytes = nil
  app.appEditState.currentBank = 1
  app.appEditState.romSha1    = nil
  app.appEditState.tilesPool  = {}
  app.appEditState.romTileViewMode = nil
  app.appEditState.romPatches = nil
  app.appEditState.tileSignatureIndex = nil
  app.appEditState.tileSignatureByTile = nil
  app.appEditState.tileSignatureIndexReady = false
  ChrBackingController.resetState(app.appEditState)
  if app.clearUnsavedChanges then
    app:clearUnsavedChanges()
  end
end

local function closeProjectState(app)
  if app.clearChrCanvasOnlyMode then
    app:clearChrCanvasOnlyMode()
  end
  resetStateForNewROM(app)
  if app.markTileInvalidationIndexDirty then
    app:markTileInvalidationIndexDirty()
  end
  app.statusText = "Drop an .nes ROM or open a existing project"
  app.lastEventText = app.statusText
  if app.taskbar and app.taskbar._refreshMenuItems then
    app.taskbar:_refreshMenuItems()
  end
end

local function readTextFromFileOrPath(fileOrPath)
  if type(fileOrPath) == "string" then
    local f, err = io.open(fileOrPath, "rb")
    if not f then return nil, err end
    local s = f:read("*a")
    f:close()
    return s
  end

  if not fileOrPath then
    return nil, "missing file"
  end

  if fileOrPath.open then
    fileOrPath:open("r")
  end
  local s = fileOrPath.read and fileOrPath:read() or nil
  if fileOrPath.close then
    fileOrPath:close()
  end
  if type(s) ~= "string" then
    return nil, "read failed"
  end
  return s
end

local function detectProjectFormat(path)
  local ext = fileExt(path)
  if ext == "ppux" then
    return "ppux"
  end
  if ext == "lua" then
    return "lua"
  end
  return nil
end

local function invalidProjectMessage(format, rawMessage)
  local label = (format == "ppux") and "PPUX project" or "Lua project"
  local msg = tostring(rawMessage or "")
  if msg == "" or msg == "lua" or msg == "ppux" then
    return "The file is not a valid " .. label .. "."
  end
  if msg:match("Invalid project format") then
    return "The file is not a valid " .. label .. "."
  end
  local syntaxDetail = msg:match("^Project file syntax error %b():%s*(.+)$")
  if syntaxDetail then
    return "Project syntax error: " .. syntaxDetail
  end
  local runtimeDetail = msg:match("^Project file runtime error %b():%s*(.+)$")
  if runtimeDetail then
    return "Project runtime error: " .. runtimeDetail
  end
  return msg
end

local function notifyProjectLoadError(app, message)
  if not app then
    return
  end
  if app.setStatus then
    app:setStatus(message)
  end
  if app.showToast then
    app:showToast("error", message)
  end
end

M._formatProjectLoadError = invalidProjectMessage
M._notifyProjectLoadError = notifyProjectLoadError

local function loadProjectFromString(projectPath, raw)
  local format = detectProjectFormat(projectPath)
  if not format then
    return nil, "Unsupported project file type: " .. tostring(projectPath), nil
  end
  local project, err
  if format == "ppux" then
    project, err = GameArtController.loadProjectPpuxString(raw, projectPath)
  else
    project, err = GameArtController.loadProjectLuaString(raw, projectPath)
  end
  return project, err, format
end

local function loadProjectFromPath(projectPath)
  local format = detectProjectFormat(projectPath)
  if not format then
    return nil, "Unsupported project file type: " .. tostring(projectPath), nil
  end
  local project, err
  if format == "ppux" then
    project, err = GameArtController.loadProjectPpux(projectPath)
  else
    project, err = GameArtController.loadProjectLua(projectPath)
  end
  return project, err, format
end

local function pushCandidate(candidates, seen, path)
  if type(path) ~= "string" or path == "" then return end
  if seen[path] then return end
  seen[path] = true
  candidates[#candidates + 1] = path
end

local function resolveRomPathForProject(projectPath)
  local dir, base = splitPath(projectPath or "")
  local stem = canonicalProjectStem(base or "")

  local candidates = {}
  local seen = {}

  if stem ~= "" then
    pushCandidate(candidates, seen, joinPath(dir, stem .. ".nes"))
    pushCandidate(candidates, seen, joinPath(dir, stem .. "_edited.nes"))
  end

  for _, candidate in ipairs(candidates) do
    if fileExists(candidate) then
      return candidate
    end
  end

  return nil, string.format(
    "Could not locate ROM for project: %s (expected %s.nes)",
    tostring(projectPath),
    tostring(stem ~= "" and stem or "project")
  )
end

-- Read ROM from either a LOVE File object or a file path string
local function readROMFromFile(app, fileOrPath)
  local state = app.appEditState
  local romPath
  local romData

  if type(fileOrPath) == "string" then
    -- File path provided (command-line argument)
    romPath = fileOrPath
    DebugController.log("info", "ROM", "Loading ROM file from path: %s", romPath)
    
    -- Open and read the file
    local f, err = io.open(romPath, "rb")
    if not f then
      app:setStatus("Failed to open ROM file: " .. tostring(err) .. " (" .. romPath .. ")")
      DebugController.log("info", "ROM", "Failed to open file: %s - %s", romPath, tostring(err))
      return false
    end
    
    -- Read all data at once
    romData = f:read("*all")  -- Use "*all" which is equivalent to "*a" but more explicit
    
    -- Close file immediately
    -- Note: file:close() returns true on success, nil on failure
    local closeOk = f:close()
    if not closeOk then
      DebugController.log("info", "ROM", "Warning: error closing file")
    end
    
    -- Check if read was successful
    if romData == nil or type(romData) ~= "string" then
      app:setStatus("Failed to read ROM file: " .. romPath .. " (read returned " .. type(romData) .. ")")
      DebugController.log("info", "ROM", "Read failed for file: %s (type: %s)", romPath, type(romData))
      return false
    end
    
    if #romData == 0 then
      app:setStatus("ROM file is empty: " .. romPath)
      DebugController.log("info", "ROM", "File is empty: %s", romPath)
      return false
    end
    
    DebugController.log("info", "ROM", "Successfully read %d bytes from file: %s", #romData, romPath)
  else
    -- LOVE File object provided (filedropped)
    if fileOrPath.getFilename then
      romPath = fileOrPath:getFilename()
      DebugController.log("info", "ROM", "Loading ROM file: %s", romPath)
    end
    
    fileOrPath:open("r")
    romData = fileOrPath:read()
    fileOrPath:close()
  end
  
  state.romOriginalPath = romPath
  state.romRaw = romData
  
  DebugController.log("info", "ROM", "ROM loaded, size: %d bytes", #state.romRaw)
  return true
end

local function syncDuplicateIndexesForLoad(app, state)
  if app and app.syncDuplicateTiles == true then
    ChrDuplicateSync.buildSyncGroups(state)
  else
    ChrDuplicateSync.clearSyncGroups(state)
  end
end

local function cloneChrBanksBytes(banks)
  local out = {}
  if type(banks) ~= "table" then
    return out
  end

  for bankIdx, bankBytes in ipairs(banks) do
    local cloned = {}
    if type(bankBytes) == "table" then
      for i = 1, #bankBytes do
        cloned[i] = bankBytes[i]
      end
    end
    out[bankIdx] = cloned
  end

  return out
end

local function parseROM(app)
  local state = app.appEditState
  local parseStartedAt = LoveCompat.getTime()

  pulseLoading(app, "Hashing ROM...")
  local hashStartedAt = LoveCompat.getTime()
  local sha, err
  if type(state.romRaw) == "string" and #state.romRaw > 0 then
    sha = sha1_hex(state.romRaw)
  else
    sha, err = sha1_file(state.romOriginalPath)
  end
  state.romSha1 = sha
  if not sha then
    app:setStatus("SHA-1 failed: " .. tostring(err))
    return false
  end
  logPerf("parseROM.hash", hashStartedAt)

  pulseLoading(app, "Parsing iNES header...")
  local inesStartedAt = LoveCompat.getTime()
  local ok, result = pcall(chr.parseINES, state.romRaw)
  if not ok then
    app:setStatus("Error: " .. tostring(result))
    return false
  end
  logPerf("parseROM.ines", inesStartedAt)

  state.meta          = result.meta
  pulseLoading(app, "Preparing CHR banks...")
  local chrBackingStartedAt = LoveCompat.getTime()
  local banks, backingErr = ChrBackingController.configureFromParsedINES(state, result)
  if not banks then
    app:setStatus("Error: " .. tostring(backingErr or "CHR backing setup failed"))
    return false
  end
  state.originalChrBanksBytes = cloneChrBanksBytes(state.chrBanksBytes)
  logPerf("parseROM.prepare_chr_banks", chrBackingStartedAt, string.format("banks=%d", #(state.chrBanksBytes or {})))

  if ChrBackingController.isRomRawMode(state) then
    local backing = ChrBackingController.getDescriptor(state) or {}
    DebugController.log(
      "info",
      "ROM",
      "CHR-RAM ROM detected; using ROM window pseudo banks: %d bank(s) from %d bytes (offset=%d)",
      #state.chrBanksBytes,
      tonumber(backing.dataSize) or 0,
      tonumber(backing.dataOffset) or 0
    )
  end

  logPerf("parseROM.total", parseStartedAt)
  return true
end

local function makeProjectPath(app)
  local state = app.appEditState
  setDefaultProjectPaths(app, state.romOriginalPath)
end

local function ensureBankTilesInner(state, bankIdx)
  BankViewController.ensureBankTiles(state, bankIdx)
end

local function rebuildBankWindowLayers(app, winBank, state)
  if not winBank then
    return
  end

  state.currentBank = winBank.currentBank or state.currentBank or 1
  BankViewController.rebuildBankWindowItems(
    winBank,
    state,
    winBank.orderMode or "normal",
    app and app.setStatus and function(text)
      app:setStatus(text)
    end or nil
  )
  state.currentBank = winBank.currentBank or state.currentBank or 1
end

local function addPlannedBank(banksSet, bankIdx)
  local n = tonumber(bankIdx)
  if not n then return end
  n = math.floor(n)
  if n < 1 then return end
  banksSet[n] = true
end

M._projectPathCandidatesForRom = projectPathCandidatesForRom
M._chooseAdjacentProjectPath = chooseAdjacentProjectPath
M._isEditedRomPath = isEditedRomPath
M._normalizeRecentProjectBasePath = normalizeRecentProjectBasePath
M._resolveRecentProjectLoadPath = resolveRecentProjectLoadPath
M._resolveRomPathForProject = resolveRomPathForProject
M.resolveRecentProjectLoadPath = resolveRecentProjectLoadPath
M.resolveRecentProjectTooltipPath = resolveRecentProjectTooltipPath

local function collectPlannedBanksFromWindowData(value, banksSet)
  if type(value) ~= "table" then return end

  for k, v in pairs(value) do
    if k == "bank" or k == "currentBank" then
      addPlannedBank(banksSet, v)
    elseif type(v) == "table" then
      collectPlannedBanksFromWindowData(v, banksSet)
    end
  end
end

local function collectPlannedBanksFromEdits(edits, banksSet)
  local banks = edits and edits.banks
  if type(banks) ~= "table" then return end

  for bankIdx in pairs(banks) do
    addPlannedBank(banksSet, bankIdx)
  end
end

local function registerPlannedBanksForLayout(data, opts)
  opts = opts or {}
  local banksSet = {}
  addPlannedBank(banksSet, data and data.currentBank)

  for _, win in ipairs((data and data.windows) or {}) do
    collectPlannedBanksFromWindowData(win, banksSet)
  end

  if opts.includeEdits ~= false then
    collectPlannedBanksFromEdits(data and data.edits, banksSet)
  end

  if next(banksSet) == nil then
    addPlannedBank(banksSet, opts.defaultBank)
  end

  local ordered = {}
  for bankIdx in pairs(banksSet) do
    ordered[#ordered + 1] = bankIdx
  end
  table.sort(ordered)

end

local function dbLayoutHasWindows(layout)
  return type(layout) == "table"
    and type(layout.windows) == "table"
    and #layout.windows > 0
end

M._dbLayoutHasWindows = dbLayoutHasWindows

--- Shared present for post-create hydrate phases (one pulse per distinct label).
local function makeLayoutBuildProgressHandlers(app, windowLabel)
  windowLabel = windowLabel or "Building project windows"
  local lastMessage = nil
  local function present(message)
    if type(message) ~= "string" or message == "" then
      return
    end
    -- Same label again is noise (not concurrency); keep the first pulse only.
    if message == lastMessage then
      return
    end
    pulseLoadingProgress(app, message)
    lastMessage = message
  end
  return {
    onProgress = function(_i, _total, _spec, _win)
      present(windowLabel .. "...")
    end,
    onPhase = function(message, _force)
      present(message)
    end,
  }
end

local function loadFromProject(app, project)
  local state = app.appEditState
  local loadStartedAt = LoveCompat.getTime()
  app.paletteGroupState = type(project.paletteGroupState) == "table" and TableUtils.deepcopy(project.paletteGroupState) or nil
  if project.syncDuplicateTiles ~= nil then
    app.syncDuplicateTiles = project.syncDuplicateTiles
  end
  app.skipOverwriteConfirm = project.skipOverwriteConfirm == true
  state.romPatches = GameArtController.normalizeRomPatches(project.romPatches)

  pulseLoading(app, "Building project windows...")
  local registerStartedAt = LoveCompat.getTime()
  registerPlannedBanksForLayout(project, {
    defaultBank = state.currentBank or 1,
    includeEdits = true,
  })
  logPerf("project.register_planned_banks", registerStartedAt)

  app.wm = WindowController.new()
  bindWindowManager(app)
  local function onPatternCanvasRestoreError(info)
    local title = tostring(
      (info and info.windowSpec and info.windowSpec.title)
      or (info and info.window and info.window.title)
      or "Sketch canvas"
    )
    local layerIndex = tonumber(info and info.layerIndex) or 0
    local reason = tostring(info and info.reason or "unknown error")
    if reason == "snapshot_hash_mismatch" then
      reason = "integrity check failed"
    end
    local message = string.format(
      "Pattern canvas restore failed for \"%s\" layer %d: %s",
      title,
      layerIndex,
      reason
    )
    app:setStatus(message)
    if app.showToast then
      app:showToast("error", message)
    end
  end
  local buildStartedAt = LoveCompat.getTime()
  local layoutProgress = makeLayoutBuildProgressHandlers(app, "Building project windows")
  local built, why = GameArtController.buildWindowsFromLayout(project, {
    wm          = app.wm,
    tilesPool   = state.tilesPool,
    ensureTiles = function(bankIdx) ensureBankTilesInner(state, bankIdx) end,
    romRaw      = state.romRaw,
    appEditState = state,
    chrBackingMode = ChrBackingController.getMode(state),
    onPatternCanvasRestoreError = onPatternCanvasRestoreError,
    onPhase = layoutProgress.onPhase,
  })

  if not built then
    notifyProjectLoadError(app, "Project load error: " .. tostring(why or "unknown"))
    return false
  end
  logPerf("project.build_windows", buildStartedAt, string.format("windows=%d", #(project.windows or {})))

  app.winBank             = built.bankWindow
  if app.winBank then
    pulseLoading(app, "Building bank pages...")
    -- Update app state to match CHR window's state
    state.currentBank = app.winBank.currentBank or built.currentBank or project.currentBank or 1
    app.winBank.currentBank = state.currentBank
    local bankWindowStartedAt = LoveCompat.getTime()
    rebuildBankWindowLayers(app, app.winBank, state)
    logPerf("project.rebuild_bank_window", bankWindowStartedAt, string.format("bank=%d", state.currentBank or -1))
  end

  -- Load edits (may be in compressed format from saved projects)
  local edits = project.edits or GameArtController.newEdits()
  pulseLoading(app, "Applying project edits...")
  local editsStartedAt = LoveCompat.getTime()
  -- Apply edits first (applyEdits handles decompression internally)
  GameArtController.applyEdits(edits, state.tilesPool, state.chrBanksBytes,
    function(bankIdx) ensureBankTilesInner(state, bankIdx) end)
  -- Store edits in decompressed format for runtime use (easier to add new edits)
  app.edits = GameArtController.decompressEdits(edits)
  logPerf("project.apply_edits", editsStartedAt)

  do
    local seen = {}
    GameArtController.iterEditedTileIndices(edits, function(bankIdx, tileIdx)
      local key = tostring(bankIdx) .. ":" .. tostring(tileIdx)
      if seen[key] then
        return
      end
      seen[key] = true
      BankCanvasSupport.invalidateTile(app, bankIdx, tileIdx)
    end)
  end

  pulseLoading(app, "Indexing duplicate tiles...")
  local dupesStartedAt = LoveCompat.getTime()
  syncDuplicateIndexesForLoad(app, state)
  logPerf("project.sync_duplicate_indexes", dupesStartedAt, string.format("enabled=%s", tostring(app.syncDuplicateTiles == true)))
  
  -- Restore selected pixel brush color
  if project.currentColor ~= nil then
    app.currentColor = project.currentColor
  end
  
  -- Sync active palette windows to the shader palette manager
  for _, win in ipairs(app.wm:getWindows()) do
    if win.isPalette and win.activePalette then
      win:syncToGlobalPalette()
    end
  end

  pulseLoading(app, "Refreshing linked pattern tables...")
  local function stripRuntimePatternTableRefLayers()
    local PatternTableDisplayController = require("controllers.game_art.pattern_table_display_controller")
    PatternTableDisplayController.refreshAllPatternTableWindows(app.wm, {
      tilesPool = state.tilesPool,
      ensureTiles = function(bankIdx) ensureBankTilesInner(state, bankIdx) end,
      appEditState = state,
    })
    local stripped = 0
    for _, win in ipairs(app.wm:getWindows() or {}) do
      if win and win.kind == "ppu_frame" and win.removePatternReferenceLayers then
        stripped = stripped + win:removePatternReferenceLayers()
      end
    end
    return stripped
  end
  stripRuntimePatternTableRefLayers()

  app:setStatus("Loaded user project")
  
  -- Create toolbars for all windows
  pulseLoading(app, "Creating toolbars...")
  local ToolbarController = require("controllers.window.toolbar_controller")
  local toolbarsStartedAt = LoveCompat.getTime()
  ToolbarController.createToolbarsForWindows(app)
  logPerf("project.create_toolbars", toolbarsStartedAt)
  local AppTopToolbarController = require("controllers.app.app_top_toolbar_controller")
  AppTopToolbarController.applyLoadedLayoutYOffset(app)
  if app.refreshGroupedPaletteWindows then
    app:refreshGroupedPaletteWindows()
  end
  logPerf("project.total", loadStartedAt)
  
  return true
end

local function loadFromDBLayout(app, sha)
  local state = app.appEditState
  local loadStartedAt = LoveCompat.getTime()

  local layout = GameArtController.getLayout(sha)
  if not layout then return false end
  app.paletteGroupState = type(layout.paletteGroupState) == "table" and TableUtils.deepcopy(layout.paletteGroupState) or nil
  if layout.syncDuplicateTiles ~= nil then
    app.syncDuplicateTiles = layout.syncDuplicateTiles == true
  end
  app.skipOverwriteConfirm = layout.skipOverwriteConfirm == true
  if not dbLayoutHasWindows(layout) then
    DebugController.log("info", "ROM", "DB layout is empty for SHA-1 %s; falling back to default layout", tostring(sha))
    return false
  end

  pulseLoading(app, "Building default windows...")
  local registerStartedAt = LoveCompat.getTime()
  registerPlannedBanksForLayout(layout, {
    defaultBank = state.currentBank or 1,
    includeEdits = false,
  })
  logPerf("db_layout.register_planned_banks", registerStartedAt)

  app.wm = WindowController.new()
  bindWindowManager(app)
  local function onPatternCanvasRestoreError(info)
    local title = tostring(
      (info and info.windowSpec and info.windowSpec.title)
      or (info and info.window and info.window.title)
      or "Sketch canvas"
    )
    local layerIndex = tonumber(info and info.layerIndex) or 0
    local reason = tostring(info and info.reason or "unknown error")
    if reason == "snapshot_hash_mismatch" then
      reason = "integrity check failed"
    end
    local message = string.format(
      "Pattern canvas restore failed for \"%s\" layer %d: %s",
      title,
      layerIndex,
      reason
    )
    app:setStatus(message)
    if app.showToast then
      app:showToast("error", message)
    end
  end
  local buildStartedAt = LoveCompat.getTime()
  local layoutProgress = makeLayoutBuildProgressHandlers(app, "Building default windows")
  local built, why = GameArtController.buildWindowsFromLayout(layout, {
    wm          = app.wm,
    tilesPool   = state.tilesPool,
    ensureTiles = function(bankIdx) ensureBankTilesInner(state, bankIdx) end,
    romRaw      = state.romRaw,
    chrBackingMode = ChrBackingController.getMode(state),
    onPatternCanvasRestoreError = onPatternCanvasRestoreError,
    onPhase = layoutProgress.onPhase,
  })

  if not built then
    app:setStatus("Layout load error: " .. tostring(why or "unknown"))
    return true -- layout existed, but failed
  end
  logPerf("db_layout.build_windows", buildStartedAt, string.format("windows=%d", #(layout.windows or {})))

  app.winBank       = built.bankWindow
  if app.winBank then
    pulseLoading(app, "Building bank pages...")
    state.currentBank = app.winBank.currentBank or built.currentBank or 1
    app.winBank.currentBank = state.currentBank
    local bankWindowStartedAt = LoveCompat.getTime()
    rebuildBankWindowLayers(app, app.winBank, state)
    logPerf("db_layout.rebuild_bank_window", bankWindowStartedAt, string.format("bank=%d", state.currentBank or -1))
  end

  pulseLoading(app, "Indexing duplicate tiles...")
  local dupesStartedAt = LoveCompat.getTime()
  syncDuplicateIndexesForLoad(app, state)
  logPerf("db_layout.sync_duplicate_indexes", dupesStartedAt, string.format("enabled=%s", tostring(app.syncDuplicateTiles == true)))

  pulseLoading(app, "Refreshing linked pattern tables...")
  local function stripRuntimePatternTableRefLayers()
    local PatternTableDisplayController = require("controllers.game_art.pattern_table_display_controller")
    PatternTableDisplayController.refreshAllPatternTableWindows(app.wm, {
      tilesPool = state.tilesPool,
      ensureTiles = function(bankIdx) ensureBankTilesInner(state, bankIdx) end,
      appEditState = state,
    })
    local stripped = 0
    for _, win in ipairs(app.wm:getWindows() or {}) do
      if win and win.kind == "ppu_frame" and win.removePatternReferenceLayers then
        stripped = stripped + win:removePatternReferenceLayers()
      end
    end
    return stripped
  end
  stripRuntimePatternTableRefLayers()

  app:setStatus("Loaded DB layout")
  
  -- Create toolbars for all windows
  pulseLoading(app, "Creating toolbars...")
  local ToolbarController = require("controllers.window.toolbar_controller")
  local toolbarsStartedAt = LoveCompat.getTime()
  ToolbarController.createToolbarsForWindows(app)
  logPerf("db_layout.create_toolbars", toolbarsStartedAt)
  do
    local AppTopToolbarController = require("controllers.app.app_top_toolbar_controller")
    AppTopToolbarController.applyLoadedLayoutYOffset(app)
  end
  if app.refreshGroupedPaletteWindows then
    app:refreshGroupedPaletteWindows()
  end

  DebugController.log("info", "ROM", "Loaded DB layout: %s", sha)
  DebugController.log("info", "ROM", "  #windows = %d", #(layout.windows or {}))
  logPerf("db_layout.total", loadStartedAt)
  
  return true
end

local function createDefaultWindows(app)
  local state = app.appEditState
  state.currentBank = 1
  app.paletteGroupState = nil
  local createStartedAt = LoveCompat.getTime()

  pulseLoading(app, "Building default windows...")
  local useRomWindow = ChrBackingController.isRomRawMode(state)
  local winCtor = useRomWindow and RomWindow or require("ui.windows_system.chr_bank_window")
  local winBank = winCtor.new(30, 30, 8, 8, 16, 32, 2, {
    visibleRows = 16,
    visibleCols = 16,
  })

  app.winBank = winBank
  app.wm:add(winBank)

  -- Unknown ROM fallback should still provide one generic palette window so
  -- palette-aware rendering/import paths have an explicit UI source.
  local paletteWin = PaletteWindow.new(
    500, 30, 1,
    "smooth_fbx",
    1, 4,
    {
      activePalette = true,
      title = "Generic palette",
    }
  )
  paletteWin._id = "palette_01"
  app.wm:add(paletteWin)

  local staticWin = StaticArtWindow.new(300, 30, 8, 8, 8, 8, 3, {
    visibleRows = 8,
    visibleCols = 8,
    title = "Static Art (tiles)",
    nonActiveLayerOpacity = 1.0,
  })
  staticWin._id = "default_static_tiles"
  staticWin:addLayer({
    opacity = 1.0,
    name = "Layer 1",
    kind = "tile",
  })
  app.wm:add(staticWin)

  local animationWin = AnimationWindow.new(500, 84, 8, 8, 8, 8, 2, {
    visibleRows = 8,
    visibleCols = 8,
    title = "Animation (sprites)",
    nonActiveLayerOpacity = 0.0,
  })
  animationWin._id = "default_animation_sprites"
  animationWin:addLayer({
    opacity = 1.0,
    name = "Frame 1",
    kind = "sprite",
    mode = "8x8",
    originX = 0,
    originY = 0,
  })
  if animationWin.updateLayerOpacities then
    animationWin:updateLayerOpacities()
  end
  app.wm:add(animationWin)

  app.wm:setFocus(winBank)

  if winBank.setCurrentBank then
    winBank:setCurrentBank(1)
  else
    winBank.currentBank = 1
    winBank.activeLayer = 1
  end
  winBank.orderMode = "normal"
  state.currentBank = 1
  pulseLoading(app, "Building bank pages...")
  local bankWindowStartedAt = LoveCompat.getTime()
  rebuildBankWindowLayers(app, winBank, state)
  logPerf("default_layout.rebuild_bank_window", bankWindowStartedAt, "bank=1")

  pulseLoading(app, "Indexing duplicate tiles...")
  local dupesStartedAt = LoveCompat.getTime()
  syncDuplicateIndexesForLoad(app, state)
  logPerf("default_layout.sync_duplicate_indexes", dupesStartedAt, string.format("enabled=%s", tostring(app.syncDuplicateTiles == true)))

  app:setStatus("Loaded default layout")
  
  -- Create toolbars for all windows
  pulseLoading(app, "Creating toolbars...")
  local ToolbarController = require("controllers.window.toolbar_controller")
  local toolbarsStartedAt = LoveCompat.getTime()
  ToolbarController.createToolbarsForWindows(app)
  if app.refreshGroupedPaletteWindows then
    app:refreshGroupedPaletteWindows()
  end
  logPerf("default_layout.create_toolbars", toolbarsStartedAt)
  logPerf("default_layout.total", createStartedAt)
end

-- Unified ROM loading function that works for both file drops and command-line arguments
function M.loadROM(app, fileOrPath)
  if not fileOrPath then
    return false
  end
  local sourcePath = type(fileOrPath) == "string" and fileOrPath or (fileOrPath.getFilename and fileOrPath:getFilename())
  local sourceExt = detectProjectFormat(sourcePath)
  if sourceExt == "lua" or sourceExt == "ppux" then
    return M.loadProjectFile(app, fileOrPath)
  end
  local loadStartedAt = LoveCompat.getTime()
  if app and app.beginSimpleLoading then
    app:beginSimpleLoading("Opening workspace...")
  end

  local function finish(ok)
    if app and app.endSimpleLoading then
      app:endSimpleLoading()
    end
    if ok and app and app.showToast then
      --app:showToast("info", formatLoadToast(LoveCompat.getTime() - loadStartedAt))
    end
    return ok
  end

  -- Reset state for new ROM
  resetStateForNewROM(app)
  pulseLoading(app, "Reading ROM...")
  
  -- Read ROM file (handles both File objects and file paths)
  local readStartedAt = LoveCompat.getTime()
  if not readROMFromFile(app, fileOrPath) then
    return finish(false)
  end
  logPerf("loadROM.read_file", readStartedAt)
  
  -- Make project path
  makeProjectPath(app)
  
  -- Try to load project file
  local state = app.appEditState
  local detectedProjectPath = chooseAdjacentProjectPath(app)
  local project, loadErr
  local loadedProjectFormat = nil
  if detectedProjectPath then
    project, loadErr, loadedProjectFormat = loadProjectFromPath(detectedProjectPath)
    if loadedProjectFormat == "lua" then
      app.projectPath = detectedProjectPath
      _G.projectPath = app.projectPath
    elseif loadedProjectFormat == "ppux" then
      app.encodedProjectPath = detectedProjectPath
    end
  end

  if project and isEditedRomPath(sourcePath) then
    local baseRomPath = resolveRomPathForProject(detectedProjectPath)
    if type(baseRomPath) == "string" and baseRomPath ~= "" and baseRomPath ~= state.romOriginalPath then
      pulseLoading(app, "Switching to base ROM...")
      local rereadStartedAt = LoveCompat.getTime()
      if not readROMFromFile(app, baseRomPath) then
        return finish(false)
      end
      makeProjectPath(app)
      if loadedProjectFormat == "lua" then
        app.projectPath = detectedProjectPath
        _G.projectPath = app.projectPath
      elseif loadedProjectFormat == "ppux" then
        app.encodedProjectPath = detectedProjectPath
      end
      logPerf("loadROM.swap_to_base_rom", rereadStartedAt, string.format("from=%s", tostring(sourcePath)))
    end
  end

  -- Apply optional project ROM patches before parsing the ROM into banks/windows.
  if project and project.syncDuplicateTiles ~= nil then
    app.syncDuplicateTiles = project.syncDuplicateTiles
  end
  if project then
    app.skipOverwriteConfirm = project.skipOverwriteConfirm == true
  end
  if project then
    pulseLoading(app, "Applying ROM patches...")
    local patchStartedAt = LoveCompat.getTime()
    state.romPatches = GameArtController.normalizeRomPatches(project.romPatches)
    if state.romPatches then
      local patched, patchErr, applied = GameArtController.applyRomPatches(state.romRaw, state.romPatches)
      if not patched then
        notifyProjectLoadError(app, "ROM patch apply error: " .. tostring(patchErr or "unknown"))
        return finish(false)
      end
      state.romRaw = patched
      DebugController.log("info", "ROM_PATCH", "Applied %d project ROM patch(es)", applied or 0)
    end
    logPerf("loadROM.apply_rom_patches", patchStartedAt, string.format("hasPatches=%s", tostring(state.romPatches ~= nil)))
  else
    state.romPatches = nil
  end
  captureRomOamBaseline(state)

  -- Parse ROM after optional project patches have been applied.
  if not parseROM(app) then
    return finish(false)
  end

  if project then
    if not loadFromProject(app, project) then
      return finish(false)
    end
  else
    -- Log why project loading failed (file doesn't exist, parse error, etc.)
    if loadErr then
      local message = invalidProjectMessage(loadedProjectFormat, loadErr)
      DebugController.log("error", "ROM", "Project file error: %s", message)
      -- Show error to user but continue loading (fall back to DB layout or default)
      notifyProjectLoadError(app, message)
    else
      DebugController.log("info", "ROM", "Project file not found near ROM: %s", tostring(state.romOriginalPath or "unknown"))
    end
    
    -- Fall back to DB layout or default windows
    local sha = state.romSha1
    local okLayout = loadFromDBLayout(app, sha)
    if not okLayout then
      createDefaultWindows(app)
    end
  end

  logPerf("loadROM.total", loadStartedAt)
  if app and app.recordRecentProject then
    app:recordRecentProject(state.romOriginalPath or sourcePath)
  end
  return finish(true)
end

function M.loadProjectFile(app, fileOrPath)
  if not fileOrPath then
    return false
  end

  local projectPath = type(fileOrPath) == "string" and fileOrPath or (fileOrPath.getFilename and fileOrPath:getFilename())
  local projectFormat = detectProjectFormat(projectPath)
  if not projectFormat then
    notifyProjectLoadError(app, "Unsupported project file type")
    return false
  end

  local loadStartedAt = LoveCompat.getTime()
  if app and app.beginSimpleLoading then
    app:beginSimpleLoading("Opening workspace...")
  end
  local function finish(ok)
    if app and app.endSimpleLoading then
      app:endSimpleLoading()
    end
    if ok and app and app.showToast then
      app:showToast("info", formatLoadToast(LoveCompat.getTime() - loadStartedAt))
    end
    return ok
  end

  pulseLoading(app, "Reading project...")
  local rawProject, rawErr = readTextFromFileOrPath(fileOrPath)
  if not rawProject then
    notifyProjectLoadError(app, "Failed to read project file: " .. tostring(rawErr))
    return finish(false)
  end

  pulseLoading(app, "Parsing project...")
  local project, loadErr
  project, loadErr, projectFormat = loadProjectFromString(projectPath, rawProject)
  if not project then
    local message = invalidProjectMessage(projectFormat, loadErr or "Project load failed")
    notifyProjectLoadError(app, message)
    return finish(false)
  end

  pulseLoading(app, "Resolving base ROM...")
  local romPath, romErr = resolveRomPathForProject(projectPath)
  local needsRom = projectNeedsBaseRom(project)
  if needsRom and not romPath then
    notifyProjectLoadError(app, romErr or "Could not locate base ROM for project")
    return finish(false)
  end

  resetStateForNewROM(app)

  if romPath then
    pulseLoading(app, "Reading ROM...")
    if not readROMFromFile(app, romPath) then
      return finish(false)
    end
    setDefaultProjectPaths(app, romPath)
  else
    -- Sketch / pattern-table / palette-only project: no .nes required.
    setDefaultProjectPaths(app, projectPath)
  end
  if projectFormat == "lua" then
    app.projectPath = projectPath
    _G.projectPath = app.projectPath
  else
    app.encodedProjectPath = projectPath
  end
  if not romPath then
    -- Align sibling .lua / .ppux paths so Save opens in this folder with this stem.
    local dir, base = splitPath(projectPath)
    local stem = canonicalProjectStem(base or "untitled")
    if stem == "" then
      stem = "untitled"
    end
    local luaPath = joinPath(dir, stem .. ".lua")
    local ppuxPath = joinPath(dir, stem .. ".ppux")
    if projectFormat == "lua" then
      app.projectPath = projectPath
      app.encodedProjectPath = ppuxPath
    else
      app.projectPath = luaPath
      app.encodedProjectPath = projectPath
    end
    _G.projectPath = app.projectPath
    app._openFileModalLastDirs = app._openFileModalLastDirs or {}
    app._openFileModalLastDirs.saveProject = (dir ~= "" and dir) or "."
  end

  local state = app.appEditState
  if project.syncDuplicateTiles ~= nil then
    app.syncDuplicateTiles = project.syncDuplicateTiles
  end
  app.skipOverwriteConfirm = project.skipOverwriteConfirm == true
  pulseLoading(app, "Applying ROM patches...")
  state.romPatches = GameArtController.normalizeRomPatches(project.romPatches)
  if romPath and state.romPatches then
    local patched, patchErr, applied = GameArtController.applyRomPatches(state.romRaw, state.romPatches)
    if not patched then
      notifyProjectLoadError(app, "ROM patch apply error: " .. tostring(patchErr or "unknown"))
      return finish(false)
    end
    state.romRaw = patched
    DebugController.log("info", "ROM_PATCH", "Applied %d project ROM patch(es)", applied or 0)
  elseif not romPath then
    state.romPatches = nil
  end

  if romPath then
    if not parseROM(app) then
      return finish(false)
    end
  else
    state.romRaw = state.romRaw or ""
    state.chrBanksBytes = state.chrBanksBytes or {}
    state.originalChrBanksBytes = state.originalChrBanksBytes or {}
    state.tilesPool = state.tilesPool or {}
  end
  captureRomOamBaseline(state)

  if not loadFromProject(app, project) then
    return finish(false)
  end

  logPerf("loadProjectFile.total", loadStartedAt, string.format("format=%s", tostring(projectFormat)))
  if app and app.recordRecentProject then
    app:recordRecentProject(romPath or projectPath)
  end
  return finish(true)
end

function M.requestLoad(app, fileOrPath)
  if not fileOrPath then
    return false
  end

  local hasUnsaved = app and app.hasUnsavedChanges and app:hasUnsavedChanges()
  if not hasUnsaved then
    return M.loadROM(app, fileOrPath)
  end

  local modal = app and app.genericActionsModal
  if not (modal and modal.show) then
    return M.loadROM(app, fileOrPath)
  end

  local function proceed()
    return M.loadROM(app, fileOrPath)
  end

  modal:show("Unsaved Changes", {
    {
      text = "Save current and open",
      callback = function()
        local ok = true
        if app and app.saveAllArtifacts then
          ok = app:saveAllArtifacts({ toast = false })
        elseif app and app.saveBeforeQuit then
          ok = app:saveBeforeQuit()
        end
        if ok then
          proceed()
        end
      end,
    },
    {
      text = "Open without saving current",
      callback = function()
        proceed()
      end,
    },
    {
      text = "Cancel",
      callback = function()
      end,
    },
  })
  return true
end

function M.closeProject(app)
  if not app then
    return false
  end
  closeProjectState(app)
  return true
end

function M.handleFileDropped(app, file)
  -- Check if this is a PNG file for image import
  local filename = file:getFilename()
  local isPNG = filename:match("%.png$") or filename:match("%.PNG$")
  
  if isPNG then
    local SketchCanvasPackController = require("controllers.game_art.sketch_canvas_pack_controller")
    local wm = app.wm
    local focusedWin = wm and wm:getFocus()
    local mouse = ResolutionController:getScaledMouse(true)
    local winBelowMouse = wm and wm:windowAt(mouse.x, mouse.y)
    local targetWin = winBelowMouse or focusedWin
    DebugController.log(
      "info",
      "PNG_DROP",
      "Dropped PNG '%s' mouse=(%.1f,%.1f) focused=%s underMouse=%s target=%s",
      tostring(filename),
      tonumber(mouse and mouse.x or -1) or -1,
      tonumber(mouse and mouse.y or -1) or -1,
      fmtWin(focusedWin),
      fmtWin(winBelowMouse),
      fmtWin(targetWin)
    )

    -- Sketch canvas PNG pack (no ROM required): paint -> pack -> linked Pattern table.
    if WindowCaps.isSketchCanvas(targetWin) then
      DebugController.log("info", "PNG_DROP", "Routing PNG to Sketch canvas import for %s", fmtWin(targetWin))
      local function finishSketchImport(ok, packOrErr)
        local msg = SketchCanvasPackController.formatPngImportStatus(ok, packOrErr)
        app:setStatus(msg)
        if ok and app.markUnsaved then
          app:markUnsaved("pixel_edit")
        end
        if ok and app.showToast then
          app:showToast("info", msg)
        elseif not ok and app.showToast and packOrErr ~= SketchCanvasPackController.PNG_IMPORT_NEEDS_CONFIRM then
          app:showToast("error", msg)
        end
      end

      -- Async loading path (window bar overlay). Off by default; set
      -- PNG_IMPORT_USE_ASYNC_LOADING to re-enable without restoring this block.
      if SketchCanvasPackController.PNG_IMPORT_USE_ASYNC_LOADING == true then
        local function startImportJob()
          local okStart, startErr = SketchCanvasPackController.startPngImportJob(
            app,
            targetWin,
            file,
            wm,
            {
              app = app,
              confirmed = true,
              onFinish = finishSketchImport,
            }
          )
          if not okStart then
            finishSketchImport(false, startErr)
          end
        end

        if SketchCanvasPackController.isPngImportJobActive(app) then
          finishSketchImport(false, "import_busy")
          return
        end

        if SketchCanvasPackController.needsPngImportReplaceConfirm(targetWin, wm) then
          local modal = app.confirmModal
          if not (modal and modal.show) then
            app:setStatus("Sketch PNG import needs confirm, but no confirm modal is available")
            return
          end
          modal:show({
            title = "Replace pattern table?",
            message = "This will replace all items",
            onYes = function()
              startImportJob()
            end,
            onNo = function()
              app:setStatus("Sketch PNG import cancelled")
            end,
          })
          return
        end

        startImportJob()
        return
      end

      local ok, packOrErr, pending = SketchCanvasPackController.importPngToSketchCanvas(
        targetWin,
        file,
        wm,
        { app = app }
      )
      if not ok and packOrErr == SketchCanvasPackController.PNG_IMPORT_NEEDS_CONFIRM then
        local modal = app.confirmModal
        if not (modal and modal.show) then
          app:setStatus("Sketch PNG import needs confirm, but no confirm modal is available")
          return
        end
        modal:show({
          title = "Replace pattern table?",
          message = "This will replace all items",
          onYes = function()
            local ok2, packOrErr2 = SketchCanvasPackController.importPngToSketchCanvas(
              targetWin,
              file,
              wm,
              { app = app, confirmed = true, pending = pending }
            )
            finishSketchImport(ok2, packOrErr2)
          end,
          onNo = function()
            app:setStatus("Sketch PNG import cancelled")
          end,
        })
        return
      end
      finishSketchImport(ok, packOrErr)
      return
    end

    if not appHasLoadedRom(app) then
      app:setStatus("Open a ROM before importing PNGs.")
      return
    end

    -- CHR banks and ROM banks share kind "chr". ROM banks set isRomWindow.
    if WindowCaps.isChrLike(targetWin) then
      local startCol, startRow = 0, 0
      if targetWin.getSelected then
        local col, row = targetWin:getSelected()
        if type(col) == "number" and type(row) == "number" then
          startCol, startRow = col, row
        end
      end
      if not app.edits then
        app.edits = GameArtController.newEdits()
      end
      local ImageImportController = require("controllers.rom.image_import_controller")
      local ok, msg = ImageImportController.importImageToCHRWindow(
        file,
        targetWin,
        startCol,
        startRow,
        app.appEditState,
        app.edits,
        targetWin.orderMode or "normal",
        app.undoRedo,
        app
      )
      msg = msg or (ok and "PNG imported" or "PNG import failed")
      app:setStatus(msg)
      if ok then
        if app.markUnsaved then
          app:markUnsaved("pixel_edit")
        end
        if app.showToast then
          app:showToast("info", msg)
        end
      elseif app.showToast then
        app:showToast("error", msg)
      end
      DebugController.log(
        "info",
        "PNG_DROP",
        "CHR/ROM PNG import win=%s rom=%s start=(%d,%d) order=%s ok=%s msg=%s",
        fmtWin(targetWin),
        tostring(targetWin.isRomWindow == true),
        startCol,
        startRow,
        tostring(targetWin.orderMode or "normal"),
        tostring(ok),
        tostring(msg)
      )
      return
    end

    local function isOamOrPpuSpritePngTarget(win)
      if not (win and win.layers) then
        return false
      end
      if WindowCaps.isOamAnimation(win) then
        for _, L in ipairs(win.layers) do
          if L and L.kind == "sprite" then
            DebugController.log("info", "PNG_DROP", "isOamOrPpuSpritePngTarget(%s)=true (oam)", fmtWin(win))
            return true
          end
        end
        DebugController.log("info", "PNG_DROP", "isOamOrPpuSpritePngTarget(%s)=false (oam, no sprite layer)", fmtWin(win))
        return false
      end
      if WindowCaps.isPpuFrame(win) then
        local activeIndex = win.getActiveLayerIndex and win:getActiveLayerIndex() or win.activeLayer or 1
        local activeLayer = win.layers[activeIndex]
        local ok = activeLayer and activeLayer.kind == "sprite"
        DebugController.log(
          "info",
          "PNG_DROP",
          "isOamOrPpuSpritePngTarget(%s) ppu activeLayer=%s activeKind=%s result=%s",
          fmtWin(win),
          tostring(activeIndex),
          tostring(activeLayer and activeLayer.kind or nil),
          tostring(ok)
        )
        return ok == true
      end
      return false
    end

    -- Sprite PNG import: OAM Animation, or PPU Frame with sprite layer active.
    local spriteTargetWin = isOamOrPpuSpritePngTarget(targetWin) and targetWin or nil
    DebugController.log("info", "PNG_DROP", "spriteTargetWin=%s", fmtWin(spriteTargetWin))
    
    if spriteTargetWin and SpriteController.handleSpritePngDrop(app, file, spriteTargetWin) then
      DebugController.log("info", "PNG_DROP", "Sprite PNG drop handled by SpriteController for %s", fmtWin(spriteTargetWin))
      return
    end
    DebugController.log("info", "PNG_DROP", "SpriteController did not handle PNG for %s", fmtWin(spriteTargetWin))

    -- PPU Frame nametable: match each 8x8 quad to the linked pattern table.
    -- Clipboard image paste stays a pixel paint and does not come through here.
    if WindowCaps.isPpuFrame(targetWin) then
      local activeIndex = targetWin.getActiveLayerIndex and targetWin:getActiveLayerIndex() or targetWin.activeLayer or 1
      local activeLayer = targetWin.layers and targetWin.layers[activeIndex]
      if activeLayer and activeLayer.kind == "tile" then
        local NametableUnscrambleController = require("controllers.ppu.nametable_unscramble_controller")
        local tilesPool = app.appEditState and app.appEditState.tilesPool
        DebugController.log("info", "PNG_DROP", "Routing PNG to nametable unscramble for %s", fmtWin(targetWin))
        local ok, msg = NametableUnscrambleController.unscrambleFromPNG(targetWin, file, tilesPool, 0, app)
        msg = msg or (ok and "Nametable unscrambled" or "Nametable unscramble failed")
        app:setStatus(msg)
        if ok then
          if app.markUnsaved then
            app:markUnsaved("pixel_edit")
          end
          if app.showToast then
            app:showToast("info", msg)
          end
        elseif app.showToast then
          app:showToast("error", msg)
        end
        return
      end
    end

    DebugController.log("warning", "PNG_DROP", "No compatible PNG drop target. targetWin=%s", fmtWin(targetWin))
    app:setStatus("Drop a PNG on a Sketch canvas, CHR bank, ROM bank, OAM Animation, or PPU Frame sprite layer")
    return
  end
  
  -- Default behavior: handle as ROM/project file using the guarded loader
  local filename = file and file.getFilename and file:getFilename() or file
  M.requestLoad(app, filename or file)
end

function M.saveProject(app)
  if not appCanSaveProject(app) then
    app:setStatus("Nothing to save (create a window or open a ROM first).")
    return false
  end

  local state = app.appEditState

  ensureProjectSavePaths(app, state)

  if not app.edits then
    app.edits = GameArtController.newEdits()
  end

  local project = GameArtController.snapshotProject(
    app.wm,
    app.winBank,
    state and state.currentBank,
    app.edits,
    app
  )
  local ok, err = GameArtController.saveProjectLua(app.projectPath, project)
  app:setStatus(
    ok and ("Saved project: " .. app.projectPath)
      or ("Project save failed: " .. tostring(err))
  )
  return ok
end

function M.saveEncodedProject(app)
  if not appCanSaveProject(app) then
    app:setStatus("Nothing to save (create a window or open a ROM first).")
    return false
  end

  local state = app.appEditState

  ensureProjectSavePaths(app, state)

  if not app.edits then
    app.edits = GameArtController.newEdits()
  end

  local project = GameArtController.snapshotProject(
    app.wm,
    app.winBank,
    state and state.currentBank,
    app.edits,
    app
  )
  local ok, err = GameArtController.saveProjectPpux(app.encodedProjectPath, project)
  app:setStatus(
    ok and ("Saved encoded project: " .. app.encodedProjectPath)
      or ("Encoded project save failed: " .. tostring(err))
  )
  return ok
end

return M
