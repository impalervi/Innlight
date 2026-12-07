local ADDON, NS = ...

-- Main window (spec 5): ButtonFrameTemplate shell with the innkeeper portrait, the map in
-- the template's Inset on the left, a quest-log style sidebar on the right (list + detail,
-- or settings), status, the scrolls carried and the gear in the bottom button bar (the
-- version shows only in the Settings pane's About block). The
-- Compact/Full switch is the world map's own maximize / minimize button beside the close
-- button (MaximizeMinimizeButtonFrameTemplate), else a button in the bottom bar.
-- Compact mode (db.compact) re-lays the same window out at 360x480 without the map: the
-- sidebar fills the width and the list gives way to the destination (with a map preview)
-- once one is opened. The window lives in the MEDIUM strata, unclamped: other panels can
-- cover it, a click raises it, and it may hang partly off screen. While Blizzard's world map
-- is open (it sits higher) the window takes the map's strata when shown, opened from a map
-- disc or clicked, and goes back to MEDIUM when hidden.
NS.Window = NS.Window or {}

local W = NS.Widgets

local FULL_W, FULL_H = 1000, 640
local COMPACT_W, COMPACT_H = 360, 480
local SIDEBAR_W = 300
local GAP = 4
local LIST_SHARE = 0.5 -- full mode: destinations and players split the sidebar evenly
local REACHABLE = 40   -- px of the title bar that must stay on screen
local SCROLL_ITEM = NS.SCROLL_ITEM or 213548 -- Scroll of Liminal Passage
local SCROLL_ICON = 20

-- Geometry of the two shells: ButtonFrameTemplate's own insets, or the dialog-box fallback.
local NATIVE = { left = 4, right = 6, top = 24, mapTop = 60, bottom = 26, barBottom = 3, crumbLeft = 64, dragRight = 28 }
local FALLBACK = { left = 12, right = 12, top = 38, mapTop = 64, bottom = 36, barBottom = 12, crumbLeft = 18, dragRight = 40 }

local frame, L = nil, nil
local ui = {}                -- built parts the layout moves around
local compactDetail = false  -- compact mode: a destination is open below the header
local settingsOpen = false   -- the sidebar shows Settings instead of the list and the detail
local syncingMode = false    -- set while the title-bar switch is made to match db.compact
local statusText, statusDot, statusHit = nil, nil, nil
local scanNote, scanNoteToken = nil, 0

local CONNECTED_WHY = {
  slots = "no free chat slot",
  idle = "idle",
  password = "channel password",
  banned = "banned from the channel",
  left = "left the channel",
  nolib = "library missing",
  error = "error",
}

local SCAN_FAILED_TEXT = {
  noapi = "/who unavailable",
  nozone = "not a zone",
}

local STATUS_TIP_NETWORK = "Players running Innlight or a compatible add-on, resting at an inn or "
  .. "city right now. They can be reached with Passage."
local STATUS_TIP_SCANNED = "Scanned players come from /who."

local function DB()
  return NS.db or NS.DEFAULTS
end

local function IsCompact()
  return DB().compact and true or false
end

local function NetStatus()
  return (NS.Network and NS.Network.Status and NS.Network.Status()) or {}
end

local function ScanStatus()
  if not NS.Scan or not NS.Scan.Status then return nil end
  local ok, status = pcall(NS.Scan.Status)
  return ok and type(status) == "table" and status or nil
end

-- Status bar ---------------------------------------------------------------------------------

-- Innlight users online (the network's count), else the hosts the model knows.
local function OnlineCount(status)
  local n = tonumber(status.online)
  if n then return n end
  return (NS.Model and NS.Model.CountHosts and NS.Model.CountHosts()) or 0
end

-- "1 Liminal Network player online", "3 Liminal Network players online".
local function NetworkPlayers(n)
  return n == 1 and "1 Liminal Network player online" or (tostring(n) .. " Liminal Network players online")
end

-- Hovering the status text: who the network players are, and what scanned players are not.
local function ShowStatusTooltip(owner)
  if not GameTooltip then return end
  GameTooltip:SetOwner(owner, "ANCHOR_TOP")
  GameTooltip:SetText(NetworkPlayers(OnlineCount(NetStatus())), 1, 1, 1)
  GameTooltip:AddLine(STATUS_TIP_NETWORK, 0.62, 0.62, 0.62, true)
  GameTooltip:AddLine(STATUS_TIP_SCANNED, 0.62, 0.62, 0.62, true)
  GameTooltip:Show()
end

local function RefreshStatusBar()
  if not statusText then return end
  local status = NetStatus()
  local why = status.connectedWhy
  local label, state
  if status.connected then
    -- The same line in both window sizes (cut short when the compact bar is too narrow).
    label = "Connected · " .. NetworkPlayers(OnlineCount(status))
    state = "ok"
  elseif why == nil or why == "joining" then
    -- Grey while joining: the amber away icon reads as a clock.
    label, state = "Connecting...", "off"
  else
    label, state = "Not connected (" .. (CONNECTED_WHY[why] or tostring(why)) .. ")", "off"
  end
  statusDot:SetState(state)

  local scan = ScanStatus()
  if scan and scan.busy then
    -- The town of a town search ("Searching Booty Bay…"), else the zone (a capital's too).
    statusText:SetText("Searching " .. tostring(W.StatusTown(scan) or scan.zoneName or "zone") .. "…")
  elseif scanNote then
    statusText:SetText(scanNote)
  else
    statusText:SetText(label)
  end

  -- The tooltip area covers the dot and the text as drawn (the text may be cut short).
  if statusHit then
    local shown, room = statusText:GetStringWidth() or 0, statusText:GetWidth() or 0
    if room > 1 then shown = math.min(shown, room) end
    statusHit:SetWidth(18 + math.ceil(shown))
    if GameTooltip and GameTooltip:IsShown() and type(GameTooltip.IsOwned) == "function"
        and GameTooltip:IsOwned(statusHit) then
      ShowStatusTooltip(statusHit)
    end
  end
end

-- A transient line in the status bar (scan results), back to the connection line after.
local function ShowScanNote(text, seconds)
  scanNoteToken = scanNoteToken + 1
  scanNote = text
  RefreshStatusBar()
  if C_Timer and C_Timer.After then
    local token = scanNoteToken
    C_Timer.After(seconds or 6, function()
      if token ~= scanNoteToken then return end
      scanNote = nil
      RefreshStatusBar()
    end)
  end
end

-- Shell ---------------------------------------------------------------------------------------

local function SetTitle(f, text)
  if type(f.SetTitle) == "function" and pcall(f.SetTitle, f, text) then return end
  local fs = f.TitleText or (f.TitleContainer and f.TitleContainer.TitleText)
  if fs and fs.SetText then
    fs:SetText(text)
    return
  end
  fs = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  fs:SetPoint("TOP", f, "TOP", 0, -16)
  fs:SetText(text)
end

local function PortraitTexture(f)
  if type(f.GetPortrait) == "function" then
    local ok, tex = pcall(f.GetPortrait, f)
    if ok and tex then return tex end
  end
  return (f.PortraitContainer and f.PortraitContainer.portrait) or f.portrait
end

-- Returns true when a portrait is shown.
local function SetPortrait(f)
  local tex = PortraitTexture(f)
  local done = type(f.SetPortraitToAsset) == "function" and pcall(f.SetPortraitToAsset, f, W.ADDON_ICON or W.INNKEEPER)
  if not done and tex and tex.SetTexture then
    done = pcall(tex.SetTexture, tex, W.ADDON_ICON or W.INNKEEPER)
  end
  if not done then
    if type(ButtonFrameTemplate_HidePortrait) == "function" then pcall(ButtonFrameTemplate_HidePortrait, f) end
    return false
  end
  -- The innkeeper icon is transparent around the mug: put the minimap's own dark disc behind
  -- it so the game world does not show through the portrait ring.
  if tex and tex.GetParent and tex.GetDrawLayer then
    local layer, sub = tex:GetDrawLayer()
    local disc = tex:GetParent():CreateTexture(nil, layer or "ARTWORK", nil, math.max(-8, (sub or 0) - 1))
    W.SetSmoothTexture(disc, W.MINIMAP_DISC)
    disc:SetAllPoints(tex)
  end
  return true
end

local function CreateShell()
  local ok, f = pcall(CreateFrame, "Frame", "InnlightFrame", UIParent, "ButtonFrameTemplate")
  if ok and f then
    if not f.Inset then f.Inset = W.Inset(f) end
    SetTitle(f, "Innlight")
    local hasPortrait = SetPortrait(f)
    local geometry = {}
    for k, v in pairs(NATIVE) do geometry[k] = v end
    if not hasPortrait then geometry.crumbLeft = 14 end
    NS.Window.shell = "ButtonFrameTemplate"
    return f, geometry
  end

  -- Fallback: classic dialog box, own title, close button and inset.
  f = W.Make("Frame", UIParent, "InnlightFrame", "BackdropTemplate")
  if f.SetBackdrop then
    pcall(f.SetBackdrop, f, {
      bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
      edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
      tile = true, tileSize = 32, edgeSize = 32,
      insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
  end
  SetTitle(f, "Innlight")
  local close = W.Make("Button", f, nil, "UIPanelCloseButton")
  close:SetSize(32, 32)
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
  close:SetScript("OnClick", function() NS.Window.Hide() end)
  f.CloseButton = close
  f.Inset = W.Inset(f)
  NS.Window.shell = "fallback"
  return f, FALLBACK
end

local function SavePosition()
  local db = DB()
  db.window = db.window or {}
  db.window.x, db.window.y = frame:GetLeft(), frame:GetBottom()
end

-- The window may hang off any edge, but its title bar stays within reach: when it would be
-- lost (above the top, below the bottom, or all but a sliver past a side), it is nudged back
-- just enough.
local function KeepReachable()
  local left, right, top = frame:GetLeft(), frame:GetRight(), frame:GetTop()
  local screenW, screenH = UIParent:GetWidth(), UIParent:GetHeight()
  if not (left and right and top and screenW and screenH) then return end
  local dx, dy = 0, 0
  if right < REACHABLE then
    dx = REACHABLE - right
  elseif left > screenW - REACHABLE then
    dx = screenW - REACHABLE - left
  end
  if top > screenH then
    dy = screenH - top
  elseif top < REACHABLE then
    dy = REACHABLE - top
  end
  if dx == 0 and dy == 0 then return end
  frame:ClearAllPoints()
  frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left + dx, top + dy)
  SavePosition()
end

-- Strata ----------------------------------------------------------------------------------------
-- MEDIUM normally. Blizzard's world map sits higher (HIGH), so while it is open the window
-- takes the map's strata and is raised to the top of it: shown, opened from a disc
-- (OpenCompactAt) or clicked while still under the map. Both are top-level frames there, so
-- a click raises either. Hidden, the window goes back to MEDIUM. The embedded map's canvas
-- tree carries its own explicit strata and is realigned on every change
-- (NS.MapView.AlignStrata), so it never ends up behind the window.

-- Focus-driven stacking. Other add-on windows mostly live in HIGH; Blizzard's panels (and
-- Hearth & Seek) in MEDIUM, where "click brings to front" only works within one layer. So:
-- a click inside this window lifts it to FOCUS_STRATA (or the open world map's layer) and
-- raises it; a click anywhere else drops it back to BASE_STRATA. The focused window wins.
local BASE_STRATA = "MEDIUM"
local FOCUS_STRATA = "HIGH"
local MAP_STRATA_FALLBACK = "HIGH"
local STRATA_RANK = {
  BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6,
  FULLSCREEN_DIALOG = 7, TOOLTIP = 8,
}

-- The strata of Blizzard's world map while it is shown and above ours, else nil.
local function WorldMapStrata()
  local map = WorldMapFrame
  if type(map) ~= "table" or type(map.IsShown) ~= "function" then return nil end
  local okShown, shown = pcall(map.IsShown, map)
  if not okShown or not shown then return nil end
  local ok, strata = pcall(map.GetFrameStrata, map)
  if not ok or not STRATA_RANK[strata] then strata = MAP_STRATA_FALLBACK end
  if STRATA_RANK[strata] <= STRATA_RANK[BASE_STRATA] then return nil end
  return strata
end

local function SetWindowStrata(f, strata)
  if not f then return end
  if f:GetFrameStrata() ~= strata then pcall(f.SetFrameStrata, f, strata) end
  if NS.MapView and type(NS.MapView.AlignStrata) == "function" then
    pcall(NS.MapView.AlignStrata, f:GetFrameStrata())
  end
end

-- The frame under the cursor (GetMouseFoci, else the older GetMouseFocus).
local function MouseFocus()
  local foci = _G.GetMouseFoci
  if type(foci) == "function" then
    local ok, list = pcall(foci)
    return ok and type(list) == "table" and list[1] or nil
  end
  local focus = _G.GetMouseFocus
  if type(focus) == "function" then
    local ok, f = pcall(focus)
    return ok and f or nil
  end
  return nil
end

-- True when the cursor is over the window itself (not over something covering it).
local function MouseInWindow()
  local f = MouseFocus()
  for _ = 1, 40 do
    if type(f) ~= "table" then return false end
    if f == frame or f.innlightWindowChild then return true end -- e.g. the shared Teleport button
    if type(f.GetParent) ~= "function" then return false end
    local ok, parent = pcall(f.GetParent, f)
    if not ok then return false end
    f = parent
  end
  return false
end

-- The strata a focused window should have: the open world map's layer when that is above
-- FOCUS_STRATA, else FOCUS_STRATA.
local function FocusStrata()
  local map = WorldMapStrata()
  if map and (STRATA_RANK[map] or 0) > (STRATA_RANK[FOCUS_STRATA] or 0) then return map end
  return FOCUS_STRATA
end

--- Lifts the window to the focused layer and raises it (shown, or clicked).
function NS.Window.Focus()
  if not frame then return end
  SetWindowStrata(frame, FocusStrata())
  pcall(frame.Raise, frame)
end

-- Every mouse-down decides the stacking: inside the window (or its toast/popups parented
-- to it) -> focus; outside -> back to the base layer so the clicked window shows above.
local clickWatch = nil
local function WatchClicks()
  if clickWatch then return end
  clickWatch = CreateFrame("Frame")
  if not pcall(clickWatch.RegisterEvent, clickWatch, "GLOBAL_MOUSE_DOWN") then return end
  clickWatch:SetScript("OnEvent", function()
    if not frame or not frame:IsVisible() then return end
    if MouseInWindow() then
      NS.Window.Focus()
    elseif frame:GetFrameStrata() ~= BASE_STRATA then
      SetWindowStrata(frame, BASE_STRATA)
    end
  end)
end

-- Map strip: where the map is, like the World Map's navigation bar --------------------------

local function Breadcrumb(mapID)
  if not mapID or not C_Map or not C_Map.GetMapInfo then return "" end
  local cosmic = Enum and Enum.UIMapType and Enum.UIMapType.Cosmic
  local parts, id = {}, mapID
  for _ = 1, 8 do
    local ok, info = pcall(C_Map.GetMapInfo, id)
    if not ok or not info or (cosmic and info.mapType == cosmic) then break end
    table.insert(parts, 1, info.name or "?")
    if not info.parentMapID or info.parentMapID == 0 then break end
    id = info.parentMapID
  end
  if #parts == 0 then return "" end
  local current = table.remove(parts)
  if #parts == 0 then return current end
  return "|cff9d9d9d" .. table.concat(parts, "  >  ") .. "  >  |r" .. current
end

local function CreateMapStrip(f)
  local strip = CreateFrame("Frame", nil, f)
  strip:SetPoint("TOPLEFT", f, "TOPLEFT", L.crumbLeft, -L.top)
  strip:SetPoint("BOTTOMRIGHT", f, "TOPRIGHT", -(L.right + SIDEBAR_W + GAP + 8), -L.mapTop)

  local hint = W.Text(strip, "GameFontDisableSmall")
  hint:SetPoint("RIGHT", strip, "RIGHT", 0, 0)
  hint:SetJustifyH("RIGHT")
  hint:SetText("Click a zone to open it  ·  Right-click to go back")

  local crumb = W.Text(strip, "GameFontNormal")
  crumb:SetPoint("LEFT", strip, "LEFT", 0, 0)
  crumb:SetPoint("RIGHT", hint, "LEFT", -12, 0)

  local lastMapID, elapsed = nil, 1
  strip:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + (dt or 0)
    if elapsed < 0.2 then return end
    elapsed = 0
    local canvas = NS.MapView and NS.MapView.canvas
    if not canvas or type(canvas.GetMapID) ~= "function" then return end
    local ok, mapID = pcall(canvas.GetMapID, canvas)
    if ok and mapID ~= lastMapID then
      lastMapID = mapID
      crumb:SetText(Breadcrumb(mapID))
    end
  end)
  return strip
end

-- Sidebar ---------------------------------------------------------------------------------------

-- `f` is the window (the one being built, else the module's).
local function LayoutSidebar(f)
  f = f or frame
  local compact = IsCompact()
  local sidebar, browse = ui.sidebar, ui.browse
  local listInset, detailInset = ui.listInset, ui.detailInset
  local settingsInset = ui.settingsInset

  sidebar:ClearAllPoints()
  if compact then
    sidebar:SetPoint("TOPLEFT", f, "TOPLEFT", L.left, -L.mapTop)
    sidebar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -L.right, L.bottom)
  else
    sidebar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -L.right, -L.top)
    sidebar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -L.right, L.bottom)
    sidebar:SetWidth(SIDEBAR_W)
  end

  -- Settings: one inset over the whole sidebar in either layout, above everything browse
  -- holds; browse is hidden while it shows.
  settingsInset:ClearAllPoints()
  settingsInset:SetPoint("TOPLEFT", sidebar, "TOPLEFT", 0, 0)
  settingsInset:SetPoint("BOTTOMRIGHT", sidebar, "BOTTOMRIGHT", 0, 0)
  settingsInset:SetShown(settingsOpen)
  browse:SetShown(not settingsOpen)

  -- Full: destinations on top (40%), the destination and its players below (60%). Compact:
  -- the list, or the open destination in its place (the search box stays, it lives in
  -- `browse`).
  listInset:ClearAllPoints()
  detailInset:ClearAllPoints()
  if not compact then
    local listH = math.floor((FULL_H - L.top - L.bottom) * LIST_SHARE + 0.5)
    listInset:SetPoint("TOPLEFT", browse, "TOPLEFT", 0, 0)
    listInset:SetPoint("TOPRIGHT", browse, "TOPRIGHT", 0, 0)
    listInset:SetHeight(listH)
    detailInset:SetPoint("TOPLEFT", listInset, "BOTTOMLEFT", 0, -2)
    detailInset:SetPoint("BOTTOMRIGHT", browse, "BOTTOMRIGHT", 0, 0)
    listInset:Show()
    detailInset:Show()
  elseif compactDetail then
    detailInset:SetAllPoints(browse)
    listInset:Hide()
    detailInset:Show()
  else
    listInset:SetAllPoints(browse)
    listInset:Show()
    detailInset:Hide()
  end
end

local function CreateSidebar(f)
  local sidebar = CreateFrame("Frame", nil, f)

  -- Browse: list inset on top, detail inset below.
  local browse = CreateFrame("Frame", nil, sidebar)
  browse:SetAllPoints(sidebar)

  local listInset = W.Inset(browse)
  local detailInset = W.Inset(browse)

  NS.ListView.Create(listInset, browse)
  NS.DetailView.Create(detailInset)

  -- Settings: one inset over the whole sidebar (anchored and shown by LayoutSidebar), drawn
  -- above the search layer browse holds.
  local settingsInset = W.Inset(sidebar)
  settingsInset:SetFrameLevel(browse:GetFrameLevel() + 10)
  settingsInset:Hide()
  NS.Settings.Create(settingsInset)

  ui.sidebar, ui.browse, ui.listInset, ui.detailInset = sidebar, browse, listInset, detailInset
  ui.settingsInset = settingsInset

  local function ShowSettings(on)
    settingsOpen = on and true or false
    if settingsOpen and NS.ListView and NS.ListView.ClosePopups then NS.ListView.ClosePopups() end
    LayoutSidebar()
    W.Sound(on and "IG_MAINMENU_OPTION_CHECKBOX_ON" or "IG_MAINMENU_OPTION_CHECKBOX_OFF")
  end
  NS.Settings.OnBack = function() ShowSettings(false) end
  function NS.Window.ToggleSettings() ShowSettings(not settingsOpen) end
end

-- Compact / Full switch ----------------------------------------------------------------------------

-- Puts the title-bar switch in the current mode (full window: maximized, the minimize button
-- showing; compact: minimized, the maximize button showing) without running its callbacks:
-- the template's own skip-callback form, Minimize(true) / Maximize(true), which also sets
-- the template's minimized state (the look setters alone left that state behind, so the
-- first click after a build in compact mode did nothing), with the callbacks muted as well
-- (syncingMode); else the look setters; else the two buttons by hand.
local function SyncModeSwitch()
  local btn = ui.modeSwitch
  if not btn then return end
  local compact = IsCompact()
  syncingMode = true
  local act = compact and btn.Minimize or btn.Maximize
  local done = type(act) == "function" and pcall(act, btn, true)
  if not done then
    local look = compact and btn.SetMinimizedLook or btn.SetMaximizedLook
    done = type(look) == "function" and pcall(look, btn)
  end
  syncingMode = false
  local maxB, minB = btn.MaximizeButton, btn.MinimizeButton
  if not done or maxB:IsShown() == minB:IsShown() then
    maxB:SetShown(compact)
    minB:SetShown(not compact)
  end
end

-- The world map's maximize / minimize pair (MaximizeMinimizeButtonFrameTemplate), left of the
-- close button: maximize opens the full window, minimize the compact one. nil when the
-- template, its two buttons or the close button are missing (the bottom bar then gets a
-- Compact/Full button instead).
local function CreateModeSwitch(f)
  local close = f.CloseButton
  if not close then return nil end
  local ok, btn = pcall(CreateFrame, "Frame", nil, f, "MaximizeMinimizeButtonFrameTemplate")
  if not ok or not btn then return nil end
  local maxB, minB = btn.MaximizeButton, btn.MinimizeButton
  if type(maxB) ~= "table" or type(minB) ~= "table" or type(maxB.SetShown) ~= "function"
      or type(minB.SetShown) ~= "function" then
    btn:Hide()
    return nil
  end

  -- Which of the mixin's methods this client has, for /inn debug.
  local methods = {}
  for _, name in ipairs({ "SetOnMaximizedCallback", "SetOnMinimizedCallback", "Maximize", "Minimize",
      "SetMaximizedLook", "SetMinimizedLook", "IsMinimized" }) do
    if type(btn[name]) == "function" then methods[#methods + 1] = name end
  end
  NS.Window.modeSwitchMethods = table.concat(methods, ", ")

  -- Only a click on the switch changes the mode: a call the template makes by itself (on
  -- show, from a CVar) is undone a frame later, once its own look update is done. Only one
  -- of the pair shows, so a click always means the other mode, even should the template
  -- report the mode the window is already in; the look is re-applied a frame after the
  -- template's own look update.
  local function Follow()
    if syncingMode then return end
    if not (btn:IsMouseOver() or maxB:IsMouseOver() or minB:IsMouseOver()) then
      if C_Timer and C_Timer.After then C_Timer.After(0, SyncModeSwitch) end
      return
    end
    NS.Window.SetCompact(not IsCompact())
    if C_Timer and C_Timer.After then C_Timer.After(0, SyncModeSwitch) end
  end
  local function ToFull() Follow() end
  local function ToCompact() Follow() end
  local wired = type(btn.SetOnMaximizedCallback) == "function" and type(btn.SetOnMinimizedCallback) == "function"
    and pcall(btn.SetOnMaximizedCallback, btn, ToFull) and pcall(btn.SetOnMinimizedCallback, btn, ToCompact)
  if not wired then
    -- No callback setters: follow the clicks themselves (after the template's own handler).
    maxB:HookScript("OnClick", ToFull)
    minB:HookScript("OnClick", ToCompact)
  end

  btn:ClearAllPoints()
  btn:SetPoint("RIGHT", close, "LEFT", 0, 0)
  W.Tooltip(maxB, "Full window", "Back to the map and the side panel.")
  W.Tooltip(minB, "Compact window", "A small window without the map: search, pick, travel. Also /inn compact.")
  -- The template's own OnShow may set its look from a CVar: put ours back after it.
  btn:HookScript("OnShow", SyncModeSwitch)
  -- In the saved mode from the start, so the very first click switches.
  ui.modeSwitch = btn
  SyncModeSwitch()
  return btn
end

-- Bottom bar ------------------------------------------------------------------------------------

-- Scrolls of Liminal Passage in the bags (NS.Platform.ScrollCount, else the item count).
local function ScrollCount()
  if NS.Platform and type(NS.Platform.ScrollCount) == "function" then
    local ok, n = pcall(NS.Platform.ScrollCount)
    if ok and tonumber(n) then return tonumber(n) end
  end
  if C_Item and type(C_Item.GetItemCount) == "function" then
    local ok, n = pcall(function() return tonumber(C_Item.GetItemCount(SCROLL_ITEM)) end)
    if ok and n then return n end
  end
  return 0
end

-- The scroll's bag icon and how many are carried ("x3"); hovering shows the item's own
-- tooltip and what the scroll is for.
local function CreateScrollInfo(bar)
  local box = CreateFrame("Frame", nil, bar)
  box:SetSize(SCROLL_ICON + 24, SCROLL_ICON)
  box:EnableMouse(true)

  local icon = box:CreateTexture(nil, "ARTWORK")
  icon:SetSize(SCROLL_ICON, SCROLL_ICON)
  icon:SetPoint("LEFT", box, "LEFT", 0, 0)
  local count = W.Text(box, "GameFontHighlightSmall")
  local resolved = nil

  function box.Refresh()
    if not resolved then
      -- The item icon may only resolve once the client knows the item: retried until then.
      resolved = W.ApplyIconSpec(icon, W.ICON_SCROLL)
      W.ResolvedIcons[W.ICON_SCROLL.label] = resolved or "label"
      icon:SetShown(resolved ~= nil)
      count:ClearAllPoints()
      if resolved then
        count:SetPoint("LEFT", icon, "RIGHT", 3, 0)
      else
        count:SetPoint("LEFT", box, "LEFT", 0, 0)
      end
    end
    local n = ScrollCount()
    count:SetText((resolved and "" or "Scrolls ") .. "x" .. tostring(n))
    if resolved then pcall(icon.SetDesaturated, icon, n < 1) end
    box:SetWidth((resolved and (SCROLL_ICON + 3) or 0) + math.ceil(count:GetStringWidth() or 0))
  end

  box:SetScript("OnEnter", function(self)
    if not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    local shown = type(GameTooltip.SetItemByID) == "function"
      and pcall(GameTooltip.SetItemByID, GameTooltip, SCROLL_ITEM)
    if not shown or (type(GameTooltip.NumLines) == "function" and GameTooltip:NumLines() == 0) then
      GameTooltip:SetText("Scroll of Liminal Passage", 1, 1, 1)
    end
    GameTooltip:AddLine("Use it on a party member resting at an inn or city to teleport to them.",
      0.62, 0.62, 0.62, true)
    GameTooltip:Show()
  end)
  box:SetScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)

  if not pcall(box.RegisterEvent, box, "BAG_UPDATE_DELAYED") then
    pcall(box.RegisterEvent, box, "BAG_UPDATE")
  end
  box:SetScript("OnEvent", function(self)
    if self:IsVisible() then self.Refresh() end
  end)
  box:SetScript("OnShow", function(self) self.Refresh() end)
  box.Refresh()
  return box
end

local function CreateBottomBar(f)
  local bar = CreateFrame("Frame", nil, f)
  bar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", L.left, L.barBottom)
  bar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -L.right, L.barBottom)
  bar:SetHeight(L.bottom - L.barBottom - 1)

  statusDot = W.StatusDot(bar, 14)
  statusDot:SetPoint("LEFT", bar, "LEFT", 6, 0)
  statusText = W.Text(bar, "GameFontDisableSmall")
  statusText:SetPoint("LEFT", statusDot, "RIGHT", 4, 0)

  -- Mouse area over the dot and the text (a FontString takes no mouse), sized on refresh.
  statusHit = CreateFrame("Frame", nil, bar)
  statusHit:SetPoint("LEFT", statusDot, "LEFT", 0, 0)
  statusHit:SetHeight(18)
  statusHit:SetWidth(18)
  statusHit:EnableMouse(true)
  statusHit:SetScript("OnEnter", ShowStatusTooltip)
  statusHit:SetScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)

  local gear = W.IconButton(bar, W.GEAR, 20)
  gear:SetPoint("RIGHT", bar, "RIGHT", -6, 0)
  gear:SetScript("OnClick", function() NS.Window.ToggleSettings() end)
  W.Tooltip(gear, "Settings")

  -- Only without the title-bar switch: a Compact/Full button left of the gear.
  local modeBtn = nil
  if not ui.modeSwitch then
    modeBtn = W.Button(bar, "Compact", 72, 20)
    modeBtn:SetScript("OnClick", function()
      W.Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
      NS.Window.SetCompact(not IsCompact())
    end)
    W.Tooltip(modeBtn, function()
      if IsCompact() then return "Full window", "Back to the map and the side panel." end
      return "Compact window", "A small window without the map: search, pick, travel. Also /inn compact."
    end)
  end

  ui.gear, ui.modeBtn = gear, modeBtn
  ui.scroll = CreateScrollInfo(bar)
end

-- Modes -------------------------------------------------------------------------------------------

-- `f` is the window (the one being built, else the module's).
local function ApplyMode(f)
  f = f or frame
  if not f then return end
  local compact = IsCompact()

  -- Keep the top-left corner where it is while the window changes size.
  local left, top = f:GetLeft(), f:GetTop()
  f:SetSize(compact and COMPACT_W or FULL_W, compact and COMPACT_H or FULL_H)
  if f:IsShown() and left and top then
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    if f == frame then SavePosition() end
  end

  -- The map is hidden, never destroyed: switching back restores it as it was.
  f.Inset:SetShown(not compact)
  ui.mapArea:SetShown(not compact)
  ui.mapStrip:SetShown(not compact)

  if not compact then compactDetail = false end
  LayoutSidebar(f)
  NS.ListView.SetCompact(compact, f, L)
  NS.DetailView.SetCompact(compact)

  -- Right to left: the gear, the Compact/Full button (only without the title-bar switch), then
  -- the scrolls.
  SyncModeSwitch()
  local anchor, gap = ui.gear, -8
  if ui.modeBtn then
    ui.modeBtn:SetText(compact and "Full" or "Compact")
    ui.modeBtn:ClearAllPoints()
    ui.modeBtn:SetPoint("RIGHT", anchor, "LEFT", -6, 0)
    anchor, gap = ui.modeBtn, -10
  end
  ui.scroll:ClearAllPoints()
  ui.scroll:SetPoint("RIGHT", anchor, "LEFT", gap, 0)
  statusText:ClearAllPoints()
  statusText:SetPoint("LEFT", statusDot, "RIGHT", 4, 0)
  statusText:SetPoint("RIGHT", ui.scroll, "LEFT", -8, 0)
  RefreshStatusBar()
end

--- Switches between the full window and the compact one (also /inn compact).
function NS.Window.SetCompact(on)
  DB().compact = on and true or false
  compactDetail = (on and NS.DetailView.HasSelection and NS.DetailView.HasSelection()) or false
  ApplyMode()
end

--- Compact mode: back from an open destination to the list.
function NS.Window.ShowCompactList()
  if not frame or not IsCompact() then return end
  compactDetail = false
  LayoutSidebar()
end

local function ShowCompactDetail()
  if not frame or not IsCompact() or compactDetail then return end
  compactDetail = true
  LayoutSidebar()
end

--- Called by the search box on typing: in compact mode the list comes back.
function NS.Window.OnSearchTyped()
  if compactDetail then NS.Window.ShowCompactList() end
end

-- Builds every part of the window into the shell `f` (geometry already in L). Any error
-- goes up to NS.Window.Create, which then leaves the module's `frame` unset.
local function Build(f)
  local db = DB()

  f:SetSize(IsCompact() and COMPACT_W or FULL_W, IsCompact() and COMPACT_H or FULL_H)
  -- MEDIUM and top-level: other panels may cover it, a click on it raises it. Unclamped:
  -- it may be dragged partly off screen (KeepReachable keeps the title bar in reach).
  f:SetFrameStrata(BASE_STRATA)
  f:SetToplevel(true)
  f:SetMovable(true)
  f:SetClampedToScreen(false)
  f:EnableMouse(true)
  f:Hide()

  f:ClearAllPoints()
  if db.window and db.window.x and db.window.y then
    f:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", db.window.x, db.window.y)
  else
    f:SetPoint("CENTER")
  end

  if type(UISpecialFrames) == "table" then
    local listed = false
    for _, name in ipairs(UISpecialFrames) do
      if name == "InnlightFrame" then listed = true end
    end
    if not listed then table.insert(UISpecialFrames, "InnlightFrame") end
  end

  -- The Compact/Full switch left of the close button (else a bottom-bar button, below).
  ui.modeSwitch = CreateModeSwitch(f)
  NS.Window.modeSwitch = ui.modeSwitch and "MaximizeMinimizeButtonFrameTemplate" or "bottom bar button"
  NS.Debug("mode switch: " .. NS.Window.modeSwitch
    .. (ui.modeSwitch and (" (" .. tostring(NS.Window.modeSwitchMethods) .. ")") or ""))

  -- Drag by the title area (the close button and the switch stay clickable).
  local dragRight = L.dragRight + (ui.modeSwitch and math.ceil(ui.modeSwitch:GetWidth() or 0) or 0)
  local drag = CreateFrame("Frame", nil, f)
  drag:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
  drag:SetPoint("TOPRIGHT", f, "TOPRIGHT", -dragRight, 0)
  drag:SetHeight(L.top - 2)
  -- Above the template's title/portrait containers, which sit hundreds of levels up.
  local titleLevel = f.TitleContainer and f.TitleContainer:GetFrameLevel() or f:GetFrameLevel()
  drag:SetFrameLevel(titleLevel + 1)
  if ui.modeSwitch then
    -- Over the title bar's art and the drag area, like the close button.
    local closeLevel = f.CloseButton and f.CloseButton:GetFrameLevel() or 0
    ui.modeSwitch:SetFrameLevel(math.max(closeLevel, drag:GetFrameLevel()) + 1)
  end
  drag:EnableMouse(true)
  drag:RegisterForDrag("LeftButton")
  drag:SetScript("OnDragStart", function() f:StartMoving() end)
  drag:SetScript("OnDragStop", function()
    f:StopMovingOrSizing()
    SavePosition()
    KeepReachable()
  end)

  if f.CloseButton then
    f.CloseButton:SetScript("OnClick", function() NS.Window.Hide() end)
  end

  -- Escape (UISpecialFrames) hides the frame directly. IsShown() is still true when only
  -- the whole UI was hidden (Alt+Z), so that case stays silent.
  f:HookScript("OnHide", function()
    f:StopMovingOrSizing()
    if NS.ListView and NS.ListView.search then NS.ListView.search:ClearFocus() end
    if NS.ListView and NS.ListView.ClosePopups then NS.ListView.ClosePopups() end
    if f:IsShown() then return end
    SetWindowStrata(f, BASE_STRATA) -- lifted over the world map while shown: back down
    W.Sound("IG_QUEST_LOG_CLOSE")
    if NS.Network and NS.Network.Release then NS.Network.Release(NS.Window) end
  end)

  -- Map: the template's Inset, cut short of the sidebar; a plain Frame inside for MapView.
  local inset = f.Inset
  inset:ClearAllPoints()
  inset:SetPoint("TOPLEFT", f, "TOPLEFT", L.left, -L.mapTop)
  inset:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -(L.right + SIDEBAR_W + GAP), L.bottom)

  local mapArea = CreateFrame("Frame", nil, inset)
  mapArea:SetPoint("TOPLEFT", inset, "TOPLEFT", 4, -4)
  mapArea:SetPoint("BOTTOMRIGHT", inset, "BOTTOMRIGHT", -4, 4)
  NS.MapView.Create(mapArea)
  ui.mapArea = mapArea

  ui.mapStrip = CreateMapStrip(f)
  CreateSidebar(f)
  CreateBottomBar(f)
  ApplyMode(f)
end

-- The window's own event handlers, registered once the build has succeeded.
local function RegisterEvents()
  -- A search from anywhere (a disc on our map or on Blizzard's world map, /inn scan)
  -- shows its results: an open Settings pane would cover them, so it closes. UI/ListView.lua
  -- registered its handler of this event earlier (during the build), so its /who goes out
  -- first, inside the click, and Settings closes right after; silent (no checkbox sound),
  -- only frames shown or hidden.
  NS.Events:Register("SEARCH_REQUESTED", NS.Window, function()
    if not settingsOpen then return end
    settingsOpen = false
    LayoutSidebar()
  end)
  NS.Events:Register("NETWORK_STATUS", NS.Window, RefreshStatusBar)
  NS.Events:Register("DESTINATIONS_CHANGED", NS.Window, RefreshStatusBar)

  -- Compact mode opens the destination below the header; full mode shows its zone map.
  NS.Events:Register("SELECT_DESTINATION", NS.Window, function(key)
    if key and not NS.DetailView.adopting then ShowCompactDetail() end
  end)
  NS.Events:Register("SELECT_ZONE", NS.Window, function(zoneID)
    ShowCompactDetail()
    if not IsCompact() and zoneID and NS.MapView and NS.MapView.ShowDestination then
      NS.MapView:ShowDestination({ mapID = zoneID })
    end
  end)

  NS.Events:Register("SCAN_STARTED", NS.Window, RefreshStatusBar)
  -- SCAN_FINISHED(zoneID, zoneName, count, capped, found, townName): a town search names the
  -- town ("Searched Booty Bay: 8 players"), a whole-zone one (a capital's too) the zone.
  NS.Events:Register("SCAN_FINISHED", NS.Window, function(zoneID, zoneName, count, capped, ...)
    local town = W.StatusTown({ zoneID = zoneID, townName = select(2, ...) })
    count = tonumber(count) or 0
    local found = count == 0 and "no players" or (count == 1 and "1 player" or (count .. " players"))
    ShowScanNote("Searched " .. tostring(town or zoneName or "zone") .. ": " .. found .. (capped and " (list capped)" or ""), 6)
  end)
  -- Busy and cooldown are no error: the detail panel already says "Searching…" or
  -- "Search again in Ns".
  NS.Events:Register("SCAN_FAILED", NS.Window, function(_, why)
    if why == "busy" or why == "cooldown" then
      RefreshStatusBar()
      return
    end
    ShowScanNote("Search not sent: " .. (SCAN_FAILED_TEXT[why] or tostring(why)), 4)
  end)
end

--- Builds the window once and returns it; later calls return the same window. The whole
--- build runs into a local shell and only a finished one becomes the module's `frame`: on
--- an error it is reported, `frame` stays nil (nil is returned) and the next call retries.
function NS.Window.Create()
  if frame then return frame end
  local ok, built = pcall(function()
    local f, geometry = CreateShell()
    L = geometry
    Build(f)
    return f
  end)
  if not ok or not built then
    local handler = type(geterrorhandler) == "function" and geterrorhandler() or nil -- luacheck: ignore 113
    if handler then
      pcall(handler, built)
    else
      NS.Print("the window could not be built: " .. tostring(built))
    end
    return nil
  end
  frame = built
  RegisterEvents()
  WatchClicks()
  RefreshStatusBar()
  return frame
end

function NS.Window.Show()
  if not NS.Window.Create() then return end
  frame:SetAlpha(0)
  frame:Show()
  NS.Window.Focus() -- shown = focused: HIGH, or the open world map's layer
  KeepReachable()
  W.Sound("IG_QUEST_LOG_OPEN")
  NS.Style.Fade(frame, 1, 0.12)
  if NS.Network and NS.Network.Refresh then NS.Network.Refresh(NS.Window) end
  RefreshStatusBar()
  if ui.scroll then ui.scroll.Refresh() end
end

-- What a disc's click searches: SEARCH_REQUESTED(zoneID, townName|nil, destKey|nil), the
-- same arguments our own map's pins send. A capital is searched by its zone (no town).
local function SearchOf(dest)
  if dest.suggestion then
    return dest.zoneID or dest.mapID, (not dest.city) and dest.town or nil, nil
  end
  if dest.isAggregate then
    local primary = NS.Model and type(NS.Model.PrimaryTown) == "function"
      and NS.Model.PrimaryTown(dest.mapID) or nil
    local town = primary and not primary.city and type(primary.name) == "string" and primary.name or nil
    return dest.mapID, town, nil
  end
  return dest.mapID, (dest.level == "town" and not dest.city) and dest.town or nil, dest.key
end

--- A disc clicked on Blizzard's world map (UI/WorldMapPins.lua): the window opens in compact
--- mode on that place, searched like a pick from the search box. The search goes out first,
--- inside the click (SEARCH_REQUESTED is handled synchronously by UI/ListView.lua), and the
--- window is shown after it: Show joins the network channel, which must not come between the
--- click and SendWho (the same order as /inn scan).
function NS.Window.OpenCompactAt(dest)
  if type(dest) ~= "table" then return end
  if not NS.Window.Create() then return end
  if not IsCompact() then NS.Window.SetCompact(true) end
  local zoneID, townName, destKey = SearchOf(dest)
  if zoneID then NS.Events:Fire("SEARCH_REQUESTED", zoneID, townName, destKey) end
  if not frame:IsShown() then NS.Window.Show() end
  -- Opened from the world map: over it, even when the window was already shown under it.
  NS.Window.Focus()
end

function NS.Window.Hide()
  if frame then frame:Hide() end -- OnHide releases the network
end

function NS.Window.Toggle()
  if frame and frame:IsShown() then
    NS.Window.Hide()
  else
    NS.Window.Show()
  end
end

function NS.Window.IsShown()
  return frame ~= nil and frame:IsShown()
end

-- Visitor toast (host side) ---------------------------------------------------------------
-- VISITOR(kind, name, mage) from Core: a small bordered box near the top centre of the
-- screen for TOAST_SECONDS: "Jaina (Mage 60) is on the way to you" over a grey "Stay at the
-- inn until they arrive" ("coming"), "Jaina arrived", "Jaina is no longer coming". One at a
-- time, a new one replaces the old; a click hides it. Never shown in combat: one arriving
-- then (or one on screen when combat starts) waits for PLAYER_REGEN_ENABLED. Registered at
-- load, so it works without the window ever being opened.

local TOAST_SECONDS = 8
local TOAST_MIN_W, TOAST_MAX_W = 240, 460
local TOAST_FADE_IN, TOAST_FADE_OUT = 0.2, 0.4
local TOAST_OWNER = {}

local toast = nil          -- the frame, built on first use
local toastToken = 0       -- bumps on every show / hide, so stale timers do nothing
local toastShown = nil     -- the entry on screen
local toastPending = nil   -- the latest entry held back by combat

local function ToastCombat()
  if type(InCombatLockdown) == "function" and InCombatLockdown() then return true end
  if type(UnitAffectingCombat) == "function" then
    local ok, fighting = pcall(UnitAffectingCombat, "player")
    if ok and fighting then return true end
  end
  return false
end

-- Text another player sent: a "|" in it cannot start an escape sequence.
local function ToastPlain(s)
  return (tostring(s):gsub("|", "||"))
end

local function ToastAfter(seconds, fn)
  if C_Timer and C_Timer.After then C_Timer.After(seconds, fn) end
end

local HideToast -- defined below; a click on the toast calls it

local function EnsureToast()
  if toast then return toast end
  local f, template = W.Make("Frame", UIParent, nil, "TooltipBorderedFrameTemplate", "InsetFrameTemplate", "BackdropTemplate")
  if template == "BackdropTemplate" or not template then W.ApplyBackdrop(f, 0.92) end
  f:SetFrameStrata("HIGH")
  f:SetClampedToScreen(true)
  f:SetSize(TOAST_MIN_W, 48)
  f:SetPoint("TOP", UIParent, "TOP", 0, -120)
  f:EnableMouse(true)
  f:SetScript("OnMouseUp", function() HideToast(true) end) -- a click closes it

  f.title = W.Text(f, "GameFontNormal")
  f.title:SetJustifyH("CENTER")
  f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -11)
  f.title:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -11)
  f.note = W.Text(f, "GameFontDisableSmall")
  f.note:SetJustifyH("CENTER")
  f.note:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -5)
  f.note:SetPoint("TOPRIGHT", f.title, "BOTTOMRIGHT", 0, -5)

  f:Hide()
  toast = f
  return f
end

HideToast = function(now)
  if not toast or not toast:IsShown() then return end
  toastToken = toastToken + 1
  toastShown = nil
  if now then
    toast:Hide()
    return
  end
  local token = toastToken
  NS.Style.Fade(toast, 0, TOAST_FADE_OUT)
  ToastAfter(TOAST_FADE_OUT + 0.05, function()
    if token == toastToken and toast then toast:Hide() end
  end)
end

local function TextWidth(fs)
  if type(fs.GetUnboundedStringWidth) == "function" then
    local ok, w = pcall(fs.GetUnboundedStringWidth, fs)
    if ok and tonumber(w) then return w end
  end
  return fs:GetStringWidth() or 0
end

-- entry = { title, note (or nil) }
local function ShowToast(entry)
  if ToastCombat() then
    toastPending = entry
    return
  end
  toastPending = nil
  local f = EnsureToast()
  toastToken = toastToken + 1
  local token = toastToken
  toastShown = entry

  f.title:SetText(entry.title)
  f.note:SetText(entry.note or "")
  f.note:SetShown(entry.note ~= nil)
  local width = math.max(TextWidth(f.title), entry.note and TextWidth(f.note) or 0) + 32
  f:SetWidth(math.max(TOAST_MIN_W, math.min(TOAST_MAX_W, math.ceil(width))))
  f:SetHeight(entry.note and 50 or 34)

  f:SetAlpha(0)
  f:Show()
  NS.Style.Fade(f, 1, TOAST_FADE_IN)
  ToastAfter(TOAST_SECONDS, function()
    if token == toastToken then HideToast(false) end
  end)
end

-- "Jaina (Mage 60)": the name in its class colour, then the class and level known.
local function VisitorTitle(name, mage)
  mage = type(mage) == "table" and mage or {}
  local read = NS.Platform and NS.Platform.ReadString
  local full = (read and read(mage.full)) or (type(name) == "string" and name) or nil
  local short = full and NS.Platform.ShortName(full) or "Someone"
  local who = ToastPlain(short)
  local class = type(mage.class) == "string" and mage.class ~= "" and mage.class or nil
  if class then
    local c = NS.Platform.ClassColor(class)
    if c and c.r then
      who = string.format("|cff%02x%02x%02x", math.floor(c.r * 255 + 0.5), math.floor(c.g * 255 + 0.5),
        math.floor(c.b * 255 + 0.5)) .. who .. "|r"
    end
  end
  local parts = {}
  if class then
    local names = type(LOCALIZED_CLASS_NAMES_MALE) == "table" and LOCALIZED_CLASS_NAMES_MALE or {}
    local label = type(names[class]) == "string" and names[class] or (class:lower():gsub("^%l", string.upper))
    parts[#parts + 1] = ToastPlain(label)
  end
  local level = tonumber(mage.level)
  if level then parts[#parts + 1] = tostring(level) end
  return who, (#parts > 0) and (" (" .. table.concat(parts, " ") .. ")") or ""
end

NS.Events:Register("VISITOR", TOAST_OWNER, function(kind, name, mage)
  local who, about = VisitorTitle(name, mage)
  if kind == "coming" then
    ShowToast({ title = who .. about .. " is on the way to you", note = "Stay at the inn until they arrive" })
  elseif kind == "arrived" then
    ShowToast({ title = who .. " arrived" })
  elseif kind == "cancelled" then
    ShowToast({ title = who .. " is no longer coming" })
  end
end)

do
  local events = CreateFrame("Frame")
  events:RegisterEvent("PLAYER_REGEN_DISABLED")
  events:RegisterEvent("PLAYER_REGEN_ENABLED")
  events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_DISABLED" then
      -- Off the screen for the fight; shown again (in full) once it is over.
      if toast and toast:IsShown() then
        toastPending = toastShown or toastPending
        HideToast(true)
      end
    elseif toastPending then
      ShowToast(toastPending)
    end
  end)
end
