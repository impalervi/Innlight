local ADDON, NS = ...

-- Thin wrapper around LibSharedScrollsNetwork-3.0 (spec 4.5). Never touches the library's
-- internal fields, never joins its channel or sends on its prefix directly.
NS.Network = NS.Network or {}

local lib = nil
local libOk = false
local warnedMissing = false
local warnedProtocol = false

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
      NS.Print("LibSharedScrollsNetwork-3.0 is missing; listing and hosts are disabled")
      warnedMissing = true
    end
    return false
  end

  lib = result
  libOk = true
  return true
end

--- Wires callbacks and applies the saved listing settings. Safe to call once at login.
function NS.Network.Init()
  if not LoadLib() then return end
  local db = NS.db or NS.DEFAULTS

  lib.RegisterCallback(NS.Network, "HostsChanged", function()
    local ok, hosts = pcall(lib.GetHosts, lib)
    if ok and NS.Model and NS.Model.SetNetworkHosts then
      NS.Model.SetNetworkHosts(hosts or {})
    end
  end)

  lib.RegisterCallback(NS.Network, "ListingChanged", function()
    NS.Events:Fire("NETWORK_STATUS")
  end)

  lib.RegisterCallback(NS.Network, "ConnectionChanged", function()
    NS.Events:Fire("NETWORK_STATUS")
  end)

  lib.RegisterCallback(NS.Network, "Coming", function(_, name, mage)
    local zone = (mage and mage.zone) or "?"
    NS.Print(tostring(name) .. " is on the way from " .. tostring(zone))
  end)

  lib.RegisterCallback(NS.Network, "Cancelled", function(_, name)
    NS.Print(tostring(name) .. "'s trip was cancelled")
  end)

  lib.RegisterCallback(NS.Network, "Arrived", function(_, name)
    NS.Print(tostring(name) .. " arrived")
  end)

  lib.RegisterCallback(NS.Network, "Answered", function(_, name, yes, detail)
    if yes then
      local via = detail and (", invited by " .. tostring(detail)) or ""
      NS.Print(tostring(name) .. " said yes" .. via)
    else
      NS.Print(tostring(name) .. " said no (" .. tostring(detail) .. ")")
    end
  end)

  lib.RegisterCallback(NS.Network, "NewerProtocol", function()
    if warnedProtocol then return end
    warnedProtocol = true
    NS.Print("a newer protocol is in use on the shared network; consider updating")
  end)

  local okOpen, errOpen = pcall(lib.SetOpen, lib, db.listMe)
  if not okOpen then NS.Print("SetOpen failed: " .. tostring(errOpen)) end

  local okAudience = pcall(lib.SetAudience, lib, db.friendsOnly and "friends" or "all")
  if not okAudience then NS.Print("SetAudience failed") end

  local okSlots = pcall(lib.SetSpareSlots, lib, db.spareSlots or 0)
  if not okSlots then NS.Print("SetSpareSlots failed") end
end

--- Updates the listing switch, both in the saved variables and the library.
function NS.Network.SetOpen(on)
  if NS.db then NS.db.listMe = on end
  if not libOk or not lib then return end
  local ok, err = pcall(lib.SetOpen, lib, on)
  if not ok then NS.Print("SetOpen failed: " .. tostring(err)) end
end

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

--- {listed, listedWhy, connected, connectedWhy, hosts = n}
function NS.Network.Status()
  if not libOk or not lib then
    return { listed = false, listedWhy = "nolib", connected = false, connectedWhy = "nolib", hosts = 0 }
  end

  local listed, listedWhy = false, "error"
  local okListed, l1, l2 = pcall(lib.ListingStatus, lib)
  if okListed then listed, listedWhy = l1, l2 end

  local connected, connectedWhy = false, "error"
  local okConnected, c1, c2 = pcall(lib.IsConnected, lib)
  if okConnected then connected, connectedWhy = c1, c2 end

  local hosts = (NS.Model and NS.Model.CountHosts and NS.Model.CountHosts()) or 0

  return {
    listed = listed, listedWhy = listedWhy,
    connected = connected, connectedWhy = connectedWhy,
    hosts = hosts,
  }
end

--- Passthrough to lib:Ask(name). Prints the final yes/no via the Answered callback.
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
  return result, why
end
