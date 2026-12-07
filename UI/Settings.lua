local ADDON, NS = ...

-- Settings pane: replaces the sidebar contents (spec 6). Saves to NS.db on change. The title
-- and Back button stay put; the controls sit in a scroll area filling the pane between them
-- and the About block, so the compact window's shorter sidebar scrolls instead of cutting the
-- tip controls off. The controls are a declarative list of rows (section headers with their
-- rules, checkboxes, the opacity slider, the whisper box, grey text lines, the tip box) laid
-- out top to bottom by one pass that measures each row at the current width, so the spacing
-- is computed, never tuned per row. The About block (a faint rule, name and version, author;
-- the credits in the author line's tooltip) is pinned to the pane's bottom in both window
-- sizes. The content's width is set here from the pane's own width on every layout, so it
-- never depends on the scroll frame having been sized while hidden (the compact window's
-- first open of the pane showed nothing).
NS.Settings = NS.Settings or {}

local W = NS.Widgets

local AREA_TOP = 36       -- the scroll area starts under the title
local AREA_PAD = 4        -- the scroll area's inset from the pane
local PAD = 10            -- content margin left and right, and the room under a section's rule
local TOP_PAD = 6         -- above the first section
local BOTTOM_PAD = 10     -- under the last row
local ROW_GAP = 6         -- between the rows of a section
local SECTION_GAP = 14    -- between sections
local RULE_GAP = 4        -- a section header's text to its rule
local CHECK = 24          -- UICheckButtonTemplate frame size
local BOX_ART = 3         -- the template draws its box about 3 px inside that frame
local LABEL_GAP = 4       -- the drawn box to its label
local LABEL_DROP = 5      -- a label's first line sits centred on the box
local INDENT = 16         -- a dependent control under its checkbox
local CHECK_X = PAD - BOX_ART  -- the drawn box lines up with the section header
local WHISPER_LINES = 3   -- the template box shows at least this many lines
local WHISPER_INSET_X, WHISPER_INSET_Y = 8, 7
local INPUT_H = 20
local INPUT_ART = 5       -- InputBoxTemplate draws its border 5 px left of the box
local TIP_INSET = 6       -- px between the tip box's text and its right border
local ABOUT_H = 46        -- the pinned About block, its rule included
local ABOUT_ALPHA = 0.7
local MAGE_TEAL = "|cff69ccf0"
local DEFAULT_TIP = "I'll tip you on arrival!"
-- The Preview line fills the template with these and the current tip.
local SAMPLE_HOST = { name = "Jaina", full = "Jaina" }
local SAMPLE_DEST = { town = "Goldshire", zone = "Elwynn Forest" }

-- Read on every use: the pane may be built before or after the saved variables load.
local function DB()
  return NS.db or NS.DEFAULTS
end

-- The whisper template shown in the box: the one in use (NS.WhisperTemplate: an untouched
-- earlier default reads as the current default), else the saved one, else the default.
local function WhisperText()
  if type(NS.WhisperTemplate) == "function" then
    local ok, text = pcall(NS.WhisperTemplate)
    if ok and type(text) == "string" then return text end
  end
  local text = DB().whisper
  if type(text) ~= "string" then text = NS.DEFAULTS.whisper end
  return text
end

-- The tip line's text: the saved one (even blank), else the default.
local function TipText()
  local text = DB().tipText
  if type(text) ~= "string" then text = (NS.DEFAULTS and NS.DEFAULTS.tipText) or DEFAULT_TIP end
  return text
end

-- A FontString's measured height, else `fallback` while the font cannot be measured yet.
local function TextHeight(fs, fallback)
  local h = fs:GetStringHeight() or 0
  if h <= 0 then return fallback end
  return math.ceil(h)
end

-- Re-anchors `region` by its top-left corner at (x, y) in `parent`.
local function PlaceAt(region, parent, x, y)
  region:ClearAllPoints()
  region:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
end

--- Builds the settings pane inside `parent` (an InsetFrameTemplate box).
function NS.Settings.Create(parent)
  local frame = CreateFrame("Frame", nil, parent)
  frame:SetAllPoints(parent)

  local title = W.Text(frame, "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", frame, "TOPLEFT", AREA_PAD + PAD, -12)
  title:SetText("Settings")

  local backBtn = W.Button(frame, "Back", 70, 22)
  backBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)
  backBtn:SetScript("OnClick", function()
    if NS.Settings.OnBack then NS.Settings.OnBack() end
  end)

  -- Scroll area: the pane between the title and Back and the About block, in either window
  -- layout. The scrollbar's room on the right is only taken while the controls overflow.
  local area = W.ScrollArea(frame, "InnlightSettingsScroll")
  local content = area.content
  local contentH = 0

  local function BarSpace()
    return area.barShown and (area.barSpace or 0) or 0
  end

  local function PlaceArea()
    area:ClearAllPoints()
    area:SetPoint("TOPLEFT", frame, "TOPLEFT", AREA_PAD, -AREA_TOP)
    area:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -(AREA_PAD + BarSpace()), AREA_PAD + ABOUT_H)
  end

  -- The pane's height between the title and the About block, from the pane itself (the
  -- scroll frame may not have been sized yet while hidden).
  local function AreaHeight()
    local h = area:GetHeight() or 0
    if h <= 1 then h = (frame:GetHeight() or 0) - AREA_TOP - AREA_PAD - ABOUT_H end
    return h
  end

  -- The content's width: the scroll frame's, else the pane's less the margins and the bar.
  local function ContentWidth()
    local w = area:GetWidth() or 0
    if w <= 1 then w = (frame:GetWidth() or 0) - AREA_PAD - AREA_PAD - BarSpace() end
    return w
  end

  local function FitBar()
    local height = AreaHeight()
    local need = height > 1 and contentH > height + 0.5
    if need ~= (area.barShown or false) then
      area.barShown = need
      PlaceArea()
    end
  end
  area:HookScript("OnSizeChanged", FitBar)
  PlaceArea()

  -- Network calls -------------------------------------------------------------------------
  -- Pushes the saved sharing settings to the network (Core's ApplySettings when it has one).
  local function ApplyNetwork()
    local net = NS.Network
    if net and type(net.ApplySettings) == "function" then net.ApplySettings() end
    NS.Events:Fire("NETWORK_STATUS")
  end

  -- Sharing on or off: Core's SetShare, else the older SetOpen, else every setting at once.
  local function ApplyShare(on)
    local net = NS.Network
    if net and type(net.SetShare) == "function" then
      net.SetShare(on)
      NS.Events:Fire("NETWORK_STATUS")
    elseif net and type(net.SetOpen) == "function" then
      net.SetOpen(on)
      NS.Events:Fire("NETWORK_STATUS")
    else
      ApplyNetwork()
    end
  end

  -- "Spot opacity": the discs' resting opacity, 20% to 100% in 5% steps.
  local OPACITY_MIN, OPACITY_MAX, OPACITY_STEP = 20, 100, 5
  local function Percent()
    local a = tonumber(DB().worldMapSpotAlpha) or tonumber(NS.DEFAULTS.worldMapSpotAlpha) or 0.6
    local pct = math.floor(a * 100 / OPACITY_STEP + 0.5) * OPACITY_STEP
    return math.max(OPACITY_MIN, math.min(OPACITY_MAX, pct))
  end
  local RefreshOpacity = function() end -- the slider row's, once built

  -- The rows, top to bottom ---------------------------------------------------------------
  -- kind "section" (text), "check" (label, get, set, tip), "slider" (opts, indent),
  -- "whisper" (the template box), "text" (a grey wrapping line: id, text), "tip" (label).
  local ROWS = {
    { kind = "section", text = "Liminal Network" },
    { kind = "check", label = "Show me as available on the Liminal Network",
      get = function() return DB().shareLocation end,
      set = function(on)
        DB().shareLocation = on
        ApplyShare(on)
      end,
      tip = "While you rest at an inn or in a city, other Liminal Network players see you on their "
        .. "map and a mage can request passage to you. Turn it off to stay off the list." },
    { kind = "check", label = "Friends & guild only",
      get = function() return DB().friendsOnly end,
      set = function(on)
        DB().friendsOnly = on
        ApplyNetwork()
      end,
      tip = "Only friends and guildmates see your listing." },
    { kind = "check", label = "Ask me before a network mage joins my party",
      get = function() return DB().confirmVisitors end,
      set = function(on)
        DB().confirmVisitors = on
        ApplyNetwork()
      end,
      tip = "When off, a mage who requests passage is invited to your party automatically. "
        .. "When on, you get a popup first." },

    { kind = "section", text = "Travel" },
    { kind = "whisper" },
    -- "Preview: Hi Jaina! Could you ... Goldshire ...? I'll tip you on arrival!" (wraps).
    { kind = "text", id = "preview" },
    { kind = "text", id = "legend", text = "Placeholders: {name}  {town}  {zone}  {tip}" },
    { kind = "tip", label = "Tip text" },
    { kind = "text", id = "tipHint", text = "Inserted where your whisper template says {tip}. "
      .. "Leave it empty for no tip text, or remove the {tip} marker." },
    { kind = "check", label = "Leave the party after I arrive",
      get = function() return DB().leavePartyAfterTrip end,
      set = function(on)
        DB().leavePartyAfterTrip = on
      end,
      tip = "Once the Scroll of Liminal Passage has brought you to a host, Innlight leaves their "
        .. "party for you." },

    { kind = "section", text = "Map" },
    { kind = "check", label = "Show inn spots on the world map",
      get = function() return DB().worldMapSpots ~= false end,
      set = function(on)
        if NS.WorldMapPins and NS.WorldMapPins.SetEnabled then
          NS.WorldMapPins.SetEnabled(on)
        else
          DB().worldMapSpots = on
        end
        RefreshOpacity()
      end,
      tip = "Our inn spots on the game's own world map (on by default), slightly see-through until "
        .. "you point at them. Click one to open the compact window on that place and search it. "
        .. "The button in the map's corner turns them on and off too." },
    -- "Spot opacity" over a slider and a "80 %" number box (W.SliderWithInput), applied to
    -- the open world map as it moves; greyed out while the spots are off.
    { kind = "slider", indent = INDENT, opts = {
      min = OPACITY_MIN, max = OPACITY_MAX, step = OPACITY_STEP,
      label = "Spot opacity", suffix = "%", get = Percent,
      tooltip = "How visible the inn spots on the world map are until you point at them.",
      onChange = function(pct)
        if NS.WorldMapPins and NS.WorldMapPins.SetAlpha then NS.WorldMapPins.SetAlpha(pct / 100) end
        -- Stored as set: WorldMapPins.SetAlpha may round to its own step.
        DB().worldMapSpotAlpha = pct / 100
      end,
    } },
    { kind = "check", label = "Show me on the map",
      get = function() return DB().showSelf end,
      set = function(on)
        DB().showSelf = on
        if NS.MapView and NS.MapView.Refresh then NS.MapView:Refresh() end
      end },
    -- Off by default: every inn is offered. Places where players were found always stay.
    { kind = "check", label = "Hide the other faction's inns",
      get = function() return DB().hideOtherFaction == true end,
      set = function(on)
        if NS.Model and NS.Model.SetHideOtherFaction then
          -- Saves db.hideOtherFaction and fires FACTION_FILTER_CHANGED: the place list and
          -- both maps rebuild on it.
          NS.Model.SetHideOtherFaction(on)
        else
          DB().hideOtherFaction = on
        end
      end,
      tip = "The other faction's towns and capitals, and zones with no other inn, disappear from "
        .. "the Zones list, the search suggestions and the \"?\" markers on both maps. Places where "
        .. "players were found always stay." },
    { kind = "check", label = "Show the Liminal Network list",
      get = function() return DB().showOnlineList ~= false end,
      set = function(on)
        DB().showOnlineList = on
        if NS.ListView and NS.ListView.Refresh then NS.ListView.Refresh() end
      end,
      tip = "Lists every place where a Liminal Network player is resting right now, even when you "
        .. "have not searched for it. Map pins are always shown." },
    { kind = "check", label = "Show minimap button",
      get = function() return not (type(DB().minimap) == "table" and DB().minimap.hide) end,
      set = function(on)
        if NS.MinimapButton and NS.MinimapButton.SetShown then
          pcall(NS.MinimapButton.SetShown, on)
        else
          if type(DB().minimap) ~= "table" then DB().minimap = {} end
          DB().minimap.hide = not on
        end
      end,
      tip = "Left-click opens Innlight, right-click switches between the compact and the full "
        .. "window. Also /inn minimap." },
  }

  -- Row kinds: build(row) once; measure(row, width) -> the row's height at a content width
  -- (fitting widths and wraps on the way); place(row, y) anchors it with its top at y.
  local checks, byId = {}, {}
  local whisperEdit, tipTextEdit
  local KINDS = {}

  -- A gold header and the thin rule under it.
  KINDS.section = {
    build = function(row)
      row.header = W.SectionHeader(content, row.text, 0, PAD)
      row.rule = W.Divider(content, 0, PAD)
    end,
    measure = function(row)
      row.textH = TextHeight(row.header, 14)
      return row.textH + RULE_GAP + 1
    end,
    place = function(row, y)
      PlaceAt(row.header, content, PAD, y)
      local ruleY = y - row.textH - RULE_GAP
      row.rule:ClearAllPoints()
      row.rule:SetPoint("TOPLEFT", content, "TOPLEFT", PAD, ruleY)
      row.rule:SetPoint("TOPRIGHT", content, "TOPRIGHT", -PAD, ruleY)
    end,
  }

  -- A checkbox whose label starts LABEL_GAP right of the drawn box, its first line centred
  -- on the box, so every label shares one left edge; a label too long for the width wraps
  -- and the row grows to fit. The label stays clickable over its drawn width.
  KINDS.check = {
    build = function(row)
      local cb = W.Check(content, row.label, 200)
      cb.label:ClearAllPoints()
      cb.label:SetPoint("TOPLEFT", cb, "TOPRIGHT", LABEL_GAP - BOX_ART, -LABEL_DROP)
      cb.get = row.get
      cb:SetValue(row.get())
      cb.OnValueChanged = row.set
      if row.tip then W.Tooltip(cb, row.label, row.tip) end
      checks[#checks + 1] = cb
      row.cb = cb
    end,
    measure = function(row, width)
      local cb = row.cb
      local wrapW = math.max(60, math.floor(width - CHECK_X - CHECK - (LABEL_GAP - BOX_ART) - PAD))
      cb.label:SetWidth(wrapW)
      local textW = cb.label:GetStringWidth() or 0
      local labelH = TextHeight(cb.label, 0)
      if labelH <= 0 then labelH = (textW > wrapW) and 26 or 13 end
      cb:SetHitRectInsets(0, -(math.min(textW, wrapW) + LABEL_GAP), 0, 0)
      return math.max(CHECK, LABEL_DROP + labelH + 2)
    end,
    place = function(row, y)
      PlaceAt(row.cb, content, CHECK_X, y)
    end,
  }

  -- The slider row, indented under its checkbox; the slider takes the width the box leaves.
  KINDS.slider = {
    build = function(row)
      local slider = W.SliderWithInput(content, row.opts)
      row.slider = slider
      RefreshOpacity = function()
        slider:SetValue(Percent())
        slider:SetEnabled(DB().worldMapSpots ~= false)
      end
    end,
    measure = function(row, width)
      local x = PAD + (row.indent or 0)
      if row.slider.SetLayoutWidth then row.slider:SetLayoutWidth(width - x - PAD) end
      return math.ceil(row.slider:GetHeight() or 40)
    end,
    place = function(row, y)
      PlaceAt(row.slider, content, PAD + (row.indent or 0), y)
    end,
  }

  -- The template box (multi-line, saved as you type) across the content: at least
  -- WHISPER_LINES lines, more when the text needs them, measured on an invisible copy of
  -- its font at the same width.
  KINDS.whisper = {
    build = function(row)
      local box = W.Inset(content)
      box:EnableMouse(true)
      local edit = CreateFrame("EditBox", nil, box)
      edit:SetMultiLine(true)
      edit:SetAutoFocus(false)
      edit:SetMaxLetters(255)
      edit:SetPoint("TOPLEFT", box, "TOPLEFT", WHISPER_INSET_X, -WHISPER_INSET_Y)
      edit:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -WHISPER_INSET_X, WHISPER_INSET_Y)
      edit:SetFontObject("GameFontHighlightSmall")
      edit:SetText(WhisperText())
      box:SetScript("OnMouseDown", function() edit:SetFocus() end)
      local probe = W.Text(box, "GameFontHighlightSmall")
      probe:SetWordWrap(true)
      probe:SetAlpha(0)
      probe:SetPoint("TOPLEFT", box, "TOPLEFT", WHISPER_INSET_X, -WHISPER_INSET_Y)
      row.box, row.probe = box, probe
      whisperEdit = edit
    end,
    measure = function(row, width)
      local boxW = math.max(60, math.floor(width - PAD - PAD))
      local probe = row.probe
      probe:SetWidth(boxW - WHISPER_INSET_X - WHISPER_INSET_X)
      probe:SetText("Ag")
      local lineH = TextHeight(probe, 12)
      probe:SetText(whisperEdit:GetText() or "")
      local lines = math.max(WHISPER_LINES, math.ceil(TextHeight(probe, 0) / lineH - 0.25))
      local boxH = lines * lineH + WHISPER_INSET_Y + WHISPER_INSET_Y
      row.box:SetSize(boxW, boxH)
      return boxH
    end,
    place = function(row, y)
      PlaceAt(row.box, content, PAD, y)
    end,
  }

  -- A grey line (GameFontDisableSmall) across the content; it wraps and the row follows.
  KINDS.text = {
    build = function(row)
      local fs = W.Text(content, "GameFontDisableSmall")
      fs:SetWordWrap(true)
      if row.text then fs:SetText(row.text) end
      row.fs = fs
      byId[row.id] = fs
    end,
    measure = function(row, width)
      row.fs:SetWidth(math.max(40, width - PAD - PAD))
      return TextHeight(row.fs, 12)
    end,
    place = function(row, y)
      PlaceAt(row.fs, content, PAD, y)
    end,
  }

  -- "Tip text" and its box (InputBoxTemplate, whose border starts INPUT_ART left of the box)
  -- on one line; the box takes the rest of the width and its text keeps TIP_INSET clear of
  -- the right border. An empty box means no tip ({tip} expands to nothing).
  KINDS.tip = {
    build = function(row)
      local edit = W.InputBox(content, 200, INPUT_H)
      edit:SetMaxLetters(100)
      edit:SetTextInsets(0, TIP_INSET, 0, 0)
      edit:SetText(TipText())
      local label = W.Text(content, "GameFontHighlight")
      label:SetText(row.label)
      label:SetPoint("RIGHT", edit, "LEFT", -(INPUT_ART + PAD), 0)
      row.edit, row.labelFs = edit, label
      tipTextEdit = edit
    end,
    measure = function(row, width)
      local labelW = math.ceil(row.labelFs:GetStringWidth() or 0)
      if labelW <= 0 then labelW = 50 end
      row.x = PAD + labelW + PAD + INPUT_ART
      row.edit:SetWidth(math.max(60, width - row.x - PAD))
      return INPUT_H
    end,
    place = function(row, y)
      PlaceAt(row.edit, content, row.x, y)
    end,
  }

  for _, row in ipairs(ROWS) do KINDS[row.kind].build(row) end
  local preview = byId.preview

  -- The gap above `row`: TOP_PAD for the first, SECTION_GAP above every later section, PAD
  -- under a section's rule, ROW_GAP between rows.
  local function GapAbove(row, prev)
    if not prev then return TOP_PAD end
    if row.kind == "section" then return SECTION_GAP end
    if prev.kind == "section" then return PAD end
    return ROW_GAP
  end

  -- About, pinned to the pane's bottom (outside the scroll area): a faint rule, "Innlight
  -- v0.1.0", then "by ImpalerV (Marvi Sparkweaver)" with the character in mage teal, all at
  -- ABOUT_ALPHA. Hovering the author line lists the credits; none are drawn in the pane.
  local about = CreateFrame("Frame", nil, frame)
  about:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", AREA_PAD, AREA_PAD)
  about:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -AREA_PAD, AREA_PAD)
  about:SetHeight(ABOUT_H)
  about:SetAlpha(ABOUT_ALPHA)

  local rule = about:CreateTexture(nil, "ARTWORK")
  rule:SetTexture(W.WHITE8X8)
  rule:SetVertexColor(1, 1, 1, 0.12)
  rule:SetHeight(1)
  rule:SetPoint("TOPLEFT", about, "TOPLEFT", 8, 0)
  rule:SetPoint("TOPRIGHT", about, "TOPRIGHT", -8, 0)

  local versionLine = W.Text(about, "GameFontNormal")
  versionLine:SetPoint("TOPLEFT", about, "TOPLEFT", PAD, -9)
  versionLine:SetPoint("TOPRIGHT", about, "TOPRIGHT", -8, -9)
  versionLine:SetText("Innlight v" .. tostring(NS.ADDON_VERSION or "?"))

  local author = tostring(NS.ADDON_AUTHOR or "ImpalerV")
  if type(NS.ADDON_CHARACTER) == "string" and NS.ADDON_CHARACTER ~= "" then
    author = author .. " (" .. MAGE_TEAL .. NS.ADDON_CHARACTER .. "|r)"
  end
  local authorLine = W.Text(about, "GameFontHighlightSmall")
  authorLine:SetPoint("TOPLEFT", versionLine, "BOTTOMLEFT", 0, -3)
  authorLine:SetPoint("TOPRIGHT", versionLine, "BOTTOMRIGHT", 0, -3)
  authorLine:SetText("by " .. author)

  -- A FontString takes no mouse: a frame over the author line's drawn text shows the credits.
  local credits = {}
  for _, line in ipairs(type(NS.ADDON_CREDITS) == "table" and NS.ADDON_CREDITS or {}) do
    if type(line) == "string" and line ~= "" then credits[#credits + 1] = line end
  end
  local authorHit = CreateFrame("Frame", nil, about)
  authorHit:SetPoint("LEFT", authorLine, "LEFT", 0, 0)
  authorHit:SetHeight(14)
  authorHit:SetWidth(40)
  authorHit:EnableMouse(#credits > 0)
  authorHit:SetScript("OnEnter", function(self)
    if not GameTooltip or #credits == 0 then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText("Credits", 1, 1, 1)
    for _, line in ipairs(credits) do GameTooltip:AddLine(line, 0.62, 0.62, 0.62, true) end
    GameTooltip:Show()
  end)
  authorHit:SetScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)
  local function FitAuthorHit()
    local shown, room = authorLine:GetStringWidth() or 0, authorLine:GetWidth() or 0
    if room > 1 then shown = math.min(shown, room) end
    authorHit:SetWidth(math.max(40, math.ceil(shown)))
  end

  -- Layout: the content's width from the pane, then every row measured at that width and
  -- stacked from the top; the content's height is where the last row ends.
  local relaying = false
  local function Relayout()
    if relaying then return end
    relaying = true
    local width = ContentWidth()
    if width > 1 and math.abs((content:GetWidth() or 0) - width) > 0.5 then content:SetWidth(width) end
    if width > 1 then
      local y, prev = 0, nil
      for _, row in ipairs(ROWS) do
        local kind = KINDS[row.kind]
        y = y - GapAbove(row, prev)
        local h = kind.measure(row, width)
        kind.place(row, y)
        y = y - h
        prev = row
      end
      contentH = BOTTOM_PAD - y
      area:SetContentHeight(contentH)
      FitBar()
    end
    FitAuthorHit()
    relaying = false
  end

  local function RefreshPreview()
    local text = whisperEdit:GetText()
    local ok, filled = pcall(NS.FormatWhisper, SAMPLE_HOST, SAMPLE_DEST, text)
    preview:SetText("Preview: " .. ((ok and type(filled) == "string") and filled or "?"))
    Relayout()
  end
  -- The width sets how the texts wrap: measure now and again once the layout has settled.
  -- The pane's own size changes (the window switching between full and compact) re-run it.
  local function RelayoutSoon()
    Relayout()
    if C_Timer and C_Timer.After then C_Timer.After(0, Relayout) end
  end
  content:HookScript("OnSizeChanged", RelayoutSoon)
  frame:HookScript("OnSizeChanged", RelayoutSoon)

  local function SaveWhisper() DB().whisper = whisperEdit:GetText() end
  whisperEdit:SetScript("OnTextChanged", function(_, userInput)
    if userInput then SaveWhisper() end
    RefreshPreview()
  end)
  whisperEdit:SetScript("OnEditFocusLost", SaveWhisper)
  whisperEdit:SetScript("OnEnterPressed", function(self) SaveWhisper(); self:ClearFocus() end)
  whisperEdit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  tipTextEdit:HookScript("OnTextChanged", function(self, userInput)
    if userInput then DB().tipText = self:GetText() end
    RefreshPreview()
  end)
  tipTextEdit:HookScript("OnEditFocusLost", function(self) DB().tipText = self:GetText() end)

  -- The tip box shows the saved text unless it is being typed in; the preview follows.
  local function RefreshTip()
    if not tipTextEdit:HasFocus() and tipTextEdit:GetText() ~= TipText() then tipTextEdit:SetText(TipText()) end
    RefreshPreview()
  end

  -- The template box shows the template in use unless it is being typed in.
  local function RefreshWhisper()
    if whisperEdit:HasFocus() then return end
    local text = WhisperText()
    if whisperEdit:GetText() ~= text then whisperEdit:SetText(text) end
  end

  -- Sync -----------------------------------------------------------------------------------
  local function Sync()
    for _, cb in ipairs(checks) do cb:SetValue(cb.get()) end
    RefreshOpacity()
    RefreshWhisper()
    RefreshTip()
  end
  -- Shown: values from the saved settings, laid out for the pane's current size, scrolled
  -- back to the top.
  frame:SetScript("OnShow", function()
    Sync()
    PlaceArea()
    RelayoutSoon()
    area:ScrollToTop()
  end)
  NS.Events:Register("NETWORK_STATUS", NS.Settings, function()
    if frame:IsShown() then Sync() end
  end)
  Sync()

  --- Re-reads every control from the saved settings while the pane is on screen (a setting
  --- changed from outside it, e.g. the world map button); a hidden pane syncs on its next show.
  function NS.Settings.Refresh()
    if frame:IsVisible() then Sync() end
  end
  -- The world map discs turned on or off from elsewhere (the world map button).
  NS.Events:Register("WORLD_MAP_SPOTS_CHANGED", NS.Settings, function() NS.Settings.Refresh() end)

  NS.Settings.frame = frame
  return frame
end
