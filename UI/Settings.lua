local ADDON, NS = ...

-- Settings pane: replaces the sidebar contents (spec 6). Saves to NS.db on change. The title
-- and Back button stay put; the controls sit in a scroll area filling the pane between them
-- and the About block, so the compact window's shorter sidebar scrolls instead of cutting the
-- tip controls off. The About block (a faint rule, name and version, author; the credits in
-- the author line's tooltip) is pinned to the pane's bottom in both window sizes. The
-- content's width is set here from the pane's own width on every layout, so it never
-- depends on the scroll frame having been sized while hidden (the compact window's first
-- open of the pane showed nothing).
NS.Settings = NS.Settings or {}

local W = NS.Widgets

local ROW = 26
local WRAP_W = 256   -- checkbox labels wrap at this width (the 300 px pane less box and margins)
local TOP = 36       -- the scroll area starts under the title
local PAD = 4        -- the scroll area's inset from the pane
local TIP_TOP_H = 64  -- the tip block above its hint: the legend, "Tip text" and the box
local TIP_INSET = 6  -- px between the tip box's text and its right border
local ABOUT_H = 46   -- the pinned About block, its rule included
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

local function SectionLabel(parent, text, x, y)
  local fs = W.Text(parent, "GameFontNormal")
  fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
  fs:SetText(text)
  return fs
end

--- Builds the settings pane inside `parent` (an InsetFrameTemplate box).
function NS.Settings.Create(parent)
  local frame = CreateFrame("Frame", nil, parent)
  frame:SetAllPoints(parent)

  local title = W.Text(frame, "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -12)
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
    area:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -TOP)
    area:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -(PAD + BarSpace()), PAD + ABOUT_H)
  end

  -- The pane's height between the title and the About block, from the pane itself (the
  -- scroll frame may not have been sized yet while hidden).
  local function AreaHeight()
    local h = area:GetHeight() or 0
    if h <= 1 then h = (frame:GetHeight() or 0) - TOP - PAD - ABOUT_H end
    return h
  end

  -- The content's width: the scroll frame's, else the pane's less the margins and the bar.
  local function ContentWidth()
    local w = area:GetWidth() or 0
    if w <= 1 then w = (frame:GetWidth() or 0) - PAD - PAD - BarSpace() end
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

  -- Checkboxes ----------------------------------------------------------------------------
  local checks = {}
  local y = -4
  -- A label too long for one line wraps onto two and the row grows to fit; `long` says so
  -- in case the font cannot be measured yet. `note`, if given, is a grey line under the label
  -- (wrapping at the label's width, the pane's less the box) and the row grows to fit it too.
  local function CheckRow(label, get, set, tip, long, note)
    local cb = W.Check(content, label, WRAP_W)
    local labelH = cb.label:GetStringHeight() or 0
    local wrapped = (labelH > 0 and labelH > 18) or (labelH <= 0 and long) or false
    local top = y - (wrapped and 4 or 0)
    cb:SetPoint("TOPLEFT", content, "TOPLEFT", 4, top)
    cb.get = get
    cb:SetValue(get())
    cb.OnValueChanged = set
    if tip then W.Tooltip(cb, label, tip) end
    checks[#checks + 1] = cb
    y = y - ROW - (wrapped and 10 or 0)
    if note then
      local fs = W.Text(content, "GameFontDisableSmall")
      fs:SetWidth(WRAP_W)
      fs:SetWordWrap(true)
      fs:SetPoint("TOPLEFT", cb.label, "BOTTOMLEFT", 0, -2)
      fs:SetText(note)
      local noteH = fs:GetStringHeight() or 0
      if noteH <= 0 then noteH = 24 end
      if labelH <= 0 then labelH = wrapped and 26 or 13 end
      -- The label is centred on the 24 px box; the note hangs under its last line.
      y = math.min(y, math.floor(top - 12 - labelH / 2 - 2 - noteH - 8))
      cb.note = fs
    end
    return cb
  end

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

  CheckRow("Show me as available on the Liminal Network",
    function() return DB().shareLocation end, function(on)
      DB().shareLocation = on
      ApplyShare(on)
    end, "While you rest at an inn or in a city, other Liminal Network players see you on their "
      .. "map and a mage can request passage to you. Turn it off to stay off the list.")

  CheckRow("Friends & guild only", function() return DB().friendsOnly end, function(on)
    DB().friendsOnly = on
    ApplyNetwork()
  end, "Only friends and guildmates see your listing.")

  CheckRow("Ask me before a network mage joins my party", function() return DB().confirmVisitors end,
    function(on)
      DB().confirmVisitors = on
      ApplyNetwork()
    end, "When off, a mage who requests passage is invited to your party automatically. "
      .. "When on, you get a popup first.", true)

  CheckRow("Leave the party after I arrive", function() return DB().leavePartyAfterTrip end, function(on)
    DB().leavePartyAfterTrip = on
  end, "Once the Scroll of Liminal Passage has brought you to a host, Innlight leaves their "
    .. "party for you.")

  CheckRow("Show me on the map", function() return DB().showSelf end, function(on)
    DB().showSelf = on
    if NS.MapView and NS.MapView.Refresh then NS.MapView:Refresh() end
  end)

  local RefreshOpacity -- the opacity stepper below, which follows this checkbox
  CheckRow("Show inn spots on the world map", function() return DB().worldMapSpots ~= false end,
    function(on)
      if NS.WorldMapPins and NS.WorldMapPins.SetEnabled then
        NS.WorldMapPins.SetEnabled(on)
      else
        DB().worldMapSpots = on
      end
      RefreshOpacity()
    end, "Our discs on the game's own world map, slightly see-through until you point at them. "
      .. "Click one to open the compact window on that place and search it.", true)

  -- "Spot opacity" over a slider and a "80 %" number box (W.SliderWithInput): the discs'
  -- resting opacity, 20% to 100% in 5% steps, applied to the open world map as it moves.
  do
    local OPACITY_MIN, OPACITY_MAX, OPACITY_STEP = 20, 100, 5
    local function Percent()
      local a = tonumber(DB().worldMapSpotAlpha) or tonumber(NS.DEFAULTS.worldMapSpotAlpha) or 0.6
      local pct = math.floor(a * 100 / OPACITY_STEP + 0.5) * OPACITY_STEP
      return math.max(OPACITY_MIN, math.min(OPACITY_MAX, pct))
    end

    local opacity = W.SliderWithInput(content, {
      min = OPACITY_MIN, max = OPACITY_MAX, step = OPACITY_STEP,
      label = "Spot opacity", suffix = "%", get = Percent,
      tooltip = "How visible the discs on the world map are until you point at them.",
      onChange = function(pct)
        if NS.WorldMapPins and NS.WorldMapPins.SetAlpha then NS.WorldMapPins.SetAlpha(pct / 100) end
        -- Stored as set: WorldMapPins.SetAlpha may round to its own step.
        DB().worldMapSpotAlpha = pct / 100
      end,
    })
    opacity:SetPoint("TOPLEFT", content, "TOPLEFT", 30, y - 2)

    RefreshOpacity = function()
      opacity:SetValue(Percent())
      opacity:SetEnabled(DB().worldMapSpots ~= false)
    end

    RefreshOpacity()
    y = y - 46
  end

  CheckRow("Show the Liminal Network list", function() return DB().showOnlineList ~= false end,
    function(on)
      DB().showOnlineList = on
      if NS.ListView and NS.ListView.Refresh then NS.ListView.Refresh() end
    end, "Lists every place where a Liminal Network player is resting right now, even when you "
      .. "have not searched for it. Map pins are always shown.")

  CheckRow("Debug chatter", function() return DB().debug end, function(on)
    DB().debug = on
  end, "Prints diagnostic messages in chat.")

  -- Whisper template (multi-line, saved as you type) and its live preview -------------------
  y = y - 6
  SectionLabel(content, "Whisper template", 8, y)
  y = y - 18

  local whisperBox = W.Inset(content)
  whisperBox:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
  whisperBox:SetPoint("RIGHT", content, "RIGHT", -6, 0)
  whisperBox:SetHeight(60)
  whisperBox:EnableMouse(true)

  local whisperEdit = CreateFrame("EditBox", nil, whisperBox)
  whisperEdit:SetMultiLine(true)
  whisperEdit:SetAutoFocus(false)
  whisperEdit:SetMaxLetters(255)
  whisperEdit:SetPoint("TOPLEFT", whisperBox, "TOPLEFT", 8, -7)
  whisperEdit:SetPoint("BOTTOMRIGHT", whisperBox, "BOTTOMRIGHT", -8, 7)
  whisperEdit:SetFontObject("GameFontHighlightSmall")
  whisperEdit:SetText(WhisperText())
  whisperBox:SetScript("OnMouseDown", function() whisperEdit:SetFocus() end)
  y = y - 64

  -- "Preview: Hi Jaina! Could I ... Goldshire? I'll tip you on arrival!" Wraps; the tip
  -- controls below follow its height.
  local preview = W.Text(content, "GameFontDisableSmall")
  preview:SetWordWrap(true)
  preview:SetPoint("TOPLEFT", content, "TOPLEFT", 10, y)
  preview:SetPoint("RIGHT", content, "RIGHT", -8, 0)
  local previewTop = -y

  -- Tip: the placeholder legend, "Tip text" with its box, then a grey hint (wraps) ----------
  local tipBlock = CreateFrame("Frame", nil, content)
  tipBlock:SetPoint("TOPLEFT", preview, "BOTTOMLEFT", -10, -6)
  tipBlock:SetPoint("RIGHT", content, "RIGHT", 0, 0)
  tipBlock:SetHeight(TIP_TOP_H + 24)

  local legend = W.Text(tipBlock, "GameFontDisableSmall")
  legend:SetPoint("TOPLEFT", tipBlock, "TOPLEFT", 10, 0)
  legend:SetText("Placeholders: {name}  {town}  {zone}  {tip}")

  local tipLabel = W.Text(tipBlock, "GameFontNormal")
  tipLabel:SetPoint("TOPLEFT", tipBlock, "TOPLEFT", 8, -22)
  tipLabel:SetText("Tip text")

  -- InputBoxTemplate draws its border from 5 px left of the box to its right edge, so the box
  -- starts 5 px after the label's left edge and its text keeps TIP_INSET clear of the right
  -- border. An empty box means no tip ({tip} expands to nothing).
  local tipTextEdit = W.InputBox(tipBlock, 200, 20)
  tipTextEdit:ClearAllPoints()
  tipTextEdit:SetPoint("TOPLEFT", tipBlock, "TOPLEFT", 13, -40)
  tipTextEdit:SetPoint("RIGHT", tipBlock, "RIGHT", -12, 0)
  tipTextEdit:SetMaxLetters(100)
  tipTextEdit:SetTextInsets(0, TIP_INSET, 0, 0)
  tipTextEdit:SetText(TipText())

  local tipHint = W.Text(tipBlock, "GameFontDisableSmall")
  tipHint:SetWordWrap(true)
  tipHint:SetPoint("TOPLEFT", tipBlock, "TOPLEFT", 10, -TIP_TOP_H)
  tipHint:SetPoint("RIGHT", tipBlock, "RIGHT", -8, 0)
  tipHint:SetText("Inserted where your whisper template says {tip}. Leave it empty for no tip text, or remove the {tip} marker.")

  -- About, pinned to the pane's bottom (outside the scroll area): a faint rule, "Innlight
  -- v0.1.0", then "by ImpalerV (Marvi Sparkweaver)" with the character in mage teal, all at
  -- ABOUT_ALPHA. Hovering the author line lists the credits; none are drawn in the pane.
  local about = CreateFrame("Frame", nil, frame)
  about:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD, PAD)
  about:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -PAD, PAD)
  about:SetHeight(ABOUT_H)
  about:SetAlpha(ABOUT_ALPHA)

  local rule = about:CreateTexture(nil, "ARTWORK")
  rule:SetTexture(W.WHITE8X8)
  rule:SetVertexColor(1, 1, 1, 0.12)
  rule:SetHeight(1)
  rule:SetPoint("TOPLEFT", about, "TOPLEFT", 8, 0)
  rule:SetPoint("TOPRIGHT", about, "TOPRIGHT", -8, 0)

  local versionLine = W.Text(about, "GameFontNormal")
  versionLine:SetPoint("TOPLEFT", about, "TOPLEFT", 10, -9)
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

  -- Content width from the pane, then its height: everything above the preview, the
  -- preview's wrapped lines (the font string has no fixed height, so it grows with its
  -- text), then the tip block, whose hint wraps too.
  local relaying = false
  local function Relayout()
    if relaying then return end
    relaying = true
    local width = ContentWidth()
    if width > 1 and math.abs((content:GetWidth() or 0) - width) > 0.5 then content:SetWidth(width) end
    local textH = preview:GetStringHeight() or 0
    local tipH = TIP_TOP_H + math.max(tipHint:GetStringHeight() or 0, 12)
    tipBlock:SetHeight(tipH)
    contentH = previewTop + math.max(textH, 12) + 6 + tipH + 8
    area:SetContentHeight(contentH)
    FitBar()
    FitAuthorHit()
    relaying = false
  end

  local function RefreshPreview()
    local text = whisperEdit:GetText()
    local ok, filled = pcall(NS.FormatWhisper, SAMPLE_HOST, SAMPLE_DEST, text)
    preview:SetText("Preview: " .. ((ok and type(filled) == "string") and filled or "?"))
    Relayout()
  end
  -- The width sets how the preview wraps: measure now and again once the layout has
  -- settled. The pane's own size changes (the window switching between full and compact)
  -- re-run it too.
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

  NS.Settings.frame = frame
  return frame
end
