local ADDON, NS = ...

-- Destinations model: settlements with hosts, merge rules, events (spec 4.2).
NS.Model = NS.Model or {}
NS.Model.destinations = NS.Model.destinations or {}
-- Destinations Rebuild keeps (same table, emptied, transient) when no host lands there
-- any more. NS.Model.keepKeys is a set { [key] = true }: SetCurrentSearch puts the current
-- search's destination keys in it and takes them out again when the search changes or is
-- cleared. NS.Model.keepKey is the destination the UI has selected (set and cleared by
-- the UI only), kept the same way.
NS.Model.keepKey = NS.Model.keepKey or nil
NS.Model.keepKeys = NS.Model.keepKeys or {}

local NEAR = 0.06 -- normalized distance for the nearest-settlement match

local SCAN_TTL = 15 * 60 -- /who results expire after 15 minutes (spec 4.2); a search step
                        -- counts as done for as long as its result lasts
local TIMEOUT_TTL = 60   -- a /who that got no answer (timedOut) is kept this long only: a
                        -- server throttle or a blocked /who looks just like an empty town
local SCAN_SWEEP = 60    -- seconds between expiry sweeps

local networkHosts = {}
local demoHosts = {}
local demoOn = false
-- /who results by destination key: the zone-wide key for a whole-zone search (the city's
-- in a capital zone), zoneName .. "/" .. townName for a town search.
-- [key] = { zoneID, zoneName, town (settlement name, nil when zone-wide), players,
--           scannedAt, capped, found, timedOut (no answer: no players, short-lived) }
local scanResults = {}
local scanTicker = nil

-- The search plan the UI is walking (SearchPlan, SetCurrentSearch), or nil, and the keys
-- it put in NS.Model.keepKeys (so clearing it takes out only its own keys).
local currentSearch = nil
local searchKeys = {}

-- Passage answers by name key (NameKey of the name the library gave): { answer, at }.
-- Rebuild copies them onto the matching hosts as host.answer / host.answerAt, so an answer
-- survives the host list being rebuilt. Kept for ANSWER_TTL seconds.
local answers = {}
local ANSWER_TTL = 15 * 60

-- Every key Rebuild keeps: NS.Model.keepKeys plus the selected NS.Model.keepKey.
local function KeptKeys()
  local keep = {}
  if type(NS.Model.keepKeys) == "table" then
    for key, on in pairs(NS.Model.keepKeys) do
      if on then keep[key] = true end
    end
  end
  if NS.Model.keepKey ~= nil then keep[NS.Model.keepKey] = true end
  return keep
end

-- Ten fake hosts spread over six settlements across both continents, mixing classes
-- that can host a mage visitor. Used only by /inn demo while validating the map/list UI.
local DEMO_HOSTS = {
  { name = "Jaina",     full = "Jaina",     zone = "Elwynn Forest",  subzone = "Goldshire",      class = "MAGE",    level = 60, faction = "Alliance" },
  { name = "Antonidas", full = "Antonidas", zone = "Elwynn Forest",  subzone = "Goldshire",      class = "MAGE",    level = 58, faction = "Alliance" },
  { name = "Modera",    full = "Modera",    zone = "Stormwind City", subzone = "Stormwind",      class = "PRIEST",  level = 45, faction = "Alliance" },
  { name = "Pained",    full = "Pained",    zone = "Stormwind City", subzone = "Stormwind",      class = "WARRIOR", level = 40, faction = "Alliance" },
  { name = "Khadgar",   full = "Khadgar",   zone = "Ironforge",      subzone = "Ironforge",      class = "MAGE",    level = 60, faction = "Alliance" },
  { name = "Falstad",   full = "Falstad",   zone = "Ironforge",      subzone = "Ironforge",      class = "WARRIOR", level = 50, faction = "Alliance" },
  { name = "Rehgar",    full = "Rehgar",    zone = "Orgrimmar",      subzone = "Orgrimmar",      class = "PRIEST",  level = 55, faction = "Horde" },
  { name = "Thrall",    full = "Thrall",    zone = "Orgrimmar",      subzone = "Orgrimmar",      class = "WARRIOR", level = 60, faction = "Horde" },
  { name = "Cairne",    full = "Cairne",    zone = "Thunder Bluff",  subzone = "Thunder Bluff",  class = "MAGE",    level = 52, faction = "Horde" },
  { name = "Vol'jin",   full = "Vol'jin",   zone = "Durotar",        subzone = "Razor Hill",     class = "PRIEST",  level = 48, faction = "Horde" },
}

-- Settlements keyed by zone map id, built once from the name-keyed data table so that
-- lookups do not depend on the client's language. Not kept while the zone index resolves
-- nothing yet, so an early call cannot leave it empty for the session.
local settlementsByMap = nil
local function SettlementIndex()
  if settlementsByMap then return settlementsByMap end
  local index = {}
  for zoneName, list in pairs(NS.Settlements or {}) do
    local id = NS.Maps.ZoneID(zoneName)
    if id then index[id] = list end
  end
  if next(index) then settlementsByMap = index end
  return index
end

local function SettlementsFor(zoneID)
  if not zoneID then return nil end
  return SettlementIndex()[zoneID]
end

local function MakeDestination(zoneName, townName, mapID, x, y, level)
  return {
    key = zoneName .. "/" .. townName,
    town = townName,
    zone = zoneName,
    mapID = mapID,
    x = x,
    y = y,
    level = level,
    hosts = {},
  }
end

-- The zone's settlement marked `city = true` (a capital), or nil.
local function CityOf(zoneID)
  for _, s in ipairs(SettlementsFor(zoneID) or {}) do
    if s.city then return s end
  end
  return nil
end

-- The zone's settlement named `townName` (case-insensitive, trimmed), or nil.
local function FindSettlement(zoneID, townName)
  if type(townName) ~= "string" then return nil end
  local q = strtrim(townName):lower()
  if q == "" then return nil end
  for _, s in ipairs(SettlementsFor(zoneID) or {}) do
    if type(s.name) == "string" and s.name:lower() == q then return s end
  end
  return nil
end

-- The settlement a town search of `townName` is attributed to, or nil when it counts as
-- a whole-zone search: no town, a capital zone (the city is the whole zone), or a name that
-- is not one of the zone's settlements (the zone's own name included).
local function ScanTown(zoneID, townName)
  if not townName or CityOf(zoneID) then return nil end
  return FindSettlement(zoneID, townName)
end

-- The scanResults key for a search: the settlement's destination key for a town, else the
-- zone-wide destination's (the city's in a capital zone).
local function ScanKey(zoneID, zoneName, town)
  if town then return zoneName .. "/" .. town.name end
  local city = CityOf(zoneID)
  return zoneName .. "/" .. (city and city.name or zoneName)
end

-- The destination for a host known only by zone (/who rows, EnsureZone, no settlement
-- match): the capital itself in a city zone, else a zone-level destination named after
-- the zone at the zone's centre.
local function ZoneWideDestination(zoneID, zoneName)
  local city = CityOf(zoneID)
  if city then
    local dest = MakeDestination(zoneName, city.name, zoneID, city.x, city.y, "town")
    dest.city = true
    return dest
  end
  local cx, cy = NS.Maps.ZoneCenter(zoneID, zoneID)
  return MakeDestination(zoneName, zoneName, zoneID, cx or 0.5, cy or 0.5, "zone")
end

-- The zone-level map id and its localized name for any map id, or nil when unknown.
local function ZoneAndName(mapID)
  mapID = tonumber(mapID)
  if not mapID then return nil end
  local id, name = NS.Maps.ZoneFromMap(mapID)
  local zoneID = id or mapID
  name = NS.Platform.ReadString(name)
  if not name and C_Map and C_Map.GetMapInfo then
    local ok, info = pcall(C_Map.GetMapInfo, zoneID)
    name = ok and type(info) == "table" and NS.Platform.ReadString(info.name) or nil
  end
  if not name then return nil end
  return zoneID, name
end

-- The destination template for a place (not stored): the zone-wide destination for no
-- `townName`, the zone's own name, or any name in a capital zone; else the settlement's
-- town-level destination. nil when `zoneID` is not a known map or `townName` is not one of
-- the zone's settlements (case-insensitive). Also returns the zone-level map id.
local function PlaceTemplate(zoneID, townName)
  local id, name = ZoneAndName(zoneID)
  if not id then return nil end
  local wanted = type(townName) == "string" and strtrim(townName):lower() or ""
  if CityOf(id) or wanted == "" or wanted == name:lower() then
    return ZoneWideDestination(id, name), id
  end
  local s = FindSettlement(id, townName)
  if not s then return nil end
  return MakeDestination(name, s.name, id, s.x, s.y, "town"), id
end

-- The stored destination `dest` stands for: same key, else same map and granularity (a
-- network host may have named the zone in another language). nil when there is none.
local function FindExisting(dest)
  local found = NS.Model.destinations[dest.key]
  if found then return found end
  for _, d in pairs(NS.Model.destinations) do
    if d.mapID == dest.mapID and d.level == dest.level
        and (dest.level == "zone" or d.town == dest.town) then
      return d
    end
  end
  return nil
end

-- The host's position on the zone map: as sent when host.map is the zone itself, projected
-- when host.map is one of the zone's child maps (a district, a cave), else nil.
local function PositionOnZone(host, zoneID)
  local x, y = tonumber(host.x), tonumber(host.y)
  if not host.map or not x or not y then return nil end
  if host.map == zoneID then return x, y end
  if NS.Maps.IsAncestor(zoneID, host.map) then
    return NS.Maps.Project(host.map, x, y, zoneID)
  end
  return nil
end

-- Capital zones are one destination: every host there lands on the city. Elsewhere, the
-- nearest settlement within NEAR of the host's position on the zone map, else a subzone
-- name match, else the zone-wide destination.
local function ResolveDestination(host, zoneID, zoneName)
  local settlements = SettlementsFor(zoneID)
  if not settlements or CityOf(zoneID) then return ZoneWideDestination(zoneID, zoneName) end

  local px, py = PositionOnZone(host, zoneID)
  if px and py then
    local best, bestDist
    for _, s in ipairs(settlements) do
      local dx, dy = px - s.x, py - s.y
      local dist = math.sqrt(dx * dx + dy * dy)
      if not bestDist or dist < bestDist then
        best, bestDist = s, dist
      end
    end
    if best and bestDist <= NEAR then
      return MakeDestination(zoneName, best.name, zoneID, best.x, best.y, "town")
    end
  end

  local subzone = type(host.subzone) == "string" and host.subzone:lower() or nil
  if subzone then
    for _, s in ipairs(settlements) do
      if s.name:lower() == subzone then
        return MakeDestination(zoneName, s.name, zoneID, s.x, s.y, "town")
      end
    end
  end

  return ZoneWideDestination(zoneID, zoneName)
end

-- db.hideOtherFaction (Settings), read on every call: it can change at any time.
local function HideOtherFaction()
  local db = NS.db or NS.DEFAULTS
  return db ~= nil and db.hideOtherFaction == true
end

--- True when settlement `s` (a Data/Settlements.lua entry) belongs to the player's side: it
--- has no faction tag, the tag is the player's faction, or the player's faction is not known
--- yet (nothing is judged on a guess). The pure test, whatever the settings say.
function NS.Model.OwnFaction(s)
  if type(s) ~= "table" then return false end
  if not s.faction then return true end
  local mine = NS.Platform.Faction()
  return mine == nil or s.faction == mine
end

--- True when settlement `s` is offered to the player: always, unless db.hideOtherFaction is
--- on, then only their own side's (NS.Model.OwnFaction). Only for places *offered* to the
--- player (suggestion discs, the place list); a place where players were found is never
--- filtered with it.
function NS.Model.UsableSettlement(s)
  if type(s) ~= "table" then return false end
  return NS.Model.OwnFaction(s) or not HideOtherFaction()
end

--- Settings: hides (on) or shows again (off) the other faction's towns and capitals in the
--- place list and the "?" discs. Fires FACTION_FILTER_CHANGED(on): the list drops its cached
--- place list and both maps redraw on it.
function NS.Model.SetHideOtherFaction(on)
  on = on and true or false
  if NS.db then NS.db.hideOtherFaction = on end
  NS.Events:Fire("FACTION_FILTER_CHANGED", on)
end

--- The town a quick search of `zoneID` should target: the capital for a capital zone
--- (whatever its faction: a capital zone is one destination, and callers ask this about
--- discs that already have players on them), else the first settlement of the player's own
--- side (NS.Model.OwnFaction), whatever db.hideOtherFaction says: a Horde player searching
--- Hillsbrad must land on Tarren Mill, not Southshore. With only the other side's inns there,
--- the first of them while the faction filter is off, else nil (the search then covers the
--- whole zone). nil when the zone has no known inn.
function NS.Model.PrimaryTown(zoneID)
  local list = SettlementsFor(zoneID)
  if not list or #list == 0 then return nil end
  for _, s in ipairs(list) do if s.city then return s end end
  -- Faction not known yet (early login): only an untagged inn is a safe pick, OwnFaction
  -- would accept either side's then.
  local mine = NS.Platform.Faction()
  for _, s in ipairs(list) do
    if (mine and NS.Model.OwnFaction(s)) or (not mine and not s.faction) then return s end
  end
  if HideOtherFaction() then return nil end
  return list[1]
end

--- Replaces the network host list and rebuilds the destinations.
function NS.Model.SetNetworkHosts(hosts)
  networkHosts = hosts or {}
  NS.Model.Rebuild()
end

--- Toggles the ten fake demo hosts on/off and rebuilds.
function NS.Model.ToggleDemo()
  demoOn = not demoOn
  demoHosts = demoOn and DEMO_HOSTS or {}
  NS.Print(demoOn and ("demo hosts on (" .. #DEMO_HOSTS .. ")") or "demo hosts off")
  NS.Model.Rebuild()
end

-- Seconds a stored search stays valid: TIMEOUT_TTL for one that got no answer.
local function EntryTTL(entry)
  return entry.timedOut and TIMEOUT_TTL or SCAN_TTL
end

-- Drops scan results older than their TTL. Returns true when something expired.
local function ExpireScans()
  local now, expired = time(), false
  for key, entry in pairs(scanResults) do
    if now - (entry.scannedAt or 0) >= EntryTTL(entry) then
      scanResults[key] = nil
      expired = true
    end
  end
  if not next(scanResults) and scanTicker then
    scanTicker:Cancel()
    scanTicker = nil
  end
  return expired
end

local function EnsureScanTicker()
  if scanTicker or not C_Timer or not C_Timer.NewTicker then return end
  scanTicker = C_Timer.NewTicker(SCAN_SWEEP, function()
    if ExpireScans() then NS.Model.Rebuild() end
  end)
end

--- Stores one /who result and rebuilds. Without `townName` it is a whole-zone search,
--- stored on the zone-wide destination's key; with a settlement of the zone it is a town
--- search (z-"<town>"), stored on zoneName .. "/" .. townName. A capital zone's city and a
--- name that is not a settlement of the zone count as whole-zone. Replaces that place's
--- previous search only. players = { { name, full, class (class file or nil), level,
--- guild } }, any class: the scroll reaches every party member resting in town. Kept in
--- the given order (the order /who returned them). `capped` (the server's 50-row cap was
--- hit) and `found` (players there before the NS.SCAN_MAX cut) are optional. A search
--- that found nobody still leaves its destination standing (empty, transient, scannedAt
--- set) while that destination is kept (the current search's, or the selected one).
--- `timedOut` (no WHO_LIST_UPDATE arrived) stores "no answer" instead: no players, kept
--- for TIMEOUT_TTL (60 s) only, never read as "nobody there".
function NS.Model.SetScanResults(zoneID, zoneName, players, townName, capped, found, timedOut)
  zoneID = tonumber(zoneID)
  if not zoneID then return end
  zoneName = NS.Platform.ReadString(zoneName)
    or NS.Platform.ReadString((select(2, NS.Maps.ZoneFromMap(zoneID))))
    or tostring(zoneID)
  local town = ScanTown(zoneID, townName)
  local townKey = town and town.name or nil
  timedOut = timedOut and true or false
  local list = {}
  for _, m in ipairs((not timedOut and players) or {}) do
    if type(m) == "table" and (m.full or m.name) then list[#list + 1] = m end
  end
  -- Same place under another spelling of the zone name: replaced, not kept twice. A
  -- timeout keeps the players of a still-valid earlier result and only flags it.
  local kept
  for key, entry in pairs(scanResults) do
    if entry.zoneID == zoneID and entry.town == townKey then
      if timedOut and not entry.timedOut and entry.scannedAt
        and (time() - entry.scannedAt) < SCAN_TTL then kept = entry end
      scanResults[key] = nil
    end
  end
  if kept then
    list, capped, found = kept.players, kept.capped, kept.found
  end
  scanResults[ScanKey(zoneID, zoneName, town)] = {
    zoneID = zoneID,
    zoneName = zoneName,
    town = townKey,
    players = list,
    scannedAt = time(),
    capped = capped and true or false,
    found = kept and (kept.found or #list) or (timedOut and 0 or math.max(tonumber(found) or #list, #list)),
    timedOut = timedOut,
  }
  EnsureScanTicker()
  NS.Model.Rebuild()
end

--- scannedAt, count (players kept), capped, found (players there before the NS.SCAN_MAX
--- cut), timedOut (the /who got no answer: count 0 means "unknown", not "nobody"; such a
--- result lasts 60 s) of the latest unexpired search of that place, or nil when none: the
--- town's own search for a settlement `townName`, else the whole-zone search (also for a
--- capital's city, the zone's own name, or a name that is not a settlement there).
function NS.Model.ScanInfo(zoneID, townName)
  zoneID = tonumber(zoneID)
  if not zoneID then return nil end
  local town = ScanTown(zoneID, townName)
  local townKey = town and town.name or nil
  local now = time()
  for _, entry in pairs(scanResults) do
    if entry.zoneID == zoneID and entry.town == townKey
        and now - (entry.scannedAt or 0) < EntryTTL(entry) then
      return entry.scannedAt, #entry.players, entry.capped and true or false,
        entry.found or #entry.players, entry.timedOut and true or false
    end
  end
  return nil
end

-- Lowercase name key with Forever's "First-Surname" link form folded to "First Surname".
local function NameKey(name)
  if type(name) ~= "string" or name == "" then return nil end
  return strtrim((name:gsub("%-", " "))):lower()
end

-- True when a scanned player's key and a network host's key name the same player: the
-- full names are equal, or the scanned name has no surname and is the host's first name.
-- A scanned "first other" is never matched to a network "first" (another player can share
-- the first name), so it is never hidden behind that host.
local function SameName(scanKey, netKey)
  if not scanKey or not netKey then return false end
  if scanKey == netKey then return true end
  if scanKey:find(" ", 1, true) then return false end
  return netKey:match("^(%S+)") == scanKey
end

-- Copies a recorded, unexpired passage answer onto host entry `h` (answer, answerAt).
local function StampAnswer(h)
  if type(h) ~= "table" then return end
  local hk = NameKey(h.full) or NameKey(h.name)
  if not hk then return end
  local now = time()
  for key, rec in pairs(answers) do
    if now - (rec.at or 0) > ANSWER_TTL then
      answers[key] = nil
    elseif key == hk or SameName(key, hk) or SameName(hk, key) then
      h.answer, h.answerAt = rec.answer, rec.at
      return
    end
  end
end

--- Records a passage answer for `name` ("yes", "busy", "rest", "combat", "no", "noanswer",
--- "offline", "unlisted", "closed") and stamps it on every matching host now (host.answer,
--- host.answerAt); later rebuilds keep it for 15 minutes. Fires nothing: NS.Network fires
--- TRIP_CHANGED right after.
function NS.Model.SetAnswer(name, answer)
  local key = NameKey(name)
  if not key or type(answer) ~= "string" then return end
  answers[key] = { answer = answer, at = time() }
  for _, dest in pairs(NS.Model.destinations) do
    for _, h in ipairs(dest.hosts or {}) do
      if NS.Platform.SameName(h.full or h.name, name) then
        h.answer, h.answerAt = answer, answers[key].at
      end
    end
  end
end

--- The first host entry (any destination) naming `name`, and its destination, else nil.
--- Full-name matches win over first-name matches (NS.Platform.SameName).
function NS.Model.FindHost(name)
  if not NameKey(name) then return nil end
  local loose, looseDest
  for _, dest in pairs(NS.Model.destinations) do
    for _, h in ipairs(dest.hosts or {}) do
      local full = h.full or h.name
      if NameKey(full) == NameKey(name) then return h, dest end
      if not loose and NS.Platform.SameName(full, name) then loose, looseDest = h, dest end
    end
  end
  return loose, looseDest
end

--- The party/raid unit of `host` (a host entry or a name) when they are in the player's
--- group, else nil. Full-name compare, case-insensitive, tolerant of a missing surname on
--- either side.
function NS.Model.HostInParty(host)
  local name = host
  if type(host) == "table" then name = host.full or host.name end
  if type(name) ~= "string" then return nil end
  return NS.Platform.PartyUnitFor(name)
end

--- Orders a destination's host list in place and returns it: network hosts first, in the
--- order the library returned them, then scanned players in the order /who returned them.
--- Never sorts by level or name.
function NS.Model.SortHosts(list)
  if type(list) ~= "table" then return list end
  local net, scan = {}, {}
  for _, h in ipairs(list) do
    if type(h) == "table" and h.source == "scan" then
      scan[#scan + 1] = h
    else
      net[#net + 1] = h
    end
  end
  local n = 0
  for _, h in ipairs(net) do n = n + 1; list[n] = h end
  for _, h in ipairs(scan) do n = n + 1; list[n] = h end
  return list
end

--- Clears and rebuilds NS.Model.destinations from the current network + demo hosts and
--- the unexpired /who searches, then fires DESTINATIONS_CHANGED. Every destination named
--- by NS.Model.keepKeys or NS.Model.keepKey survives (same table, emptied, transient)
--- even when no host is left, and every step of the current search has its destination.
--- Any other empty destination is dropped.
function NS.Model.Rebuild()
  local keep = KeptKeys()
  local kept = {}
  for key in pairs(keep) do
    kept[key] = NS.Model.destinations[key]
  end
  wipe(NS.Model.destinations)
  -- Put back first so hosts landing on the same key fill the very table the UI holds.
  for key, dest in pairs(kept) do
    dest.hosts = {}
    dest.updated = nil
    dest.scannedAt = nil
    dest.timedOut = nil
    dest.transient = true
    NS.Model.destinations[key] = dest
  end
  local unresolved = {}

  local function Store(dest)
    local existing = FindExisting(dest)
    if existing then return existing end
    NS.Model.destinations[dest.key] = dest
    return dest
  end

  -- The current search's places exist even before anyone is found there (a step whose
  -- destination went missing is put back, empty and transient).
  for _, step in ipairs(currentSearch and currentSearch.steps or {}) do
    if not NS.Model.destinations[step.key] then
      local template = PlaceTemplate(step.zoneID, step.townName)
      if template then
        template.transient = true
        local dest = Store(template)
        if dest.key ~= step.key then
          if type(NS.Model.keepKeys) ~= "table" then NS.Model.keepKeys = {} end
          NS.Model.keepKeys[step.key], searchKeys[step.key] = nil, nil
          step.key, step.destKey = dest.key, dest.key
          NS.Model.keepKeys[dest.key], searchKeys[dest.key] = true, true
        end
        keep[dest.key] = true
      end
    end
  end

  local function Place(host)
    if type(host) ~= "table" then return end
    -- Prefer the map id the host's addon sent (locale independent); fall back to the
    -- zone name, which other clients send in their own language.
    local zoneID, zoneName
    if host.map then zoneID, zoneName = NS.Maps.ZoneFromMap(host.map) end
    if not zoneID and host.zone then
      zoneID = NS.Maps.ZoneID(host.zone)
      zoneName = host.zone
    end
    if not zoneID then
      local label = host.zone or ("map " .. tostring(host.map))
      unresolved[label] = (unresolved[label] or 0) + 1
      return
    end
    zoneName = zoneName or host.zone or "?"

    local dest = Store(ResolveDestination(host, zoneID, zoneName))
    table.insert(dest.hosts, {
      name = host.name,
      full = host.full or host.name,
      class = host.class,
      level = host.level,
      faction = host.faction,
      since = host.since,
      source = "net",
      x = host.x,
      y = host.y,
    })
    StampAnswer(dest.hosts[#dest.hosts])
    dest.updated = time()
  end

  for _, h in ipairs(networkHosts) do Place(h) end
  for _, h in ipairs(demoHosts) do Place(h) end

  -- Network names, so a scanned player who is also a network host is kept once (network wins).
  local netKeys = {}
  for _, list in ipairs({ networkHosts, demoHosts }) do
    for _, h in ipairs(list) do
      if type(h) == "table" then
        netKeys[#netKeys + 1] = NameKey(h.full)
        netKeys[#netKeys + 1] = NameKey(h.name)
      end
    end
  end
  local function IsNetworkHost(m)
    local key = NameKey(m.full) or NameKey(m.name)
    for i = 1, #netKeys do
      if SameName(key, netKeys[i]) then return true end
    end
    return false
  end

  -- /who rows only name the zone, but a town search (z-"<town>") finds exactly the
  -- players standing in that town: town searches land on the settlement (town-level, its
  -- coordinates), whole-zone searches on the zone-wide destination (the city itself in a
  -- capital zone). A player a town search found shows on that town only, not again on the
  -- zone; when two town searches of a zone list the same player, the newer one keeps them.
  -- A kept destination whose search found nobody still gets that search's scannedAt.
  ExpireScans()
  local claims = {} -- [zoneID] = { [name key] = the town search entry that keeps the player }
  for _, entry in pairs(scanResults) do
    if entry.town then
      local byName = claims[entry.zoneID] or {}
      claims[entry.zoneID] = byName
      for _, m in ipairs(entry.players) do
        local k = NameKey(m.full) or NameKey(m.name)
        local prev = k and byName[k]
        if k and (not prev or (entry.scannedAt or 0) > (prev.scannedAt or 0)) then
          byName[k] = entry
        end
      end
    end
  end

  for _, entry in pairs(scanResults) do
    local zoneID = entry.zoneID
    local zoneName = entry.zoneName or (select(2, NS.Maps.ZoneFromMap(zoneID))) or "?"
    local town = entry.town and FindSettlement(zoneID, entry.town)
    local template = town
      and MakeDestination(zoneName, town.name, zoneID, town.x, town.y, "town")
      or ZoneWideDestination(zoneID, zoneName)
    local claimed = claims[zoneID] or {}
    local dest = FindExisting(template)
    for _, m in ipairs(entry.players) do
      local k = NameKey(m.full) or NameKey(m.name)
      local owner = k and claimed[k]
      if not IsNetworkHost(m) and (not owner or owner == entry) then
        dest = dest or Store(template)
        table.insert(dest.hosts, {
          name = m.name or NS.Platform.ShortName(m.full),
          full = m.full or m.name,
          class = m.class,
          level = m.level,
          guild = m.guild,
          source = "scan",
          scannedAt = entry.scannedAt,
        })
        StampAnswer(dest.hosts[#dest.hosts])
        dest.updated = math.max(dest.updated or 0, entry.scannedAt or 0)
      end
    end
    if dest then
      dest.scannedAt = entry.scannedAt
      dest.timedOut = entry.timedOut or nil
    end
  end

  -- Network hosts first, then scans. A destination with hosts is no longer transient; an
  -- empty one (only kept ones can be empty here) stays only while it is kept.
  for key, dest in pairs(NS.Model.destinations) do
    if #dest.hosts > 0 then
      dest.transient = nil
      NS.Model.SortHosts(dest.hosts)
    elseif not keep[key] then
      NS.Model.destinations[key] = nil
    end
  end

  NS.Model.reportedUnresolved = NS.Model.reportedUnresolved or {}
  for zoneName in pairs(unresolved) do
    if not NS.Model.reportedUnresolved[zoneName] then
      NS.Model.reportedUnresolved[zoneName] = true
      NS.Print("zone not in the map index: \"" .. tostring(zoneName) .. "\" (hosts there are hidden)")
    end
  end

  NS.Events:Fire("DESTINATIONS_CHANGED")
end

-- The stored destination `template` stands for, else `template` stored empty and
-- transient. Only kept empty picks are worth keeping: other empty ones are dropped, unless
-- `noPrune` (a search plan creating several destinations at once).
local function EnsureDestination(template, noPrune)
  if not template then return nil end
  local dest = FindExisting(template)
  if dest then return dest end
  if not noPrune then
    local keep = KeptKeys()
    for key, d in pairs(NS.Model.destinations) do
      if d.transient and #d.hosts == 0 and not keep[key] then
        NS.Model.destinations[key] = nil
      end
    end
  end
  template.transient = true
  NS.Model.destinations[template.key] = template
  return template
end

--- The destination a zone pick opens, created empty when nobody is there: the zone-level
--- destination (town = zone name), or the city itself for a capital zone (level "town",
--- dest.city). A created one has hosts = {} and transient = true and is stored in
--- NS.Model.destinations; Rebuild drops it unless NS.Model.keepKeys or NS.Model.keepKey
--- names it. Fires no event. Returns nil when `zoneID` is not a known map.
function NS.Model.EnsureZone(zoneID)
  return EnsureDestination((PlaceTemplate(zoneID, nil)))
end

--- The destination a town pick opens, created empty when nobody is there (same rules as
--- EnsureZone): the settlement's town-level destination at its coordinates. A capital
--- zone gives the city destination whatever the name; no `townName`, or the zone's own
--- name, gives the zone's EnsureZone destination. Returns nil when `zoneID` is not a known
--- map or `townName` is not one of that zone's settlements (case-insensitive).
function NS.Model.EnsureTown(zoneID, townName)
  return EnsureDestination((PlaceTemplate(zoneID, townName)))
end

--- The settlements of a zone (any map id inside it works) as a new list of the data
--- entries { name, x, y, city, faction }, in data order, or nil when the zone has none. A
--- capital zone has exactly its city. The entries are shared with the data table: read only.
--- Every faction's inns are listed: positions and names of places that already have
--- players must always resolve. Callers that offer places to the player filter with
--- NS.Model.UsableSettlement themselves.
function NS.SettlementsByZone(zoneID)
  zoneID = tonumber(zoneID)
  if not zoneID then return nil end
  local list = SettlementsFor(zoneID)
  if not list then
    local id = NS.Maps.ZoneFromMap(zoneID)
    list = id and SettlementsFor(id)
  end
  if not list then return nil end
  local copy = {}
  for i, s in ipairs(list) do copy[i] = s end
  return copy
end

--- zoneID, zoneName (localized), townName (as written in the data) for a settlement name
--- (case-insensitive, trimmed), or nil when no zone has a settlement by that name.
function NS.Model.ZoneForSettlement(townName)
  if type(townName) ~= "string" then return nil end
  local q = strtrim(townName):lower()
  if q == "" then return nil end
  for zoneID, list in pairs(SettlementIndex()) do
    for _, s in ipairs(list) do
      if type(s.name) == "string" and s.name:lower() == q then
        local _, name = ZoneAndName(zoneID)
        return zoneID, name or s.name, s.name
      end
    end
  end
  return nil
end

--- "net" when every host came over the network, "mixed" when there are network hosts and
--- scanned players, "scan" when every host is scan-only (or there is none).
function NS.Model.SourceSummary(dest)
  local net, scan = false, false
  for _, h in ipairs((type(dest) == "table" and dest.hosts) or {}) do
    if h.source == "scan" then scan = true else net = true end
  end
  if net and scan then return "mixed" end
  if net then return "net" end
  return "scan"
end

--- Every destination except empty transient ones (zone picks with nobody there), sorted
--- by zone name then town name.
function NS.Model.Sorted()
  local list = {}
  for _, dest in pairs(NS.Model.destinations) do
    if not (dest.transient and #dest.hosts == 0) then
      list[#list + 1] = dest
    end
  end
  table.sort(list, function(a, b)
    if a.zone ~= b.zone then return a.zone < b.zone end
    return a.town < b.town
  end)
  return list
end

--- Total number of hosts across every destination.
function NS.Model.CountHosts()
  local n = 0
  for _, dest in pairs(NS.Model.destinations) do
    n = n + #dest.hosts
  end
  return n
end

-- Search plans --------------------------------------------------------------------------
-- On Forever every /who must run inside a hardware event (a click or a key press), so a
-- search of a whole zone cannot be chained: it is a PLAN of steps that the UI walks one
-- click at a time (RunStep from the click handler). A step counts as done while its
-- /who result lasts (SCAN_TTL).

--- The capitals offered to the player (NS.Model.UsableSettlement) whose surrounding zone
--- (`region` in Data/Settlements.lua) is `zoneID`, as a new list of { zoneID = the
--- capital's own zone id, name = the city's name }, sorted by name. Empty when there is none.
function NS.Model.CapitalsInRegion(zoneID)
  local list = {}
  zoneID = tonumber(zoneID)
  if not zoneID then return list end
  local ids = { [zoneID] = true }
  local up = NS.Maps.ZoneFromMap(zoneID)
  if up then ids[up] = true end
  for capitalZone, towns in pairs(NS.Settlements or {}) do
    for _, s in ipairs(towns) do
      if s.city and type(s.region) == "string" and NS.Model.UsableSettlement(s) then
        local regionID = NS.Maps.ZoneID(s.region)
        local capitalID = regionID and ids[regionID] and NS.Maps.ZoneID(capitalZone)
        if capitalID then list[#list + 1] = { zoneID = capitalID, name = s.name } end
      end
    end
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end

--- The search plan for a zone, a town or a capital: { kind = "zone"|"town"|"capital",
--- zoneID, zoneName, townName, steps = { { kind, zoneID, zoneName, townName, label, key,
--- destKey }, ... } }. A zone search (no `townName`, or the zone's own name) is the
--- capitals of the region (kind "capital": zoneID = the capital's zone, townName nil,
--- label = the city), then the zone's settlements by name (kind "town", townName), then
--- the whole zone (kind "zone", label = zoneName). A town search is one "town" step; a
--- capital zone gives one "capital" step (plan.townName = the city). `key` (alias
--- `destKey`) is the destination the step fills, created empty and transient when nobody
--- is there yet. nil when `zoneID` is not a known map or `townName` is not one of the
--- zone's settlements. Does not make the plan current (SetCurrentSearch).
function NS.Model.SearchPlan(zoneID, townName)
  local id, name = ZoneAndName(zoneID)
  if not id then return nil end
  local plan = { zoneID = id, zoneName = name, townName = nil, steps = {} }

  local function Add(kind, stepZoneID, stepTown, label)
    local template, stepID = PlaceTemplate(stepZoneID, stepTown)
    local dest = EnsureDestination(template, true) -- several at once: prune nothing
    if not dest then return end
    plan.steps[#plan.steps + 1] = {
      kind = kind,
      zoneID = stepID,
      zoneName = dest.zone,
      townName = stepTown,
      label = label,
      key = dest.key,
      destKey = dest.key,
    }
  end

  local wanted = type(townName) == "string" and strtrim(townName) or ""
  local city = CityOf(id)
  if city then
    plan.kind, plan.townName = "capital", city.name
    Add("capital", id, nil, city.name)
  elseif wanted ~= "" and wanted:lower() ~= name:lower() then
    local s = FindSettlement(id, wanted)
    if not s then return nil end
    plan.kind, plan.townName = "town", s.name
    Add("town", id, s.name, s.name)
  else
    -- One step only: a zone search shows that zone's results and nothing else. Walking the
    -- zone's towns and capital as extra /who steps was confusing and each needs its own click.
    plan.kind = "zone"
    Add("zone", id, nil, name)
  end
  if #plan.steps == 0 then return nil end
  return plan
end

--- Makes `plan` (from SearchPlan) the current search, or clears it with nil. Its step
--- destinations go into NS.Model.keepKeys (re-created when missing) and are kept through
--- every Rebuild while it is current; the previous plan's keys are taken out, so its
--- empty destinations are dropped on the next Rebuild (the selected NS.Model.keepKey
--- excepted). Fires SEARCH_CHANGED(plan|nil).
function NS.Model.SetCurrentSearch(plan)
  if type(plan) ~= "table" or type(plan.steps) ~= "table" then plan = nil end
  if type(NS.Model.keepKeys) ~= "table" then NS.Model.keepKeys = {} end
  local keys = NS.Model.keepKeys
  for key in pairs(searchKeys) do keys[key] = nil end
  wipe(searchKeys)
  currentSearch = plan
  for _, step in ipairs(plan and plan.steps or {}) do
    local dest = (step.key and NS.Model.destinations[step.key])
      or EnsureDestination((PlaceTemplate(step.zoneID, step.townName)), true)
    if dest then step.key, step.destKey = dest.key, dest.key end
    if step.key then
      keys[step.key] = true
      searchKeys[step.key] = true
    end
  end
  NS.Events:Fire("SEARCH_CHANGED", plan)
end

--- The current search plan, or nil.
function NS.Model.GetCurrentSearch()
  return currentSearch
end

--- True when `destKey` (a key or a destination) is one of the current search's steps.
function NS.Model.InCurrentSearch(destKey)
  if type(destKey) == "table" then destKey = destKey.key end
  if not currentSearch or destKey == nil then return false end
  for _, step in ipairs(currentSearch.steps) do
    if step.key == destKey then return true end
  end
  return false
end

-- The destination a step fills: by its key, else the stored one for the same place.
local function StepDestination(step)
  local dest = step.key and NS.Model.destinations[step.key]
  if dest then return dest end
  local template = PlaceTemplate(step.zoneID, step.townName)
  return template and FindExisting(template) or nil
end

--- { searchedAt (nil until searched in the last 15 minutes), count (players the search
--- kept, 0 until searched), found (players there before the NS.SCAN_MAX cut), capped,
--- timedOut (the last /who got no answer: searchedAt is set for 60 s, but the step is not
--- done and should be offered again), online (network hosts at the step's destination),
--- scanned (searched players shown there) } for a plan step.
function NS.Model.StepStatus(step)
  local status = { searchedAt = nil, count = 0, found = 0, capped = false, timedOut = false,
    online = 0, scanned = 0 }
  if type(step) ~= "table" then return status end
  local at, count, capped, found, timedOut = NS.Model.ScanInfo(step.zoneID, step.townName)
  status.searchedAt = at
  status.count = count or 0
  status.found = found or status.count
  status.capped = capped and true or false
  status.timedOut = timedOut and true or false
  local dest = StepDestination(step)
  for _, h in ipairs(dest and dest.hosts or {}) do
    if h.source == "scan" then
      status.scanned = status.scanned + 1
    elseif h.source == "net" then
      status.online = status.online + 1
    end
  end
  return status
end

--- step, index of the first step of `plan` (default: the current search) not searched in
--- the last 15 minutes (a search that got no answer does not count), or nil when every
--- step is done.
function NS.Model.NextStep(plan)
  plan = plan or currentSearch
  if type(plan) ~= "table" then return nil end
  for i, step in ipairs(plan.steps or {}) do
    local status = NS.Model.StepStatus(step)
    if not status.searchedAt or status.timedOut then return step, i end
  end
  return nil
end

--- Sends the step's /who: ok, why (see NS.Scan.Request; "nostep" for a bad step). MUST be
--- called by the UI inside the hardware event (the click or key press) itself.
function NS.Model.RunStep(step)
  if type(step) ~= "table" or not step.zoneID then return false, "nostep" end
  if not NS.Scan or type(NS.Scan.Request) ~= "function" then return false, "noapi" end
  return NS.Scan.Request(step.zoneID, step.townName)
end
