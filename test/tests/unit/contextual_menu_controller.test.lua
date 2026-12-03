local ContextualMenuController = require("controllers.ui.contextual_menu_controller")

describe("contextual_menu_controller.lua", function()
  local fakeNow = 0
  local oldGetTime = nil

  beforeEach(function()
    if not love.timer then
      love.timer = {}
    end
    oldGetTime = love.timer.getTime
    fakeNow = 100
    love.timer.getTime = function()
      return fakeNow
    end
  end)

  afterEach(function()
    love.timer.getTime = oldGetTime
  end)

  local function makeMenu()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 320, h = 240 }
      end,
      cellH = 15,
      childHoverGraceSeconds = 0.18,
    })

    menu:showAt(20, 20, {
      {
        text = "Parent",
        children = {
          { text = "Child" },
        },
      },
      {
        text = "Leaf",
      },
    })

    return menu
  end

  local function cellCenter(cell)
    return cell.x + math.floor(cell.w * 0.5), cell.y + math.floor(cell.h * 0.5)
  end

  it("keeps a submenu open briefly while crossing the gap toward it", function()
    local menu = makeMenu()
    local parentCell = assert(menu.panel:getCell(1, 1), "expected parent cell")
    local px, py = cellCenter(parentCell)

    menu:mousemoved(px, py)
    expect(menu.childMenu).toBeTruthy()

    menu:mousemoved(parentCell.x + parentCell.w + 4, parentCell.y - 4)
    expect(menu.childMenu).toBeTruthy()

    fakeNow = fakeNow + 0.10
    menu:update()
    expect(menu.childMenu).toBeTruthy()

    fakeNow = fakeNow + 0.10
    menu:update()
    expect(menu.childMenu).toBeNil()
  end)

  it("keeps the submenu open briefly when hovering a different leaf item", function()
    local menu = makeMenu()
    menu:setItems({
      {
        text = "Parent",
        children = {
          { text = "Child" },
        },
      },
      {
        text = "Leaf",
      },
    })
    local parentCell = assert(menu.panel:getCell(1, 1), "expected parent cell")
    local leafCell = assert(menu.panel:getCell(1, 2), "expected leaf cell")
    local px, py = cellCenter(parentCell)
    local lx, ly = cellCenter(leafCell)

    menu:mousemoved(px, py)
    expect(menu.childMenu).toBeTruthy()

    menu:mousemoved(lx, ly)
    expect(menu.childMenu).toBeTruthy()

    fakeNow = fakeNow + 0.10
    menu:update()
    expect(menu.childMenu).toBeTruthy()

    fakeNow = fakeNow + 0.10
    menu:update()
    expect(menu.childMenu).toBeNil()
  end)

  it("does not open when every item is disabled (nothing renderable)", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 320, h = 240 }
      end,
      cellH = 15,
    })
    local opened = menu:showAt(10, 10, {
      { text = "Hidden", enabled = false },
    })
    expect(opened).toBe(false)
    expect(menu:isVisible()).toBe(false)
  end)

  it("waits briefly before switching to a different parent item with children", function()
    local menu = makeMenu()
    menu:setItems({
      {
        text = "Parent A",
        children = {
          { text = "Child A" },
        },
      },
      {
        text = "Parent B",
        children = {
          { text = "Child B" },
        },
      },
    })
    local firstCell = assert(menu.panel:getCell(1, 1), "expected first parent cell")
    local secondCell = assert(menu.panel:getCell(1, 2), "expected second parent cell")
    local fx, fy = cellCenter(firstCell)
    local sx, sy = cellCenter(secondCell)

    menu:mousemoved(fx, fy)
    expect(menu.childMenu).toBeTruthy()
    expect(menu.activeChildItem.text).toBe("Parent A")

    menu:mousemoved(sx, sy)
    expect(menu.childMenu).toBeTruthy()
    expect(menu.activeChildItem.text).toBe("Parent A")

    fakeNow = fakeNow + 0.10
    menu:update()
    expect(menu.childMenu).toBeTruthy()
    expect(menu.activeChildItem.text).toBe("Parent A")

    fakeNow = fakeNow + 0.10
    menu:update()
    expect(menu.childMenu).toBeTruthy()
    expect(menu.activeChildItem.text).toBe("Parent B")
  end)

  it("treats the rowGap gutter between items as part of the nearest item hit box", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 320, h = 240 }
      end,
      cellH = 15,
      rowGap = 2,
    })
    local picked = {}
    expect(menu:showAt(10, 10, {
      {
        text = "Top",
        action = function()
          picked[#picked + 1] = "Top"
        end,
      },
      {
        text = "Bottom",
        action = function()
          picked[#picked + 1] = "Bottom"
        end,
      },
    })).toBe(true)

    local top = assert(menu.panel:getCell(1, 1), "top")
    local bottom = assert(menu.panel:getCell(1, 2), "bottom")
    expect(menu.panel._hitTestIncludeRowGaps).toBe(true)
    expect(menu.panel.spacingY).toBe(2)

    -- Mid-gutter between the two rows (1px belongs to each side with rowGap=2).
    local gapYTopShare = top.y + top.h
    local gapYBottomShare = bottom.y - 1
    local midX = top.x + math.floor(top.w * 0.5)

    expect(menu.panel:getCellAt(midX, gapYTopShare)).toBe(top)
    expect(menu.panel:getButtonAt(midX, gapYTopShare)).toBe(top.button)
    expect(menu.panel:getCellAt(midX, gapYBottomShare)).toBe(bottom)
    expect(menu.panel:getButtonAt(midX, gapYBottomShare)).toBe(bottom.button)

    menu:mousepressed(midX, gapYTopShare, 1)
    menu:mousereleased(midX, gapYTopShare, 1)
    expect(picked[1]).toBe("Top")

    menu:showAt(10, 10, {
      {
        text = "Top",
        action = function()
          picked[#picked + 1] = "Top"
        end,
      },
      {
        text = "Bottom",
        action = function()
          picked[#picked + 1] = "Bottom"
        end,
      },
    })
    top = assert(menu.panel:getCell(1, 1), "top")
    bottom = assert(menu.panel:getCell(1, 2), "bottom")
    midX = bottom.x + math.floor(bottom.w * 0.5)
    gapYBottomShare = bottom.y - 1
    menu:mousepressed(midX, gapYBottomShare, 1)
    menu:mousereleased(midX, gapYBottomShare, 1)
    expect(picked[#picked]).toBe("Bottom")
  end)

  it("places root menus beside an anchorRect instead of covering it", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 400, h = 300 }
      end,
      cellH = 15,
    })
    local anchor = { x = 40, y = 40, w = 20, h = 16 }
    menu:showAt(anchor.x + 10, anchor.y + 8, {
      { text = "One" },
      { text = "Two" },
    }, { anchorRect = anchor })

    expect(menu:isVisible()).toBe(true)
    local gap = ContextualMenuController.PARENT_GAP_PX
    -- Prefer below the button.
    expect(menu.y).toBe(anchor.y + anchor.h + gap)
    expect(menu.x).toBe(anchor.x)
    -- Menu must not overlap the anchor.
    local overlaps = menu.x < (anchor.x + anchor.w)
      and (menu.x + menu.panel.w) > anchor.x
      and menu.y < (anchor.y + anchor.h)
      and (menu.y + menu.panel.h) > anchor.y
    expect(overlaps).toBe(false)
  end)

  it("flips a root menu above the anchor when there is no room below", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 400, h = 120 }
      end,
      cellH = 15,
    })
    local anchor = { x = 40, y = 90, w = 20, h = 16 }
    menu:showAt(0, 0, {
      { text = "One" },
      { text = "Two" },
      { text = "Three" },
      { text = "Four" },
    }, { anchorRect = anchor })

    expect(menu:isVisible()).toBe(true)
    local gap = ContextualMenuController.PARENT_GAP_PX
    expect(menu.y + menu.panel.h + gap).toBe(anchor.y)
    local overlaps = menu.x < (anchor.x + anchor.w)
      and (menu.x + menu.panel.w) > anchor.x
      and menu.y < (anchor.y + anchor.h)
      and (menu.y + menu.panel.h) > anchor.y
    expect(overlaps).toBe(false)
  end)

  local function numberedItems(count, opts)
    opts = opts or {}
    local items = {}
    local picked = {}
    for i = 1, count do
      local label = string.format("Item %02d", i)
      local enabled = true
      if opts.disabledFrom and i >= opts.disabledFrom then
        enabled = false
      end
      items[i] = {
        text = label,
        enabled = enabled,
        action = function()
          picked[#picked + 1] = label
        end,
      }
    end
    return items, picked
  end

  local function rowText(menu, row)
    local cell = menu.panel:getCell(1, row)
    return cell and cell.button and cell.button.text or nil
  end

  local function menuPoint(menu)
    return menu.panel.x + 4, menu.panel.y + 4
  end

  it("shows at most 16 rows and scrolls the rest of a long menu", function()
    expect(ContextualMenuController.MAX_VISIBLE_ROWS).toBe(16)
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 320, h = 800 }
      end,
      cellH = 15,
    })
    local shortItems = numberedItems(16)
    menu:showAt(10, 10, shortItems)
    expect(menu.panel.rows).toBe(16)
    expect(rowText(menu, 1)).toBe("Item 01")
    expect(rowText(menu, 16)).toBe("Item 16")
    expect(menu.scrollOffset).toBe(0)

    local items, picked = numberedItems(20)
    menu:showAt(10, 10, items)
    expect(menu.panel.rows).toBe(16)
    expect(rowText(menu, 1)).toBe("Item 01")
    expect(rowText(menu, 16)).toBe("Item 16")
    expect(menu.panel:getCell(1, 17)).toBeNil()

    local px, py = menuPoint(menu)
    expect(menu:wheelmoved(0, -1, px, py)).toBe(true)
    expect(menu.scrollOffset).toBe(1)
    expect(rowText(menu, 1)).toBe("Item 02")
    expect(rowText(menu, 16)).toBe("Item 17")

    menu:wheelmoved(0, -3, px, py)
    expect(menu.scrollOffset).toBe(4)
    expect(rowText(menu, 1)).toBe("Item 05")
    expect(rowText(menu, 16)).toBe("Item 20")

    menu:wheelmoved(0, -1, px, py)
    expect(menu.scrollOffset).toBe(4)

    menu:wheelmoved(0, 1, px, py)
    expect(menu.scrollOffset).toBe(3)
    expect(rowText(menu, 1)).toBe("Item 04")

    local last = assert(menu.panel:getCell(1, 16), "last visible row")
    menu:mousepressed(last.x + 2, last.y + 2, 1)
    menu:mousereleased(last.x + 2, last.y + 2, 1)
    expect(picked[#picked]).toBe("Item 19")

    expect(menu:wheelmoved(0, -1, 0, 0)).toBe(false)
    expect(menu.scrollOffset).toBe(3)

    menu:setItems(items)
    expect(menu.scrollOffset).toBe(0)
    expect(rowText(menu, 1)).toBe("Item 01")
  end)

  it("does not count disabled rows toward the 16-row window", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 320, h = 800 }
      end,
      cellH = 15,
    })
    local items = numberedItems(20, { disabledFrom = 17 })
    menu:showAt(10, 10, items)
    expect(menu.panel.rows).toBe(16)
    expect(rowText(menu, 16)).toBe("Item 16")
    local px, py = menuPoint(menu)
    menu:wheelmoved(0, -1, px, py)
    expect(menu.scrollOffset).toBe(0)
    expect(rowText(menu, 1)).toBe("Item 01")
  end)

  it("scrolls a dynamically built submenu independently of its parent", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 640, h = 800 }
      end,
      cellH = 15,
    })
    local children = numberedItems(18)
    menu:showAt(20, 20, {
      {
        text = "Grouped Windows",
        children = function()
          return children
        end,
      },
    })
    local parentCell = assert(menu.panel:getCell(1, 1), "parent row")
    menu:mousemoved(parentCell.x + 4, parentCell.y + 4)
    local child = assert(menu.childMenu, "expected submenu")
    expect(child.panel.rows).toBe(16)
    expect(rowText(child, 1)).toBe("Item 01")
    expect(rowText(child, 16)).toBe("Item 16")

    local cx, cy = menuPoint(child)
    expect(menu:wheelmoved(0, -2, cx, cy)).toBe(true)
    expect(child.scrollOffset).toBe(2)
    expect(menu.scrollOffset).toBe(0)
    expect(rowText(child, 1)).toBe("Item 03")
    expect(rowText(child, 16)).toBe("Item 18")
  end)

  it("fades the menu scrollbar the same way window content scrollbars fade", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 320, h = 800 }
      end,
      cellH = 15,
    })
    menu:showAt(10, 10, numberedItems(2))
    expect(menu.scrollbarOpacity).toBe(0)

    menu:showAt(10, 10, numberedItems(20))
    expect(menu.scrollbarOpacity).toBe(ContextualMenuController.SCROLL_BAR_OPACITY_TIME)
    expect(ContextualMenuController.SCROLL_BAR_THICKNESS_PX).toBe(1)

    menu:update()
    fakeNow = fakeNow + 0.3
    menu:update()
    expect(menu.scrollbarOpacity).toBe(1)

    fakeNow = fakeNow + 3
    menu:update()
    expect(menu.scrollbarOpacity).toBe(0)

    local px, py = menuPoint(menu)
    menu:wheelmoved(0, -1, px, py)
    expect(menu.scrollbarOpacity).toBe(ContextualMenuController.SCROLL_BAR_OPACITY_TIME)

    for _ = 1, 20 do
      menu:wheelmoved(0, -1, px, py)
    end
    local parked = menu.scrollOffset
    menu:update()
    fakeNow = fakeNow + 0.3
    menu:update()
    expect(menu.scrollbarOpacity).toBe(1)
    fakeNow = fakeNow + 3
    menu:update()
    expect(menu.scrollbarOpacity).toBe(0)
    menu:wheelmoved(0, -1, px, py)
    expect(menu.scrollOffset).toBe(parked)
    expect(menu.scrollbarOpacity).toBe(ContextualMenuController.SCROLL_BAR_OPACITY_TIME)
  end)

  it("keeps the menu scrollbar inside the menu, one pixel left of the right edge", function()
    local menu = ContextualMenuController.new({
      getBounds = function()
        return { w = 320, h = 800 }
      end,
      cellH = 15,
    })
    menu:showAt(10, 10, numberedItems(20))
    local oldRectangle = love.graphics.rectangle
    local function thumbFromDraw()
      local fills = {}
      love.graphics.rectangle = function(mode, x, y, w, h, ...)
        if mode == "fill" then
          fills[#fills + 1] = { x = x, y = y, w = w, h = h }
        end
        return oldRectangle(mode, x, y, w, h, ...)
      end
      menu:draw()
      love.graphics.rectangle = oldRectangle
      local panel = menu.panel
      local thumb = nil
      for i = #fills, 1, -1 do
        local fill = fills[i]
        if fill.x == panel.x + panel.w - 1 and fill.w == 1 then
          thumb = fill
          break
        end
      end
      return thumb, panel
    end

    local topThumb, panel = thumbFromDraw()
    expect(topThumb).toBeTruthy()
    expect(topThumb.y >= panel.y).toBe(true)
    expect(topThumb.y + topThumb.h <= panel.y + panel.h).toBe(true)

    local px, py = menuPoint(menu)
    for _ = 1, 30 do
      menu:wheelmoved(0, -1, px, py)
    end
    local bottomThumb = thumbFromDraw()
    expect(bottomThumb.y >= panel.y).toBe(true)
    expect(bottomThumb.y + bottomThumb.h <= panel.y + panel.h).toBe(true)
    expect(bottomThumb.y > topThumb.y).toBe(true)
  end)
end)
