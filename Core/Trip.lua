local ADDON, NS = ...

-- Trip helpers (spec 4.6): can the player read the Scroll of Liminal Passage on a party
-- member right now, and the macro a secure button runs to do it. Nothing here uses the
-- scroll: it is only ever read from a secure button the player clicks.
NS.Trip = NS.Trip or {}

local EXPLAIN = {
  notmage = "Only a mage can use the scroll",
  noscroll = "You have no Scroll of Liminal Passage",
  notresting = "You must be resting at an inn or city",
  notinparty = "Invite them to your party first",
  combat = "Not in combat",
}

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

--- ok, why: whether the player can use the scroll on `fullName` now. why is one of
--- "notmage" | "noscroll" | "notresting" | "notinparty" | "combat".
function NS.Trip.CanTeleportTo(fullName)
  if not NS.Platform.IsMage() then return false, "notmage" end
  if NS.Platform.ScrollCount() < 1 then return false, "noscroll" end
  if not Resting() then return false, "notresting" end
  if not NS.Platform.PartyUnitFor(fullName) then return false, "notinparty" end
  if InCombat() then return false, "combat" end
  return true
end

--- Macro text for a secure button that reads the scroll on `fullName`'s party (or raid)
--- unit, e.g. "/use [@party1,exists,nocombat] item:213548", or nil when they are not in
--- the group. Only a unit token and the item id go in: a name another player sent never
--- reaches a macro. Set it out of combat (PreClick or before showing the button).
function NS.Trip.MacroFor(fullName)
  local unit = NS.Platform.PartyUnitFor(fullName)
  if not unit or not (unit:match("^party%d$") or unit:match("^raid%d%d?$")) then return nil end
  return "/use [@" .. unit .. ",exists,nocombat] item:" .. NS.SCROLL_ITEM
end

--- Short English sentence for a CanTeleportTo `why`, for tooltips; nil for anything else.
function NS.Trip.Explain(why)
  return EXPLAIN[why]
end

--- Tells the host the player got there (lib:Arrived via NS.Network). Not called yet:
--- for the arrival step of the trip flow. True when the library knew the trip.
function NS.Trip.Arrived(name)
  if not NS.Network or not NS.Network.Arrived then return false end
  return NS.Network.Arrived(name)
end
