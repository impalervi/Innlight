local ADDON, NS = ...

-- Settings pane: replaces the sidebar contents (spec 5 / 6). Saves to NS.db on change.
NS.Settings = NS.Settings or {}

local W = NS.Widgets

local ROW = 26

local function SectionLabel(parent, text, y)
  local fs = W.Text(parent, "GameFontNormal")
  fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, y)
  fs:SetText(text)
  return fs
end

--- Builds the settings pane inside `parent` (an InsetFrameTemplate box).
function NS.Settings.Create(parent)
  local frame = CreateFrame("Frame", nil, parent)
  frame:SetAllPoints(parent)
  local db = NS.db or NS.DEFAULTS

  local title = W.Text(frame, "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -12)
  title:SetText("Settings")

  local backBtn = W.Button(frame, "Back", 70, 22)
  backBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)
  backBtn:SetScript("OnClick", function()
    if NS.Settings.OnBack then NS.Settings.OnBack() end
  end)

  -- Checkboxes ----------------------------------------------------------------------------
  local checks = {}
  local y = -40
  local function CheckRow(label, get, set, tip)
    local cb = W.Check(frame, label)
    cb:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, y)
    cb.get = get
    cb:SetValue(get())
    cb.OnValueChanged = set
    if tip then W.Tooltip(cb, label, tip) end
    checks[#checks + 1] = cb
    y = y - ROW
    return cb
  end

  CheckRow("List me as a host", function() return db.listMe end, function(on)
    db.listMe = on
    if NS.Network and NS.Network.SetOpen then NS.Network.SetOpen(on) end
    NS.Events:Fire("NETWORK_STATUS")
  end, "Other players see you on their map while you rest at an inn or in a city.")

  CheckRow("Friends & guild only", function() return db.friendsOnly end, function(on)
    db.friendsOnly = on
  end, "Only friends and guildmates see your listing. Applies after /reload.")

  CheckRow("Confirm each visitor", function() return db.confirmVisitors end, function(on)
    db.confirmVisitors = on
  end, "Ask before inviting someone who wants to come to you.")

  CheckRow("Also whisper when asking", function() return db.whisperOnAsk end, function(on)
    db.whisperOnAsk = on
  end, "The Ask button also sends your whisper template.")

  CheckRow("Show me on the map", function() return db.showSelf end, function(on)
    db.showSelf = on
    if NS.MapView and NS.MapView.Refresh then NS.MapView:Refresh() end
  end)

  CheckRow("Debug chatter", function() return db.debug end, function(on)
    db.debug = on
  end, "Prints diagnostic messages in chat.")

  -- Spare chat slots (0-9) -----------------------------------------------------------------
  y = y - 6
  local slotsLabel = W.Text(frame, "GameFontHighlight")
  slotsLabel:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, y - 4)
  slotsLabel:SetText("Spare chat slots")

  local plusBtn = W.Button(frame, "+", 24, 22)
  plusBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -12, y)
  local slotsValue = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  slotsValue:SetPoint("RIGHT", plusBtn, "LEFT", -4, 0)
  slotsValue:SetWidth(22)
  slotsValue:SetJustifyH("CENTER")
  local minusBtn = W.Button(frame, "-", 24, 22)
  minusBtn:SetPoint("RIGHT", slotsValue, "LEFT", -4, 0)

  local slotsHit = CreateFrame("Frame", nil, frame)
  slotsHit:SetAllPoints(slotsLabel)
  slotsHit:EnableMouse(true)
  W.Tooltip(slotsHit, "Spare chat slots",
    "Keeps this many chat channel slots free for you. Applies after /reload.")

  local function RefreshSlots()
    slotsValue:SetText(tostring(db.spareSlots or 0))
  end
  minusBtn:SetScript("OnClick", function()
    db.spareSlots = math.max(0, (db.spareSlots or 0) - 1)
    RefreshSlots()
  end)
  plusBtn:SetScript("OnClick", function()
    db.spareSlots = math.min(9, (db.spareSlots or 0) + 1)
    RefreshSlots()
  end)
  y = y - 34

  -- Whisper template (multi-line, saves on focus lost / Enter) ----------------------------
  SectionLabel(frame, "Whisper template", y)
  y = y - 18

  local whisperBox = W.Inset(frame)
  whisperBox:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, y)
  whisperBox:SetPoint("RIGHT", frame, "RIGHT", -10, 0)
  whisperBox:SetHeight(64)
  whisperBox:EnableMouse(true)

  local whisperEdit = CreateFrame("EditBox", nil, whisperBox)
  whisperEdit:SetMultiLine(true)
  whisperEdit:SetAutoFocus(false)
  whisperEdit:SetMaxLetters(255)
  whisperEdit:SetPoint("TOPLEFT", whisperBox, "TOPLEFT", 8, -7)
  whisperEdit:SetPoint("BOTTOMRIGHT", whisperBox, "BOTTOMRIGHT", -8, 7)
  whisperEdit:SetFontObject("GameFontHighlightSmall")
  whisperEdit:SetText(db.whisper or NS.DEFAULTS.whisper)
  whisperBox:SetScript("OnMouseDown", function() whisperEdit:SetFocus() end)

  local function SaveWhisper() db.whisper = whisperEdit:GetText() end
  whisperEdit:SetScript("OnEditFocusLost", SaveWhisper)
  whisperEdit:SetScript("OnEnterPressed", function(self) SaveWhisper(); self:ClearFocus() end)
  whisperEdit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  y = y - 68

  local legend = W.Text(frame, "GameFontDisableSmall")
  legend:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, y)
  legend:SetText("Placeholders: {name}  {town}  {zone}  {tip}")
  y = y - 24

  -- Tip: None / Gold [amount] / Text [box] ------------------------------------------------
  SectionLabel(frame, "Tip", y)
  y = y - 20

  local noneBtn = W.Button(frame, "None", 56, 22)
  noneBtn:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, y)
  local goldBtn = W.Button(frame, "Gold", 56, 22)
  goldBtn:SetPoint("LEFT", noneBtn, "RIGHT", 4, 0)
  local textBtn = W.Button(frame, "Text", 56, 22)
  textBtn:SetPoint("LEFT", goldBtn, "RIGHT", 4, 0)

  local goldEdit = W.InputBox(frame, 40, 20)
  goldEdit:SetPoint("LEFT", textBtn, "RIGHT", 14, 0)
  goldEdit:SetNumeric(true)
  goldEdit:SetMaxLetters(5)
  goldEdit:SetJustifyH("RIGHT")
  goldEdit:SetText(tostring(db.tipGold or 1))
  goldEdit:HookScript("OnTextChanged", function(self, userInput)
    local n = tonumber(self:GetText())
    if userInput and n then db.tipGold = n end
  end)
  goldEdit:HookScript("OnEditFocusLost", function(self)
    self:SetText(tostring(db.tipGold or 1))
  end)

  local goldSuffix = W.Text(frame, "GameFontHighlight")
  goldSuffix:SetPoint("LEFT", goldEdit, "RIGHT", 4, 0)
  goldSuffix:SetText("g")
  y = y - 30

  local tipTextEdit = W.InputBox(frame, 200, 20)
  tipTextEdit:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, y)
  tipTextEdit:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
  tipTextEdit:SetMaxLetters(100)
  tipTextEdit:SetText(db.tipText or "")
  tipTextEdit:HookScript("OnTextChanged", function(self, userInput)
    if userInput then db.tipText = self:GetText() end
  end)
  tipTextEdit:HookScript("OnEditFocusLost", function(self) db.tipText = self:GetText() end)

  local tipButtons = { none = noneBtn, gold = goldBtn, text = textBtn }
  local function RefreshTip()
    for kind, btn in pairs(tipButtons) do
      if db.tipType == kind then btn:LockHighlight() else btn:UnlockHighlight() end
    end
    goldEdit:SetShown(db.tipType == "gold")
    goldSuffix:SetShown(db.tipType == "gold")
    tipTextEdit:SetShown(db.tipType == "text")
  end
  for kind, btn in pairs(tipButtons) do
    btn:SetScript("OnClick", function()
      db.tipType = kind
      W.Sound("IG_MAINMENU_OPTION_CHECKBOX_ON")
      RefreshTip()
    end)
  end

  -- Sync -----------------------------------------------------------------------------------
  local function Sync()
    for _, cb in ipairs(checks) do cb:SetValue(cb.get()) end
    RefreshSlots()
    RefreshTip()
  end
  frame:SetScript("OnShow", Sync)
  NS.Events:Register("NETWORK_STATUS", NS.Settings, function()
    if frame:IsShown() then Sync() end
  end)
  Sync()

  NS.Settings.frame = frame
  return frame
end
