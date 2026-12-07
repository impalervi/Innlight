local ADDON, NS = ...

-- Native widgets (spec Docs/02-Design.md 5): thin wrappers over Blizzard templates, each
-- created through pcall with a plain fallback, so a missing template costs looks, never the
-- window. Indicators are the game's own art: friends-list status dots, class icons and
-- minimap-button pins. Every path below is in use by add-ons on WoW Forever.
NS.Widgets = NS.Widgets or {}

local W = NS.Widgets

W.WHITE8X8 = "Interface\\Buttons\\WHITE8x8"
-- A 64px white disc with a full mip chain. Always drawn through W.SetSmoothTexture: with the
-- default LINEAR filter it aliases into a jagged blob at small sizes.
W.CIRCLE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
W.ROW_HIGHLIGHT = "Interface\\QuestFrame\\UI-QuestTitleHighlight"
W.INNKEEPER = "Interface\\Minimap\\Tracking\\Innkeeper"
-- Our own shipped art (Media/*.tga). Files we ship cannot be missing from the client data,
-- so these are the one kind of file path that is safe to load directly.
W.ADDON_ICON = "Interface\\AddOns\\Innlight\\Media\\icon"
W.MINIMAP_ICON = "Interface\\AddOns\\Innlight\\Media\\minimap"
W.PIN_LANTERN = "Interface\\AddOns\\Innlight\\Media\\pin-lantern"
W.PIN_NET = "Interface\\AddOns\\Innlight\\Media\\pin-net"   -- lantern emblem, full colour: someone there is on the network
W.PIN_SCAN = "Interface\\AddOns\\Innlight\\Media\\pin-scan" -- the same emblem, grey: only scanned players known
W.PLUS = "Interface\\Buttons\\UI-PlusButton-Up"
W.MINUS = "Interface\\Buttons\\UI-MinusButton-Up"
W.GEAR = "Interface\\Buttons\\UI-OptionsButton"
W.CLASS_ICONS = "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES"
W.MINIMAP_RING = "Interface\\Minimap\\MiniMap-TrackingBorder" -- gold minimap-button ring
W.MINIMAP_DISC = "Interface\\Minimap\\UI-Minimap-Background"  -- opaque near-black disc (RGB 10,10,10)
-- The character-create class sheet is unproven on Forever; keep it off unless verified.
W.ALLOW_CLASS_SHEET = false
-- Host-row action icons.
-- Row action icons. Never a raw Interface\Icons path: on WoW Forever a path can resolve to
-- a file id whose data is missing, and the async read then crashes the client (file 135757,
-- Spell_Arcane_TeleportIronForge, did exactly that). Each icon is a list of candidates the
-- game itself must be able to load: an atlas (validated with C_Texture.GetAtlasInfo), a
-- spell's icon (what the spellbook shows), or an item's icon (what the bag shows). The first
-- that resolves wins; otherwise a letter label is drawn. Known-bad file ids are refused.
W.BAD_FILE_IDS = (NS.Reveal and NS.Reveal.BAD_IDS) or { [135757] = true } -- one list, kept in Core/Reveal.lua
W.ICON_PASSAGE  = { label = "P", { item = 213548 }, { atlas = "MagePortalAlliance" } }
W.ICON_WHISPER  = { label = "W", { atlas = "communities-icon-chat" }, { atlas = "chatframe-button-icon-chat" },
                    { spell = 6673 } }
W.ICON_INVITE   = { label = "I", { atlas = "socialqueuing-icon-group" }, { atlas = "groupfinder-icon-friend" },
                    { spell = 698 } }
W.ICON_TELEPORT = { label = "T", { atlas = "MagePortalAlliance", horde = "MagePortalHorde" }, { spell = 1953 } }
-- The Scroll of Liminal Passage itself (bottom bar): the bag icon, nothing else.
W.ICON_SCROLL   = { label = "S", { item = 213548 } }
W.ResolvedIcons = {}

local function AtlasExists(name)
  if not name or not C_Texture or not C_Texture.GetAtlasInfo then return false end
  local ok, info = pcall(C_Texture.GetAtlasInfo, name)
  return ok and info ~= nil
end

local function SpellIcon(id)
  local ok, tex
  if C_Spell and C_Spell.GetSpellTexture then ok, tex = pcall(C_Spell.GetSpellTexture, id) end
  if not (ok and tex) and type(GetSpellTexture) == "function" then ok, tex = pcall(GetSpellTexture, id) end
  return ok and tonumber(tex) or nil
end

local function ItemIcon(id)
  if not C_Item or not C_Item.GetItemIconByID then return nil end
  local ok, tex = pcall(C_Item.GetItemIconByID, id)
  return ok and tonumber(tex) or nil
end

--- Applies an icon spec (see W.ICON_*) to `tex`; returns a description, or nil when nothing
--- safe resolved (the caller then shows the label).
function W.ApplyIconSpec(tex, spec)
  if type(spec) == "string" then return nil end -- raw paths are not used any more
  local horde = UnitFactionGroup and select(1, UnitFactionGroup("player")) == "Horde"
  for _, cand in ipairs(spec) do
    if cand.own then
      -- A file shipped in this add-on's Media folder (never a client path).
      if W.SetSmoothTexture(tex, cand.own) then
        tex:SetTexCoord(0, 1, 0, 1)
        return "own " .. cand.own
      end
    elseif cand.atlas then
      local name = (horde and cand.horde) or cand.atlas
      if AtlasExists(name) and pcall(tex.SetAtlas, tex, name) then
        tex:SetTexCoord(0, 1, 0, 1)
        return "atlas " .. name
      end
    elseif cand.spell or cand.item then
      local id = cand.spell and SpellIcon(cand.spell) or ItemIcon(cand.item)
      if id and id > 0 and not W.BAD_FILE_IDS[id] and W.SetSmoothTexture(tex, id) then
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        return (cand.spell and "spell " or "item ") .. tostring(cand.spell or cand.item) .. " file " .. id
      end
    end
  end
  return nil
end
W.STATUS = {
  -- Prefer the exact textures Blizzard's own friends list uses on this client (its globals),
  -- so we never load a file the game itself does not. The online dot is proven on screen;
  -- away/offline fall back to the online file tinted when the globals are absent.
  ok = FRIENDS_TEXTURE_ONLINE or "Interface\\FriendsFrame\\StatusIcon-Online",
  warn = FRIENDS_TEXTURE_AFK,
  off = FRIENDS_TEXTURE_OFFLINE,
}

local TOOLTIP_BACKDROP = {
  bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
  edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
  tile = true, tileSize = 16, edgeSize = 16,
  insets = { left = 4, right = 4, top = 4, bottom = 4 },
}

--- CreateFrame with the first template that works; returns frame, templateUsed (nil when
--- every template failed and a plain frame was made instead).
function W.Make(kind, parent, name, ...)
  for i = 1, select("#", ...) do
    local template = select(i, ...)
    local ok, f = pcall(CreateFrame, kind, name, parent, template)
    if ok and f then return f, template end
  end
  return CreateFrame(kind, name, parent), nil
end

local function Backdrop(f, bgAlpha)
  if f and f.SetBackdrop and pcall(f.SetBackdrop, f, TOOLTIP_BACKDROP) then
    f:SetBackdropColor(0.05, 0.05, 0.06, bgAlpha or 0.9)
    f:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
  end
end

--- The tooltip-style backdrop on a BackdropTemplate frame (fallback boxes).
W.ApplyBackdrop = Backdrop

--- Plays a SOUNDKIT entry by key, if this client has it.
function W.Sound(key)
  if type(PlaySound) ~= "function" or type(SOUNDKIT) ~= "table" or not SOUNDKIT[key] then return end
  pcall(PlaySound, SOUNDKIT[key])
end

--- A single-line FontString from a Blizzard font object ("GameFontNormal" etc.).
function W.Text(parent, fontObject, layer)
  local fs = parent:CreateFontString(nil, layer or "OVERLAY", fontObject or "GameFontHighlight")
  fs:SetJustifyH("LEFT")
  fs:SetWordWrap(false)
  return fs
end

--- Tints a texture from {r,g,b} or a ColorMixin {r=,g=,b=}.
function W.Tint(tex, c, a)
  if not tex or not c then return end
  tex:SetVertexColor(c.r or c[1] or 1, c.g or c[2] or 1, c.b or c[3] or 1, a or 1)
end

--- SetTexture with mipmapped (TRILINEAR) filtering, so art drawn well below its native size
--- stays smooth; a plain SetTexture when the client refuses the filter argument.
function W.SetSmoothTexture(tex, file)
  if not tex then return false end
  if pcall(tex.SetTexture, tex, file, nil, nil, "TRILINEAR") then return true end
  return pcall(tex.SetTexture, tex, file)
end

--- A plain white disc, tinted later with W.Tint. Fallback art only: status indicators use
--- W.StatusDot.
function W.Dot(parent, size, layer)
  local tex = parent:CreateTexture(nil, layer or "ARTWORK")
  tex:SetSize(size or 8, size or 8)
  W.SetSmoothTexture(tex, W.CIRCLE)
  return tex
end

--- The friends-list status dot, 14px by default. dot:SetState("ok" | "warn" | "off") picks
--- green, amber or grey; the art carries its own colour, so it is never tinted. The UI only
--- shows "ok" and "off": the amber away icon reads as a clock and confused players.
function W.StatusDot(parent, size, layer)
  local tex = parent:CreateTexture(nil, layer or "ARTWORK")
  tex:SetSize(size or 14, size or 14)
  function tex:SetState(state)
    if self.innlightState == state then return end
    self.innlightState = state
    local file = W.STATUS[state]
    if file then
      self:SetTexture(file)
      self:SetVertexColor(1, 1, 1, 1)
      pcall(self.SetDesaturated, self, false)
    else
      -- No Blizzard-provided file for this state: reuse the proven online dot, recoloured.
      self:SetTexture(W.STATUS.ok)
      pcall(self.SetDesaturated, self, true)
      if state == "warn" then self:SetVertexColor(1, 0.75, 0.25, 1) else self:SetVertexColor(0.55, 0.55, 0.6, 1) end
    end
  end
  tex:SetState("off")
  return tex
end

--- A class icon from the character-create sheet, 14px by default. icon:SetClass(classFile)
--- shows it, or hides it when the class has no coordinates; returns whether it is shown.
-- Class icons come from Blizzard's class atlases (what the group finder and character
-- frames draw on this client), validated before use. The old character-create sheet is a
-- raw file path and is only used when the game exposes CLASS_ICON_TCOORDS for it AND no
-- atlas exists, i.e. on clients that still ship it.
local function ClassAtlasName(classFile)
  if type(GetClassAtlas) == "function" then
    local ok, name = pcall(GetClassAtlas, classFile)
    if ok and type(name) == "string" then return name end
  end
  return "classicon-" .. string.lower(classFile)
end

function W.ClassIcon(parent, size, layer)
  local tex = parent:CreateTexture(nil, layer or "ARTWORK")
  tex:SetSize(size or 14, size or 14)
  function tex:SetClass(classFile)
    if type(classFile) ~= "string" then self:Hide() return false end
    local atlas = ClassAtlasName(classFile)
    if C_Texture and C_Texture.GetAtlasInfo and select(2, pcall(C_Texture.GetAtlasInfo, atlas)) then
      if pcall(self.SetAtlas, self, atlas) then
        self:SetTexCoord(0, 1, 0, 1)
        self:Show()
        return true
      end
    end
    local coords = type(CLASS_ICON_TCOORDS) == "table" and CLASS_ICON_TCOORDS[classFile]
    if type(coords) == "table" and coords[4] and W.ALLOW_CLASS_SHEET then
      W.SetSmoothTexture(self, W.CLASS_ICONS)
      self:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
      self:Show()
      return true
    end
    self:Hide()
    return false
  end
  tex:Hide()
  return tex
end

--- Where a destination's players come from: "net" (all listed on the network), "scan" (all
--- seen by /who) or "mixed". NS.Model.SourceSummary when Core has it, else counted here.
function W.SourceSummary(dest)
  if type(dest) ~= "table" then return "net" end
  if NS.Model and type(NS.Model.SourceSummary) == "function" then
    local ok, summary = pcall(NS.Model.SourceSummary, dest)
    if ok and (summary == "net" or summary == "scan" or summary == "mixed") then return summary end
  end
  local net, scan = 0, 0
  for _, h in ipairs(dest.hosts or {}) do
    if h.source == "scan" then scan = scan + 1 else net = net + 1 end
  end
  if scan > 0 then return net > 0 and "mixed" or "scan" end
  return "net"
end

--- A zone's settlements, { { name, x, y, city }, ... }: NS.SettlementsByZone(zoneID) when
--- Core has it, else the data table matched through NS.Maps.ZoneID. {} when it has none.
--- The list may be shared: copy it before sorting.
function W.Towns(zoneID)
  if not zoneID then return {} end
  if type(NS.SettlementsByZone) == "function" then
    local ok, list = pcall(NS.SettlementsByZone, zoneID)
    return (ok and type(list) == "table") and list or {}
  end
  if not NS.Maps or type(NS.Maps.ZoneID) ~= "function" then return {} end
  for zoneKey, towns in pairs(NS.Settlements or {}) do
    if type(towns) == "table" and NS.Maps.ZoneID(zoneKey) == zoneID then return towns end
  end
  return {}
end

--- The settlement named `name` in the zone ({ name, x, y, city }), or nil.
function W.TownEntry(zoneID, name)
  if type(name) ~= "string" then return nil end
  for _, t in ipairs(W.Towns(zoneID)) do
    if type(t) == "table" and t.name == name then return t end
  end
  return nil
end

--- True for a capital's zone: one destination, the city itself.
function W.IsCityZone(zoneID)
  for _, t in ipairs(W.Towns(zoneID)) do
    if type(t) == "table" and t.city then return true end
  end
  return false
end

--- The town a search of `dest` looks for by name: a town destination outside the capitals
--- (level "town", not dest.city). nil when the search covers the whole zone.
function W.SearchTown(dest)
  if type(dest) ~= "table" or dest.level ~= "town" or dest.city then return nil end
  if type(dest.town) ~= "string" or dest.town == "" then return nil end
  return dest.town
end

--- The town a search status (NS.Scan.Status) looked for by name, or nil for a whole-zone
--- search: a capital's city (Core keeps its name) counts as its whole zone.
function W.StatusTown(status)
  local town = type(status) == "table" and status.townName or nil
  if type(town) ~= "string" or town == "" then return nil end
  local entry = W.TownEntry(status.zoneID, town)
  if entry and entry.city then return nil end
  return town
end

--- True when `status` (NS.Scan.Status) is about the search `dest`'s Search button sends:
--- same map, and the same town (or both whole-zone).
function W.IsSearchOf(status, dest)
  if type(status) ~= "table" or type(dest) ~= "table" or not dest.mapID then return false end
  return status.zoneID == dest.mapID and W.StatusTown(status) == W.SearchTown(dest)
end

-- Search plans ------------------------------------------------------------------------------
-- A pick in the search box makes a plan (NS.Model.SearchPlan): one step for a town or a
-- capital, the capitals, towns and the zone itself for a zone. The UI walks it one click at
-- a time (every /who needs its own click or key press). Every Core call is guarded.

local function ModelCall(name, ...)
  local fn = NS.Model and NS.Model[name]
  if type(fn) ~= "function" then return false end
  local ok, a, b = pcall(fn, ...)
  if not ok then return false end
  return true, a, b
end

-- Index of `step` in `plan.steps`, by identity, else by key.
local function StepIndex(plan, step)
  for i, s in ipairs(plan.steps) do
    if s == step or (s.key ~= nil and s.key == step.key) then return i end
  end
  return nil
end

-- "zoneID/town" naming the plan, so a restart outlives Core handing out a fresh table.
local function PlanSig(plan)
  return tostring(plan.zoneID) .. "/" .. tostring(plan.townName or "")
end

--- A new plan for a place (NS.Model.SearchPlan), or nil when Core has none or cannot make one.
function W.MakePlan(zoneID, townName)
  local ok, plan = ModelCall("SearchPlan", zoneID, townName)
  if ok and type(plan) == "table" and type(plan.steps) == "table" and #plan.steps > 0 then return plan end
  return nil
end

--- The current search plan (NS.Model.GetCurrentSearch), or nil.
function W.CurrentPlan()
  local ok, plan = ModelCall("GetCurrentSearch")
  if ok and type(plan) == "table" and type(plan.steps) == "table" and #plan.steps > 0 then return plan end
  return nil
end

--- Makes `plan` the current search (nil clears it). False when Core cannot.
function W.SetPlan(plan)
  return (ModelCall("SetCurrentSearch", plan))
end

--- { searchedAt, count, online, scanned, capped } for a step ({} when unknown).
function W.StepStatus(step)
  local ok, status = ModelCall("StepStatus", step)
  return (ok and type(status) == "table") and status or {}
end

--- True when `dest` is the destination of plan step `step`.
function W.StepMatches(step, dest)
  if type(step) ~= "table" or type(dest) ~= "table" then return false end
  if step.key ~= nil and step.key == dest.key then return true end
  if step.zoneID ~= dest.mapID then return false end
  if step.kind == "zone" then return dest.level == "zone" end
  if step.kind == "capital" then return dest.city and true or false end
  return dest.level == "town" and not dest.city and step.townName == dest.town
end

--- The step of `plan` whose destination is `dest`, and its index, or nil.
function W.PlanStepFor(plan, dest)
  if type(plan) ~= "table" or type(dest) ~= "table" then return nil end
  for i, step in ipairs(plan.steps) do
    if W.StepMatches(step, dest) then return step, i end
  end
  return nil
end

--- True when destination `dest` belongs to the current search (Core's
--- NS.Model.InCurrentSearch on its key, else matched against the plan's steps).
function W.InCurrentSearch(dest)
  if type(dest) ~= "table" then return false end
  local ok, inside = ModelCall("InCurrentSearch", dest.key)
  if ok then return inside and true or false end
  return W.PlanStepFor(W.CurrentPlan(), dest) ~= nil
end

-- After "Search again": the plan restarts from step 1 and a step counts as done only when it
-- was searched since. { sig, at } or nil.
local restart = nil

--- Restarts `plan` from its first step (the Search button's "Search again").
function W.RestartPlan(plan)
  restart = type(plan) == "table" and { sig = PlanSig(plan), at = time() } or nil
end

--- Forgets any restart (a new pick starts its plan afresh).
function W.ClearRestart()
  restart = nil
end

--- The next step of `plan` to search and its index (1-based), or nil when every step is
--- done: NS.Model.NextStep, or after a restart the first step not searched since.
function W.PlanNext(plan)
  if type(plan) ~= "table" or type(plan.steps) ~= "table" then return nil end
  if restart and restart.sig == PlanSig(plan) then
    for i, step in ipairs(plan.steps) do
      local status = W.StepStatus(step)
      local at = tonumber(status.searchedAt)
      -- A search that got no answer (timedOut) is not done.
      if not at or at < restart.at or status.timedOut then return step, i end
    end
    return nil
  end
  local ok, step, index = ModelCall("NextStep", plan)
  if ok then
    if type(step) ~= "table" then return nil end
    return step, tonumber(index) or StepIndex(plan, step) or 1
  end
  for i, step2 in ipairs(plan.steps) do
    local status = W.StepStatus(step2)
    if not status.searchedAt or status.timedOut then return step2, i end
  end
  return nil
end

--- Sends the /who for one step (NS.Model.RunStep, else NS.Scan.Request). MUST run inside
--- the click or key press. Returns ok, why.
function W.RunStep(step)
  if type(step) ~= "table" then return false, "nostep" end
  local ok, sent, why = ModelCall("RunStep", step)
  if ok then return sent, why end
  if NS.Model and type(NS.Model.RunStep) == "function" then return false, "error" end
  if NS.Scan and type(NS.Scan.Request) == "function" then
    return NS.Scan.Request(step.zoneID, step.kind == "town" and step.townName or nil)
  end
  return false, "noapi"
end

--- The destination of a step: the stored one, else NS.Model.EnsureZone / EnsureTown (made
--- empty and transient when nobody is known there). nil when Core cannot make one.
function W.StepDestination(step)
  if type(step) ~= "table" then return nil end
  local dests = (NS.Model and NS.Model.destinations) or {}
  if step.key ~= nil and dests[step.key] then return dests[step.key] end
  local ok, dest
  if step.kind == "zone" or not step.townName then
    ok, dest = ModelCall("EnsureZone", step.zoneID)
  else
    ok, dest = ModelCall("EnsureTown", step.zoneID, step.townName)
  end
  return (ok and type(dest) == "table" and dest.key) and dest or nil
end

--- Opens a step's destination: kept through rebuilds (NS.Model.keepKey), selected
--- (SELECT_DESTINATION) and shown on the map; a SELECT_ZONE placeholder when Core cannot
--- make it. Returns the destination, or nil.
function W.SelectStep(step, zoneName)
  if type(step) ~= "table" then return nil end
  local dest = W.StepDestination(step)
  if dest then
    if NS.Model then NS.Model.keepKey = dest.key end
    NS.Events:Fire("SELECT_DESTINATION", dest.key, dest)
    if NS.MapView and NS.MapView.ShowDestination then NS.MapView:ShowDestination(dest) end
  else
    NS.Events:Fire("SELECT_ZONE", step.zoneID, zoneName or step.label, step.townName)
  end
  return dest
end

--- True when a /who can go out now (no search running, no cooldown).
function W.SearchFree()
  if not NS.Scan or type(NS.Scan.Status) ~= "function" then return false end
  local ok, status = pcall(NS.Scan.Status)
  if not ok or type(status) ~= "table" then return false end
  return not status.busy and (tonumber(status.cooldown) or 0) <= 0
end

--- Quest-log row highlight under a row; W.SetRowState shows it for hover/selection, and at
--- `row.lit` (an alpha) on a row that stays lit (a player in your party), full on hover.
function W.RowHighlight(row)
  local hl = row:CreateTexture(nil, "BACKGROUND")
  hl:SetTexture(W.ROW_HIGHLIGHT)
  pcall(hl.SetBlendMode, hl, "ADD")
  hl:SetAllPoints(row)
  hl:Hide()
  row.highlight = hl
  return hl
end

function W.SetRowState(row)
  local hl = row and row.highlight
  if not hl then return end
  if row.selected then
    hl:SetAlpha(0.8)
    hl:Show()
  elseif row.hovered then
    hl:SetAlpha(row.lit and 1 or 0.5)
    hl:Show()
  elseif row.lit then
    hl:SetAlpha(row.lit)
    hl:Show()
  else
    hl:Hide()
  end
end

--- Hooks a GameTooltip onto `frame`. `title` may be a function(frame) -> title, body.
--- Returns the show function; W.RefreshTooltip(frame, show) redraws it while it is open.
function W.Tooltip(frame, title, body)
  local function Show(self)
    local t, b = title, body
    if type(t) == "function" then t, b = t(self) end
    if not t or not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(t, 1, 1, 1)
    if b and b ~= "" then GameTooltip:AddLine(b, 1, 0.82, 0, true) end
    GameTooltip:Show()
  end
  frame:HookScript("OnEnter", Show)
  frame:HookScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)
  return Show
end

--- Redraws a tooltip made by W.Tooltip if it is currently shown for `frame`.
function W.RefreshTooltip(frame, show)
  if not frame or not show or not GameTooltip or not GameTooltip:IsShown() then return end
  local owned = false
  if type(GameTooltip.IsOwned) == "function" then
    owned = GameTooltip:IsOwned(frame) and true or false
  elseif type(GameTooltip.GetOwner) == "function" then
    owned = GameTooltip:GetOwner() == frame
  end
  if owned then show(frame) end
end

--- InsetFrameTemplate panel, else a tooltip-style backdrop box.
function W.Inset(parent)
  local f, template = W.Make("Frame", parent, nil, "InsetFrameTemplate", "BackdropTemplate")
  if template ~= "InsetFrameTemplate" then Backdrop(f, 0.85) end
  return f
end

--- A gold GameFontNormal section header with its top-left corner at (`x`, `y`) in `parent`
--- (x defaults to 10). Returns the FontString; re-anchor it to move it.
function W.SectionHeader(parent, text, y, x)
  local fs = W.Text(parent, "GameFontNormal")
  fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x or 10, y or 0)
  fs:SetText(text or "")
  return fs
end

--- A thin horizontal rule (1 px of the white square at 25% white) across `parent` at `y`,
--- `inset` px (default 10) clear of either side. Returns the texture.
function W.Divider(parent, y, inset)
  inset = inset or 10
  local rule = parent:CreateTexture(nil, "ARTWORK")
  rule:SetTexture(W.WHITE8X8)
  rule:SetVertexColor(1, 1, 1, 0.25)
  rule:SetHeight(1)
  rule:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, y or 0)
  rule:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -inset, y or 0)
  return rule
end

--- UIPanelButtonTemplate (red Blizzard button). Disabled buttons still show tooltips.
function W.Button(parent, text, width, height)
  local btn, template = W.Make("Button", parent, nil, "UIPanelButtonTemplate")
  btn:SetSize(width or 80, height or 22)
  if not template then
    pcall(btn.SetNormalFontObject, btn, "GameFontNormal")
    pcall(btn.SetHighlightFontObject, btn, "GameFontHighlight")
    pcall(btn.SetDisabledFontObject, btn, "GameFontDisable")
  end
  btn:SetText(text or "")
  if btn.SetMotionScriptsWhileDisabled then pcall(btn.SetMotionScriptsWhileDisabled, btn, true) end
  return btn
end

--- A small texture button (e.g. the gear) with an additive hover glow.
function W.IconButton(parent, texturePath, size)
  size = size or 20
  local btn = CreateFrame("Button", nil, parent)
  btn:SetSize(size, size)
  btn:RegisterForClicks("LeftButtonUp")
  pcall(btn.SetNormalTexture, btn, texturePath)
  pcall(btn.SetPushedTexture, btn, texturePath)
  pcall(btn.SetHighlightTexture, btn, texturePath, "ADD")
  local pushed = btn.GetPushedTexture and btn:GetPushedTexture()
  if pushed then pushed:SetVertexColor(0.7, 0.7, 0.7, 1) end
  local hl = btn.GetHighlightTexture and btn:GetHighlightTexture()
  if hl then hl:SetAlpha(0.4) end
  return btn
end

-- The common hover: the white square at 18%, additive (always loadable, never a file path).
local function HoverSquare(btn)
  local hl = btn:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints(btn)
  hl:SetTexture(W.WHITE8X8)
  hl:SetVertexColor(1, 1, 1, 0.18)
  pcall(hl.SetBlendMode, hl, "ADD")
  return hl
end

-- True when `btn` already draws something on mouse-over (its highlight texture, or a
-- texture in its HIGHLIGHT layer).
local function HasHighlight(btn)
  if type(btn.GetHighlightTexture) == "function" then
    local ok, tex = pcall(btn.GetHighlightTexture, btn)
    if ok and tex then return true end
  end
  for _, region in ipairs({ btn:GetRegions() }) do
    if region.IsObjectType and region:IsObjectType("Texture") then
      local ok, layer = pcall(region.GetDrawLayer, region)
      if ok and layer == "HIGHLIGHT" then return true end
    end
  end
  return false
end

--- Gives `btn` a centred GameFontNormal glyph (e.g. "v") that dips 1px while pressed, and
--- the white-square hover unless it already has a highlight. No border, no backdrop.
function W.AddGlyph(btn, glyph)
  local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  fs:SetPoint("CENTER", btn, "CENTER", 0, 0)
  fs:SetText(glyph or "v")
  btn.glyph = fs
  if not HasHighlight(btn) then HoverSquare(btn) end
  btn:HookScript("OnMouseDown", function(self)
    self.glyph:SetPoint("CENTER", self, "CENTER", 1, -1)
  end)
  btn:HookScript("OnMouseUp", function(self)
    self.glyph:SetPoint("CENTER", self, "CENTER", 0, 0)
  end)
  return fs
end

--- A borderless button that is only a glyph (GameFontNormal) with the white-square hover.
function W.GlyphButton(parent, glyph, width, height)
  local btn = CreateFrame("Button", nil, parent)
  btn:SetSize(width or 24, height or 24)
  btn:RegisterForClicks("LeftButtonUp")
  W.AddGlyph(btn, glyph)
  return btn
end

--- A square action icon (host rows), 20px by default: the icon cropped to 0.08-0.92 inside a
--- 1px border (WHITE8x8 at 20% black), with the common additive mouse-over glow and a darker
--- icon while pressed. btn:SetDimmed(on) desaturates it at 40% alpha; the mouse stays on, so
--- its tooltip can still say why.
function W.SquareIcon(parent, texturePath, size)
  size = size or 20
  local btn = CreateFrame("Button", nil, parent)
  btn:SetSize(size, size)
  btn:RegisterForClicks("LeftButtonUp")

  local border = btn:CreateTexture(nil, "BACKGROUND")
  border:SetTexture(W.WHITE8X8)
  border:SetVertexColor(0, 0, 0, 0.2)
  border:SetAllPoints(btn)

  local icon = btn:CreateTexture(nil, "ARTWORK")
  icon:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
  icon:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
  btn.icon = icon
  local resolved = W.ApplyIconSpec(icon, texturePath)
  if type(texturePath) == "table" then
    W.ResolvedIcons[texturePath.label or "?"] = resolved or "label"
    if not resolved then
      icon:Hide()
      btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
      btn.label:SetPoint("CENTER")
      btn.label:SetText(texturePath.label or "?")
    end
  end

  -- Hover glow from the white square (always loadable) instead of a raw file path.
  HoverSquare(btn)

  btn:HookScript("OnMouseDown", function(self)
    if not self.dimmed then self.icon:SetVertexColor(0.7, 0.7, 0.7, 1) end
  end)
  btn:HookScript("OnMouseUp", function(self) self.icon:SetVertexColor(1, 1, 1, 1) end)

  function btn:SetDimmed(on)
    self.dimmed = on and true or false
    pcall(self.icon.SetDesaturated, self.icon, self.dimmed)
    self:SetAlpha(self.dimmed and 0.4 or 1)
  end

  return btn
end

--- UICheckButtonTemplate with our own GameFontHighlight label (clickable too).
--- Set cb.OnValueChanged = function(on) end; cb:SetValue(on) never fires it. With
--- `wrapWidth` the label wraps onto more lines at that width.
function W.Check(parent, label, wrapWidth)
  local cb, template = W.Make("CheckButton", parent, nil, "UICheckButtonTemplate")
  cb:SetSize(24, 24)
  if not template then
    -- No template: a round box so the control is still visible.
    local off = W.Dot(cb, 16, "BACKGROUND")
    off:SetPoint("CENTER")
    W.Tint(off, { 0.1, 0.1, 0.12 }, 1)
    local on = W.Dot(cb, 10)
    on:SetPoint("CENTER")
    W.Tint(on, NS.Theme.accent, 1)
    pcall(cb.SetCheckedTexture, cb, on)
  end
  local own = cb.text or cb.Text
  if own and own.SetText then own:SetText("") end

  cb.label = W.Text(cb, "GameFontHighlight")
  cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 1)
  if wrapWidth then
    cb.label:SetWidth(wrapWidth)
    cb.label:SetWordWrap(true)
  end
  cb.label:SetText(label or "")
  local labelWidth = cb.label:GetStringWidth() or 0
  if wrapWidth then labelWidth = math.min(labelWidth, wrapWidth) end
  cb:SetHitRectInsets(0, -(labelWidth + 6), 0, 0)

  cb:SetScript("OnClick", function(self)
    local on = self:GetChecked() and true or false
    W.Sound(on and "IG_MAINMENU_OPTION_CHECKBOX_ON" or "IG_MAINMENU_OPTION_CHECKBOX_OFF")
    if self.OnValueChanged then self.OnValueChanged(on) end
  end)

  function cb:SetValue(on) self:SetChecked(on and true or false) end

  return cb
end

--- SearchBoxTemplate (magnifier + clear button), else InputBoxTemplate.
function W.SearchBox(parent, placeholder)
  local box = W.Make("EditBox", parent, nil, "SearchBoxTemplate", "InputBoxTemplate")
  box:SetHeight(20)
  box:SetAutoFocus(false)
  if box.Instructions and placeholder then box.Instructions:SetText(placeholder) end
  box:HookScript("OnEnterPressed", function(self) self:ClearFocus() end)
  box:HookScript("OnEscapePressed", function(self) self:ClearFocus() end)
  return box
end

--- InputBoxTemplate single-line box. Its art sits 5px left of the box; anchor accordingly.
function W.InputBox(parent, width, height)
  local box, template = W.Make("EditBox", parent, nil, "InputBoxTemplate", "BackdropTemplate")
  box:SetSize(width or 120, height or 20)
  box:SetAutoFocus(false)
  if template ~= "InputBoxTemplate" then
    Backdrop(box, 0.9)
    box:SetFontObject("GameFontHighlightSmall")
    box:SetTextInsets(6, 6, 0, 0)
  end
  box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  box:HookScript("OnEscapePressed", function(self) self:ClearFocus() end)
  return box
end

-- The slim scroll thumb: two half-circle caps and a bar between them, all 40% white, so it
-- reads as a rounded pill without overlapping (overlaps would double the alpha).
local function Thumb(parent)
  local thumb = CreateFrame("Frame", nil, parent)
  thumb:SetWidth(6)
  local capTop = thumb:CreateTexture(nil, "OVERLAY")
  W.SetSmoothTexture(capTop, W.CIRCLE)
  capTop:SetTexCoord(0, 1, 0, 0.5)
  capTop:SetSize(6, 3)
  capTop:SetPoint("TOP", thumb, "TOP", 0, 0)
  local capBottom = thumb:CreateTexture(nil, "OVERLAY")
  W.SetSmoothTexture(capBottom, W.CIRCLE)
  capBottom:SetTexCoord(0, 1, 0.5, 1)
  capBottom:SetSize(6, 3)
  capBottom:SetPoint("BOTTOM", thumb, "BOTTOM", 0, 0)
  local bar = thumb:CreateTexture(nil, "OVERLAY")
  bar:SetTexture(W.WHITE8X8)
  bar:SetPoint("TOPLEFT", capTop, "BOTTOMLEFT", 0, 0)
  bar:SetPoint("BOTTOMRIGHT", capBottom, "TOPRIGHT", 0, 0)
  for _, tex in ipairs({ capTop, capBottom, bar }) do tex:SetVertexColor(1, 1, 1, 0.4) end
  thumb:Hide()
  return thumb
end

--- A pooled scroll list: fixed-height rows built once by rowBuilder(row), which sets
--- row.Update(item). SetItems(items) / Refresh() redraw the visible rows; the mouse wheel
--- scrolls; a slim rounded thumb shows the position.
function W.List(parent, rowHeight, rowBuilder)
  local list = CreateFrame("Frame", nil, parent)
  rowHeight = rowHeight or 20
  list.items, list.rows, list.offset = {}, {}, 0

  local thumb = Thumb(list)

  local function VisibleRows()
    return math.max(1, math.floor((list:GetHeight() or rowHeight) / rowHeight))
  end

  local function MaxOffset()
    return math.max(0, #list.items - VisibleRows())
  end

  function list:Refresh()
    local visible = VisibleRows()
    list.offset = math.max(0, math.min(list.offset, MaxOffset()))
    for i = 1, math.max(visible, #list.rows) do
      local row = list.rows[i]
      if not row and i <= visible then
        row = CreateFrame("Button", nil, list)
        row:SetHeight(rowHeight)
        row:SetPoint("TOPLEFT", list, "TOPLEFT", 0, -(i - 1) * rowHeight)
        row:SetPoint("RIGHT", list, "RIGHT", -10, 0)
        row:RegisterForClicks("LeftButtonUp")
        if rowBuilder then rowBuilder(row) end
        list.rows[i] = row
      end
      if row then
        local item = (i <= visible) and list.items[i + list.offset] or nil
        if item then
          row:Show()
          if row.Update then row.Update(item) end
        else
          row:Hide()
        end
      end
    end

    local total = #list.items
    local scrollable = total > visible
    thumb:SetShown(scrollable)
    if scrollable then
      local trackHeight = list:GetHeight() or 0
      local thumbHeight = math.max(18, trackHeight * (visible / total))
      local pos = list.offset / (total - visible)
      thumb:ClearAllPoints()
      thumb:SetHeight(thumbHeight)
      thumb:SetPoint("TOPRIGHT", list, "TOPRIGHT", -1, -pos * (trackHeight - thumbHeight))
    end
  end

  function list:SetItems(newItems)
    list.items = newItems or {}
    list:Refresh()
  end

  --- Scrolls just enough to bring item `index` into view.
  function list:ScrollTo(index)
    if not index then return end
    local visible = VisibleRows()
    if index <= list.offset then
      list.offset = index - 1
    elseif index > list.offset + visible then
      list.offset = index - visible
    end
    list:Refresh()
  end

  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(self, delta)
    self.offset = math.max(0, math.min(MaxOffset(), self.offset - delta))
    self:Refresh()
  end)
  list:SetScript("OnSizeChanged", function(self) self:Refresh() end)

  return list
end

local SCROLL_STEP = 40

--- A vertical scroll area for content taller than its frame. UIPanelScrollFrameTemplate
--- (the native scrollbar, hidden while everything fits; it needs a global `name`) when the
--- client has it, else a plain ScrollFrame with mouse-wheel scrolling and the slim thumb.
--- area.content is the scroll child and follows the area's width; area:SetContentHeight(h)
--- sizes it, area:ScrollToTop() resets it. Leave area.barSpace free right of the area for
--- the scrollbar.
function W.ScrollArea(parent, name)
  local area, template = W.Make("ScrollFrame", parent, name, "UIPanelScrollFrameTemplate")
  local bar = template and (area.ScrollBar or (name and _G[name .. "ScrollBar"])) or nil
  if template and not bar then
    -- Half-built template: start over with a plain frame.
    area:Hide()
    area = CreateFrame("ScrollFrame", nil, parent)
  end

  local content = CreateFrame("Frame", nil, area)
  content:SetSize(math.max(1, area:GetWidth() or 1), 1)
  area:SetScrollChild(content)
  area.content = content
  local function SyncWidth(width)
    width = width or area:GetWidth() or 0
    if width > 1 then content:SetWidth(width) end
  end
  area:HookScript("OnSizeChanged", function(_, width) SyncWidth(width) end)
  area:HookScript("OnShow", function() SyncWidth() end)
  area:EnableMouseWheel(true)

  local Update = function() end
  if bar then
    area.native = true
    area.barSpace = 26
    area.scrollBarHideable = true -- ScrollFrame_OnScrollRangeChanged hides the bar at range 0
    bar.scrollStep = SCROLL_STEP
    bar:Hide()
  else
    area.native = false
    area.barSpace = 8
    -- Parented outside the scroll frame (which clips), in the space left for it.
    local thumb = Thumb(parent)
    Update = function()
      local range = area:GetVerticalScrollRange() or 0
      local height = area:GetHeight() or 0
      local shown = range > 0.5 and height > 0 and area:IsShown()
      thumb:SetShown(shown)
      if not shown then return end
      local thumbHeight = math.max(18, height * height / (height + range))
      local pos = math.min(1, (area:GetVerticalScroll() or 0) / range)
      thumb:ClearAllPoints()
      thumb:SetHeight(thumbHeight)
      thumb:SetPoint("TOPLEFT", area, "TOPRIGHT", 2, -pos * (height - thumbHeight))
    end
    area:SetScript("OnMouseWheel", function(self, delta)
      local range = self:GetVerticalScrollRange() or 0
      self:SetVerticalScroll(math.max(0, math.min(range, (self:GetVerticalScroll() or 0) - delta * SCROLL_STEP)))
      Update()
    end)
    area:SetScript("OnScrollRangeChanged", function(self)
      local range = self:GetVerticalScrollRange() or 0
      if (self:GetVerticalScroll() or 0) > range then self:SetVerticalScroll(range) end
      Update()
    end)
    area:HookScript("OnSizeChanged", function() Update() end)
    area:HookScript("OnShow", function() Update() end)
    area:HookScript("OnHide", function() thumb:Hide() end)
  end

  function area:SetContentHeight(height)
    SyncWidth()
    content:SetHeight(math.max(1, height or 1))
    if self.UpdateScrollChildRect then pcall(self.UpdateScrollChildRect, self) end
    Update()
  end

  function area:ScrollToTop()
    if bar then pcall(bar.SetValue, bar, 0) end
    self:SetVerticalScroll(0)
    Update()
  end

  return area
end

-- Map reveal tiles ------------------------------------------------------------------------------
-- The base map art is the undiscovered look; discovered areas are overlay pieces drawn on
-- top. Core's NS.Reveal hands the UI every piece of a map (what this character explored and
-- the static data for the rest) already cut into tiles; the UI only draws them. Without it
-- (Core not loaded yet) the pieces the game reports as explored are cut here and nothing
-- else is drawn. A tile spec is { fileID, x, y, pixelW, pixelH, fileW, fileH }: its top-left
-- corner in art-layer pixels, the size it is drawn at and the size of the file holding it.

local REVEAL_CELL = 256 -- overlay files cover at most 256x256 px of the art layer

-- The file a tile `px` wide lives in is padded up to a power of two, 16 px at the least.
local function PaddedFileSize(px)
  local size = 16
  while size < px do size = size + size end
  return size
end

--- Cuts one piece { x, y, w, h, ids } into tile specs: REVEAL_CELL squares from its top-left
--- corner, the last row and column trimmed to what remains, ids listed row by row.
function W.CutRevealPiece(piece)
  local specs = {}
  if type(piece) ~= "table" or type(piece.ids) ~= "table" then return specs end
  local px, py = tonumber(piece.x), tonumber(piece.y)
  local width, height = tonumber(piece.w), tonumber(piece.h)
  if not (px and py and width and height) or width <= 0 or height <= 0 then return specs end
  local n = 0
  local top = 0
  while top < height do
    local drawH = math.min(REVEAL_CELL, height - top)
    local left = 0
    while left < width do
      n = n + 1
      local drawW = math.min(REVEAL_CELL, width - left)
      local fileID = tonumber(piece.ids[n])
      if fileID then
        specs[#specs + 1] = {
          fileID = fileID, x = px + left, y = py + top, pixelW = drawW, pixelH = drawH,
          fileW = PaddedFileSize(drawW), fileH = PaddedFileSize(drawH),
        }
      end
      left = left + REVEAL_CELL
    end
    top = top + REVEAL_CELL
  end
  return specs
end

-- Only what the game says this character explored (the stand-in while NS.Reveal is absent).
local function ExploredTiles(mapID, out)
  local api = C_MapExplorationInfo
  if not api or type(api.GetExploredMapTextures) ~= "function" then return end
  local ok, pieces = pcall(api.GetExploredMapTextures, mapID)
  if not ok or type(pieces) ~= "table" then return end
  for _, info in ipairs(pieces) do
    if type(info) == "table" and not info.isShownByMouseOver then
      local tiles = W.CutRevealPiece({ x = info.offsetX, y = info.offsetY, w = info.textureWidth,
        h = info.textureHeight, ids = info.fileDataIDs })
      for _, spec in ipairs(tiles) do out[#out + 1] = spec end
    end
  end
end

--- Every reveal tile spec for `mapID`: NS.Reveal.Pieces + NS.Reveal.TileSpecs when Core has
--- them, else the explored pieces only.
function W.RevealTiles(mapID)
  local out = {}
  if not mapID then return out end
  local R = NS.Reveal
  if type(R) == "table" and type(R.Pieces) == "function" and type(R.TileSpecs) == "function" then
    local ok, pieces = pcall(R.Pieces, mapID)
    if not ok or type(pieces) ~= "table" then return out end
    for _, piece in ipairs(pieces) do
      local okTiles, tiles = pcall(R.TileSpecs, piece)
      if okTiles and type(tiles) == "table" then
        for _, spec in ipairs(tiles) do out[#out + 1] = spec end
      end
    end
    return out
  end
  ExploredTiles(mapID, out)
  return out
end

--- Draws tile `spec` with `tex` on `layer` (art-layer pixel space). False on a bad spec.
function W.PlaceRevealTile(tex, layer, spec)
  local fileID = type(spec) == "table" and tonumber(spec.fileID)
  if fileID and W.BAD_FILE_IDS[fileID] then fileID = nil end -- never load a known-bad file
  local x, y = fileID and tonumber(spec.x), fileID and tonumber(spec.y)
  local w, h = fileID and tonumber(spec.pixelW), fileID and tonumber(spec.pixelH)
  if not (fileID and x and y and w and h) or w <= 0 or h <= 0 then
    tex:Hide()
    return false
  end
  local fw, fh = tonumber(spec.fileW) or w, tonumber(spec.fileH) or h
  tex:SetSize(w, h)
  tex:SetTexCoord(0, math.min(1, w / fw), 0, math.min(1, h / fh))
  tex:ClearAllPoints()
  tex:SetPoint("TOPLEFT", layer, "TOPLEFT", x, -y)
  tex:SetShown(W.SetSmoothTexture(tex, fileID))
  return true
end

-- Slider with a number box -----------------------------------------------------------------
-- "Label" above a slider, then a numeric InputBoxTemplate box and a suffix ("%"). The slider
-- is the game's MinimalSliderWithSteppersTemplate (driven through its Init API and value
-- callback), else UISliderTemplate, each created in pcall; when neither builds, a -/+
-- stepper around the box stands in. Dragging updates the box at once and applies at most
-- once per APPLY_THROTTLE seconds, then the final value on mouse-up; a typed number is
-- clamped and snapped to the step on Enter or when the box loses focus.

local APPLY_THROTTLE = 0.1
local SLIDER_W = 170
local BOX_W = 44

-- A MinimalSliderWithSteppersTemplate frame, initialised; nil when the template or its
-- mixin is missing or Init fails.
local function MinimalSlider(row, value, minV, maxV, step)
  if type(MinimalSliderWithSteppersMixin) ~= "table" then return nil end
  local ok, frame = pcall(CreateFrame, "Frame", nil, row, "MinimalSliderWithSteppersTemplate")
  if not ok or not frame then return nil end
  local slider = frame.Slider
  local steps = math.max(1, math.floor((maxV - minV) / step + 0.5))
  if not (slider and slider.GetValue and type(frame.Init) == "function")
    or not pcall(frame.Init, frame, value, minV, maxV, steps, {}) then
    frame:Hide()
    return nil
  end
  frame:SetSize(SLIDER_W, 20)
  return frame, slider
end

-- A UISliderTemplate slider; nil when the template is missing or has no thumb.
local function ClassicSlider(row, value, minV, maxV, step)
  local ok, slider = pcall(CreateFrame, "Slider", nil, row, "UISliderTemplate")
  if not ok or not slider then return nil end
  local thumb = slider.GetThumbTexture and slider:GetThumbTexture()
  if not thumb then
    slider:Hide()
    return nil
  end
  pcall(slider.SetOrientation, slider, "HORIZONTAL")
  slider:SetSize(SLIDER_W - 20, 17)
  slider:SetMinMaxValues(minV, maxV)
  slider:SetValueStep(step)
  slider:SetValue(value)
  return slider, slider
end

--- opts: { min, max, step, label, suffix ("%"), tooltip, get = function() -> value,
--- onChange = function(value) } (called with every applied value). Returns a frame `row`
--- (about 40 px tall, anchor it by its TOPLEFT): row:SetValue(v) shows a value without
--- applying it, row:GetValue(), row:SetEnabled(on) greys the whole row out; row.kind is
--- the slider template used, or "stepper".
function W.SliderWithInput(parent, opts)
  opts = opts or {}
  local minV, maxV = tonumber(opts.min) or 0, tonumber(opts.max) or 100
  local step = tonumber(opts.step) or 1
  if step <= 0 then step = 1 end

  local function Snap(v)
    v = tonumber(v) or minV
    v = minV + math.floor((v - minV) / step + 0.5) * step
    return math.max(minV, math.min(maxV, v))
  end

  local current = Snap(opts.get and opts.get() or minV)
  local applied = current
  local enabled = true
  local syncing = false

  local row = CreateFrame("Frame", nil, parent)
  row:SetSize(SLIDER_W + 12 + BOX_W + 24, 40)

  local label = W.Text(row, "GameFontHighlight")
  label:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
  label:SetText(opts.label or "")
  row.label = label

  local holder, slider = MinimalSlider(row, current, minV, maxV, step)
  row.kind = holder and "MinimalSliderWithSteppersTemplate" or nil
  if not holder then
    holder, slider = ClassicSlider(row, current, minV, maxV, step)
    row.kind = holder and "UISliderTemplate" or "stepper"
  end
  if slider then pcall(slider.SetObeyStepOnDrag, slider, true) end

  local box = W.InputBox(row, BOX_W, 20)
  box:SetMaxLetters(#tostring(math.floor(maxV)))
  pcall(box.SetNumeric, box, true)
  pcall(box.SetJustifyH, box, "CENTER")
  row.box = box

  local minus, plus
  if holder then
    holder:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -18)
    -- InputBoxTemplate draws its border 5 px left of the box.
    box:SetPoint("LEFT", holder, "RIGHT", 12, 0)
  else
    minus = W.Button(row, "-", 24, 20)
    minus:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -18)
    box:SetPoint("LEFT", minus, "RIGHT", 8, 0)
    plus = W.Button(row, "+", 24, 20)
    plus:SetPoint("LEFT", box, "RIGHT", 4, 0)
  end

  local suffix = W.Text(row, "GameFontHighlight")
  suffix:SetPoint("LEFT", plus or box, "RIGHT", 3, 0)
  suffix:SetText(opts.suffix or "")

  local function ShowBox()
    if box:GetText() ~= tostring(current) then box:SetText(tostring(current)) end
  end

  local function ShowSlider()
    if not holder then
      minus:SetEnabled(enabled and current > minV)
      plus:SetEnabled(enabled and current < maxV)
      return
    end
    syncing = true
    if holder ~= slider and type(holder.SetValue) == "function" then
      pcall(holder.SetValue, holder, current)
    else
      pcall(slider.SetValue, slider, current)
    end
    syncing = false
  end

  -- Applying ------------------------------------------------------------------------------
  local lastApply, pending = 0, false
  local function ApplyNow()
    pending = false
    lastApply = GetTime()
    if current == applied then return end
    applied = current
    if opts.onChange then opts.onChange(current) end
  end
  local function ApplySoon()
    local wait = APPLY_THROTTLE - (GetTime() - lastApply)
    if wait <= 0 or not (C_Timer and C_Timer.After) then
      ApplyNow()
    elseif not pending then
      pending = true
      C_Timer.After(wait, function() if pending then ApplyNow() end end)
    end
  end

  -- The slider moved (drag, click or a stepper): the box follows, the value applies soon.
  local function OnSliderValue(value)
    if syncing or not enabled then return end
    local v = Snap(value)
    if v == current then return end
    current = v
    ShowBox()
    ApplySoon()
  end
  local event = type(MinimalSliderWithSteppersMixin) == "table" and type(MinimalSliderWithSteppersMixin.Event) == "table"
    and MinimalSliderWithSteppersMixin.Event.OnValueChanged
  if holder and holder ~= slider and type(holder.RegisterCallback) == "function" and event then
    holder:RegisterCallback(event, function(_, value) OnSliderValue(value) end, row)
  elseif slider then
    slider:HookScript("OnValueChanged", function(_, value) OnSliderValue(value) end)
  end
  local dragging = false
  if slider then
    slider:HookScript("OnMouseDown", function() dragging = enabled end)
    slider:HookScript("OnMouseUp", function()
      dragging = false
      if enabled then ApplyNow() end
    end)
  end

  -- Typed values -------------------------------------------------------------------------
  local function Commit()
    local n = tonumber(box:GetText())
    if n and enabled then
      current = Snap(n)
      ShowSlider()
    end
    ShowBox()
    ApplyNow()
  end
  box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEditFocusLost", function(self)
    pcall(self.HighlightText, self, 0, 0)
    Commit()
  end)
  box:SetScript("OnEscapePressed", function(self)
    self:SetText(tostring(current))
    self:ClearFocus()
  end)

  if minus then
    local function Step(delta)
      if not enabled then return end
      current = Snap(current + delta)
      ShowBox()
      ShowSlider()
      W.Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
      ApplyNow()
    end
    minus:SetScript("OnClick", function() Step(-step) end)
    plus:SetScript("OnClick", function() Step(step) end)
  end

  if opts.tooltip then
    for _, f in ipairs({ slider or false, box, minus or false, plus or false }) do
      if f then W.Tooltip(f, opts.label, opts.tooltip) end
    end
  end

  -- API -----------------------------------------------------------------------------------
  function row:SetValue(v)
    if dragging or pending then return end -- a value still on its way out wins
    current = Snap(v)
    applied = current
    pending = false
    if not box:HasFocus() then ShowBox() end
    ShowSlider()
  end

  function row:GetValue() return current end

  --- Fits the row to `width` px: the slider takes what the number box and suffix leave.
  function row:SetLayoutWidth(width)
    width = tonumber(width) or 0
    if width <= 1 then return end
    local sliderW = math.max(80, math.floor(width - 12 - BOX_W - 24))
    if holder and holder ~= slider then
      holder:SetWidth(sliderW)
    elseif holder then
      slider:SetWidth(sliderW - 20)
    end
    self:SetWidth(width)
  end

  function row:SetEnabled(on)
    enabled = on and true or false
    local c = enabled and 1 or 0.5
    label:SetTextColor(c, c, c)
    suffix:SetTextColor(c, c, c)
    box:SetTextColor(c, c, c)
    if not enabled and box:HasFocus() then
      box:SetText(tostring(current))
      box:ClearFocus()
    end
    pcall(box.SetEnabled, box, enabled)
    if holder then
      -- The stepper template's own SetEnabled also minds its arrows at the range's ends.
      if holder ~= slider and type(holder.SetEnabled) == "function" then
        pcall(holder.SetEnabled, holder, enabled)
      else
        for _, b in ipairs({ holder.Back or false, holder.Forward or false }) do
          if b and b.SetEnabled then pcall(b.SetEnabled, b, enabled) end
        end
      end
      pcall(slider.SetEnabled, slider, enabled)
      holder:SetAlpha(enabled and 1 or 0.5)
    end
    ShowSlider()
  end

  ShowBox()
  return row
end
