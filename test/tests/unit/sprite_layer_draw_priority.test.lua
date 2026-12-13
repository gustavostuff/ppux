local SpriteLayerDraw = require("ui.windows_system.sprite_layer_draw")

local function isBackground(layer)
  return layer and layer.kind == "tile"
end

local function priorities(steps)
  local out = {}
  for _, step in ipairs(steps) do
    out[#out + 1] = {
      layerIndex = step.layerIndex,
      kind = step.kind,
      spritePriority = step.spritePriority,
    }
  end
  return out
end

describe("sprite_layer_draw.lua background priority", function()
  it("draws behind-background sprites once, before the nametable", function()
    local layers = {
      { kind = "tile" },
      {
        kind = "sprite",
        items = {
          { behindBackground = false },
          { behindBackground = true },
        },
      },
      { kind = "sprite" },
    }

    local steps = priorities(SpriteLayerDraw.planLayerDrawSteps(layers, { 1, 2, 3 }, isBackground))
    expect(steps).toEqual({
      { layerIndex = 2, kind = "sprite", spritePriority = "behind" },
      { layerIndex = 3, kind = "sprite", spritePriority = "behind" },
      { layerIndex = 1, kind = "tile", spritePriority = nil },
      { layerIndex = 2, kind = "sprite", spritePriority = "front" },
      { layerIndex = 3, kind = "sprite", spritePriority = "front" },
    })
  end)

  it("keeps a sprite-only window on one pass", function()
    local layers = {
      { kind = "sprite" },
    }
    local steps = priorities(SpriteLayerDraw.planLayerDrawSteps(layers, { 1 }, isBackground))
    expect(steps).toEqual({
      { layerIndex = 1, kind = "sprite", spritePriority = nil },
    })
  end)

  it("filters a pass by the sprite priority flag and by attribute bit 5", function()
    local behind = { behindBackground = true }
    local front = { behindBackground = false }
    local fromAttr = { attr = 0x20 }
    expect(SpriteLayerDraw.includesSpriteInPass(behind, "behind")).toBe(true)
    expect(SpriteLayerDraw.includesSpriteInPass(behind, "front")).toBe(false)
    expect(SpriteLayerDraw.includesSpriteInPass(front, "front")).toBe(true)
    expect(SpriteLayerDraw.includesSpriteInPass(front, "behind")).toBe(false)
    expect(SpriteLayerDraw.includesSpriteInPass(fromAttr, "behind")).toBe(true)
    expect(SpriteLayerDraw.includesSpriteInPass(behind, nil)).toBe(true)
  end)
end)
