local ADDON, NS = ...

NS.ADDON_VERSION = "1.0.0"
NS.ADDON_AUTHOR = "ImpalerV"
NS.ADDON_CHARACTER = "Marvi Sparkweaver"
NS.ADDON_CREDITS = {
  "LibSharedScrollsNetwork-3.0 by exeDavid (MIT): the shared Liminal Network",
  "Map reveal data from OpenMap (MIT, see LICENSES/OpenMap-MIT.txt); map art is Blizzard's",
}
NS.SCROLL_ITEM = 213548

-- Saved-variable defaults (spec Docs/02-Design.md 4.1).
NS.DEFAULTS = {
  shareLocation = true,      -- share where you rest on the network (lib:SetOpen); replaces listMe
  friendsOnly = false,       -- lib:SetAudience("friends")
  spareSlots = 1,            -- lib:SetSpareSlots
  confirmVisitors = false,   -- lib:SetInviteCheck popup
  -- Ask never whispers (the library asks over the network); the template below is only
  -- for the explicit Whisper button.
  whisper = "Hi {name}! Could you please stay at the inn in {town} for a moment so I can teleport to you? {tip}",
  tipText = "I'll tip you on arrival!", -- {tip} in the whisper; empty means no tip
  showSelf = true,           -- show own position on the map
  showOnlineList = true,     -- list the Liminal Network section (network players in unsearched places)
  window = { x = nil, y = nil }, -- saved window position
  worldMapSpots = true,      -- our inn discs on Blizzard's world map (UI/WorldMapPins.lua); on by default
  worldMapSpotAlpha = 0.6,   -- their resting opacity (0.2 .. 1, 5% steps in Settings); 1 on hover
  debug = false,             -- bootstrap chatter and the auto diagnostic dump
  compact = false,           -- compact window: no map, search + list + detail with a map preview
  leavePartyAfterTrip = false, -- leave the group on arrival when it was joined only for the trip
  minimap = { hide = false },  -- LibDBIcon button state (hide, minimapPos, lock); UI/MinimapButton.lua
  -- Leave the other faction's towns and capitals out of the place lists and the "?" discs
  -- (NS.Model.UsableSettlement). Off by default, so no place a player looks for goes missing.
  hideOtherFaction = false,
}

-- Earlier default whispers: a saved template still equal to one of them follows the new
-- default (once; an edited template is kept).
local OLD_WHISPERS = {
  "Hi {name}! Could I liminal-passage to you in {town}? {tip}",
  "Hi {name}! Could I liminal-passage to you in {town}?",
}
local WHISPER_DEFAULT = 2 -- version of NS.DEFAULTS.whisper (1 = the OLD_WHISPERS era)

function NS.Debug(msg)
  if NS.db and NS.db.debug then NS.Print(msg) end
end

-- The logo lettering's blue (Art/logo-*.png), so the name in chat matches the art.
local NAME_BLUE = "|cff0c9cd8"
local PREFIX = NAME_BLUE .. "Innlight|r:"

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
  -- One handler per (event, owner): a window rebuilt after a failed Create replaces its
  -- earlier registrations instead of stacking them.
  if owner ~= nil then
    for _, entry in ipairs(registry[name]) do
      if entry.owner == owner then entry.fn = fn return end
    end
  end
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

-- One-time moves of renamed settings, run before the defaults fill the gaps.
local function Migrate(db, isNew)
  -- listMe ("list me as a host", off by default) became shareLocation (on by default).
  -- The old switch was never a real opt-out (it only defaulted off), so it is dropped
  -- without carrying its value over; sharing starts on and can be turned off in settings.
  -- The player is told once, since sharing is now on for them.
  if db.listMe ~= nil then
    db.listMe = nil
    if not db.sharingNoticeShown then
      db.sharingNoticeShown = true
      NS.Print("Innlight now shares your inn with other Liminal Network users while you rest. "
        .. "Turn it off in Settings if you prefer.")
    end
  end
  -- The old default tip text, never edited, follows the new default.
  if db.tipText == "Tip on arrival!" then db.tipText = nil end
  -- The tip switch (tipType) is gone: the tip text alone fills {tip}, empty for none. A saved
  -- gold tip turns into its own sentence and a tip switched off ("none") into an empty text,
  -- once; then tipType and tipGold are dropped for good.
  if db.tipType == "gold" then
    db.tipText = "I'll tip " .. tostring(tonumber(db.tipGold) or 1) .. "g on arrival."
  elseif db.tipType == "none" then
    db.tipText = ""
  end
  db.tipType = nil
  db.tipGold = nil
  -- The whisper asks the host to stay at the inn (it no longer names the passage). A saved
  -- template still equal to an earlier default follows the current one. whisperDefault
  -- records the default version the DB was moved to; it is set only when a move happened
  -- (or the DB is new), so a later default (WHISPER_DEFAULT + 1, its predecessor added to
  -- OLD_WHISPERS) migrates again.
  db.whisperMigrated = nil
  if (tonumber(db.whisperDefault) or 0) < WHISPER_DEFAULT then
    local moved = isNew
    for _, old in ipairs(OLD_WHISPERS) do
      if db.whisper == old then
        db.whisper = nil
        moved = true
      end
    end
    if moved then db.whisperDefault = WHISPER_DEFAULT end
  end
end

local function OnAddonLoaded(name)
  if name ~= ADDON then return end
  local isNew = type(InnlightDB) ~= "table" or next(InnlightDB) == nil
  if type(InnlightDB) ~= "table" then InnlightDB = {} end
  Migrate(InnlightDB, isNew)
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
  -- The usual one-line hello in chat: version, author and the command to start with.
  print((NAME_BLUE .. "Innlight|r v%s by %s (|cff69ccf0%s|r) loaded. Type |cffffffff/inn|r to open the map, |cffffffff/inn help|r for all commands.")
    :format(tostring(NS.ADDON_VERSION), tostring(NS.ADDON_AUTHOR), tostring(NS.ADDON_CHARACTER)))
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
  local P = NS.Platform or {}
  NS.Print("    scroll (item " .. NS.SCROLL_ITEM .. ") count: " .. tostring(P.ScrollCount and P.ScrollCount() or "n/a"))
  NS.Print("  IsMage: " .. tostring(P.IsMage and P.IsMage() or false))
  NS.Print("  shareLocation: " .. tostring(NS.db and NS.db.shareLocation))
  NS.Print("  SCAN_MAX: " .. tostring(NS.SCAN_MAX))

  -- Destinations: how many, how many are capitals (every host in a city zone lands on
  -- the city), how many are empty zone picks kept for the selection.
  local dests, cityDests, transient = 0, 0, 0
  for _, dest in pairs((NS.Model and NS.Model.destinations) or {}) do
    dests = dests + 1
    if dest.city then cityDests = cityDests + 1 end
    if dest.transient then transient = transient + 1 end
  end
  NS.Print("  destinations: " .. dests .. " (" .. cityDests .. " city-mapped, " .. transient .. " transient)")
  local plan = NS.Model and NS.Model.GetCurrentSearch and NS.Model.GetCurrentSearch()
  if plan then
    local done = 0
    for _, step in ipairs(plan.steps or {}) do
      if NS.Model.StepStatus(step).searchedAt then done = done + 1 end
    end
    local nextStep = NS.Model.NextStep(plan)
    NS.Print("  current search: " .. tostring(plan.townName or plan.zoneName) .. " (" .. tostring(plan.kind)
      .. "), " .. done .. "/" .. #(plan.steps or {}) .. " steps searched, next: "
      .. tostring(nextStep and nextStep.label or "none"))
  else
    NS.Print("  current search: none")
  end
  local capitals, indexed = 0, 0
  for zoneName, towns in pairs(NS.Settlements or {}) do
    for _, town in ipairs(towns) do
      if town.city then
        capitals = capitals + 1
        if NS.Maps and NS.Maps.ZoneID(zoneName) then indexed = indexed + 1 end
      end
    end
  end
  NS.Print("  capital zones in the map index: " .. indexed .. "/" .. capitals)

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
  if NS.Widgets and NS.Widgets.ResolvedIcons then
    for label, how in pairs(NS.Widgets.ResolvedIcons) do
      NS.Print("  row icon " .. label .. ": " .. tostring(how))
    end
  end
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


-- File probe: resolves every texture path we use and lists the file ids a map would load,
-- WITHOUT loading anything. Used to match a crash log's "Async Reading: FileData ID".
NS.TEXTURE_PATHS = {
  "Interface\\Buttons\\UI-Common-MouseHilight",
  "Interface\\Buttons\\UI-MinusButton-Up",
  "Interface\\Buttons\\UI-OptionsButton",
  "Interface\\Buttons\\UI-PlusButton-Up",
  "Interface\\Buttons\\WHITE8x8",
  "Interface\\CharacterFrame\\TempPortraitAlphaMask",
  "Interface\\DialogFrame\\UI-DialogBox-Background",
  "Interface\\DialogFrame\\UI-DialogBox-Border",
  "Interface\\FriendsFrame\\StatusIcon-Away",
  "Interface\\FriendsFrame\\StatusIcon-Offline",
  "Interface\\FriendsFrame\\StatusIcon-Online",
  "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES",
  "Interface\\GossipFrame\\GossipGossipIcon",
  "Interface\\Icons\\INV_Misc_GroupNeedMore",
  "Interface\\Icons\\INV_Scroll_03",
  "Interface\\Icons\\Spell_Arcane_TeleportIronForge",
  "Interface\\Minimap\\MiniMap-TrackingBorder",
  "Interface\\Minimap\\Tracking\\Innkeeper",
  "Interface\\Minimap\\UI-Minimap-Background",
  "Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight",
  "Interface\\QuestFrame\\UI-QuestTitleHighlight",
  "Interface\\Tooltips\\UI-Tooltip-Background",
  "Interface\\Tooltips\\UI-Tooltip-Border",
  "Interface\\Icons\\Spell_Arcane_PortalStormwind"
}

function NS.ProbeFiles(mapID, needle)
  needle = tonumber(needle)
  local function flag(id) return (needle and tonumber(id) == needle) and "  <== MATCH" or "" end
  NS.Print("--- file probe (needle " .. tostring(needle) .. ") ---")
  if type(GetFileIDFromPath) == "function" then
    for _, path in ipairs(NS.TEXTURE_PATHS) do
      local ok, id = pcall(GetFileIDFromPath, path)
      NS.Print("  " .. path .. " -> " .. tostring(ok and id) .. flag(ok and id))
    end
  else
    NS.Print("  GetFileIDFromPath is not available")
  end
  mapID = tonumber(mapID) or (NS.MapView and NS.MapView.canvas and NS.MapView.canvas.mapID) or 947
  local artID = C_Map and C_Map.GetMapArtID and select(2, pcall(C_Map.GetMapArtID, mapID))
  NS.Print("  map " .. tostring(mapID) .. " artID " .. tostring(artID))
  if C_Map and C_Map.GetMapArtLayerTextures then
    local ok, tex = pcall(C_Map.GetMapArtLayerTextures, mapID, 1)
    local ids = {}
    for _, id in ipairs((ok and tex) or {}) do ids[#ids + 1] = tostring(id) .. flag(id) end
    NS.Print("  art tiles: " .. table.concat(ids, " "))
  end
  if C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures then
    local ok, list = pcall(C_MapExplorationInfo.GetExploredMapTextures, mapID)
    local ids = {}
    for _, info in ipairs((ok and list) or {}) do
      for _, id in ipairs(info.fileDataIDs or {}) do ids[#ids + 1] = tostring(id) .. flag(id) end
    end
    NS.Print("  explored pieces: " .. #ids .. " ids " .. table.concat(ids, " "))
  end
  local pieces = NS.MapReveal and artID and NS.MapReveal[artID]
  local n, hit = 0, {}
  for _, v in pairs(pieces or {}) do
    for id in tostring(v):gmatch("%d+") do
      n = n + 1
      if needle and tonumber(id) == needle then hit[#hit + 1] = id end
    end
  end
  NS.Print("  reveal table ids: " .. n .. (#hit > 0 and ("  <== MATCH " .. table.concat(hit, ",")) or ""))
  NS.Print("--- end probe ---")
end

-- Slash commands ----------------------------------------------------------------------

local function PrintHelp()
  NS.Print("/inn (or /innlight) - open or close the window")
  NS.Print("/inn api - print API diagnostics")
  NS.Print("/inn demo - toggle demo hosts")
  NS.Print("/inn status - print listing / connection / host status")
  NS.Print("/inn share on|off - share where you rest so mages can teleport to you")
  NS.Print("/inn scan <zone or town> - search that zone or town for players (one /who)")
  NS.Print("/inn compact - switch between the compact and the full window")
  NS.Print("/inn minimap - show or hide the minimap button")
  NS.Print("/inn trip - print the current trip (requested, invited, party, cast, summoned, arrived)")
  NS.Print("/inn cancel - cancel the current trip")
  NS.Print("/inn debug - toggle debug chatter")
  NS.Print("/inn mapdebug - print map canvas internals")
  NS.Print("/inn probe [mapID] [fileID] - list file ids a map would load, flag a match")
  NS.Print("/inn maps <name> - search the zone index (e.g. /inn maps zephras)")
  NS.Print("/inn help - show this message")
end

local function PrintStatus()
  local status = (NS.Network and NS.Network.Status and NS.Network.Status()) or {}
  local listedWhy = status.listedWhy and (" (" .. tostring(status.listedWhy) .. ")") or ""
  local connectedWhy = status.connectedWhy and (" (" .. tostring(status.connectedWhy) .. ")") or ""
  NS.Print("sharing location: " .. tostring(NS.db and NS.db.shareLocation))
  NS.Print("listed: " .. tostring(status.listed) .. listedWhy)
  NS.Print("connected: " .. tostring(status.connected) .. connectedWhy)
  NS.Print("online: " .. tostring(status.online or 0) .. ", hosts shown: " .. tostring(status.hosts or 0))
end

local function PrintTrip()
  local trip = NS.Trip and NS.Trip.Status and NS.Trip.Status()
  if not trip then
    NS.Print("no trip under way")
    return
  end
  local label = (NS.Trip.Label and NS.Trip.Label(trip.state)) or tostring(trip.state)
  local ago = trip.since and (", " .. math.max(0, time() - trip.since) .. "s ago") or ""
  local detail = trip.detail and (" (" .. tostring(trip.detail) .. ")") or ""
  NS.Print("trip to " .. tostring(trip.host) .. ": " .. label .. detail .. " [" .. tostring(trip.source) .. ago .. "]")
  if trip.unit and NS.Trip.CanTeleportTo then
    local ok, why = NS.Trip.CanTeleportTo(trip.host)
    NS.Print("  scroll: " .. (ok and "ready" or tostring(NS.Trip.Explain(why) or why)))
  end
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
  elseif cmd == "maps" then
    if NS.Maps and NS.Maps.Dump then NS.Maps.Dump(rest) end
  elseif cmd == "probe" then
    local a, b = (rest or ""):match("^(%S*)%s*(%S*)")
    NS.ProbeFiles(a ~= "" and a or nil, b ~= "" and b or nil)
  elseif cmd == "debug" then
    if NS.db then
      NS.db.debug = not NS.db.debug
      NS.Print("debug " .. (NS.db.debug and "on" or "off"))
    end
  elseif cmd == "share" then
    rest = (rest or ""):lower()
    if rest == "on" or rest == "off" then
      local on = (rest == "on")
      if NS.Network and NS.Network.SetShare then
        NS.Network.SetShare(on) -- saves db.shareLocation and fires NETWORK_STATUS
      elseif NS.db then
        NS.db.shareLocation = on
      end
      NS.Print("location sharing " .. rest)
    else
      NS.Print("usage: /inn share on|off")
    end
  elseif cmd == "compact" then
    local on = not (NS.db and NS.db.compact)
    if NS.Window and NS.Window.SetCompact then
      NS.Window.SetCompact(on) -- saves db.compact; re-lays the window out if it exists
      if not NS.Window.IsShown() then NS.Window.Show() end
    end
    NS.Print(on and "compact window" or "full window")
  elseif cmd == "minimap" then
    if NS.MinimapButton and NS.MinimapButton.Toggle then NS.MinimapButton.Toggle() end
  elseif cmd == "scan" then
    -- A typed slash command runs inside the Enter key press, so SendWho is allowed here.
    -- One /who only: a whole-zone search plan is walked click by click in the window.
    if not NS.Scan or not NS.Scan.Resolve then
      NS.Print("searching is not available")
    elseif rest == "" then
      NS.Print("usage: /inn scan <zone or town>")
    else
      local zoneID, _, townName = NS.Scan.Resolve(rest)
      if zoneID then
        -- Build the window (its handlers must exist), send the /who inside this Enter key
        -- press through the window's handler, and only then show the window: Show joins
        -- the network channel, which must not come between the key press and SendWho.
        if NS.Window and NS.Window.Create then NS.Window.Create() end
        NS.Events:Fire("SEARCH_REQUESTED", zoneID, townName)
        if NS.Window and NS.Window.Show then NS.Window.Show() end
      else
        NS.Print("unknown zone or town: \"" .. rest .. "\"")
      end
    end
  elseif cmd == "trip" then
    PrintTrip()
  elseif cmd == "cancel" then
    local ok = NS.Trip and NS.Trip.Cancel and NS.Trip.Cancel("cancelled")
    NS.Print(ok and "trip cancelled" or "no trip to cancel")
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
