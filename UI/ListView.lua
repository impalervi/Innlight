local ADDON, NS = ...

-- Sidebar (top): the search box with its suggestion list, the world-zones dropdown beside it,
-- a hint line and a quest-log style destination list in two sections under small gold
-- headers: Searched (the current search only: the picked place's zone, then one row per step
-- of its search plan) and Liminal Network (every other place with network players, dimmed
-- until hovered or selected; hidden when db.showOnlineList is off). Each section has
-- collapsible gold zone headers and indented rows with a green friends-list dot where an
-- add-on user rests (spec 5).
-- The dropdown and the suggestions share one flat list of places per continent: zones
-- ("Dun Morogh"), one entry per town ("Dun Morogh / Kharanos") and the capitals by their
-- city name ("Ironforge", "Stormwind").
-- Picking a place (suggestion, dropdown or Enter) makes its search plan the current search,
-- keeps the name in the box, opens the first step and searches it right away, inside that
-- click or key press (/who needs a hardware event). Emptying the box ends the search.
NS.ListView = NS.ListView or {}

local W = NS.Widgets
local ROW_HEIGHT = 20
local INDENT = 18
local HINT_SECONDS = 3
local SUGGEST_MIN = 2      -- characters typed before suggestions appear
local SUGGEST_MAX = 8      -- suggestion rows
local SUGGEST_ROW = 18
local DROPDOWN_W, DROPDOWN_H = 24, 24 -- the fallback "v" button
local DROPDOWN_MAX_W = 100 -- the template dropdown's widest, so the search box keeps its room
local PICKER_W, PICKER_H, PICKER_ROW = 230, 320, 18 -- fallback zone list
local MENU_MAX_H = 420     -- tallest continent submenu before it scrolls
local DIM = 0.55           -- Liminal Network rows until hovered or selected
local GREY = "|cff9d9d9d"

local collapsed = {}       -- collapse key (zone name, "plan:" .. zone) -> true (session only)
local selectedKey = nil

local function Mages(n)
  return n == 1 and "1 player" or (tostring(n) .. " players")
end

--- zoneID, zoneName, townName for free text, or nil (NS.Scan.Resolve, guarded).
local function Resolve(text)
  if not NS.Scan or not NS.Scan.Resolve then return nil end
  local ok, zoneID, zoneName, townName = pcall(NS.Scan.Resolve, text)
  if ok and zoneID then return zoneID, zoneName or "?", townName end
  return nil
end

local function MapTypes()
  local T = Enum and Enum.UIMapType or {}
  return { Cosmic = T.Cosmic or 0, World = T.World or 1, Continent = T.Continent or 2, Zone = T.Zone or 3,
    Micro = T.Micro or 5 }
end

local function MapInfo(mapID)
  if not mapID or not C_Map or not C_Map.GetMapInfo then return nil end
  local ok, info = pcall(C_Map.GetMapInfo, mapID)
  return ok and type(info) == "table" and info or nil
end

-- Zones and towns are places to open; continents and the world are maps to browse.
local function IsPlace(zoneID)
  local mapType = NS.Maps and NS.Maps.MapType and NS.Maps.MapType(zoneID)
  return not (type(mapType) == "number" and mapType <= MapTypes().Continent)
end

-- The zone index (NS.Maps.byName), built once if Core has not built it yet.
local indexTried = false
local function ByName()
  local byName = NS.Maps and NS.Maps.byName
  if type(byName) ~= "table" then return {} end
  if next(byName) == nil and not indexTried and NS.Maps.IndexZones then
    indexTried = true
    pcall(NS.Maps.IndexZones)
  end
  return byName
end

-- Every indexed map by id (NS.Maps.byID: mapID, name, mapType, parent, continent, depth).
local function ByID()
  ByName() -- builds the index once
  local byID = NS.Maps and NS.Maps.byID
  return type(byID) == "table" and byID or {}
end

local function ByNameOrder(a, b) return a.name < b.name end

-- How many Zone/Micro maps lead up from `entry` (itself included) before a map of another
-- type: 1 for a zone straight under a world map, 2 for a city inside that zone. Also whether
-- that first other map is a world (or the cosmic root, which is not indexed), not a dungeon.
local function ZoneDepth(entry, byID, types)
  local n, current = 0, entry
  for _ = 1, 8 do
    if not current or (current.mapType ~= types.Zone and current.mapType ~= types.Micro) then break end
    n = n + 1
    current = current.parent and byID[current.parent] or nil
  end
  return n, current == nil or current.mapType == types.World or current.mapType == types.Cosmic
end

-- The continent a map lies on: the index's own answer, else the first Continent map up its
-- C_Map parents. nil when it lies on none (islands, other worlds).
local function ContinentFor(mapID, byID, types)
  local entry = byID[mapID]
  if entry and entry.continent then return entry.continent end
  local id = mapID
  for _ = 1, 8 do
    local info = MapInfo(id)
    if not info then return nil end
    if info.mapType == types.Continent then return id end
    if not info.parentMapID or info.parentMapID == 0 then return nil end
    id = info.parentMapID
  end
  return nil
end

-- { { name, mapID, other, entries = { entry } } }: one group per continent, then "Other" for
-- maps on no continent. An entry is a place to open:
--   kind "place": an indexed Zone or Micro map up to two levels down (zones, and the maps
--     nested in them), or under a world map when it has no continent; label = its name.
--   kind "town": a settlement outside the capitals, label "Dun Morogh / Kharanos".
--   kind "city": a capital by its city name ("Stormwind"), on its continent wherever the
--     index nests it; it replaces the index's own entry for that map ("Stormwind City").
-- entry = { kind, label, sort (lowercase label), zoneID, zoneName, townName }. A name is
-- listed once per group (the shallowest map, a Zone before a Micro). Entries sorted by
-- label, case-insensitively, so a zone comes right before its towns. Only places offered
-- to the player (NS.Model.UsableSettlement): with db.hideOtherFaction on, the other
-- faction's towns and capitals are left out, and so is a zone whose inns all belong to the
-- other faction. Zones with no inn in the data stay listed (a whole-zone search still finds
-- players there). Cached once built, for the faction it was built with (rebuilt once the
-- faction becomes known) until NS.ListView.ResetPlaces drops it.
local placeTree, placeTreeFaction = nil, nil

--- Drops the cached place list; the dropdown and the suggestions rebuild it on next use.
--- The faction filter (db.hideOtherFaction) decides which places it holds, so a change of
--- that setting must come through here.
function NS.ListView.ResetPlaces()
  placeTree, placeTreeFaction = nil, nil
end

local function PlaceTree()
  local faction = NS.Platform.Faction()
  if placeTree and #placeTree > 0 and placeTreeFaction == faction then return placeTree end
  placeTreeFaction = faction
  local byID, types = ByID(), MapTypes()
  local groups, order = {}, {}
  local function Group(continentID)
    local key = continentID or "other"
    local g = groups[key]
    if not g then
      local name = "Other"
      if continentID then
        local entry = byID[continentID]
        local info = (not entry) and MapInfo(continentID) or nil
        name = (entry and entry.name) or (info and info.name) or ("Map " .. tostring(continentID))
      end
      g = { name = name, mapID = continentID, other = continentID == nil, entries = {}, byName = {} }
      groups[key] = g
      order[#order + 1] = g
    end
    return g
  end
  local function Add(g, entry)
    entry.sort = entry.label:lower()
    g.entries[#g.entries + 1] = entry
    g.byName[entry.sort] = entry
  end

  -- Settlements first: the capitals' maps and names, so the index does not list them again
  -- (the other faction's capitals included: they are not listed at all), and the zones
  -- whose every inn belongs to the other faction (`foreign`, by map id and by name).
  local capitalMap, capitalName, settled = {}, {}, {}
  local foreignMap, foreignName, usableMap = {}, {}, {}
  for zoneKey, towns in pairs(NS.Settlements or {}) do
    local zoneID = NS.Maps and NS.Maps.ZoneID and NS.Maps.ZoneID(zoneKey)
    if zoneID and type(towns) == "table" then
      local zoneEntry = byID[zoneID]
      local zoneName = (zoneEntry and zoneEntry.name) or zoneKey
      local usable, any = false, false
      for _, town in ipairs(towns) do
        if type(town) == "table" and type(town.name) == "string" and town.name ~= "" then
          any = true
          if town.city then
            capitalMap[zoneID] = true
            capitalName[town.name:lower()] = true
          end
          if NS.Model.UsableSettlement(town) then
            usable = true
            settled[#settled + 1] = { zoneID = zoneID, zoneName = zoneName, town = town }
          end
        end
      end
      if any and not usable then
        foreignMap[zoneID] = true
        foreignName[zoneName:lower()] = true
      elseif usable then
        usableMap[zoneID] = true
      end
    end
  end
  -- A map inside such a zone (a town's or a cave's micro map) goes with it, unless it has
  -- usable inns of its own.
  local function Foreign(mapID, name)
    if foreignMap[mapID] or foreignName[name:lower()] then return true end
    if usableMap[mapID] or not next(foreignMap) then return false end
    local zoneID = NS.Maps.ZoneFromMap(mapID)
    return zoneID ~= nil and foreignMap[zoneID] == true
  end

  for _, entry in pairs(byID) do
    local isPlace = entry.mapType == types.Zone or entry.mapType == types.Micro
    local name = isPlace and type(entry.name) == "string" and entry.name ~= "" and entry.name or nil
    local depth = nil
    if name and entry.continent then
      depth = tonumber(entry.depth) or 99
    elseif name then
      local n, underWorld = ZoneDepth(entry, byID, types)
      depth = underWorld and n or nil
    end
    if depth and depth <= 2 and not capitalMap[entry.mapID] and not capitalName[name:lower()]
        and not Foreign(entry.mapID, name) then
      local g = Group(entry.continent)
      local key = name:lower()
      local rank = depth * 2 + (entry.mapType == types.Zone and 0 or 1)
      local seen = g.byName[key]
      if not seen then
        Add(g, { kind = "place", label = name, zoneID = entry.mapID, zoneName = name, rank = rank })
      elseif rank < (seen.rank or 99) then
        seen.zoneID, seen.rank = entry.mapID, rank
      end
    end
  end

  for _, s in ipairs(settled) do
    local g = Group(ContinentFor(s.zoneID, byID, types))
    local entry
    if s.town.city then
      entry = { kind = "city", label = s.town.name, zoneID = s.zoneID, zoneName = s.zoneName,
        townName = s.town.name }
    else
      entry = { kind = "town", label = s.zoneName .. " / " .. s.town.name, zoneID = s.zoneID,
        zoneName = s.zoneName, townName = s.town.name }
    end
    if not g.byName[entry.label:lower()] then Add(g, entry) end
  end

  placeTree = {}
  local other = nil
  for _, g in ipairs(order) do
    if #g.entries > 0 then
      table.sort(g.entries, function(a, b) return a.sort < b.sort end)
      if g.other then other = g else placeTree[#placeTree + 1] = g end
    end
  end
  table.sort(placeTree, ByNameOrder)
  if other then placeTree[#placeTree + 1] = other end
  return placeTree
end

-- What a pick of `item` searches, for the hint and the box: the town (a capital's city
-- too), else the zone.
local function PickName(item)
  return item and (item.townName or item.zoneName) or "?"
end

-- Up to SUGGEST_MAX entries of the place list for the typed text. A zone whose name matches
-- brings its towns first ("Duskwood / Darkshire", searched as the town), then itself
-- ("Duskwood", the whole zone). Other matches stand alone: a town by its own name, a capital
-- by its city or zone name, any other place by its name. Names starting with the text come
-- before names containing it, then alphabetical. A place name found on two continents carries
-- its continent in grey.
local function Suggestions(text)
  local q = strtrim(text or ""):lower()
  if #q < SUGGEST_MIN then return {} end
  local tree = PlaceTree()
  local uses = {}
  for _, g in ipairs(tree) do
    for _, e in ipairs(g.entries) do uses[e.sort] = (uses[e.sort] or 0) + 1 end
  end

  -- 1 when `s` starts with the text, 2 when it contains it, nil otherwise.
  local function Rank(s)
    local at = type(s) == "string" and s:lower():find(q, 1, true) or nil
    return at and (at == 1 and 1 or 2) or nil
  end
  local function Item(e, g)
    local label = e.label
    if e.kind == "place" and (uses[e.sort] or 0) > 1 then label = label .. " " .. GREY .. "· " .. g.name .. "|r" end
    return { text = label, sort = e.sort, zoneID = e.zoneID, zoneName = e.zoneName, townName = e.townName }
  end

  -- A unit sorts as one block: a matching zone with its towns, or a single entry.
  -- Zone units by map id, and by name for towns whose zone the index lists under another id.
  local units, zoneUnit, zoneUnitByName = {}, {}, {}
  local function ZoneUnit(zoneID, rank, sort)
    local unit = zoneUnit[zoneID] or zoneUnitByName[sort]
    if not unit then
      unit = { rank = rank, sort = sort, zoneFirst = true, towns = {} }
      zoneUnit[zoneID] = unit
      zoneUnitByName[sort] = zoneUnitByName[sort] or unit
      units[#units + 1] = unit
    end
    return unit
  end
  for _, g in ipairs(tree) do
    for _, e in ipairs(g.entries) do
      local rank = e.kind == "place" and Rank(e.label) or nil
      if rank then
        local unit = zoneUnit[e.zoneID]
        if not unit then
          -- One unit per place map: a name found on two continents keeps two.
          unit = { rank = rank, sort = e.sort, zoneFirst = true, towns = {} }
          zoneUnit[e.zoneID] = unit
          zoneUnitByName[e.sort] = zoneUnitByName[e.sort] or unit
          units[#units + 1] = unit
        end
        unit.zone = unit.zone or Item(e, g)
      end
    end
  end
  for _, g in ipairs(tree) do
    for _, e in ipairs(g.entries) do
      if e.kind == "town" then
        local zoneRank = Rank(e.zoneName)
        if zoneUnit[e.zoneID] or zoneUnitByName[e.zoneName:lower()] or zoneRank then
          local unit = ZoneUnit(e.zoneID, zoneRank or 2, e.zoneName:lower())
          unit.towns[#unit.towns + 1] = Item(e, g)
        else
          local rank = Rank(e.townName)
          if rank then units[#units + 1] = { rank = rank, sort = e.townName:lower(), towns = { Item(e, g) } } end
        end
      elseif e.kind == "city" then
        local byCity, byZone = Rank(e.townName), Rank(e.zoneName)
        local rank = (byCity and byZone) and math.min(byCity, byZone) or byCity or byZone
        if rank then units[#units + 1] = { rank = rank, sort = e.sort, towns = { Item(e, g) } } end
      end
    end
  end
  table.sort(units, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.sort ~= b.sort then return a.sort < b.sort end
    return (a.zoneFirst and 1 or 2) < (b.zoneFirst and 1 or 2)
  end)

  local found = {}
  for _, unit in ipairs(units) do
    table.sort(unit.towns, function(a, b) return a.sort < b.sort end)
    for _, item in ipairs(unit.towns) do found[#found + 1] = item end
    if unit.zone then found[#found + 1] = unit.zone end
    if #found >= SUGGEST_MAX then break end
  end
  for i = #found, SUGGEST_MAX + 1, -1 do found[i] = nil end
  return found
end

-- Whether the Liminal Network section is listed (db.showOnlineList; map pins show either way).
local function ShowOnline()
  local db = NS.db or NS.DEFAULTS
  return db.showOnlineList ~= false
end

-- The green dot: someone there runs Innlight (or a compatible add-on) and is resting, so
-- Passage works. Scan-only rows (and empty ones) get no dot at all.
local function HasNetwork(dest)
  return #(dest.hosts or {}) > 0 and W.SourceSummary(dest) ~= "scan"
end

-- Named towns first, the zone-wide row last.
local function TownOrder(a, b)
  local az, bz = a.dest.level == "zone", b.dest.level == "zone"
  if az ~= bz then return bz end
  return (a.dest.town or "") < (b.dest.town or "")
end

-- Appends a header row per zone (with the zone's total) to `rows`, zones in the order they
-- first appear in `dests`, each followed by its towns unless the zone is collapsed. `dim`
-- marks Liminal Network rows.
local function AddZoneRows(rows, dests, dim)
  local zones, order = {}, {}
  for _, dest in ipairs(dests) do
    local z = zones[dest.zone]
    if not z then
      z = { kind = "header", zone = dest.zone, collapseKey = dest.zone, count = 0, towns = {}, dim = dim }
      zones[dest.zone] = z
      order[#order + 1] = z
    end
    z.count = z.count + #(dest.hosts or {})
    z.towns[#z.towns + 1] = { kind = "town", dest = dest, dim = dim }
  end
  for _, z in ipairs(order) do
    table.sort(z.towns, TownOrder)
    z.collapsed = collapsed[z.collapseKey] or false
    rows[#rows + 1] = z
    if not z.collapsed then
      for _, t in ipairs(z.towns) do rows[#rows + 1] = t end
    end
  end
end

-- online, scanned for a plan step's status (NS.Model.StepStatus): network players there, and
-- the players its last unexpired /who found (0 while it has not been searched).
local function StepCounts(status)
  local online = tonumber(status.online) or 0
  local scanned = 0
  if status.searchedAt then scanned = tonumber(status.scanned) or tonumber(status.count) or 0 end
  return online, scanned
end

-- "3 online · 20 scanned", "0 scanned" once searched; "not searched yet" before (after
-- "N online · " when network players are there), and the font for it.
local function StepCountText(status)
  local online, scanned = StepCounts(status)
  -- No answer from the server: its 0 means "unknown", not "nobody there".
  if status.timedOut then
    if online > 0 then return online .. " online · no answer", "GameFontHighlightSmall" end
    return "no answer", "GameFontDisableSmall"
  end
  if status.searchedAt then
    if online > 0 then return online .. " online · " .. scanned .. " scanned", "GameFontHighlightSmall" end
    return scanned .. " scanned", "GameFontDisableSmall"
  end
  if online > 0 then return online .. " online · not searched yet", "GameFontHighlightSmall" end
  return "not searched yet", "GameFontDisableSmall"
end

-- The Searched header's collapse key: its own, apart from a Liminal Network header of the
-- same zone.
local function PlanKey(plan)
  return "plan:" .. tostring(plan.zoneName or "?")
end

-- Searched holds the current search plan only (NS.Model.GetCurrentSearch), nothing from
-- earlier searches: a gold header with the plan's zone, then one row per step in plan order
-- (a zone's capitals, its towns, the zone itself; a town or a capital alone), each with its
-- counts from NS.Model.StepStatus, also before it is searched and when it found nobody.
-- Liminal Network holds every destination with network players that is not part of the
-- plan, by zone name (as NS.Model.Sorted gives them). An empty section has no row at all.
local function BuildRows()
  local rows = {}
  local plan = W.CurrentPlan()
  if plan then
    local zone = tostring(plan.zoneName or "?")
    local header = { kind = "header", zone = zone, collapseKey = PlanKey(plan), count = 0 }
    local steps = {}
    for i, step in ipairs(plan.steps) do
      local status = W.StepStatus(step)
      local online, scanned = StepCounts(status)
      header.count = header.count + online + scanned
      steps[i] = { kind = "step", step = step, status = status, zone = zone }
    end
    header.collapsed = collapsed[header.collapseKey] or false
    rows[#rows + 1] = { kind = "section", label = "Searched" }
    rows[#rows + 1] = header
    if not header.collapsed then
      for _, item in ipairs(steps) do rows[#rows + 1] = item end
    end
  end
  if ShowOnline() then
    local online = {}
    for _, dest in ipairs(NS.Model.Sorted()) do
      if HasNetwork(dest) and not (plan and W.InCurrentSearch(dest)) then online[#online + 1] = dest end
    end
    if #online > 0 then
      rows[#rows + 1] = { kind = "section", label = "Liminal Network" }
      AddZoneRows(rows, online, true)
    end
  end
  return rows
end

-- True when plan step `step` is the selected destination's.
local function StepSelected(step)
  if selectedKey == nil then return false end
  if step.key ~= nil and step.key == selectedKey then return true end
  return W.StepMatches(step, NS.Model.destinations[selectedKey])
end

-- "2 online", "3 scanned" (grey) or "2 online · 3 scanned", and the font for it.
local function CountText(dest)
  local net, scan = 0, 0
  for _, h in ipairs(dest.hosts or {}) do
    if h.source == "scan" then scan = scan + 1 else net = net + 1 end
  end
  if net > 0 and scan > 0 then return net .. " online · " .. scan .. " scanned", "GameFontHighlightSmall" end
  if net > 0 then return net .. " online", "GameFontHighlightSmall" end
  return scan .. " scanned", "GameFontDisableSmall"
end

-- Destination and step rows: the place's name, its zone (when the name is not the zone's
-- own) and who is there ("2 online · 3 scanned", "not searched yet").
local function RowTooltip(row)
  if not GameTooltip then return end
  local item = row.item
  if not item or (item.kind ~= "town" and item.kind ~= "step") then
    if type(GameTooltip.IsOwned) == "function" and GameTooltip:IsOwned(row) then GameTooltip:Hide() end
    return
  end
  local name, zone, count
  if item.kind == "step" then
    name, zone, count = tostring(item.step.label or "?"), item.zone, (StepCountText(item.status))
  else
    local dest = item.dest
    name, zone, count = dest.town or dest.zone or "?", dest.zone, (CountText(dest))
  end
  local dim, text = NS.Theme.dim, NS.Theme.text
  GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
  GameTooltip:SetText(name, 1, 1, 1)
  if zone and zone ~= name then GameTooltip:AddLine(zone, dim[1], dim[2], dim[3]) end
  GameTooltip:AddLine(count, text[1], text[2], text[3])
  GameTooltip:Show()
end

-- A whole-zone search outside a capital: its players are somewhere in the zone, not at a
-- known town, and the row says so. Town rows (a town's own search, a network host at an inn)
-- and capitals never do.
local function SpotUnknown(dest)
  return dest.level == "zone" and not dest.city and not dest.transient
    and #(dest.hosts or {}) > 0 and W.SourceSummary(dest) ~= "net"
end

local function TextWidth(fs)
  if type(fs.GetUnboundedStringWidth) == "function" then
    local ok, w = pcall(fs.GetUnboundedStringWidth, fs)
    if ok and tonumber(w) then return w end
  end
  return fs:GetStringWidth() or 0
end

-- Highlight for hover (never on a section row) and selection, and the Liminal Network dimming:
-- those rows, zone headers included, sit at DIM alpha until hovered or selected.
local function Paint(row)
  local item = row.item
  row.hovered = row.mouseOver and item ~= nil and item.kind ~= "section" or false
  W.SetRowState(row)
  local alpha = (item and item.dim and not row.hovered and not row.selected) and DIM or 1
  row.name:SetAlpha(alpha)
  row.count:SetAlpha(alpha)
  row.suffix:SetAlpha(alpha)
  row.dot:SetAlpha(alpha)
  row.toggle:SetAlpha(alpha)
end

local function RowBuilder(row)
  W.RowHighlight(row)

  row.toggle = row:CreateTexture(nil, "ARTWORK")
  row.toggle:SetSize(14, 14)
  row.toggle:SetPoint("LEFT", row, "LEFT", 2, 0)

  row.dot = W.StatusDot(row, 14)
  row.dot:SetPoint("LEFT", row, "LEFT", INDENT - 1, 0)

  row.count = W.Text(row, "GameFontHighlightSmall")
  row.count:SetPoint("RIGHT", row, "RIGHT", -4, 0)
  row.count:SetJustifyH("RIGHT")

  row.name = W.Text(row, "GameFontHighlight")
  row.suffix = W.Text(row, "GameFontDisableSmall")
  row.suffix:SetText("· spot unknown")
  row.suffix:Hide()

  -- Section rows: a faint gold rule from the label to the row's end.
  row.rule = row:CreateTexture(nil, "ARTWORK")
  row.rule:SetTexture(W.WHITE8X8)
  row.rule:SetVertexColor(1, 0.82, 0, 0.25)
  row.rule:SetHeight(1)
  row.rule:Hide()

  row:SetScript("OnEnter", function(self)
    self.mouseOver = true
    Paint(self)
    RowTooltip(self)
  end)
  row:SetScript("OnLeave", function(self)
    self.mouseOver = false
    Paint(self)
    if GameTooltip then GameTooltip:Hide() end
  end)
  row:SetScript("OnClick", function(self)
    local item = self.item
    if not item or item.kind == "section" then return end
    if item.kind == "header" then
      local key = item.collapseKey or item.zone
      collapsed[key] = not collapsed[key] or nil
      W.Sound(collapsed[key] and "IG_MAINMENU_OPTION_CHECKBOX_OFF" or "IG_MAINMENU_OPTION_CHECKBOX_ON")
      if NS.ListView.Refresh then NS.ListView.Refresh() end
    elseif item.kind == "step" then
      W.SelectStep(item.step, item.zone)
    else
      NS.Events:Fire("SELECT_DESTINATION", item.dest.key)
      if NS.MapView then NS.MapView:ShowDestination(item.dest) end
    end
  end)

  function row.Update(item)
    row.item = item
    row.name:ClearAllPoints()
    row.suffix:ClearAllPoints()
    row.suffix:Hide()
    row.rule:Hide()
    if item.kind == "section" then
      row.toggle:Hide()
      row.dot:Hide()
      row.count:SetText("")
      row.name:SetFontObject("GameFontNormalSmall")
      row.name:SetPoint("LEFT", row, "LEFT", 4, 0)
      row.name:SetText(item.label)
      row.name:SetWidth(math.max(1, TextWidth(row.name)))
      row.rule:ClearAllPoints()
      row.rule:SetPoint("LEFT", row.name, "RIGHT", 6, 0)
      row.rule:SetPoint("RIGHT", row, "RIGHT", -4, 0)
      row.rule:Show()
      row.selected = false
    elseif item.kind == "header" then
      row.toggle:SetTexture(item.collapsed and W.PLUS or W.MINUS)
      row.toggle:Show()
      row.dot:Hide()
      row.name:SetFontObject("GameFontNormal")
      row.name:SetPoint("LEFT", row, "LEFT", 20, 0)
      row.name:SetPoint("RIGHT", row.count, "LEFT", -6, 0)
      row.name:SetText(item.zone)
      row.count:SetFontObject("GameFontDisableSmall")
      row.count:SetText(Mages(item.count))
      row.selected = false
    elseif item.kind == "step" then
      -- A step of the current search: its label, the dot when network players are there,
      -- its counts ("0 scanned", "not searched yet").
      local online = StepCounts(item.status)
      row.toggle:Hide()
      row.dot:SetState("ok")
      row.dot:SetShown(online > 0)
      row.name:SetFontObject("GameFontHighlight")
      row.name:SetText(tostring(item.step.label or "?"))
      local countText, countFont = StepCountText(item.status)
      row.count:SetFontObject(countFont)
      row.count:SetText(countText)
      row.name:SetPoint("LEFT", row.dot, "RIGHT", 4, 0)
      row.name:SetPoint("RIGHT", row.count, "LEFT", -6, 0)
      row.selected = StepSelected(item.step)
    else
      local dest = item.dest
      row.toggle:Hide()
      -- No dot on scan-only rows; the name keeps its place, so the rows stay aligned.
      row.dot:SetState("ok")
      row.dot:SetShown(HasNetwork(dest))
      row.name:SetFontObject("GameFontHighlight")
      -- Zone-wide rows carry the zone's own name (Core sets town to it).
      row.name:SetText(dest.town or dest.zone or "?")
      local countText, countFont = CountText(dest)
      row.count:SetFontObject(countFont)
      row.count:SetText(countText)
      row.name:SetPoint("LEFT", row.dot, "RIGHT", 4, 0)
      if SpotUnknown(dest) then
        -- Name at its own width (cut short when the row is narrow), the grey note after it.
        local room = (row:GetWidth() or 0) - (INDENT + 17) - TextWidth(row.count) - 10 - TextWidth(row.suffix) - 4
        local want = TextWidth(row.name)
        row.name:SetWidth(math.max(1, room > 0 and math.min(want, room) or want))
        row.suffix:SetPoint("LEFT", row.name, "RIGHT", 4, 0)
        row.suffix:Show()
      else
        row.name:SetPoint("RIGHT", row.count, "LEFT", -6, 0)
      end
      row.selected = (dest.key == selectedKey)
    end
    Paint(row)
    -- Scrolling hands the row under the mouse another item: its tooltip follows.
    if row.mouseOver then RowTooltip(row) end
  end
end

-- A popup box (suggestions, fallback zone list): the inset look over an opaque backing, in
-- the DIALOG strata so it draws over the list and the detail panel.
local function Popup(parent)
  local box = W.Inset(parent)
  box:SetFrameStrata("DIALOG")
  box:EnableMouse(true)
  local fill = box:CreateTexture(nil, "BACKGROUND", nil, -8)
  fill:SetTexture(W.WHITE8X8)
  fill:SetVertexColor(0.02, 0.02, 0.03, 0.96)
  fill:SetPoint("TOPLEFT", box, "TOPLEFT", 2, -2)
  fill:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -2, 2)
  box:Hide()
  return box
end

--- Builds the search box, the zones dropdown, the hint line and the list inside `parent`
--- (the list inset). The search box and dropdown are parented to `searchParent` (the inset's
--- parent), drawn above the inset, so they stay when the compact window hides the list
--- inset under an open destination.
function NS.ListView.Create(parent, searchParent)
  local frame = CreateFrame("Frame", nil, parent)
  frame:SetAllPoints(parent)

  local searchLayer = CreateFrame("Frame", nil, searchParent or frame)
  searchLayer:SetAllPoints(searchParent or frame)
  searchLayer:SetFrameLevel(parent:GetFrameLevel() + 5)
  local search = W.SearchBox(searchLayer, "Search a zone or town")
  pcall(search.SetAltArrowKeyMode, search, false) -- Up/Down reach OnArrowPressed

  local hint = W.Text(frame, "GameFontDisableSmall")
  hint:SetHeight(12)

  local divider = frame:CreateTexture(nil, "ARTWORK")
  divider:SetTexture(W.WHITE8X8)
  divider:SetVertexColor(1, 1, 1, 0.08)
  divider:SetHeight(1)

  local list = W.List(frame, ROW_HEIGHT, RowBuilder)
  list:SetPoint("TOPLEFT", divider, "BOTTOMLEFT", 0, -6)
  list:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -4, 6)

  local empty = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  empty:SetPoint("TOPLEFT", list, "TOPLEFT", 12, -20)
  empty:SetPoint("TOPRIGHT", list, "TOPRIGHT", -12, -20)
  empty:SetJustifyH("CENTER")

  local picking = false -- set while a pick writes the place's name into the box
  local dirty = false   -- the list changed while it was not on screen; rebuilt on show

  local function Refresh()
    dirty = false
    local rows = BuildRows()
    list:SetItems(rows)
    if #rows > 0 then
      empty:Hide()
    else
      local text
      if not ShowOnline() then
        text = "Search a zone or town to see who is there.\nPlayers online elsewhere are hidden (Settings)."
      else
        text = "No Liminal Network players are listed right now.\nSearch a zone or town to see who is there."
      end
      empty:SetText(text)
      empty:Show()
    end
  end

  -- Model updates (network, the expiry sweep) while the list is not on screen (window
  -- closed, a destination open in the compact window) only mark it stale.
  local function RefreshIfShown()
    if frame:IsVisible() then
      Refresh()
    else
      dirty = true
    end
  end
  frame:SetScript("OnShow", function()
    if dirty then Refresh() end
  end)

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
    local zoneID, zoneName, townName = nil, nil, nil
    if text ~= "" then zoneID, zoneName, townName = Resolve(text) end
    if not zoneID then
      SetHint("")
      return
    end
    if IsPlace(zoneID) then
      SetHint("Press Enter to search " .. (townName or zoneName))
    else
      SetHint("Pick a zone or town in " .. zoneName)
    end
  end

  -- Popups ----------------------------------------------------------------------------------
  local suggest = Popup(searchLayer)
  local picker = nil -- the fallback zone list, built only when the dropdown menu is missing
  local suggestItems, active = {}, 0

  local function HideSuggest()
    suggest:Hide()
    suggestItems, active = {}, 0
  end

  local function ClosePopups()
    HideSuggest()
    if picker then picker:Hide() end
  end

  -- The box emptied (text deleted, the clear button, Escape): the search is over and only
  -- Liminal Network stays. A selected destination of that search without network players
  -- closes with it.
  local function ClearPlan()
    local plan = W.CurrentPlan()
    W.ClearRestart()
    if not plan then return end
    local selected = selectedKey ~= nil and NS.Model.destinations[selectedKey] or nil
    local wasStep = selected ~= nil and W.PlanStepFor(plan, selected) ~= nil
    W.SetPlan(nil)
    if wasStep and not HasNetwork(selected) then NS.Events:Fire("SELECT_DESTINATION", nil) end
    Refresh()
  end

  -- Searches a place picked from a suggestion, the zones dropdown or Enter. Its search plan
  -- (NS.Model.SearchPlan: one step for a town or a capital; the capitals, the towns and the
  -- zone itself for a zone) becomes the current search, the picked name stays in the box,
  -- the first step's /who goes out and its destination opens, all inside this click or key
  -- press (/who needs that hardware event). While a /who runs or the game's cooldown lasts
  -- nothing is sent: the Search button already says "Searching…" or "Search again in Ns".
  -- Continents (and a Core without search plans) open the SELECT_ZONE placeholder;
  -- continents are never searched.
  -- The /who goes out before anything else happens: on Forever a /who whose clicked button
  -- (a suggestion row, a zone-list row) is hidden or disabled first is dropped silently, so
  -- the popups close, the box changes and the place opens only after it is sent.
  local function OpenPlace(item)
    if not item or not item.zoneID then return end
    local place = IsPlace(item.zoneID)
    local plan = place and W.MakePlan(item.zoneID, item.townName) or nil
    local first = plan and plan.steps[1] or nil
    if first then
      if W.SearchFree() then W.RunStep(first) end
    elseif place and W.SearchFree() and NS.Scan and type(NS.Scan.Request) == "function" then
      local entry = W.TownEntry(item.zoneID, item.townName)
      NS.Scan.Request(item.zoneID, (entry and not entry.city) and entry.name or nil)
    end

    ClosePopups()
    W.Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
    picking = true
    search:SetText(PickName(item))
    search:ClearFocus()
    picking = false
    SetHint("")
    W.ClearRestart()
    W.SetPlan(plan)
    if first then
      W.SelectStep(first, plan.zoneName)
    else
      NS.Events:Fire("SELECT_ZONE", item.zoneID, item.zoneName, item.townName)
    end
    Refresh()
  end

  -- Suggestions -------------------------------------------------------------------------------
  local suggestRows = {}
  -- Highlights the active row; the hint names what Enter picks (the active, else the first).
  local function PaintSuggest()
    for i, row in ipairs(suggestRows) do
      row.selected = (i == active)
      W.SetRowState(row)
    end
    local pick = suggestItems[active > 0 and active or 1]
    if pick then SetHint("Press Enter to search " .. PickName(pick)) end
  end

  for i = 1, SUGGEST_MAX do
    local row = CreateFrame("Button", nil, suggest)
    row:SetHeight(SUGGEST_ROW)
    row:SetPoint("TOPLEFT", suggest, "TOPLEFT", 5, -(5 + (i - 1) * SUGGEST_ROW))
    row:SetPoint("TOPRIGHT", suggest, "TOPRIGHT", -5, -(5 + (i - 1) * SUGGEST_ROW))
    row:RegisterForClicks("LeftButtonUp")
    W.RowHighlight(row)
    row.text = W.Text(row, "GameFontHighlight")
    row.text:SetPoint("LEFT", row, "LEFT", 6, 0)
    row.text:SetPoint("RIGHT", row, "RIGHT", -6, 0)
    row.index = i
    row:SetScript("OnEnter", function(self)
      active = self.index
      PaintSuggest()
    end)
    row:SetScript("OnClick", function(self) OpenPlace(suggestItems[self.index]) end)
    suggestRows[i] = row
  end

  local function ShowSuggest(text)
    local items = Suggestions(text)
    if #items == 0 then
      HideSuggest()
      return
    end
    suggestItems, active = items, 0
    for i, row in ipairs(suggestRows) do
      local item = items[i]
      row:SetShown(item ~= nil)
      if item then row.text:SetText(item.text) end
    end
    suggest:SetHeight(10 + #items * SUGGEST_ROW)
    PaintSuggest()
    suggest:Show()
  end

  local function MoveActive(step)
    local n = #suggestItems
    if n == 0 then return end
    active = active + step
    if active < 1 then active = n elseif active > n then active = 1 end
    PaintSuggest()
  end

  -- Search box scripts (hooked: SearchBoxTemplate keeps its clear button and placeholder) --
  -- Typing shows the suggestions; a pick writes the place's name (no suggestions then).
  -- Emptying the box ends the current search (compact: back to the list).
  search:HookScript("OnTextChanged", function(self, userInput)
    local text = strtrim(self:GetText() or "")
    if text == "" then
      HideSuggest()
      SetHint("")
      ClearPlan()
      if NS.Window and NS.Window.OnSearchTyped then NS.Window.OnSearchTyped() end
      return
    end
    if not userInput or picking then return end
    TypingHint(text)
    ShowSuggest(text)
    if picker then picker:Hide() end
    if NS.Window and NS.Window.OnSearchTyped then NS.Window.OnSearchTyped() end
  end)

  search:HookScript("OnArrowPressed", function(self, key)
    if key ~= "UP" and key ~= "DOWN" then return end
    if not suggest:IsShown() then ShowSuggest(self:GetText()) end
    MoveActive(key == "UP" and -1 or 1)
  end)

  -- Enter: the highlighted (else the first) suggestion; with none shown, whatever the text
  -- names. W.SearchBox has already cleared the focus, but the popup closes a frame later.
  -- OpenPlace sends before it closes anything; the other branches send nothing.
  search:HookScript("OnEnterPressed", function(self)
    if suggest:IsShown() and #suggestItems > 0 then
      OpenPlace(suggestItems[active > 0 and active or 1])
      return
    end
    local text = strtrim(self:GetText() or "")
    local zoneID, zoneName, townName = nil, nil, nil
    if text ~= "" then zoneID, zoneName, townName = Resolve(text) end
    if zoneID then
      OpenPlace({ zoneID = zoneID, zoneName = zoneName, townName = townName })
      return
    end
    HideSuggest()
    if text ~= "" then SetHint("No zone or town named that", HINT_SECONDS) end
  end)

  -- Escape empties the box, which ends the current search.
  search:HookScript("OnEscapePressed", function(self)
    HideSuggest()
    if strtrim(self:GetText() or "") ~= "" then self:SetText("") end
  end)

  search:HookScript("OnEditFocusGained", function(self)
    local text = strtrim(self:GetText() or "")
    if #text >= SUGGEST_MIN then ShowSuggest(text) end
  end)

  -- Focus leaves the box: close the suggestions a frame later, unless the mouse is on them
  -- (a click on a row lands after the focus is gone).
  search:HookScript("OnEditFocusLost", function()
    if not (C_Timer and C_Timer.After) then
      if not suggest:IsMouseOver() then HideSuggest() end
      return
    end
    C_Timer.After(0, function()
      if not search:HasFocus() and not suggest:IsMouseOver() then HideSuggest() end
    end)
  end)

  -- World zones dropdown -----------------------------------------------------------------------
  -- A place-list entry: a zone (its capitals, towns and the zone itself), "Zone / Town" (that
  -- town) or a capital (its city).
  local function OpenEntry(e)
    OpenPlace({ zoneID = e.zoneID, zoneName = e.zoneName, townName = e.townName })
  end

  -- One submenu per continent (then "Other"), each one flat, alphabetical list of entries.
  local function BuildZoneMenu(root)
    local tree = PlaceTree()
    if #tree == 0 then
      if type(root.CreateTitle) == "function" then root:CreateTitle("No zones known yet") end
      return
    end
    for _, c in ipairs(tree) do
      local sub = root:CreateButton(c.name)
      if type(sub.SetScrollMode) == "function" then pcall(sub.SetScrollMode, sub, MENU_MAX_H) end
      for _, e in ipairs(c.entries) do
        -- The menu callbacks run inside the click, so the pick can search.
        sub:CreateButton(e.label, function() OpenEntry(e) end)
      end
    end
  end

  -- WowStyle1DropdownTemplate exactly as the game draws it (its own art, untouched, and its
  -- own height), labelled "Zones", with a generated menu: one submenu per continent, then
  -- "Other". Only a template width over DROPDOWN_MAX_W is narrowed, so the search box keeps
  -- its room; a template with no size at all gets DROPDOWN_MAX_W x DROPDOWN_H.
  local function MenuDropdown()
    local ok, dd = pcall(CreateFrame, "DropdownButton", nil, searchLayer, "WowStyle1DropdownTemplate")
    if not ok or not dd then return nil end
    if type(dd.SetupMenu) ~= "function"
        or not pcall(dd.SetupMenu, dd, function(_, root) BuildZoneMenu(root) end) then
      dd:Hide()
      return nil
    end
    if type(dd.SetDefaultText) == "function" then pcall(dd.SetDefaultText, dd, "Zones") end
    local width, height = dd:GetWidth() or 0, dd:GetHeight() or 0
    if width < 1 or height < 1 then
      dd:SetSize(DROPDOWN_MAX_W, DROPDOWN_H)
    elseif width > DROPDOWN_MAX_W then
      dd:SetWidth(DROPDOWN_MAX_W)
    end
    -- Open the menu under the button, right-aligned with the sidebar.
    if type(dd.SetMenuAnchor) == "function" and type(AnchorUtil) == "table"
        and type(AnchorUtil.CreateAnchor) == "function" then
      local okAnchor, anchor = pcall(AnchorUtil.CreateAnchor, "TOPRIGHT", dd, "BOTTOMRIGHT", 0, -2)
      if okAnchor and anchor then pcall(dd.SetMenuAnchor, dd, anchor) end
    end
    return dd
  end

  -- Fallback: a borderless "v" glyph button opening our own list (continent headers, then
  -- that continent's entries, all at one indent).
  local function Pickable(item) return item ~= nil and item.kind == "entry" end

  local function ListDropdown()
    local btn = W.GlyphButton(searchLayer, "v", DROPDOWN_W, DROPDOWN_H)
    picker = Popup(searchLayer)
    picker:SetSize(PICKER_W, PICKER_H)
    picker:SetPoint("TOPRIGHT", btn, "BOTTOMRIGHT", 0, -2)

    local zoneList = W.List(picker, PICKER_ROW, function(row)
      W.RowHighlight(row)
      row.text = W.Text(row, "GameFontHighlight")
      row:SetScript("OnEnter", function(self)
        self.hovered = Pickable(self.item)
        W.SetRowState(self)
      end)
      row:SetScript("OnLeave", function(self)
        self.hovered = false
        W.SetRowState(self)
      end)
      row:SetScript("OnClick", function(self)
        if Pickable(self.item) then OpenEntry(self.item.entry) end
      end)
      function row.Update(item)
        row.item = item
        row.text:ClearAllPoints()
        row.text:SetPoint("RIGHT", row, "RIGHT", -4, 0)
        if item.kind == "header" then
          row.text:SetFontObject("GameFontNormal")
          row.text:SetPoint("LEFT", row, "LEFT", 4, 0)
        else
          row.text:SetFontObject("GameFontHighlight")
          row.text:SetPoint("LEFT", row, "LEFT", 16, 0)
        end
        row.text:SetText(item.name)
        row.hovered = false
        W.SetRowState(row)
      end
    end)
    zoneList:SetPoint("TOPLEFT", picker, "TOPLEFT", 6, -6)
    zoneList:SetPoint("BOTTOMRIGHT", picker, "BOTTOMRIGHT", -4, 6)

    btn:SetScript("OnClick", function()
      if picker:IsShown() then
        picker:Hide()
        return
      end
      HideSuggest()
      local items = {}
      for _, c in ipairs(PlaceTree()) do
        items[#items + 1] = { kind = "header", name = c.name }
        for _, e in ipairs(c.entries) do
          items[#items + 1] = { kind = "entry", name = e.label, entry = e }
        end
      end
      if #items == 0 then items[1] = { kind = "header", name = "No zones known yet" } end
      zoneList.offset = 0
      picker:Show()
      zoneList:SetItems(items)
      W.Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
    end)
    return btn
  end

  local zonesButton = MenuDropdown() or ListDropdown()
  NS.ListView.dropdownKind = picker and "list" or "menu"
  -- The search box (and its suggestions) make room for the button as wide as it really is.
  local zonesW = math.floor((zonesButton:GetWidth() or 0) + 0.5)
  if zonesW < 1 then zonesW = DROPDOWN_W end
  W.Tooltip(zonesButton, "World zones", "Pick a zone, a town (Zone / Town) or a capital from any "
    .. "continent: it opens and is searched right away.")

  NS.Events:Register("DESTINATIONS_CHANGED", NS.ListView, RefreshIfShown)
  -- The faction filter changed (Settings): the place list holds other places now. Open
  -- suggestions were built from the old list, so they close; the next keystroke rebuilds them.
  NS.Events:Register("FACTION_FILTER_CHANGED", NS.ListView, function()
    NS.ListView.ResetPlaces()
    ClosePopups()
    RefreshIfShown()
  end)
  -- A plan set from elsewhere names its place in an empty box (a pick has already written it).
  NS.Events:Register("SEARCH_CHANGED", NS.ListView, function()
    local plan = W.CurrentPlan()
    if plan and not picking and not search:HasFocus() and strtrim(search:GetText() or "") == "" then
      picking = true
      search:SetText(tostring(plan.townName or plan.zoneName or ""))
      picking = false
    end
    RefreshIfShown()
  end)

  -- SEARCH_REQUESTED(zoneID, townName|nil, destKey): a map pin clicked on its own zone map.
  -- Searched exactly like a pick, synchronously, so the /who still goes out inside the click.
  -- A capital is named by its city, as the dropdown names it.
  NS.Events:Register("SEARCH_REQUESTED", NS.ListView, function(zoneID, townName, destKey)
    if not zoneID then return end
    local dest = destKey ~= nil and NS.Model.destinations[destKey] or nil
    local info = MapInfo(zoneID)
    local zoneName = (dest and dest.zone) or (info and info.name) or "?"
    if not townName and dest and dest.city then townName = dest.town end
    OpenPlace({ zoneID = zoneID, zoneName = zoneName, townName = townName })
  end)

  -- The selected destination's row, in either section: its own row, or its plan step's.
  local function IsRowOf(item, key, dest)
    if item.kind == "town" then return item.dest.key == key end
    if item.kind == "step" then
      return (item.step.key ~= nil and item.step.key == key) or W.StepMatches(item.step, dest)
    end
    return false
  end

  NS.Events:Register("SELECT_DESTINATION", NS.ListView, function(key)
    selectedKey = key
    local dest = key and NS.Model.destinations[key]
    local refreshed = false
    if dest then
      -- Its zone header opens, in Liminal Network or in Searched.
      local plan = W.CurrentPlan()
      local keys = { dest.zone }
      if plan and W.PlanStepFor(plan, dest) then keys[2] = PlanKey(plan) end
      for _, k in ipairs(keys) do
        if k and collapsed[k] then
          collapsed[k] = nil
          refreshed = true
        end
      end
      if refreshed then Refresh() end
    end
    -- A place opened from the search may not be on the list yet, or at all (an empty zone
    -- pick is left out of NS.Model.Sorted).
    for pass = 1, 2 do
      for i, item in ipairs(list.items) do
        if IsRowOf(item, key, dest) then
          list:ScrollTo(i)
          return
        end
      end
      if pass == 1 and key and not refreshed then Refresh() else break end
    end
    list:Refresh()
  end)

  --- Full: search (with the dropdown at its right) and hint stacked at the top of the list
  --- inset. Compact: both move up into the band beside the portrait (`window`, geometry
  --- `L`), the hint stays at the top of the inset.
  function NS.ListView.SetCompact(on, window, L)
    ClosePopups()
    search:ClearAllPoints()
    hint:ClearAllPoints()
    zonesButton:ClearAllPoints()
    local hintTop
    if on and window and L then
      local top = L.top + 9
      zonesButton:SetPoint("RIGHT", window, "TOPRIGHT", -(L.right + 6), -(top + 10))
      search:SetPoint("TOPLEFT", window, "TOPLEFT", L.crumbLeft + 6, -top)
      search:SetPoint("TOPRIGHT", window, "TOPRIGHT", -(L.right + 6 + zonesW + 6), -top)
      hintTop = 6
    else
      zonesButton:SetPoint("RIGHT", frame, "TOPRIGHT", -6, -18)
      search:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -8)
      search:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -(6 + zonesW + 6), -8)
      hintTop = 31
    end
    -- Suggestions span the search box and the dropdown.
    suggest:ClearAllPoints()
    suggest:SetPoint("TOPLEFT", search, "BOTTOMLEFT", -6, -2)
    suggest:SetPoint("TOPRIGHT", search, "BOTTOMRIGHT", zonesW + 6, -2)
    hint:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -hintTop)
    hint:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -hintTop)
    divider:ClearAllPoints()
    divider:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -(hintTop + 12 + 5))
    divider:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -(hintTop + 12 + 5))
  end

  NS.ListView.frame = frame
  NS.ListView.search = search
  NS.ListView.zonesButton = zonesButton
  NS.ListView.Refresh = Refresh
  NS.ListView.ClosePopups = ClosePopups
  NS.ListView.SetCompact(false)
  Refresh()

  return frame
end
