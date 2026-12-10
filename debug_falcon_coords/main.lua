-- Red falcon intro paths. Screen X/Y are swapped against the ROM fields,
-- because $031B reads as the vertical axis and $0335 as the horizontal one.
-- The bytes written on space stay in ROM order: first byte is $031B, second is $0335.

local CANVAS_W, CANVAS_H = 256, 240
local VIEW_W, VIEW_H = 256 * 3, 240 * 3
local GRAB = 2
local ZOOM_STEPS = { 1, 2, 3, 4, 8, 12, 20 }
local zoom = 3
local originX, originY = 0, 0

local sprites = {
  {
    name = "sprite 0",
    file = "011672",
    color = { 0.25, 0.85, 1 },
    hex = "02fe01fe01fe01ff01fe00fe00fefffe00fefffefffefffefffefffefffefffefffefffefffffefffeff00fefefefeffff00ff02ff02ff02ff02fe02ff02ff02fe02ff02ff02ff02fe02fe02fe02ff02ff02010202020202010202020202ff02ff02fe01fe00fe01fe00fe01fe00fefffe00ffff00020002000200020102010201020102010201010200010180",
    points = {},
  },
  {
    name = "sprite 1",
    file = "0116FF",
    color = { 1, 0.55, 0.15 },
    hex = "0202010201020101010200020002ff020002ff02ff02ff02ff02ff02ff02ff02ff02ff02ff01fe01fe010002ff02fe01ff00fffefffefffefffefefefffefffefefefffefffefffefefefefefefefffefffe01fe02fe02fe01fe02fe02fefffefffefefefefffefffe000002ff02000201010001000280",
    points = {},
  },
}

sprites[1].points[1] = { romX = 0x4A, romY = 0x74 }
sprites[2].points[1] = { romX = 0x4A, romY = 0x8C }

local selected = nil
local dragging = false
local panning = nil
local UNDO_LIMIT = 400
local undoStack = {}
local redoStack = {}
local editBefore = nil
local status = "Ctrl+Z undoes a dot move, Ctrl+Y or Ctrl+Shift+Z redoes it. Ctrl+wheel zooms. Right or middle drag pans. Space copies both byte lists."

local function signed(byte)
  if byte >= 128 then
    return byte - 256
  end
  return byte
end

local function clamp(n, lo, hi)
  if n < lo then
    return lo
  end
  if n > hi then
    return hi
  end
  return n
end

local function buildPoints(sprite)
  local romX = sprite.points[1].romX
  local romY = sprite.points[1].romY
  local points = { { romX = romX, romY = romY } }
  local i = 1
  while i <= #sprite.hex do
    local dx = tonumber(sprite.hex:sub(i, i + 1), 16)
    if dx == 0x80 then
      break
    end
    local dy = tonumber(sprite.hex:sub(i + 2, i + 3), 16)
    romX = (romX + signed(dx)) % 256
    romY = (romY + signed(dy)) % 256
    points[#points + 1] = { romX = romX, romY = romY }
    i = i + 4
  end
  sprite.points = points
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

local function compact(bytes)
  local parts = {}
  for i, b in ipairs(bytes) do
    parts[i] = string.format("%02X", b)
  end
  return table.concat(parts)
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

local function commitEdit()
  if not editBefore then
    return
  end
  local now = snapshotPoints()
  if not sameSnapshot(editBefore, now) then
    pushUndo(editBefore)
  end
  editBefore = nil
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
end

local function ctrlDown()
  return love.keyboard.isDown("lctrl", "rctrl")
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
end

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
    if selected then
      for _, hit in ipairs(onPixel) do
        if hit.sprite == selected.sprite and hit.index == selected.index then
          return hit
        end
      end
    end
    return onPixel[1]
  end
  return best
end

local function moveSelected(canvasX, canvasY)
  if not selected then
    return
  end
  local point = sprites[selected.sprite].points[selected.index]
  point.romY = clamp(canvasX, 0, CANVAS_W - 1)
  point.romX = clamp(canvasY, 0, CANVAS_H - 1)
end

local function selectionLabel()
  if not selected then
    return "zoom " .. zoom .. "   no dot selected"
  end
  local sprite = sprites[selected.sprite]
  local point = sprite.points[selected.index]
  return string.format(
    "zoom %d   %s point %d   screen %d,%d",
    zoom, sprite.name, selected.index, point.romY, point.romX
  )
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
    blocks[#blocks + 1] = string.format(
      "%s  file %s\norigin $031B=%02X $0335=%02X\n%s",
      sprite.name,
      sprite.file,
      origin.romX,
      origin.romY,
      hexDump(bytes)
    )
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
  for _, sprite in ipairs(sprites) do
    buildPoints(sprite)
    local bytes, problems = encode(sprite)
    if problems[1] or compact(bytes) ~= sprite.hex:upper() then
      print("round-trip failed for " .. sprite.name)
      status = "round-trip failed for " .. sprite.name
    end
  end
  canvas = love.graphics.newCanvas(CANVAS_W, CANVAS_H)
  canvas:setFilter("nearest", "nearest")
  background = love.graphics.newImage("base_img.png")
  background:setFilter("nearest", "nearest")
  uiFont = love.graphics.newFont(12)
end

local function redrawCanvas()
  love.graphics.setCanvas(canvas)
  love.graphics.setBlendMode("replace")
  love.graphics.clear(0, 0, 0, 1)
  love.graphics.setColor(1, 1, 1, 1)
  love.graphics.draw(background, 0, 0)
  for spriteIndex, sprite in ipairs(sprites) do
    local pts = {}
    for pointIndex, point in ipairs(sprite.points) do
      local selectedHere = selected
        and selected.sprite == spriteIndex
        and selected.index == pointIndex
      if not selectedHere then
        local x, y = screenOf(point)
        pts[#pts + 1] = x
        pts[#pts + 1] = y
      end
    end
    if #pts > 0 then
      love.graphics.setColor(sprite.color)
      love.graphics.points(pts)
    end
  end
  if selected then
    local point = sprites[selected.sprite].points[selected.index]
    local x, y = screenOf(point)
    love.graphics.setColor(1, 1, 1, 1)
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
  if canvasX < 0 or canvasY < 0 or canvasX >= CANVAS_W or canvasY >= CANVAS_H then
    return
  end
  local hit = pick(canvasX, canvasY)
  if hit then
    beginEdit()
    selected = hit
    dragging = true
  end
end

function love.mousereleased(_, _, button)
  if button == 1 then
    dragging = false
    commitEdit()
  elseif button == 2 or button == 3 then
    panning = nil
  end
end

function love.mousemoved(x, y)
  if panning then
    originX = panning.originX + (x - panning.mouseX)
    originY = panning.originY + (y - panning.mouseY)
    clampOrigin()
    return
  end
  if not dragging then
    return
  end
  local canvasX, canvasY = pointerToCanvas(x, y)
  moveSelected(math.floor(canvasX), math.floor(canvasY))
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
  if not selected or dragging or panning then
    return
  end
  if key ~= "right" and key ~= "left" and key ~= "down" and key ~= "up" then
    return
  end
  local point = sprites[selected.sprite].points[selected.index]
  beginEdit()
  if key == "right" then
    point.romY = clamp(point.romY + 1, 0, CANVAS_W - 1)
  elseif key == "left" then
    point.romY = clamp(point.romY - 1, 0, CANVAS_W - 1)
  elseif key == "down" then
    point.romX = clamp(point.romX + 1, 0, CANVAS_H - 1)
  elseif key == "up" then
    point.romX = clamp(point.romX - 1, 0, CANVAS_H - 1)
  end
  commitEdit()
end
