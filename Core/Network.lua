local ADDON, NS = ...

-- Thin wrapper around LibSharedScrollsNetwork-3.0 (spec 4.5). Never touches the library's
-- internal fields, never joins its channel or sends on its prefix directly.
NS.Network = NS.Network or {}

local lib = nil
local libOk = false
local warnedMissing = false
local warnedProtocol = false
local online = 0 -- hosts on the shared list at the last HostsChanged

-- The no-reasons the library sends in Answered; anything else is recorded as "no".
local ANSWERS = {
  busy = true, rest = true, combat = true, no = true, noanswer = true,
  offline = true, unlisted = true, closed = true,
}

local function LoadLib()
  if libOk then return true end
  -- LibStub is a table with a __call metamethod, so accept either shape.
  if type(LibStub) ~= "table" and type(LibStub) ~= "function" then
    if not warnedMissing then
      NS.Print("LibStub is unavailable; the shared network is disabled")
      warnedMissing = true
    end
    return false
  end

  local ok, result = pcall(LibStub, "LibSharedScrollsNetwork-3.0", true)
  if not ok or not result then
    if not warnedMissing then
      NS.Print("LibSharedScrollsNetwork-3.0 is missing; location sharing and hosts are disabled")
      warnedMissing = true
    end
    return false
  end

  lib = result
  libOk = true
  return true
end

-- Visitor confirmation (db.confirmVisitors) ---------------------------------------------

local POPUP = "INNLIGHT_VISITOR"

local function ClassLabel(classFile)
  if type(classFile) ~= "string" or classFile == "" then return nil end
  local names = LOCALIZED_CLASS_NAMES_MALE
  local localized = type(names) == "table" and NS.Platform.ReadString(names[classFile])
  return localized or (classFile:sub(1, 1) .. classFile:sub(2):lower())
end

-- "Jaina Proudmoore (Mage 60)". The library hands over plain text only (no | codes), and
-- the popup shows it as text.
local function VisitorLabel(name, mage)
  local who = (type(mage) == "table" and NS.Platform.ReadString(mage.full)) or tostring(name or "?")
  local parts = {}
  local class = type(mage) == "table" and ClassLabel(mage.class)
  if class then parts[#parts + 1] = class end
  local level = type(mage) == "table" and tonumber(mage.level)
  if level then parts[#parts + 1] = tostring(level) end
  if #parts > 0 then who = who .. " (" .. table.concat(parts, " ") .. ")" end
  return who
end

local function EnsurePopup()
  if type(StaticPopupDialogs) ~= "table" then return false end
  if StaticPopupDialogs[POPUP] then return true end
  StaticPopupDialogs[POPUP] = {
    text = "%s wants to teleport to you. Let them?",
    button1 = ACCEPT or "Accept",
    button2 = DECLINE or "Decline",
    OnAccept = function(_, data)
      if type(data) == "table" and data.answer then data.answer(true) end
    end,
    -- Decline, Escape, or another popup taking its place: "busy", which counts only half
    -- against this host on the mage's side. On a timeout the library has already told the
    -- mage "busy" itself (it waits 20 seconds for an answer), so nothing more is sent.
    OnCancel = function(_, data, reason)
      if reason == "timeout" then return end
      if type(data) == "table" and data.answer then data.answer(false, "busy") end
    end,
    timeout = 20,
    whileDead = true,
    hideOnEscape = true,
    multiple = true, -- one card per mage: two asking at once each get their own answer
    preferredIndex = 3,
  }
  return true
end

-- lib:SetInviteCheck callback: shows the popup and answers later from it.
local function ConfirmVisitor(name, mage, answer)
  if not EnsurePopup() or type(StaticPopup_Show) ~= "function" then return false, "busy" end
  local ok, dialog = pcall(StaticPopup_Show, POPUP, VisitorLabel(name, mage), nil, { answer = answer })
  if not ok or not dialog then return false, "busy" end
  -- Nothing returned: the popup calls answer().
end

local function ApplyInviteCheck(on)
  local ok, err = pcall(lib.SetInviteCheck, lib, NS.Network, on and ConfirmVisitor or nil)
  if not ok then NS.Print("SetInviteCheck failed: " .. tostring(err)) end
end

-- Setup -----------------------------------------------------------------------------------

-- Tells the library whether to list the player (lib:SetOpen). Per the library's rules
-- (AGENTS.md) it is called only from the share setting (NS.Network.SetShare) and once at
-- login with the saved value, never from the other settings.
local function ApplyShare(on)
  if not libOk or not lib then return end
  local ok, err = pcall(lib.SetOpen, lib, on and true or false)
  if not ok then NS.Print("SetOpen failed: " .. tostring(err)) end
end

--- Pushes the saved audience, spare chat slots and visitor popup to the library. The UI
--- calls it after changing one of them. Location sharing is not touched here: the share
--- toggle uses NS.Network.SetShare.
function NS.Network.ApplySettings()
  if not libOk or not lib then return end
  local db = NS.db or NS.DEFAULTS

  local okAudience, errAudience = pcall(lib.SetAudience, lib, db.friendsOnly and "friends" or "all")
  if not okAudience then NS.Print("SetAudience failed: " .. tostring(errAudience)) end

  local okSlots, errSlots = pcall(lib.SetSpareSlots, lib, tonumber(db.spareSlots) or 0)
  if not okSlots then NS.Print("SetSpareSlots failed: " .. tostring(errSlots)) end

  ApplyInviteCheck(db.confirmVisitors and true or false)
  NS.Events:Fire("NETWORK_STATUS")
end

--- Wires callbacks and applies the saved settings. Safe to call once at login.
function NS.Network.Init()
  if not LoadLib() then return end

  lib.RegisterCallback(NS.Network, "HostsChanged", function()
    local ok, hosts = pcall(lib.GetHosts, lib)
    hosts = (ok and type(hosts) == "table") and hosts or {}
    online = #hosts -- set first: the rebuild's DESTINATIONS_CHANGED refreshes the status bar
    if NS.Model and NS.Model.SetNetworkHosts then
      NS.Model.SetNetworkHosts(hosts)
    end
  end)

  lib.RegisterCallback(NS.Network, "ListingChanged", function()
    NS.Events:Fire("NETWORK_STATUS")
  end)

  lib.RegisterCallback(NS.Network, "ConnectionChanged", function()
    NS.Events:Fire("NETWORK_STATUS")
  end)

  -- Host side: a mage is on the way, stopped, or got here. The UI shows a toast from
  -- VISITOR(kind, name, mage); chat lines only in debug. `mage` is the library's plain-text
  -- table (full, zone, level, class) or nil.
  lib.RegisterCallback(NS.Network, "Coming", function(_, name, mage)
    NS.Debug(tostring(name) .. " is on the way from " .. tostring((mage and mage.zone) or "?"))
    NS.Events:Fire("VISITOR", "coming", name, mage)
  end)

  lib.RegisterCallback(NS.Network, "Cancelled", function(_, name)
    NS.Debug(tostring(name) .. "'s trip was cancelled")
    NS.Events:Fire("VISITOR", "cancelled", name, nil)
  end)

  lib.RegisterCallback(NS.Network, "Arrived", function(_, name)
    NS.Debug(tostring(name) .. " arrived")
    NS.Events:Fire("VISITOR", "arrived", name, nil)
  end)

  -- Mage side: the host's add-on answered a Passage request. Recorded on the host
  -- (host.answer / host.answerAt) and fed to the trip, which fires TRIP_CHANGED.
  lib.RegisterCallback(NS.Network, "Answered", function(_, name, yes, detail)
    local answer = yes and "yes" or (ANSWERS[detail] and detail or "no")
    local leader = yes and NS.Platform.ReadString(detail) or nil
    NS.Debug(tostring(name) .. " answered " .. answer .. (leader and (", invite from " .. leader) or ""))
    if NS.Model and NS.Model.SetAnswer then NS.Model.SetAnswer(name, answer) end
    if NS.Trip and NS.Trip.OnAnswered then
      NS.Trip.OnAnswered(name, yes and true or false, yes and leader or answer)
    else
      NS.Events:Fire("TRIP_CHANGED", name, nil, answer)
    end
  end)

  lib.RegisterCallback(NS.Network, "NewerProtocol", function()
    if warnedProtocol then return end
    warnedProtocol = true
    NS.Print("a newer protocol is in use on the shared network; consider updating")
  end)

  ApplyShare((NS.db or NS.DEFAULTS).shareLocation)
  NS.Network.ApplySettings()

  -- Hold the channel for the whole session from login. Other add-ons embedding the same
  -- library (Magetunnel does) call Release when their window closes; with no hold left and
  -- sharing off, the library would try LeaveChannelByName, which Forever blocks
  -- (ADDON_ACTION_BLOCKED). An ownerless Refresh is the library's documented session hold.
  pcall(lib.Refresh, lib, false)
end

--- The share setting: turns location sharing on or off, saves db.shareLocation and tells
--- the library (lib:SetOpen). The settings toggle and /inn share call this.
function NS.Network.SetShare(on)
  on = on and true or false
  if NS.db then NS.db.shareLocation = on end
  ApplyShare(on)
  NS.Events:Fire("NETWORK_STATUS")
end

--- Old name of NS.Network.SetShare, kept for existing callers.
NS.Network.SetOpen = NS.Network.SetShare

--- Call on window show: joins the channel if needed and asks who's listed. No owner is
--- passed on purpose: an owned Refresh lets the library leave the channel when idle, and
--- LeaveChannelByName is a protected call on WoW Forever (ADDON_ACTION_BLOCKED from the
--- library's timer). Holding the channel for the session also keeps presence live.
function NS.Network.Refresh()
  if not libOk or not lib then return end
  pcall(lib.Refresh, lib, false)
end

--- Intentionally a no-op: see Refresh.
function NS.Network.Release()
end

--- { listed, listedWhy, connected, connectedWhy, hosts (every host shown, scans included),
--- online (hosts on the shared network list), sharing (db.shareLocation) }
function NS.Network.Status()
  local db = NS.db or NS.DEFAULTS
  local hosts = (NS.Model and NS.Model.CountHosts and NS.Model.CountHosts()) or 0
  if not libOk or not lib then
    return {
      listed = false, listedWhy = "nolib", connected = false, connectedWhy = "nolib",
      hosts = hosts, online = 0, sharing = db.shareLocation and true or false,
    }
  end

  local listed, listedWhy = false, "error"
  local okListed, l1, l2 = pcall(lib.ListingStatus, lib)
  if okListed then listed, listedWhy = l1, l2 end

  local connected, connectedWhy = false, "error"
  local okConnected, c1, c2 = pcall(lib.IsConnected, lib)
  if okConnected then connected, connectedWhy = c1, c2 end

  return {
    listed = listed, listedWhy = listedWhy,
    connected = connected, connectedWhy = connectedWhy,
    hosts = hosts,
    online = online,
    sharing = db.shareLocation and true or false,
  }
end

--- Asks `name` for passage (lib:Ask) and, when the ask went out, starts the trip in state
--- "requested" (NS.Trip.Start, source "passage"). The answer arrives through Answered:
--- host.answer, then TRIP_CHANGED. Returns ok, why (why from the library: "notlisted",
--- "asking", "notmage"; or "nolib", "error").
function NS.Network.Ask(name)
  if not libOk or not lib then
    NS.Print("the shared network is unavailable")
    return false, "nolib"
  end
  local ok, result, why = pcall(lib.Ask, lib, name)
  if not ok then
    NS.Print("Ask failed: " .. tostring(result))
    return false, "error"
  end
  if result and NS.Trip and NS.Trip.Start then NS.Trip.Start(name, "passage") end
  return result, why
end

--- Passthrough to lib:Cancel(name): withdraws an ask or a said-yes trip. True when the
--- library had one.
function NS.Network.Cancel(name)
  if not libOk or not lib then return false end
  local ok, result = pcall(lib.Cancel, lib, name)
  return ok and result and true or false
end

--- Passthrough to lib:Arrived(name): tells the host the player got there. True when the
--- library had a said-yes trip to that host.
function NS.Network.Arrived(name)
  if not libOk or not lib then return false end
  local ok, result = pcall(lib.Arrived, lib, name)
  return ok and result and true or false
end
