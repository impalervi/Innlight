local ADDON, NS = ...
local BS2 = string.char(92, 92)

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
-- Set when the pins are out of date because the map was not visible (window closed, or the
-- compact layout); the next show redraws them.
local pinsDirty = false
-- A zone asked for while the map was not visible: opened when it shows again.
local pendingMapID = nil
local fallback = { tiles = {}, pins = {}, selfPin = nil, frame = nil, mapID = nil }

-- Forward declarations so the fallback-engine helpers below can call each other
-- regardless of definition order.
local ComputeVisiblePins, FallbackDrawTiles, FallbackAcquirePin, FallbackHidePinsFrom,
      FallbackRefresh, FallbackOnMapClick, EnsureCanvasSize

local GLOW_SELECTED, GLOW_HOVER = 0.45, 0.2

local function ApplyGlow(pin, on)
  if pin and pin.Glow then pin.Glow:SetAlpha(on and GLOW_SELECTED or 0) end
end

-- Who is at a destination: players listed on the Liminal Network (every host that did not
-- come from a /who, as NS.Model.SourceSummary counts them) and players only seen by a scan.
-- An aggregate pin holds every host of its zone, so its counts are the zone's sums.
local function HostCounts(dest)
  local net, scan = 0, 0
  local hosts = type(dest) == "table" and type(dest.hosts) == "table" and dest.hosts or {}
  for _, h in ipairs(hosts) do
    if type(h) == "table" and h.source == "scan" then scan = scan + 1 else net = net + 1 end
  end
  return net, scan
end

-- True when the latest search of `dest`'s place saw more players than it kept (the server's
-- /who cap, or the NS.SCAN_MAX cut): its scanned count is then a floor ("20+ scanned"). An
-- aggregate pin carries the answer for its zone (ComputeVisiblePins).
local function ScanCapped(dest)
  if type(dest) ~= "table" then return false end
  if dest.isAggregate then return dest.capped == true end
  if not dest.mapID or not NS.Model or type(NS.Model.ScanInfo) ~= "function" then return false end
  local W = NS.Widgets
  local town = W and type(W.SearchTown) == "function" and W.SearchTown(dest) or nil
  local ok, at, count, capped, found = pcall(NS.Model.ScanInfo, dest.mapID, town)
  if not ok or not at then return false end
  return capped == true or (tonumber(found) or 0) > (tonumber(count) or 0)
end

-- The disc of a place where only scanned players are known: lit (the white disc tinted to
-- this) with a small "people" glyph, the first of these atlases the client has (validated
-- by W.ApplyIconSpec through C_Texture.GetAtlasInfo); none resolving leaves the lit disc bare.
local LIT_DISC = { 0.30, 0.32, 0.38 }
local PEOPLE_GLYPH = {
  { own = NS.Widgets and NS.Widgets.PIN_LANTERN or ("Interface" .. BS2 .. "AddOns" .. BS2 .. "Innlight" .. BS2 .. "Media" .. BS2 .. "pin-lantern") },
  { atlas = "socialqueuing-icon-group" },
  { atlas = "groupfinder-icon-friend" },
  { atlas = "UI-HUD-UnitFrame-Player-Group-FriendOnlineIcon" },
}

-- The map shown right now, in either engine.
local function CurrentMapID()
  local canvas = NS.MapView.canvas
  if NS.MapView.engine == "canvas" and canvas then
    if type(canvas.GetMapID) == "function" then
      local ok, id = pcall(canvas.GetMapID, canvas)
      if ok and id then return id end
    end
    return canvas.mapID
  end
  return fallback.mapID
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
  if self.Lit then
    W.SetSmoothTexture(self.Lit, W.CIRCLE)
    self.Lit:SetVertexColor(LIT_DISC[1], LIT_DISC[2], LIT_DISC[3], 1)
  end
  if self.Glyph then
    local how = W.ApplyIconSpec(self.Glyph, PEOPLE_GLYPH)
    self.hasGlyph = how ~= nil
    self.glyphIsOwn = type(how) == "string" and how:sub(1, 4) == "own "
    if self.glyphIsOwn then self.Glyph:SetSize(16, 16) end
    self.Glyph:Hide()
  end
end

--- Every pin is the same minimap-button circle. Its disc says who is there:
---  * anyone known there (network or scanned): a lit disc with a small "people" glyph, never
---    a number (scan counts are only a floor; exact counts live in the tooltip); the small
---    green dot on the ring's top-right says some of them are on the network;
---  * nobody known yet (the preview of a searched town): the bare disc;
---  * a suggestion pin (dest.suggestion: a place with nobody there yet): a gold "?" at alpha
---    0.8, never the green dot.
--- Aggregate pins follow the same rules with the sums of their zone.
function InnlightPinMixin:SetArt(dest)
  local suggestion = type(dest) == "table" and dest.suggestion == true
  local net, scan = 0, 0
  if not suggestion then net, scan = HostCounts(dest) end
  -- Never a number on the disc: any place with players is lit and carries the people glyph;
  -- the green dot says some of them are on the network; counts live in the tooltip.
  local lit = (net + scan) > 0
  -- A place with players shows the lantern emblem as the whole disc: full colour when
  -- someone there is on the network, grey when only scanned players are known. The
  -- ring/disc/"?" look is kept for places with nobody known yet.
  local W = NS.Widgets
  local emblem = lit and self.Emblem and W and W.PIN_NET and W.PIN_SCAN
  if emblem and not W.SetSmoothTexture(self.Emblem, net > 0 and W.PIN_NET or W.PIN_SCAN) then
    emblem = false -- art failed to load: fall back to the ring/disc look below
  end
  if self.Emblem then self.Emblem:SetShown(emblem and true or false) end
  if self.Backing then self.Backing:SetShown(not emblem) end
  if self.Ring then self.Ring:SetShown(not emblem) end
  if self.Network then self.Network:SetShown(net > 0 and not emblem) end
  if self.Lit then self.Lit:SetShown(lit and not emblem) end
  if self.Glyph then
    self.Glyph:SetShown(lit and not emblem and self.hasGlyph == true)
    -- Our lantern glyph is white art: tint it ice blue when someone there is on the network,
    -- light grey when only scanned players are known. Atlas glyphs keep their own colours.
    if self.glyphIsOwn then
      if net > 0 then
        self.Glyph:SetVertexColor(NS.Theme.accent[1], NS.Theme.accent[2], NS.Theme.accent[3], 1)
      else
        self.Glyph:SetVertexColor(0.86, 0.87, 0.9, 1)
      end
    end
  end
  local label = self.Label
  if not label then return end
  if suggestion then
    pcall(label.SetFontObject, label, "GameFontNormal")
    label:SetText("?")
    label:SetAlpha(0.8)
    label:Show()
    return
  end
  label:SetAlpha(1) -- pins are pooled: undo a previous suggestion's dimming
  local zone = dest and (dest.level == "zone" or dest.isAggregate)
  pcall(label.SetFontObject, label, zone and "GameFontNormal" or "GameFontHighlight")
  label:SetText("")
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
  local dim, text = NS.Theme.dim, NS.Theme.text
  if self.dest.suggestion then
    local town, zone = self.dest.town, self.dest.zone
    local title = town or zone or "?"
    if town and zone and zone ~= town then title = town .. " · " .. zone end
    GameTooltip:SetText(title, 1, 1, 1)
    GameTooltip:AddLine("Click to search for players here", dim[1], dim[2], dim[3])
    GameTooltip:Show()
    return
  end
  GameTooltip:SetText(self.dest.town or self.dest.zone or "?", 1, 1, 1)
  -- A zone-wide pin is named after its zone: say where it stands instead of repeating it.
  if self.dest.level == "zone" and not self.dest.isAggregate then
    GameTooltip:AddLine("Exact spot unknown", dim[1], dim[2], dim[3])
  elseif self.dest.zone and self.dest.zone ~= self.dest.town then
    GameTooltip:AddLine(self.dest.zone, dim[1], dim[2], dim[3])
  end
  local hosts = self.dest.hosts or {}
  local listed, scanned = HostCounts(self.dest)
  local parts = {}
  if listed > 0 then parts[#parts + 1] = listed .. " online" end
  if scanned > 0 then
    parts[#parts + 1] = scanned .. (ScanCapped(self.dest) and "+" or "") .. " scanned"
  end
  GameTooltip:AddLine(#parts > 0 and table.concat(parts, " · ") or "Nobody listed", text[1], text[2], text[3])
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

--- An aggregate pin (world / continent map) opens its zone. Any other pin selects its
--- destination; on its own zone map (nothing left to zoom into) the same click also
--- searches the place, like a pick from the search box: UI/ListView.lua handles
--- SEARCH_REQUESTED synchronously, so the /who still runs inside this hardware event.
--- A suggestion pin searches its town straight away (a capital by its zone), on any map.
function InnlightPinMixin:OnClick(button)
  local dest = self.dest
  if button ~= "LeftButton" or not dest then return end
  if dest.suggestion then
    local town = dest.town
    if dest.city then town = nil end
    NS.Events:Fire("SEARCH_REQUESTED", dest.zoneID, town)
    return
  end
  if dest.isAggregate then
    -- A capital's disc on the world/continent map searches the city straight away, like the
    -- "?" discs do: drilling into a city map is never what the player wants there.
    local primary = NS.Model and NS.Model.PrimaryTown and NS.Model.PrimaryTown(dest.mapID)
    if primary and primary.city then
      NS.Events:Fire("SEARCH_REQUESTED", dest.mapID, nil)
      return
    end
    if NS.MapView.engine == "canvas" and NS.MapView.canvas and type(NS.MapView.canvas.SetMapID) == "function" then
      pcall(NS.MapView.canvas.SetMapID, NS.MapView.canvas, dest.mapID)
    elseif NS.MapView.engine == "fallback" then
      NS.MapView.ShowFallback(dest.mapID)
    end
    return
  end
  if dest.mapID ~= nil and dest.mapID == CurrentMapID() then
    -- The search goes out first, before anything else reacts to the click; the pick then
    -- opens the place itself (its first search step).
    NS.Events:Fire("SEARCH_REQUESTED", dest.mapID,
      (dest.level == "town" and not dest.city) and dest.town or nil, dest.key)
    return
  end
  NS.Events:Fire("SELECT_DESTINATION", dest.key)
end

-- The self pin answers hover only: clicks fall through to the map (and it sits below the
-- destination pins), so it never takes a click meant for them.
local function SelfPinMouse(pin)
  local okMotion = pcall(pin.SetMouseMotionEnabled, pin, true)
  local okClick = pcall(pin.SetMouseClickEnabled, pin, false)
  if not (okMotion and okClick) then pcall(pin.EnableMouse, pin, true) end
end

function InnlightSelfPinMixin:OnLoad()
  -- constant-size dot with a hover tooltip; sits below destination pins.
  if self.innlightLoadedOnce then return end
  self.innlightLoadedOnce = true
  pcall(self.UseFrameLevelType, self, "PIN_FRAME_LEVEL_INNLIGHT_SELF")
  self:SetScript("OnEnter", self.OnMouseEnter)
  self:SetScript("OnLeave", self.OnMouseLeave)
end

-- GetZoneText / GetSubZoneText, readable and non-empty, else nil.
local function PlaceText(fn)
  if type(fn) ~= "function" then return nil end
  local ok, text = pcall(fn)
  if not ok then return nil end
  return NS.Platform.ReadString(text)
end

function InnlightSelfPinMixin:OnMouseEnter()
  if not GameTooltip then return end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:SetText("This is you!", 1, 1, 1)
  local zone, sub = PlaceText(GetZoneText), PlaceText(GetSubZoneText)
  local where = zone
  if zone and sub and sub ~= zone then where = zone .. " · " .. sub end
  where = where or sub
  if where then
    local dim = NS.Theme.dim
    GameTooltip:AddLine(where, dim[1], dim[2], dim[3])
  end
  GameTooltip:Show()
end

function InnlightSelfPinMixin:OnMouseLeave()
  if GameTooltip then GameTooltip:Hide() end
end

function InnlightSelfPinMixin:OnAcquired(_, px, py)
  pcall(self.OnLoad, self)
  SelfPinMouse(self)
  PositionPin(self, px, py)
  -- The friends-list "online" dot, greyed so the tint reads as the player's class colour.
  if self.Dot then
    pcall(self.Dot.SetDesaturated, self.Dot, true)
    local _, classFile = UnitClass("player")
    local c = NS.Platform.ClassColor(classFile)
    self.Dot:SetVertexColor(c.r or 1, c.g or 1, c.b or 1, 1)
  end
  RaisePin(self, 1)
end

-- ---------------------------------------------------------------------------------------
-- Shared destination -> pin projection, used by both engines
-- ---------------------------------------------------------------------------------------

-- A zone opened from the search with nobody known there yet gets no pin: its spot is unknown.
local function Pinned(dest)
  return not (dest.transient and #(dest.hosts or {}) == 0)
end

-- ---- Suggestion pins: a "?" where nobody is known yet, one click searches the place ----
-- They are plain tables (no key, never Model destinations) flagged `suggestion`; the
-- mixin styles them and turns a click into SEARCH_REQUESTED.

local MAP_TYPE = Enum and Enum.UIMapType or {}

local function ZoneName(zoneID)
  local entry = NS.Maps.byID and NS.Maps.byID[zoneID]
  if entry and entry.name then return entry.name end
  if C_Map and C_Map.GetMapInfo then
    local ok, info = pcall(C_Map.GetMapInfo, zoneID)
    if ok and info and info.name then return info.name end
  end
  return nil
end

local function Suggestion(zoneID, zoneName, settlement, x, y)
  return {
    dest = {
      suggestion = true, zoneID = zoneID, zone = zoneName, town = settlement.name,
      city = settlement.city and true or nil, mapID = zoneID, level = "town",
      x = settlement.x, y = settlement.y, hosts = {},
    },
    x = x, y = y,
  }
end

local function OnMap(x, y)
  return x and y and x >= 0 and x <= 1 and y >= 0 and y <= 1
end

-- Zone map: a "?" on every settlement offered to the player (NS.Model.UsableSettlement:
-- with db.hideOtherFaction on, none of the other faction's inns) that has no pin of its own.
-- Nothing in a capital zone (its city disc, if anyone is there, is the whole zone).
local function AddZoneSuggestions(toMapID, out)
  local zoneID, zoneName = NS.Maps.ZoneFromMap(toMapID)
  zoneID = zoneID or toMapID
  local list = NS.SettlementsByZone(zoneID)
  if not list then return end
  for _, s in ipairs(list) do
    if s.city then return end
  end
  zoneName = ZoneName(zoneID) or zoneName or "?"

  local taken = {}
  for _, dest in pairs(NS.Model.destinations) do
    if Pinned(dest) and dest.mapID == zoneID and type(dest.town) == "string" then
      taken[dest.town:lower()] = true
    end
  end
  for _, s in ipairs(list) do
    if type(s.name) == "string" and type(s.x) == "number" and type(s.y) == "number"
        and not taken[s.name:lower()] and NS.Model.UsableSettlement(s) then
      local px, py = NS.Maps.Project(zoneID, s.x, s.y, toMapID)
      if OnMap(px, py) then out[#out + 1] = Suggestion(zoneID, zoneName, s, px, py) end
    end
  end
end

-- Continent / world map: a "?" at the centre of every zone (and capital zone) under it
-- that has a primary town offered to the player and no aggregate pin: with
-- db.hideOtherFaction on, a zone whose only inns belong to the other faction (that
-- faction's capitals included) gets none. On the world map that is every continent's zones
-- whose centre projects onto it. `occupied` is the aggregate pins' zone set (discs with
-- players stay, whatever the faction).
local function AddOverviewSuggestions(toMapID, isWorld, occupied, out)
  if not NS.Model.PrimaryTown then return end
  for zoneID, entry in pairs(NS.Maps.byID or {}) do
    local under = (isWorld and entry.continent ~= nil) or entry.continent == toMapID
    if under and not occupied[zoneID] then
      local zoneLike = entry.mapType == MAP_TYPE.Zone or entry.mapType == MAP_TYPE.Micro
      local town = zoneLike and NS.Model.PrimaryTown(zoneID) or nil
      -- PrimaryTown gives a capital whatever its faction: the other side's is skipped here
      -- while the faction filter is on.
      if town and not NS.Model.UsableSettlement(town) then town = nil end
      -- Depth 1 zones, plus capitals that sit inside a zone (deeper in the tree).
      if town and type(town.name) == "string" and (entry.depth == 1 or town.city) then
        local cx, cy = NS.Maps.ZoneCenter(zoneID, toMapID)
        if OnMap(cx, cy) then
          out[#out + 1] = Suggestion(zoneID, entry.name, town, cx, cy)
        end
      end
    end
  end
end

ComputeVisiblePins = function(toMapID)
  local mapType = NS.Maps.MapType(toMapID)
  local worldType = MAP_TYPE.World
  local continentType = MAP_TYPE.Continent
  local aggregated = mapType ~= nil and (mapType == worldType or mapType == continentType)
  local out = {}

  if aggregated then
    local perZone = {}
    for _, dest in pairs(NS.Model.destinations) do
      if Pinned(dest) then
        local entry = perZone[dest.mapID]
        if not entry then
          entry = { town = dest.zone, zone = dest.zone, mapID = dest.mapID, level = "zone", isAggregate = true, hosts = {} }
          perZone[dest.mapID] = entry
        end
        if ScanCapped(dest) then entry.capped = true end
        for _, h in ipairs(dest.hosts) do
          table.insert(entry.hosts, h)
        end
      end
    end
    for zoneID, entry in pairs(perZone) do
      local cx, cy = NS.Maps.ZoneCenter(zoneID, toMapID)
      if cx and cy then table.insert(out, { dest = entry, x = cx, y = cy }) end
    end
    AddOverviewSuggestions(toMapID, mapType == worldType, perZone, out)
  else
    for _, dest in pairs(NS.Model.destinations) do
      if Pinned(dest) then
        local px, py = NS.Maps.Project(dest.mapID, dest.x, dest.y, toMapID)
        if px and py then table.insert(out, { dest = dest, x = px, y = py }) end
      end
    end
    AddZoneSuggestions(toMapID, out)
  end

  return out
end

--- The pins of any uiMapID, exactly as this map would draw them there: { dest, x, y }
--- entries (town and zone discs on a zone map, aggregate zone discs on a continent or the
--- world, "?" suggestion discs). UI/WorldMapPins.lua draws them on Blizzard's world map.
--- Never errors: an empty list when the model is not ready or the projection fails.
function NS.MapView.VisiblePinsFor(mapID)
  if not mapID or not NS.Model or type(NS.Model.destinations) ~= "table" then return {} end
  local ok, pins = pcall(ComputeVisiblePins, mapID)
  if ok and type(pins) == "table" then return pins end
  return {}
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
  if pinsDirty then pcall(self.RefreshAllData, self) end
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
  pinsDirty = false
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
  if not fallback.frame:IsVisible() then
    pinsDirty = true
    return
  end
  pinsDirty = false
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
  frame:SetScript("OnShow", function()
    if pinsDirty then FallbackRefresh() end
  end)
  fallback.frame = frame
  NS.MapView.ShowFallback(NS.Maps.WorldMapID())
  return frame
end

-- ---------------------------------------------------------------------------------------
-- Reveal layer: every zone drawn as discovered
-- ---------------------------------------------------------------------------------------
-- Blizzard's base art is the undiscovered look; discovered areas are separate overlay
-- pieces. W.RevealTiles hands over every piece of the map already cut into tiles (Core's
-- NS.Reveal, else only what this character explored); this layer just draws them from a
-- pool of textures.
local reveal = { frame = nil, textures = {}, used = 0 }

local function RefreshReveal(canvas)
  if not reveal.frame or not canvas or not canvas.mapID then return end
  local W = NS.Widgets
  local used = 0
  for _, spec in ipairs(W.RevealTiles(canvas.mapID)) do
    local tex = reveal.textures[used + 1]
    if not tex then
      tex = reveal.frame:CreateTexture(nil, "ARTWORK", nil, -1)
      reveal.textures[used + 1] = tex
    end
    if W.PlaceRevealTile(tex, reveal.frame, spec) then used = used + 1 end
  end
  for i = used + 1, #reveal.textures do reveal.textures[i]:Hide() end
  reveal.used = used
  NS.MapView.revealCount = used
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

--- Re-applies `strata` to the canvas, its ScrollContainer and its Child, which carry their
--- own explicit strata (set at creation, NS.MapView.Create) and so do not follow the window's.
--- UI/Window.lua calls it whenever the window's strata changes. Levels are kept; one that has
--- fallen under its parent's is lifted back to one above it, as at creation.
function NS.MapView.AlignStrata(strata)
  local canvas = NS.MapView.canvas
  if type(strata) ~= "string" or not canvas then return end
  local sc = canvas.ScrollContainer
  local tree = { canvas, sc, sc and sc.Child }
  local under = canvas:GetParent()
  for i = 1, 3 do
    local f = tree[i]
    if not f then break end
    local level = f:GetFrameLevel() or 0
    pcall(f.SetFrameStrata, f, strata)
    local floor = under and ((under:GetFrameLevel() or 0) + 1) or 0
    if level < floor then level = floor end
    if f:GetFrameLevel() ~= level then pcall(f.SetFrameLevel, f, level) end
    under = f
  end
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
      -- A zone picked while the map was hidden (the compact window) opens now.
      if pendingMapID then
        local mapID = pendingMapID
        pendingMapID = nil
        pcall(canvas.SetMapID, canvas, mapID)
      end
      if type(canvas.ResetZoom) == "function" then pcall(canvas.ResetZoom, canvas) end
      EnsureCanvasSize(canvas)
      -- Pins left stale while hidden, should the canvas not pass its show on to the provider.
      if C_Timer and C_Timer.After then
        C_Timer.After(0, function()
          if pinsDirty and canvas:IsVisible() then pcall(provider.RefreshAllData, provider) end
        end)
      end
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
  -- The faction filter decides which "?" discs exist (Settings).
  NS.Events:Register("FACTION_FILTER_CHANGED", NS.MapView, function() NS.MapView:Refresh() end)
  NS.Events:Register("SELECT_DESTINATION", NS.MapView, function(key)
    selectedKey = key
    for k, pin in pairs(activePins) do
      ApplyGlow(pin, k == key)
    end
  end)

  return NS.MapView.root
end

-- True when the map is on screen (the window open, in the full layout).
local function MapVisible()
  local root = NS.MapView.root
  return root ~= nil and root:IsVisible() and true or false
end

--- Redraws the pins; while the map is not visible it only marks them stale (redrawn on show).
function NS.MapView:Refresh()
  if not MapVisible() then
    pinsDirty = true
    return
  end
  if NS.MapView.engine == "canvas" then
    pcall(provider.RefreshAllData, provider)
  else
    FallbackRefresh()
  end
end

--- Opens the destination's zone map (fit to view); the selected pin gets the glow. While
--- the map is hidden (the compact window) the zone is only remembered and opens on show.
function NS.MapView:ShowDestination(dest)
  if not dest or not dest.mapID then return end
  if NS.MapView.engine == "canvas" and NS.MapView.canvas then
    if not MapVisible() then
      pendingMapID = dest.mapID
      return
    end
    pendingMapID = nil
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
