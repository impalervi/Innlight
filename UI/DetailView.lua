local ADDON, NS = ...

-- Sidebar (bottom): the selected destination, its players and the Search button (a /who). A
-- fixed header (title, zone line), the players in their own scroll area (W.ScrollArea), then
-- the search section fixed at the bottom (a divider, the full-width Search button over a
-- one-line status). With a current search plan (a pick in the search box) the button walks
-- the plan one click at a time: "Search Goldshire (2 of 3)", then "Search again" from step 1;
-- a destination outside the plan is searched on its own ("Search Booty Bay": a town outside
-- the capitals by name, anything else as its whole zone). Each player row is 30 px: class
-- icon, class-coloured name, level and age under it, and right-aligned icon buttons: Passage
-- (network hosts only), Whisper, Invite, Teleport. Hovering a row shows the player: name,
-- class and level, the zone (and town) /who or the network placed them in, and how long ago.
-- A zone-wide destination is titled with the zone; one opened from the search with nobody
-- known there yet (`transient`) waits for its search. Compact mode adds a Back button to the
-- header and the zone's map preview (UI/MapPreview.lua) fixed under it, with no section
-- headings.
NS.DetailView = NS.DetailView or {}

local W = NS.Widgets

local ROW_H = 30
local MAX_ROWS = 20
local CLASS_ICON = 16
local ICON, ICON_GAP = 20, 3 -- row action icons
local ROW_PAD = 6            -- row edge to the class icon / to the last action icon
local TOP_PAD = { full = 10, compact = 8 }
local TITLE_H, ZONE_H = 18, 12
local PREVIEW_H = 150 + 6 -- NS.MapPreview's 300x150 box inside its InsetFrameTemplate
local SCAN_H, SECTION_GAP, INFO_H, BOTTOM_PAD = 28, 7, 12, 8
local SEARCH_NAME_MAX = 24 -- characters of the place on the Search button before it is laid out
local SEARCH_PAD = 24      -- px of the Search button kept clear of its label
-- Left/right offsets of the text, the rows (and the preview) and the scan button.
local SIDE = { text = 12, rows = 6, buttons = 8 }
-- The scan section, divider included, measured up from the panel's bottom edge.
local SCAN_BLOCK = BOTTOM_PAD + INFO_H + 3 + SCAN_H + SECTION_GAP + 1

local selectedDest = nil      -- a model destination, or a synthetic zone entry from a search
local compact = false
local quietSelect = false     -- set while we fire SELECT_DESTINATION(nil) ourselves

local DEFAULT_TIP = "I'll tip you on arrival!"

-- `s` cut to at most `n` bytes without splitting a UTF-8 character.
local function CutBytes(s, n)
  if #s <= n then return s end
  while n > 0 and (s:byte(n + 1) or 0) >= 0x80 and (s:byte(n + 1) or 0) < 0xC0 do n = n - 1 end
  return s:sub(1, n)
end

--- Expands the whisper template for `host` travelling to `dest` (spec 4.1). One pass over
--- every {word}: name, town, zone and tip in any case ({name}, {Name}, {NAME}); an unknown
--- {word} stays as typed. {tip} is the tip text, trimmed (empty: no tip). Values
--- go in through a replacement function, so nothing in them is read as a pattern. (The old
--- chain passed gsub's match count as its fourth argument,
--- the replacement limit: 0, so nothing was ever replaced.) A blank template falls back to
--- the default, line breaks become spaces, the result is capped at 255 bytes. `template`
--- overrides the saved one (the Settings preview passes the text being typed).
function NS.FormatWhisper(host, dest, template)
  local db = NS.db or NS.DEFAULTS
  local tip = db.tipText
  if type(tip) ~= "string" then tip = (NS.DEFAULTS and NS.DEFAULTS.tipText) or DEFAULT_TIP end
  tip = strtrim(tip)

  -- The first name only: no surname, no "-Realm" / "-Surname" link suffix.
  local name = host and NS.Platform.ShortName(host.name or host.full)
  name = type(name) == "string" and (name:gsub("%-.*$", "")) or ""
  if name == "" then name = "there" end
  local values = {
    name = name,
    town = tostring((dest and (dest.town or dest.zone)) or "town"),
    zone = tostring((dest and dest.zone) or "zone"),
    tip = tip,
  }

  -- A "|" starts an escape sequence in chat: doubled, it stays a plain pipe and cannot break
  -- the message (in the template text and in every value put into it).
  for key, value in pairs(values) do values[key] = (tostring(value):gsub("|", "||")) end

  local text = template
  if type(text) ~= "string" then text = db.whisper end
  if type(text) ~= "string" or strtrim(text) == "" then text = NS.DEFAULTS.whisper end
  text = text:gsub("|", "||")
  text = text:gsub("{(%a+)}", function(key) return values[key:lower()] end)
  text = text:gsub("%c+", " ") -- line breaks (and any control character) become spaces
  text = strtrim((text:gsub("  +", " ")))
  text = CutBytes(text, 255)
  -- The cut may split a doubled pipe: an odd run of pipes at the end loses one.
  local pipes = #(text:match("|*$"))
  if pipes % 2 == 1 then text = text:sub(1, -2) end
  return text
end

local function Mages(n)
  return n == 1 and "1 player" or (tostring(n) .. " players")
end

local function Capitalized(s)
  return (s:gsub("^%l", string.upper))
end

local function Minutes(t)
  if not t then return nil end
  return math.floor(math.max(0, time() - t) / 60)
end

local function ListedFor(since)
  local m = Minutes(since)
  if not m then return nil end
  if m < 1 then return "just listed" end
  if m < 60 then return "listed " .. m .. "m" end
  return "listed " .. math.floor(m / 60) .. "h"
end

local function ScannedAgo(at)
  local m = Minutes(at)
  if not m then return nil end
  if m < 1 then return "scanned just now" end
  if m < 60 then return "scanned " .. m .. "m ago" end
  return "scanned " .. math.floor(m / 60) .. "h ago"
end

-- "listed 5m ago" / "scanned just now" for the player tooltip.
local function Ago(verb, at)
  local m = Minutes(at)
  if not m then return nil end
  if m < 1 then return verb .. " just now" end
  if m < 60 then return verb .. " " .. m .. "m ago" end
  return verb .. " " .. math.floor(m / 60) .. "h ago"
end

-- The class's name in the client's language ("Mage"), else the class file capitalized.
local function ClassName(classFile)
  if type(classFile) ~= "string" or classFile == "" then return nil end
  local names = (type(LOCALIZED_CLASS_NAMES_MALE) == "table" and LOCALIZED_CLASS_NAMES_MALE)
    or (type(LOCALIZED_CLASS_NAMES_FEMALE) == "table" and LOCALIZED_CLASS_NAMES_FEMALE) or {}
  local name = names[classFile]
  if type(name) == "string" and name ~= "" then return name end
  return (classFile:lower():gsub("^%l", string.upper))
end

local function SearchedAgo(at)
  local m = Minutes(at)
  if not m then return "Searched" end
  if m < 1 then return "Searched just now" end
  if m < 60 then return "Searched " .. m .. "m ago" end
  return "Searched " .. math.floor(m / 60) .. "h ago"
end

local function InCombat()
  return type(InCombatLockdown) == "function" and InCombatLockdown() and true or false
end

local function HostTarget(host)
  return host and (host.full or host.name) or nil
end

-- The name as typed after /w: Forever names are "First Surname", and the chat box splits
-- the target on the first space, so links and system messages write "First-Surname".
local function WhisperTarget(host)
  local name = HostTarget(host)
  if not name then return nil end
  if C_NameUtil and C_NameUtil.ReplaceSurnameSeparatorWithLinkSeparator then
    local ok, linked = pcall(C_NameUtil.ReplaceSurnameSeparatorWithLinkSeparator, name)
    if ok and type(linked) == "string" and linked ~= "" then return linked end
  end
  return (name:gsub(" ", "-", 1))
end

local function OpenChat(text)
  if type(ChatFrame_OpenChat) == "function" then
    return pcall(ChatFrame_OpenChat, text)
  end
  if type(ChatFrameUtil) == "table" and type(ChatFrameUtil.OpenChat) == "function" then
    return pcall(ChatFrameUtil.OpenChat, text)
  end
  return false
end

local function InviteToParty(target)
  if C_PartyInfo and type(C_PartyInfo.InviteUnit) == "function" and pcall(C_PartyInfo.InviteUnit, target) then
    return true
  end
  if type(InviteUnit) == "function" then
    return pcall(InviteUnit, target)
  end
  return false
end

-- Search helpers -------------------------------------------------------------------------

local function ScanStatus()
  if not NS.Scan or not NS.Scan.Status or not NS.Scan.Request then return nil end
  local ok, status = pcall(NS.Scan.Status)
  return ok and type(status) == "table" and status or nil
end

-- /who searches zones, not continents or the world (NS.Scan.Request refuses those).
local function Scannable(mapID)
  local mapType = NS.Maps and NS.Maps.MapType and NS.Maps.MapType(mapID)
  local T = Enum and Enum.UIMapType or {}
  return not (type(mapType) == "number" and mapType <= (T.Continent or 2))
end

-- scannedAt, count, timedOut (the server never answered) of the latest unexpired search of
-- a whole zone (`town` nil) or of one town in it (NS.Model.ScanInfo), or nil.
local function ScanInfo(mapID, town)
  if not mapID or not NS.Model or not NS.Model.ScanInfo then return nil end
  local ok, at, count, _, _, timedOut = pcall(NS.Model.ScanInfo, mapID, town)
  if ok then return at, count, timedOut == true end
  return nil
end

local NO_ANSWER = "No answer from the server · try again"

-- The zone a search of `dest` covers: the map's own name (what /who is sent), else its zone.
local function ZoneLabel(dest)
  if not dest then return "this zone" end
  if dest.mapID and C_Map and C_Map.GetMapInfo then
    local ok, info = pcall(C_Map.GetMapInfo, dest.mapID)
    local name = ok and type(info) == "table" and NS.Platform.ReadString(info.name) or nil
    if name and name ~= "" then return name end
  end
  return dest.zone or "this zone"
end

-- What a search of `dest` looks at, by name: the town for a town outside the capitals (a
-- /who of that town only), else the zone.
local function SearchLabel(dest)
  return W.SearchTown(dest) or ZoneLabel(dest)
end

-- True when the running /who (`status`) is plan step `step`'s.
local function IsSearchOfStep(status, step)
  if type(status) ~= "table" or type(step) ~= "table" then return false end
  local town = step.kind == "town" and step.townName or nil
  return status.zoneID == step.zoneID and W.StatusTown(status) == town
end

-- What the Search button sends for the selected destination `dest`:
--   plan mode (a current search plan, and `dest` is one of its steps or nothing is
--   selected): { plan, step (the next one; step 1 again once all are done; the selected
--   step itself when its last /who got no answer), index, total, again (all done),
--   name = the step's label };
--   destination mode (no plan, or `dest` is outside it): { dest, name = the town or zone }.
-- nil when there is nothing to search.
local function SearchTarget(dest)
  local plan = W.CurrentPlan()
  local own, ownIndex = nil, nil
  if plan and dest then own, ownIndex = W.PlanStepFor(plan, dest) end
  if plan and (not dest or own) then
    local step, index = W.PlanNext(plan)
    local target = { plan = plan, total = #plan.steps }
    if own and W.StepStatus(own).timedOut then
      -- The open step's last /who got no answer: the button tries that step again.
      target.step, target.index = own, ownIndex or 1
    elseif step then
      target.step, target.index = step, index
    else
      target.step, target.index, target.again = plan.steps[1], 1, true
    end
    target.name = tostring(target.step.label or target.step.townName or plan.zoneName or "?")
    return target
  end
  if dest and dest.mapID then return { dest = dest, name = SearchLabel(dest) } end
  return nil
end

-- The button's label for a target: "Search Goldshire", "Search Goldshire (2 of 3)" or
-- "Search again"; returns the name and the suffix kept whole when the name is cut.
local function TargetLabel(target)
  if target.again then return nil end
  local suffix = ""
  if target.plan and (target.total or 0) > 1 then
    suffix = " (" .. tostring(target.index) .. " of " .. tostring(target.total) .. ")"
  end
  return target.name, suffix
end

-- The line under the Search button, about the selected destination (else the plan's next
-- step): "Searched 2m ago · 0 players", "Not searched yet", " (50+, list capped)" when the
-- last /who of that place was capped, or "Searching <Other place>…" while another runs.
local function SearchLine(status, dest, target)
  local plan = target and target.plan or W.CurrentPlan()
  local step = plan and dest and W.PlanStepFor(plan, dest) or nil
  if not step and not dest and target then step = target.step end
  local at, count, capped, timedOut
  if step then
    local st = W.StepStatus(step)
    at, count, capped, timedOut = tonumber(st.searchedAt), tonumber(st.count), st.capped, st.timedOut == true
  elseif dest and dest.mapID then
    at, count, timedOut = ScanInfo(dest.mapID, W.SearchTown(dest))
    capped = W.IsSearchOf(status, dest) and status.capped
  end
  local line = "Not searched yet"
  if at then
    line = SearchedAgo(at) .. " · " .. Mages(count or 0) .. (capped and " (50+, list capped)" or "")
  end
  if timedOut and not (status and status.busy) then line = NO_ANSWER end
  if status and status.busy then
    local mine = (step and IsSearchOfStep(status, step)) or (not step and W.IsSearchOf(status, dest))
    if not mine then
      line = "Searching " .. tostring(W.StatusTown(status) or status.zoneName or "another zone") .. "…"
    end
  end
  return line
end

-- The Search button's state label ("Searching…", "Search again in 4s"; nil means the
-- target's own label), whether it can be clicked now, the line under it and the target.
local function SearchState(status, dest)
  local target = SearchTarget(dest)
  if not target then return "Search", false, "", nil end
  if not status then return "Search", false, "Searching is unavailable", target end
  if target.dest and not Scannable(target.dest.mapID) then
    return "Search", false, "Pick a zone or a town to search", target
  end
  local line = SearchLine(status, dest, target)
  if status.busy then return "Searching…", false, line, target end
  local cooldown = tonumber(status.cooldown) or 0
  if cooldown > 0 then return "Search again in " .. math.ceil(cooldown) .. "s", false, line, target end
  if target.again then return "Search again", true, line, target end
  return nil, true, line, target
end

local function LabelWidth(fs)
  if not fs then return 0 end
  if type(fs.GetUnboundedStringWidth) == "function" then
    local ok, w = pcall(fs.GetUnboundedStringWidth, fs)
    if ok and tonumber(w) then return w end
  end
  return fs:GetStringWidth() or 0
end

-- `name` cut to `n` bytes without splitting a UTF-8 character.
local function CutName(name, n)
  while n > 1 and (name:byte(n + 1) or 0) >= 0x80 and (name:byte(n + 1) or 0) < 0xC0 do n = n - 1 end
  return strtrim(name:sub(1, n))
end

-- Sets "Search <Place><suffix>" on `btn`, the place cut short with "…" when the label is
-- wider than the button (or longer than SEARCH_NAME_MAX characters before the button has a
-- width); the suffix (" (2 of 3)") is always kept whole.
local function SetSearchLabel(btn, name, suffix)
  suffix = suffix or ""
  btn:SetText("Search " .. name .. suffix)
  local fs = type(btn.GetFontString) == "function" and btn:GetFontString() or nil
  local room = (btn:GetWidth() or 0) - SEARCH_PAD
  if not fs or room <= 0 then
    if #name > SEARCH_NAME_MAX then btn:SetText("Search " .. CutName(name, SEARCH_NAME_MAX) .. "…" .. suffix) end
    return
  end
  local n = #name
  while n > 1 and LabelWidth(fs) > room do
    n = n - 1
    btn:SetText("Search " .. CutName(name, n) .. "…" .. suffix)
  end
end

-- Selection helpers ----------------------------------------------------------------------

-- The settlement's own coordinates, so a searched town gets its pin on the preview.
local function SettlementPos(zoneID, townName)
  local entry = W.TownEntry(zoneID, townName)
  if entry and tonumber(entry.x) and tonumber(entry.y) then return tonumber(entry.x), tonumber(entry.y) end
  return nil
end

-- The destination a zone/town search should open: the town itself, else the zone-level
-- destination (where /who results land), else the zone's busiest destination.
local function BestDestination(zoneID, townName)
  local zoneLevel, busiest
  for _, d in pairs(NS.Model.destinations) do
    if d.mapID == zoneID then
      if townName and d.level == "town" and d.town == townName then return d end
      if d.level == "zone" then zoneLevel = d end
      if not busiest or #(d.hosts or {}) > #(busiest.hosts or {}) then busiest = d end
    end
  end
  return zoneLevel or busiest
end

local function Synthetic(zoneID, zoneName, townName)
  local x, y = SettlementPos(zoneID, townName)
  local entry = townName and W.TownEntry(zoneID, townName)
  return {
    synthetic = true,
    town = townName or zoneName,
    townHint = townName,
    zone = zoneName or "?",
    mapID = zoneID,
    x = x, y = y,
    level = (x and y) and "town" or "zone",
    city = (entry and entry.city) and true or nil, -- a capital is searched as its whole zone
    hosts = {},
  }
end

-- Teleport -----------------------------------------------------------------------------------
-- NS.Trip (Core) says whether the trip can start and builds its macro. Every call is
-- guarded: without it the Teleport icons stay dimmed and say so.

--- can, explanation: whether a teleport to `full` can start now, and why not.
local function TeleportState(full)
  local trip = NS.Trip
  if type(trip) ~= "table" or type(trip.CanTeleportTo) ~= "function" then
    return false, "Teleporting is not available yet."
  end
  local ok, can, why = pcall(trip.CanTeleportTo, full)
  if not ok then return false, "Teleporting is unavailable right now." end
  local text
  if why ~= nil and type(trip.Explain) == "function" then
    local okText, explained = pcall(trip.Explain, why)
    -- The scroll is used, not read: Core's wording is adjusted here.
    if okText and type(explained) == "string" and explained ~= "" then
      text = (explained:gsub("[Rr]ead the scroll", "use the scroll"))
    end
  end
  return can and true or false, text
end

local function TeleportMacro(full)
  local trip = NS.Trip
  if not full or type(trip) ~= "table" or type(trip.MacroFor) ~= "function" then return "" end
  local ok, macro = pcall(trip.MacroFor, full)
  return (ok and type(macro) == "string") and macro or ""
end

local function TeleportTooltip(owner, host, can, text)
  if not GameTooltip or not host then return end
  GameTooltip:SetOwner(owner, "ANCHOR_TOP")
  GameTooltip:SetText("Teleport to " .. tostring(host.name or "?"), 1, 1, 1)
  if can then
    GameTooltip:AddLine(text or "Uses a Scroll of Liminal Passage to travel to them.", 1, 0.82, 0, true)
  else
    local warn = NS.Theme.warn
    GameTooltip:AddLine(text or "Not possible right now.", warn[1], warn[2], warn[3], true)
  end
  GameTooltip:Show()
end

local function SetHover(row, on)
  if not row then return end
  row.hovered = on and true or false
  W.SetRowState(row)
end

-- The click itself is one SecureActionButtonTemplate button (type "macro"), shared by every
-- row. It is parented to UIParent and laid over a row's Teleport icon only while the mouse is
-- on it, out of combat, so the protected-frame rules never reach the window: rows, scrolling,
-- moving and Escape keep working in combat. PLAYER_REGEN_DISABLED (just before the lockdown)
-- unanchors and hides it.
local secure = nil

local function HideSecure()
  if not secure or InCombat() then return end
  secure:Hide()
  secure:ClearAllPoints()
  secure.owner = nil
  secure.hostName = nil
  secure:SetAttribute("macrotext", "")
end

-- The player the secure button was laid out for, if its row still shows that player.
local function SecureHostStillThere(b)
  local row = b and b.owner and b.owner.row
  local name = b and b.hostName
  return name ~= nil and row ~= nil and HostTarget(row.host) == name
end

local function EnsureSecure()
  if secure then return secure end
  if InCombat() then return nil end
  local ok, b = pcall(CreateFrame, "Button", nil, UIParent, "SecureActionButtonTemplate")
  if not ok or not b then return nil end
  b:RegisterForClicks("LeftButtonUp")
  b:SetAttribute("type", "macro")
  b:SetAttribute("macrotext", "")
  do -- hover glow from the white square, never a raw file path
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(b)
    hl:SetTexture(W.WHITE8X8)
    hl:SetVertexColor(1, 1, 1, 0.18)
    pcall(hl.SetBlendMode, hl, "ADD")
  end

  -- The macro targets the player named when the button was laid over the icon (the one the
  -- tooltip showed); should the row now hold someone else (a re-sort), nothing is cast.
  b:SetScript("PreClick", function(self)
    if InCombat() then return end
    if SecureHostStillThere(self) then
      self:SetAttribute("macrotext", TeleportMacro(self.hostName))
    else
      self:SetAttribute("macrotext", "")
    end
  end)
  b:SetScript("OnEnter", function(self)
    local row = self.owner and self.owner.row
    if not row or not row.host then return end
    if not SecureHostStillThere(self) then
      HideSecure()
      return
    end
    SetHover(row, true)
    local can, text = TeleportState(HostTarget(row.host))
    TeleportTooltip(self, row.host, can, text)
  end)
  b:SetScript("OnLeave", function(self)
    if GameTooltip then GameTooltip:Hide() end
    SetHover(self.owner and self.owner.row, false)
    HideSecure()
  end)
  b:HookScript("OnMouseDown", function(self)
    if self.owner then self.owner.icon:SetVertexColor(0.7, 0.7, 0.7, 1) end
  end)
  b:HookScript("OnMouseUp", function(self)
    if self.owner then self.owner.icon:SetVertexColor(1, 1, 1, 1) end
  end)
  b:Hide()

  local events = CreateFrame("Frame")
  events:RegisterEvent("PLAYER_REGEN_DISABLED")
  events:RegisterEvent("PLAYER_REGEN_ENABLED")
  events:SetScript("OnEvent", function(_, event)
    if not b:IsShown() then return end
    if event == "PLAYER_REGEN_DISABLED" or not b:IsMouseOver() then HideSecure() end
  end)

  secure = b
  return b
end

-- Covers a row's Teleport icon with the secure button; false when that cannot happen now.
local function ShowSecure(icon)
  if InCombat() then return false end
  local b = EnsureSecure()
  if not b then return false end
  local name = HostTarget(icon.row and icon.row.host)
  if not name then return false end
  b.owner = icon
  b.hostName = name
  b:SetAttribute("macrotext", "")
  b:ClearAllPoints()
  b:SetAllPoints(icon)
  b:SetFrameStrata(icon:GetFrameStrata())
  b:SetFrameLevel(icon:GetFrameLevel() + 2)
  b:Show()
  return true
end

-- Player rows ----------------------------------------------------------------------------------

-- Hovering a player row: the name in its class colour, "Level 60 Mage", "Zone: Duskwood" (and
-- "Town: Darkshire" when the destination is a town), then "listed 5m ago" for a network
-- player or "scanned 2m ago" for one /who found.
local function PlayerTooltip(row)
  local host, dest = row.host, selectedDest
  if not GameTooltip or not host then return end
  local c = NS.Platform.ClassColor(host.class)
  local dim = NS.Theme.dim
  GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
  GameTooltip:SetText(host.name or NS.Platform.ShortName(host.full) or "?", c.r or 0.6, c.g or 0.6, c.b or 0.6)
  local class = ClassName(host.class)
  local level = host.level and ("Level " .. tostring(host.level)) or nil
  local who = (level and class) and (level .. " " .. class) or level or class
  if who then GameTooltip:AddLine(who, 1, 1, 1) end
  if dest and dest.zone then GameTooltip:AddLine("Zone: " .. tostring(dest.zone), 1, 0.82, 0) end
  if dest and dest.level == "town" and type(dest.town) == "string" and dest.town ~= "" then
    GameTooltip:AddLine("Town: " .. dest.town, 1, 0.82, 0)
  end
  local age
  if host.source == "scan" then
    age = Ago("scanned", host.scannedAt or (dest and dest.scannedAt))
  else
    age = Ago("listed", host.since)
  end
  if age then GameTooltip:AddLine(age, dim[1], dim[2], dim[3]) end
  GameTooltip:Show()
end

local function OwnsTooltip(frame)
  return GameTooltip and GameTooltip:IsShown() and type(GameTooltip.IsOwned) == "function"
    and GameTooltip:IsOwned(frame) and true or false
end

local function ActionIcon(row, texture, anchor)
  local btn = W.SquareIcon(row, texture, ICON)
  if anchor then
    btn:SetPoint("RIGHT", anchor, "LEFT", -ICON_GAP, 0)
  else
    btn:SetPoint("RIGHT", row, "RIGHT", -ROW_PAD, 0)
  end
  btn.row = row
  return btn
end

local function HoverHooks(btn)
  btn:HookScript("OnEnter", function(self) SetHover(self.row, true) end)
  btn:HookScript("OnLeave", function(self) SetHover(self.row, false) end)
end

local function BuildRow(content, i)
  local row = CreateFrame("Frame", nil, content)
  row:SetHeight(ROW_H)
  row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(i - 1) * ROW_H)
  row:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -(i - 1) * ROW_H)
  row:EnableMouse(true)
  W.RowHighlight(row)
  row:SetScript("OnEnter", function(self)
    SetHover(self, true)
    PlayerTooltip(self)
  end)
  row:SetScript("OnLeave", function(self)
    SetHover(self, false)
    if OwnsTooltip(self) then GameTooltip:Hide() end
  end)

  row.icon = W.ClassIcon(row, CLASS_ICON)
  row.icon:SetPoint("LEFT", row, "LEFT", ROW_PAD, 0)
  row.name = W.Text(row, "GameFontHighlight")
  row.meta = W.Text(row, "GameFontDisableSmall")

  -- Right to left: Teleport, Invite, Whisper, Passage (a hidden Passage frees room for the
  -- name).
  row.teleport = ActionIcon(row, W.ICON_TELEPORT, nil)
  row.invite = ActionIcon(row, W.ICON_INVITE, row.teleport)
  row.whisper = ActionIcon(row, W.ICON_WHISPER, row.invite)
  row.passage = ActionIcon(row, W.ICON_PASSAGE, row.whisper)

  -- Passage: a request through the shared network only (no whisper).
  HoverHooks(row.passage)
  W.Tooltip(row.passage, function(self)
    local host = self.row.host
    if not host then return nil end
    return "Passage to " .. tostring(host.name or "?"),
      "Request passage: their add-on invites you to the party so you can use the scroll."
  end)
  row.passage:SetScript("OnClick", function(self)
    local host = self.row.host
    if not host or not selectedDest then return end
    if NS.Network and NS.Network.Ask then
      local ok, why = NS.Network.Ask(HostTarget(host))
      if not ok and why and why ~= "nolib" and why ~= "error" then
        NS.Print("couldn't request passage from " .. tostring(host.name) .. " (" .. tostring(why) .. ")")
      end
    end
  end)

  HoverHooks(row.whisper)
  W.Tooltip(row.whisper, function(self)
    local host = self.row.host
    if not host then return nil end
    return "Whisper " .. tostring(host.name or "?"), "Opens the chat box with your whisper template filled in."
  end)
  row.whisper:SetScript("OnClick", function(self)
    local host, dest = self.row.host, selectedDest
    if not host or not dest then return end
    OpenChat("/w " .. WhisperTarget(host) .. " " .. NS.FormatWhisper(host, dest))
  end)

  HoverHooks(row.invite)
  W.Tooltip(row.invite, function(self)
    local host = self.row.host
    if not host then return nil end
    return "Invite " .. tostring(host.name or "?"), "Invites them to your party."
  end)
  row.invite:SetScript("OnClick", function(self)
    local host = self.row.host
    if not host then return end
    if not InviteToParty(HostTarget(host)) then
      NS.Print("couldn't invite " .. tostring(host.name))
    end
  end)

  -- Teleport: dimmed (40%, desaturated) while the trip cannot start; the tooltip says why.
  -- When it can, hovering lays the secure button over the icon and that button takes the
  -- tooltip and the click.
  row.teleport:SetScript("OnEnter", function(self)
    SetHover(self.row, true)
    local host = self.row.host
    if not host then return end
    local can, text = TeleportState(HostTarget(host))
    self:SetDimmed(not can)
    if can and InCombat() then
      can, text = false, "Not available in combat."
    elseif can and ShowSecure(self) then
      return -- the secure button's OnEnter shows the tooltip
    end
    TeleportTooltip(self, host, can, text)
  end)
  row.teleport:SetScript("OnLeave", function(self)
    SetHover(self.row, false)
    if GameTooltip then GameTooltip:Hide() end
  end)

  -- Name over "Level 60 · listed 2m", left of the visible action icons.
  function row.Place(actions)
    local right = ROW_PAD + actions * ICON + (actions - 1) * ICON_GAP + 6
    local left = ROW_PAD + CLASS_ICON + 6
    row.name:ClearAllPoints()
    row.name:SetPoint("TOPLEFT", row, "TOPLEFT", left, -3)
    row.name:SetPoint("TOPRIGHT", row, "TOPRIGHT", -right, -3)
    row.meta:ClearAllPoints()
    row.meta:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, -2)
    row.meta:SetPoint("TOPRIGHT", row.name, "BOTTOMRIGHT", 0, -2)
  end

  function row.Update(host, dest)
    row.host = host
    local c = NS.Platform.ClassColor(host.class)
    row.icon:SetClass(host.class)
    row.name:SetText(host.name or NS.Platform.ShortName(host.full) or "?")
    row.name:SetTextColor(c.r or 0.6, c.g or 0.6, c.b or 0.6, 1)
    local level = host.level and ("Level " .. tostring(host.level)) or nil
    local age
    if host.source == "scan" then
      age = ScannedAgo(host.scannedAt or dest.scannedAt or ScanInfo(dest.mapID, W.SearchTown(dest)))
    else
      age = ListedFor(host.since)
    end
    row.meta:SetText((level and age) and (level .. "  ·  " .. age) or level or age or "")
    local canPassage = host.source == "net"
    row.passage:SetShown(canPassage)
    row.Place(canPassage and 4 or 3)
    row.teleport:SetDimmed(not TeleportState(HostTarget(host)))
    row:Show()
    -- A refresh under the mouse: the tooltip follows the row's player.
    if OwnsTooltip(row) then PlayerTooltip(row) end
  end

  row.Place(4)
  row:Hide()
  return row
end

--- Builds the detail panel inside `parent` (an InsetFrameTemplate box).
function NS.DetailView.Create(parent)
  local frame = CreateFrame("Frame", nil, parent)
  frame:SetAllPoints(parent)

  -- Header -------------------------------------------------------------------------------
  local backBtn = W.Button(frame, "Back", 56, 20)
  backBtn:SetScript("OnClick", function()
    W.Sound("IG_MAINMENU_OPTION_CHECKBOX_OFF")
    if NS.Window and NS.Window.ShowCompactList then NS.Window.ShowCompactList() end
  end)
  W.Tooltip(backBtn, "Back", "Return to the destination list.")
  backBtn:Hide()

  local title = W.Text(frame, "GameFontNormalLarge")
  local zoneLine = W.Text(frame, "GameFontDisableSmall")

  -- Compact: the zone's map preview, fixed under the header.
  local previewHolder = W.Inset(frame)
  NS.MapPreview.Create(previewHolder)
  previewHolder:Hide()

  -- Players: their own scroll area between the header and the scan section.
  local area = W.ScrollArea(frame, "InnlightDetailScroll")
  local content = area.content
  local rows = {}
  for i = 1, MAX_ROWS do rows[i] = BuildRow(content, i) end

  local empty = W.Text(frame, "GameFontDisableSmall")
  empty:SetPoint("TOPLEFT", area, "TOPLEFT", SIDE.text - SIDE.rows, -8)
  empty:SetPoint("TOPRIGHT", area, "TOPRIGHT", -(SIDE.text - SIDE.rows), -8)
  empty:Hide()

  -- Search section, fixed at the bottom: a divider, the Search button, its status line.
  local divider = frame:CreateTexture(nil, "ARTWORK")
  divider:SetTexture(W.WHITE8X8)
  divider:SetVertexColor(1, 1, 1, 0.25)
  divider:SetHeight(1)
  divider:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", SIDE.buttons + 2, SCAN_BLOCK - 1)
  divider:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -(SIDE.buttons + 2), SCAN_BLOCK - 1)

  local scanInfo = W.Text(frame, "GameFontDisableSmall")
  scanInfo:SetJustifyH("CENTER")
  scanInfo:SetHeight(INFO_H)
  scanInfo:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", SIDE.text, BOTTOM_PAD)
  scanInfo:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -SIDE.text, BOTTOM_PAD)

  local scanBtn = W.Button(frame, "Search", 120, SCAN_H)
  scanBtn:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", SIDE.buttons, BOTTOM_PAD + INFO_H + 3)
  scanBtn:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -SIDE.buttons, BOTTOM_PAD + INFO_H + 3)

  W.Tooltip(scanBtn, function()
    if not ScanStatus() then return "Search", "Searching is unavailable." end
    local target = SearchTarget(selectedDest)
    if target and target.dest and not Scannable(target.dest.mapID) then
      return "Search", "/who searches one zone at a time: pick a zone or a town."
    end
    local place = target and target.name or SearchLabel(selectedDest)
    return "Search", "Runs a /who for players in " .. place
      .. ". Shows who is there right now. The game allows one search every few seconds."
  end)

  -- The "Search <Place>" label is cut to the button only when the label or the width changed.
  local labelKey = nil
  local function RefreshScan()
    local state, enabled, line, target = SearchState(ScanStatus(), selectedDest)
    scanInfo:SetText(line)
    scanBtn:SetEnabled(enabled)
    if state then
      labelKey = nil
      scanBtn:SetText(state)
      return
    end
    local name, suffix = TargetLabel(target)
    local key = name .. "|" .. suffix .. "|" .. math.floor(scanBtn:GetWidth() or 0)
    if key ~= labelKey then
      labelKey = key
      SetSearchLabel(scanBtn, name, suffix)
    end
  end
  scanBtn:HookScript("OnSizeChanged", function()
    labelKey = nil
    RefreshScan()
  end)

  -- Right here in the click (a /who needs that hardware event): with a search plan, its
  -- next step (step 1 again after "Search again"), then that step's destination opens; else
  -- the selected destination (a town outside the capitals by name, anything else as its
  -- whole zone).
  scanBtn:SetScript("OnClick", function()
    local target = SearchTarget(selectedDest)
    if not target then return end
    if target.plan then
      if target.again then W.RestartPlan(target.plan) end
      W.RunStep(target.step)
      local dest = selectedDest
      if not (dest and W.StepMatches(target.step, dest)) then W.SelectStep(target.step, target.plan.zoneName) end
    elseif NS.Scan and NS.Scan.Request then
      NS.Scan.Request(target.dest.mapID, W.SearchTown(target.dest))
    end
    RefreshScan()
  end)

  -- Layout ---------------------------------------------------------------------------------

  local areaTop, contentH = 0, 0

  local function PlaceTop(region, left, right, y, height)
    region:ClearAllPoints()
    region:SetPoint("TOPLEFT", frame, "TOPLEFT", left, -y)
    region:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -right, -y)
    if height then region:SetHeight(height) end
  end

  -- The scrollbar's room on the right is only taken while the rows overflow.
  local function PlaceArea()
    local right = SIDE.rows + (area.barShown and (area.barSpace or 0) or 0)
    area:ClearAllPoints()
    area:SetPoint("TOPLEFT", frame, "TOPLEFT", SIDE.rows, -areaTop)
    area:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -right, SCAN_BLOCK + 4)
  end

  local function FitBar()
    local height = area:GetHeight() or 0
    local need = height > 1 and contentH > height + 0.5
    if need ~= (area.barShown or false) then
      area.barShown = need
      PlaceArea()
    end
  end
  area:HookScript("OnSizeChanged", FitBar)

  local function Layout()
    local y = TOP_PAD[compact and "compact" or "full"]
    backBtn:ClearAllPoints()
    backBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -SIDE.buttons, -(y - 1))
    backBtn:SetShown(compact)
    PlaceTop(title, SIDE.text, compact and (SIDE.buttons + 62) or SIDE.text, y, TITLE_H)
    y = y + TITLE_H + 3
    PlaceTop(zoneLine, SIDE.text, SIDE.text, y, ZONE_H)
    y = y + ZONE_H + 6

    local preview = compact and selectedDest ~= nil
    previewHolder:SetShown(preview)
    if preview then
      PlaceTop(previewHolder, SIDE.rows, SIDE.rows, y, PREVIEW_H)
      y = y + PREVIEW_H + 4
    end

    areaTop = y
    PlaceArea()
  end

  local function SetRows(count)
    contentH = count * ROW_H
    area:SetContentHeight(math.max(1, contentH))
    FitBar()
  end

  local function Refresh()
    if compact and selectedDest then
      NS.MapPreview.Show(selectedDest)
    else
      NS.MapPreview.Hide()
    end
    Layout()

    if not selectedDest then
      title:SetText("Choose a destination")
      zoneLine:SetText(compact and "Search a zone or town, or pick one from the list."
        or "Pick a town in the list or a pin on the map.")
      for _, row in ipairs(rows) do
        row.host = nil
        row:Hide()
      end
      empty:Hide()
      SetRows(0)
      HideSecure()
      RefreshScan()
      return
    end

    local hosts = selectedDest.hosts or {}
    local zoneLevel = selectedDest.level == "zone" and not selectedDest.synthetic
    title:SetText(zoneLevel and selectedDest.zone or selectedDest.town or selectedDest.zone)

    -- Where the destination is, and what is known about its players.
    local status = ScanStatus()
    local scanning = status and status.busy and W.IsSearchOf(status, selectedDest)
    local waiting = selectedDest.transient or #hosts == 0
    local where, known
    if selectedDest.synthetic and not Scannable(selectedDest.mapID) then
      where, known = "Search a zone or a town on this map", "no players to show on this map"
    elseif selectedDest.synthetic then
      where = selectedDest.townHint and selectedDest.zone or "Whole zone"
      known = scanning and "looking for players…" or "no players known here yet"
    else
      where = selectedDest.zone
      known = (waiting and scanning and "looking for players…")
        or (waiting and "no players known here yet") or Mages(#hosts)
    end
    if zoneLevel and (waiting or W.SourceSummary(selectedDest) == "scan") then
      -- /who only knows the zone: its players stand somewhere in it.
      zoneLine:SetText("Exact spot unknown  ·  scanned players show here")
    elseif Scannable(selectedDest.mapID) then
      zoneLine:SetText(where .. "  ·  " .. known)
    else
      zoneLine:SetText(where)
    end

    local shown = 0
    for i, row in ipairs(rows) do
      local h = hosts[i]
      if h then
        shown = shown + 1
        row.Update(h, selectedDest)
      else
        row.host = nil
        row:Hide()
      end
    end
    local emptyText = Capitalized(known)
    if waiting and not scanning and not selectedDest.synthetic and Scannable(selectedDest.mapID) then
      emptyText = emptyText .. ". Search it to look."
    end
    empty:SetText(emptyText)
    empty:SetShown(shown == 0)
    SetRows(shown)

    -- The secure button stays only over a row that can still teleport, to the same player.
    local over = secure and secure.owner
    if over and (not over.row:IsShown() or not over.row.host or over.dimmed
        or not SecureHostStillThere(secure)) then
      HideSecure()
    end
    RefreshScan()
  end

  -- Model and scan updates while the panel is not on screen (window closed, compact list)
  -- are skipped: the panel is always rebuilt when it shows (its ages go stale while hidden
  -- anyway), so being hidden is the dirty flag.
  local function RefreshIfShown()
    if frame:IsVisible() then Refresh() end
  end

  -- The search line (countdown, "Searched 2m ago") and host ages tick while the panel is shown.
  local tick, ages = 0, 0
  frame:SetScript("OnUpdate", function(_, dt)
    tick = tick + (dt or 0)
    if tick < 0.25 then return end
    ages = ages + tick
    tick = 0
    if ages >= 20 then
      ages = 0
      Refresh()
    else
      RefreshScan()
    end
  end)
  frame:SetScript("OnShow", function() Refresh() end)
  frame:SetScript("OnHide", function() HideSecure() end)

  -- Teleport availability follows the party, resting and combat.
  local watcher = CreateFrame("Frame")
  for _, event in ipairs({ "GROUP_ROSTER_UPDATE", "PLAYER_UPDATE_RESTING", "PLAYER_REGEN_ENABLED" }) do
    pcall(watcher.RegisterEvent, watcher, event)
  end
  watcher:SetScript("OnEvent", function()
    if frame:IsVisible() then Refresh() end
  end)

  local function Select(dest)
    selectedDest = dest
    Refresh()
    area:ScrollToTop()
  end

  -- The selected destination is kept by the model through rebuilds (NS.Model.keepKey), so
  -- a zone opened from the search stays while nobody is known there. `given` is the
  -- destination itself, passed by the search when it has just been made.
  NS.Events:Register("SELECT_DESTINATION", NS.DetailView, function(key, given)
    if NS.Model then NS.Model.keepKey = key end
    if quietSelect then return end
    local dest = key and NS.Model.destinations[key] or nil
    if not dest and key and type(given) == "table" and given.key == key then dest = given end
    Select(dest)
  end)

  -- Continents from the search box (and any place when Core has no NS.Model.EnsureZone):
  -- open the town / zone, or a placeholder for it until a scan lands.
  NS.Events:Register("SELECT_ZONE", NS.DetailView, function(zoneID, zoneName, townName)
    if not zoneID then return end
    local found = BestDestination(zoneID, townName)
    if found then
      NS.Events:Fire("SELECT_DESTINATION", found.key)
      return
    end
    quietSelect = true
    NS.Events:Fire("SELECT_DESTINATION", nil) -- clears the list row and pin highlights
    quietSelect = false
    Select(Synthetic(zoneID, zoneName, townName))
  end)

  NS.Events:Register("DESTINATIONS_CHANGED", NS.DetailView, function()
    if selectedDest and selectedDest.synthetic then
      -- A searched zone adopts its real destination as soon as one exists (a scan landed).
      -- `adopting` tells the Window this is not the player opening something new.
      local found = BestDestination(selectedDest.mapID, selectedDest.townHint)
      if found then
        NS.DetailView.adopting = true
        NS.Events:Fire("SELECT_DESTINATION", found.key)
        NS.DetailView.adopting = false
        return
      end
    elseif selectedDest then
      local fresh = NS.Model.destinations[selectedDest.key]
      -- A destination that emptied keeps its place (a town, else its zone) on screen, so the
      -- player can search it.
      selectedDest = fresh or Synthetic(selectedDest.mapID, selectedDest.zone, W.SearchTown(selectedDest))
    end
    RefreshIfShown()
  end)

  local function OnScanEvent() RefreshIfShown() end
  NS.Events:Register("SCAN_STARTED", NS.DetailView, OnScanEvent)
  NS.Events:Register("SCAN_FINISHED", NS.DetailView, OnScanEvent)
  NS.Events:Register("SCAN_FAILED", NS.DetailView, OnScanEvent)
  -- A new or cleared search plan changes what the Search button walks.
  NS.Events:Register("SEARCH_CHANGED", NS.DetailView, OnScanEvent)

  --- Compact mode: Back button and the map preview in the header.
  function NS.DetailView.SetCompact(on)
    compact = on and true or false
    Refresh()
    area:ScrollToTop()
  end

  NS.DetailView.frame = frame
  NS.DetailView.Refresh = Refresh
  Refresh()

  return frame
end

--- True when a destination (or a searched zone) is open in the panel.
function NS.DetailView.HasSelection()
  return selectedDest ~= nil
end
