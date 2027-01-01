-- App core: window manager, modals, ROM/edit state, and wiring into feature modules.
-- Large method groups live in core_controller_*.lua (same pattern as save_settings / lifecycle / draw / input).

local WindowController = require("controllers.window.window_controller")
local UndoRedoController = require("controllers.input_support.undo_redo_controller")

local GenericActionsModal = require("ui.modals.generic_actions_modal")
local NewWindowTypeModal = require("ui.modals.new_window_type_modal")
local NewWindowModal = require("ui.modals.new_window_modal")
local OpenProjectModal = require("ui.modals.open_project_modal")
local PPUFrameAddSpriteModal = require("ui.modals.ppu_frame_add_sprite_modal")
local PPUFrameSpriteLayerModeModal = require("ui.modals.ppu_frame_sprite_layer_mode_modal")
local SpriteBankOverrideModal = require("ui.modals.sprite_bank_override_modal")
local PPUFrameRangeModal = require("ui.modals.ppu_frame_range_modal")
local PPUFramePatternRangeModal = require("ui.modals.ppu_frame_pattern_range_modal")
local SwapTwoColorsModal = require("ui.modals.swap_two_colors_modal")
local RenameWindowModal = require("ui.modals.rename_window_modal")
local RomPaletteAddressModal = require("ui.modals.rom_palette_address_modal")
local SaveOptionsModal = require("ui.modals.save_options_modal")
local QuitConfirmModal = require("ui.modals.quit_confirm_modal")
local PressEscAgainExitModal = require("ui.modals.press_esc_again_exit_modal")
local SettingsModal = require("ui.modals.settings_modal")
local TextFieldDemoModal = require("ui.modals.text_field_demo_modal")
local TextEditorLinesModal = require("ui.modals.text_editor_lines_modal")
local RelocationPointerCalculatorModal = require("ui.modals.relocation_pointer_calculator_modal")
local NametableBreakpointCalculatorModal = require("ui.modals.nametable_breakpoint_calculator_modal")
local GalleryRomConfirmModal = require("ui.modals.gallery_rom_confirm_modal")
local GalleryRomResultModal = require("ui.modals.gallery_rom_result_modal")
local OptimizeTileUsageModal = require("ui.modals.optimize_tile_usage_modal")
local RomPaletteRoleModal = require("ui.modals.rom_palette_role_modal")
local TooltipController = require("controllers.ui.tooltip_controller")
local ContextualMenuController = require("controllers.ui.contextual_menu_controller")
local UiScale = require("ui.ui_scale")

local AppCoreController = {}
AppCoreController.__index = AppCoreController

function AppCoreController.new()
  local self = setmetatable({}, AppCoreController)

  -- app state
  self.statusText = "Drop an .nes ROM or open an existing project"
  self.lastEventText = self.statusText
  self.crtModeEnabled = false
  self.crtFilterKind = "crt"
  self.crtCanvasResolution = "640x360"
  self.mode = "tile"
  self.isPainting = false
  self.currentColor = 1
  self.brushSize = 1
  self.editTool = "pencil"
  self.syncDuplicateTiles = false
  self.skipOverwriteConfirm = false
  self.spaceHighlightActive = false
  self.spaceHighlightSourceWin = nil
  self.showDebugInfo = false
  self.paletteLinkDrag = {
    active = false,
    sourceWin = nil,
    sourceWinId = nil,
    mode = nil,
    originContentWin = nil,
    originPaletteWin = nil,
    currentX = 0,
    currentY = 0,
  }
  self.windowLinkBadgeDrag = {
    active = false,
    pending = false,
    sourceWin = nil,
    sourceSlot = nil,
    sourceCx = 0,
    sourceCy = 0,
    startX = 0,
    startY = 0,
    currentX = 0,
    currentY = 0,
    legalHover = false,
    hoverWin = nil,
    hoverSlot = nil,
  }

  self.chrCanvasOnlyWindow = nil
  self.chrCanvasOnlyScrollY = 0
  self.chrCanvasOnlyToolbarX = nil
  self.chrCanvasOnlyToolbarY = nil

  -- rom state
  self.appEditState = {
    romRaw = nil,
    romOriginalPath = nil,
    meta = nil,
    chrBanksBytes = nil,
    originalChrBanksBytes = nil,
    currentBank = 1,
    romPatches = nil,
    romSha1 = nil,
    tilesPool = {},
    chrBacking = nil,
  }

  -- edits
  self.edits = nil
  self.projectPath = nil
  self.encodedProjectPath = nil
  self.recentProjects = {}
  self.groupedPaletteWindows = false
  self.paletteGroupState = nil
  self.groupedPaletteController = nil

  --- Runtime only: last selected tab id per tabbed modal (e.g. `settings` -> `"colors"`).
  self._tabbedModalActiveTabIds = {}
  --- Runtime only: last browsed directory per open-file picker preset (`project`, `png`).
  self._openFileModalLastDirs = {}

  -- windows + manager
  self.wm = WindowController.new()
  self.winBank = nil

  self.genericActionsModal = GenericActionsModal.new()
  self.newWindowTypeModal = NewWindowTypeModal.new()
  self.newWindowModal = NewWindowModal.new()
  self.openProjectModal = OpenProjectModal.new()
  self.saveProjectFolderModal = nil
  self.openReferencePngModal = nil
  self.renameWindowModal = RenameWindowModal.new()
  self.romPaletteAddressModal = RomPaletteAddressModal.new()
  self.ppuFrameSpriteLayerModeModal = PPUFrameSpriteLayerModeModal.new()
  self.spriteBankOverrideModal = SpriteBankOverrideModal.new()
  self.ppuFrameAddSpriteModal = PPUFrameAddSpriteModal.new()
  self.ppuFrameRangeModal = PPUFrameRangeModal.new()
  self.ppuFramePatternRangeModal = PPUFramePatternRangeModal.new()
  self.swapTwoColorsModal = SwapTwoColorsModal.new()
  self.saveOptionsModal = SaveOptionsModal.new()
  self.quitConfirmModal = QuitConfirmModal.new()
  -- Generic Yes/No confirm (e.g. sketch PNG replace-all); separate from quit.
  self.confirmModal = QuitConfirmModal.new()
  self.pressEscAgainExitModal = PressEscAgainExitModal.new()
  self.settingsModal = SettingsModal.new()
  self.textFieldDemoModal = TextFieldDemoModal.new()
  self.textEditorLinesModal = TextEditorLinesModal.new()
  self.relocationPointerCalculatorModal = RelocationPointerCalculatorModal.new()
  self.nametableBreakpointCalculatorModal = NametableBreakpointCalculatorModal.new()
  self.galleryRomConfirmModal = GalleryRomConfirmModal.new()
  self.galleryRomResultModal = GalleryRomResultModal.new()
  self.optimizeTileUsageModal = OptimizeTileUsageModal.new()
  self.romPaletteRoleModal = RomPaletteRoleModal.new()
  self.taskbar = nil
  self.windowHeaderContextMenu = ContextualMenuController.new({
    getBounds = function()
      local canvas = self.canvas
      return {
        w = canvas and canvas.getWidth and canvas:getWidth() or 0,
        h = canvas and canvas.getHeight and canvas:getHeight() or 0,
      }
    end,
    cellH = UiScale.menuCellSize(),
    padding = 0,
    colGap = 0,
    splitIconCell = false,
  })
  self.emptySpaceContextMenu = ContextualMenuController.new({
    getBounds = function()
      local canvas = self.canvas
      return {
        w = canvas and canvas.getWidth and canvas:getWidth() or 0,
        h = canvas and canvas.getHeight and canvas:getHeight() or 0,
      }
    end,
    cellH = UiScale.menuCellSize(),
    padding = 0,
    colGap = 0,
    splitIconCell = true,
  })
  self.kindGroupContextMenu = ContextualMenuController.new({
    getBounds = function()
      local canvas = self.canvas
      return {
        w = canvas and canvas.getWidth and canvas:getWidth() or 0,
        h = canvas and canvas.getHeight and canvas:getHeight() or 0,
      }
    end,
    cellH = UiScale.menuCellSize(),
    padding = 0,
    colGap = 0,
    splitIconCell = true,
  })
  self.ppuTileContextMenu = ContextualMenuController.new({
    getBounds = function()
      local canvas = self.canvas
      return {
        w = canvas and canvas.getWidth and canvas:getWidth() or 0,
        h = canvas and canvas.getHeight and canvas:getHeight() or 0,
      }
    end,
    cellH = UiScale.menuCellSize(),
    padding = 0,
    colGap = 0,
    splitIconCell = false,
  })
  self.paletteLinkContextMenu = ContextualMenuController.new({
    getBounds = function()
      local canvas = self.canvas
      return {
        w = canvas and canvas.getWidth and canvas:getWidth() or 0,
        h = canvas and canvas.getHeight and canvas:getHeight() or 0,
      }
    end,
    cellH = UiScale.menuCellSize(),
    padding = 0,
    colGap = 0,
    -- Enables left icon column only for item lists that attach `icon` (e.g. pattern table pickers).
    -- Palettes/other entries stay single-column because `menuUsesSplitIconCell` requires an icon somewhere.
    splitIconCell = true,
  })
  self.tooltipsEnabled = true
  self.tooltipController = TooltipController.new({
    delaySeconds = 0.7,
  })
  self.toastController = nil
  self.splash = nil
  self._allowImmediateQuit = false
  self.unsavedChanges = false
  self.unsavedEvents = {}
  self.unsavedEventTypes = {
    pixel_edit = true,
    tile_move = true,
    sprite_move = true,
    sprite_priority = true,
    palette_color_change = true,
    rom_palette_address_change = true,
    sprite_remove = true,
    tile_remove = true,
    window_create = true,
    window_close = true,
    window_rename = true,
    gallery_title_screen = true,
    palette_link_change = true,
    pattern_table_link_change = true,
    ppu_frame_range_change = true,
    animation_timeline_change = true,
    reference_background_change = true,
  }

  -- undo/redo
  self.undoRedo = UndoRedoController.new(100)
  self.undoRedo:setUnsavedTracker(function(eventType)
    self:markUnsaved(eventType)
  end)

  -- rendering
  self.canvas = nil
  self.font = nil
  self.emptyStateFont = nil
  self._windowSnapshot = nil
  self._windowSnapshotTimer = 0
  self.chrBankCanvasController = nil

  return self
end

require("controllers.app.core_controller_window_ops")(AppCoreController)
require("controllers.app.core_controller_context_menus")(AppCoreController)
require("controllers.app.core_controller_ppu_chr_menus")(AppCoreController)
require("controllers.app.core_controller_status_tooltips")(AppCoreController)
require("controllers.app.core_controller_modals_input")(AppCoreController)
require("controllers.app.core_controller_ppu_frame")(AppCoreController)
require("controllers.app.core_controller_invalidation")(AppCoreController)

require("controllers.app.core_controller_save_settings")(AppCoreController)
require("controllers.app.core_controller_settings_apply")(AppCoreController)
require("controllers.app.core_controller_lifecycle")(AppCoreController)
require("controllers.app.core_controller_input")(AppCoreController)
require("controllers.app.core_controller_window_content_draw")(AppCoreController)
require("controllers.app.core_controller_draw")(AppCoreController)

return AppCoreController
