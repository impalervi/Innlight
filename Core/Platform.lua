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

--- True when /who can be sent and read on this client.
function NS.Platform.HasWho()
  return C_FriendList ~= nil and C_FriendList.SendWho ~= nil
    and C_FriendList.GetNumWhoResults ~= nil and C_FriendList.GetWhoInfo ~= nil
end

--- Sends a /who (proven Forever shim, see CogwheelRecruiter/Forever/Platform.lua): results
--- are forced to the Who list (WHO_LIST_UPDATE) instead of chat. SendWho is protected and
--- hardware-event gated on Forever, so this must run inside an OnClick/OnEnterPressed, and
--- the clicked button must not be disabled before it. Returns ok, err.
function NS.Platform.SendWho(query)
  if not NS.Platform.HasWho() then return false, "noapi" end
  if C_FriendList.SetWhoToUi then pcall(C_FriendList.SetWhoToUi, true) end
  return pcall(C_FriendList.SendWho, query)
end

--- Puts SetWhoToUi back to Blizzard's own rule: the Who list (LFGWhoListFrame, the group
--- finder's list on Forever) turns it on while shown and off while hidden.
function NS.Platform.RestoreWhoUI()
  if not C_FriendList or not C_FriendList.SetWhoToUi then return end
  local list = LFGWhoListFrame
  local shown = false
  if list and list.IsVisible then
    local ok, visible = pcall(list.IsVisible, list)
    shown = ok and visible and true or false
  end
  pcall(C_FriendList.SetWhoToUi, shown)
end
