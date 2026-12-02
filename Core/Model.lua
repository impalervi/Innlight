local ADDON, NS = ...

-- Destinations model: settlements with hosts, merge rules, events (spec 4.2).
NS.Model = NS.Model or {}
NS.Model.destinations = NS.Model.destinations or {}

local NEAR = 0.06 -- normalized distance for the nearest-settlement match

local SCAN_TTL = 15 * 60 -- /who results expire after 15 minutes (spec 4.2)
local SCAN_SWEEP = 60    -- seconds between expiry sweeps

local networkHosts = {}
local demoHosts = {}
local demoOn = false
local scanResults = {} -- [zoneID] = { zoneName, mages = {...}, scannedAt = time() }
local scanTicker = nil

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
-- lookups do not depend on the client's language.
local settlementsByMap = nil
local function SettlementsFor(zoneID)
  if not settlementsByMap then
    settlementsByMap = {}
    for zoneName, list in pairs(NS.Settlements or {}) do
      local id = NS.Maps.ZoneID(zoneName)
      if id then settlementsByMap[id] = list end
    end
  end
  return settlementsByMap[zoneID]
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

-- Nearest settlement in the same zone within NEAR, else a subzone name match, else a
-- zone-level destination at the zone's own centre.
local function ResolveDestination(host, zoneID, zoneName)
  local settlements = SettlementsFor(zoneID)

  if settlements and host.map and host.map == zoneID and host.x and host.y then
    local best, bestDist
    for _, s in ipairs(settlements) do
      local dx, dy = host.x - s.x, host.y - s.y
      local dist = math.sqrt(dx * dx + dy * dy)
      if not bestDist or dist < bestDist then
        best, bestDist = s, dist
      end
    end
    if best and bestDist and bestDist <= NEAR then
      return MakeDestination(zoneName, best.name, zoneID, best.x, best.y, "town")
    end
  end

  if settlements and host.subzone then
    for _, s in ipairs(settlements) do
      if s.name == host.subzone then
        return MakeDestination(zoneName, s.name, zoneID, s.x, s.y, "town")
      end
    end
  end

  local cx, cy = NS.Maps.ZoneCenter(zoneID, zoneID)
  return MakeDestination(zoneName, zoneName, zoneID, cx or 0.5, cy or 0.5, "zone")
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

-- Drops scan results older than SCAN_TTL. Returns true when something expired.
local function ExpireScans()
  local now, expired = time(), false
  for zoneID, entry in pairs(scanResults) do
    if now - (entry.scannedAt or 0) >= SCAN_TTL then
      scanResults[zoneID] = nil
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

--- Stores one zone's /who result (replacing that zone's previous scan) and rebuilds.
--- mages = { { name, full, class = "MAGE", level, guild } }
function NS.Model.SetScanResults(zoneID, zoneName, mages)
  if not zoneID then return end
  local list = {}
  for _, m in ipairs(mages or {}) do
    if type(m) == "table" and (m.full or m.name) then list[#list + 1] = m end
  end
  scanResults[zoneID] = { zoneName = zoneName, mages = list, scannedAt = time() }
  EnsureScanTicker()
  NS.Model.Rebuild()
end

--- scannedAt, count for the zone's latest unexpired scan, or nil when there is none.
function NS.Model.ScanInfo(zoneID)
  local entry = zoneID and scanResults[zoneID]
  if not entry or time() - (entry.scannedAt or 0) >= SCAN_TTL then return nil end
  return entry.scannedAt, #entry.mages
end

-- Lowercase name key with Forever's "First-Surname" link form folded to "First Surname".
local function NameKey(name)
  if type(name) ~= "string" or name == "" then return nil end
  return strtrim((name:gsub("%-", " "))):lower()
end

-- True when two keys name the same player, allowing one side to lack the surname.
local function SameName(a, b)
  if not a or not b then return false end
  return a == b or b:sub(1, #a + 1) == a .. " " or a:sub(1, #b + 1) == b .. " "
end

--- Clears and rebuilds NS.Model.destinations from the current network + demo hosts and
--- the unexpired /who scans, then fires DESTINATIONS_CHANGED.
function NS.Model.Rebuild()
  wipe(NS.Model.destinations)
  local unresolved = {}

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

    local dest = ResolveDestination(host, zoneID, zoneName)
    local existing = NS.Model.destinations[dest.key]
    if existing then
      dest = existing
    else
      NS.Model.destinations[dest.key] = dest
    end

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
    dest.updated = time()
  end

  for _, h in ipairs(networkHosts) do Place(h) end
  for _, h in ipairs(demoHosts) do Place(h) end

  -- Network names, so a scanned mage who is also a network host is kept once (network wins).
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

  -- /who only knows the zone: scans always land on the zone-level destination.
  ExpireScans()
  for zoneID, entry in pairs(scanResults) do
    local zoneName = entry.zoneName or (select(2, NS.Maps.ZoneFromMap(zoneID))) or "?"
    local key = zoneName .. "/" .. zoneName
    local dest = NS.Model.destinations[key]
    if not dest then
      -- A network host may have named the zone in another language: match on the map id.
      for _, d in pairs(NS.Model.destinations) do
        if d.level == "zone" and d.mapID == zoneID then
          dest = d
          break
        end
      end
    end
    for _, m in ipairs(entry.mages) do
      if not IsNetworkHost(m) then
        if not dest then
          local cx, cy = NS.Maps.ZoneCenter(zoneID, zoneID)
          dest = MakeDestination(zoneName, zoneName, zoneID, cx or 0.5, cy or 0.5, "zone")
          NS.Model.destinations[key] = dest
        end
        table.insert(dest.hosts, {
          name = m.name or NS.Platform.ShortName(m.full),
          full = m.full or m.name,
          class = m.class or "MAGE",
          level = m.level,
          guild = m.guild,
          source = "scan",
          scannedAt = entry.scannedAt,
        })
        dest.updated = math.max(dest.updated or 0, entry.scannedAt or 0)
      end
    end
    if dest then dest.scannedAt = entry.scannedAt end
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

--- All destinations, sorted by zone name then town name.
function NS.Model.Sorted()
  local list = {}
  for _, dest in pairs(NS.Model.destinations) do
    list[#list + 1] = dest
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
