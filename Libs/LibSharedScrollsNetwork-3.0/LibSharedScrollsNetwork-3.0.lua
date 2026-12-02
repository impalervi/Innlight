local MAJOR, MINOR = "LibSharedScrollsNetwork-3.0", 9
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

lib.PREFIX = "LiminalPassage"
lib.CHANNEL = "LiminalPassageNet"
lib.PROTOCOL = "1"

local T = {
  BEACON_EVERY = 90,
  HEARD_FOR = 200,
  WHO_EVERY = 30,
  WHO_FOR = 90,
  JOIN_AFTER = 8,
  JOIN_WAIT = 15,
  CONFIRM = 3,
  REJOIN = 60,
  REJOIN_MOST = 900,
  ANSWER_GAP = 20,
  PLACE_EVERY = 15,
  ROOM_GAP = 5,
  ASK_WAIT = 30,
  INVITE_WAIT = 15,
  LEAD_WAIT = 60,
  SAME_YES = 20,
  JOIN_FOR = 60,
  KEEP_ASK = 600,
  MOST = 4,
  STRIKES = 2,
  MISSES = 2,
  NEWER_FROM = 3,
  BIG_LIST = 50,
  REDRAW_GAP = 0.25,
  BUDGET = 10,
  SPARE = 5,
  RELIST = 10,
  AWAY_FROM = 2,
  LEAVE_AFTER = 30,
  QUIT_QUIET = 5,
  CHECK_WAIT = 20,
  NOT_FOUND = 10,
}
lib.TIMES = T

lib.callbacks = lib.callbacks or {}
lib.hosts = lib.hosts or {}
lib.asks = lib.asks or {}
lib.strikes = lib.strikes or {}
lib.refused = lib.refused or {}
lib.invitesFrom = lib.invitesFrom or {}
lib.net = lib.net or { joined = false, waiting = {}, sent = {}, whispered = {}, lastWho = 0 }
lib.listing = lib.listing or { open = false, live = false, lastBeacon = 0, whoFrom = {} }
lib.listing.guests = lib.listing.guests or {}
lib.listing.misses = lib.listing.misses or {}
lib.net.banned = lib.net.banned or {}
lib.net.holds = lib.net.holds or {}
lib.listing.checks = lib.listing.checks or {}
lib.away = lib.away or {}
lib.awayFrom = lib.awayFrom or {}
lib.awayServers = lib.awayServers or {}
lib.newerFrom = lib.newerFrom or {}
lib.frame = lib.frame or CreateFrame("Frame")

lib.OWN_CODE_FIELD = "X-SharedScrollsNetwork-OwnCode"
lib.ownCode = nil

local net, listing = lib.net, lib.listing

local function now() return time() end

local issecret = rawget(_G, "issecretvalue")
local function hidden(...)
  if type(issecret) ~= "function" then return false end
  for i = 1, select("#", ...) do
    if issecret((select(i, ...))) then return true end
  end
  return false
end

local reported, lastError = {}, nil
local function caught(ok, ...)
  if not ok then
    local err = ...
    lastError = tostring(err)
    if not reported[lastError] and type(geterrorhandler) == "function" then
      reported[lastError] = true
      geterrorhandler()(err)
    end
  end
  return ok, ...
end
local function safe(fn, ...) return caught(pcall(fn, ...)) end

local function after(s, fn)
  if C_Timer and C_Timer.After then C_Timer.After(s, function() safe(fn) end) else safe(fn) end
end

local function api(space, name)
  local t = rawget(_G, space)
  local fn = type(t) == "table" and t[name] or nil
  if type(fn) ~= "function" then fn = rawget(_G, name) end
  return type(fn) == "function" and fn or nil
end

function lib.RegisterCallback(owner, event, method, arg)
  if type(event) ~= "string" then error("Usage: lib.RegisterCallback(owner, \"Event\", method)", 2) end
  if owner == lib then owner = method end
  method = method or event
  if type(method) == "string" and type(owner) ~= "table" then error("A method name needs an owner table.", 2) end
  if type(method) ~= "string" and type(method) ~= "function" then error("The method must be a name or a function.", 2) end
  if owner == nil then error("The callback needs an owner.", 2) end
  lib.callbacks[event] = lib.callbacks[event] or {}
  lib.callbacks[event][owner] = { method = method, arg = arg }
end

function lib.UnregisterCallback(owner, event)
  local list = lib.callbacks[event]
  if list then list[owner] = nil end
end

function lib.UnregisterAllCallbacks(owner)
  for _, list in pairs(lib.callbacks) do list[owner] = nil end
end

local function fire(event, ...)
  local list = lib.callbacks[event]
  if not list then return end
  for owner, cb in pairs(list) do
    if type(cb.method) == "string" then
      local fn = owner[cb.method]
      if type(fn) == "function" then safe(fn, owner, event, ...) end
    elseif cb.arg ~= nil then
      safe(cb.method, cb.arg, event, ...)
    else
      safe(cb.method, event, ...)
    end
  end
end

local function hostsChanged()
  local n = 0
  for _ in pairs(lib.hosts) do
    n = n + 1
    if n > T.BIG_LIST then break end
  end
  if n <= T.BIG_LIST then return fire("HostsChanged") end
  if lib.changeSoon then return end
  lib.changeSoon = true
  after(T.REDRAW_GAP, function()
    lib.changeSoon = nil
    fire("HostsChanged")
  end)
end

local function short(name)
  if type(name) ~= "string" or name == "" then return nil end
  if type(Ambiguate) == "function" then
    local ok, s = pcall(Ambiguate, name, "none")
    if ok and type(s) == "string" and s ~= "" then return s end
  end
  return (name:gsub("%-.*$", ""))
end

local function keyOf(name)
  local s = short(name)
  return s and s:lower() or nil
end

local function same(key, other)
  if not key or not other then return false end
  return key == other or other:sub(1, #key + 1) == key .. " " or key:sub(1, #other + 1) == other .. " "
end

local function myName()
  if type(UnitName) ~= "function" then return nil end
  local ok, first, second = pcall(UnitName, "player")
  if not ok or hidden(first, second) or type(first) ~= "string" or first == "" then return nil end
  return first, second
end

local function isMe(name)
  local key = keyOf(name)
  if not key then return false end
  if lib.selfKey and key == lib.selfKey then return true end
  local first, second = myName()
  if not first then return false end
  if type(second) == "string" and second ~= "" and key == keyOf(first .. " " .. second) then return true end
  return key == keyOf(first)
end

local function pick(list, name)
  local key = keyOf(name)
  if not key then return nil end
  if list[key] then return list[key] end
  local hit
  for k, v in pairs(list) do
    if k:sub(1, #key + 1) == key .. " " then
      if hit then return nil end
      hit = v
    end
  end
  return hit
end

local function cut(s, most)
  if #s <= most then return s end
  s = s:sub(1, most)
  local i = #s
  while i > 1 and s:byte(i) >= 128 and s:byte(i) < 192 do i = i - 1 end
  local b = s:byte(i)
  local size = b >= 240 and 4 or b >= 224 and 3 or b >= 192 and 2 or 1
  if #s - i + 1 < size then s = s:sub(1, i - 1) end
  return s
end

local function clean(v)
  return cut((tostring(v == nil and "" or v):gsub("[%^|%c]", "")), 48)
end

local function pack(op, ...)
  local parts = { op, lib.PROTOCOL }
  for i = 1, select("#", ...) do parts[#parts + 1] = clean((select(i, ...))) end
  return table.concat(parts, "^")
end

local function split(msg)
  if type(msg) ~= "string" or #msg > 255 then return nil end
  local parts = {}
  for piece in (msg .. "^"):gmatch("([^%^]*)%^") do
    parts[#parts + 1] = cut((piece:gsub("[|%c]", "")):match("^%s*(.-)%s*$"), 48)
  end
  return parts
end

local CLASSES = { WARRIOR = 1, PALADIN = 1, HUNTER = 1, ROGUE = 1, PRIEST = 1, SHAMAN = 1, MAGE = 1, WARLOCK = 1,
  DRUID = 1, DEATHKNIGHT = 1, MONK = 1, DEMONHUNTER = 1, EVOKER = 1 }
local function classOf(c) return CLASSES[c] and c or nil end
local function levelOf(v)
  local n = tonumber(v)
  if n and n >= 1 and n <= 100 then return math.floor(n) end
end
local function askId(v) return type(v) == "string" and v:match("^%w%w?%w?%w?%w?%w?%w?%w?%w?%w?$") or nil end
local function text(v) return type(v) == "string" and v ~= "" and v or nil end

local BAG_AURAS = { 1331671, 429960 }
local CITY_MAPS = { [1453] = true, [1454] = true, [1455] = true, [1456] = true, [1457] = true, [1458] = true }
local function gameResting() return type(IsResting) == "function" and IsResting() == true end
local inBag
local function resting() return gameResting() and not inBag() end
local function members() return type(GetNumGroupMembers) == "function" and (tonumber(GetNumGroupMembers()) or 0) or 0 end
local function leader() return type(UnitIsGroupLeader) == "function" and UnitIsGroupLeader("player") == true end
local function inRaid() return type(IsInRaid) == "function" and IsInRaid() == true end
local function inCombat()
  if type(InCombatLockdown) == "function" and InCombatLockdown() then return true end
  return type(UnitAffectingCombat) == "function" and UnitAffectingCombat("player") == true
end
local function myClass()
  if type(UnitClass) ~= "function" then return nil end
  local _, c = UnitClass("player")
  return c
end
local function myLevel() return type(UnitLevel) == "function" and UnitLevel("player") or nil end
local function myFaction() return type(UnitFactionGroup) == "function" and UnitFactionGroup("player") or nil end

local function placeText(fn)
  if type(fn) ~= "function" then return "" end
  local ok, s = pcall(fn)
  if not ok or hidden(s) or type(s) ~= "string" then return "" end
  return s
end

local function place()
  local zone = placeText(GetRealZoneText)
  if zone == "" then zone = placeText(GetZoneText) end
  local sub = placeText(GetSubZoneText)
  if sub == zone then sub = "" end
  return zone, sub
end

local function bagAura()
  local api = rawget(_G, "C_UnitAuras")
  if type(api) ~= "table" or type(api.GetPlayerAuraBySpellID) ~= "function" then return false end
  for _, id in ipairs(BAG_AURAS) do
    local ok, aura = pcall(api.GetPlayerAuraBySpellID, id)
    if ok and aura ~= nil and not hidden(aura) then return true end
  end
  return false
end

local function mapCall(name, ...)
  local api = rawget(_G, "C_Map")
  if type(api) ~= "table" or type(api[name]) ~= "function" then return nil end
  local ok, a = pcall(api[name], ...)
  if ok and not hidden(a) then return a end
end

local function myMap()
  local id = mapCall("GetBestMapForUnit", "player")
  return type(id) == "number" and id > 0 and id or nil
end

local function inCity()
  local id = myMap()
  for _ = 1, 4 do
    if not id then return false end
    if CITY_MAPS[id] then return true end
    local info = mapCall("GetMapInfo", id)
    local parent = type(info) == "table" and info.parentMapID
    id = type(parent) == "number" and not hidden(parent) and parent > 0 and parent ~= id and parent or nil
  end
  return false
end

local function mySpot()
  local map = myMap()
  local pos = map and mapCall("GetPlayerMapPosition", map, "player")
  if type(pos) ~= "table" then return nil end
  local x, y = pos.x, pos.y
  if type(pos.GetXY) == "function" then
    local ok, a, b = pcall(pos.GetXY, pos)
    if ok then x, y = a, b end
  end
  if hidden(x, y) or type(x) ~= "number" or type(y) ~= "number" then return nil end
  if x < 0 or x > 1 or y < 0 or y > 1 or (x == 0 and y == 0) then return nil end
  return map, math.floor(x * 1000 + 0.5), math.floor(y * 1000 + 0.5)
end

function inBag()
  return gameResting() and bagAura() and not inCity()
end

local function party()
  local out = {}
  if type(UnitName) ~= "function" then return out end
  for i = 1, 4 do
    local ok, first, second = pcall(UnitName, "party" .. i)
    if ok and not hidden(first, second) and type(first) == "string" and first ~= "" then
      out[keyOf(first) or ""] = true
      if type(second) == "string" and second ~= "" then out[keyOf(first .. " " .. second) or ""] = true end
    end
  end
  return out
end

local FINDING = { queued = true, listed = true, rolecheck = true, proposal = true, suspended = true }
local function inFinder()
  local listed = C_LFGList and C_LFGList.HasActiveEntryInfo
  if type(listed) == "function" then
    local ok, yes = pcall(listed)
    if ok and not hidden(yes) and yes == true then return true end
  end
  if type(GetLFGMode) == "function" then
    for category = 1, tonumber(NUM_LE_LFG_CATEGORYS) or 7 do
      local ok, mode = pcall(GetLFGMode, category)
      if ok and mode ~= nil and not hidden(mode) and FINDING[mode] then return true end
    end
  end
  return false
end

local function ignored(name)
  local fn = C_FriendList and C_FriendList.IsIgnored
  if type(fn) ~= "function" then return false end
  local ok, yes = pcall(fn, name)
  return ok and yes == true
end

local function serverOf(guid)
  if hidden(guid) or type(guid) ~= "string" then return nil end
  return tonumber(guid:match("^Player%-(%d+)%-"))
end

local function myServer()
  if lib.server then return lib.server end
  local fn = rawget(_G, "UnitGUID")
  if type(fn) ~= "function" then return nil end
  local ok, guid = pcall(fn, "player")
  if ok then lib.server = serverOf(guid) end
  return lib.server
end

local function isFriend(name)
  local key = keyOf(name)
  local count = api("C_FriendList", "GetNumFriends")
  if not key or not count then return false end
  local list = rawget(_G, "C_FriendList")
  local byIndex = type(list) == "table" and list.GetFriendInfoByIndex or nil
  local old = rawget(_G, "GetFriendInfo")
  local ok, n = pcall(count)
  for i = 1, ok and tonumber(n) or 0 do
    local who
    if type(byIndex) == "function" then
      local got, info = pcall(byIndex, i)
      if got and type(info) == "table" then who = info.name end
    elseif type(old) == "function" then
      local got, v = pcall(old, i)
      if got then who = v end
    end
    if not hidden(who) and type(who) == "string" and same(key, keyOf(who)) then return true end
  end
  return false
end

local function myGuild()
  local fn = rawget(_G, "GetGuildInfo")
  if type(fn) ~= "function" then return nil end
  local ok, guild = pcall(fn, "player")
  if ok and not hidden(guild) and type(guild) == "string" and guild ~= "" then return guild end
end

local function inMyGuild(name)
  local key = keyOf(name)
  local count, info = rawget(_G, "GetNumGuildMembers"), rawget(_G, "GetGuildRosterInfo")
  if not key or not myGuild() or type(count) ~= "function" or type(info) ~= "function" then return false end
  local ok, n = pcall(count)
  for i = 1, ok and tonumber(n) or 0 do
    local got, who = pcall(info, i)
    if got and not hidden(who) and type(who) == "string" and same(key, keyOf(who)) then return true end
  end
  return false
end

local function askRoster()
  local fn = api("C_GuildInfo", "GuildRoster")
  if fn and myGuild() then pcall(fn) end
end

local function loaded(name)
  local fn = api("C_AddOns", "IsAddOnLoaded")
  if not fn then return false end
  local ok, yes = pcall(fn, name)
  return ok and (yes == true or yes == 1)
end

local function metadata(name, field)
  local fn = api("C_AddOns", "GetAddOnMetadata")
  if not fn then return nil end
  local ok, value = pcall(fn, name, field)
  return ok and type(value) == "string" and value or nil
end

local function findOwnCode()
  local count, info = api("C_AddOns", "GetNumAddOns"), api("C_AddOns", "GetAddOnInfo")
  if not count or not info then return false end
  local ok, n = pcall(count)
  for i = 1, ok and tonumber(n) or 0 do
    local got, name = pcall(info, i)
    if got and type(name) == "string" and loaded(name) then
      local value = metadata(name, lib.OWN_CODE_FIELD)
      if value and value ~= "" and value ~= "0" then return name end
    end
  end
  return false
end

function lib:OwnCodeHere()
  if lib.ownCode == nil then lib.ownCode = findOwnCode() end
  return lib.ownCode or nil
end

local function channelId()
  if type(GetChannelName) ~= "function" then return nil end
  local ok, id = pcall(GetChannelName, lib.CHANNEL)
  id = ok and tonumber(id) or nil
  if id and id > 0 then return id end
  return nil
end

local function ours(...)
  local base, full = select(9, ...), select(4, ...)
  if hidden(base, full) then return false end
  local name = type(base) == "string" and base or full
  return type(name) == "string" and name:lower():find(lib.CHANNEL:lower(), 1, true) ~= nil
end

local function lineName(global, english)
  local pattern
  return function(line)
    if hidden(line) or type(line) ~= "string" then return nil end
    if not pattern then
      local f = rawget(_G, global)
      if type(f) ~= "string" or not f:find("%s", 1, true) then f = english end
      f = f:gsub("[%(%)%.%+%-%*%?%[%]%^%$%%]", "%%%0")
      pattern = "^" .. (f:gsub("%%%%s", "(.+)")) .. "$"
    end
    return line:match(pattern)
  end
end
local offlineName = lineName("ERR_CHAT_PLAYER_NOT_FOUND_S", "No player named '%s' is currently playing.")
local declinedName = lineName("ERR_DECLINE_GROUP_S", "%s declines your group invitation.")
local groupedName = lineName("ERR_ALREADY_IN_GROUP_S", "%s is already in a group.")

local function hookChat()
  if net.hooked or type(ChatFrame_AddMessageEventFilter) ~= "function" then return end
  net.hooked = true
  local function channelFilter(_, _, ...) return ours(...) end
  for _, ev in ipairs({ "CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_CHANNEL_NOTICE_USER", "CHAT_MSG_CHANNEL",
    "CHAT_MSG_CHANNEL_JOIN", "CHAT_MSG_CHANNEL_LEAVE" }) do
    pcall(ChatFrame_AddMessageEventFilter, ev, channelFilter)
  end
  pcall(ChatFrame_AddMessageEventFilter, "CHAT_MSG_SYSTEM", function(_, _, line)
    local who = offlineName(line)
    local at = who and net.whispered[keyOf(who) or ""]
    return at ~= nil and now() - at < T.NOT_FOUND
  end)
end

local function hideChannel()
  local remove = rawget(_G, "ChatFrame_RemoveChannel") or (ChatFrameUtil and ChatFrameUtil.RemoveChannel)
  if type(remove) ~= "function" then return end
  for i = 1, tonumber(NUM_CHAT_WINDOWS) or 10 do
    local cf = _G["ChatFrame" .. i]
    if cf then pcall(remove, cf, lib.CHANNEL) end
  end
end

local function send(msg, kind, target, spare)
  local fn = api("C_ChatInfo", "SendAddonMessage")
  if not fn then return false end
  local t = now()
  net.tokens = math.min(T.BUDGET, (net.tokens or T.BUDGET) + math.max(0, t - (net.refilled or t)))
  net.refilled = t
  if spare and net.tokens < T.SPARE then return false end
  net.tokens = net.tokens - 1
  if kind == "CHANNEL" then
    for m, at in pairs(net.sent) do if t - at > 15 then net.sent[m] = nil end end
    net.sent[msg] = t
  end
  local ok, res = pcall(fn, lib.PREFIX, msg, kind, target)
  return ok and (res == nil or res == true or res == 0)
end

local broadcast

local function askOwner()
  if net.ownerAsked or not net.joined or not net.hooked or not channelId() then return end
  local owner = rawget(_G, "DisplayChannelOwner")
  if type(owner) ~= "function" then return end
  net.ownerAsked = true
  pcall(owner, lib.CHANNEL)
end

local function joined()
  local was = net.joined
  net.joined, net.joining, net.failed, net.joinedAt = true, nil, false, now()
  net.locked, net.backoff, net.retryAt = nil, nil, nil
  net.ownerAsked = nil
  hookChat()
  hideChannel()
  local at = net.joinedAt
  after(T.CONFIRM, function() if net.joinedAt == at then askOwner() end end)
  local out = net.waiting
  net.waiting = {}
  for _, msg in ipairs(out) do broadcast(msg) end
  if not was then fire("ConnectionChanged", true) end
end

local function freeSlots()
  local fn = rawget(_G, "GetChannelName")
  local most = tonumber(rawget(_G, "MAX_WOW_CHAT_CHANNELS")) or 10
  if type(fn) ~= "function" then return most end
  local used = 0
  for i = 1, most do
    local ok, id = pcall(fn, i)
    if ok and not hidden(id) and (tonumber(id) or 0) > 0 then used = used + 1 end
  end
  return most - used
end

local function quitting() return net.quitAt ~= nil and now() - net.quitAt < T.QUIT_QUIET end

local function need()
  net.wanted, net.idle = true, nil
  if net.joined then return true end
  if quitting() then return false end
  if channelId() then joined() return true end
  if not lib.loggedIn or (net.readyAt and now() < net.readyAt) or net.joining then return false end
  if net.retryAt and now() < net.retryAt then return false end
  if net.spare and freeSlots() <= net.spare then
    if net.locked ~= "slots" then
      net.locked = "slots"
      fire("ConnectionChanged", false, "slots")
    end
    return false
  end
  if net.locked == "slots" then net.locked = nil end
  hookChat()
  net.joining, net.failed = now(), false
  if type(JoinTemporaryChannel) == "function" then pcall(JoinTemporaryChannel, lib.CHANNEL) end
  if channelId() then joined() return true end
  return false
end

function broadcast(msg)
  local id = net.joined and channelId() or nil
  if not id then
    net.joined = false
    local op = msg:sub(1, 1)
    for i = #net.waiting, 1, -1 do
      if net.waiting[i]:sub(1, 1) == op then table.remove(net.waiting, i) end
    end
    net.waiting[#net.waiting + 1] = msg
    need()
    return false
  end
  return send(msg, "CHANNEL", id)
end

local function whisper(target, msg, spare)
  if type(target) ~= "string" or target == "" then return false end
  local key = keyOf(target)
  if key then net.whispered[key] = now() end
  return send(msg, "WHISPER", target, spare)
end

local function shutOut(why)
  local news = net.joined or net.locked ~= why
  net.joined, net.joining, net.failed, net.owner = false, nil, true, false
  net.backoff = math.min(T.REJOIN_MOST, net.backoff and net.backoff * 2 or T.REJOIN)
  net.retryAt = now() + net.backoff
  net.locked = why
  if news then fire("ConnectionChanged", false, why) end
end

local function mend()
  local password = rawget(_G, "SetChannelPassword")
  if net.passworded and type(password) == "function" and pcall(password, lib.CHANNEL, "") then
    net.passworded = false
  end
  local unban = rawget(_G, "ChannelUnban")
  if type(unban) == "function" then
    for name in pairs(net.banned) do pcall(unban, lib.CHANNEL, name) end
  end
  net.banned = {}
end

local function handOver()
  local fn = rawget(_G, "SetChannelOwner")
  if not net.owner or not net.joined or type(fn) ~= "function" then return end
  local best
  for _, h in pairs(lib.hosts) do
    if not lib.refused[h.key] and not isMe(h.full) and (not best or h.heard > best.heard) then best = h end
  end
  if best then pcall(fn, lib.CHANNEL, best.full) end
end

local function onNotice(kind, name, other)
  if hidden(kind, name, other) or type(kind) ~= "string" then return end
  name = type(name) == "string" and name or ""
  other = type(other) == "string" and other or ""
  if kind == "YOU_JOINED" or kind == "YOU_CHANGED" then
    if not net.joined and channelId() then joined() end
    askOwner()
  elseif kind == "YOU_LEFT" then
    if net.joined and not net.leaving and not quitting() then shutOut("left") end
  elseif kind == "WRONG_PASSWORD" then
    shutOut("password")
  elseif kind == "BANNED" then
    shutOut("banned")
  elseif kind == "PLAYER_KICKED" then
    if net.joined and (isMe(name) or isMe(other)) then shutOut("left") end
  elseif kind == "PASSWORD_CHANGED" then
    net.passworded = not isMe(name)
  elseif kind == "PLAYER_BANNED" then
    for _, n in ipairs({ name, other }) do
      if n ~= "" and not isMe(n) then net.banned[n] = true end
    end
  elseif kind == "PLAYER_UNBANNED" then
    net.banned[name], net.banned[other] = nil, nil
  elseif kind == "OWNER_CHANGED" or kind == "CHANNEL_OWNER" then
    net.owner = name ~= "" and isMe(name)
    if net.owner then mend() end
  end
end

local function learnSelf(msg, sender)
  if lib.selfKey then return false end
  local at = net.sent[msg]
  if not at or now() - at > 15 then return false end
  local key, me = keyOf(sender), keyOf((myName()))
  if not key or not me or (key ~= me and key:sub(1, #me + 1) ~= me .. " ") then return false end
  lib.selfKey = key
  if lib.hosts[key] then
    lib.hosts[key] = nil
    hostsChanged()
  end
  return true
end

local askGone

local function stillAway(key, server)
  if not server or server == myServer() or lib.awayServers[server] then return end
  local seen = lib.awayFrom[server] or {}
  lib.awayFrom[server] = seen
  seen[key] = true
  local n = 0
  for _ in pairs(seen) do n = n + 1 end
  if n < T.AWAY_FROM then return end
  lib.awayServers[server] = true
  local changed = false
  for k, h in pairs(lib.hosts) do
    if h.server == server then lib.hosts[k] = nil; changed = true end
  end
  if changed then hostsChanged() end
end

local function spotOf(p)
  local map = tonumber(type(p[13]) == "string" and p[13]:match("^%d%d?%d?%d?%d?%d?$") or nil)
  local x = tonumber(type(p[14]) == "string" and p[14]:match("^%d%d?%d?%d?$") or nil)
  local y = tonumber(type(p[15]) == "string" and p[15]:match("^%d%d?%d?%d?$") or nil)
  if not (map and map > 0 and x and y and x <= 1000 and y <= 1000) then return nil end
  return map, x / 1000, y / 1000
end

local function heard(sender, p)
  local key = keyOf(sender)
  local zone = p[3] ~= "" and p[3] or nil
  if not key or not zone or lib.refused[key] then return end
  local function drop()
    if lib.hosts[key] then lib.hosts[key] = nil; hostsChanged() end
  end
  local theirs = p[7] ~= "" and p[7] or nil
  local mine = myFaction()
  if theirs and mine and theirs ~= mine then return drop() end
  if p[9] == "0" then return drop() end
  local server = tonumber(type(p[10]) == "string" and p[10]:match("^%d+$") or nil)
  if server and lib.awayServers[server] then return drop() end
  local friends = p[11] == "f"
  if friends and not (isFriend(sender) or (text(p[12]) ~= nil and text(p[12]) == myGuild())) then return drop() end
  local t = now()
  local listedFor = math.max(0, math.min(86400, tonumber(p[8]) or 0))
  local since = t - listedFor
  local away = lib.away[key]
  if away then
    if since <= away.since + T.RELIST then
      stillAway(key, server)
      return drop()
    end
    lib.away[key] = nil
  end
  local was = lib.hosts[key]
  local map, x, y = spotOf(p)
  local h = { key = key, full = sender, name = short(sender), zone = zone, subzone = p[4] ~= "" and p[4] or nil,
    class = classOf(p[5]), level = levelOf(p[6]), faction = theirs, heard = t, since = since, server = server,
    audience = friends and "friends" or nil, map = map, x = x, y = y }
  lib.hosts[key] = h
  if not was or was.zone ~= h.zone or was.subzone ~= h.subzone or was.map ~= h.map or was.x ~= h.x or was.y ~= h.y then
    hostsChanged()
  end
end

local function gone(sender, why, unreached)
  local key = keyOf(sender)
  if not key then return false end
  askGone(key, why)
  local h = lib.hosts[key]
  if h and unreached then lib.away[key] = { since = h.since } end
  if h then
    lib.hosts[key] = nil
    hostsChanged()
    return true
  end
  return false
end

local function prune()
  local t, changed = now(), false
  for key, h in pairs(lib.hosts) do
    if t - h.heard > T.HEARD_FOR or isMe(h.full) then
      lib.hosts[key] = nil
      changed = true
    end
  end
  if changed then hostsChanged() end
  for key, at in pairs(listing.whoFrom) do
    if t - at >= T.ANSWER_GAP then listing.whoFrom[key] = nil end
  end
  for key, at in pairs(net.whispered) do
    if t - at >= T.NOT_FOUND then net.whispered[key] = nil end
  end
end

local function copyHost(h)
  return { name = h.name, full = h.full, zone = h.zone, subzone = h.subzone, class = h.class, level = h.level,
    faction = h.faction, since = h.since, heard = h.heard, server = h.server, audience = h.audience,
    map = h.map, x = h.x, y = h.y }
end

local ANYONE = "*"
function lib:Refresh(force, owner)
  net.holds[owner == nil and ANYONE or owner] = true
  need()
  if net.joinedAt and now() - net.joinedAt > T.WHO_FOR then return false end
  if not force and now() - net.lastWho < T.WHO_EVERY then return false end
  net.lastWho = now()
  broadcast(pack("W"))
  return true
end

function lib:GetHosts()
  prune()
  local out = {}
  for _, h in pairs(lib.hosts) do out[#out + 1] = copyHost(h) end
  table.sort(out, function(a, b)
    if a.zone ~= b.zone then return a.zone < b.zone end
    return a.name < b.name
  end)
  return out
end

function lib:IterateHosts()
  local list, i = self:GetHosts(), 0
  return function()
    i = i + 1
    local h = list[i]
    if h then return h.name, h end
  end
end

function lib:GetHost(name)
  local h = pick(lib.hosts, name)
  return h and copyHost(h) or nil
end

function lib:IsConnected()
  if net.joined then return true end
  return false, net.locked or (net.joining and "joining") or (net.idle and "idle") or nil
end

function lib:Release(owner)
  if owner == nil then error("Usage: lib:Release(owner)", 2) end
  net.holds[owner] = nil
  net.letGo = true
end

function lib:SetSpareSlots(n)
  n = math.floor(tonumber(n) or 0)
  net.spare = n > 0 and math.min(n, 9) or nil
  return net.spare or 0
end

function lib:MyServer() return myServer() end

local function room()
  if inRaid() or inFinder() then return false end
  local n = members()
  if n > 0 and not leader() then return false end
  n = math.max(n, 1)
  for _, g in pairs(listing.guests) do if g.state ~= "joined" then n = n + 1 end end
  return n < 5
end

function lib:ListingStatus()
  if not listing.open then return false, "off" end
  if self:OwnCodeHere() then return false, "owncode" end
  if not resting() then return false, "notresting" end
  if inFinder() then return false, "finder" end
  if not room() then return false, "full" end
  return true, nil
end

local function statusChanged()
  local on, why = lib:ListingStatus()
  if on ~= listing.lastOn or why ~= listing.lastWhy then
    listing.lastOn, listing.lastWhy = on, why
    fire("ListingChanged", on, why)
  end
end

local function hello()
  local zone, sub = place()
  local listedFor = math.max(0, now() - (listing.liveSince or now()))
  local friends = listing.audience == "friends"
  local map, x, y = mySpot()
  return pack("H", zone, sub, myClass() or "", myLevel() or "", myFaction() or "", listedFor, room() and "1" or "0",
    myServer() or "", friends and "f" or "", friends and myGuild() or "", map or "", x or "", y or "")
end

local function beacon(force)
  if not listing.live then return false end
  local t = now()
  if not force and t - listing.lastBeacon < T.BEACON_EVERY then return false end
  listing.said, listing.lastBeacon = room(), t
  listing.lastPlace = table.concat({ place() }, "/")
  broadcast(hello())
  return true
end

local function checkRoom()
  if not listing.live then return false end
  local r = room()
  if r == listing.said then return false end
  if not r then return beacon(true) end
  if now() - listing.lastBeacon < T.ROOM_GAP then return false end
  return beacon(true)
end

local function goLive()
  listing.live, listing.liveSince, listing.said = true, now(), nil
  need()
  beacon(true)
end

local function goQuiet()
  if not listing.live then return false end
  listing.live, listing.liveSince, listing.said = false, nil, nil
  broadcast(pack("G"))
  for key, g in pairs(listing.guests) do
    if g.state == "inviting" or g.state == "checking" then
      whisper(g.full, pack("N", g.id, "closed"))
      listing.guests[key] = nil
    end
  end
  return true
end

local function tickListing()
  local want = listing.open and lib.loggedIn and resting() and not lib:OwnCodeHere()
  if want and not listing.live then
    goLive()
  elseif not want and listing.live then
    goQuiet()
  end
  if listing.live and not beacon(false) then
    local here = table.concat({ place() }, "/")
    if here ~= listing.lastPlace and now() - listing.lastBeacon >= T.PLACE_EVERY then beacon(true) else checkRoom() end
  end
  statusChanged()
end

local function onWho(sender)
  if lib:OwnCodeHere() or not listing.live or not room() then return end
  local key, t = keyOf(sender), now()
  if not key or t - (listing.whoFrom[key] or 0) < T.ANSWER_GAP then return end
  listing.whoFrom[key] = t
  after(math.random() * 2, function()
    if listing.live and room() then whisper(sender, hello(), true) end
  end)
end

function lib:SetOpen(on)
  listing.open = on and true or false
  if listing.open then need() end
  safe(tickListing)
  return listing.open
end

function lib:IsOpen() return listing.open end

function lib:SetAudience(who)
  listing.audience = who == "friends" and "friends" or nil
  if listing.audience then askRoster() end
  if listing.live then beacon(true) end
  return listing.audience or "all"
end

function lib:SetInviteCheck(owner, fn)
  if owner == nil then error("Usage: lib:SetInviteCheck(owner, fn)", 2) end
  if fn ~= nil and type(fn) ~= "function" then error("The check must be a function, or nil to remove it.", 2) end
  listing.checks[owner] = fn
end

local function onTheWay()
  local n = 0
  for _ in pairs(listing.guests) do n = n + 1 end
  return n
end

local function invite(g)
  if listing.guests[g.key] ~= g or g.state ~= "inviting" then return end
  if not listing.live then
    listing.guests[g.key] = nil
    whisper(g.full, pack("N", g.id, "closed"))
    return
  end
  local fn = api("C_PartyInfo", "InviteUnit")
  if not fn or not pcall(fn, g.full) then
    listing.guests[g.key] = nil
    whisper(g.full, pack("N", g.id, "no"))
    return
  end
  local t = now()
  listing.lastInvite, g.state, g.at = t, "invited", t
  whisper(g.full, pack("Y", g.id))
  fire("Coming", g.name, { full = g.full, zone = g.zone, level = g.level, class = g.class })
  checkRoom()
end

local function runChecks(g, done)
  local list = {}
  for _, fn in pairs(listing.checks) do list[#list + 1] = fn end
  if #list == 0 then return done(true) end
  local left, over = #list, false
  local function finish(yes, why)
    if over then return end
    if yes then
      left = left - 1
      if left > 0 then return end
    end
    over = true
    done(yes, why)
  end
  local mage = { full = g.full, zone = g.zone, level = g.level, class = g.class }
  for _, fn in ipairs(list) do
    if over then break end
    local said = false
    local function answer(yes, why)
      if said then return end
      said = true
      finish(yes == true, why == "busy" and "busy" or nil)
    end
    local ok, res, why = safe(fn, g.name, mage, answer)
    if not ok then answer(false)
    elseif res == true or res == false then answer(res, why) end
  end
  if not over then after(T.CHECK_WAIT, function() finish(false, "busy") end) end
end

local function onAsk(sender, id, zone, level, class)
  if lib:OwnCodeHere() then return end
  id = askId(id)
  local key = keyOf(sender)
  if not id or not key then return end
  local function no(why) whisper(sender, pack("N", id, why)) end
  if not listing.live then no("closed") return end
  if not resting() then no("rest") return end
  if inCombat() then no("combat") return end
  if ignored(short(sender)) or lib.refused[key] or (listing.misses[key] or 0) >= T.MISSES then no("no") return end
  local c = classOf(class)
  if c and c ~= "MAGE" then no("no") return end
  if listing.audience == "friends" and not (isFriend(sender) or inMyGuild(sender)) then no("no") return end
  local t, g = now(), listing.guests[key]
  if g and (g.state == "joined" or g.state == "checking" or t - g.at < T.SAME_YES) then
    g.id = id
    if g.state ~= "inviting" and g.state ~= "checking" then whisper(sender, pack("Y", id)) end
    return
  end
  if g then listing.guests[key] = nil end
  if not room() then no("closed") return end
  if onTheWay() >= T.MOST then no("busy") return end
  g = { key = key, full = sender, name = short(sender), id = id, at = t, state = "checking",
    zone = text(zone), level = levelOf(level), class = classOf(class) }
  listing.guests[key] = g
  runChecks(g, function(yes, why)
    if listing.guests[g.key] ~= g or g.state ~= "checking" then return end
    if not yes then
      listing.guests[g.key] = nil
      whisper(g.full, pack("N", g.id, why or "no"))
      checkRoom()
      return
    end
    g.state = "inviting"
    local wait = (listing.lastInvite or 0) + 1 - now()
    if wait > 0 then after(wait, function() invite(g) end) else invite(g) end
  end)
end

local function miss(key)
  listing.misses[key] = (listing.misses[key] or 0) + 1
end

local function partyClass(key)
  if type(UnitName) ~= "function" or type(UnitClass) ~= "function" then return nil end
  for i = 1, 4 do
    local unit = "party" .. i
    local ok, first, second = pcall(UnitName, unit)
    if ok and not hidden(first, second) and type(first) == "string" and first ~= "" then
      local whole = type(second) == "string" and second ~= "" and keyOf(first .. " " .. second) or nil
      if keyOf(first) == key or whole == key then
        local got, _, c = pcall(UnitClass, unit)
        if got and not hidden(c) and type(c) == "string" then return c end
        return nil
      end
    end
  end
end

local function checkGuests()
  local t, here = now(), party()
  for key, g in pairs(listing.guests) do
    if here[key] then
      if g.state == "invited" then
        g.state = "joined"
        listing.misses[key] = nil
        local c = partyClass(key)
        if c and c ~= "MAGE" then listing.misses[key] = T.MISSES end
      end
    elseif g.state == "joined" then
      listing.guests[key] = nil
    elseif g.state == "invited" and t - g.at > T.JOIN_FOR then
      listing.guests[key] = nil
      if not g.left then miss(key) end
    end
    if listing.guests[key] and t - g.at > T.KEEP_ASK then listing.guests[key] = nil end
  end
end

local function lapsed(name, counts)
  local key = keyOf(name)
  local g = key and listing.guests[key]
  if not g or g.state == "joined" then return end
  listing.guests[key] = nil
  if counts then miss(key) end
  checkRoom()
end

local function onCancel(sender)
  local key = keyOf(sender)
  local g = key and listing.guests[key]
  if not g then return end
  listing.guests[key] = nil
  fire("Cancelled", g.name)
  checkRoom()
end

local function onArrived(sender)
  local key = keyOf(sender)
  local g = key and listing.guests[key]
  if not g or g.state == "inviting" then return end
  listing.guests[key] = nil
  fire("Arrived", g.name)
end

local HALF = { busy = true, combat = true, rest = true, closed = true }
local function strike(key, why)
  lib.strikes[key] = (lib.strikes[key] or 0) + (HALF[why] and 0.5 or 1)
  if lib.strikes[key] < T.STRIKES or lib.refused[key] then return end
  lib.refused[key] = true
  if lib.hosts[key] then
    lib.hosts[key] = nil
    hostsChanged()
  end
end

function lib:Ask(name)
  local mine = myClass()
  if mine and mine ~= "MAGE" then return false, "notmage" end
  local h = pick(lib.hosts, name)
  if not h then return false, "notlisted" end
  local a = lib.asks[h.key]
  if a and a.state == "asking" then return false, "asking" end
  lib.seq = (lib.seq or 0) + 1
  local id = tostring(now() % 100000) .. tostring(lib.seq % 100)
  lib.asks[h.key] = { key = h.key, full = h.full, name = h.name, id = id, at = now(), state = "asking" }
  whisper(h.full, pack("A", id, (place()), myLevel() or "", myClass() or "", "1"))
  return true
end

function lib:Cancel(name)
  local a = pick(lib.asks, name)
  if not a then return false end
  lib.asks[a.key] = nil
  whisper(a.full, pack("C", a.id))
  return true
end

function lib:Arrived(name)
  local a = pick(lib.asks, name)
  if not a or a.state ~= "yes" then return false end
  lib.asks[a.key] = nil
  lib.strikes[a.key] = nil
  whisper(a.full, pack("D", a.id))
  return true
end

local GONE = { offline = true, unlisted = true }

local function answered(a, yes, detail)
  if yes then
    a.state, a.at, a.via, a.grouped = "yes", now(), detail, members() > 0
  else
    lib.asks[a.key] = nil
    if not GONE[detail] then strike(a.key, detail) end
  end
  fire("Answered", a.name, yes, detail)
end

local function waiting(sender, id)
  local a = lib.asks[keyOf(sender) or ""]
  if a and a.state == "asking" and a.id == id then return a end
end

local function onYes(sender, id, via)
  local a = waiting(sender, id)
  if a then answered(a, true, text(via)) end
end

local function onNo(sender, id, why)
  local a = waiting(sender, id)
  if a then answered(a, false, text(why) or "no") end
end

local function onInvite(name)
  local key = not hidden(name) and keyOf(name) or nil
  if not key then return end
  lib.invitesFrom[key] = now()
  for _, a in pairs(lib.asks) do
    if same(key, a.key) or same(key, keyOf(a.via)) then
      a.invited = true
      lib.strikes[a.key] = nil
    end
  end
end

local function invitedLately(a)
  local t = now()
  for key, at in pairs(lib.invitesFrom) do
    if t - at <= T.SAME_YES + T.INVITE_WAIT and (same(key, a.key) or same(key, keyOf(a.via))) then return true end
  end
  return false
end

function askGone(key, why)
  local away = why == "offline" or why == "left"
  local a = lib.asks[key]
  if a and a.state == "asking" then
    if not away then whisper(a.full, pack("C", a.id)) end
    answered(a, false, away and "offline" or "unlisted")
  elseif a and why == "offline" then
    lib.asks[key] = nil
  end
  local g = listing.guests[key]
  if not g then return end
  if why == "offline" then
    listing.guests[key] = nil
  elseif why == "left" then
    if g.state == "invited" or g.state == "joined" then g.left = true else listing.guests[key] = nil end
  end
end

local function tickAsks()
  local t, late = now(), {}
  for key, a in pairs(lib.asks) do
    if a.state == "asking" and t - a.at > T.ASK_WAIT then
      late[#late + 1] = a
    elseif a.state == "yes" then
      if not a.invited and not a.judged and t - a.at > (a.via and T.LEAD_WAIT or T.INVITE_WAIT) then
        a.judged = true
        if not a.grouped and members() == 0 and not invitedLately(a) then strike(a.key) end
      end
      if t - a.at > T.KEEP_ASK then lib.asks[key] = nil end
    end
  end
  for _, a in ipairs(late) do
    whisper(a.full, pack("C", a.id))
    answered(a, false, "noanswer")
  end
  for key, at in pairs(lib.invitesFrom) do
    if t - at > T.JOIN_FOR then lib.invitesFrom[key] = nil end
  end
end

local function onMessage(prefix, msg, kind, sender)
  if hidden(prefix, msg, kind, sender) then return end
  if prefix ~= lib.PREFIX or type(sender) ~= "string" then return end
  if isMe(sender) or learnSelf(msg, sender) then return end
  local p = split(msg)
  if not p or #p < 2 then return end
  if p[2] ~= lib.PROTOCOL then
    local v, mine = tonumber(p[2]), tonumber(lib.PROTOCOL)
    if v and mine and v > mine and not lib.newer then
      lib.newerFrom[keyOf(sender) or sender] = true
      local n = 0
      for _ in pairs(lib.newerFrom) do n = n + 1 end
      if n >= T.NEWER_FROM then
        lib.newer = true
        fire("NewerProtocol", v)
      end
    end
    return
  end
  local op = p[1]
  if op == "H" then heard(sender, p)
  elseif op == "G" then gone(sender)
  elseif op == "W" then onWho(sender)
  elseif op == "A" then onAsk(sender, p[3], p[4], p[5], p[6])
  elseif op == "Y" then onYes(sender, p[3], p[4])
  elseif op == "N" then onNo(sender, p[3], p[4])
  elseif op == "C" then onCancel(sender)
  elseif op == "D" then onArrived(sender)
  end
end

local function login()
  if lib.loggedIn then return end
  lib.loggedIn = true
  net.readyAt = now() + T.JOIN_AFTER
  hookChat()
end

local function onEvent(event, ...)
  if event == "PLAYER_LOGIN" then
    login()
  elseif event == "ADDON_LOADED" then
    lib.ownCode = nil
  elseif event == "PLAYER_LOGOUT" then
    net.leaving = true
    if listing.live then broadcast(pack("G")) end
    handOver()
  elseif event == "CHAT_MSG_CHANNEL_NOTICE" or event == "CHAT_MSG_CHANNEL_NOTICE_USER" then
    if ours(...) then onNotice((...), (select(2, ...)), (select(5, ...))) end
  elseif event == "CHAT_MSG_ADDON" then
    onMessage(...)
  elseif event == "CHAT_MSG_CHANNEL_LEAVE" then
    local who = select(2, ...)
    if ours(...) and not hidden(who) and type(who) == "string" and who ~= "" and not isMe(who) then gone(who, "left") end
  elseif event == "CHAT_MSG_SYSTEM" then
    local line = (...)
    local who = offlineName(line)
    if who then gone(who, "offline", true) return end
    who = declinedName(line)
    if who then lapsed(who, true) return end
    who = groupedName(line)
    if who then lapsed(who, false) end
  elseif event == "PARTY_INVITE_REQUEST" then
    onInvite((...))
  elseif event == "GROUP_ROSTER_UPDATE" then
    checkGuests()
    checkRoom()
    statusChanged()
  else
    tickListing()
  end
end

local function canLeave()
  if not net.joined or not net.letGo or next(net.holds) ~= nil or listing.open then return false end
  if next(listing.guests) ~= nil then return false end
  for _, a in pairs(lib.asks) do if a.state == "asking" or a.state == "yes" then return false end end
  return not lib:OwnCodeHere()
end

local function leave()
  local fn = rawget(_G, "LeaveChannelByName")
  if type(fn) ~= "function" then return false end
  handOver()
  net.quitAt = now()
  net.joined, net.wanted, net.joining, net.failed, net.owner = false, false, nil, false, false
  net.locked, net.backoff, net.retryAt, net.idleSince, net.idle = nil, nil, nil, nil, true
  net.waiting, net.lastWho = {}, 0
  pcall(fn, lib.CHANNEL)
  if next(lib.hosts) then
    for k in pairs(lib.hosts) do lib.hosts[k] = nil end
    hostsChanged()
  end
  fire("ConnectionChanged", false, "idle")
  return true
end

local function tick()
  if not lib.loggedIn then return end
  if canLeave() then
    net.idleSince = net.idleSince or now()
    if now() - net.idleSince >= T.LEAVE_AFTER then leave() end
  else
    net.idleSince = nil
  end
  if net.wanted and not net.joined then
    if net.joining and now() - net.joining > T.JOIN_WAIT then
      net.joining, net.failed = nil, true
      net.retryAt = now() + (net.backoff or T.REJOIN)
    elseif not net.joining and (not net.failed or (net.retryAt and now() >= net.retryAt)) then
      need()
    end
    if net.joining and channelId() then joined() end
  elseif net.joined and not channelId() then
    net.joined = false
  end
  safe(checkGuests)
  safe(tickListing)
  safe(tickAsks)
  prune()
end

local frame = lib.frame
for _, ev in ipairs({ "PLAYER_LOGIN", "ADDON_LOADED", "PLAYER_LOGOUT", "PLAYER_UPDATE_RESTING", "ZONE_CHANGED",
  "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA", "CHAT_MSG_ADDON", "CHAT_MSG_CHANNEL_LEAVE", "CHAT_MSG_SYSTEM",
  "CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_CHANNEL_NOTICE_USER",
  "GROUP_ROSTER_UPDATE", "PARTY_INVITE_REQUEST" }) do
  pcall(frame.RegisterEvent, frame, ev)
end
for _, ev in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED",
  "UNIT_SPELLCAST_INTERRUPTED" }) do
  pcall(frame.UnregisterEvent, frame, ev)
end
lib.bag, lib.bagFromRest = nil, nil
frame:SetScript("OnEvent", function(_, event, ...) safe(onEvent, event, ...) end)
local acc = 0
frame:SetScript("OnUpdate", function(_, dt)
  acc = acc + (tonumber(dt) or 0)
  if acc >= 1 then
    acc = 0
    safe(tick)
  end
end)

do
  local register = api("C_ChatInfo", "RegisterAddonMessagePrefix")
  if register then pcall(register, lib.PREFIX) end
end
if type(IsLoggedIn) == "function" and IsLoggedIn() then
  login()
  net.readyAt = now()
end
