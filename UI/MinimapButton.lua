local ADDON, NS = ...

-- Minimap button: a LibDataBroker launcher shown by LibDBIcon (both vendored in Libs/).
-- Left-click opens or closes the window, right-click switches between the compact and the
-- full window, the tooltip shows the network status. State lives in db.minimap (hide,
-- minimapPos, lock). Every library call is guarded: without LibDBIcon the addon still
-- loads, the button is simply absent.

NS.MinimapButton = NS.MinimapButton or {}
local M = NS.MinimapButton

local NAME = "Innlight"
-- Interim icon (a designed one comes later): the scroll's own item icon, else the
-- innkeeper tracking texture, which is proven on this client (UI/Widgets.lua W.INNKEEPER).
local FALLBACK_ICON = "Interface\\Minimap\\Tracking\\Innkeeper"
local GREY = 0.62

local ldbObject, dbIcon, tooltipRef

local function DB()
  local db = NS.db or NS.DEFAULTS
  if type(db.minimap) ~= "table" then db.minimap = { hide = false } end
  return db.minimap
end

local function Lib(name)
  if not LibStub then return nil end
  local ok, lib = pcall(LibStub, name, true)
  return ok and lib or nil
end

local function Icon()
  if NS.Widgets and NS.Widgets.MINIMAP_ICON then return NS.Widgets.MINIMAP_ICON end
  if C_Item and C_Item.GetItemIconByID then
    local ok, icon = pcall(C_Item.GetItemIconByID, NS.SCROLL_ITEM or 213548)
    if ok and icon then return icon end
  end
  return FALLBACK_ICON
end

-- "Connected · 3 Liminal Network players online", "Connecting...", "Not connected (...)".
local function StatusLine()
  local ok, status = false, nil
  if NS.Network and NS.Network.Status then ok, status = pcall(NS.Network.Status) end
  if not ok or type(status) ~= "table" then return "Not connected" end
  if status.connected then
    local n = tonumber(status.online) or 0
    return "Connected · " .. n .. (n == 1 and " Liminal Network player online" or " Liminal Network players online")
  elseif status.connectedWhy == nil or status.connectedWhy == "joining" then
    return "Connecting..."
  end
  return "Not connected (" .. tostring(status.connectedWhy) .. ")"
end

local function FillTooltip(tooltip)
  if not tooltip or not tooltip.AddLine then return end
  tooltipRef = tooltip
  tooltip:AddLine(NAME, 1, 1, 1)
  tooltip:AddLine(StatusLine(), 1, 0.82, 0)
  tooltip:AddLine("Left-click: open", GREY, GREY, GREY)
  tooltip:AddLine("Right-click: compact / full", GREY, GREY, GREY)
end

-- Rebuilds the tooltip while it is shown over our button (NETWORK_STATUS).
local function RefreshTooltip()
  local tooltip = tooltipRef
  if not tooltip or not dbIcon then return end
  local okB, button = pcall(dbIcon.GetMinimapButton, dbIcon, NAME)
  if not okB or not button then return end
  local okS, shown = pcall(tooltip.IsShown, tooltip)
  local okO, owner = pcall(tooltip.GetOwner, tooltip)
  if not (okS and shown and okO and owner == button) then return end
  pcall(function()
    tooltip:ClearLines()
    FillTooltip(tooltip)
    tooltip:Show()
  end)
end

local function OnClick(_, mouseButton)
  if mouseButton == "RightButton" then
    local on = not (NS.db and NS.db.compact)
    if NS.Window and NS.Window.SetCompact then
      NS.Window.SetCompact(on) -- saves db.compact; re-lays the window out if it exists
      if NS.Window.IsShown and not NS.Window.IsShown() and NS.Window.Show then NS.Window.Show() end
    end
  elseif NS.Window and NS.Window.Toggle then
    NS.Window.Toggle()
  end
end

local function Create()
  if dbIcon then return true end
  local ldb, icon = Lib("LibDataBroker-1.1"), Lib("LibDBIcon-1.0")
  if not ldb or not icon then return false end
  local okO, obj = pcall(ldb.NewDataObject, ldb, NAME, {
    type = "launcher",
    label = NAME,
    icon = Icon(),
    OnClick = function(...)
      local ok, err = pcall(OnClick, ...)
      if not ok then NS.Print("minimap button: " .. tostring(err)) end
    end,
    OnTooltipShow = function(tooltip) pcall(FillTooltip, tooltip) end,
  })
  if not okO or not obj then return false end
  local okR, err = pcall(icon.Register, icon, NAME, obj, DB())
  if not okR then
    NS.Print("minimap button failed: " .. tostring(err))
    return false
  end
  ldbObject, dbIcon = obj, icon
  NS.Events:Register("NETWORK_STATUS", "MinimapButton", RefreshTooltip)
  return true
end

function M.IsShown()
  return not DB().hide
end

--- Shows or hides the button now and saves the choice (db.minimap.hide).
function M.SetShown(on)
  DB().hide = not on
  if not dbIcon then Create() end
  if dbIcon then
    pcall(on and dbIcon.Show or dbIcon.Hide, dbIcon, NAME)
  end
end

function M.Toggle()
  local on = not M.IsShown()
  M.SetShown(on)
  if not dbIcon then
    NS.Print("minimap button is not available (LibDBIcon missing)")
  else
    NS.Print(on and "minimap button shown" or "minimap button hidden")
  end
end

-- Built at login: the saved variables are loaded by then (Core/Init.lua, ADDON_LOADED).
local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function()
  local ok, err = pcall(Create)
  if not ok then NS.Print("minimap button failed: " .. tostring(err)) end
  -- The item icon can come back nil before the item is cached; retry it once later.
  if ldbObject and ldbObject.icon == FALLBACK_ICON and C_Timer and C_Timer.After then
    C_Timer.After(5, function()
      local icon = Icon()
      if icon ~= FALLBACK_ICON then pcall(function() ldbObject.icon = icon end) end
    end)
  end
end)
