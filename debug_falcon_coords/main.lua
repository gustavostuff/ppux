-- Red falcon intro paths. Screen X/Y are swapped against the ROM fields,
-- because $031B reads as the vertical axis and $0335 as the horizontal one.
-- The bytes written on space stay in ROM order: first byte is $031B, second is $0335.

local CANVAS_W, CANVAS_H = 256, 240
local VIEW_W, VIEW_H = 256 * 3, 240 * 3
local GRAB = 2
local ZOOM_STEPS = { 1, 2, 3, 4, 8, 12, 20 }
local zoom = 3
local originX, originY = 0, 0

-- Dot positions, zoom, and pan live only in state.lua.
local sprites = {
  {
    name = "sprite 0",
    file = "011672",
    color = { 0.25, 0.85, 1 },
    points = {},
  },
  {
    name = "sprite 1",
    file = "0116FF",
    color = { 1, 0.55, 0.15 },
    points = {},
  },
}

local selection = {}
local marquee = nil
local drag = nil
local dragging = false
local panning = nil
local UNDO_LIMIT = 400
local undoStack = {}
local redoStack = {}
local editBefore = nil
local status = "Shift-drag selects dots. Drag a selected dot to move the group. Click one dot or empty space clears the selection. Ctrl+Z undoes a move. Ctrl+wheel zooms. Right or middle drag pans."

local function clamp(n, lo, hi)
  if n < lo then
    return lo
  end
  if n > hi then
    return hi
  end
  return n
end

local function byteOf(delta)
  if delta < -128 or delta > 127 then
    return nil
  end
  return delta % 256
end

local function encode(sprite)
  local bytes = {}
  local problems = {}
  for i = 2, #sprite.points do
    local prev = sprite.points[i - 1]
    local cur = sprite.points[i]
    local dx = cur.romX - prev.romX
    local dy = cur.romY - prev.romY
    local bx = byteOf(dx)
    local by = byteOf(dy)
    if not bx or not by then
      problems[#problems + 1] = string.format(
        "%s step %d needs dx=%d dy=%d",
        sprite.name, i - 1, dx, dy
      )
    end
    bytes[#bytes + 1] = bx or 0
    bytes[#bytes + 1] = by or 0
  end
  bytes[#bytes + 1] = 0x80
  return bytes, problems
end

local function hexDump(bytes)
  local lines = {}
  local row = {}
  for i, b in ipairs(bytes) do
    row[#row + 1] = string.format("%02X", b)
    if #row == 16 or i == #bytes then
      lines[#lines + 1] = table.concat(row, " ")
      row = {}
    end
  end
  return table.concat(lines, "\n")
end

local function screenOf(point)
  return point.romY, point.romX
end

local function snapshotPoints()
  local snap = {}
  for spriteIndex, sprite in ipairs(sprites) do
    local points = {}
    for pointIndex, point in ipairs(sprite.points) do
      points[pointIndex] = { romX = point.romX, romY = point.romY }
    end
    snap[spriteIndex] = points
  end
  return snap
end

local function sameSnapshot(a, b)
  for spriteIndex, points in ipairs(a) do
    local other = b[spriteIndex]
    for pointIndex, point in ipairs(points) do
      local there = other[pointIndex]
      if point.romX ~= there.romX or point.romY ~= there.romY then
        return false
      end
    end
  end
  return true
end

local function applySnapshot(snap)
  for spriteIndex, sprite in ipairs(sprites) do
    for pointIndex, point in ipairs(sprite.points) do
      local saved = snap[spriteIndex][pointIndex]
      point.romX = saved.romX
      point.romY = saved.romY
    end
  end
end

local function pushUndo(before)
  undoStack[#undoStack + 1] = before
  if #undoStack > UNDO_LIMIT then
    table.remove(undoStack, 1)
  end
  redoStack = {}
end

local loadedStateText = nil
local failedStateText = nil
local stateReady = false

local function statePath()
  return love.filesystem.getSource() .. "/state.lua"
end

local function readStateText()
  local file = io.open(statePath(), "r")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

local function saveState()
  local lines = {
    "return {",
    string.format("  zoom = %d,", zoom),
    string.format("  originX = %d,", originX),
    string.format("  originY = %d,", originY),
    "  sprites = {",
  }
  for _, sprite in ipairs(sprites) do
    lines[#lines + 1] = "    {"
    for _, point in ipairs(sprite.points) do
      lines[#lines + 1] = string.format("      { romX = %d, romY = %d },", point.romX, point.romY)
    end
    lines[#lines + 1] = "    },"
  end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "}"
  local text = table.concat(lines, "\n") .. "\n"
  local file = io.open(statePath(), "w")
  if not file then
    status = "Could not write state.lua."
    return
  end
  file:write(text)
  file:close()
  loadedStateText = text
  failedStateText = nil
end

local function commitEdit()
  if not editBefore then
    return
  end
  local now = snapshotPoints()
  local changed = not sameSnapshot(editBefore, now)
  if changed then
    pushUndo(editBefore)
  end
  editBefore = nil
  if changed then
    saveState()
  end
end

local function beginEdit()
  if editBefore then
    commitEdit()
  end
  editBefore = snapshotPoints()
end

local function undo()
  commitEdit()
  local snap = undoStack[#undoStack]
  if not snap then
    return
  end
  undoStack[#undoStack] = nil
  redoStack[#redoStack + 1] = snapshotPoints()
  if #redoStack > UNDO_LIMIT then
    table.remove(redoStack, 1)
  end
  applySnapshot(snap)
  dragging = false
  drag = nil
  saveState()
end

local function redo()
  commitEdit()
  local snap = redoStack[#redoStack]
  if not snap then
    return
  end
  redoStack[#redoStack] = nil
  undoStack[#undoStack + 1] = snapshotPoints()
  if #undoStack > UNDO_LIMIT then
    table.remove(undoStack, 1)
  end
  applySnapshot(snap)
  dragging = false
  drag = nil
  saveState()
end

local function ctrlDown()
  return love.keyboard.isDown("lctrl", "rctrl")
end

local function shiftDown()
  return love.keyboard.isDown("lshift", "rshift")
end

local function zoomIndex()
  for i, step in ipairs(ZOOM_STEPS) do
    if step == zoom then
      return i
    end
  end
  return 1
end

local function clampOrigin()
  local contentW = CANVAS_W * zoom
  local contentH = CANVAS_H * zoom
  if contentW <= VIEW_W then
    originX = clamp(originX, 0, VIEW_W - contentW)
  else
    originX = clamp(originX, VIEW_W - contentW, 0)
  end
  if contentH <= VIEW_H then
    originY = clamp(originY, 0, VIEW_H - contentH)
  else
    originY = clamp(originY, VIEW_H - contentH, 0)
  end
  originX = math.floor(originX)
  originY = math.floor(originY)
end

local function applyState(data)
  if type(data.zoom) == "number" then
    for _, step in ipairs(ZOOM_STEPS) do
      if step == data.zoom then
        zoom = step
        break
      end
    end
  end
  if type(data.originX) == "number" then
    originX = data.originX
  end
  if type(data.originY) == "number" then
    originY = data.originY
  end
  clampOrigin()
  if type(data.sprites) ~= "table" then
    return false
  end
  for spriteIndex, sprite in ipairs(sprites) do
    local saved = data.sprites[spriteIndex]
    if type(saved) ~= "table" or #saved == 0 then
      return false
    end
    local points = {}
    for _, point in ipairs(saved) do
      if type(point) ~= "table" or type(point.romX) ~= "number" or type(point.romY) ~= "number" then
        return false
      end
      points[#points + 1] = {
        romX = math.floor(point.romX),
        romY = math.floor(point.romY),
      }
    end
    sprite.points = points
  end
  selection = {}
  marquee = nil
  drag = nil
  dragging = false
  editBefore = nil
  undoStack = {}
  redoStack = {}
  return true
end

local function loadState()
  local text = readStateText()
  if not text then
    if failedStateText ~= "" then
      failedStateText = ""
      status = "state.lua is missing."
    end
    return
  end
  if text == loadedStateText then
    return
  end
  local chunk, err = load(text, statePath())
  if not chunk then
    if text ~= failedStateText then
      failedStateText = text
      status = "state.lua did not load: " .. tostring(err)
    end
    return
  end
  local ok, data = pcall(chunk)
  if not ok or type(data) ~= "table" or not applyState(data) then
    if text ~= failedStateText then
      failedStateText = text
      status = "state.lua did not load."
    end
    return
  end
  loadedStateText = text
  failedStateText = nil
  if stateReady then
    status = "Loaded state.lua."
  end
end

-- Screen pixels to canvas pixels, using the same origin and zoom as the draw.
local function pointerToCanvas(screenX, screenY)
  return (screenX - originX) / zoom, (screenY - originY) / zoom
end

local function pointerInView(screenX, screenY)
  return screenX >= 0 and screenY >= 0 and screenX < VIEW_W and screenY < VIEW_H
end

local function setZoom(newZoom, pivotX, pivotY)
  if newZoom == zoom then
    return
  end
  local canvasX = (pivotX - originX) / zoom
  local canvasY = (pivotY - originY) / zoom
  zoom = newZoom
  originX = math.floor(pivotX - canvasX * zoom)
  originY = math.floor(pivotY - canvasY * zoom)
  clampOrigin()
  saveState()
end

local selectionContains

local function pick(canvasX, canvasY)
  local px = math.floor(canvasX)
  local py = math.floor(canvasY)
  local onPixel = {}
  local best, bestDist
  for spriteIndex, sprite in ipairs(sprites) do
    for pointIndex, point in ipairs(sprite.points) do
      local x, y = screenOf(point)
      if x == px and y == py then
        onPixel[#onPixel + 1] = { sprite = spriteIndex, index = pointIndex }
      end
      local dx = (x + 0.5) - canvasX
      local dy = (y + 0.5) - canvasY
      local dist = dx * dx + dy * dy
      if dist <= GRAB * GRAB and (not bestDist or dist < bestDist) then
        best = { sprite = spriteIndex, index = pointIndex }
        bestDist = dist
      end
    end
  end
  if #onPixel > 0 then
    for _, hit in ipairs(onPixel) do
      if selectionContains(hit) then
        return hit
      end
    end
    return onPixel[1]
  end
  return best
end

function selectionContains(hit)
  for _, item in ipairs(selection) do
    if item.sprite == hit.sprite and item.index == hit.index then
      return true
    end
  end
  return false
end

local function clearSelection()
  selection = {}
end

local function beginFollowDrag(hit, canvasX, canvasY)
  beginEdit()
  dragging = true
  drag = {
    follow = true,
    hits = { hit },
    x = math.floor(canvasX),
    y = math.floor(canvasY),
  }
end

local function beginGroupDrag(canvasX, canvasY)
  local hits = {}
  local base = {}
  for _, hit in ipairs(selection) do
    local point = sprites[hit.sprite].points[hit.index]
    hits[#hits + 1] = { sprite = hit.sprite, index = hit.index }
    base[#base + 1] = { romX = point.romX, romY = point.romY }
  end
  beginEdit()
  dragging = true
  drag = {
    follow = false,
    hits = hits,
    base = base,
    x = math.floor(canvasX),
    y = math.floor(canvasY),
  }
end

local function moveDrag(canvasX, canvasY)
  if not drag then
    return
  end
  if drag.follow then
    local hit = drag.hits[1]
    local point = sprites[hit.sprite].points[hit.index]
    point.romY = clamp(math.floor(canvasX), 0, CANVAS_W - 1)
    point.romX = clamp(math.floor(canvasY), 0, CANVAS_H - 1)
    return
  end
  local dx = math.floor(canvasX) - drag.x
  local dy = math.floor(canvasY) - drag.y
  local minDx, maxDx = -math.huge, math.huge
  local minDy, maxDy = -math.huge, math.huge
  for _, origin in ipairs(drag.base) do
    minDx = math.max(minDx, -origin.romY)
    maxDx = math.min(maxDx, CANVAS_W - 1 - origin.romY)
    minDy = math.max(minDy, -origin.romX)
    maxDy = math.min(maxDy, CANVAS_H - 1 - origin.romX)
  end
  dx = clamp(dx, minDx, maxDx)
  dy = clamp(dy, minDy, maxDy)
  for i, hit in ipairs(drag.hits) do
    local point = sprites[hit.sprite].points[hit.index]
    point.romY = drag.base[i].romY + dx
    point.romX = drag.base[i].romX + dy
  end
end

local function dotsInRect(x0, y0, x1, y1)
  if x1 < x0 then
    x0, x1 = x1, x0
  end
  if y1 < y0 then
    y0, y1 = y1, y0
  end
  local hits = {}
  for spriteIndex, sprite in ipairs(sprites) do
    for pointIndex, point in ipairs(sprite.points) do
      local px, py = screenOf(point)
      if px < x1 and px + 1 > x0 and py < y1 and py + 1 > y0 then
        hits[#hits + 1] = { sprite = spriteIndex, index = pointIndex }
      end
    end
  end
  return hits
end

local function finishMarquee()
  local hits = dotsInRect(marquee.x0, marquee.y0, marquee.x1, marquee.y1)
  if #hits >= 2 then
    selection = hits
  else
    clearSelection()
  end
end

local function selectionLabel()
  if #selection == 0 then
    return "zoom " .. zoom .. "   no dots selected"
  end
  return string.format("zoom %d   %d dots selected", zoom, #selection)
end

local function exportBytes()
  local blocks = {}
  local problems = {}
  for _, sprite in ipairs(sprites) do
    local bytes, spriteProblems = encode(sprite)
    for _, problem in ipairs(spriteProblems) do
      problems[#problems + 1] = problem
    end
    local origin = sprite.points[1]
    if not origin then
      problems[#problems + 1] = sprite.name .. " has no dots in state.lua"
    else
      blocks[#blocks + 1] = string.format(
        "%s  file %s\norigin $031B=%02X $0335=%02X\n%s",
        sprite.name,
        sprite.file,
        origin.romX,
        origin.romY,
        hexDump(bytes)
      )
    end
  end

  local text
  if problems[1] then
    text = "A step is wider than one signed byte, so this is not a ROM list yet.\n"
      .. table.concat(problems, "\n")
  else
    text = "Copied.\n\n" .. table.concat(blocks, "\n\n")
  end

  print(text)
  if problems[1] then
    status = text
  else
    status = "Copied to the clipboard and paths.txt."
  end
  if problems[1] == nil then
    love.system.setClipboardText(text)
    local path = love.filesystem.getSource() .. "/paths.txt"
    local file = io.open(path, "w")
    if file then
      file:write(text, "\n")
      file:close()
      print("wrote " .. path)
    end
  end
end

function love.load()
  love.graphics.setDefaultFilter("nearest", "nearest")
  love.keyboard.setKeyRepeat(true)
  loadState()
  stateReady = true
  canvas = love.graphics.newCanvas(CANVAS_W, CANVAS_H)
  canvas:setFilter("nearest", "nearest")
  background = love.graphics.newImage("base_img.png")
  background:setFilter("nearest", "nearest")
  uiFont = love.graphics.newFont(12)
end

function love.update()
  if dragging or panning or editBefore or marquee then
    return
  end
  loadState()
end

local PULSE_SLOW = 2 * math.pi
local PULSE_FAST = 4 * math.pi

local function pulseColor(color, speed)
  local amount = 0.5 + 0.5 * math.sin(love.timer.getTime() * speed)
  return color[1] * amount, color[2] * amount, color[3] * amount
end

local function sameHit(a, b)
  return a and b and a.sprite == b.sprite and a.index == b.index
end

local function hoveredPoint()
  local mx, my = love.mouse.getPosition()
  if not pointerInView(mx, my) then
    return nil
  end
  local canvasX, canvasY = pointerToCanvas(mx, my)
  if canvasX < 0 or canvasY < 0 or canvasX >= CANVAS_W or canvasY >= CANVAS_H then
    return nil
  end
  return pick(canvasX, canvasY)
end

local function redrawCanvas()
  local hovered = hoveredPoint()
  love.graphics.setCanvas(canvas)
  love.graphics.setBlendMode("replace")
  love.graphics.clear(0, 0, 0, 1)
  love.graphics.setColor(1, 1, 1, 1)
  love.graphics.draw(background, 0, 0)
  local chosen = {}
  for spriteIndex, sprite in ipairs(sprites) do
    local pts = {}
    for pointIndex, point in ipairs(sprite.points) do
      local here = { sprite = spriteIndex, index = pointIndex }
      local marked = selectionContains(here)
      if drag then
        for _, hit in ipairs(drag.hits) do
          if hit.sprite == spriteIndex and hit.index == pointIndex then
            marked = true
            break
          end
        end
      end
      if sameHit(hovered, here) then
        -- drawn after the batch so the faster pulse stays visible
      elseif marked then
        local x, y = screenOf(point)
        chosen[#chosen + 1] = x
        chosen[#chosen + 1] = y
      else
        local x, y = screenOf(point)
        pts[#pts + 1] = x
        pts[#pts + 1] = y
      end
    end
    if #pts > 0 then
      love.graphics.setColor(pulseColor(sprite.color, PULSE_SLOW))
      love.graphics.points(pts)
    end
  end
  if #chosen > 0 then
    love.graphics.setColor(1, 1, 1, 1)
    love.graphics.points(chosen)
  end
  if hovered then
    local sprite = sprites[hovered.sprite]
    local point = sprite.points[hovered.index]
    local x, y = screenOf(point)
    love.graphics.setColor(pulseColor(sprite.color, PULSE_FAST))
    love.graphics.points(x, y)
  end
  love.graphics.setCanvas()
  love.graphics.setBlendMode("alpha")
end

function love.draw()
  redrawCanvas()
  love.graphics.setScissor(0, 0, VIEW_W, VIEW_H)
  love.graphics.setColor(0, 0, 0, 1)
  love.graphics.rectangle("fill", 0, 0, VIEW_W, VIEW_H)
  love.graphics.setColor(1, 1, 1, 1)
  love.graphics.draw(canvas, originX, originY, 0, zoom, zoom)
  if marquee then
    local x0 = math.min(marquee.x0, marquee.x1)
    local y0 = math.min(marquee.y0, marquee.y1)
    local x1 = math.max(marquee.x0, marquee.x1)
    local y1 = math.max(marquee.y0, marquee.y1)
    local sx = math.floor(originX + x0 * zoom)
    local sy = math.floor(originY + y0 * zoom)
    local sw = math.floor(originX + x1 * zoom) - sx
    local sh = math.floor(originY + y1 * zoom) - sy
    love.graphics.setLineStyle("rough")
    love.graphics.setColor(0.45, 0.85, 1, 0.28)
    love.graphics.rectangle("fill", sx, sy, sw, sh)
    love.graphics.setColor(0.7, 0.95, 1, 1)
    love.graphics.rectangle("line", sx + 0.5, sy + 0.5, math.max(sw - 1, 0), math.max(sh - 1, 0))
  end
  love.graphics.setScissor()
  love.graphics.setFont(uiFont)
  love.graphics.setColor(0.25, 0.85, 1)
  love.graphics.print("sprite 0", 8, 8)
  love.graphics.setColor(1, 0.55, 0.15)
  love.graphics.print("sprite 1", 8, 26)

  local info = selectionLabel() .. "\n" .. status
  local _, wrapped = uiFont:getWrap(info, VIEW_W - 16)
  local barH = #wrapped * uiFont:getHeight() + 12
  local barY = VIEW_H - barH
  love.graphics.setColor(0, 0, 0, 0.72)
  love.graphics.rectangle("fill", 0, barY, VIEW_W, barH)
  love.graphics.setColor(0.9, 0.9, 0.9, 1)
  love.graphics.printf(info, 8, barY + 6, VIEW_W - 16)
end

function love.mousepressed(x, y, button)
  if not pointerInView(x, y) then
    return
  end
  if button == 2 or button == 3 then
    commitEdit()
    dragging = false
    drag = nil
    marquee = nil
    panning = {
      originX = originX,
      originY = originY,
      mouseX = x,
      mouseY = y,
    }
    return
  end
  if button ~= 1 then
    return
  end
  local canvasX, canvasY = pointerToCanvas(x, y)
  if shiftDown() then
    commitEdit()
    dragging = false
    drag = nil
    marquee = { x0 = canvasX, y0 = canvasY, x1 = canvasX, y1 = canvasY }
    return
  end
  if canvasX < 0 or canvasY < 0 or canvasX >= CANVAS_W or canvasY >= CANVAS_H then
    clearSelection()
    return
  end
  local hit = pick(canvasX, canvasY)
  if not hit or #selection < 2 or not selectionContains(hit) then
    clearSelection()
    if hit then
      beginFollowDrag(hit, canvasX, canvasY)
    end
    return
  end
  beginGroupDrag(canvasX, canvasY)
end

function love.mousereleased(_, _, button)
  if button == 1 then
    if marquee then
      finishMarquee()
      marquee = nil
      return
    end
    dragging = false
    drag = nil
    commitEdit()
  elseif button == 2 or button == 3 then
    panning = nil
    saveState()
  end
end

function love.mousemoved(x, y)
  if panning then
    originX = panning.originX + (x - panning.mouseX)
    originY = panning.originY + (y - panning.mouseY)
    clampOrigin()
    return
  end
  local canvasX, canvasY = pointerToCanvas(x, y)
  if marquee then
    marquee.x1 = canvasX
    marquee.y1 = canvasY
    return
  end
  if not dragging then
    return
  end
  moveDrag(canvasX, canvasY)
end

function love.wheelmoved(_, dy)
  if dy == 0 then
    return
  end
  local mx, my = love.mouse.getPosition()
  if not pointerInView(mx, my) then
    return
  end
  local step = dy > 0 and 1 or -1
  if love.keyboard.isDown("lctrl", "rctrl") then
    local nextIndex = clamp(zoomIndex() + step, 1, #ZOOM_STEPS)
    setZoom(ZOOM_STEPS[nextIndex], mx, my)
    return
  end
  local pan = 16 * zoom
  if love.keyboard.isDown("lshift", "rshift") then
    originX = originX + step * pan
  else
    originY = originY + step * pan
  end
  clampOrigin()
  saveState()
end

function love.keypressed(key)
  if ctrlDown() and (key == "z" or key == "y") then
    if key == "y" or love.keyboard.isDown("lshift", "rshift") then
      redo()
    else
      undo()
    end
    return
  end
  if key == "space" then
    exportBytes()
    return
  end
  if #selection < 2 or dragging or panning or marquee then
    return
  end
  if key ~= "right" and key ~= "left" and key ~= "down" and key ~= "up" then
    return
  end
  local dx, dy = 0, 0
  if key == "right" then
    dx = 1
  elseif key == "left" then
    dx = -1
  elseif key == "down" then
    dy = 1
  elseif key == "up" then
    dy = -1
  end
  beginEdit()
  local minDx, maxDx = -math.huge, math.huge
  local minDy, maxDy = -math.huge, math.huge
  for _, hit in ipairs(selection) do
    local point = sprites[hit.sprite].points[hit.index]
    minDx = math.max(minDx, -point.romY)
    maxDx = math.min(maxDx, CANVAS_W - 1 - point.romY)
    minDy = math.max(minDy, -point.romX)
    maxDy = math.min(maxDy, CANVAS_H - 1 - point.romX)
  end
  dx = clamp(dx, minDx, maxDx)
  dy = clamp(dy, minDy, maxDy)
  for _, hit in ipairs(selection) do
    local point = sprites[hit.sprite].points[hit.index]
    point.romY = point.romY + dx
    point.romX = point.romX + dy
  end
  commitEdit()
end

function love.quit()
  if readStateText() ~= loadedStateText then
    return
  end
  saveState()
end
