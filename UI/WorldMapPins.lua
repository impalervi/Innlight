local ADDON, NS = ...

-- Our destination discs on Blizzard's own world map (WorldMapFrame), spec 5.6.
--
-- A data provider of our own draws, on whatever map the player is looking at, the same pins
-- our map would draw there (NS.MapView.VisiblePinsFor): town discs on a zone map, aggregate
-- zone discs on a continent or the world, "?" discs where nobody is known yet. They rest at
-- db.worldMapSpotAlpha (80% by default, set in Settings) and go fully opaque when hovered; a left click opens the compact window on that place and runs
-- its search inside the same click (NS.Window.OpenCompactAt).
--
-- Blizzard's map is never driven from here: no SetMapID, no reparenting, nothing done to
-- Blizzard's pins. Every call into the map is guarded, so a failure stays ours. Off with
-- db.worldMapSpots = false (Settings).

NS.WorldMapPins = NS.WorldMapPins or {}
local M = NS.WorldMapPins

local TEMPLATE = "InnlightWorldPinTemplate"
local HOVER_ALPHA = 1
local MIN_ALPHA, DEFAULT_ALPHA = 0.2, 0.6
-- A frame-level slot every WorldMapFrame has: the area POIs' (town and dungeon markers).
local FRAME_LEVEL = "PIN_FRAME_LEVEL_AREA_POI"

local provider = nil   -- built on registration
local registered = false
local dirty = false    -- the pins are stale (changed while the world map was closed)

-- ---------------------------------------------------------------------------------------
-- Pin mixin: InnlightPinMixin's art and tooltip, our own behaviour
-- ---------------------------------------------------------------------------------------

-- A global: UI/Templates.xml names it in `mixin="..."`.
local base = (type(InnlightPinMixin) == "table") and InnlightPinMixin or {}
if type(CreateFromMixins) == "function" then
  InnlightWorldPinMixin = CreateFromMixins(base)
else
  InnlightWorldPinMixin = {}
  for k, v in pairs(base) do InnlightWorldPinMixin[k] = v end
end

-- When Blizzard's map acquires a pin it may ask the pin to let some mouse buttons through to
-- the map. Those calls are protected: made on an addon pin while the map was opened through a
-- secure path (the M key), the game blocks them. Our discs keep every click they get, so on
-- our pins both are deliberately empty.
function InnlightWorldPinMixin:SetPassThroughButtons() end
function InnlightWorldPinMixin:SetPropagateMouseClicks() end

-- The resting opacity: db.worldMapSpotAlpha, kept within MIN_ALPHA .. 1.
local function RestAlpha()
  local a = tonumber(NS.db and NS.db.worldMapSpotAlpha)
    or tonumber(NS.DEFAULTS and NS.DEFAULTS.worldMapSpotAlpha) or DEFAULT_ALPHA
  return math.max(MIN_ALPHA, math.min(1, a))
end
M.RestAlpha = RestAlpha

local function SetRestingLook(pin)
  pin:SetAlpha(RestAlpha())
  if pin.Glow then pin.Glow:SetAlpha(0) end
end

function InnlightWorldPinMixin:OnLoad()
  if self.innlightLoadedOnce then return end -- the map calls OnLoad for new pins too
  self.innlightLoadedOnce = true
  -- Our own map's level slot does not exist on WorldMapFrame; without a slot the pin keeps
  -- the map's default level.
  pcall(self.UseFrameLevelType, self, FRAME_LEVEL)
  pcall(self.StyleArt, self)
  -- Grow with the zoom instead of staying one screen size: from 1.0x at the map's widest
  -- view to 1.3x fully zoomed in (the mixin interpolates on the canvas zoom percent). Stitched
  -- map add-ons such as OpenMap zoom far deeper than the stock map; the cap keeps discs sane.
  pcall(self.SetScalingLimits, self, 1, 1.0, 1.3)

  self:SetScript("OnEnter", self.OnMouseEnter)
  self:SetScript("OnLeave", self.OnMouseLeave)
  self:SetScript("OnMouseUp", function(pin, button, upInside)
    if upInside ~= false then pin:OnClick(button) end
  end)
end

function InnlightWorldPinMixin:OnAcquired(dest, px, py)
  pcall(self.OnLoad, self) -- no-op once it has run
  self.dest = dest
  if type(self.SetPosition) == "function" then pcall(self.SetPosition, self, px, py) end
  pcall(self.SetArt, self, dest)
  SetRestingLook(self)
end

function InnlightWorldPinMixin:OnReleased()
  self.dest = nil
  SetRestingLook(self)
end

function InnlightWorldPinMixin:OnMouseEnter()
  self:SetAlpha(HOVER_ALPHA)
  if not self.dest then return end
  pcall(base.OnMouseEnter, self)
  -- The "?" tooltip already says what a click does; a disc with people on it says it here.
  if not self.dest.suggestion and GameTooltip and GameTooltip:IsOwned(self) then
    local dim = NS.Theme.dim
    GameTooltip:AddLine("Click to open in Innlight", dim[1], dim[2], dim[3])
    GameTooltip:Show()
  end
end

function InnlightWorldPinMixin:OnMouseLeave()
  SetRestingLook(self)
  if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
end

function InnlightWorldPinMixin:OnClick(button)
  if button ~= "LeftButton" or not self.dest then return end
  if not NS.Window or type(NS.Window.OpenCompactAt) ~= "function" then return end
  -- Synchronous, so the /who still goes out inside this click.
  local ok, err = pcall(NS.Window.OpenCompactAt, self.dest)
  if not ok then NS.Print("could not open the window: " .. tostring(err)) end
end

-- ---------------------------------------------------------------------------------------
-- Data provider
-- ---------------------------------------------------------------------------------------

local function Enabled()
  return not (NS.db and NS.db.worldMapSpots == false)
end
--- True while the discs are on (db.worldMapSpots, on unless set false).
M.IsEnabled = Enabled

-- Instances (dungeon, raid, orphan maps) get no discs: nobody rests at an inn there.
local function Skipped(mapID)
  if not C_Map or type(C_Map.GetMapInfo) ~= "function" then return false end
  local ok, info = pcall(C_Map.GetMapInfo, mapID)
  if not ok or type(info) ~= "table" then return true end
  local types = Enum and Enum.UIMapType
  if not types then return false end
  return info.mapType == types.Dungeon or info.mapType == types.Orphan
end

local function RemovePins(p)
  local map = p:GetMap()
  if map and type(map.RemoveAllPinsByTemplate) == "function" then
    pcall(map.RemoveAllPinsByTemplate, map, TEMPLATE)
  end
end

local function DrawPins(p)
  dirty = false
  RemovePins(p)
  if not Enabled() then return end
  local map = p:GetMap()
  if not map or type(map.GetMapID) ~= "function" or type(map.AcquirePin) ~= "function" then return end
  local okID, mapID = pcall(map.GetMapID, map)
  if not okID or not mapID or Skipped(mapID) then return end
  if not NS.MapView or type(NS.MapView.VisiblePinsFor) ~= "function" then return end
  for _, entry in ipairs(NS.MapView.VisiblePinsFor(mapID)) do
    local ok, err = pcall(map.AcquirePin, map, TEMPLATE, entry.dest, entry.x, entry.y)
    if not ok and not M.warnedAcquire then
      M.warnedAcquire = true
      NS.Print("world map spot failed: " .. tostring(err))
    end
  end
end

local function BuildProvider()
  if type(MapCanvasDataProviderMixin) ~= "table" or type(CreateFromMixins) ~= "function" then return nil end
  local p = CreateFromMixins(MapCanvasDataProviderMixin)

  -- Blizzard's map calls these; nothing may escape them.
  function p:OnMapChanged()
    pcall(DrawPins, self)
  end

  function p:RefreshAllData()
    pcall(DrawPins, self)
  end

  function p:RemoveAllData()
    pcall(RemovePins, self)
  end

  function p:OnShow()
    if dirty then pcall(DrawPins, self) end
  end

  return p
end

local function WorldMapShown()
  if not WorldMapFrame or type(WorldMapFrame.IsShown) ~= "function" then return false end
  local ok, shown = pcall(WorldMapFrame.IsShown, WorldMapFrame)
  return ok and shown and true or false
end

--- Adds our provider to WorldMapFrame, once. True when it is (or already was) added.
function M.Register()
  if registered then return true end
  if not WorldMapFrame or type(WorldMapFrame.AddDataProvider) ~= "function" then return false end
  provider = provider or BuildProvider()
  if not provider then return false end
  -- One attempt only: a half-done add must never be repeated into a second provider.
  registered = true
  local ok, err = pcall(WorldMapFrame.AddDataProvider, WorldMapFrame, provider)
  if not ok then
    NS.Print("world map spots unavailable: " .. tostring(err))
    provider = nil
  end
  return ok
end

--- Redraws the discs while the world map is open, else marks them stale (redrawn when it
--- opens). With the setting off the discs are removed.
function M.Refresh()
  if not provider then return end
  if not Enabled() then
    dirty = false
    pcall(RemovePins, provider)
    return
  end
  if WorldMapShown() then
    pcall(DrawPins, provider)
  else
    dirty = true
  end
end

--- Settings and the world map button: turns the world map discs on or off, applied at
--- once. Fires WORLD_MAP_SPOTS_CHANGED(on) so every control showing the state follows.
function M.SetEnabled(on)
  on = on and true or false
  if NS.db then NS.db.worldMapSpots = on end
  M.Refresh()
  NS.Events:Fire("WORLD_MAP_SPOTS_CHANGED", on)
end

-- Re-applies the resting opacity to the discs on the open map (a hovered one stays opaque).
-- False when the map cannot list its pins.
local function ApplyAlphaToPins()
  local map = provider and provider:GetMap()
  if not map or type(map.EnumeratePinsByTemplate) ~= "function" then return false end
  local ok, iter, state, init = pcall(map.EnumeratePinsByTemplate, map, TEMPLATE)
  if not ok or type(iter) ~= "function" then return false end
  return pcall(function()
    for pin in iter, state, init do
      if not (pin.IsMouseOver and pin:IsMouseOver()) then SetRestingLook(pin) end
    end
  end)
end

--- Settings: the discs' resting opacity (0.2 .. 1, rounded to 10%), applied at once.
function M.SetAlpha(alpha)
  alpha = math.max(MIN_ALPHA, math.min(1, math.floor((tonumber(alpha) or DEFAULT_ALPHA) * 20 + 0.5) / 20)) -- 5% steps, like the slider
  if NS.db then NS.db.worldMapSpotAlpha = alpha end
  if not provider or not Enabled() then return end
  if not ApplyAlphaToPins() then M.Refresh() end
end

NS.Events:Register("DESTINATIONS_CHANGED", M, M.Refresh)

-- Register at login, or when Blizzard's world map loads after that.
local loader = CreateFrame("Frame")
loader:RegisterEvent("PLAYER_LOGIN")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, event, name)
  if event == "ADDON_LOADED" and name ~= "Blizzard_WorldMap" then return end
  if M.Register() or registered then
    self:UnregisterAllEvents()
    self:SetScript("OnEvent", nil)
  end
end)
