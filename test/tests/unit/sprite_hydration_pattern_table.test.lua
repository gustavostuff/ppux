local Hydration = require("controllers.sprite.hydration_controller")

describe("sprite hydration — pattern table + 8x16", function()
  local function identityPatternTable()
    return {
      ranges = {
        { from = 0, to = 255, bank = 1 },
      },
    }
  end

  it("OAM-backed sprites ignore stale tileBelow when resolving logical pair (no duplicated top half)", function()
    local topTile = {}
    local botTile = {}
    local tilesPool = {
      [1] = {
        [4] = topTile,
        [5] = botTile,
      },
    }

    local layer = {
      kind = "sprite",
      patternTable = identityPatternTable(),
    }

    local item = {
      startAddr = 0x0200,
      tile = 5,
      tileBelow = 5,
    }

    Hydration.ensureTileRefsForSpriteItem(item, "8x16", tilesPool, {}, layer)

    expect(item.topRef).toBe(topTile)
    expect(item.botRef).toBe(botTile)
    expect(item.tile).toBe(4)
    expect(item.tileBelow).toBe(5)
  end)

  it("hydrate clears stale tileBelow for OAM + pattern map before resolving 8x16 refs", function()
    local topTile = {}
    local botTile = {}
    local tilesPool = {
      [1] = {
        [2] = topTile,
        [3] = botTile,
      },
    }

    local addr = 0x0200
    local romPrefix = ("\0"):rep(addr)
    local oamFour = string.char(10, 3, 0, 40)
    local romRaw = romPrefix .. oamFour

    local layer = {
      kind = "sprite",
      mode = "8x16",
      patternTable = identityPatternTable(),
      items = {
        {
          startAddr = addr,
          bank = 1,
          tile = 0,
          tileBelow = 3,
          dx = 0,
          dy = 0,
        },
      },
    }

    Hydration.hydrateSpriteLayer(layer, {
      romRaw = romRaw,
      tilesPool = tilesPool,
      appEditState = {},
    })

    local s = layer.items[1]
    expect(s.tileBelow).toBe(3)
    expect(s.bank).toBeNil()
    expect(s.tile).toBe(2)
    expect(s.topRef).toBe(topTile)
    expect(s.botRef).toBe(botTile)
  end)

  it("CHR-backed 8x16 ignores duplicate tileBelow when pairing bank/tile indices", function()
    local topTile = {}
    local botTile = {}
    local tilesPool = {
      [1] = {
        [4] = topTile,
        [5] = botTile,
      },
    }
    local layer = {
      kind = "sprite",
      patternTable = { ranges = {} },
    }
    local item = {
      bank = 1,
      tile = 5,
      tileBelow = 5,
    }
    Hydration.ensureTileRefsForSpriteItem(item, "8x16", tilesPool, {}, layer)
    expect(item.topRef).toBe(topTile)
    expect(item.botRef).toBe(botTile)
    expect(item.tile).toBe(4)
    expect(item.tileBelow).toBe(5)
  end)

  it("keepWorld keeps sticky base so baked romRaw cannot collapse editor dx", function()
    -- After Save ROM, romRaw bytes already include base+dx. keepWorld must not
    -- adopt those bytes as the new base (that zeroed dx and broke project reload).
    local addr = 0x0200
    local originalY, originalX = 20, 40
    local dx, dy = 24, -8
    local writtenY = (originalY + dy) % 256
    local writtenX = (originalX + dx) % 256
    local romPrefix = ("\0"):rep(addr)
    local oamFour = string.char(writtenY, 1, 0, writtenX)
    local oamTwo = string.char(50, 2, 0, 80)
    local romRaw = romPrefix .. oamFour .. oamTwo

    local layer = {
      kind = "sprite",
      patternTable = identityPatternTable(),
      items = {
        {
          startAddr = addr,
          baseX = originalX,
          baseY = originalY,
          dx = dx,
          dy = dy,
          worldX = originalX + dx,
          worldY = originalY + dy,
          x = originalX + dx,
          y = originalY + dy,
        },
        {
          startAddr = addr + 4,
        },
      },
    }

    Hydration.hydrateSpriteLayer(layer, {
      romRaw = romRaw,
      tilesPool = { [1] = {} },
      appEditState = {},
      keepWorld = true,
    })

    local moved = layer.items[1]
    expect(moved.baseX).toBe(originalX)
    expect(moved.baseY).toBe(originalY)
    expect(moved.worldX).toBe(originalX + dx)
    expect(moved.worldY).toBe(originalY + dy)
    expect(moved.dx).toBe(dx)
    expect(moved.dy).toBe(dy)
    expect(moved.hasMoved).toBe(true)

    local added = layer.items[2]
    expect(added.worldX).toBe(80)
    expect(added.worldY).toBe(50)
  end)

  it("keeps the editor base when romRaw already includes dx, even if keepWorld is false", function()
    -- Clone and pattern-table rebuild hydrate every sprite layer without keepWorld.
    -- After Save ROM the bytes are base+dx. Adopting them as a new base scatters
    -- every moved sprite by its own dx, including copies in other windows.
    local addr = 0x0200
    local originalY, originalX = 20, 40
    local dx, dy = 24, -8
    local writtenY = (originalY + dy) % 256
    local writtenX = (originalX + dx) % 256
    local romPrefix = ("\0"):rep(addr)
    local oamFour = string.char(writtenY, 1, 0, writtenX)
    local romRaw = romPrefix .. oamFour

    local layer = {
      kind = "sprite",
      patternTable = identityPatternTable(),
      items = {
        {
          startAddr = addr,
          baseX = originalX,
          baseY = originalY,
          dx = dx,
          dy = dy,
          worldX = originalX + dx,
          worldY = originalY + dy,
        },
      },
    }

    Hydration.hydrateSpriteLayer(layer, {
      romRaw = romRaw,
      tilesPool = { [1] = {} },
      appEditState = {},
      keepWorld = false,
    })

    local s = layer.items[1]
    expect(s.baseX).toBe(originalX)
    expect(s.baseY).toBe(originalY)
    expect(s.dx).toBe(dx)
    expect(s.dy).toBe(dy)
    expect(s.worldX).toBe(originalX + dx)
    expect(s.worldY).toBe(originalY + dy)
  end)

  it("resetBase re-reads OAM bytes and drops the editor baseline", function()
    local addr = 0x0200
    local originalY, originalX = 20, 40
    local dx, dy = 24, -8
    local writtenY = (originalY + dy) % 256
    local writtenX = (originalX + dx) % 256
    local romRaw = ("\0"):rep(addr) .. string.char(writtenY, 1, 0, writtenX)

    local layer = {
      kind = "sprite",
      patternTable = identityPatternTable(),
      items = {
        {
          startAddr = addr,
          baseX = originalX,
          baseY = originalY,
          dx = 0,
          dy = 0,
          worldX = nil,
          worldY = nil,
        },
      },
    }

    Hydration.hydrateSpriteLayer(layer, {
      romRaw = romRaw,
      tilesPool = { [1] = {} },
      appEditState = {},
      resetBase = true,
    })

    local s = layer.items[1]
    expect(s.baseX).toBe(writtenX)
    expect(s.baseY).toBe(writtenY)
    expect(s.worldX).toBe(writtenX)
    expect(s.worldY).toBe(writtenY)
  end)

  it("resolves OAM sprites from an overridden CHR bank and page", function()
    local bank1Tile = { id = "b1" }
    local bank2Page1 = { id = "b2p1" }
    local bank2Page2 = { id = "b2p2" }
    local tilesPool = {
      [1] = {
        [4] = bank1Tile,
        [260] = { id = "b1p2" },
      },
      [2] = {
        [4] = bank2Page1,
        [260] = bank2Page2,
      },
    }

    local layer = {
      kind = "sprite",
      patternTable = identityPatternTable(),
    }
    local item = {
      startAddr = 0x0200,
      tile = 4,
      bankOverride = 2,
      pageOverride = 1,
    }

    Hydration.ensureTileRefsForSpriteItem(item, "8x8", tilesPool, {}, layer)
    expect(item.topRef).toBe(bank2Page1)
    expect(item.bankOverride).toBe(2)

    item.pageOverride = 2
    Hydration.ensureTileRefsForSpriteItem(item, "8x8", tilesPool, {}, layer)
    expect(item.topRef).toBe(bank2Page2)
  end)

  it("snapshots and restores sprite bankOverride on OAM layout entries", function()
    local layer = {
      kind = "sprite",
      mode = "8x8",
      items = {
        { startAddr = 0x0200, bankOverride = 3, pageOverride = 2, dx = 0, dy = 0 },
      },
    }

    local snap = Hydration.snapshotSpriteLayer(layer)
    expect(snap.items[1].bankOverride).toBe(3)
    expect(snap.items[1].pageOverride).toBe(2)

    local restored = {
      kind = "sprite",
      mode = "8x8",
      items = {
        { startAddr = 0x0200 },
      },
    }
    Hydration.applySnapshotToSpriteLayer(restored, snap, {
      romRaw = ("\0"):rep(0x0204),
      tilesPool = { [3] = { [256] = {} } },
    })
    expect(restored.items[1].bankOverride).toBe(3)
    expect(restored.items[1].pageOverride).toBe(2)
  end)
end)
