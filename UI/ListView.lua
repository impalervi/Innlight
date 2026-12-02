local ADDON, NS = ...

-- Sidebar (top): search (Enter scans the zone or town typed), a hint line, a strip for the
-- host button, and a quest-log style destination list: collapsible gold zone headers,
-- indented town rows with a friends-list status dot (spec 5).
NS.ListView = NS.ListView or {}

local W = NS.Widgets
local ROW_HEIGHT = 20
local INDENT = 18
local HINT_SECONDS = 3

local collapsed = {}       -- zone name -> true while collapsed (session only)
local selectedKey = nil
local resolvedZoneID = nil -- the zone the search text names; its destinations always match

local function Mages(n)
  return n == 1 and "1 mage" or (tostring(n) .. " mages")
end

local function MatchesQuery(dest, query)
  if query == "" then return true end
  if resolvedZoneID and dest.mapID == resolvedZoneID then return true end
  if dest.town:lower():find(query, 1, true) then return true end
  if dest.zone:lower():find(query, 1, true) then return true end
  for _, h in ipairs(dest.hosts or {}) do
    if h.name and h.name:lower():find(query, 1, true) then return true end
  end
  return false
end

local function HasNetHost(dest)
  for _, h in ipairs(dest.hosts or {}) do
    if h.source ~= "scan" then return true end
  end
  return false
end

--- zoneID, zoneName, townName for free text, or nil (NS.Scan.Resolve, guarded).
local function Resolve(text)
  if not NS.Scan or not NS.Scan.Resolve then return nil end
  local ok, zoneID, zoneName, townName = pcall(NS.Scan.Resolve, text)
  if ok and zoneID then return zoneID, zoneName or "?", townName end
  return nil
end

-- /who searches zones, not continents or the world (NS.Scan.Request refuses those).
local function Scannable(zoneID)
  local mapType = NS.Maps and NS.Maps.MapType and NS.Maps.MapType(zoneID)
  local T = Enum and Enum.UIMapType or {}
  return not (type(mapType) == "number" and mapType <= (T.Continent or 2))
end

local SCAN_REFUSED = {
  busy = "A scan is already running",
  cooldown = "Wait a moment, then press Enter again",
  noapi = "/who is not available on this client",
  nozone = "Pick a zone or a town to scan",
}

-- Header rows per zone (with the zone's total), each followed by its towns unless the zone
-- is collapsed. A search shows every match regardless of collapse state.
local function BuildRows(query)
  query = (query or ""):lower()
  local zones, order = {}, {}
  for _, dest in ipairs(NS.Model.Sorted()) do
    if MatchesQuery(dest, query) then
      local z = zones[dest.zone]
      if not z then
        z = { kind = "header", zone = dest.zone, count = 0, towns = {} }
        zones[dest.zone] = z
        order[#order + 1] = z
      end
      z.count = z.count + #(dest.hosts or {})
      z.towns[#z.towns + 1] = { kind = "town", dest = dest }
    end
  end

  local rows = {}
  for _, z in ipairs(order) do
    -- "Anywhere in zone" goes after the named towns.
    table.sort(z.towns, function(a, b)
      local az, bz = a.dest.level == "zone", b.dest.level == "zone"
      if az ~= bz then return bz end
      return a.dest.town < b.dest.town
    end)
    z.collapsed = collapsed[z.zone] and query == "" or false
    rows[#rows + 1] = z
    if not z.collapsed then
      for _, t in ipairs(z.towns) do rows[#rows + 1] = t end
    end
  end
  return rows
end

local function RowBuilder(row)
  W.RowHighlight(row)

  row.toggle = row:CreateTexture(nil, "ARTWORK")
  row.toggle:SetSize(14, 14)
  row.toggle:SetPoint("LEFT", row, "LEFT", 2, 0)

  -- Green: a host listed on the network; amber: only mages found by /who.
  row.dot = W.StatusDot(row, 14)
  row.dot:SetPoint("LEFT", row, "LEFT", INDENT - 1, 0)

  row.count = W.Text(row, "GameFontHighlightSmall")
  row.count:SetPoint("RIGHT", row, "RIGHT", -4, 0)
  row.count:SetJustifyH("RIGHT")

  row.name = W.Text(row, "GameFontHighlight")

  row:SetScript("OnEnter", function(self)
    self.hovered = true
    W.SetRowState(self)
  end)
  row:SetScript("OnLeave", function(self)
    self.hovered = false
    W.SetRowState(self)
  end)
  row:SetScript("OnClick", function(self)
    local item = self.item
    if not item then return end
    if item.kind == "header" then
      collapsed[item.zone] = not collapsed[item.zone] or nil
      W.Sound(collapsed[item.zone] and "IG_MAINMENU_OPTION_CHECKBOX_OFF" or "IG_MAINMENU_OPTION_CHECKBOX_ON")
      if NS.ListView.Refresh then NS.ListView.Refresh() end
    else
      NS.Events:Fire("SELECT_DESTINATION", item.dest.key)
      if NS.MapView then NS.MapView:ShowDestination(item.dest) end
    end
  end)

  function row.Update(item)
    row.item = item
    row.name:ClearAllPoints()
    if item.kind == "header" then
      row.toggle:SetTexture(item.collapsed and W.PLUS or W.MINUS)
      row.toggle:Show()
      row.dot:Hide()
      row.name:SetFontObject("GameFontNormal")
      row.name:SetPoint("LEFT", row, "LEFT", 20, 0)
      row.name:SetText(item.zone)
      row.count:SetFontObject("GameFontDisableSmall")
      row.count:SetText(Mages(item.count))
      row.selected = false
    else
      local dest = item.dest
      row.toggle:Hide()
      row.dot:Show()
      row.dot:SetState(HasNetHost(dest) and "ok" or "warn")
      row.name:SetFontObject("GameFontHighlight")
      row.name:SetPoint("LEFT", row.dot, "RIGHT", 4, 0)
      row.name:SetText(dest.level == "zone" and "Anywhere in zone" or dest.town)
      row.count:SetFontObject("GameFontHighlightSmall")
      row.count:SetText(Mages(#(dest.hosts or {})))
      row.selected = (dest.key == selectedKey)
    end
    row.name:SetPoint("RIGHT", row.count, "LEFT", -6, 0)
    W.SetRowState(row)
  end
end

--- Builds the search box, the hint line, the host-switch strip (filled by the Window) and
--- the list.
function NS.ListView.Create(parent)
  local frame = CreateFrame("Frame", nil, parent)
  frame:SetAllPoints(parent)

  local search = W.SearchBox(frame, "Search a zone or town")

  local hint = W.Text(frame, "GameFontDisableSmall")
  hint:SetHeight(12)

  -- The Window puts the "List me as a host" button here.
  local strip = CreateFrame("Frame", nil, frame)
  strip:SetHeight(26)
  frame.strip = strip

  local divider = frame:CreateTexture(nil, "ARTWORK")
  divider:SetTexture(W.WHITE8X8)
  divider:SetVertexColor(1, 1, 1, 0.08)
  divider:SetHeight(1)
  divider:SetPoint("TOPLEFT", strip, "BOTTOMLEFT", 2, -5)
  divider:SetPoint("TOPRIGHT", strip, "BOTTOMRIGHT", -2, -5)

  local list = W.List(frame, ROW_HEIGHT, RowBuilder)
  list:SetPoint("TOPLEFT", divider, "BOTTOMLEFT", 0, -6)
  list:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -4, 6)

  local empty = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  empty:SetPoint("TOPLEFT", list, "TOPLEFT", 12, -20)
  empty:SetPoint("TOPRIGHT", list, "TOPRIGHT", -12, -20)
  empty:SetJustifyH("CENTER")

  local bodyShown = true
  local rowCount = 0

  local function Refresh()
    local query = strtrim(search:GetText() or "")
    local rows = BuildRows(query)
    rowCount = #rows
    list:SetItems(rows)
    if #rows > 0 then
      empty:Hide()
    else
      local text
      if query == "" then
        text = "No hosts are listed right now.\nHosts appear here while they rest at an inn."
      elseif resolvedZoneID and NS.Scan and NS.Scan.Request and Scannable(resolvedZoneID) then
        text = "No host is listed there.\nPress Enter to look for mages with /who."
      else
        text = "No destination matches your search."
      end
      empty:SetText(text)
      empty:SetShown(bodyShown)
    end
  end

  -- Hint line: what Enter will do, or why it did nothing (cleared after a few seconds).
  local hintToken = 0
  local function SetHint(text, seconds)
    hintToken = hintToken + 1
    hint:SetText(text or "")
    if seconds and text and text ~= "" and C_Timer and C_Timer.After then
      local token = hintToken
      C_Timer.After(seconds, function()
        if token == hintToken then hint:SetText("") end
      end)
    end
  end

  local function TypingHint(text)
    resolvedZoneID = nil
    if text == "" then
      SetHint("")
      return
    end
    local zoneID, zoneName = Resolve(text)
    if not zoneID then
      SetHint("")
      return
    end
    resolvedZoneID = zoneID
    if not (NS.Scan and NS.Scan.Request) then
      SetHint("")
    elseif Scannable(zoneID) then
      SetHint("Press Enter to scan " .. zoneName)
    else
      SetHint("Pick a zone or town in " .. zoneName)
    end
  end

  -- HookScript: SearchBoxTemplate's own OnTextChanged toggles its clear button/placeholder.
  search:HookScript("OnTextChanged", function(self, userInput)
    TypingHint(strtrim(self:GetText() or ""))
    Refresh()
    if userInput and NS.Window and NS.Window.OnSearchTyped then NS.Window.OnSearchTyped() end
  end)

  -- Enter: scan the zone (or the town's zone) and open it. NS.Scan.Request must run right
  -- here, inside the key press, because /who needs a hardware event.
  search:HookScript("OnEnterPressed", function(self)
    local text = strtrim(self:GetText() or "")
    if text == "" then return end
    local zoneID, zoneName, townName = Resolve(text)
    if not zoneID then
      SetHint("No zone or town named that", HINT_SECONDS)
      return
    end
    if Scannable(zoneID) and NS.Scan and NS.Scan.Request then
      local ok, sent, why = pcall(NS.Scan.Request, zoneID)
      if ok and sent then
        SetHint("")
      else
        SetHint(SCAN_REFUSED[why] or "The scan was not sent", HINT_SECONDS)
      end
    end
    NS.Events:Fire("SELECT_ZONE", zoneID, zoneName, townName)
  end)

  NS.Events:Register("DESTINATIONS_CHANGED", NS.ListView, Refresh)
  NS.Events:Register("SELECT_DESTINATION", NS.ListView, function(key)
    selectedKey = key
    local dest = key and NS.Model.destinations[key]
    if dest and collapsed[dest.zone] then
      collapsed[dest.zone] = nil
      Refresh()
    end
    for i, item in ipairs(list.items) do
      if item.kind == "town" and item.dest.key == key then
        list:ScrollTo(i)
        return
      end
    end
    list:Refresh()
  end)

  --- Shows or hides everything under the host button (compact mode, while a destination
  --- is open below).
  function NS.ListView.SetBodyShown(on)
    bodyShown = on and true or false
    divider:SetShown(bodyShown)
    list:SetShown(bodyShown)
    empty:SetShown(bodyShown and rowCount == 0)
  end

  --- Full: search, hint and host button stacked at the top of the list inset. Compact:
  --- the search box moves up into the band beside the portrait (`window`, geometry `L`),
  --- the hint and host button stay at the top of the inset.
  function NS.ListView.SetCompact(on, window, L)
    search:ClearAllPoints()
    hint:ClearAllPoints()
    strip:ClearAllPoints()
    if on and window and L then
      search:SetPoint("TOPLEFT", window, "TOPLEFT", L.crumbLeft + 6, -(L.top + 9))
      search:SetPoint("TOPRIGHT", window, "TOPRIGHT", -(L.right + 8), -(L.top + 9))
      hint:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -6)
      hint:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -6)
      strip:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -20)
      strip:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -20)
    else
      search:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -8)
      search:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -8)
      hint:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -31)
      hint:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -31)
      strip:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -45)
      strip:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -45)
    end
  end

  NS.ListView.frame = frame
  NS.ListView.search = search
  NS.ListView.Refresh = Refresh
  NS.ListView.SetCompact(false)
  Refresh()

  return frame
end

-- Height of the list inset's header (hint + host button) in compact mode, when the list
-- itself is hidden under an open destination.
NS.ListView.COMPACT_HEADER_HEIGHT = 52
