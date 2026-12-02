local ADDON, NS = ...

-- Main window (spec 5): ButtonFrameTemplate shell with the innkeeper portrait, the map in
-- the template's Inset on the left, a quest-log style sidebar on the right (list + detail,
-- or settings), status, the Compact/Full switch and the gear in the bottom button bar.
-- Compact mode (db.compact) re-lays the same window out at 360x480 without the map: the
-- sidebar fills the width and the list gives way to the destination (with a map preview)
-- once one is opened.
NS.Window = NS.Window or {}

local W = NS.Widgets

local FULL_W, FULL_H = 1000, 640
local COMPACT_W, COMPACT_H = 360, 480
local SIDEBAR_W = 300
local GAP = 4

-- Geometry of the two shells: ButtonFrameTemplate's own insets, or the dialog-box fallback.
local NATIVE = { left = 4, right = 6, top = 24, mapTop = 60, bottom = 26, barBottom = 3, crumbLeft = 64, dragRight = 28 }
local FALLBACK = { left = 12, right = 12, top = 38, mapTop = 64, bottom = 36, barBottom = 12, crumbLeft = 18, dragRight = 40 }

local frame, L = nil, nil
local ui = {}                -- built parts the layout moves around
local compactDetail = false  -- compact mode: a destination is open below the header
local statusText, statusDot = nil, nil
local hostBtn, hostTooltip = nil, nil
local scanNote, scanNoteToken = nil, 0

-- Why a switched-on host is not visible yet (NS.Network.Status().listedWhy), for the host
-- button's tooltip.
local LISTED_WHY = {
  notresting = "Not resting right now: nobody can see you yet.",
  finder = "Queued in the group finder: nobody can see you until you leave the queue.",
  full = "No room in your group, or you are not its leader: nobody can see you right now.",
  owncode = "Another add-on lists you with its own code, so Innlight stays out of its way.",
  nolib = "The shared network library is missing: nobody can see you.",
  error = "Listing status is unavailable right now.",
}
local LISTED_RULE = "You are listed to other players only while resting at an inn or in a city, "
  .. "because the scroll needs the host to rest."
local LISTED_ICON = "|T" .. W.STATUS.ok .. ":14:14:0:0|t "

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
  busy = "a scan is already running",
  cooldown = "wait a few seconds",
  noapi = "/who unavailable",
  nozone = "not a zone",
}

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

-- Status bar / host button ------------------------------------------------------------------

local function RefreshStatusBar()
  if not statusText then return end
  local status = NetStatus()
  local n = (NS.Model and NS.Model.CountHosts and NS.Model.CountHosts()) or 0
  local hosts = (n == 1) and "1 host" or (tostring(n) .. " hosts")
  local why = status.connectedWhy
  local label, state
  if status.connected then
    label, state = "Connected", "ok"
  elseif why == nil or why == "joining" then
    label, state = "Connecting...", "warn"
  else
    label, state = "Not connected (" .. (CONNECTED_WHY[why] or tostring(why)) .. ")", "off"
  end
  statusDot:SetState(state)

  local scan = ScanStatus()
  if scan and scan.busy then
    statusText:SetText("Scanning " .. tostring(scan.zoneName or "zone") .. "…")
  elseif scanNote then
    statusText:SetText(scanNote)
  else
    statusText:SetText(label .. "  ·  " .. hosts)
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

-- Line 1 the switch, line 2 (grey) the resting rule, line 3 (amber) why a switched-on host
-- is not visible right now.
local function ShowHostTooltip(self)
  if not GameTooltip then return end
  local status = NetStatus()
  local on = DB().listMe and true or false
  GameTooltip:SetOwner(self, "ANCHOR_TOP")
  if on then
    GameTooltip:SetText("Listed as a host", 0.25, 1, 0.25)
  else
    GameTooltip:SetText("Not listed as a host", 1, 1, 1)
  end
  local dim = NS.Theme.dim
  GameTooltip:AddLine(LISTED_RULE, dim[1], dim[2], dim[3], true)
  if on and not status.listed then
    local warn = NS.Theme.warn
    GameTooltip:AddLine(LISTED_WHY[status.listedWhy] or "Not visible to other players right now.",
      warn[1], warn[2], warn[3], true)
  end
  GameTooltip:Show()
end

-- Off: the plain red button. On: the friends-list "online" dot and a green label, a green
-- wash over the button and its highlight locked on, whether or not you are resting yet.
local function RefreshListed()
  if not hostBtn then return end
  local on = DB().listMe and true or false
  if on then
    hostBtn:SetText(LISTED_ICON .. "|cff40ff40Listed as a host|r")
    hostBtn:LockHighlight()
  else
    hostBtn:SetText("List me as a host")
    hostBtn:UnlockHighlight()
  end
  if hostBtn.listedWash then hostBtn.listedWash:SetShown(on) end
  W.RefreshTooltip(hostBtn, hostTooltip)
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
  local done = type(f.SetPortraitToAsset) == "function" and pcall(f.SetPortraitToAsset, f, W.INNKEEPER)
  if not done and tex and tex.SetTexture then
    done = pcall(tex.SetTexture, tex, W.INNKEEPER)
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

-- The host switch: a full-width red button that lights up green while switched on.
local function CreateHostButton(strip)
  hostBtn = W.Button(strip, "List me as a host", 120, 26)
  hostBtn:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
  hostBtn:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, 0)
  -- Additive green wash over the red art, kept 2px inside its rounded edge.
  local wash = hostBtn:CreateTexture(nil, "ARTWORK", nil, 7)
  wash:SetTexture(W.WHITE8X8)
  pcall(wash.SetBlendMode, wash, "ADD")
  wash:SetVertexColor(0.2, 0.9, 0.3, 0.22)
  wash:SetPoint("TOPLEFT", hostBtn, "TOPLEFT", 2, -2)
  wash:SetPoint("BOTTOMRIGHT", hostBtn, "BOTTOMRIGHT", -2, 2)
  wash:Hide()
  hostBtn.listedWash = wash
  hostBtn:SetScript("OnClick", function()
    local db = DB()
    local on = not db.listMe
    db.listMe = on
    if NS.Network and NS.Network.SetOpen then NS.Network.SetOpen(on) end
    W.Sound(on and "IG_MAINMENU_OPTION_CHECKBOX_ON" or "IG_MAINMENU_OPTION_CHECKBOX_OFF")
    NS.Events:Fire("NETWORK_STATUS")
  end)
  hostBtn:HookScript("OnEnter", ShowHostTooltip)
  hostBtn:HookScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)
  hostTooltip = ShowHostTooltip
end

local function LayoutSidebar()
  local compact = IsCompact()
  local sidebar, browse = ui.sidebar, ui.browse
  local listInset, detailInset = ui.listInset, ui.detailInset

  sidebar:ClearAllPoints()
  if compact then
    sidebar:SetPoint("TOPLEFT", frame, "TOPLEFT", L.left, -L.mapTop)
    sidebar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -L.right, L.bottom)
  else
    sidebar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -L.right, -L.top)
    sidebar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -L.right, L.bottom)
    sidebar:SetWidth(SIDEBAR_W)
  end

  listInset:ClearAllPoints()
  detailInset:ClearAllPoints()
  if not compact then
    listInset:SetPoint("TOPLEFT", browse, "TOPLEFT", 0, 0)
    listInset:SetPoint("BOTTOMRIGHT", browse, "BOTTOMRIGHT", 0, NS.DetailView.FULL_HEIGHT + 2)
    detailInset:SetPoint("BOTTOMLEFT", browse, "BOTTOMLEFT", 0, 0)
    detailInset:SetPoint("BOTTOMRIGHT", browse, "BOTTOMRIGHT", 0, 0)
    detailInset:SetHeight(NS.DetailView.FULL_HEIGHT)
    detailInset:Show()
    NS.ListView.SetBodyShown(true)
  elseif compactDetail then
    listInset:SetPoint("TOPLEFT", browse, "TOPLEFT", 0, 0)
    listInset:SetPoint("TOPRIGHT", browse, "TOPRIGHT", 0, 0)
    listInset:SetHeight(NS.ListView.COMPACT_HEADER_HEIGHT)
    detailInset:SetPoint("TOPLEFT", listInset, "BOTTOMLEFT", 0, -2)
    detailInset:SetPoint("BOTTOMRIGHT", browse, "BOTTOMRIGHT", 0, 0)
    detailInset:Show()
    NS.ListView.SetBodyShown(false)
  else
    listInset:SetAllPoints(browse)
    detailInset:Hide()
    NS.ListView.SetBodyShown(true)
  end
end

local function CreateSidebar(f)
  local sidebar = CreateFrame("Frame", nil, f)

  -- Browse: list inset on top, detail inset below.
  local browse = CreateFrame("Frame", nil, sidebar)
  browse:SetAllPoints(sidebar)

  local listInset = W.Inset(browse)
  local detailInset = W.Inset(browse)

  local listFrame = NS.ListView.Create(listInset)
  CreateHostButton(listFrame.strip)
  NS.DetailView.Create(detailInset)

  -- Settings: one inset over the whole sidebar.
  local settingsInset = W.Inset(sidebar)
  settingsInset:SetAllPoints(sidebar)
  NS.Settings.Create(settingsInset)
  settingsInset:Hide()

  local function ShowSettings(on)
    settingsInset:SetShown(on)
    browse:SetShown(not on)
    W.Sound(on and "IG_MAINMENU_OPTION_CHECKBOX_ON" or "IG_MAINMENU_OPTION_CHECKBOX_OFF")
  end
  NS.Settings.OnBack = function() ShowSettings(false) end
  function NS.Window.ToggleSettings() ShowSettings(not settingsInset:IsShown()) end

  ui.sidebar, ui.browse, ui.listInset, ui.detailInset = sidebar, browse, listInset, detailInset
end

-- Bottom bar ------------------------------------------------------------------------------------

local function CreateBottomBar(f)
  local bar = CreateFrame("Frame", nil, f)
  bar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", L.left, L.barBottom)
  bar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -L.right, L.barBottom)
  bar:SetHeight(L.bottom - L.barBottom - 1)

  statusDot = W.StatusDot(bar, 14)
  statusDot:SetPoint("LEFT", bar, "LEFT", 6, 0)
  statusText = W.Text(bar, "GameFontDisableSmall")
  statusText:SetPoint("LEFT", statusDot, "RIGHT", 4, 0)

  local gear = W.IconButton(bar, W.GEAR, 20)
  gear:SetPoint("RIGHT", bar, "RIGHT", -6, 0)
  gear:SetScript("OnClick", function() NS.Window.ToggleSettings() end)
  W.Tooltip(gear, "Settings")

  local modeBtn = W.Button(bar, "Compact", 72, 20)
  modeBtn:SetPoint("RIGHT", gear, "LEFT", -6, 0)
  modeBtn:SetScript("OnClick", function()
    W.Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
    NS.Window.SetCompact(not IsCompact())
  end)
  W.Tooltip(modeBtn, function()
    if IsCompact() then return "Full window", "Back to the map and the side panel." end
    return "Compact window", "A small window without the map: search, pick, ask. Also /inn compact."
  end)

  local version = W.Text(bar, "GameFontDisableSmall")
  version:SetPoint("RIGHT", modeBtn, "LEFT", -8, 0)
  version:SetText("v" .. tostring(NS.ADDON_VERSION))

  ui.modeBtn, ui.version = modeBtn, version
end

-- Modes -------------------------------------------------------------------------------------------

local function ApplyMode()
  if not frame then return end
  local compact = IsCompact()

  -- Keep the top-left corner where it is while the window changes size.
  local left, top = frame:GetLeft(), frame:GetTop()
  frame:SetSize(compact and COMPACT_W or FULL_W, compact and COMPACT_H or FULL_H)
  if frame:IsShown() and left and top then
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    SavePosition()
  end

  -- The map is hidden, never destroyed: switching back restores it as it was.
  frame.Inset:SetShown(not compact)
  ui.mapArea:SetShown(not compact)
  ui.mapStrip:SetShown(not compact)

  if not compact then compactDetail = false end
  LayoutSidebar()
  NS.ListView.SetCompact(compact, frame, L)
  NS.DetailView.SetCompact(compact)

  ui.modeBtn:SetText(compact and "Full" or "Compact")
  ui.version:SetShown(not compact)
  statusText:ClearAllPoints()
  statusText:SetPoint("LEFT", statusDot, "RIGHT", 4, 0)
  statusText:SetPoint("RIGHT", compact and ui.modeBtn or ui.version, "LEFT", -8, 0)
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

--- Builds the window. Safe to call more than once; later calls are ignored.
function NS.Window.Create()
  if frame then return frame end
  local db = DB()

  frame, L = CreateShell()
  frame:SetSize(IsCompact() and COMPACT_W or FULL_W, IsCompact() and COMPACT_H or FULL_H)
  frame:SetFrameStrata("HIGH")
  frame:SetToplevel(true)
  frame:SetMovable(true)
  frame:SetClampedToScreen(true)
  frame:EnableMouse(true)
  frame:Hide()

  frame:ClearAllPoints()
  if db.window and db.window.x and db.window.y then
    frame:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", db.window.x, db.window.y)
  else
    frame:SetPoint("CENTER")
  end

  if type(UISpecialFrames) == "table" then
    table.insert(UISpecialFrames, "InnlightFrame")
  end

  -- Drag by the title area (the close button stays clickable).
  local drag = CreateFrame("Frame", nil, frame)
  drag:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
  drag:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -L.dragRight, 0)
  drag:SetHeight(L.top - 2)
  -- Above the template's title/portrait containers, which sit hundreds of levels up.
  local titleLevel = frame.TitleContainer and frame.TitleContainer:GetFrameLevel() or frame:GetFrameLevel()
  drag:SetFrameLevel(titleLevel + 1)
  drag:EnableMouse(true)
  drag:RegisterForDrag("LeftButton")
  drag:SetScript("OnDragStart", function() frame:StartMoving() end)
  drag:SetScript("OnDragStop", function()
    frame:StopMovingOrSizing()
    SavePosition()
  end)

  if frame.CloseButton then
    frame.CloseButton:SetScript("OnClick", function() NS.Window.Hide() end)
  end

  -- Escape (UISpecialFrames) hides the frame directly. IsShown() is still true when only
  -- the whole UI was hidden (Alt+Z), so that case stays silent.
  frame:HookScript("OnHide", function()
    frame:StopMovingOrSizing()
    if NS.ListView and NS.ListView.search then NS.ListView.search:ClearFocus() end
    if frame:IsShown() then return end
    W.Sound("IG_QUEST_LOG_CLOSE")
    if NS.Network and NS.Network.Release then NS.Network.Release(NS.Window) end
  end)

  -- Map: the template's Inset, cut short of the sidebar; a plain Frame inside for MapView.
  local inset = frame.Inset
  inset:ClearAllPoints()
  inset:SetPoint("TOPLEFT", frame, "TOPLEFT", L.left, -L.mapTop)
  inset:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -(L.right + SIDEBAR_W + GAP), L.bottom)

  local mapArea = CreateFrame("Frame", nil, inset)
  mapArea:SetPoint("TOPLEFT", inset, "TOPLEFT", 4, -4)
  mapArea:SetPoint("BOTTOMRIGHT", inset, "BOTTOMRIGHT", -4, 4)
  NS.MapView.Create(mapArea)
  ui.mapArea = mapArea

  ui.mapStrip = CreateMapStrip(frame)
  CreateSidebar(frame)
  CreateBottomBar(frame)

  NS.Events:Register("NETWORK_STATUS", NS.Window, function()
    RefreshStatusBar()
    RefreshListed()
  end)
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
  NS.Events:Register("SCAN_FINISHED", NS.Window, function(_, zoneName, count, capped)
    count = tonumber(count) or 0
    local found = count == 0 and "no mages" or (count == 1 and "1 mage" or (count .. " mages"))
    ShowScanNote("Scanned " .. tostring(zoneName or "zone") .. ": " .. found .. (capped and " (list capped)" or ""), 6)
  end)
  NS.Events:Register("SCAN_FAILED", NS.Window, function(_, why)
    ShowScanNote("Scan not sent: " .. (SCAN_FAILED_TEXT[why] or tostring(why)), 4)
  end)

  ApplyMode()
  RefreshStatusBar()
  RefreshListed()

  return frame
end

function NS.Window.Show()
  NS.Window.Create()
  frame:SetAlpha(0)
  frame:Show()
  W.Sound("IG_QUEST_LOG_OPEN")
  NS.Style.Fade(frame, 1, 0.12)
  if NS.Network and NS.Network.Refresh then NS.Network.Refresh(NS.Window) end
  RefreshStatusBar()
  RefreshListed()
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
