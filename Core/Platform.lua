local ADDON, NS = ...

NS.Platform = NS.Platform or {}

--- True on WoW Forever (codename Camelot). Guarded: WOW_PROJECT_ID/WOW_PROJECT_CAMELOT
--- are expected globals but are checked defensively anyway.
function NS.Platform.IsForever()
  if type(WOW_PROJECT_ID) ~= "number" then return false end
  if WOW_PROJECT_CAMELOT == nil then return false end
  return WOW_PROJECT_ID == WOW_PROJECT_CAMELOT
end

--- First word of a "First Surname" style name, or the input unchanged if it isn't a string.
function NS.Platform.ShortName(full)
  if type(full) ~= "string" then return full end
  return full:match("^(%S+)") or full
end

local GREY = { r = 0.6, g = 0.6, b = 0.6 }

--- Class colour for `classFile` (e.g. "MAGE"), preferring the modern API and falling
--- back to the classic global table, then to grey.
function NS.Platform.ClassColor(classFile)
  if not classFile then return GREY end

  if C_ClassColor and C_ClassColor.GetClassColor then
    local ok, color = pcall(C_ClassColor.GetClassColor, classFile)
    if ok and color then return color end
  end

  if RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile] then
    return RAID_CLASS_COLORS[classFile]
  end

  return GREY
end

--- True when `value` is a secret value (Midnight-era restriction). Always false on a
--- client without issecretvalue().
function NS.Platform.IsSecret(value)
  if type(issecretvalue) ~= "function" then return false end
  local ok, secret = pcall(issecretvalue, value)
  return ok and secret and true or false
end

--- `value` when it is a readable non-empty string, else nil.
function NS.Platform.ReadString(value)
  if NS.Platform.IsSecret(value) then return nil end
  if type(value) ~= "string" or value == "" then return nil end
  return value
end

--- `value` as a number when it is readable, else nil.
function NS.Platform.ReadNumber(value)
  if NS.Platform.IsSecret(value) then return nil end
  return tonumber(value)
end

local SURNAME_SEPARATOR = (Constants and Constants.CharacterNameSeparatorConsts
  and Constants.CharacterNameSeparatorConsts.CHARACTERNAME_SURNAME_SEPARATOR) or " "

--- The player's own name as /who writes it: "First Surname" on Forever (UnitName returns
--- the surname second), plain "First" elsewhere. Also returns the first name alone.
function NS.Platform.PlayerFullName()
  if type(UnitName) ~= "function" then return nil end
  local ok, first, surname = pcall(UnitName, "player")
  if not ok or type(first) ~= "string" or NS.Platform.IsSecret(first) then return nil end
  if type(surname) == "string" and surname ~= "" and not NS.Platform.IsSecret(surname) then
    return first .. SURNAME_SEPARATOR .. surname, first
  end
  return first, first
end

-- Units and names ----------------------------------------------------------------------

-- Lowercase name with Forever's link form ("First-Surname") folded to "First Surname".
local function FoldName(name)
  if type(name) ~= "string" or name == "" or NS.Platform.IsSecret(name) then return nil end
  return strtrim((name:gsub("%-", " "))):lower()
end

--- "First Surname" for `unit` (Forever's UnitName returns the surname second), else the
--- name GetUnitName gives, else the first name alone. nil when the unit has no readable name.
function NS.Platform.UnitFullName(unit)
  if type(unit) ~= "string" then return nil end
  local first, surname
  if type(UnitName) == "function" then
    local ok, a, b = pcall(UnitName, unit)
    if ok then
      first = NS.Platform.ReadString(a)
      surname = NS.Platform.ReadString(b)
    end
  end
  if first and surname then return first .. SURNAME_SEPARATOR .. surname end
  if type(GetUnitName) == "function" then
    local ok, name = pcall(GetUnitName, unit, false)
    name = ok and NS.Platform.ReadString(name)
    if name then return name end
  end
  return first
end

-- The group's unit tokens other than the player: raid1..raid40 in a raid, else party1..4.
local function GroupUnits()
  local units = {}
  local inRaid = type(IsInRaid) == "function" and IsInRaid()
  if inRaid then
    local n = (type(GetNumGroupMembers) == "function" and GetNumGroupMembers()) or 40
    for i = 1, math.min(tonumber(n) or 40, 40) do units[#units + 1] = "raid" .. i end
  else
    for i = 1, 4 do units[#units + 1] = "party" .. i end
  end
  return units
end

local function IsPlayerUnit(unit)
  if type(UnitIsUnit) ~= "function" then return false end
  local ok, same = pcall(UnitIsUnit, unit, "player")
  return ok and same and true or false
end

local function FirstWord(key)
  return key and key:match("^(%S+)") or nil
end

local function HasSurname(key)
  return key ~= nil and key:find(" ", 1, true) ~= nil
end

--- True when `a` and `b` name the same player: case-insensitive, "First-Surname" link form
--- accepted. When both names carry a surname the full names must match; only when one side
--- lacks a surname (some sources give the first name alone) does the first name decide.
--- `strict` (the summon check): a first-name-only match also needs that first name to be
--- unambiguous in the group (no other member shares it).
function NS.Platform.SameName(a, b, strict)
  local ka, kb = FoldName(a), FoldName(b)
  if not ka or not kb then return false end
  if ka == kb then return true end
  if HasSurname(ka) and HasSurname(kb) then return false end
  local first = FirstWord(ka)
  if first ~= FirstWord(kb) then return false end
  if not strict then return true end
  local seen = 0
  for _, member in ipairs(NS.Platform.GroupMembers()) do
    if FirstWord(FoldName(member.name)) == first then seen = seen + 1 end
  end
  return seen <= 1
end

--- True when the player is in a party or raid.
function NS.Platform.InGroup()
  if type(IsInGroup) == "function" then
    local ok, grouped = pcall(IsInGroup)
    if ok then return grouped and true or false end
  end
  if type(GetNumGroupMembers) == "function" then
    local ok, n = pcall(GetNumGroupMembers)
    return ok and (tonumber(n) or 0) > 0 or false
  end
  return false
end

--- The group's members other than the player, as a list of { unit, name } ("First
--- Surname" where the client gives it).
function NS.Platform.GroupMembers()
  local list = {}
  for _, unit in ipairs(GroupUnits()) do
    local exists = type(UnitExists) ~= "function" or UnitExists(unit)
    if exists and not IsPlayerUnit(unit) then
      local name = NS.Platform.UnitFullName(unit)
      if name then list[#list + 1] = { unit = unit, name = name } end
    end
  end
  return list
end

--- The party/raid unit ("party1".."party4", "raid1".."raid40") whose name matches
--- `fullName` (NS.Platform.SameName: case-insensitive, "First-Surname" accepted, a missing
--- surname on either side matches the first name), else nil. An exact full-name match wins
--- over a first-name match.
function NS.Platform.PartyUnitFor(fullName)
  if not FoldName(fullName) then return nil end
  local wanted = FoldName(fullName)
  local loose = nil
  for _, member in ipairs(NS.Platform.GroupMembers()) do
    local key = FoldName(member.name)
    if key == wanted then return member.unit end
    if not loose and NS.Platform.SameName(member.name, fullName) then loose = member.unit end
  end
  return loose
end

--- True when the player is a mage (the only class that can read the scroll).
function NS.Platform.IsMage()
  if type(UnitClassBase) == "function" then
    local ok, file = pcall(UnitClassBase, "player")
    if ok and type(file) == "string" then return file == "MAGE" end
  end
  if type(UnitClass) == "function" then
    local ok, _, file = pcall(UnitClass, "player")
    if ok and type(file) == "string" then return file == "MAGE" end
  end
  return false
end

-- Cached once known: a character never changes faction mid-session. Not cached while the
-- client still answers nil (very early in the load), so a later call can still learn it.
local playerFaction = nil

--- The player's faction, "Alliance" or "Horde", or nil while the client does not say
--- (too early in the load, or a neutral character).
function NS.Platform.Faction()
  if playerFaction then return playerFaction end
  if type(UnitFactionGroup) ~= "function" then return nil end
  local ok, group = pcall(UnitFactionGroup, "player")
  group = ok and NS.Platform.ReadString(group) or nil
  if group == "Alliance" or group == "Horde" then playerFaction = group end
  return playerFaction
end

--- How many Scrolls of Liminal Passage the player carries (0 when unknown).
function NS.Platform.ScrollCount()
  if not C_Item or type(C_Item.GetItemCount) ~= "function" then return 0 end
  local ok, count = pcall(C_Item.GetItemCount, NS.SCROLL_ITEM)
  return ok and NS.Platform.ReadNumber(count) or 0
end

--- True when /who can be sent and read on this client.
function NS.Platform.HasWho()
  return C_FriendList ~= nil and C_FriendList.SendWho ~= nil
    and C_FriendList.GetNumWhoResults ~= nil and C_FriendList.GetWhoInfo ~= nil
end

--- Sends a /who. On Forever the result list only reaches WHO_LIST_UPDATE when the Who UI
--- flag is on, so it is forced before the send and restored afterwards; results
--- are forced to the Who list (WHO_LIST_UPDATE) instead of chat. SendWho is protected and
--- hardware-event gated on Forever, so this must run inside an OnClick/OnEnterPressed, and
--- the clicked button must not be disabled before it. Returns ok, err.
function NS.Platform.SendWho(query)
  if not NS.Platform.HasWho() then return false, "noapi" end
  if C_FriendList.SetWhoToUi then pcall(C_FriendList.SetWhoToUi, true) end
  return pcall(C_FriendList.SendWho, query)
end

--- Puts SetWhoToUi back to Blizzard's own rule: a visible Who list (LFGWhoListFrame, the
--- group finder's list on Forever, or the Friends frame's WhoFrame) means the player wants
--- /who results in the UI; with neither visible they go back to chat.
function NS.Platform.RestoreWhoUI()
  if not C_FriendList or not C_FriendList.SetWhoToUi then return end
  local shown = false
  for _, list in ipairs({ LFGWhoListFrame, WhoFrame }) do
    if type(list) == "table" and type(list.IsVisible) == "function" then
      local ok, visible = pcall(list.IsVisible, list)
      if ok and visible then shown = true end
    end
  end
  pcall(C_FriendList.SetWhoToUi, shown)
end
