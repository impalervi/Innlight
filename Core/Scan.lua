local ADDON, NS = ...

-- Direct destination scan (spec 4.7): one user-triggered /who for mages in one zone.
-- /who only ever reports the ZONE (never the subzone, never resting), so results are always
-- zone-level. Never auto-chained: every query comes from the player's own click or Enter.
NS.Scan = NS.Scan or {}

local COOLDOWN = 5 -- seconds between two queries (what every scanner converged on)
local TIMEOUT = 8  -- seconds to wait for WHO_LIST_UPDATE before finishing with no results
local CAP = 50     -- the server never returns more rows than this

local state = {
  busy = false,
  zoneID = nil,
  zoneName = nil,
  count = 0,
  capped = false,
  at = nil,
}
local cooldownUntil = 0
local pending = nil         -- { token, zoneID, zoneName, classFiltered } while busy
local classFilterOff = false -- set for the session when the client refuses the c- filter

local listener = CreateFrame("Frame")

-- Names and map types -----------------------------------------------------------------

local function MapTypes()
  local T = Enum and Enum.UIMapType or {}
  return {
    World = T.World or 1,
    Continent = T.Continent or 2,
    Zone = T.Zone or 3,
    Micro = T.Micro or 5,
  }
end

local function MapInfo(mapID)
  if not mapID or not C_Map or not C_Map.GetMapInfo then return nil end
  local ok, info = pcall(C_Map.GetMapInfo, mapID)
  if ok and type(info) == "table" then return info end
  return nil
end

local function LocalizedName(mapID)
  local info = MapInfo(mapID)
  local name = info and NS.Platform.ReadString(info.name)
  return name
end

local function MageClassName()
  local male = LOCALIZED_CLASS_NAMES_MALE and NS.Platform.ReadString(LOCALIZED_CLASS_NAMES_MALE.MAGE)
  local female = LOCALIZED_CLASS_NAMES_FEMALE and NS.Platform.ReadString(LOCALIZED_CLASS_NAMES_FEMALE.MAGE)
  return male or female, male, female
end

local function Unquote(s)
  return (tostring(s or ""):gsub('"', ""))
end

local function BuildQuery(zoneName, withClass)
  local zonePart = 'z-"' .. Unquote(zoneName) .. '"'
  local className = MageClassName()
  if withClass and className then
    return 'c-"' .. Unquote(className) .. '" ' .. zonePart, true
  end
  return zonePart, false
end

-- Resolve ------------------------------------------------------------------------------

-- The zone-level map for a byName entry, or nil when the entry is not a place /who knows
-- (dungeons, orphans, the world itself). Continents resolve to themselves.
local function ZoneOfEntry(entry)
  local T = MapTypes()
  if entry.mapType == T.Zone or entry.mapType == T.Continent then
    return entry.mapID, entry.name, nil
  end
  if entry.mapType == T.Micro then
    local zoneID, zoneName = NS.Maps.ZoneFromMap(entry.mapID)
    if zoneID then return zoneID, zoneName or LocalizedName(zoneID), entry.name end
  end
  return nil
end

-- Every settlement as { lower, name, zoneID }. Settlement data is keyed by English zone
-- name, so this only resolves on clients whose zone index matches (as Model does).
local function SettlementCandidates()
  local list = {}
  for zoneKey, towns in pairs(NS.Settlements or {}) do
    local zoneID = NS.Maps.ZoneID(zoneKey)
    if zoneID then
      for _, town in ipairs(towns) do
        if type(town.name) == "string" then
          list[#list + 1] = { lower = town.name:lower(), name = town.name, zoneID = zoneID }
        end
      end
    end
  end
  return list
end

--- Resolves free text to a zone: zoneID, zoneName, townName|nil, or nil when unknown.
--- Exact zone/continent/city names first, then settlement names (that town's zone), then
--- subzone (micro) maps, then a prefix match when it points at a single zone.
function NS.Scan.Resolve(query)
  if type(query) ~= "string" then return nil end
  local q = strtrim(query):lower()
  if q == "" then return nil end
  NS.Maps.ZoneID(q) -- builds the zone index on first use

  local byName = NS.Maps.byName or {}
  local T = MapTypes()
  local exact = byName[q]
  if exact and (exact.mapType == T.Zone or exact.mapType == T.Continent) then
    return exact.mapID, exact.name, nil
  end

  local settlements = SettlementCandidates()
  for _, s in ipairs(settlements) do
    if s.lower == q then
      return s.zoneID, LocalizedName(s.zoneID) or s.name, s.name
    end
  end

  if exact then
    local zoneID, zoneName, townName = ZoneOfEntry(exact)
    if zoneID then return zoneID, zoneName, townName end
  end

  -- Prefix match: unique when every candidate lands in the same zone.
  local zoneID, zoneName, town, towns, plainZone = nil, nil, nil, 0, false
  local ambiguous = false
  local function Consider(id, name, townName)
    if not id or ambiguous then return end
    if zoneID and zoneID ~= id then
      ambiguous = true
      return
    end
    zoneID, zoneName = id, zoneName or name
    if townName then
      if town ~= townName then towns = towns + 1 end
      town = townName
    else
      plainZone = true
    end
  end

  for key, entry in pairs(byName) do
    if key:sub(1, #q) == q then Consider(ZoneOfEntry(entry)) end
  end
  for _, s in ipairs(settlements) do
    if s.lower:sub(1, #q) == q then
      Consider(s.zoneID, LocalizedName(s.zoneID) or s.name, s.name)
    end
  end

  if ambiguous or not zoneID then return nil end
  if plainZone or towns ~= 1 then town = nil end
  return zoneID, LocalizedName(zoneID) or zoneName, town
end

-- Results ------------------------------------------------------------------------------

local function IsMageRow(info, classFiltered)
  local file = NS.Platform.ReadString(info.filename)
  if file then return file:upper() == "MAGE" end
  local classStr = NS.Platform.ReadString(info.classStr)
  if classStr then
    local _, male, female = MageClassName()
    return classStr == male or classStr == female
  end
  -- Neither field is readable: trust the server's class filter when we sent one.
  return classFiltered
end

-- The z- filter is a substring match ("Ironforge" also finds "Old Ironforge"), so a row
-- counts only when its area is this zone. Unreadable areas are trusted to the z- filter.
local function AreaMatches(area, zoneID, zoneName)
  if not area then return true end
  if area:lower() == zoneName:lower() then return true end
  return NS.Maps.ZoneID(area) == zoneID
end

local function ReadResults(zoneID, zoneName, classFiltered)
  local mages, seen = {}, {}
  local okN, n, total = pcall(C_FriendList.GetNumWhoResults)
  n = okN and NS.Platform.ReadNumber(n) or 0
  total = okN and NS.Platform.ReadNumber(total) or n
  local capped = n >= CAP or total > n

  local myFull, myFirst = NS.Platform.PlayerFullName()
  local skippedArea = 0

  for i = 1, math.min(n, 200) do
    local ok, info = pcall(C_FriendList.GetWhoInfo, i)
    local full = ok and type(info) == "table" and NS.Platform.ReadString(info.fullName)
    if full and not seen[full] and full ~= myFull and full ~= myFirst then
      seen[full] = true
      if IsMageRow(info, classFiltered) then
        if AreaMatches(NS.Platform.ReadString(info.area), zoneID, zoneName) then
          mages[#mages + 1] = {
            name = NS.Platform.ShortName(full),
            full = full,
            class = "MAGE",
            level = NS.Platform.ReadNumber(info.level),
            guild = NS.Platform.ReadString(info.fullGuildName) or NS.Platform.ReadString(info.guild),
          }
        else
          skippedArea = skippedArea + 1
        end
      end
    end
  end

  if skippedArea > 0 then
    NS.Debug("scan: " .. skippedArea .. " mage(s) dropped as being in another zone")
  end
  return mages, capped
end

local function Plural(n)
  return n == 1 and "1 mage" or (n .. " mages")
end

local function Finish(mages, capped, timedOut)
  local p = pending
  if not p then return end
  pending = nil
  listener:UnregisterEvent("WHO_LIST_UPDATE")
  NS.Platform.RestoreWhoUI()

  local count = #mages
  state.busy = false
  state.count = count
  state.capped = capped and true or false
  state.at = time()

  if NS.Model and NS.Model.SetScanResults then
    local ok, err = pcall(NS.Model.SetScanResults, p.zoneID, p.zoneName, mages)
    if not ok then NS.Print("scan results could not be stored: " .. tostring(err)) end
  end

  NS.Events:Fire("SCAN_FINISHED", p.zoneID, p.zoneName, count, state.capped)

  if timedOut then
    NS.Print("Scanned " .. p.zoneName .. ": no mages found (resting unknown)")
  elseif state.capped then
    NS.Print("Scanned " .. p.zoneName .. ": " .. Plural(count) .. ", the /who list was capped (resting unknown)")
  else
    NS.Print("Scanned " .. p.zoneName .. ": " .. Plural(count) .. " (resting unknown)")
  end
end

listener:SetScript("OnEvent", function(_, event)
  if event ~= "WHO_LIST_UPDATE" or not pending then return end
  local p = pending
  local ok, mages, capped = pcall(ReadResults, p.zoneID, p.zoneName, p.classFiltered)
  if not ok then
    NS.Debug("scan: reading results failed: " .. tostring(mages))
    mages, capped = {}, false
  end
  Finish(mages, capped, false)
end)

-- Request ------------------------------------------------------------------------------

local FAIL_TEXT = {
  busy = "a scan is already running",
  cooldown = "the game rests between two /who searches, try again in a few seconds",
  noapi = "/who is not available to add-ons on this client",
  nozone = "that is not a zone /who can search",
}

local function Fail(zoneID, why)
  NS.Events:Fire("SCAN_FAILED", zoneID, why)
  NS.Print("Scan not sent: " .. (FAIL_TEXT[why] or tostring(why)))
  return false, why
end

local function CooldownLeft()
  local left = cooldownUntil - GetTime()
  return left > 0 and left or 0
end

--- Sends one /who for mages in `zoneID`. MUST run inside a hardware event (OnClick,
--- OnEnterPressed, a typed slash command), and the caller must not disable the clicked
--- button before calling. Returns ok, why ("busy" | "cooldown" | "noapi" | "nozone").
function NS.Scan.Request(zoneID)
  if pending then return Fail(zoneID, "busy") end
  if CooldownLeft() > 0 then return Fail(zoneID, "cooldown") end
  if not NS.Platform.HasWho() then return Fail(zoneID, "noapi") end

  local info = MapInfo(zoneID)
  local zoneName = info and NS.Platform.ReadString(info.name)
  local T = MapTypes()
  if not zoneName or (type(info.mapType) == "number" and info.mapType <= T.Continent) then
    return Fail(zoneID, "nozone")
  end

  local query, classFiltered = BuildQuery(zoneName, not classFilterOff)
  listener:RegisterEvent("WHO_LIST_UPDATE")
  local ok, err = NS.Platform.SendWho(query)
  if not ok and classFiltered then
    -- The client refused the class filter: zone only, mages are picked from the rows.
    NS.Debug("scan: c- filter refused (" .. tostring(err) .. "), retrying with the zone only")
    classFilterOff = true
    query, classFiltered = BuildQuery(zoneName, false)
    ok, err = NS.Platform.SendWho(query)
  end
  if not ok then
    listener:UnregisterEvent("WHO_LIST_UPDATE")
    NS.Platform.RestoreWhoUI()
    NS.Debug("scan: SendWho failed: " .. tostring(err))
    return Fail(zoneID, "noapi")
  end
  NS.Debug("scan: /who " .. query)

  local token = {}
  pending = { token = token, zoneID = zoneID, zoneName = zoneName, classFiltered = classFiltered }
  cooldownUntil = GetTime() + COOLDOWN
  state.busy = true
  state.zoneID = zoneID
  state.zoneName = zoneName
  state.count = 0
  state.capped = false

  C_Timer.After(TIMEOUT, function()
    if pending and pending.token == token then
      -- No WHO_LIST_UPDATE: the server sends none when nobody matches.
      Finish({}, false, true)
    end
  end)

  -- Fired only after the /who went out, so a UI that disables its button here is safe.
  NS.Events:Fire("SCAN_STARTED", zoneID, zoneName)
  return true
end

--- { busy, cooldown (seconds left, 0 if none), zoneID, zoneName, count, capped, at }
function NS.Scan.Status()
  return {
    busy = state.busy,
    cooldown = CooldownLeft(),
    zoneID = state.zoneID,
    zoneName = state.zoneName,
    count = state.count,
    capped = state.capped,
    at = state.at,
  }
end
