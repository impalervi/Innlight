local ADDON, NS = ...

NS.ADDON_VERSION = "0.1.0"
NS.SCROLL_ITEM = 213548

-- Saved-variable defaults (spec Docs/02-Design.md 4.1).
NS.DEFAULTS = {
  listMe = false,            -- host switch, passed to lib:SetOpen
  friendsOnly = false,       -- lib:SetAudience("friends")
  spareSlots = 1,            -- lib:SetSpareSlots
  confirmVisitors = false,   -- lib:SetInviteCheck popup
  whisperOnAsk = true,       -- also send the whisper when asking through the network
  whisper = "Hi {name}! Could I liminal-passage to you in {town}? {tip}",
  tipType = "gold",          -- "none" | "gold" | "text"
  tipGold = 1,               -- gold amount for tipType == "gold"
  tipText = "Tip on arrival!",
  showSelf = true,           -- show own position on the map
  theme = "dark",
  window = { x = nil, y = nil, w = 980, h = 620 },
  settlements = {},          -- user-marked inns from /inn mark (v0.4)
  debug = false,             -- bootstrap chatter and the auto diagnostic dump
  compact = false,           -- compact window: no map, search + list + detail with a map preview
}

function NS.Debug(msg)
  if NS.db and NS.db.debug then NS.Print(msg) end
end

local PREFIX = "|cff69ccf0Innlight|r:"

function NS.Print(msg)
  print(PREFIX .. " " .. tostring(msg))
end

-- A tiny event hub. Handlers are called as fn(...) and are never allowed to break the
-- caller: a handler error is caught and reported once, the rest of the handlers still run.
NS.Events = NS.Events or {}
local registry = {}

function NS.Events:Register(name, owner, fn)
  if type(name) ~= "string" or type(fn) ~= "function" then return end
  registry[name] = registry[name] or {}
  table.insert(registry[name], { owner = owner, fn = fn })
end

function NS.Events:Fire(name, ...)
  local list = registry[name]
  if not list then return end
  for i = 1, #list do
    local ok, err = pcall(list[i].fn, ...)
    if not ok then
      NS.Print("event handler error (" .. tostring(name) .. "): " .. tostring(err))
    end
  end
end

-- Recursively fills in any default that is missing from `dst`, without touching values
-- the player already set.
local function MergeDefaults(dst, src)
  for k, v in pairs(src) do
    if type(v) == "table" then
      if type(dst[k]) ~= "table" then
        dst[k] = {}
      end
      MergeDefaults(dst[k], v)
    elseif dst[k] == nil then
      dst[k] = v
    end
  end
  return dst
end

local function OnAddonLoaded(name)
  if name ~= ADDON then return end
  InnlightDB = InnlightDB or {}
  MergeDefaults(InnlightDB, NS.DEFAULTS)
  NS.db = InnlightDB
end

local function OnPlayerLogin()
  if NS.Network and NS.Network.Init then
    local ok, err = pcall(NS.Network.Init)
    if not ok then NS.Print("Network.Init failed: " .. tostring(err)) end
  end
  if NS.Maps and NS.Maps.Init then
    local ok, err = pcall(NS.Maps.Init)
    if not ok then NS.Print("Maps.Init failed: " .. tostring(err)) end
  end
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:SetScript("OnEvent", function(_, event, ...)
  if event == "ADDON_LOADED" then
    OnAddonLoaded(...)
  elseif event == "PLAYER_LOGIN" then
    OnPlayerLogin()
  end
end)

-- Diagnostics -----------------------------------------------------------------------

-- Atlases the UI might adopt later. Nothing renders from these today: /inn api probes them
-- with C_Texture.GetAtlasInfo so they can be confirmed on this client first. Any atlas the
-- UI does use must be listed here and guarded, with a plain-texture fallback.
NS.UI_ATLAS_CANDIDATES = {
  "common-search-magnifyingglass", -- SearchBoxTemplate art
  "Campaign_HeaderIcon_Closed",    -- quest-log header collapse icons
  "Campaign_HeaderIcon_Open",
  "worldquest-tracker-ring",       -- round pin ring
}

-- Blizzard templates the window is built from (UI/Window.lua, UI/Widgets.lua).
local UI_TEMPLATES = {
  { "Frame", "ButtonFrameTemplate" },
  { "Frame", "InsetFrameTemplate" },
  { "Button", "UIPanelButtonTemplate" },
  { "CheckButton", "UICheckButtonTemplate" },
  { "EditBox", "SearchBoxTemplate" },
  { "EditBox", "InputBoxTemplate" },
  { "Button", "UIPanelCloseButton" },
}

local function Has(value)
  return value ~= nil
end

local function PrintAvail(label, ok)
  NS.Print("  " .. label .. ": " .. (ok and "yes" or "no"))
end

function NS.Diagnostics()
  NS.Print("--- diagnostics ---")

  local isForever = NS.Platform and NS.Platform.IsForever and NS.Platform.IsForever()
  PrintAvail("WOW_PROJECT_ID == WOW_PROJECT_CAMELOT", isForever)

  local okBuild, build = pcall(GetBuildInfo)
  PrintAvail("GetBuildInfo", okBuild)
  if okBuild and build then NS.Print("    build: " .. tostring(build)) end

  PrintAvail("MapCanvasMixin", Has(MapCanvasMixin))
  PrintAvail("MapCanvasPinMixin", Has(MapCanvasPinMixin))
  PrintAvail("MapCanvasDataProviderMixin", Has(MapCanvasDataProviderMixin))
  PrintAvail("MapCanvasScrollControllerMixin", Has(MapCanvasScrollControllerMixin))

  local okTemplate, templateFrame = pcall(CreateFrame, "Frame", nil, UIParent, "MapCanvasFrameTemplate")
  if okTemplate and templateFrame then templateFrame:Hide() end
  PrintAvail("MapCanvasFrameTemplate", okTemplate)

  local okSecure, secureFrame = pcall(CreateFrame, "Button", nil, UIParent, "SecureActionButtonTemplate")
  if okSecure and secureFrame then secureFrame:Hide() end
  PrintAvail("SecureActionButtonTemplate", okSecure)

  PrintAvail("C_Map.GetMapArtLayers", Has(C_Map) and Has(C_Map.GetMapArtLayers))
  PrintAvail("C_Map.GetMapArtLayerTextures", Has(C_Map) and Has(C_Map.GetMapArtLayerTextures))
  PrintAvail("C_Map.GetMapChildrenInfo", Has(C_Map) and Has(C_Map.GetMapChildrenInfo))
  PrintAvail("C_Map.GetMapRectOnMap", Has(C_Map) and Has(C_Map.GetMapRectOnMap))
  PrintAvail("C_Map.GetWorldPosFromMapPos", Has(C_Map) and Has(C_Map.GetWorldPosFromMapPos))
  PrintAvail("C_Map.GetMapPosFromWorldPos", Has(C_Map) and Has(C_Map.GetMapPosFromWorldPos))
  PrintAvail("C_Map.GetMapInfoAtPosition", Has(C_Map) and Has(C_Map.GetMapInfoAtPosition))
  PrintAvail("C_Map.GetPlayerMapPosition", Has(C_Map) and Has(C_Map.GetPlayerMapPosition))

  PrintAvail("C_ChatInfo.SendAddonMessage", Has(C_ChatInfo) and Has(C_ChatInfo.SendAddonMessage))
  PrintAvail("C_ChatInfo.RegisterAddonMessagePrefix", Has(C_ChatInfo) and Has(C_ChatInfo.RegisterAddonMessagePrefix))
  PrintAvail("JoinTemporaryChannel", Has(JoinTemporaryChannel))
  PrintAvail("C_FriendList.SendWho", Has(C_FriendList) and Has(C_FriendList.SendWho))
  PrintAvail("C_FriendList.SetWhoToUi", Has(C_FriendList) and Has(C_FriendList.SetWhoToUi))
  PrintAvail("C_PartyInfo.InviteUnit", Has(C_PartyInfo) and Has(C_PartyInfo.InviteUnit))
  PrintAvail("IsResting", Has(IsResting))

  PrintAvail("C_Item.GetItemCount", Has(C_Item) and Has(C_Item.GetItemCount))
  if C_Item and C_Item.GetItemCount then
    local okCount, count = pcall(C_Item.GetItemCount, NS.SCROLL_ITEM)
    NS.Print("    scroll (item " .. NS.SCROLL_ITEM .. ") count: " .. tostring(okCount and count or "n/a"))
  end

  PrintAvail("Enum.UIMapType", Has(Enum) and Has(Enum.UIMapType))
  PrintAvail("MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_SMOOTH", Has(MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_SMOOTH))
  PrintAvail("UIFrameFadeIn", Has(UIFrameFadeIn))
  PrintAvail("CreateFramePool", Has(CreateFramePool))

  for _, t in ipairs(UI_TEMPLATES) do
    local okT, f = pcall(CreateFrame, t[1], nil, UIParent, t[2])
    if okT and f then f:Hide() end
    PrintAvail(t[2], okT and f ~= nil)
  end
  NS.Print("window shell: " .. tostring(NS.Window and NS.Window.shell or "not built yet"))

  local hasAtlasInfo = Has(C_Texture) and Has(C_Texture.GetAtlasInfo)
  PrintAvail("C_Texture.GetAtlasInfo", hasAtlasInfo)
  for _, name in ipairs(NS.UI_ATLAS_CANDIDATES) do
    local okA, info = false, nil
    if hasAtlasInfo then okA, info = pcall(C_Texture.GetAtlasInfo, name) end
    PrintAvail("atlas " .. name, okA and info ~= nil)
  end

  local worldID = NS.Maps and NS.Maps.WorldMapID and NS.Maps.WorldMapID()
  NS.Print("world map id: " .. tostring(worldID))

  local engine = (NS.MapView and NS.MapView.engine) or "unknown"
  NS.Print("map engine: " .. tostring(engine))

  NS.Print("--- end diagnostics ---")
end

-- Slash commands ----------------------------------------------------------------------

local function PrintHelp()
  NS.Print("/inn - open or close the window")
  NS.Print("/inn api - print API diagnostics")
  NS.Print("/inn demo - toggle demo hosts")
  NS.Print("/inn status - print listing / connection / host status")
  NS.Print("/inn mapdebug - print map canvas internals")
  NS.Print("/inn debug - toggle debug chatter")
  NS.Print("/inn list on|off - list yourself as a host")
  NS.Print("/inn scan <zone or town> - /who for mages in that zone")
  NS.Print("/inn compact - switch between the compact and the full window")
  NS.Print("/inn help - show this message")
end

local function PrintStatus()
  local status = (NS.Network and NS.Network.Status and NS.Network.Status()) or {}
  local listedWhy = status.listedWhy and (" (" .. tostring(status.listedWhy) .. ")") or ""
  local connectedWhy = status.connectedWhy and (" (" .. tostring(status.connectedWhy) .. ")") or ""
  NS.Print("listed: " .. tostring(status.listed) .. listedWhy)
  NS.Print("connected: " .. tostring(status.connected) .. connectedWhy)
  NS.Print("hosts: " .. tostring(status.hosts or 0))
end

local function SlashHandler(msg)
  msg = strtrim(msg or "")
  local cmd, rest = msg:match("^(%S*)%s*(.-)$")
  cmd = (cmd or ""):lower()

  if cmd == "" then
    if NS.Window and NS.Window.Toggle then NS.Window.Toggle() end
  elseif cmd == "api" then
    NS.Diagnostics()
  elseif cmd == "demo" then
    if NS.Model and NS.Model.ToggleDemo then NS.Model.ToggleDemo() end
  elseif cmd == "status" then
    PrintStatus()
  elseif cmd == "mapdebug" then
    if NS.MapView and NS.MapView.Debug then NS.MapView.Debug() end
  elseif cmd == "debug" then
    if NS.db then
      NS.db.debug = not NS.db.debug
      NS.Print("debug " .. (NS.db.debug and "on" or "off"))
    end
  elseif cmd == "list" then
    rest = (rest or ""):lower()
    if rest == "on" or rest == "off" then
      local on = (rest == "on")
      if NS.db then NS.db.listMe = on end
      if NS.Network and NS.Network.SetOpen then NS.Network.SetOpen(on) end
      NS.Events:Fire("NETWORK_STATUS")
      NS.Print("listing " .. rest)
    else
      NS.Print("usage: /inn list on|off")
    end
  elseif cmd == "compact" then
    local on = not (NS.db and NS.db.compact)
    if NS.Window and NS.Window.SetCompact then
      NS.Window.SetCompact(on) -- saves db.compact; re-lays the window out if it exists
      if not NS.Window.IsShown() then NS.Window.Show() end
    end
    NS.Print(on and "compact window" or "full window")
  elseif cmd == "scan" then
    -- A typed slash command runs inside the Enter key press, so SendWho is allowed here.
    if not NS.Scan or not NS.Scan.Resolve then
      NS.Print("scanning is not available")
    elseif rest == "" then
      NS.Print("usage: /inn scan <zone or town>")
    else
      local zoneID = NS.Scan.Resolve(rest)
      if zoneID then
        NS.Scan.Request(zoneID)
      else
        NS.Print("unknown zone or town: \"" .. rest .. "\"")
      end
    end
  elseif cmd == "help" then
    PrintHelp()
  else
    NS.Print("unknown command.")
    PrintHelp()
  end
end

SLASH_INNLIGHT1 = "/inn"
SLASH_INNLIGHT2 = "/innlight"
SlashCmdList["INNLIGHT"] = SlashHandler
