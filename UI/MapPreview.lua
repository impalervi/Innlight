local ADDON, NS = ...

-- Compact-mode map preview (spec Docs/02-Design.md 5.5): a static 300x150 render of a
-- destination's zone map. The art frame is the map's first art layer at its own pixel size
-- (layerWidth x layerHeight), tiled like Blizzard's MapCanvasDetailLayerMixin, with every
-- explored area revealed the same way UI/MapView.lua does it; the frame is then scaled to fit
-- and centred, and clipped by its parent. Town-level destinations get a 22px pin.
NS.MapPreview = NS.MapPreview or {}

local W = NS.Widgets

local BOX_W, BOX_H = 300, 150
local PIN_SIZE = 22
local PIN_TEMPLATE_SIZE = 26 -- InnlightPinTemplate

local P = {
  box = nil,       -- clips everything below it
  art = nil,       -- layerWidth x layerHeight, scaled to fit; clips its tiles
  layer = nil,     -- holds the base tiles and the reveal overlays
  tiles = {},      -- pooled base tiles
  reveal = {},     -- pooled reveal overlays
  revealUsed = 0,
  anchor = nil,    -- unscaled 1x1 frame the pin is centred on
  pin = nil,
  empty = nil,
  mapID = nil,
  drawn = false,
  artW = 0, artH = 0, scale = 1,
}

-- Base art ------------------------------------------------------------------------------

local function DrawBase(mapID)
  for _, tex in ipairs(P.tiles) do tex:Hide() end
  if not C_Map or not C_Map.GetMapArtLayers or not C_Map.GetMapArtLayerTextures then return false end

  local okLayers, layers = pcall(C_Map.GetMapArtLayers, mapID)
  local layer = okLayers and type(layers) == "table" and layers[1]
  if not layer then return false end
  local w, h = layer.layerWidth or 0, layer.layerHeight or 0
  local tw, th = layer.tileWidth or 256, layer.tileHeight or 256
  if w <= 0 or h <= 0 or tw <= 0 or th <= 0 then return false end

  local okTex, textures = pcall(C_Map.GetMapArtLayerTextures, mapID, 1)
  if not okTex or type(textures) ~= "table" then return false end

  -- Row-major, like MapCanvasDetailLayerMixin:RefreshDetailTiles. The last row/column spill
  -- past the layer edge; the art frame clips them.
  local cols, rows = math.ceil(w / tw), math.ceil(h / th)
  local drawn = 0
  for row = 1, rows do
    for col = 1, cols do
      local i = (row - 1) * cols + col
      local file = textures[i]
      if file then
        local tex = P.tiles[i]
        if not tex then
          tex = P.layer:CreateTexture(nil, "BACKGROUND")
          P.tiles[i] = tex
        end
        tex:ClearAllPoints()
        tex:SetSize(tw, th)
        tex:SetPoint("TOPLEFT", P.layer, "TOPLEFT", (col - 1) * tw, -(row - 1) * th)
        tex:SetShown(W.SetSmoothTexture(tex, file))
        drawn = drawn + 1
      end
    end
  end

  P.artW, P.artH = w, h
  return drawn > 0
end

-- Reveal overlays (mirrors PlaceRevealTiles / RefreshReveal in UI/MapView.lua) -----------

local function RevealTexture()
  P.revealUsed = P.revealUsed + 1
  local tex = P.reveal[P.revealUsed]
  if not tex then
    tex = P.layer:CreateTexture(nil, "ARTWORK", nil, -1)
    P.reveal[P.revealUsed] = tex
  end
  return tex
end

-- 256px tiles, each file padded to a power of two, row-major (MapExplorationPinMixin).
local function PlaceRevealTiles(files, offsetX, offsetY, width, height)
  if not offsetX or not offsetY or not width or not height then return end
  local numWide, numTall = math.ceil(width / 256), math.ceil(height / 256)
  for j = 1, numTall do
    local pixelH = (j < numTall) and 256 or ((height % 256 == 0) and 256 or (height % 256))
    local fileH = 16
    while fileH < pixelH do fileH = fileH * 2 end
    for k = 1, numWide do
      local pixelW = (k < numWide) and 256 or ((width % 256 == 0) and 256 or (width % 256))
      local fileW = 16
      while fileW < pixelW do fileW = fileW * 2 end
      local id = tonumber(files[(j - 1) * numWide + k])
      if id then
        local tex = RevealTexture()
        tex:SetSize(pixelW, pixelH)
        tex:SetTexCoord(0, pixelW / fileW, 0, pixelH / fileH)
        tex:ClearAllPoints()
        tex:SetPoint("TOPLEFT", P.layer, "TOPLEFT", offsetX + 256 * (k - 1), -(offsetY + 256 * (j - 1)))
        W.SetSmoothTexture(tex, id)
        tex:Show()
      end
    end
  end
end

local function DrawReveal(mapID)
  for i = 1, P.revealUsed do P.reveal[i]:Hide() end
  P.revealUsed = 0

  -- Pieces this character explored, from the game.
  local seen = {}
  if C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures then
    local ok, explored = pcall(C_MapExplorationInfo.GetExploredMapTextures, mapID)
    for _, info in ipairs((ok and type(explored) == "table" and explored) or {}) do
      local key = tostring(info.textureWidth) .. ":" .. tostring(info.textureHeight) .. ":"
        .. tostring(info.offsetX) .. ":" .. tostring(info.offsetY)
      seen[key] = true
      if not info.isShownByMouseOver then
        PlaceRevealTiles(info.fileDataIDs or {}, info.offsetX, info.offsetY, info.textureWidth, info.textureHeight)
      end
    end
  end

  -- Everything else from Data/Reveal.lua, keyed by the map's art id.
  local artID
  if C_Map and C_Map.GetMapArtID then
    local ok, id = pcall(C_Map.GetMapArtID, mapID)
    if ok then artID = id end
  end
  local pieces = NS.MapReveal and artID and NS.MapReveal[artID]
  for key, ids in pairs(pieces or {}) do
    if not seen[key] then
      local w, h, x, y = strsplit(":", key)
      PlaceRevealTiles({ strsplit(",", ids) }, tonumber(x), tonumber(y), tonumber(w), tonumber(h))
    end
  end
end

-- Fit, centre and pin --------------------------------------------------------------------

local function Fit()
  P.scale = math.min(BOX_W / P.artW, BOX_H / P.artH)
  P.art:SetScale(P.scale)
  P.art:SetSize(P.artW, P.artH)
  P.art:ClearAllPoints()
  P.art:SetPoint("CENTER", P.box, "CENTER", 0, 0)
end

local function EnsurePin()
  if P.pin then return P.pin end
  local ok, pin = pcall(CreateFrame, "Frame", nil, P.anchor, "InnlightPinTemplate")
  if not ok or not pin then return nil end
  -- Art only: no canvas, no scripts, no mouse. Same look as the map pins, 22px.
  if type(pin.StyleArt) == "function" then pcall(pin.StyleArt, pin) end
  pin:EnableMouse(false)
  pin:SetScale(PIN_SIZE / PIN_TEMPLATE_SIZE)
  pin:ClearAllPoints()
  pin:SetPoint("CENTER", P.anchor, "CENTER", 0, 0)
  if pin.Glow then pin.Glow:SetAlpha(0) end
  P.pin = pin
  return pin
end

local function PlacePin(dest)
  local show = P.drawn and dest.level ~= "zone" and type(dest.x) == "number" and type(dest.y) == "number"
  if not show then
    P.anchor:Hide()
    return
  end
  local pin = EnsurePin()
  if not pin then
    P.anchor:Hide()
    return
  end
  local drawnW, drawnH = P.artW * P.scale, P.artH * P.scale
  local left = (BOX_W - drawnW) / 2 + dest.x * drawnW
  local top = (BOX_H - drawnH) / 2 + dest.y * drawnH
  P.anchor:ClearAllPoints()
  P.anchor:SetPoint("CENTER", P.box, "TOPLEFT", left, -top)
  if type(pin.SetArt) == "function" then pcall(pin.SetArt, pin, dest) end
  P.anchor:Show()
end

-- Public API -----------------------------------------------------------------------------

--- Builds the preview (300x150) centred in `parent` (the MAP section's inset). Call once.
function NS.MapPreview.Create(parent)
  if P.box then return P.box end
  local box = CreateFrame("Frame", nil, parent)
  box:SetSize(BOX_W, BOX_H)
  box:SetPoint("CENTER", parent, "CENTER", 0, 0)
  pcall(box.SetClipsChildren, box, true)

  local bg = box:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture(W.WHITE8X8)
  bg:SetAllPoints(box)
  local c = NS.Theme.bg
  bg:SetVertexColor(c[1], c[2], c[3], 1)

  local art = CreateFrame("Frame", nil, box)
  art:SetFrameLevel(box:GetFrameLevel() + 1)
  pcall(art.SetClipsChildren, art, true)
  local layer = CreateFrame("Frame", nil, art)
  layer:SetAllPoints(art)

  local anchor = CreateFrame("Frame", nil, box)
  anchor:SetSize(1, 1)
  anchor:SetFrameLevel(box:GetFrameLevel() + 10)
  anchor:Hide()

  local empty = W.Text(box, "GameFontDisableSmall")
  empty:SetPoint("CENTER", box, "CENTER", 0, 0)
  empty:SetText("No map art for this place")
  empty:Hide()

  P.box, P.art, P.layer, P.anchor, P.empty = box, art, layer, anchor, empty
  box:Hide()
  return box
end

--- Shows `dest` (a destination: mapID, and x/y/level for the pin). Redraws the art only when
--- the map changes.
function NS.MapPreview.Show(dest)
  if not P.box then return end
  if type(dest) ~= "table" or not dest.mapID then
    NS.MapPreview.Hide()
    return
  end
  if dest.mapID ~= P.mapID then
    P.mapID = dest.mapID
    local okDraw, drawn = pcall(DrawBase, dest.mapID)
    P.drawn = okDraw and drawn or false
    if P.drawn then
      Fit()
      local okReveal, err = pcall(DrawReveal, dest.mapID)
      if not okReveal then NS.Debug("map preview reveal failed: " .. tostring(err)) end
    end
    P.art:SetShown(P.drawn)
    P.empty:SetShown(not P.drawn)
  end
  PlacePin(dest)
  P.box:Show()
end

function NS.MapPreview.Hide()
  if P.box then P.box:Hide() end
end
