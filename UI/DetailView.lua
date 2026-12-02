local ADDON, NS = ...

-- Sidebar (bottom): the selected destination and its hosts, then two button sections:
-- actions (Ask / Whisper / Invite, equal widths) and, below a divider, the zone scan (a
-- full-width Scan Zone button over a one-line status). Everything sits in a scroll area
-- (W.ScrollArea). In full mode it fits the panel exactly. In compact mode the panel adds a
-- Back button and two framed sections, MAP (a static preview, UI/MapPreview.lua) and MAGES
-- (the host rows), and scrolls when it is taller than the window.
NS.DetailView = NS.DetailView or {}

local W = NS.Widgets

local HOST_ROW = 16
local MAX_HOSTS = { full = 6, compact = 10 }
local MAX_ROWS = 10
local TOP_PAD, TITLE_H, ZONE_H, HEADING_H = 10, 18, 12, 14
local PREVIEW_H = 150 + 6 -- NS.MapPreview's 300x150 box inside its InsetFrameTemplate
local BUTTON_H, SCAN_H, BUTTON_GAP = 22, 28, 4
local SECTION_GAP, INFO_H, BOTTOM_PAD = 7, 12, 8
-- Left/right offsets of the text, the host rows (or section insets) and the buttons.
local SIDE = {
  full = { text = 12, rows = 6, buttons = 8 },
  compact = { text = 8, rows = 2, buttons = 2 },
}

--- Height of the full-mode panel: title, zone line, six host rows, both button sections.
NS.DetailView.FULL_HEIGHT = TOP_PAD + TITLE_H + 3 + ZONE_H + 6
  + MAX_HOSTS.full * HOST_ROW + 6
  + BUTTON_H + SECTION_GAP + 1 + SECTION_GAP
  + SCAN_H + 3 + INFO_H + BOTTOM_PAD

local selectedDest = nil      -- a model destination, or a synthetic zone entry from a search
local selectedHostIndex = 1
local selectedHostName = nil  -- keeps the picked host across model rebuilds
local compact = false
local quietSelect = false     -- set while we fire SELECT_DESTINATION(nil) ourselves

local function Esc(s)
  return (s or ""):gsub("%%", "%%%%")
end

--- Expands the whisper template for `host` travelling to `dest`. {name} {town} {zone}
--- {tip} placeholders; output capped at 255 bytes (spec 4.1).
function NS.FormatWhisper(host, dest)
  local db = NS.db or NS.DEFAULTS
  local tip = ""
  if db.tipType == "gold" then
    tip = "I'll tip " .. tostring(db.tipGold or 1) .. "g on arrival."
  elseif db.tipType == "text" then
    tip = db.tipText or ""
  end

  local name = NS.Platform.ShortName(host and (host.full or host.name)) or "there"
  local town = (dest and dest.town) or "town"
  local zone = (dest and dest.zone) or "zone"

  local text = db.whisper or NS.DEFAULTS.whisper
  text = text:gsub("{name}", Esc(name)):gsub("{town}", Esc(town)):gsub("{zone}", Esc(zone)):gsub("{tip}", Esc(tip))

  if #text > 255 then text = text:sub(1, 255) end
  return text
end

local function Mages(n)
  return n == 1 and "1 mage" or (tostring(n) .. " mages")
end

local function Capitalized(s)
  return (s:gsub("^%l", string.upper))
end

local function Minutes(t)
  if not t then return nil end
  return math.floor(math.max(0, time() - t) / 60)
end

local function ListedFor(since)
  local m = Minutes(since)
  if not m then return nil end
  if m < 1 then return "just listed" end
  if m < 60 then return "listed " .. m .. "m" end
  return "listed " .. math.floor(m / 60) .. "h"
end

local function ScannedAgo(at)
  local m = Minutes(at)
  if not m then return nil end
  if m < 1 then return "scanned just now" end
  if m < 60 then return "scanned " .. m .. "m ago" end
  return "scanned " .. math.floor(m / 60) .. "h ago"
end

local function CurrentHost()
  if not selectedDest then return nil end
  local hosts = selectedDest.hosts or {}
  return hosts[selectedHostIndex] or hosts[1]
end

local function SendWhisper(text, target)
  if type(SendChatMessage) == "function" then
    return pcall(SendChatMessage, text, "WHISPER", nil, target)
  end
  if C_ChatInfo and type(C_ChatInfo.SendChatMessage) == "function" then
    return pcall(C_ChatInfo.SendChatMessage, text, "WHISPER", nil, target)
  end
  return false
end

local function OpenChat(text)
  if type(ChatFrame_OpenChat) == "function" then
    return pcall(ChatFrame_OpenChat, text)
  end
  if type(ChatFrameUtil) == "table" and type(ChatFrameUtil.OpenChat) == "function" then
    return pcall(ChatFrameUtil.OpenChat, text)
  end
  return false
end

local function InviteToParty(target)
  if C_PartyInfo and type(C_PartyInfo.InviteUnit) == "function" and pcall(C_PartyInfo.InviteUnit, target) then
    return true
  end
  if type(InviteUnit) == "function" then
    return pcall(InviteUnit, target)
  end
  return false
end

-- Scan helpers ---------------------------------------------------------------------------

local function ScanStatus()
  if not NS.Scan or not NS.Scan.Status or not NS.Scan.Request then return nil end
  local ok, status = pcall(NS.Scan.Status)
  return ok and type(status) == "table" and status or nil
end

-- /who searches zones, not continents or the world (NS.Scan.Request refuses those).
local function Scannable(mapID)
  local mapType = NS.Maps and NS.Maps.MapType and NS.Maps.MapType(mapID)
  local T = Enum and Enum.UIMapType or {}
  return not (type(mapType) == "number" and mapType <= (T.Continent or 2))
end

local function ScanInfo(mapID)
  if not mapID or not NS.Model or not NS.Model.ScanInfo then return nil end
  local ok, at, count = pcall(NS.Model.ScanInfo, mapID)
  if ok then return at, count end
  return nil
end

-- The line under the Scan Zone button, and whether the button can be clicked now.
local function ScanLine(status, dest)
  if not dest or not dest.mapID then return "", false end
  if not status then return "Scanning is unavailable", false end
  if not Scannable(dest.mapID) then return "Pick a zone or a town to scan", false end
  if status.busy then
    if status.zoneID == dest.mapID then return "Scanning…", false end
    return "Scanning " .. tostring(status.zoneName or "another zone") .. "…", false
  end
  local cooldown = tonumber(status.cooldown) or 0
  if cooldown > 0 then return "Scan again in " .. math.ceil(cooldown) .. "s", false end
  local at, count = ScanInfo(dest.mapID)
  if not at then return "Not scanned yet", true end
  local capped = status.zoneID == dest.mapID and status.capped
  return Capitalized(ScannedAgo(at) or "scanned") .. " · " .. Mages(count or 0)
    .. (capped and " (50+, list capped)" or ""), true
end

-- Selection helpers ----------------------------------------------------------------------

-- The settlement's own coordinates, so a searched town gets its pin on the preview.
local function SettlementPos(zoneID, townName)
  if not townName or not NS.Settlements or not NS.Maps or not NS.Maps.ZoneID then return nil end
  for zoneKey, towns in pairs(NS.Settlements) do
    if NS.Maps.ZoneID(zoneKey) == zoneID then
      for _, t in ipairs(towns) do
        if t.name == townName and t.x and t.y then return t.x, t.y end
      end
    end
  end
  return nil
end

-- The destination a zone/town search should open: the town itself, else the zone-level
-- destination (where /who results land), else the zone's busiest destination.
local function BestDestination(zoneID, townName)
  local zoneLevel, busiest
  for _, d in pairs(NS.Model.destinations) do
    if d.mapID == zoneID then
      if townName and d.level == "town" and d.town == townName then return d end
      if d.level == "zone" then zoneLevel = d end
      if not busiest or #(d.hosts or {}) > #(busiest.hosts or {}) then busiest = d end
    end
  end
  return zoneLevel or busiest
end

local function Synthetic(zoneID, zoneName, townName)
  local x, y = SettlementPos(zoneID, townName)
  return {
    synthetic = true,
    town = townName or zoneName,
    townHint = townName,
    zone = zoneName or "?",
    mapID = zoneID,
    x = x, y = y,
    level = (x and y) and "town" or "zone",
    hosts = {},
  }
end

--- Builds the detail panel inside `parent` (an InsetFrameTemplate box).
function NS.DetailView.Create(parent)
  local frame = CreateFrame("Frame", nil, parent)
  frame:SetAllPoints(parent)

  local area = W.ScrollArea(frame, "InnlightDetailScroll")
  local content = area.content

  local backBtn = W.Button(content, "Back", 56, 20)
  backBtn:SetScript("OnClick", function()
    W.Sound("IG_MAINMENU_OPTION_CHECKBOX_OFF")
    if NS.Window and NS.Window.ShowCompactList then NS.Window.ShowCompactList() end
  end)
  W.Tooltip(backBtn, "Back", "Return to the destination list.")
  backBtn:Hide()

  local title = W.Text(content, "GameFontNormalLarge")
  local zoneLine = W.Text(content, "GameFontDisableSmall")

  -- Compact sections: MAP and MAGES, each a gold heading over its own inset.
  local mapHeading = W.Text(content, "GameFontNormal")
  mapHeading:SetText("MAP")
  local previewHolder = W.Inset(content)
  NS.MapPreview.Create(previewHolder)

  local magesHeading = W.Text(content, "GameFontNormal")
  local magesInset = W.Inset(content)
  local magesEmpty = W.Text(magesInset, "GameFontDisableSmall")
  magesEmpty:SetPoint("LEFT", magesInset, "LEFT", 10, 0)
  magesEmpty:SetPoint("RIGHT", magesInset, "RIGHT", -10, 0)

  -- Host rows: straight in the panel in full mode, over the MAGES inset in compact mode.
  local hostsContainer = CreateFrame("Frame", nil, content)
  hostsContainer:SetFrameLevel(magesInset:GetFrameLevel() + 3)

  local Refresh -- forward

  local hostRows = {}
  for i = 1, MAX_ROWS do
    local row = CreateFrame("Button", nil, hostsContainer)
    row:SetHeight(HOST_ROW)
    row:SetPoint("TOPLEFT", hostsContainer, "TOPLEFT", 0, -(i - 1) * HOST_ROW)
    row:SetPoint("RIGHT", hostsContainer, "RIGHT", 0, 0)
    row:RegisterForClicks("LeftButtonUp")
    W.RowHighlight(row)

    row.icon = W.ClassIcon(row, 14)
    row.icon:SetPoint("LEFT", row, "LEFT", 6, 0)

    row.meta = W.Text(row, "GameFontDisableSmall")
    row.meta:SetPoint("RIGHT", row, "RIGHT", -6, 0)
    row.meta:SetJustifyH("RIGHT")

    -- Amber for mages found by /who (present in the zone, resting unknown).
    row.source = W.StatusDot(row, 14)
    row.source:SetPoint("RIGHT", row.meta, "LEFT", -2, 0)
    row.source:SetState("warn")

    row.name = W.Text(row, "GameFontHighlight")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 5, 0)
    row.name:SetPoint("RIGHT", row.source, "LEFT", -4, 0)

    row:SetScript("OnEnter", function(self) self.hovered = true; W.SetRowState(self) end)
    row:SetScript("OnLeave", function(self) self.hovered = false; W.SetRowState(self) end)
    row:SetScript("OnClick", function()
      local h = selectedDest and selectedDest.hosts and selectedDest.hosts[i]
      selectedHostIndex = i
      selectedHostName = h and (h.full or h.name) or nil
      W.Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
      Refresh()
    end)
    hostRows[i] = row
  end

  -- Section A, actions: three equal-width buttons filling the row.
  local actions = CreateFrame("Frame", nil, content)
  actions:SetHeight(BUTTON_H)
  local askBtn = W.Button(actions, "Ask", 90, BUTTON_H)
  local whisperBtn = W.Button(actions, "Whisper", 90, BUTTON_H)
  local inviteBtn = W.Button(actions, "Invite", 90, BUTTON_H)
  askBtn:SetPoint("TOPLEFT", actions, "TOPLEFT", 0, 0)
  whisperBtn:SetPoint("LEFT", askBtn, "RIGHT", BUTTON_GAP, 0)
  inviteBtn:SetPoint("LEFT", whisperBtn, "RIGHT", BUTTON_GAP, 0)
  inviteBtn:SetPoint("RIGHT", actions, "RIGHT", 0, 0) -- takes the rounding remainder

  actions:SetScript("OnSizeChanged", function(self, width)
    width = width or self:GetWidth() or 0
    local w = math.floor((width - 2 * BUTTON_GAP) / 3)
    if w < 24 then return end
    askBtn:SetWidth(w)
    whisperBtn:SetWidth(w)
    -- Long labels ("Ask Antonidas") end in "..." instead of spilling past the button.
    for _, btn in ipairs({ askBtn, whisperBtn, inviteBtn }) do
      local fs = btn.GetFontString and btn:GetFontString()
      if fs then
        fs:SetWidth(w - 10)
        fs:SetWordWrap(false)
      end
    end
  end)

  -- Section B, scan: a divider, the full-width Scan Zone button, its status line.
  local divider = content:CreateTexture(nil, "ARTWORK")
  divider:SetTexture(W.WHITE8X8)
  divider:SetVertexColor(1, 1, 1, 0.25)

  local scanBtn = W.Button(content, "Scan Zone", 120, SCAN_H)
  local scanInfo = W.Text(content, "GameFontDisableSmall")
  scanInfo:SetJustifyH("CENTER")

  W.Tooltip(askBtn, function()
    local host = CurrentHost()
    if not host then return nil end
    local db = NS.db or NS.DEFAULTS
    return "Ask " .. (host.name or "?"), db.whisperOnAsk
      and "Asks through the shared network and also whispers your template."
      or "Asks through the shared network."
  end)
  W.Tooltip(whisperBtn, "Whisper", "Opens the chat box with your whisper template filled in.")
  W.Tooltip(inviteBtn, function()
    local host = CurrentHost()
    if not host then return "Invite", "Pick a mage first." end
    return "Invite", "Invite " .. (host.name or "?") .. " to your party."
  end)
  W.Tooltip(scanBtn, function()
    if not ScanStatus() then return "Scan zone", "Scanning is unavailable." end
    local zone = selectedDest and selectedDest.zone or "this zone"
    if selectedDest and not Scannable(selectedDest.mapID) then
      return "Scan zone", "/who searches one zone at a time: pick a zone or a town."
    end
    return "Scan zone", "Runs /who for mages in " .. zone .. ". Shows who is there, not whether they rest."
  end)

  askBtn:SetScript("OnClick", function()
    local host = CurrentHost()
    if not host or not selectedDest then return end
    local target = host.full or host.name
    local ok, why = NS.Network.Ask(target)
    if not ok and why and why ~= "nolib" and why ~= "error" then
      NS.Print("couldn't ask " .. tostring(host.name) .. " (" .. tostring(why) .. ")")
    end
    local db = NS.db or NS.DEFAULTS
    if db.whisperOnAsk then SendWhisper(NS.FormatWhisper(host, selectedDest), target) end
  end)

  whisperBtn:SetScript("OnClick", function()
    local host = CurrentHost()
    if not host or not selectedDest then return end
    OpenChat("/w " .. (host.full or host.name) .. " " .. NS.FormatWhisper(host, selectedDest))
  end)

  inviteBtn:SetScript("OnClick", function()
    local host = CurrentHost()
    if not host then return end
    if not InviteToParty(host.full or host.name) then
      NS.Print("couldn't invite " .. tostring(host.name))
    end
  end)

  local function RefreshScan()
    local text, enabled = ScanLine(ScanStatus(), selectedDest)
    scanInfo:SetText(text)
    scanBtn:SetEnabled(enabled)
  end

  scanBtn:SetScript("OnClick", function()
    local dest = selectedDest
    if not dest or not dest.mapID or not NS.Scan or not NS.Scan.Request then return end
    NS.Scan.Request(dest.mapID) -- right here in the click: /who needs a hardware event
    RefreshScan()
  end)

  -- Layout ---------------------------------------------------------------------------------

  local function Place(region, left, right, y, height)
    region:ClearAllPoints()
    region:SetPoint("TOPLEFT", content, "TOPLEFT", left, -y)
    region:SetPoint("TOPRIGHT", content, "TOPRIGHT", -right, -y)
    if height then region:SetHeight(height) end
  end

  -- Top to bottom; `rows` is the number of host rows shown (sizes the MAGES inset).
  local function Layout(rows)
    local side = SIDE[compact and "compact" or "full"]
    local sections = compact and selectedDest ~= nil
    local y = compact and 6 or TOP_PAD

    backBtn:ClearAllPoints()
    backBtn:SetPoint("TOPRIGHT", content, "TOPRIGHT", -side.buttons, -(y - 1))
    backBtn:SetShown(compact)
    Place(title, side.text, compact and 66 or side.text, y, TITLE_H)
    y = y + TITLE_H + 3
    Place(zoneLine, side.text, side.text, y, ZONE_H)
    y = y + ZONE_H + (sections and 8 or 6)

    mapHeading:SetShown(sections)
    previewHolder:SetShown(sections)
    magesHeading:SetShown(sections)
    magesInset:SetShown(sections)
    hostsContainer:SetShown(sections or not compact)
    if sections then
      Place(mapHeading, side.text, side.text, y, HEADING_H)
      y = y + HEADING_H + 3
      Place(previewHolder, side.rows, side.rows, y, PREVIEW_H)
      y = y + PREVIEW_H + 8
      Place(magesHeading, side.text, side.text, y, HEADING_H)
      y = y + HEADING_H + 3
      local listH = math.max(1, rows) * HOST_ROW
      Place(magesInset, side.rows, side.rows, y, listH + 8)
      Place(hostsContainer, side.rows + 3, side.rows + 3, y + 4, listH)
      y = y + listH + 8 + 8
    elseif not compact then
      local listH = MAX_HOSTS.full * HOST_ROW
      Place(hostsContainer, side.rows, side.rows, y, listH)
      y = y + listH + 6
    end

    Place(actions, side.buttons, side.buttons, y, BUTTON_H)
    y = y + BUTTON_H + SECTION_GAP
    Place(divider, side.buttons + 2, side.buttons + 2, y, 1)
    y = y + 1 + SECTION_GAP
    Place(scanBtn, side.buttons, side.buttons, y, SCAN_H)
    y = y + SCAN_H + 3
    Place(scanInfo, side.text, side.text, y, INFO_H)
    y = y + INFO_H + BOTTOM_PAD

    area:SetContentHeight(y)
  end

  local function PlaceArea()
    area:ClearAllPoints()
    if compact then
      area:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, -4)
      area:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -(4 + (area.barSpace or 0)), 4)
    else
      area:SetAllPoints(frame)
    end
  end

  Refresh = function()
    local maxHosts = MAX_HOSTS[compact and "compact" or "full"]

    if compact and selectedDest then
      NS.MapPreview.Show(selectedDest)
    else
      NS.MapPreview.Hide()
    end

    if not selectedDest then
      title:SetText("Choose a destination")
      zoneLine:SetText(compact and "Search a zone or town, or pick one from the list."
        or "Pick a town in the list or a pin on the map.")
      for _, row in ipairs(hostRows) do row:Hide() end
      askBtn:SetText("Ask")
      askBtn:Disable()
      whisperBtn:Disable()
      inviteBtn:Disable()
      RefreshScan()
      Layout(0)
      return
    end

    local hosts = selectedDest.hosts or {}
    if selectedHostName then
      for i, h in ipairs(hosts) do
        if (h.full or h.name) == selectedHostName then selectedHostIndex = i break end
      end
    end
    if not hosts[selectedHostIndex] or selectedHostIndex > maxHosts then selectedHostIndex = 1 end

    local zoneLevel = selectedDest.level == "zone" and not selectedDest.synthetic
    title:SetText(zoneLevel and selectedDest.zone or selectedDest.town)

    -- Where the destination is, and what is known about its mages.
    local where, known
    if selectedDest.synthetic and not Scannable(selectedDest.mapID) then
      where, known = "Search a zone or a town on this map", "no mages to show on this map"
    elseif selectedDest.synthetic then
      local status = ScanStatus()
      local scanning = status and status.busy and status.zoneID == selectedDest.mapID
      where = selectedDest.townHint and selectedDest.zone or "Whole zone"
      known = scanning and "looking for mages…" or "no mages known here yet"
    else
      where = zoneLevel and "Anywhere in the zone" or selectedDest.zone
      known = Mages(#hosts)
    end
    if compact or not Scannable(selectedDest.mapID) then
      zoneLine:SetText(where) -- compact: the MAGES heading carries the count
    else
      zoneLine:SetText(where .. "  ·  " .. known)
    end
    magesHeading:SetText("MAGES · " .. #hosts)
    magesEmpty:SetText(Capitalized(known))

    local shown = 0
    for i, row in ipairs(hostRows) do
      local h = (i <= maxHosts) and hosts[i] or nil
      if h then
        shown = shown + 1
        local c = NS.Platform.ClassColor(h.class)
        row.icon:SetClass(h.class)
        row.name:SetText(h.name or "?")
        row.name:SetTextColor(c.r or 0.6, c.g or 0.6, c.b or 0.6, 1)
        local level = h.level and ("Level " .. tostring(h.level)) or nil
        local age
        if h.source == "scan" then
          age = ScannedAgo(h.scannedAt or selectedDest.scannedAt or ScanInfo(selectedDest.mapID))
          row.source:Show()
        else
          age = ListedFor(h.since)
          row.source:Hide()
        end
        row.meta:SetText((level and age) and (level .. "  ·  " .. age) or level or age or "")
        row.selected = (i == selectedHostIndex)
        W.SetRowState(row)
        row:Show()
      else
        row:Hide()
      end
    end
    magesEmpty:SetShown(shown == 0)

    local host = CurrentHost()
    askBtn:SetText(host and ("Ask " .. NS.Platform.ShortName(host.full or host.name)) or "Ask")
    askBtn:SetEnabled(host ~= nil)
    whisperBtn:SetEnabled(host ~= nil)
    inviteBtn:SetEnabled(host ~= nil)
    RefreshScan()
    Layout(shown)
  end

  -- The scan line (countdown, "scanned 2m ago") and host ages tick while the panel is shown.
  local tick, ages = 0, 0
  frame:SetScript("OnUpdate", function(_, dt)
    tick = tick + (dt or 0)
    if tick < 0.25 then return end
    ages = ages + tick
    tick = 0
    if ages >= 20 then
      ages = 0
      Refresh()
    else
      RefreshScan()
    end
  end)

  local function Select(dest)
    selectedDest = dest
    selectedHostIndex = 1
    selectedHostName = nil
    Refresh()
    area:ScrollToTop()
  end

  NS.Events:Register("SELECT_DESTINATION", NS.DetailView, function(key)
    if quietSelect then return end
    Select(key and NS.Model.destinations[key] or nil)
  end)

  -- From the search box: open the town / zone, or a placeholder for it until a scan lands.
  NS.Events:Register("SELECT_ZONE", NS.DetailView, function(zoneID, zoneName, townName)
    if not zoneID then return end
    local found = BestDestination(zoneID, townName)
    if found then
      NS.Events:Fire("SELECT_DESTINATION", found.key)
      return
    end
    quietSelect = true
    NS.Events:Fire("SELECT_DESTINATION", nil) -- clears the list row and pin highlights
    quietSelect = false
    Select(Synthetic(zoneID, zoneName, townName))
  end)

  NS.Events:Register("DESTINATIONS_CHANGED", NS.DetailView, function()
    if selectedDest and selectedDest.synthetic then
      -- A searched zone adopts its real destination as soon as one exists (a scan landed).
      -- `adopting` tells the Window this is not the player opening something new.
      local found = BestDestination(selectedDest.mapID, selectedDest.townHint)
      if found then
        NS.DetailView.adopting = true
        NS.Events:Fire("SELECT_DESTINATION", found.key)
        NS.DetailView.adopting = false
        return
      end
    elseif selectedDest then
      local fresh = NS.Model.destinations[selectedDest.key]
      -- A destination that emptied keeps its zone on screen, so the player can scan it.
      selectedDest = fresh or Synthetic(selectedDest.mapID, selectedDest.zone, nil)
    end
    Refresh()
  end)

  local function OnScanEvent() Refresh() end
  NS.Events:Register("SCAN_STARTED", NS.DetailView, OnScanEvent)
  NS.Events:Register("SCAN_FINISHED", NS.DetailView, OnScanEvent)
  NS.Events:Register("SCAN_FAILED", NS.DetailView, OnScanEvent)

  --- Compact mode: Back button, MAP and MAGES sections, scrolling.
  function NS.DetailView.SetCompact(on)
    compact = on and true or false
    PlaceArea()
    Refresh()
    area:ScrollToTop()
  end

  NS.DetailView.frame = frame
  NS.DetailView.Refresh = Refresh
  PlaceArea()
  Refresh()

  return frame
end

--- True when a destination (or a searched zone) is open in the panel.
function NS.DetailView.HasSelection()
  return selectedDest ~= nil
end
