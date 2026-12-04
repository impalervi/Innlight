local ADDON, NS = ...

-- Direct destination search (spec 4.7): one user-triggered /who for everyone in one zone,
-- or in one town of it. The scroll takes a mage to ANY party member resting at an inn or
-- city, so no class filter: every class is a possible host. /who rows only ever name the
-- ZONE (never the subzone, never resting). A zone search is z-"<zone>"; a town search is
-- the plain-text query "<town>" (what a hand-typed "/who Darkshire" does), which lists the
-- players standing in that town but also players or guilds whose name contains it, so
-- those rows are filtered out (RowMatches). Never auto-chained: on Forever every /who must run inside
-- the player's own click or key press, so a whole-zone search is a plan of steps the UI
-- walks one click at a time (NS.Model.SearchPlan, NS.Model.RunStep).
NS.Scan = NS.Scan or {}

NS.SCAN_MAX = 20   -- players kept per scan (the first ones /who returned)

local COOLDOWN = 5 -- seconds between two queries (what every scanner converged on)
local TIMEOUT = 8  -- seconds to wait for WHO_LIST_UPDATE before finishing with no results
local CAP = 50     -- the server never returns more rows than this

local state = {
  busy = false,
  zoneID = nil,
  zoneName = nil,
  townName = nil, -- the settlement of a town search, nil for a whole-zone one
  count = 0,    -- players kept (at most NS.SCAN_MAX)
  found = 0,    -- players in the zone before the cut
  capped = false,
  timedOut = false, -- the last search got no answer within TIMEOUT
  at = nil,
}
local cooldownUntil = 0
-- { token, zoneID, zoneName, townName, plainText (a plain-text town query), watch (see
-- CloseScanWindows) } while busy
local pending = nil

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

local function Unquote(s)
  return (tostring(s or ""):gsub('"', ""))
end

-- Area only, no c- filter: any class resting in town can host a mage. `area` is the zone
-- name, or a town name as written in NS.Settlements (the client's language).
-- A whole zone uses the z- filter (works on Forever). A town uses the plain text form, the
-- same as a hand-typed "/who Darkshire": the z- filter did not match town names in testing.
local function BuildQuery(area, isTown)
  if isTown then return Unquote(area) end
  return 'z-"' .. Unquote(area) .. '"'
end

-- The zone's settlement named `townName` (case-insensitive), or nil.
local function FindTown(zoneID, townName)
  if type(townName) ~= "string" or type(NS.SettlementsByZone) ~= "function" then return nil end
  local q = strtrim(townName):lower()
  if q == "" then return nil end
  for _, s in ipairs(NS.SettlementsByZone(zoneID) or {}) do
    if type(s.name) == "string" and s.name:lower() == q then return s end
  end
  return nil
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

-- Who windows -------------------------------------------------------------------------

-- Blizzard windows a /who can open: the group finder and its Who list on Forever, the
-- Friends frame and its Who tab elsewhere. Parents come before their children.
local WHO_WINDOWS = { "PVEFrame", "LFGParentFrame", "FriendsFrame", "WhoFrame", "LFGWhoListFrame" }
-- Only a window that turns visible this soon after the /who went out counts as opened by
-- it; one that appears later was opened by the player and is never closed.
local OPEN_WINDOW = 1.5

-- frame:method() guarded; false when the frame or method is missing or errors.
local function FrameCall(frame, method)
  if type(frame) ~= "table" or type(frame[method]) ~= "function" then return false end
  local ok, result = pcall(frame[method], frame)
  return ok and result
end

-- Which of the windows are visible right now, by name.
local function SnapshotWindows()
  local shown = {}
  for _, name in ipairs(WHO_WINDOWS) do
    shown[name] = FrameCall(_G[name], "IsVisible") and true or false
  end
  return shown
end

-- True when one of `frame`'s ancestors is a listed window the player already had open:
-- the /who only switched its tab, so that window stays as the player left it.
local function InsideOpenWindow(frame, before)
  local open = {}
  for _, name in ipairs(WHO_WINDOWS) do
    if before[name] and _G[name] then open[_G[name]] = true end
  end
  local parent = FrameCall(frame, "GetParent")
  for _ = 1, 8 do
    if not parent then return false end
    if open[parent] then return true end
    parent = FrameCall(parent, "GetParent")
  end
  return false
end

-- The listed windows visible now that were not visible in `before` (a set of names), in
-- WHO_WINDOWS order. A window inside one the player already had open is left out.
local function NewlyShown(before)
  local names = {}
  local now = SnapshotWindows()
  for _, name in ipairs(WHO_WINDOWS) do
    if now[name] and not before[name] and not InsideOpenWindow(_G[name], before) then
      names[#names + 1] = name
    end
  end
  return names
end

-- Hides the named windows that are still visible. Never in combat: an add-on cannot hide
-- a protected window then, and that block arrives as an ADDON_ACTION_BLOCKED event that no
-- pcall catches, so the window is simply left open.
local function HideWindows(names)
  if type(InCombatLockdown) == "function" and InCombatLockdown() then return end
  for _, name in ipairs(names or {}) do
    local frame = _G[name]
    if FrameCall(frame, "IsVisible") then
      local hidden = type(HideUIPanel) == "function" and pcall(HideUIPanel, frame)
      if not hidden or FrameCall(frame, "IsVisible") then FrameCall(frame, "Hide") end
    end
  end
end

-- Closes what this scan's /who opened. `watch` = { before (snapshot taken right before the
-- /who), sentAt, opened (names, set once OPEN_WINDOW has passed) }. Inside OPEN_WINDOW
-- every newly visible window counts; afterwards only the ones the late snapshot recorded.
local function CloseScanWindows(watch)
  if type(watch) ~= "table" or type(watch.before) ~= "table" then return end
  if GetTime() - (watch.sentAt or 0) <= OPEN_WINDOW then
    HideWindows(NewlyShown(watch.before))
  else
    HideWindows(watch.opened)
  end
end

-- Takes the late snapshot OPEN_WINDOW seconds after the /who: what turned visible by then
-- counts as opened by it. A scan that already finished closes those now (Blizzard may
-- open its list after our handler ran); a running one closes them when it finishes.
local function WatchWindows(watch)
  if not C_Timer or type(C_Timer.After) ~= "function" then return end
  C_Timer.After(OPEN_WINDOW, function()
    local ok, err = pcall(function()
      watch.opened = NewlyShown(watch.before)
      if watch.done then
        HideWindows(watch.opened)
        NS.Platform.RestoreWhoUI()
      end
    end)
    if not ok then NS.Debug("scan: window check failed: " .. tostring(err)) end
  end)
end

-- Results ------------------------------------------------------------------------------

-- Lowercase name with Forever's link form ("First-Surname") folded to "First Surname".
local function Fold(name)
  if type(name) ~= "string" or name == "" then return nil end
  return strtrim((name:gsub("%-", " "))):lower()
end

-- The zone column of a /who row against the search. `area` is nil when unreadable.
-- A zone query (z-"<zone>") is a substring match ("Ironforge" also finds "Old Ironforge"),
-- so a row counts only when its area is the zone, the town, or resolves to the zone; an
-- unreadable (secret) area is trusted to the z- filter.
-- A plain-text town query ("/who Darkshire") also matches player and guild names, so an
-- unreadable area is not trusted, and a row placed only by its zone is dropped when the
-- player's name or guild contains the town's name (that is why it matched).
local function RowMatches(area, zoneID, zoneName, townName, plainText, full, guild)
  if not area then return not plainText end
  local a = area:lower()
  local town = townName and townName:lower()
  if town and (a == town or a:find(town, 1, true)) then return true end
  if a ~= zoneName:lower() and NS.Maps.ZoneID(area) ~= zoneID then return false end
  if plainText and town then
    for _, text in ipairs({ full, guild }) do
      if type(text) == "string" and text:lower():find(town, 1, true) then return false end
    end
  end
  return true
end

-- players (in the order /who returned them, the first NS.SCAN_MAX), capped, found
-- (before the cut). Never sorted: the list shows them as the server sent them.
local function ReadResults(zoneID, zoneName, townName, plainText)
  local players, seen = {}, {}
  local okN, n, total = pcall(C_FriendList.GetNumWhoResults)
  n = okN and NS.Platform.ReadNumber(n) or 0
  total = okN and NS.Platform.ReadNumber(total) or n
  local capped = math.max(n, total) >= CAP

  local myFull, myFirst = NS.Platform.PlayerFullName()
  myFull, myFirst = Fold(myFull), Fold(myFirst)
  local skippedArea = 0

  for i = 1, math.min(n, 200) do
    local ok, info = pcall(C_FriendList.GetWhoInfo, i)
    local full = ok and type(info) == "table" and NS.Platform.ReadString(info.fullName)
    local key = full and Fold(full)
    if key and not seen[key] and key ~= myFull and key ~= myFirst then
      seen[key] = true
      local area = NS.Platform.ReadString(info.area)
      local guild = NS.Platform.ReadString(info.fullGuildName) or NS.Platform.ReadString(info.guild)
      if i <= 3 then NS.Debug("who row " .. i .. ": " .. tostring(full) .. " area=" .. tostring(area)) end
      if RowMatches(area, zoneID, zoneName, townName, plainText, full, guild) then
        local classFile = NS.Platform.ReadString(info.filename)
        players[#players + 1] = {
          name = NS.Platform.ShortName(full),
          full = full,
          class = classFile and classFile:upper() or nil,
          level = NS.Platform.ReadNumber(info.level),
          guild = guild,
        }
      else
        skippedArea = skippedArea + 1
      end
    end
  end

  if skippedArea > 0 then
    NS.Debug("scan: " .. skippedArea .. " player(s) dropped (another zone, or matched by name or guild)")
  end

  local found = #players
  local max = math.max(tonumber(NS.SCAN_MAX) or 20, 1)
  for i = found, max + 1, -1 do players[i] = nil end
  return players, capped, found
end

local function Players(n)
  return n == 1 and "1 player" or (n .. " players")
end

local function Finish(players, capped, found, timedOut)
  local p = pending
  if not p then return end
  pending = nil
  listener:UnregisterEvent("WHO_LIST_UPDATE")
  p.watch.done = true
  CloseScanWindows(p.watch)
  NS.Platform.RestoreWhoUI()
  -- Blizzard's own handler may open its Who list after ours ran: look once more.
  C_Timer.After(0.2, function()
    CloseScanWindows(p.watch)
    NS.Platform.RestoreWhoUI()
  end)

  local count = #players
  found = found or count
  state.busy = false
  state.count = count
  state.found = found
  state.capped = capped and true or false
  state.timedOut = timedOut and true or false
  state.at = time()

  -- A timeout is stored as "no answer" (short-lived, timedOut), not as an empty town: a
  -- server throttle or a silently blocked /who looks exactly like nobody being there.
  if NS.Model and NS.Model.SetScanResults then
    local ok, err = pcall(NS.Model.SetScanResults, p.zoneID, p.zoneName, players, p.townName,
      state.capped, found, state.timedOut)
    if not ok then NS.Print("search results could not be stored: " .. tostring(err)) end
  end

  NS.Events:Fire("SCAN_FINISHED", p.zoneID, p.zoneName, count, state.capped, found, p.townName)

  local head = "Searched " .. p.zoneName .. ": "
  if p.townName and p.townName:lower() ~= p.zoneName:lower() then
    head = "Searched " .. p.townName .. " (" .. p.zoneName .. "): "
  end
  if state.timedOut then
    NS.Debug(head .. "no answer from the server in " .. TIMEOUT .. " s (try again)")
  elseif state.capped then
    NS.Debug(head .. Players(count) .. " (" .. CAP .. "+ there, list capped)")
  elseif found == 0 then
    NS.Debug(head .. "no players found")
  elseif found > count then
    NS.Debug(head .. Players(found) .. " (first " .. count .. " shown)")
  else
    NS.Debug(head .. Players(found))
  end
end

listener:SetScript("OnEvent", function(_, event)
  if event ~= "WHO_LIST_UPDATE" or not pending then return end
  local p = pending
  local ok, players, capped, found = pcall(ReadResults, p.zoneID, p.zoneName, p.townName, p.plainText)
  if not ok then
    NS.Debug("scan: reading results failed: " .. tostring(players))
    players, capped, found = {}, false, 0
  end
  Finish(players, capped, found, false)
end)

-- Request ------------------------------------------------------------------------------

local FAIL_TEXT = {
  busy = "a search is already running",
  cooldown = "the game rests between two /who searches, try again in a few seconds",
  noapi = "/who is not available to add-ons on this client",
  nozone = "that is not a zone /who can search",
}

local function Fail(zoneID, why, townName)
  NS.Events:Fire("SCAN_FAILED", zoneID, why, townName)
  NS.Print("Search not sent: " .. (FAIL_TEXT[why] or tostring(why)))
  return false, why
end

local function CooldownLeft()
  local left = cooldownUntil - GetTime()
  return left > 0 and left or 0
end

--- Sends one /who for everyone in `zoneID`, or with `townName` (a settlement of that zone,
--- case-insensitive) for everyone standing in that town: "<town>", results attributed
--- to the settlement. A capital's city searches its whole zone (the city is the zone) but
--- keeps townName; a name that is not a settlement of the zone falls back to a whole-zone
--- search (townName nil). MUST run inside a hardware event (OnClick, OnEnterPressed, a typed
--- slash command), and the caller must not disable the clicked button before calling.
--- Returns ok, why ("busy" | "cooldown" | "noapi" | "nozone").
function NS.Scan.Request(zoneID, townName)
  if type(townName) ~= "string" or strtrim(townName) == "" then townName = nil end
  if pending then return Fail(zoneID, "busy", townName) end
  if CooldownLeft() > 0 then return Fail(zoneID, "cooldown", townName) end
  if not NS.Platform.HasWho() then return Fail(zoneID, "noapi", townName) end

  local info = MapInfo(zoneID)
  local zoneName = info and NS.Platform.ReadString(info.name)
  local T = MapTypes()
  if not zoneName or (type(info.mapType) == "number" and info.mapType <= T.Continent) then
    return Fail(zoneID, "nozone", townName)
  end

  local town = townName and FindTown(zoneID, townName)
  if townName and not town and strtrim(townName):lower() ~= zoneName:lower() then
    NS.Debug("scan: \"" .. townName .. "\" is not a settlement of " .. zoneName .. ", searching the zone")
  end
  townName = town and town.name or nil
  -- A capital is its whole zone: search the zone (the city's own name can be shorter,
  -- "Stormwind" inside "Stormwind City").
  local plainText = (town and not town.city) and true or false
  local query = BuildQuery(plainText and town.name or zoneName, plainText)
  NS.Debug("who query: " .. query)
  -- Before the /who: only windows it opens within OPEN_WINDOW get closed.
  local watch = { before = SnapshotWindows(), sentAt = GetTime() }
  listener:RegisterEvent("WHO_LIST_UPDATE")
  local ok, err = NS.Platform.SendWho(query)
  if not ok then
    listener:UnregisterEvent("WHO_LIST_UPDATE")
    NS.Platform.RestoreWhoUI()
    NS.Debug("scan: SendWho failed: " .. tostring(err))
    return Fail(zoneID, "noapi", townName)
  end
  NS.Debug("scan: /who " .. query)
  WatchWindows(watch)

  local token = {}
  pending = {
    token = token, zoneID = zoneID, zoneName = zoneName, townName = townName,
    plainText = plainText, watch = watch,
  }
  cooldownUntil = GetTime() + COOLDOWN
  state.busy = true
  state.zoneID = zoneID
  state.zoneName = zoneName
  state.townName = townName
  state.count = 0
  state.found = 0
  state.capped = false
  state.timedOut = false

  C_Timer.After(TIMEOUT, function()
    if pending and pending.token == token then
      -- No WHO_LIST_UPDATE: nobody matched, or the server throttled or the /who was
      -- blocked. These look the same, so it is stored as "no answer", not as "0 players".
      Finish({}, false, 0, true)
    end
  end)

  -- Fired only after the /who went out, so a UI that disables its button here is safe.
  NS.Events:Fire("SCAN_STARTED", zoneID, zoneName, townName)
  return true
end

--- { busy, cooldown (seconds left, 0 if none), zoneID, zoneName, townName (the settlement
--- of a town search, nil for a whole-zone one), count (players kept), found (players there
--- before the NS.SCAN_MAX cut), capped, timedOut (no answer within the timeout), at }
function NS.Scan.Status()
  return {
    busy = state.busy,
    cooldown = CooldownLeft(),
    zoneID = state.zoneID,
    zoneName = state.zoneName,
    townName = state.townName,
    count = state.count,
    found = state.found,
    capped = state.capped,
    timedOut = state.timedOut,
    at = state.at,
  }
end
