local ADDON, NS = ...

-- Trip (spec 4.6): one trip at a time, from the Passage request (or a manual invite) to the
-- arrival, kept as Core state the UI renders. Nothing here uses the scroll (only a secure
-- button the player clicks does) and nothing accepts a party invite: the player clicks the
-- game's own invite dialog. The one thing taken for the player is the summon, and only
-- when the summoner is the trip's host and the player read the scroll moments before.
NS.Trip = NS.Trip or {}

local EXPLAIN = {
  notmage = "Only a mage can use the scroll",
  noscroll = "You have no Scroll of Liminal Passage",
  notresting = "You must be resting at an inn or city",
  notinparty = "Invite them to your party first",
  combat = "Not in combat",
}

-- Trip states in order. A trip only moves forward.
local ORDER = { requested = 1, invited = 2, party = 3, cast = 4, summoned = 5, arrived = 6 }
local LABEL = {
  requested = "passage requested",
  invited = "invited",
  party = "in your party",
  cast = "scroll read",
  summoned = "summoned",
  arrived = "arrived",
}

local EXPIRE = 10 * 60      -- a trip with no progress for this long is cancelled
local CAST_WINDOW = 2 * 60  -- a summon from the host is confirmed only this soon after the cast
local ARRIVE_WINDOW = 60    -- seconds after a taken summon in which a teleport means arrival
local ARRIVE_YARDS = 100    -- a jump this far between two samples is a teleport
local ARRIVED_LINGER = 30   -- an arrived trip stays visible this long, then clears
local VISITOR_TTL = 10 * 60 -- a mage coming to the player is not a trip of the player's
local INVITE_WAIT = 60      -- a manual "invited" trip with no group change clears after this
local DECLINE_GRACE = 10    -- a CANCEL_SUMMON this soon after our confirm is the popup closing
local SEED_GRACE = 5        -- roster checks this soon after the first loading screen only record

-- The trip, or nil:
-- { host, libName, state, since (time()), detail, source ("passage" | "manual"), leader,
--   joinedForTrip, progressAt, scrolls, invitedAt, castAt, lastPos,
--   popupAt (a summon popup from the host was seen), popupLeft (its last time left),
--   popupGoneAt (the popup closed early: clicked), confirmAt (our ConfirmSummon worked) }
-- (GetTime() stamps unless noted.)
local trip = nil
local quiet = {}    -- [lowercase name] = true: a finished trip's host / a visitor, still grouped
local visitors = {} -- [lowercase name] = GetTime(): mages on their way to the player
local wasGrouped = false
local ticker = nil
-- Group members at the last roster check ([lowercase name] = true). Manual trips start only
-- for members new since then, and only once the first loading screen after a login or
-- /reload has taken the baseline (seededAt).
local roster = {}
local seededAt = nil

local function Now()
  if type(GetTime) == "function" then return GetTime() end
  return time()
end

local function Key(name)
  if type(name) ~= "string" or name == "" then return nil end
  return strtrim((name:gsub("%-", " "))):lower()
end

local function Same(a, b)
  return NS.Platform.SameName(a, b)
end

local function Active()
  return trip ~= nil and trip.state ~= "arrived"
end

local function InCombat()
  if type(InCombatLockdown) == "function" and InCombatLockdown() then return true end
  if type(UnitAffectingCombat) == "function" then
    local ok, fighting = pcall(UnitAffectingCombat, "player")
    if ok and fighting then return true end
  end
  return false
end

-- Resting at an inn or in a city. Unknown (no IsResting on this client) does not block.
local function Resting()
  if type(IsResting) ~= "function" then return true end
  local ok, resting = pcall(IsResting)
  return ok and resting and true or false
end

local function FireChanged(host, state, detail)
  NS.Events:Fire("TRIP_CHANGED", host, state, detail)
end

-- Where the player is: { map (uiMapID), x, y (world yards), inst }, each nil when unreadable.
local function Where()
  local pos = {}
  if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
    local ok, map = pcall(C_Map.GetBestMapForUnit, "player")
    if ok then pos.map = NS.Platform.ReadNumber(map) end
  end
  if type(UnitPosition) == "function" then
    local ok, y, x, _, inst = pcall(UnitPosition, "player")
    if ok then
      pos.y, pos.x = NS.Platform.ReadNumber(y), NS.Platform.ReadNumber(x)
      pos.inst = NS.Platform.ReadNumber(inst)
    end
  end
  return pos
end

-- True when the player teleported between two samples: another instance (continent), a
-- jump of more than ARRIVE_YARDS, or (with no readable position) another map.
local function Jumped(from, to)
  if not from or not to then return false end
  if from.inst and to.inst and from.inst ~= to.inst then return true end
  if from.x and from.y and to.x and to.y then
    local dx, dy = to.x - from.x, to.y - from.y
    return (dx * dx + dy * dy) > ARRIVE_YARDS * ARRIVE_YARDS
  end
  return from.map ~= nil and to.map ~= nil and from.map ~= to.map
end

local function LeaveParty()
  if C_PartyInfo and type(C_PartyInfo.LeaveParty) == "function" then
    return pcall(C_PartyInfo.LeaveParty)
  end
  if type(_G.LeaveParty) == "function" then return pcall(_G.LeaveParty) end
  return false
end

local function StopTicker()
  if ticker then ticker:Cancel() end
  ticker = nil
end

local Tick -- forward
local ScheduleRoster -- forward

local function EnsureTicker()
  if ticker or not C_Timer or type(C_Timer.NewTicker) ~= "function" then return end
  ticker = C_Timer.NewTicker(1, function() Tick() end)
end

-- Ends the trip (any state) and fires TRIP_CHANGED(host, nil, reason). The host stays
-- quiet (no manual trip) while they are still in the party.
local function Clear(reason)
  if not trip then return end
  local host = trip.host
  if NS.Platform.PartyUnitFor(host) then quiet[Key(host)] = true end
  trip = nil
  StopTicker()
  NS.Debug("trip to " .. tostring(host) .. " ended (" .. tostring(reason) .. ")")
  FireChanged(host, nil, reason)
end

local function OnArrived()
  local name = trip.libName or trip.host
  if NS.Network and NS.Network.Arrived then NS.Network.Arrived(name) end
  quiet[Key(trip.host)] = true
  local db = NS.db or NS.DEFAULTS
  if db.leavePartyAfterTrip and trip.joinedForTrip and NS.Platform.InGroup() then
    local ok = LeaveParty()
    NS.Debug("left the party after the trip: " .. tostring(ok))
  end
end

-- Moves the trip forward to `state` (never back). True when it moved.
local function Set(state, detail)
  if not trip or not ORDER[state] or ORDER[state] <= ORDER[trip.state] then return false end
  trip.state = state
  trip.detail = detail
  trip.since = time()
  trip.progressAt = Now()
  NS.Debug("trip to " .. tostring(trip.host) .. ": " .. state .. (detail and (" (" .. tostring(detail) .. ")") or ""))
  if state == "invited" then trip.invitedAt = Now() end
  if state == "cast" then
    trip.castAt = Now()
    trip.lastPos = Where()
  end
  if state == "arrived" then OnArrived() end
  if trip then FireChanged(trip.host, trip.state, trip.detail) end
  return true
end

-- Seconds left on the summon popup (GetSummonConfirmTimeLeft), nil when unreadable.
local function PopupLeft()
  local fn = (C_SummonInfo and C_SummonInfo.GetSummonConfirmTimeLeft) or _G.GetSummonConfirmTimeLeft
  if type(fn) ~= "function" then return nil end
  local ok, left = pcall(fn)
  return ok and NS.Platform.ReadNumber(left) or nil
end

-- Follows the host's summon popup: closing while it still had time left (more than a
-- second and a half at the last sample) means the player clicked it; a decline fires
-- CANCEL_SUMMON, which ends the trip.
local function PollPopup()
  if not trip or not trip.popupAt then return end
  local left = PopupLeft()
  if left == nil then return end
  local before = trip.popupLeft
  trip.popupLeft = left
  if before and before > 1.5 and left <= 0 then trip.popupGoneAt = Now() end
end

-- True when a summon from the host was taken in the last ARRIVE_WINDOW seconds: our
-- ConfirmSummon worked, or the popup closed early. With no popup timer on the client, a
-- "summoned" trip counts as taken.
local function SummonTaken()
  local now = Now()
  if trip.confirmAt and now - trip.confirmAt <= ARRIVE_WINDOW then return true end
  if trip.popupGoneAt and now - trip.popupGoneAt <= ARRIVE_WINDOW then return true end
  return trip.state == "summoned" and PopupLeft() == nil
end

-- From "cast" on, until the trip expires: a teleport (Jumped) right after a taken summon
-- is the arrival. `zone` (a zone change or loading screen) also counts as a move when the
-- positions cannot be compared; a declined popup followed by walking into a new zone is
-- not a teleport.
local function CheckArrival(zone)
  if not trip or (trip.state ~= "cast" and trip.state ~= "summoned") then return end
  PollPopup()
  local pos = Where()
  local from = trip.lastPos
  local moved = Jumped(from, pos)
  if not moved and zone and not (from and from.x and pos.x) then moved = true end
  trip.lastPos = pos
  if moved and SummonTaken() then Set("arrived", zone and "zone" or "moved") end
end

Tick = function()
  if not trip then StopTicker() return end
  local age = Now() - (trip.progressAt or 0)
  if trip.state == "arrived" then
    if age > ARRIVED_LINGER then Clear("done") end
  elseif age > EXPIRE then
    NS.Trip.Cancel("expired")
  elseif trip.state == "invited" and trip.source == "manual"
    and Now() - (trip.invitedAt or trip.progressAt or 0) > INVITE_WAIT then
    Clear("noinvite")
  else
    CheckArrival(false)
  end
end

-- Public API ----------------------------------------------------------------------------

--- ok, why: whether the player can use the scroll on `fullName` now. why is one of
--- "notmage" | "noscroll" | "notresting" | "notinparty" | "combat".
function NS.Trip.CanTeleportTo(fullName)
  if not NS.Platform.IsMage() then return false, "notmage" end
  if NS.Platform.ScrollCount() < 1 then return false, "noscroll" end
  if not Resting() then return false, "notresting" end
  if not NS.Trip.InParty(fullName) then return false, "notinparty" end
  if InCombat() then return false, "combat" end
  return true
end

--- The party/raid unit of `fullName` when they are in the player's group, else nil.
function NS.Trip.InParty(fullName)
  return NS.Platform.PartyUnitFor(fullName)
end

--- Macro text for a secure button that reads the scroll on `fullName`: an explicit
--- target first, then the scroll on that unit, e.g.
--- "/target party1\n/use [@party1,nocombat] item:213548"; nil when they are not in the
--- group. Only a unit token and the item id go in: a name another player sent never
--- reaches a macro. Set it out of combat (PreClick or before showing the button).
function NS.Trip.MacroFor(fullName)
  local unit = NS.Trip.InParty(fullName)
  if not unit or not (unit:match("^party%d$") or unit:match("^raid%d%d?$")) then return nil end
  return "/target " .. unit .. "\n/use [@" .. unit .. ",nocombat] item:" .. NS.SCROLL_ITEM
end

--- Short English sentence for a CanTeleportTo `why`, for tooltips; nil for anything else.
function NS.Trip.Explain(why)
  return EXPLAIN[why]
end

--- Short English label for a trip state ("in your party"), nil for anything else.
function NS.Trip.Label(state)
  return LABEL[state]
end

--- Starts a trip to `fullName` (replacing any other trip). `source` is "passage" (a
--- Passage request went out: state "requested") or "manual" (state `state`, default
--- "party" when they are in the group, else "requested"). `joined` (internal) says the
--- player joined the group for this trip; by default, true when not grouped now.
--- Starting the trip already running for the same host keeps its state.
function NS.Trip.Start(fullName, source, state, joined)
  fullName = NS.Platform.ReadString(fullName)
  if not fullName then return false end
  source = (source == "manual") and "manual" or "passage"
  if trip and Active() and Same(trip.host, fullName) then
    if source == "passage" then trip.source = "passage" end
    trip.progressAt = Now()
    FireChanged(trip.host, trip.state, trip.detail)
    return true
  end
  if trip then
    if Active() then NS.Trip.Cancel("replaced") else Clear("done") end
  end
  if source == "passage" then
    state = "requested"
  elseif not ORDER[state] or state == "arrived" then
    state = NS.Trip.InParty(fullName) and "party" or "requested"
  end
  if joined == nil then joined = not NS.Platform.InGroup() end
  quiet[Key(fullName)] = nil
  trip = {
    host = fullName,
    state = state,
    since = time(),
    source = source,
    joinedForTrip = joined and true or false,
    progressAt = Now(),
    scrolls = NS.Platform.ScrollCount(),
    invitedAt = (state == "invited") and Now() or nil,
  }
  NS.Debug("trip to " .. fullName .. " started (" .. source .. ", " .. state .. ")")
  EnsureTicker()
  FireChanged(trip.host, trip.state, nil)
  -- A host already in the group sends no roster event: check now (-> "party").
  ScheduleRoster()
  return true
end

--- Stops the trip: tells the library (lib:Cancel) when it came from a Passage request and
--- has not arrived, then clears it (TRIP_CHANGED(host, nil, reason)). True when there was one.
function NS.Trip.Cancel(reason)
  if not trip then return false end
  if trip.source == "passage" and trip.state ~= "arrived" and NS.Network and NS.Network.Cancel then
    NS.Network.Cancel(trip.libName or trip.host)
  end
  Clear(reason or "cancelled")
  return true
end

--- { host, state, since (time()), detail, source, leader, unit } for the trip, or nil when
--- there is none. An arrived trip shows for 30 seconds, then clears.
function NS.Trip.Status()
  if not trip then return nil end
  return {
    host = trip.host,
    state = trip.state,
    since = trip.since,
    detail = trip.detail,
    source = trip.source,
    leader = trip.leader,
    unit = NS.Trip.InParty(trip.host),
  }
end

--- state, detail of the trip when its host is `fullName`, else nil.
function NS.Trip.StateFor(fullName)
  if trip and Same(trip.host, fullName) then return trip.state, trip.detail end
  return nil
end

--- From NS.Network's Answered: `name` answered a Passage request. yes: `detail` is the
--- party leader who invites (nil for the host). no: `detail` is the answer ("busy", ...).
--- A yes moves "requested" to "invited" (detail = who invites); a no ends a trip still
--- waiting for it (TRIP_CHANGED(host, nil, answer)). Always fires TRIP_CHANGED.
function NS.Trip.OnAnswered(name, yes, detail)
  if not trip or not Active() or not Same(trip.host, name) then
    FireChanged(name, NS.Trip.StateFor(name), yes and "yes" or detail)
    return
  end
  trip.libName = NS.Platform.ReadString(name) or trip.libName
  trip.progressAt = Now()
  if yes then
    trip.leader = NS.Platform.ReadString(detail)
    if not Set("invited", trip.leader or trip.host) then
      FireChanged(trip.host, trip.state, trip.detail)
    end
  elseif trip.state == "requested" then
    Clear(detail or "no")
    return
  else
    FireChanged(trip.host, trip.state, trip.detail)
  end
  -- A host already in the group sends no roster event: check now (-> "party").
  ScheduleRoster()
end

--- Tells the host the player got there (lib:Arrived via NS.Network). True when the
--- library knew the trip.
function NS.Trip.Arrived(name)
  if not NS.Network or not NS.Network.Arrived then return false end
  return NS.Network.Arrived(name)
end

-- Events --------------------------------------------------------------------------------

local function IsVisitor(name)
  local key = Key(name)
  if not key then return false end
  for k, at in pairs(visitors) do
    if Now() - at > VISITOR_TTL then
      visitors[k] = nil
    elseif Same(k, key) then
      return true
    end
  end
  return false
end

-- A mage coming to the player is no trip of the player's. Once they arrived or cancelled
-- they stay quiet while still in the group: they are resting and listed now, and the next
-- roster change must not start a trip to them.
NS.Events:Register("VISITOR", NS.Trip, function(kind, name, mage)
  local names = { name, type(mage) == "table" and mage.full or nil }
  for _, n in ipairs(names) do
    local key = Key(NS.Platform.ReadString(n))
    if key then
      if kind == "coming" then visitors[key] = Now() else quiet[key] = true end
    end
  end
end)

-- A listed host (any destination) named `name` the player could be travelling to, as the
-- name to keep on the trip, else nil. Mages on their way to the player are not.
local function ListedHost(name)
  if not NS.Platform.IsMage() or not NS.Model or not NS.Model.FindHost then return nil end
  if quiet[Key(name)] or IsVisitor(name) then return nil end
  local host = NS.Model.FindHost(name)
  return host and (host.full or host.name) or nil
end

-- The group's members as a set of keys.
local function Snapshot()
  local set = {}
  for _, member in ipairs(NS.Platform.GroupMembers()) do
    local key = Key(member.name)
    if key then set[key] = true end
  end
  return set
end

-- Group changes, once per frame: the trip reaches "party" when its host is in the group;
-- with no trip, a listed host who just joined the group (new since the last snapshot)
-- starts a manual one. Members already there at login or /reload never do.
local function RosterCheck()
  for key in pairs(quiet) do
    if not NS.Platform.PartyUnitFor(key) then quiet[key] = nil end
  end
  local before = roster
  roster = Snapshot()
  local seeded = seededAt ~= nil and Now() - seededAt > SEED_GRACE
  if Active() then
    if ORDER[trip.state] < ORDER.party then
      local unit = NS.Trip.InParty(trip.host)
      if unit then
        trip.scrolls = NS.Platform.ScrollCount()
        Set("party", unit)
      end
    end
  elseif seeded then
    for _, member in ipairs(NS.Platform.GroupMembers()) do
      local key = Key(member.name)
      local host = key and not before[key] and ListedHost(member.name)
      if host then
        NS.Trip.Start(host, "manual", "party", not wasGrouped)
        break
      end
    end
  end
  wasGrouped = NS.Platform.InGroup()
  NS.Events:Fire("PARTY_CHANGED")
end

-- The first loading screen after a login or /reload: whoever is in the group now was there
-- before (the quiet list did not survive), so they are the baseline.
local function Seed()
  if seededAt then return end
  seededAt = Now()
  roster = Snapshot()
  wasGrouped = NS.Platform.InGroup()
end

local pending = false
ScheduleRoster = function()
  if pending then return end
  pending = true
  local function Flush()
    pending = false
    RosterCheck()
  end
  if C_Timer and type(C_Timer.After) == "function" then
    C_Timer.After(0, Flush)
  else
    Flush()
  end
end

-- An invite only moves the trip: the player accepts it in the game's own dialog.
local function OnInvite(inviter)
  inviter = NS.Platform.ReadString(inviter)
  if inviter then
    if Active() then
      if Same(inviter, trip.host) or (trip.leader and Same(inviter, trip.leader)) then
        Set("invited", inviter)
      end
    else
      local host = ListedHost(inviter)
      if host then NS.Trip.Start(host, "manual", "invited", not NS.Platform.InGroup()) end
    end
  end
  ScheduleRoster()
end

local function SpellName(spellID)
  spellID = NS.Platform.ReadNumber(spellID)
  if not spellID then return nil end
  if C_Spell and type(C_Spell.GetSpellName) == "function" then
    local ok, name = pcall(C_Spell.GetSpellName, spellID)
    name = ok and NS.Platform.ReadString(name)
    if name then return name end
  end
  if C_Spell and type(C_Spell.GetSpellInfo) == "function" then
    local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
    local name = ok and type(info) == "table" and NS.Platform.ReadString(info.name)
    if name then return name end
  end
  if type(GetSpellInfo) == "function" then
    local ok, name = pcall(GetSpellInfo, spellID)
    return ok and NS.Platform.ReadString(name) or nil
  end
  return nil
end

-- The scroll's spell: id and (localized) name from C_Item.GetItemSpell, which returns
-- name, spellID; a table or a bare id are accepted too. Cached once the id is known.
local scrollSpellID, scrollSpellName = nil, nil
local function ScrollSpell()
  if scrollSpellID then return scrollSpellID, scrollSpellName end
  local fn = (C_Item and C_Item.GetItemSpell) or _G.GetItemSpell
  if type(fn) ~= "function" then return nil end
  local ok, a, b = pcall(fn, NS.SCROLL_ITEM)
  if not ok then return nil end
  local id, name = NS.Platform.ReadNumber(b), NS.Platform.ReadString(a)
  if type(a) == "table" then
    id = id or NS.Platform.ReadNumber(a.spellID or a.spellId or a.id)
    name = NS.Platform.ReadString(a.name)
  elseif not id and type(a) == "number" then
    id, name = NS.Platform.ReadNumber(a), nil
  end
  if name and tonumber(name) then name = nil end
  scrollSpellID, scrollSpellName = id, name
  return id, name
end

-- The scroll was read: the spell id matches the item's spell; else (no id from the client)
-- the spell's name matches the item's spell name or contains "Liminal".
local function OnSpellcast(unit, spellID)
  if unit ~= "player" or not Active() or ORDER[trip.state] >= ORDER.cast then return end
  spellID = NS.Platform.ReadNumber(spellID)
  local wantID, wantName = ScrollSpell()
  if spellID and wantID and spellID == wantID then
    Set("cast", wantName or SpellName(spellID) or "scroll")
    return
  end
  local name = SpellName(spellID)
  if not name then return end
  local lower = name:lower()
  if (wantName and lower == wantName:lower()) or lower:find("liminal", 1, true) then
    Set("cast", name)
  end
end

local function OnBags()
  if not Active() or ORDER[trip.state] >= ORDER.cast then return end
  local count = NS.Platform.ScrollCount()
  if trip.scrolls and count == trip.scrolls - 1 then
    Set("cast", "scroll")
  else
    trip.scrolls = count
  end
end

local function Summoner()
  local fn = (C_SummonInfo and C_SummonInfo.GetSummonConfirmSummoner) or _G.GetSummonConfirmSummoner
  if type(fn) ~= "function" then return nil end
  local ok, who = pcall(fn)
  return ok and NS.Platform.ReadString(who) or nil
end

-- The summon is taken only from the trip's host (strict name match), and only while the
-- trip is "cast" with the cast at most CAST_WINDOW seconds ago: anything else (a warlock
-- summon, a meeting stone, a ritual, a stale cast) is left to the player's own popup.
-- When the game blocks the call the popup stays up for the player to click.
local function OnSummon()
  if not Active() or (trip.state ~= "cast" and trip.state ~= "summoned") then return end
  local summoner = Summoner()
  if not summoner or not NS.Platform.SameName(summoner, trip.host, true) then return end
  -- The host's popup is up: follow it (a click, or a CANCEL_SUMMON decline).
  trip.popupAt = Now()
  trip.popupLeft = PopupLeft()
  if trip.state ~= "cast" or not trip.castAt or Now() - trip.castAt > CAST_WINDOW then
    NS.Debug("summon from " .. summoner .. " left for the player")
    return
  end
  Set("summoned", summoner)
  local fn = (C_SummonInfo and C_SummonInfo.ConfirmSummon) or _G.ConfirmSummon
  local ok = type(fn) == "function" and pcall(fn)
  if not trip then return end
  if ok then
    trip.confirmAt = Now()
  else
    trip.detail = "confirm"
    FireChanged(trip.host, trip.state, trip.detail)
  end
  NS.Debug("summon from " .. summoner .. (ok and " accepted" or " left for the player"))
end

-- The host's summon was declined (or withdrawn): the trip is over (TRIP_CHANGED(host, nil,
-- "declined"); a Passage trip also tells the host through lib:Cancel).
local function OnSummonCancel()
  if not Active() or not trip.popupAt then return end
  if trip.state ~= "cast" and trip.state ~= "summoned" then return end
  if trip.confirmAt and Now() - trip.confirmAt <= DECLINE_GRACE then return end
  NS.Trip.Cancel("declined")
end

-- A manual trip waiting on an invite that was withdrawn.
local function OnInviteCancel()
  if Active() and trip.source == "manual" and trip.state == "invited" then Clear("invitecancel") end
end

local frame = CreateFrame("Frame")
for _, event in ipairs({
  "PLAYER_LOGIN", "GROUP_ROSTER_UPDATE", "PARTY_INVITE_REQUEST", "PARTY_INVITE_CANCEL",
  "CONFIRM_SUMMON", "CANCEL_SUMMON", "BAG_UPDATE_DELAYED", "ZONE_CHANGED_NEW_AREA",
  "PLAYER_ENTERING_WORLD",
}) do
  pcall(frame.RegisterEvent, frame, event)
end
for _, event in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED" }) do
  if type(frame.RegisterUnitEvent) == "function" then
    pcall(frame.RegisterUnitEvent, frame, event, "player")
  else
    pcall(frame.RegisterEvent, frame, event)
  end
end
frame:SetScript("OnEvent", function(_, event, ...)
  if event == "PLAYER_LOGIN" then
    wasGrouped = NS.Platform.InGroup()
    ScheduleRoster()
  elseif event == "GROUP_ROSTER_UPDATE" then
    ScheduleRoster()
  elseif event == "PARTY_INVITE_CANCEL" then
    OnInviteCancel()
    ScheduleRoster()
  elseif event == "PARTY_INVITE_REQUEST" then
    OnInvite((...))
  elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_SUCCEEDED" then
    local unit, _, spellID = ...
    OnSpellcast(unit, spellID)
  elseif event == "BAG_UPDATE_DELAYED" then
    OnBags()
  elseif event == "CONFIRM_SUMMON" then
    OnSummon()
  elseif event == "CANCEL_SUMMON" then
    OnSummonCancel()
  elseif event == "PLAYER_ENTERING_WORLD" then
    Seed()
    CheckArrival(true)
  elseif event == "ZONE_CHANGED_NEW_AREA" then
    CheckArrival(true)
  end
end)
