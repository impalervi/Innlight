local ADDON, NS = ...

-- A small round button in the top-left corner of Blizzard's world map that turns our inn
-- discs (UI/WorldMapPins.lua, db.worldMapSpots) on and off: our emblem in a minimap-button
-- ring, full colour while the discs show, greyed and faded while they are off.
--
-- Several addons put round buttons in that corner and stack them downwards, and the map's
-- floor dropdown sits there on multi-floor maps. Ours is stable: it starts in the corner and
-- moves only when it actually overlaps something there (checked as the map opens, a frame
-- later, and when the map is resized), each time to just below what it overlaps. It never
-- moves when nothing overlaps, so two addons that both stack cannot push each other down
-- forever.
--
-- Everything that touches Blizzard's map is guarded: no map, or an error, means no button
-- and no message.

NS.WorldMapButton = NS.WorldMapButton or {}
local B = NS.WorldMapButton
local W = NS.Widgets

local SIZE = 32          -- the button (the minimap-button frame size)
local ICON_SIZE = 20     -- our emblem, centred
local BACK_SIZE = 24     -- the dark disc behind it
local RING_SIZE = 54     -- the tracking-border ring, anchored by its top-left corner
local CORNER_X, CORNER_Y = 4, -4
local STACK_GAP = 2      -- under whatever the button overlapped
-- Something to keep clear of in our corner: a visible frame of button height (any width:
-- the floor dropdown is wide) whose left edge is near the container's, in its upper part.
local PEER_MIN_H, PEER_MAX_H = 16, 48
local PEER_LEFT = 40
local PEER_TOP = 400
local MAX_MOVES = 8      -- overlap steps per placement
local LEVEL_ABOVE_CONTAINER = 100
local LEVEL_ABOVE_PINS = 10
local MAX_LEVEL = 10000
local OFF_ALPHA = 0.5

local RING = "Interface\\Minimap\\MiniMap-TrackingBorder"
local BACKGROUND = "Interface\\Minimap\\UI-Minimap-Background"
local HIGHLIGHT = "Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight"
local ROUND_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"

local button = nil
local hooked = false

local function Enabled()
  local pins = NS.WorldMapPins
  if pins and type(pins.IsEnabled) == "function" then return pins.IsEnabled() and true or false end
  return not (NS.db and NS.db.worldMapSpots == false)
end

-- The frame the button lives in: the map's scroll container (the canvas area), else the map.
local function Container()
  if not WorldMapFrame then return nil end
  local sc = WorldMapFrame.ScrollContainer
  if type(sc) == "table" then return sc end
  return WorldMapFrame
end

-- The map canvas, whose children are the map's pins (Blizzard's and other addons').
local function Canvas()
  if not WorldMapFrame then return nil end
  local sc = WorldMapFrame.ScrollContainer
  if type(sc) == "table" and type(sc.Child) == "table" then return sc.Child end
  if type(WorldMapFrame.GetCanvas) == "function" then
    local ok, canvas = pcall(WorldMapFrame.GetCanvas, WorldMapFrame)
    if ok and type(canvas) == "table" then return canvas end
  end
  return nil
end

local function UpdateLook()
  if not button or not button.icon then return end
  local on = Enabled()
  pcall(button.icon.SetDesaturated, button.icon, not on)
  button.icon:SetAlpha(on and 1 or OFF_ALPHA)
end

local function ShowTooltip(self)
  if not GameTooltip then return end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:SetText("Innlight", 1, 1, 1)
  GameTooltip:AddLine("Inn spots on the world map: " .. (Enabled() and "On" or "Off"), 1, 0.82, 0)
  local dim = NS.Theme and NS.Theme.dim or { 0.6, 0.6, 0.6 }
  GameTooltip:AddLine("Click to toggle", dim[1], dim[2], dim[3])
  GameTooltip:Show()
end

local function TooltipOwned(self)
  if not GameTooltip or type(GameTooltip.IsOwned) ~= "function" then return false end
  local ok, owned = pcall(GameTooltip.IsOwned, GameTooltip, self)
  return ok and owned and true or false
end

local function Toggle(self)
  local on = not Enabled()
  local pins = NS.WorldMapPins
  if pins and type(pins.SetEnabled) == "function" then
    -- Redraws or removes the discs and fires WORLD_MAP_SPOTS_CHANGED: this button's look
    -- and the Settings pane (checkbox, opacity slider) follow that event.
    pins.SetEnabled(on)
  else
    if NS.db then NS.db.worldMapSpots = on end
    UpdateLook()
  end
  if W and W.Sound then W.Sound(on and "IG_MAINMENU_OPTION_CHECKBOX_ON" or "IG_MAINMENU_OPTION_CHECKBOX_OFF") end
  if TooltipOwned(self) then ShowTooltip(self) end
end

-- Screen-space edges of `region` (left, right, top, bottom), or nil while it has no layout.
local function Rect(region)
  local okL, l = pcall(region.GetLeft, region)
  local okR, r = pcall(region.GetRight, region)
  local okT, t = pcall(region.GetTop, region)
  local okB, b = pcall(region.GetBottom, region)
  local okS, scale = pcall(region.GetEffectiveScale, region)
  if not (okL and okR and okT and okB and okS) or not (l and r and t and b and scale) then return nil end
  return l * scale, r * scale, t * scale, b * scale
end

local function Overlaps(aL, aR, aT, aB, bL, bR, bT, bB)
  return aL < bR and bL < aR and aB < bT and bB < aT
end

-- What to keep clear of: visible frames of button height in the container's top-left
-- corner, from the container's children (and the map's, when the container is the scroll
-- container: some addons parent theirs to the map itself). Each as { l, r, t, b } in screen
-- space.
local function Peers(container, cL, cT, scale)
  local peers = {}
  local parents = { container }
  if container ~= WorldMapFrame then parents[2] = WorldMapFrame end
  for _, parent in ipairs(parents) do
    local okC, children = pcall(function() return { parent:GetChildren() } end)
    for _, child in ipairs(okC and children or {}) do
      if child ~= button and type(child.IsVisible) == "function" and child:IsVisible() then
        local l, r, t, b = Rect(child)
        if l and r > l then
          local h = (t - b) / scale
          local fromLeft, fromTop = (l - cL) / scale, (cT - t) / scale
          if h >= PEER_MIN_H and h <= PEER_MAX_H
              and fromLeft >= -PEER_LEFT and fromLeft <= PEER_LEFT
              and fromTop >= -2 and fromTop <= PEER_TOP then
            peers[#peers + 1] = { l, r, t, b }
          end
        end
      end
    end
  end
  return peers
end

-- While the button overlaps something in the corner, it steps to 2 px below that thing
-- (at most MAX_MOVES steps). Left exactly where it is when nothing overlaps.
local function Place()
  local container = button and button:GetParent()
  if not container then return end
  local cL, _, cT = Rect(container)
  local mL, mR, mT, mB = Rect(button)
  if not cL or not mL then return end
  local scale = button:GetEffectiveScale()
  if not scale or scale <= 0 then return end
  local peers = Peers(container, cL, cT, scale)
  local height, moved = mT - mB, false
  for _ = 1, MAX_MOVES do
    local hit = nil
    for _, p in ipairs(peers) do
      if Overlaps(mL, mR, mT, mB, p[1], p[2], p[3], p[4]) then
        hit = p
        break
      end
    end
    if not hit then break end
    mT = hit[4] - STACK_GAP * scale
    mB = mT - height
    moved = true
  end
  if not moved then return end
  button:ClearAllPoints()
  button:SetPoint("TOPLEFT", container, "TOPLEFT", CORNER_X, -((cT - mT) / scale))
end

-- Draws above the canvas and every pin on it: HIGH strata (or the map's, when it is higher
-- still), and a frame level above the container's and above the highest pin's (pins can sit
-- thousands of levels up, and one near the corner would otherwise cover and take our clicks).
local STRATA_RANK = { BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5,
  FULLSCREEN = 6, FULLSCREEN_DIALOG = 7, TOOLTIP = 8 }
local function Raise()
  local container = button and button:GetParent()
  if not container then return end
  local strata = "HIGH"
  local ok, own = pcall(container.GetFrameStrata, container)
  if ok and STRATA_RANK[own] and STRATA_RANK[own] > STRATA_RANK[strata] then strata = own end
  pcall(button.SetFrameStrata, button, strata)

  local okL, level = pcall(container.GetFrameLevel, container)
  local want = ((okL and tonumber(level)) or 0) + LEVEL_ABOVE_CONTAINER
  local canvas = Canvas()
  if canvas then
    pcall(function()
      local highest = canvas:GetFrameLevel() or 0
      for _, pin in ipairs({ canvas:GetChildren() }) do
        local l = pin:GetFrameLevel()
        if l and l > highest then highest = l end
      end
      want = math.max(want, highest + LEVEL_ABOVE_PINS)
    end)
  end
  pcall(button.SetFrameLevel, button, math.min(want, MAX_LEVEL))
end

-- Placement, then the level (pins may have been added since): every step guarded.
local function Refit()
  if not button then return end
  pcall(Place)
  pcall(Raise)
end

local function Build()
  if button then return button end
  local container = Container()
  if not container then return nil end
  local b = CreateFrame("Button", nil, container)
  b:SetSize(SIZE, SIZE)
  b:SetPoint("TOPLEFT", container, "TOPLEFT", CORNER_X, CORNER_Y)
  b:RegisterForClicks("LeftButtonUp")

  local back = b:CreateTexture(nil, "BACKGROUND")
  back:SetTexture(BACKGROUND)
  back:SetSize(BACK_SIZE, BACK_SIZE)
  back:SetPoint("CENTER", b, "CENTER", 0, 0)

  local icon = b:CreateTexture(nil, "ARTWORK")
  if not (W and W.SetSmoothTexture and W.SetSmoothTexture(icon, W.MINIMAP_ICON)) then
    icon:SetTexture(W and W.MINIMAP_ICON or "Interface\\AddOns\\Innlight\\Media\\minimap")
  end
  icon:SetSize(ICON_SIZE, ICON_SIZE)
  icon:SetPoint("CENTER", b, "CENTER", 0, 0)
  pcall(icon.SetMask, icon, ROUND_MASK)
  b.icon = icon

  local ring = b:CreateTexture(nil, "OVERLAY")
  ring:SetTexture(RING)
  ring:SetSize(RING_SIZE, RING_SIZE)
  ring:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)

  local hl = b:CreateTexture(nil, "HIGHLIGHT")
  hl:SetTexture(HIGHLIGHT)
  hl:SetAllPoints(b)
  pcall(hl.SetBlendMode, hl, "ADD")

  b:SetScript("OnClick", function(self, mouseButton)
    if mouseButton ~= "LeftButton" then return end
    pcall(Toggle, self)
  end)
  b:SetScript("OnEnter", function(self) pcall(ShowTooltip, self) end)
  b:SetScript("OnLeave", function(self)
    if TooltipOwned(self) then GameTooltip:Hide() end
  end)

  button = b
  pcall(Raise)
  UpdateLook()
  -- Maximising or minimising the open map moves things in the corner: check again.
  pcall(container.HookScript, container, "OnSizeChanged", Refit)
  return b
end

local function OnMapShow()
  if not pcall(Build) or not button then return end
  pcall(UpdateLook)
  Refit()
  -- Addons that place their own buttons after the map's OnShow: check once more a frame on.
  if C_Timer and type(C_Timer.After) == "function" then pcall(C_Timer.After, 0, Refit) end
end

-- Builds the button and hooks the map's OnShow, once, when WorldMapFrame exists.
local function Attach()
  if hooked then return true end
  if not WorldMapFrame or type(WorldMapFrame.HookScript) ~= "function" then return false end
  if not pcall(WorldMapFrame.HookScript, WorldMapFrame, "OnShow", OnMapShow) then return false end
  hooked = true
  pcall(Build)
  return true
end

NS.Events:Register("WORLD_MAP_SPOTS_CHANGED", B, function() pcall(UpdateLook) end)

-- At login, or when Blizzard's world map loads after that.
local loader = CreateFrame("Frame")
loader:RegisterEvent("PLAYER_LOGIN")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, event, name)
  if event == "ADDON_LOADED" and name ~= "Blizzard_WorldMap" then return end
  local ok, attached = pcall(Attach)
  if ok and attached then
    self:UnregisterAllEvents()
    self:SetScript("OnEvent", nil)
  end
end)
