local ADDON, NS = ...

-- Embedded map canvas + data provider, with a fallback canvas for clients where
-- MapCanvasFrameTemplate is missing or errors (spec 4.4).
NS.MapView = NS.MapView or {}
NS.MapView.engine = nil

-- InnlightPinMixin/InnlightSelfPinMixin are globals: UI/Templates.xml looks them up by
-- name via `mixin="..."`. Guarded so the XML still loads if MapCanvasPinMixin is absent.
local baseMixin = (type(MapCanvasPinMixin) == "table") and MapCanvasPinMixin or {}
if type(CreateFromMixins) == "function" then
  InnlightPinMixin = CreateFromMixins(baseMixin)
  InnlightSelfPinMixin = CreateFromMixins(baseMixin)
else
  InnlightPinMixin, InnlightSelfPinMixin = {}, {}
  for k, v in pairs(baseMixin) do
    InnlightPinMixin[k] = v
    InnlightSelfPinMixin[k] = v
  end
end

local selectedKey = nil
local activePins = {}
local fallback = { tiles = {}, pins = {}, selfPin = nil, frame = nil, mapID = nil }

-- Forward declarations so the fallback-engine helpers below can call each other
-- regardless of definition order.
local ComputeVisiblePins, FallbackDrawTiles, FallbackAcquirePin, FallbackHidePinsFrom,
      FallbackRefresh, FallbackOnMapClick, EnsureCanvasSize

local GLOW_SELECTED, GLOW_HOVER = 0.45, 0.2

local function ApplyGlow(pin, on)
  if pin and pin.Glow then pin.Glow:SetAlpha(on and GLOW_SELECTED or 0) end
end

-- Blizzard's pin frame-level manager hands out absolute levels that can sit below the
-- scroll child (and its background). Keep every pin above its parent.
local function RaisePin(pin, extra)
  local parent = pin and pin:GetParent()
  if not parent or not parent.GetFrameLevel then return end
  local minLevel = parent:GetFrameLevel() + 5 + (extra or 0)
  if (pin:GetFrameLevel() or 0) < minLevel then pin:SetFrameLevel(minLevel) end
end

-- Positions a pin via the canvas's own SetPosition when it works (the normal, scale-
-- correct path), otherwise falls back to a plain SetPoint against the parent's size
-- (used by the fallback engine, where there is no real map canvas underneath).
local function PositionPin(pin, px, py)
  local positioned = type(pin.SetPosition) == "function" and pcall(pin.SetPosition, pin, px, py)
  if not positioned then
    local parent = pin:GetParent()
    local pw = (parent and parent:GetWidth()) or 0
    local ph = (parent and parent:GetHeight()) or 0
    pin:ClearAllPoints()
    pin:SetPoint("CENTER", parent, "TOPLEFT", (px or 0) * pw, -(py or 0) * ph)
  end
end

-- ---------------------------------------------------------------------------------------
-- Pin mixins
-- ---------------------------------------------------------------------------------------

--- One-time art setup (UI/Templates.xml), shared with the compact-mode preview
--- (UI/MapPreview.lua), which builds the same template outside any map canvas.
function InnlightPinMixin:StyleArt()
  if self.innlightStyled then return end
  self.innlightStyled = true
  local W = NS.Widgets
  -- Mipmapped filtering keeps the discs round and smooth at pin size.
  if self.Backing then W.SetSmoothTexture(self.Backing, W.MINIMAP_DISC) end
  if self.Glow then
    W.SetSmoothTexture(self.Glow, W.CIRCLE)
    pcall(self.Glow.SetBlendMode, self.Glow, "ADD")
    local accent = NS.Theme.accent
    self.Glow:SetVertexColor(accent[1], accent[2], accent[3], 1)
  end
end

--- Every pin is the same minimap-button circle with the host count on its disc: white
--- (GameFontHighlight) on town pins, gold (GameFontNormal) on zone-level and aggregate
--- pins. A place nobody is known at yet (the preview of a searched town) shows the bare disc.
function InnlightPinMixin:SetArt(dest)
  local label = self.Label
  if not label then return end
  local n = #((dest and dest.hosts) or {})
  local zone = dest and (dest.level == "zone" or dest.isAggregate)
  pcall(label.SetFontObject, label, zone and "GameFontNormal" or "GameFontHighlight")
  label:SetText(n > 0 and tostring(n) or "")
  label:Show()
end

function InnlightPinMixin:OnLoad()
  if self.innlightLoadedOnce then return end -- the canvas calls OnLoad for new pins too
  self.innlightLoadedOnce = true
  local okLevel = pcall(self.UseFrameLevelType, self, "PIN_FRAME_LEVEL_INNLIGHT")
  if not okLevel then NS.Print("pin UseFrameLevelType failed") end

  self:StyleArt()

  self:SetScript("OnEnter", self.OnMouseEnter)
  self:SetScript("OnLeave", self.OnMouseLeave)
  self:SetScript("OnMouseUp", function(pinFrame, button, upInside)
    if upInside ~= false then pinFrame:OnClick(button) end
  end)
end

function InnlightPinMixin:OnAcquired(dest, px, py)
  pcall(self.OnLoad, self) -- no-op once it has run

  self.dest = dest
  PositionPin(self, px, py)
  self:SetArt(dest)

  if dest.key then
    activePins[dest.key] = self
    ApplyGlow(self, dest.key == selectedKey)
  else
    ApplyGlow(self, false)
  end
  RaisePin(self, 2)
end

function InnlightPinMixin:OnMouseEnter()
  if not self.dest or not GameTooltip then return end
  -- The minimap-button hover: a faint glow, unless the pin already wears the selection glow.
  if self.Glow and not (self.dest.key and self.dest.key == selectedKey) then
    self.Glow:SetAlpha(GLOW_HOVER)
  end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:SetText(self.dest.town, 1, 1, 1)
  local dim, text = NS.Theme.dim, NS.Theme.text
  GameTooltip:AddLine(self.dest.zone, dim[1], dim[2], dim[3])
  local hosts = self.dest.hosts or {}
  local listed, scanned = 0, 0
  for _, h in ipairs(hosts) do
    if h.source == "scan" then scanned = scanned + 1 else listed = listed + 1 end
  end
  local parts = {}
  if listed > 0 then parts[#parts + 1] = listed .. " listed" end
  if scanned > 0 then parts[#parts + 1] = scanned .. " seen by /who" end
  GameTooltip:AddLine(#parts > 0 and table.concat(parts, "  ·  ") or "No mages", text[1], text[2], text[3])
  for i = 1, math.min(6, #hosts) do
    local h = hosts[i]
    local c = NS.Platform.ClassColor(h.class)
    GameTooltip:AddLine(h.name or "?", c.r or 0.6, c.g or 0.6, c.b or 0.6)
  end
  GameTooltip:Show()
end

function InnlightPinMixin:OnMouseLeave()
  if self.dest then ApplyGlow(self, self.dest.key ~= nil and self.dest.key == selectedKey) end
  if GameTooltip then GameTooltip:Hide() end
end

function InnlightPinMixin:OnClick(button)
  if button ~= "LeftButton" or not self.dest then return end
  if self.dest.isAggregate then
    if NS.MapView.canvas and type(NS.MapView.canvas.SetMapID) == "function" then
      pcall(NS.MapView.canvas.SetMapID, NS.MapView.canvas, self.dest.mapID)
    end
  else
    NS.Events:Fire("SELECT_DESTINATION", self.dest.key)
  end
end

function InnlightSelfPinMixin:OnLoad()
  -- constant-size dot, no interaction; sits below destination pins.
  if self.innlightLoadedOnce then return end
  self.innlightLoadedOnce = true
  pcall(self.UseFrameLevelType, self, "PIN_FRAME_LEVEL_INNLIGHT_SELF")
end

function InnlightSelfPinMixin:OnAcquired(_, px, py)
  pcall(self.OnLoad, self)
  PositionPin(self, px, py)
  -- The friends-list "online" dot carries its own green; never tinted.
  if self.Dot then self.Dot:SetVertexColor(1, 1, 1, 1) end
  RaisePin(self, 1)
end

-- ---------------------------------------------------------------------------------------
-- Shared destination -> pin projection, used by both engines
-- ---------------------------------------------------------------------------------------

ComputeVisiblePins = function(toMapID)
  local mapType = NS.Maps.MapType(toMapID)
  local worldType = Enum and Enum.UIMapType and Enum.UIMapType.World
  local continentType = Enum and Enum.UIMapType and Enum.UIMapType.Continent
  local aggregated = mapType ~= nil and (mapType == worldType or mapType == continentType)
  local out = {}

  if aggregated then
    local perZone = {}
    for _, dest in pairs(NS.Model.destinations) do
      local entry = perZone[dest.mapID]
      if not entry then
        entry = { town = dest.zone, zone = dest.zone, mapID = dest.mapID, level = "zone", isAggregate = true, hosts = {} }
        perZone[dest.mapID] = entry
      end
      for _, h in ipairs(dest.hosts) do
        table.insert(entry.hosts, h)
      end
    end
    for zoneID, entry in pairs(perZone) do
      local cx, cy = NS.Maps.ZoneCenter(zoneID, toMapID)
      if cx and cy then table.insert(out, { dest = entry, x = cx, y = cy }) end
    end
  else
    for _, dest in pairs(NS.Model.destinations) do
      local px, py = NS.Maps.Project(dest.mapID, dest.x, dest.y, toMapID)
      if px and py then table.insert(out, { dest = dest, x = px, y = py }) end
    end
  end

  return out
end

-- ---------------------------------------------------------------------------------------
-- Canvas engine: data provider
-- ---------------------------------------------------------------------------------------

local provider = CreateFromMixins((type(MapCanvasDataProviderMixin) == "table") and MapCanvasDataProviderMixin or {})

function provider:OnAdded(map)
  if type(MapCanvasDataProviderMixin) == "table" and MapCanvasDataProviderMixin.OnAdded then
    pcall(MapCanvasDataProviderMixin.OnAdded, self, map)
  end
end

function provider:OnMapChanged()
  EnsureCanvasSize(self:GetMap())
  if NS.MapView.RefreshReveal then NS.MapView.RefreshReveal(self:GetMap()) end
  self:RefreshAllData()
end

function provider:OnShow()
  local map = self:GetMap()
  EnsureCanvasSize(map)
  if NS.MapView.RefreshReveal then NS.MapView.RefreshReveal(map) end
  local sc = map and map.ScrollContainer
  if sc and type(sc.MarkCanvasDirty) == "function" then pcall(sc.MarkCanvasDirty, sc) end
end

function provider:RemoveAllData()
  local map = self:GetMap()
  if map and map.RemoveAllPinsByTemplate then
    pcall(map.RemoveAllPinsByTemplate, map, "InnlightPinTemplate")
    pcall(map.RemoveAllPinsByTemplate, map, "InnlightSelfPinTemplate")
  end
  wipe(activePins)
end

function provider:RefreshAllData()
  self:RemoveAllData()
  local map = self:GetMap()
  if not map or type(map.GetMapID) ~= "function" then return end
  local toMapID = map:GetMapID()
  if not toMapID then return end

  for _, p in ipairs(ComputeVisiblePins(toMapID)) do
    local okPin, pinOrErr = pcall(map.AcquirePin, map, "InnlightPinTemplate", p.dest, p.x, p.y)
    if okPin and type(pinOrErr) == "table" then
      RaisePin(pinOrErr, 2) -- ApplyFrameLevel may have run after OnAcquired
    elseif not okPin and not NS.MapView.warnedAcquire then
      NS.MapView.warnedAcquire = true
      NS.Print("AcquirePin failed: " .. tostring(pinOrErr))
    end
  end

  if NS.db and NS.db.showSelf then
    NS.MapView.AcquireSelfPin(map, toMapID)
  end
end

--- Projects the player's own position onto `toMapID` and acquires the self pin.
function NS.MapView.AcquireSelfPin(map, toMapID)
  if not C_Map or not C_Map.GetBestMapForUnit or not C_Map.GetPlayerMapPosition then return end
  local okBest, mapID = pcall(C_Map.GetBestMapForUnit, "player")
  if not okBest or not mapID then return end
  local okPos, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
  if not okPos or not pos then return end

  local px, py = NS.Maps.Project(mapID, pos.x, pos.y, toMapID)
  if px and py and map.AcquirePin then
    local ok, pin = pcall(map.AcquirePin, map, "InnlightSelfPinTemplate", true, px, py)
    if ok and type(pin) == "table" then RaisePin(pin, 1) end
  end
end

-- ---------------------------------------------------------------------------------------
-- Fallback engine: hand-drawn map art + pooled pin frames
-- ---------------------------------------------------------------------------------------

FallbackDrawTiles = function(mapID)
  for _, tex in ipairs(fallback.tiles) do tex:Hide() end
  if not fallback.frame or not C_Map or not C_Map.GetMapArtLayers or not C_Map.GetMapArtLayerTextures then return end

  local w, h = fallback.frame:GetWidth(), fallback.frame:GetHeight()
  if not w or w == 0 or not h or h == 0 then return end

  local okLayers, layers = pcall(C_Map.GetMapArtLayers, mapID)
  if not okLayers or not layers or not layers[1] then
    NS.Print("GetMapArtLayers returned nothing for map " .. tostring(mapID))
    return
  end
  local layer = layers[1]
  local tw, th = layer.tileWidth or 256, layer.tileHeight or 256
  local cols = math.max(1, math.ceil((layer.layerWidth or tw) / tw))
  local rows = math.max(1, math.ceil((layer.layerHeight or th) / th))

  local okTex, textures = pcall(C_Map.GetMapArtLayerTextures, mapID, 1)
  if not okTex or not textures then
    NS.Print("GetMapArtLayerTextures failed for map " .. tostring(mapID))
    return
  end

  local tileW, tileH = w / cols, h / rows
  local i = 0
  for row = 0, rows - 1 do
    for col = 0, cols - 1 do
      i = i + 1
      local texInfo = textures[i]
      if texInfo then
        local tex = fallback.tiles[i]
        if not tex then
          tex = fallback.frame:CreateTexture(nil, "BACKGROUND")
          fallback.tiles[i] = tex
        end
        tex:ClearAllPoints()
        tex:SetPoint("TOPLEFT", fallback.frame, "TOPLEFT", col * tileW, -row * tileH)
        tex:SetSize(tileW, tileH)
        local fileRef = texInfo.fileDataID or texInfo.file or texInfo
        tex:SetShown(pcall(tex.SetTexture, tex, fileRef))
      end
    end
  end
end

FallbackAcquirePin = function(index, dest, px, py)
  local pin = fallback.pins[index]
  if not pin then
    local okPin, created = pcall(CreateFrame, "Frame", nil, fallback.frame, "InnlightPinTemplate")
    if not okPin or not created then return nil end
    pin = created
    fallback.pins[index] = pin
  end
  pin:Show()
  if pin.OnAcquired then pcall(pin.OnAcquired, pin, dest, px, py) end
  return pin
end

FallbackHidePinsFrom = function(startIndex)
  for i = startIndex, #fallback.pins do
    fallback.pins[i]:Hide()
  end
end

--- Acquires the self-marker pin in the fallback engine.
function NS.MapView.AcquireSelfFallback()
  if not C_Map or not C_Map.GetBestMapForUnit or not C_Map.GetPlayerMapPosition then return end
  local okBest, mapID = pcall(C_Map.GetBestMapForUnit, "player")
  if not okBest or not mapID then return end
  local okPos, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
  if not okPos or not pos then return end
  local px, py = NS.Maps.Project(mapID, pos.x, pos.y, fallback.mapID)
  if not px or not py then return end

  if not fallback.selfPin then
    local okPin, created = pcall(CreateFrame, "Frame", nil, fallback.frame, "InnlightSelfPinTemplate")
    if not okPin or not created then return end
    fallback.selfPin = created
  end
  fallback.selfPin:Show()
  if fallback.selfPin.OnAcquired then pcall(fallback.selfPin.OnAcquired, fallback.selfPin, true, px, py) end
end

FallbackRefresh = function()
  if not fallback.frame or not fallback.mapID then return end
  FallbackDrawTiles(fallback.mapID)

  local pins = ComputeVisiblePins(fallback.mapID)
  for i, p in ipairs(pins) do
    FallbackAcquirePin(i, p.dest, p.x, p.y)
  end
  FallbackHidePinsFrom(#pins + 1)

  if NS.db and NS.db.showSelf then
    NS.MapView.AcquireSelfFallback()
  end
end

FallbackOnMapClick = function(_, button)
  if not fallback.mapID then return end
  if button == "RightButton" then
    NS.MapView:NavigateUp()
    return
  end
  if button ~= "LeftButton" or not C_Map or not C_Map.GetMapInfoAtPosition then return end

  local cx, cy = GetCursorPosition()
  local scale = fallback.frame:GetEffectiveScale()
  local left, top = fallback.frame:GetLeft(), fallback.frame:GetTop()
  local w, h = fallback.frame:GetWidth(), fallback.frame:GetHeight()
  if not left or not top or not scale or scale == 0 or not w or w == 0 or not h or h == 0 then return end

  local nx = (cx / scale - left) / w
  local ny = (top - cy / scale) / h

  local ok, info = pcall(C_Map.GetMapInfoAtPosition, fallback.mapID, nx, ny)
  if ok and info and info.mapID then
    NS.MapView.ShowFallback(info.mapID)
  end
end

--- Shows `mapID` (or the current/world map) in the fallback engine.
function NS.MapView.ShowFallback(mapID)
  fallback.mapID = mapID or fallback.mapID or NS.Maps.WorldMapID()
  FallbackRefresh()
end

--- Builds the fallback engine's root frame.
function NS.MapView.CreateFallback(parent)
  local frame = CreateFrame("Frame", "InnlightMapFallback", parent)
  frame:SetAllPoints(parent)
  frame:EnableMouse(true)
  frame:SetScript("OnMouseUp", FallbackOnMapClick)
  fallback.frame = frame
  NS.MapView.ShowFallback(NS.Maps.WorldMapID())
  return frame
end

-- ---------------------------------------------------------------------------------------
-- Reveal layer: every zone drawn as discovered
-- ---------------------------------------------------------------------------------------
-- Blizzard's base art is the undiscovered look; discovered areas are separate overlay
-- pieces. The game only hands us the pieces this character explored
-- (C_MapExplorationInfo), so the rest come from Data/Reveal.lua (OpenMap, MIT), keyed by
-- the map's art id. Tiling follows Blizzard's MapExplorationPinMixin: 256px tiles, each
-- file padded to a power of two, row-major.
local reveal = { frame = nil, textures = {}, used = 0 }

local function RevealTexture()
  reveal.used = reveal.used + 1
  local tex = reveal.textures[reveal.used]
  if not tex then
    tex = reveal.frame:CreateTexture(nil, "ARTWORK", nil, -1)
    reveal.textures[reveal.used] = tex
  end
  return tex
end

local function PlaceRevealTiles(files, offsetX, offsetY, width, height)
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
        tex:SetPoint("TOPLEFT", reveal.frame, "TOPLEFT", offsetX + 256 * (k - 1), -(offsetY + 256 * (j - 1)))
        local ok = pcall(tex.SetTexture, tex, id, nil, nil, "TRILINEAR")
        if not ok then pcall(tex.SetTexture, tex, id) end
        tex:Show()
      end
    end
  end
end

local function RefreshReveal(canvas)
  if not reveal.frame or not canvas or not canvas.mapID then return end
  for i = 1, reveal.used do reveal.textures[i]:Hide() end
  reveal.used = 0

  local mapID = canvas.mapID
  local seen = {}
  if C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures then
    local ok, explored = pcall(C_MapExplorationInfo.GetExploredMapTextures, mapID)
    for _, info in ipairs((ok and explored) or {}) do
      local key = info.textureWidth .. ":" .. info.textureHeight .. ":" .. info.offsetX .. ":" .. info.offsetY
      seen[key] = true
      if not info.isShownByMouseOver then
        PlaceRevealTiles(info.fileDataIDs or {}, info.offsetX, info.offsetY, info.textureWidth, info.textureHeight)
      end
    end
  end

  local artID = C_Map and C_Map.GetMapArtID and select(2, pcall(C_Map.GetMapArtID, mapID))
  local table_ = NS.MapReveal and artID and NS.MapReveal[artID]
  for key, ids in pairs(table_ or {}) do
    if not seen[key] then
      local w, h, x, y = strsplit(":", key)
      PlaceRevealTiles({ strsplit(",", ids) }, tonumber(x), tonumber(y), tonumber(w), tonumber(h))
    end
  end
  NS.MapView.revealCount = reveal.used
end

-- ---------------------------------------------------------------------------------------
-- Hover highlight + zone label, like the world map
-- ---------------------------------------------------------------------------------------
local hover = { frame = nil, texture = nil, label = nil, lastKey = nil, elapsed = 0 }

local function HideHover()
  if hover.texture then hover.texture:Hide() end
  if hover.label then hover.label:SetText("") end
  hover.lastKey = nil
end

local function UpdateHover(canvas)
  local sc = canvas.ScrollContainer
  local child = sc and sc.Child
  if not child or not C_Map or not C_Map.GetMapHighlightInfoAtPosition then return end
  if not canvas:IsVisible() or not sc:IsMouseOver() then HideHover() return end
  if type(sc.GetNormalizedCursorPosition) ~= "function" then return end
  local okPos, nx, ny = pcall(sc.GetNormalizedCursorPosition, sc)
  if not okPos or not nx or not ny or nx < 0 or nx > 1 or ny < 0 or ny > 1 then HideHover() return end

  local mapID = canvas.mapID
  local ok, fid, atlas, tx, ty, w, h, left, top = pcall(C_Map.GetMapHighlightInfoAtPosition, mapID, nx, ny)
  if not ok or not ((fid and fid > 0) or atlas) or not w or w <= 0 or not h or h <= 0 then
    HideHover()
    return
  end

  local key = tostring(fid) .. ":" .. tostring(atlas) .. ":" .. tostring(left) .. ":" .. tostring(top)
  if key ~= hover.lastKey then
    hover.lastKey = key
    local tex = hover.texture
    if atlas then
      pcall(tex.SetAtlas, tex, atlas, false, "TRILINEAR")
    else
      if not pcall(tex.SetTexture, tex, fid, nil, nil, "TRILINEAR") then pcall(tex.SetTexture, tex, fid) end
      tex:SetTexCoord(0, tx, 0, ty)
    end
    local cw, ch = child:GetWidth(), child:GetHeight()
    tex:ClearAllPoints()
    tex:SetSize(w * cw, h * ch)
    tex:SetPoint("TOPLEFT", child, "TOPLEFT", left * cw, -top * ch)
    tex:Show()

    if hover.label and C_Map.GetMapInfoAtPosition then
      local okInfo, info = pcall(C_Map.GetMapInfoAtPosition, mapID, nx, ny)
      hover.label:SetText((okInfo and info and info.name) or "")
    end
  end
end

local function CreateOverlays(canvas, area)
  local sc = canvas.ScrollContainer
  local child = sc and sc.Child
  if not child then return end

  reveal.frame = CreateFrame("Frame", nil, child)
  reveal.frame:SetAllPoints(child)
  reveal.frame:SetFrameLevel(child:GetFrameLevel() + 1)

  hover.frame = CreateFrame("Frame", nil, child)
  hover.frame:SetAllPoints(child)
  hover.frame:SetFrameLevel(child:GetFrameLevel() + 2)
  hover.texture = hover.frame:CreateTexture(nil, "ARTWORK")
  pcall(hover.texture.SetBlendMode, hover.texture, "ADD")
  hover.texture:SetAlpha(0.45)
  hover.texture:Hide()

  -- Zone name under the cursor, in the window's own space (not scaled with the map).
  hover.label = NS.Style.Text(area, 13, NS.Theme.text)
  hover.label:SetPoint("TOPLEFT", area, "TOPLEFT", 12, -10)
  hover.label:SetShadowColor(0, 0, 0, 0.8)
  hover.label:SetShadowOffset(1, -1)

  local ticker = CreateFrame("Frame", nil, area)
  ticker:SetScript("OnUpdate", function(_, dt)
    hover.elapsed = hover.elapsed + (dt or 0)
    if hover.elapsed < 0.05 then return end
    hover.elapsed = 0
    UpdateHover(canvas)
  end)
end

-- ---------------------------------------------------------------------------------------
-- Canvas bootstrap
-- ---------------------------------------------------------------------------------------

-- MapCanvasFrameTemplate (and its ScrollContainer) ship without OnLoad/OnShow/OnHide
-- scripts: Blizzard's own subclasses (WorldMapFrame, FlightMapFrame, BattlefieldMapFrame)
-- call MapCanvasMixin.OnLoad themselves and wire the handlers in their XML. We do the same
-- at runtime, only for handlers that are not already set.
local CANVAS_HANDLERS = { "OnShow", "OnHide", "OnEvent", "OnUpdate", "OnSizeChanged" }
local SCROLL_HANDLERS = { "OnShow", "OnHide", "OnEvent", "OnUpdate", "OnSizeChanged",
                          "OnMouseDown", "OnMouseUp", "OnMouseWheel" }

local function WireHandlers(frame, names)
  local wired = {}
  for _, name in ipairs(names) do
    if type(frame[name]) == "function" then
      local okGet, existing = pcall(frame.GetScript, frame, name)
      if okGet and not existing then
        local okSet = pcall(frame.SetScript, frame, name, frame[name])
        if okSet then table.insert(wired, name) end
      end
    end
  end
  return wired
end

-- The template carries no ScrollContainer either; WorldMapFrame declares it in its own XML
-- as a ScrollFrame inheriting MapCanvasScrollControllerTemplate with a `Child` scroll
-- child. Build the same thing, from the template when it exists, by hand otherwise.
local function EnsureScrollContainer(canvas, notes)
  if canvas.ScrollContainer then return true end

  local sc
  local okTemplate, created = pcall(CreateFrame, "ScrollFrame", nil, canvas, "MapCanvasScrollControllerTemplate")
  if okTemplate and created and created.Child then
    sc = created
    table.insert(notes, "ScrollContainer from template")
  else
    if type(Mixin) ~= "function" or type(MapCanvasScrollControllerMixin) ~= "table" then
      table.insert(notes, "no scroll controller template or mixin")
      return false
    end
    sc = CreateFrame("ScrollFrame", nil, canvas)
    Mixin(sc, MapCanvasScrollControllerMixin)
    local child = CreateFrame("Frame", nil, sc)
    child:SetSize(1, 1)
    sc:SetScrollChild(child)
    sc.Child = child
    child.TiledBackground = child:CreateTexture(nil, "BACKGROUND")
    child.TiledBackground:SetAllPoints(child)
    child.TiledBackground:SetTexture("Interface\\Buttons\\WHITE8x8")
    child.TiledBackground:SetVertexColor(NS.Theme.bg[1], NS.Theme.bg[2], NS.Theme.bg[3], 1)
    pcall(sc.SetClipsChildren, sc, true)
    table.insert(notes, "ScrollContainer built by hand")
  end

  sc:SetAllPoints(canvas)
  pcall(sc.EnableMouse, sc, true)
  pcall(sc.EnableMouseWheel, sc, true)
  canvas.ScrollContainer = sc
  return true
end

local function BootstrapCanvas(canvas)
  local notes = {}

  if not EnsureScrollContainer(canvas, notes) then
    error("cannot build a ScrollContainer: " .. table.concat(notes, "; "))
  end

  -- MapCanvasMixin:OnLoad ends by toggling self.BorderFrame.CloseButton (the WorldMapFrame
  -- chrome). A hidden stub keeps OnLoad from aborting there.
  if not canvas.BorderFrame then
    local border = CreateFrame("Frame", nil, canvas)
    border:Hide()
    border.CloseButton = CreateFrame("Button", nil, border)
    canvas.BorderFrame = border
    table.insert(notes, "BorderFrame stub")
  end

  if type(canvas.dataProviders) ~= "table" and type(canvas.OnLoad) == "function" then
    local ok, err = pcall(canvas.OnLoad, canvas)
    table.insert(notes, ok and "canvas OnLoad called" or ("canvas OnLoad failed: " .. tostring(err)))
  end
  local wired = WireHandlers(canvas, CANVAS_HANDLERS)
  if #wired > 0 then table.insert(notes, "canvas wired " .. table.concat(wired, ",")) end

  local sc = canvas.ScrollContainer
  if sc then
    if type(sc.OnLoad) == "function" and sc.zoomLevels == nil and sc.targetScrollX == nil then
      local ok, err = pcall(sc.OnLoad, sc)
      table.insert(notes, ok and "scroll OnLoad called" or ("scroll OnLoad failed: " .. tostring(err)))
    end
    local scWired = WireHandlers(sc, SCROLL_HANDLERS)
    if #scWired > 0 then table.insert(notes, "scroll wired " .. table.concat(scWired, ",")) end
  end

  if type(canvas.dataProviders) ~= "table" then
    error("canvas OnLoad did not initialise (" .. table.concat(notes, "; ") .. ")")
  end

  if #notes > 0 then NS.Debug("map canvas bootstrap: " .. table.concat(notes, "; ")) end
end

--- The scroll child must be as large as the map art layer (in canvas units) or nothing
--- is visible. Blizzard sizes it somewhere in its own refresh; this guarantees it.
EnsureCanvasSize = function(canvas)
  local sc = canvas and canvas.ScrollContainer
  local child = sc and sc.Child
  if not child or not C_Map or not C_Map.GetMapArtLayers then return end
  local mapID = canvas.mapID
  if not mapID then return end
  local ok, layers = pcall(C_Map.GetMapArtLayers, mapID)
  local layer = ok and layers and layers[1]
  if not layer then return end
  local w, h = layer.layerWidth or 0, layer.layerHeight or 0
  if w > 0 and h > 0 and (child:GetWidth() or 0) < 2 then
    child:SetSize(w, h)
    NS.MapView.sizedChild = (NS.MapView.sizedChild or 0) + 1
  end
end

-- First object of a Blizzard pool (EnumerateActive iterates pairs(activeObjects)).
local function FirstActive(pool)
  if not pool or not pool.EnumerateActive then return nil end
  local okIter, iter, state, init = pcall(pool.EnumerateActive, pool)
  if not okIter or type(iter) ~= "function" then return nil end
  local okFirst, first = pcall(iter, state, init)
  return okFirst and first or nil
end

local function Dims(f)
  if not f then return "nil" end
  return string.format("%sx%s shown=%s scale=%s",
    tostring(math.floor((f:GetWidth() or -1) + 0.5)), tostring(math.floor((f:GetHeight() or -1) + 0.5)),
    tostring(f:IsShown()), tostring(f:GetScale()))
end

--- Prints the canvas internals that decide whether anything is visible (/inn mapdebug).
function NS.MapView.Debug()
  local c = NS.MapView.canvas
  NS.Print("engine " .. tostring(NS.MapView.engine))
  if not c then return end
  local sc = c.ScrollContainer
  local child = sc and sc.Child
  NS.Print("canvas " .. Dims(c) .. " map=" .. tostring(c.mapID) .. " dirty=" .. tostring(c.areDetailLayersDirty)
    .. " onShow=" .. tostring(c:GetScript("OnShow") ~= nil) .. " providers=" .. tostring(c.dataProviders and "yes" or "nil"))
  local okScale, canvasScale = pcall(function() return sc:GetCanvasScale() end)
  NS.Print("scroll " .. Dims(sc) .. " zoomLevels=" .. tostring(sc and sc.zoomLevels and #sc.zoomLevels)
    .. " canvasScale=" .. tostring(okScale and canvasScale or "err") .. " mapID=" .. tostring(sc and sc.mapID))
  local okH, hs = pcall(function() return sc:GetHorizontalScroll() end)
  local okV, vs = pcall(function() return sc:GetVerticalScroll() end)
  NS.Print("child " .. Dims(child) .. " hscroll=" .. tostring(okH and hs) .. " vscroll=" .. tostring(okV and vs)
    .. " sizedByUs=" .. tostring(NS.MapView.sizedChild or 0))
  NS.Print("strata/level: area " .. tostring(c:GetParent() and c:GetParent():GetFrameStrata()) .. "/"
    .. tostring(c:GetParent() and c:GetParent():GetFrameLevel())
    .. " canvas " .. tostring(c:GetFrameStrata()) .. "/" .. tostring(c:GetFrameLevel())
    .. " scroll " .. tostring(sc and sc:GetFrameStrata()) .. "/" .. tostring(sc and sc:GetFrameLevel())
    .. " child " .. tostring(child and child:GetFrameStrata()) .. "/" .. tostring(child and child:GetFrameLevel())
    .. " alpha c/sc/ch " .. tostring(c:GetAlpha()) .. "/" .. tostring(sc and sc:GetAlpha()) .. "/" .. tostring(child and child:GetAlpha()))
  local pool = c.detailLayerPool
  local okActive, active = pcall(function() return pool:GetNumActive() end)
  NS.Print("detail layers active: " .. tostring(okActive and active or "err"))
  if okActive and pool and pool.EnumerateActive then
    for layer in pool:EnumerateActive() do
      local okTiles, tiles = pcall(function() return layer.detailTilePool:GetNumActive() end)
      local first = okTiles and FirstActive(layer.detailTilePool) or nil
      local firstInfo = "none"
      if first then
        local okId, id = pcall(function() return first:GetTextureFileID() end)
        local p1, p2, p3, p4, p5 = first:GetPoint(1)
        firstInfo = string.format("file=%s %sx%s at %s,%s shown=%s alpha=%s", tostring(okId and id),
          tostring(first:GetWidth()), tostring(first:GetHeight()), tostring(p4), tostring(p5),
          tostring(first:IsShown()), tostring(first:GetAlpha()))
        if not p1 then firstInfo = firstInfo .. " (no anchor)" end
        if p2 and p3 then firstInfo = firstInfo .. " rel=" .. tostring(p3) end
      end
      NS.Print("  layer " .. Dims(layer) .. " level=" .. tostring(layer:GetFrameLevel())
        .. " strata=" .. tostring(layer:GetFrameStrata()) .. " alpha=" .. tostring(layer:GetAlpha())
        .. " tiles=" .. tostring(okTiles and tiles or "err") .. " waiting=" .. tostring(layer.isWaitingForLoad)
        .. " onUpdate=" .. tostring(layer:GetScript("OnUpdate") ~= nil))
      NS.Print("  first tile " .. firstInfo)
    end
  end
  local pins = 0
  if type(c.pinPools) == "table" then
    for _, p in pairs(c.pinPools) do
      local okN, n = pcall(function() return p:GetNumActive() end)
      pins = pins + ((okN and n) or 0)
    end
  end
  NS.Print("pins active: " .. pins .. "   reveal tiles: " .. tostring(NS.MapView.revealCount or 0))
  if type(c.pinPools) == "table" then
    for template, p in pairs(c.pinPools) do
      local pin = FirstActive(p)
      if pin then
        NS.Print("  pin " .. tostring(template) .. " " .. Dims(pin) .. " level=" .. tostring(pin:GetFrameLevel())
          .. " alpha=" .. tostring(pin:GetAlpha()) .. " pos=" .. tostring(pin.normalizedX) .. "," .. tostring(pin.normalizedY))
      end
    end
  end
  if C_Map and C_Map.GetMapArtLayers and c.mapID then
    local ok, layers = pcall(C_Map.GetMapArtLayers, c.mapID)
    local l = ok and layers and layers[1]
    if l then
      NS.Print("art layer1 " .. tostring(l.layerWidth) .. "x" .. tostring(l.layerHeight) .. " tiles "
        .. tostring(l.tileWidth) .. "x" .. tostring(l.tileHeight) .. " minScale=" .. tostring(l.minScale)
        .. " maxScale=" .. tostring(l.maxScale) .. " steps=" .. tostring(l.additionalZoomSteps))
    else
      NS.Print("art layer1: none for map " .. tostring(c.mapID))
    end
  end
end

-- ---------------------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------------------

--- Builds the map view (canvas engine, or the fallback if the template is unavailable).
function NS.MapView.Create(parent)
  local okCanvas, result = pcall(function()
    -- MapCanvasFrameTemplate is only the mixin plus script hooks, and its OnLoad errors
    -- before we can attach a ScrollContainer. Build the same frame from the mixin directly
    -- (clean, no error), falling back to the template if the mixin is somehow absent.
    local canvas
    if type(MapCanvasMixin) == "table" and type(Mixin) == "function" then
      canvas = CreateFrame("Frame", "InnlightMapCanvas", parent)
      Mixin(canvas, MapCanvasMixin)
    else
      canvas = CreateFrame("Frame", "InnlightMapCanvas", parent, "MapCanvasFrameTemplate")
    end
    if type(canvas.SetMapID) ~= "function" then
      error("map canvas has no SetMapID")
    end
    canvas:SetAllPoints(parent)
    BootstrapCanvas(canvas)
    canvas:Show() -- the template is created hidden, like WorldMapFrame

    -- The template may carry its own strata; a child with an explicit strata ignores its
    -- parent's and can render underneath our window fill. Align the whole tree.
    local strata = parent:GetFrameStrata()
    pcall(canvas.SetFrameStrata, canvas, strata)
    pcall(canvas.SetFrameLevel, canvas, parent:GetFrameLevel() + 1)
    local sc = canvas.ScrollContainer
    if sc then
      pcall(sc.SetFrameStrata, sc, strata)
      pcall(sc.SetFrameLevel, sc, canvas:GetFrameLevel() + 1)
      if sc.Child then
        pcall(sc.Child.SetFrameStrata, sc.Child, strata)
        pcall(sc.Child.SetFrameLevel, sc.Child, sc:GetFrameLevel() + 1)
      end
    end
    -- The window is hidden at creation; tell the canvas when its real size arrives.
    parent:SetScript("OnSizeChanged", function()
      local scroll = canvas.ScrollContainer
      if scroll and type(scroll.CreateZoomLevels) == "function" then pcall(scroll.CreateZoomLevels, scroll) end
      if type(canvas.OnCanvasSizeChanged) == "function" then pcall(canvas.OnCanvasSizeChanged, canvas) end
    end)
    parent:HookScript("OnShow", function()
      -- First real layout happens on show: rebuild zoom levels for the true size.
      local scroll = canvas.ScrollContainer
      if scroll and type(scroll.CreateZoomLevels) == "function" then pcall(scroll.CreateZoomLevels, scroll) end
      if type(canvas.ResetZoom) == "function" then pcall(canvas.ResetZoom, canvas) end
      EnsureCanvasSize(canvas)
      if NS.db and NS.db.debug and not NS.MapView.debugPrinted and C_Timer and C_Timer.After then
        NS.MapView.debugPrinted = true
        C_Timer.After(0.5, NS.MapView.Debug)
      end
    end)

    -- Classic map model: click drills into the map under the cursor, right-click goes up,
    -- every map fits the view. No wheel zoom, no zoom-in on click, nothing to pan.
    pcall(canvas.SetShouldZoomInOnClick, canvas, false)
    pcall(canvas.SetShouldNavigateOnClick, canvas, true)
    pcall(canvas.SetShouldPanOnClick, canvas, false)
    pcall(canvas.SetShouldZoomInstantly, canvas, true)
    pcall(canvas.SetMouseWheelZoomMode, canvas, MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_NONE or 1)
    do
      local scroll = canvas.ScrollContainer
      if scroll then
        pcall(scroll.SetScript, scroll, "OnMouseWheel", nil)
        pcall(scroll.EnableMouseWheel, scroll, false)
      end
    end

    if type(canvas.GetPinFrameLevelsManager) == "function" then
      local okLevels, manager = pcall(canvas.GetPinFrameLevelsManager, canvas)
      if okLevels and manager and manager.AddFrameLevel then
        pcall(manager.AddFrameLevel, manager, "PIN_FRAME_LEVEL_INNLIGHT_SELF", 1)
        pcall(manager.AddFrameLevel, manager, "PIN_FRAME_LEVEL_INNLIGHT", 20)
      end
    end

    CreateOverlays(canvas, parent)
    NS.MapView.RefreshReveal = RefreshReveal

    canvas:AddDataProvider(provider)
    canvas:SetMapID(NS.Maps.WorldMapID())
    EnsureCanvasSize(canvas)
    RefreshReveal(canvas)
    return canvas
  end)

  if okCanvas and result then
    NS.MapView.canvas = result
    NS.MapView.root = result
    NS.MapView.engine = "canvas"
  else
    NS.Print("MapCanvasFrameTemplate path failed (" .. tostring(result) .. "); using the fallback canvas")
    NS.MapView.root = NS.MapView.CreateFallback(parent)
    NS.MapView.engine = "fallback"
  end

  NS.Events:Register("DESTINATIONS_CHANGED", NS.MapView, function() NS.MapView:Refresh() end)
  NS.Events:Register("SELECT_DESTINATION", NS.MapView, function(key)
    selectedKey = key
    for k, pin in pairs(activePins) do
      ApplyGlow(pin, k == key)
    end
  end)

  return NS.MapView.root
end

function NS.MapView:Refresh()
  if NS.MapView.engine == "canvas" then
    pcall(provider.RefreshAllData, provider)
  else
    FallbackRefresh()
  end
end

--- Opens the destination's zone map (fit to view); the selected pin gets the glow.
function NS.MapView:ShowDestination(dest)
  if not dest then return end
  if NS.MapView.engine == "canvas" and NS.MapView.canvas then
    pcall(NS.MapView.canvas.SetMapID, NS.MapView.canvas, dest.mapID)
  else
    NS.MapView.ShowFallback(dest.mapID)
  end
end

function NS.MapView:ShowWorld()
  local world = NS.Maps.WorldMapID()
  if NS.MapView.engine == "canvas" and NS.MapView.canvas then
    pcall(NS.MapView.canvas.SetMapID, NS.MapView.canvas, world)
  else
    NS.MapView.ShowFallback(world)
  end
end

function NS.MapView:NavigateUp()
  if NS.MapView.engine == "canvas" and NS.MapView.canvas and type(NS.MapView.canvas.NavigateToParentMap) == "function" then
    pcall(NS.MapView.canvas.NavigateToParentMap, NS.MapView.canvas)
    return
  end

  if not fallback.mapID or not C_Map or not C_Map.GetMapInfo then return end
  local ok, info = pcall(C_Map.GetMapInfo, fallback.mapID)
  if ok and info and info.parentMapID and info.parentMapID ~= 0 then
    NS.MapView.ShowFallback(info.parentMapID)
  end
end

function NS.MapView:CenterOnPlayer()
  if not C_Map or not C_Map.GetBestMapForUnit or not C_Map.GetPlayerMapPosition then return end
  local okBest, mapID = pcall(C_Map.GetBestMapForUnit, "player")
  if not okBest or not mapID then return end
  local okPos, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
  if not okPos or not pos then return end

  if NS.MapView.engine == "canvas" and NS.MapView.canvas then
    pcall(NS.MapView.canvas.SetMapID, NS.MapView.canvas, mapID)
    local container = NS.MapView.canvas.ScrollContainer
    if container and type(container.SetPanTarget) == "function" then
      pcall(container.SetPanTarget, container, pos.x, pos.y)
    end
  else
    NS.MapView.ShowFallback(mapID)
  end
end
