local WM = require("controllers.window.window_controller")
local GameArtController = require("controllers.game_art.game_art_controller")
local SpriteController = require("controllers.sprite.sprite_controller")
local chr = require("chr")

local function makeRom(size, overrides)
  local bytes = {}
  for i = 1, size do
    bytes[i] = 0
  end
  for addr, value in pairs(overrides or {}) do
    bytes[(addr + 1)] = value
  end
  local chars = {}
  for i = 1, #bytes do
    chars[i] = string.char(bytes[i] % 256)
  end
  return table.concat(chars)
end

describe("game_art_controller.lua - oam_animation hydration", function()
  local previousCtx

  beforeEach(function()
    previousCtx = rawget(_G, "ctx")
    _G.ctx = nil
  end)

  afterEach(function()
    _G.ctx = previousCtx
  end)

  it("hydrates ROM-backed sprite items from OAM bytes and preserves sprite metadata", function()
    local startAddr = 20 -- 0-based ROM address
    local romRaw = makeRom(128, {
      [startAddr + 0] = 50,   -- Y
      [startAddr + 1] = 42,   -- tile
      [startAddr + 2] = 0x41, -- attr (palette bits=1 -> palette #2 before override)
      [startAddr + 3] = 100,  -- X
    })

    local layout = {
      currentBank = 1,
      windows = {
        {
          id = "oam_anim_01",
          title = "OAM Anim 01",
          kind = "oam_animation",
          x = 20, y = 20,
          cellW = 8, cellH = 8,
          cols = 32, rows = 30,
          visibleCols = 16, visibleRows = 16,
          scrollCol = 0, scrollRow = 0,
          zoom = 2,
          activeLayer = 1,
          delaysPerLayer = { 0.25 },
          layers = {
            {
              kind = "sprite",
              name = "Frame 1",
              mode = "8x8",
              originX = 12,
              originY = 34,
              items = {
                {
                  startAddr = startAddr,
                  paletteNumber = 4, -- Explicit layout override should win over attr low bits.
                }
              }
            }
          }
        }
      }
    }

    local wm = WM.new()
    local tilesPool = {
      [1] = {
        [42] = { _bankIndex = 1, index = 42, pixels = {} },
      },
    }
    local function ensureTiles(bankIdx)
      tilesPool[bankIdx] = tilesPool[bankIdx] or {}
    end

    local result, err = GameArtController.buildWindowsFromLayout(layout, {
      wm = wm,
      tilesPool = tilesPool,
      ensureTiles = ensureTiles,
      romRaw = romRaw,
    })

    expect(err).toBeNil()
    expect(result).toBeTruthy()

    local win = wm:getWindows()[1]
    expect(win).toBeTruthy()
    expect(win.kind).toBe("oam_animation")
    expect(win.activeLayer).toBe(1)
    expect(win.frameDelays[1]).toBe(0.25)

    local layer = win.layers[1]
    expect(layer).toBeTruthy()
    expect(layer.kind).toBe("sprite")
    expect(layer.originX).toBe(12)
    expect(layer.originY).toBe(34)
    expect(#(layer.items or {})).toBe(1)

    local s = layer.items[1]
    expect(s.startAddr).toBe(startAddr)
    expect(s.tile).toBe(42)
    expect(s.baseX).toBe(100)
    expect(s.baseY).toBe(50)
    expect(s.dx).toBe(0)
    expect(s.dy).toBe(0)
    expect(s.worldX).toBe(100)
    expect(s.worldY).toBe(50)
    expect(s.x).toBe(100)
    expect(s.y).toBe(50)
    expect(s.hasMoved).toBe(false)
    expect(s.paletteNumber).toBe(4)
    -- Override keeps draw palette in sync with attr low bits (0x41 → 0x43).
    expect(s.attr).toBe(0x43)
    expect(s._paletteNumberOverrideSet).toBe(true)
    expect(s.mirrorX).toBe(true)
    expect(s.mirrorY).toBe(false)
    expect(s.topRef).toBe(tilesPool[1][42])
  end)

  it("loads mirror overrides for ROM OAM items from saved layout (not only ROM attr bits)", function()
    local startAddr = 60
    local romRaw = makeRom(128, {
      [startAddr + 0] = 10,
      [startAddr + 1] = 7,
      [startAddr + 2] = 0x00,
      [startAddr + 3] = 20,
    })

    local layout = {
      currentBank = 1,
      windows = {
        {
          id = "oam_mirror_reload",
          title = "OAM Mirror Reload",
          kind = "oam_animation",
          x = 10,
          y = 10,
          cellW = 8,
          cellH = 8,
          cols = 32,
          rows = 30,
          visibleCols = 16,
          visibleRows = 16,
          zoom = 2,
          activeLayer = 1,
          layers = {
            {
              kind = "sprite",
              name = "Frame 1",
              mode = "8x8",
              items = {
                {
                  startAddr = startAddr,
                  mirrorX = true,
                  mirrorY = false,
                },
              },
            },
          },
        },
      },
    }

    local wm = WM.new()
    local tilesPool = {
      [1] = {
        [7] = { _bankIndex = 1, index = 7, pixels = {} },
      },
    }
    local function ensureTiles(bankIdx)
      tilesPool[bankIdx] = tilesPool[bankIdx] or {}
    end

    local result, err = GameArtController.buildWindowsFromLayout(layout, {
      wm = wm,
      tilesPool = tilesPool,
      ensureTiles = ensureTiles,
      romRaw = romRaw,
    })

    expect(err).toBeNil()
    expect(result).toBeTruthy()

    local s = wm:getWindows()[1].layers[1].items[1]
    expect(s.mirrorX).toBe(true)
    expect(s.mirrorY).toBe(false)
    expect(s._mirrorXOverrideSet).toBe(true)
    expect(s._mirrorYOverrideSet).toBe(true)
  end)

  it("loads behind-background overrides and writes OAM attribute bit 5", function()
    local startAddr = 60
    local romRaw = makeRom(128, {
      [startAddr + 0] = 10,
      [startAddr + 1] = 7,
      [startAddr + 2] = 0x00,
      [startAddr + 3] = 20,
    })

    local layout = {
      currentBank = 1,
      windows = {
        {
          id = "oam_priority_reload",
          title = "OAM Priority Reload",
          kind = "oam_animation",
          x = 10,
          y = 10,
          cellW = 8,
          cellH = 8,
          cols = 32,
          rows = 30,
          visibleCols = 16,
          visibleRows = 16,
          zoom = 2,
          activeLayer = 1,
          layers = {
            {
              kind = "sprite",
              name = "Frame 1",
              mode = "8x8",
              items = {
                {
                  startAddr = startAddr,
                  behindBackground = true,
                },
              },
            },
          },
        },
      },
    }

    local wm = WM.new()
    local tilesPool = {
      [1] = {
        [7] = { _bankIndex = 1, index = 7, pixels = {} },
      },
    }
    local function ensureTiles(bankIdx)
      tilesPool[bankIdx] = tilesPool[bankIdx] or {}
    end

    local result, err = GameArtController.buildWindowsFromLayout(layout, {
      wm = wm,
      tilesPool = tilesPool,
      ensureTiles = ensureTiles,
      romRaw = romRaw,
    })

    expect(err).toBeNil()
    expect(result).toBeTruthy()

    local win = wm:getWindows()[1]
    local s = win.layers[1].items[1]
    expect(s.behindBackground).toBe(true)
    expect(s._behindBackgroundOverrideSet).toBe(true)
    expect((math.floor(s.attr / 32) % 2)).toBe(1)

    local snap = SpriteController.snapshotSpriteLayer(win.layers[1])
    expect(snap.items[1].behindBackground).toBe(true)

    local updated, writeErr = SpriteController.applyDisplacementsToROMForWindows({ win }, romRaw)
    expect(writeErr).toBeNil()
    local bytes = chr.readBytesFromRange(updated, startAddr, startAddr + 3)
    expect((math.floor(bytes[3] / 32) % 2)).toBe(1)
  end)

  it("derives behind-background from OAM attribute bit 5 when the project has no override", function()
    local startAddr = 60
    local romRaw = makeRom(128, {
      [startAddr + 0] = 10,
      [startAddr + 1] = 7,
      [startAddr + 2] = 0x20,
      [startAddr + 3] = 20,
    })

    local layout = {
      currentBank = 1,
      windows = {
        {
          id = "oam_priority_rom",
          title = "OAM Priority ROM",
          kind = "oam_animation",
          x = 10,
          y = 10,
          cellW = 8,
          cellH = 8,
          cols = 32,
          rows = 30,
          visibleCols = 16,
          visibleRows = 16,
          zoom = 2,
          activeLayer = 1,
          layers = {
            {
              kind = "sprite",
              name = "Frame 1",
              mode = "8x8",
              items = {
                { startAddr = startAddr },
              },
            },
          },
        },
      },
    }

    local wm = WM.new()
    local tilesPool = {
      [1] = {
        [7] = { _bankIndex = 1, index = 7, pixels = {} },
      },
    }
    local function ensureTiles(bankIdx)
      tilesPool[bankIdx] = tilesPool[bankIdx] or {}
    end

    local _, err = GameArtController.buildWindowsFromLayout(layout, {
      wm = wm,
      tilesPool = tilesPool,
      ensureTiles = ensureTiles,
      romRaw = romRaw,
    })
    expect(err).toBeNil()

    local s = wm:getWindows()[1].layers[1].items[1]
    expect(s.behindBackground).toBe(true)
    expect(s._behindBackgroundOverrideSet).toBe(false)
    expect(SpriteController.spriteIsBehindBackground(s)).toBe(true)
  end)

  it("derives paletteNumber from attr bits when project item omits paletteNumber", function()
    local startAddr = 44 -- 0-based ROM address
    local romRaw = makeRom(128, {
      [startAddr + 0] = 10,   -- Y
      [startAddr + 1] = 99,   -- tile
      [startAddr + 2] = 0xC2, -- attr low bits=2 -> palette #3, mirrorX=true, mirrorY=true
      [startAddr + 3] = 20,   -- X
    })

    local layout = {
      currentBank = 1,
      windows = {
        {
          id = "oam_anim_02",
          title = "OAM Anim 02",
          kind = "oam_animation",
          x = 20, y = 20,
          cellW = 8, cellH = 8,
          cols = 32, rows = 30,
          visibleCols = 16, visibleRows = 16,
          scrollCol = 0, scrollRow = 0,
          zoom = 2,
          activeLayer = 1,
          layers = {
            {
              kind = "sprite",
              name = "Frame 1",
              mode = "8x8",
              items = {
                {
                  startAddr = startAddr,
                }
              }
            }
          }
        }
      }
    }

    local wm = WM.new()
    local tilesPool = { [1] = { [99] = { _bankIndex = 1, index = 99, pixels = {} } } }
    local function ensureTiles(bankIdx)
      tilesPool[bankIdx] = tilesPool[bankIdx] or {}
    end

    local result, err = GameArtController.buildWindowsFromLayout(layout, {
      wm = wm,
      tilesPool = tilesPool,
      ensureTiles = ensureTiles,
      romRaw = romRaw,
    })

    expect(err).toBeNil()
    expect(result).toBeTruthy()

    local s = wm:getWindows()[1].layers[1].items[1]
    expect(s.paletteNumber).toBe(3)
    expect(s.attr).toBe(0xC2)
    expect(s.mirrorX).toBe(true)
    expect(s.mirrorY).toBe(true)
    expect(s._mirrorXOverrideSet).toBe(false)
    expect(s._mirrorYOverrideSet).toBe(false)
  end)

  it("snapshots oam_animation layers with sprite metadata and frame delays", function()
    local wm = WM.new()
    local win = wm:createSpriteWindow({
      animated = true,
      oamBacked = true,
      numFrames = 2,
      cols = 32,
      rows = 30,
      spriteMode = "8x8",
      title = "OAM Snapshot",
    })

    win.layers[1].originX = 7
    win.layers[1].originY = 9
    win.layers[1].items = {
      {
        startAddr = 0x1234,
        bank = 1,
        tile = 42,
        dx = 2,
        dy = -1,
        paletteNumber = 3,
        _paletteNumberOverrideSet = true,
        mirrorX = true,
        mirrorY = true,
        _mirrorXOverrideSet = true,
        _mirrorYOverrideSet = true,
      }
    }
    win.frameDelays[1] = 0.15
    win.frameDelays[2] = 0.35

    local layout = GameArtController.snapshotLayout(wm, nil, 1)
    expect(layout).toBeTruthy()
    expect(#layout.windows).toBe(1)

    local entry = layout.windows[1]
    expect(entry.kind).toBe("oam_animation")
    expect(entry.delaysPerLayer).toBeTruthy()
    expect(entry.delaysPerLayer[1]).toBe(0.15)
    expect(entry.delaysPerLayer[2]).toBe(0.35)
    expect(entry.layers[1].kind).toBe("sprite")
    expect(entry.layers[1].originX).toBe(7)
    expect(entry.layers[1].originY).toBe(9)
    expect(#(entry.layers[1].items or {})).toBe(1)
    expect(entry.layers[1].items[1].startAddr).toBe(0x1234)
    expect(entry.layers[1].items[1].paletteNumber).toBe(3)
    expect(entry.layers[1].items[1].bank).toBeNil()
    expect(entry.layers[1].items[1].tile).toBeNil()
    expect(entry.layers[1].items[1].dx).toBe(2)
    expect(entry.layers[1].items[1].dy).toBe(-1)
    expect(entry.layers[1].items[1].mirrorX).toBe(true)
    expect(entry.layers[1].items[1].mirrorY).toBe(true)
  end)

  it("omits mirror flags for OAM sprites when no UI mirror override was set", function()
    local wm = WM.new()
    local win = wm:createSpriteWindow({
      animated = true,
      oamBacked = true,
      numFrames = 1,
      cols = 32,
      rows = 30,
      spriteMode = "8x8",
      title = "OAM Snapshot No Mirror Flags",
    })

    win.layers[1].items = {
      {
        startAddr = 0x1234,
        bank = 1,
        tile = 42,
        paletteNumber = 3,
        _paletteNumberOverrideSet = false,
        mirrorX = true,
        mirrorY = false,
        _mirrorXOverrideSet = false,
        _mirrorYOverrideSet = false,
      }
    }

    local layout = GameArtController.snapshotLayout(wm, nil, 1)
    local item = layout.windows[1].layers[1].items[1]
    expect(item.mirrorX).toBeNil()
    expect(item.mirrorY).toBeNil()
    expect(item.paletteNumber).toBeNil()
    expect(item.bank).toBeNil()
    expect(item.tile).toBeNil()
    expect(item.dx).toBeNil()
    expect(item.dy).toBeNil()
  end)

  it("applies ROM displacement writes for oam_animation sprite layers", function()
    local startAddr = 30
    local romRaw = makeRom(128, {
      [startAddr + 0] = 10, -- Y
      [startAddr + 1] = 5,  -- tile
      [startAddr + 2] = 0,  -- attr
      [startAddr + 3] = 20, -- X
    })

    local win = {
      kind = "oam_animation",
      layers = {
        {
          kind = "sprite",
          items = {
            {
              startAddr = startAddr,
              baseX = 20,
              baseY = 10,
              dx = 3,
              dy = -2,
              oamTile = 5,
              attr = 0,
              paletteNumber = 4, -- low bits should become 3
              mirrorX = true,    -- set bit 6
              mirrorY = true,    -- set bit 7
            }
          },
        }
      },
      getSpriteLayers = function(self)
        return { { index = 1, layer = self.layers[1] } }
      end,
    }

    local updated, err = SpriteController.applyDisplacementsToROMForWindows({ win }, romRaw)
    expect(err).toBeNil()
    expect(updated).toBeTruthy()

    local out, readErr = chr.readBytesFromRange(updated, startAddr, startAddr + 3)
    expect(readErr).toBeNil()
    expect(out[1]).toBe(8)   -- 10 + (-2)
    expect(out[2]).toBe(5)   -- tile unchanged
    expect(out[3]).toBe(195) -- 128+64 + palette bits (3)
    expect(out[4]).toBe(23)  -- 20 + 3
  end)

  it("prefers explicit mirror override when shared startAddr appears in multiple windows", function()
    local startAddr = 70
    local romRaw = makeRom(128, {
      [startAddr + 0] = 10,
      [startAddr + 1] = 5,
      [startAddr + 2] = 0x40, -- mirrored in X
      [startAddr + 3] = 20,
    })

    local spriteWithOverride = {
      startAddr = startAddr,
      baseX = 20,
      baseY = 10,
      dx = 0,
      dy = 0,
      oamTile = 5,
      attr = 0x40,
      mirrorX = false,
      _mirrorXOverrideSet = true,
    }

    local staleSprite = {
      startAddr = startAddr,
      baseX = 20,
      baseY = 10,
      dx = 0,
      dy = 0,
      oamTile = 5,
      attr = 0x40,
      mirrorX = true,
      _mirrorXOverrideSet = false,
    }

    local winA = {
      kind = "oam_animation",
      layers = { { kind = "sprite", items = { staleSprite } } },
      getSpriteLayers = function(self)
        return { { index = 1, layer = self.layers[1] } }
      end,
    }
    local winB = {
      kind = "oam_animation",
      layers = { { kind = "sprite", items = { spriteWithOverride } } },
      getSpriteLayers = function(self)
        return { { index = 1, layer = self.layers[1] } }
      end,
    }

    local updated, err = SpriteController.applyDisplacementsToROMForWindows({ winA, winB }, romRaw)
    expect(err).toBeNil()
    expect(updated).toBeTruthy()

    local out, readErr = chr.readBytesFromRange(updated, startAddr, startAddr + 3)
    expect(readErr).toBeNil()
    expect(out[3]).toBe(0x00) -- mirrorX cleared from attr bit 6
  end)

  it("bakes agreed editor X/Y when a shared startAddr peer is still unmoved", function()
    -- Cutscene-style: two PPU frames share OAM slots. User moved one frame's
    -- sprite; the other still has dx=0. Save must bake the agreed move (unmoved
    -- peers must not veto), otherwise displacements never reach `_edited.nes`.
    local startAddr = 80
    local romRaw = makeRom(128, {
      [startAddr + 0] = 40, -- Y
      [startAddr + 1] = 7,  -- tile
      [startAddr + 2] = 0,  -- attr
      [startAddr + 3] = 100, -- X
    })

    local unmoved = {
      startAddr = startAddr,
      baseX = 100,
      baseY = 40,
      dx = 0,
      dy = 0,
      oamTile = 7,
      attr = 0,
    }
    local editorOnlyMove = {
      startAddr = startAddr,
      baseX = 100,
      baseY = 40,
      dx = 8,
      dy = -4,
      oamTile = 7,
      attr = 0,
      hasMoved = true,
    }

    local winFrame1 = {
      kind = "ppu_frame",
      layers = { { kind = "sprite", items = { unmoved } } },
      getSpriteLayers = function(self)
        return { { index = 1, layer = self.layers[1] } }
      end,
    }
    local winFrame2 = {
      kind = "ppu_frame",
      layers = { { kind = "sprite", items = { editorOnlyMove } } },
      getSpriteLayers = function(self)
        return { { index = 1, layer = self.layers[1] } }
      end,
    }

    local updated, err = SpriteController.applyDisplacementsToROMForWindows(
      { winFrame1, winFrame2 },
      romRaw
    )
    expect(err).toBeNil()
    expect(updated).toBeTruthy()

    local out, readErr = chr.readBytesFromRange(updated, startAddr, startAddr + 3)
    expect(readErr).toBeNil()
    expect(out[1]).toBe(36)  -- 40 + (-4)
    expect(out[2]).toBe(7)
    expect(out[4]).toBe(108) -- 100 + 8
  end)

  it("does not bake contested X/Y when moved shared-startAddr peers disagree", function()
    local startAddr = 80
    local romRaw = makeRom(128, {
      [startAddr + 0] = 40,
      [startAddr + 1] = 7,
      [startAddr + 2] = 0,
      [startAddr + 3] = 100,
    })

    local moveA = {
      startAddr = startAddr,
      baseX = 100,
      baseY = 40,
      dx = 8,
      dy = 0,
      oamTile = 7,
      attr = 0,
      hasMoved = true,
    }
    local moveB = {
      startAddr = startAddr,
      baseX = 100,
      baseY = 40,
      dx = 16,
      dy = 0,
      oamTile = 7,
      attr = 0,
      hasMoved = true,
    }

    local winFrame1 = {
      kind = "ppu_frame",
      layers = { { kind = "sprite", items = { moveA } } },
      getSpriteLayers = function(self)
        return { { index = 1, layer = self.layers[1] } }
      end,
    }
    local winFrame2 = {
      kind = "ppu_frame",
      layers = { { kind = "sprite", items = { moveB } } },
      getSpriteLayers = function(self)
        return { { index = 1, layer = self.layers[1] } }
      end,
    }

    local updated, err = SpriteController.applyDisplacementsToROMForWindows(
      { winFrame1, winFrame2 },
      romRaw
    )
    expect(err).toBeNil()
    expect(updated).toBeTruthy()

    local out, readErr = chr.readBytesFromRange(updated, startAddr, startAddr + 3)
    expect(readErr).toBeNil()
    expect(out[1]).toBe(40)
    expect(out[2]).toBe(7)
    expect(out[4]).toBe(100)
  end)

  it("drops stale Lua bank/tile CHR binding when ROM OAM resolves through valid patternTable", function()
    local startAddr = 10
    local romRaw = makeRom(128, {
      [startAddr + 0] = 0,
      [startAddr + 1] = 42, -- logical pattern index written to ROM byte 2
      [startAddr + 2] = 0,
      [startAddr + 3] = 0,
    })
    local rightTile = { _bankIndex = 2, index = 42, pixels = {}, __marker = "pattern_mapped" }
    local wrongTile = { _bankIndex = 99, index = 111, pixels = {}, __marker = "stale_lua" }
    local tilesPool = {
      [2] = { [42] = rightTile },
      [99] = { [111] = wrongTile },
    }

    local layer = {
      kind = "sprite",
      mode = "8x8",
      patternTable = {
        ranges = { { bank = 2, from = 0, to = 255 } },
      },
      items = {
        {
          startAddr = startAddr,
          bank = 99,
          tile = 111,
        },
      },
    }

    SpriteController.hydrateSpriteLayer(layer, { romRaw = romRaw, tilesPool = tilesPool })
    local s = layer.items[1]
    expect(s.bank).toBeNil()
    expect(s.tile).toBe(42)
    expect(s.oamTile).toBe(42)
    expect(s.topRef).toBe(rightTile)
  end)

  it("cloning after a baked ROM does not scatter sprites that already have editor bases", function()
    local startAddr = 20
    local baseX, baseY = 40, 10
    local dx, dy = 24, -8
    local romRaw = makeRom(128, {
      [startAddr + 0] = baseY,
      [startAddr + 1] = 1,
      [startAddr + 2] = 0,
      [startAddr + 3] = baseX,
    })
    local layout = {
      currentBank = 1,
      windows = {
        {
          id = "oam_anim_01",
          title = "OAM Anim 01",
          kind = "oam_animation",
          x = 20, y = 20,
          cellW = 8, cellH = 8,
          cols = 32, rows = 30,
          visibleCols = 16, visibleRows = 16,
          zoom = 2,
          activeLayer = 1,
          layers = {
            {
              kind = "sprite",
              name = "Frame 1",
              mode = "8x8",
              items = {
                { startAddr = startAddr, dx = dx, dy = dy },
              },
            },
          },
        },
      },
    }
    local wm = WM.new()
    local tilesPool = {}
    local function ensureTiles() end
    local built = GameArtController.buildWindowsFromLayout(layout, {
      wm = wm,
      tilesPool = tilesPool,
      ensureTiles = ensureTiles,
      romRaw = romRaw,
    })
    expect(built).toBeTruthy()

    local first = wm:getWindows()[1]
    local s = first.layers[1].items[1]
    expect(s.baseX).toBe(baseX)
    expect(s.baseY).toBe(baseY)
    expect(s.worldX).toBe(baseX + dx)
    expect(s.worldY).toBe(baseY + dy)

    local projectSnap = GameArtController.snapshotLayout(wm, nil, 1, nil, { onlyWindow = first })
    expect(projectSnap.windows[1].layers[1].items[1].baseX).toBeNil()
    expect(projectSnap.windows[1].layers[1].items[1].dx).toBe(dx)

    local cloneSnap = GameArtController.snapshotLayout(wm, nil, 1, nil, {
      onlyWindow = first,
      includeEditorBases = true,
    })
    local cloneEntry = cloneSnap.windows[1]
    expect(cloneEntry.layers[1].items[1].baseX).toBe(baseX)
    expect(cloneEntry.layers[1].items[1].baseY).toBe(baseY)
    cloneEntry.id = "oam_anim_clone"
    cloneEntry.title = "OAM Anim clone"

    local bakedY = (baseY + dy) % 256
    local bakedX = (baseX + dx) % 256
    local baked = makeRom(128, {
      [startAddr + 0] = bakedY,
      [startAddr + 1] = 1,
      [startAddr + 2] = 0,
      [startAddr + 3] = bakedX,
    })
    local cloned = GameArtController.buildWindowsFromLayout({
      currentBank = 1,
      windows = { cloneEntry },
    }, {
      wm = wm,
      tilesPool = tilesPool,
      ensureTiles = ensureTiles,
      romRaw = baked,
    })
    expect(cloned).toBeTruthy()

    expect(s.baseX).toBe(baseX)
    expect(s.baseY).toBe(baseY)
    expect(s.dx).toBe(dx)
    expect(s.dy).toBe(dy)
    expect(s.worldX).toBe(baseX + dx)
    expect(s.worldY).toBe(baseY + dy)

    local copy
    for _, win in ipairs(wm:getWindows()) do
      if win._id == "oam_anim_clone" then
        copy = win
      end
    end
    expect(copy).toBeTruthy()
    local cs = copy.layers[1].items[1]
    expect(cs.baseX).toBe(baseX)
    expect(cs.baseY).toBe(baseY)
    expect(cs.dx).toBe(dx)
    expect(cs.dy).toBe(dy)
    expect(cs.worldX).toBe(baseX + dx)
    expect(cs.worldY).toBe(baseY + dy)
  end)
end)
