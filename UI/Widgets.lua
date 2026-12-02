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
W.PLUS = "Interface\\Buttons\\UI-PlusButton-Up"
W.MINUS = "Interface\\Buttons\\UI-MinusButton-Up"
W.GEAR = "Interface\\Buttons\\UI-OptionsButton"
W.CLASS_ICONS = "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES"
W.MINIMAP_RING = "Interface\\Minimap\\MiniMap-TrackingBorder" -- gold minimap-button ring
W.MINIMAP_DISC = "Interface\\Minimap\\UI-Minimap-Background"  -- opaque near-black disc (RGB 10,10,10)
W.STATUS = {
  ok = "Interface\\FriendsFrame\\StatusIcon-Online",    -- green
  warn = "Interface\\FriendsFrame\\StatusIcon-Away",    -- amber
  off = "Interface\\FriendsFrame\\StatusIcon-Offline",  -- grey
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
--- green, amber or grey; the art carries its own colour, so it is never tinted.
function W.StatusDot(parent, size, layer)
  local tex = parent:CreateTexture(nil, layer or "ARTWORK")
  tex:SetSize(size or 14, size or 14)
  function tex:SetState(state)
    if self.innlightState == state then return end
    self.innlightState = state
    self:SetTexture(W.STATUS[state] or W.STATUS.off)
  end
  tex:SetState("off")
  return tex
end

--- A class icon from the character-create sheet, 14px by default. icon:SetClass(classFile)
--- shows it, or hides it when the class has no coordinates; returns whether it is shown.
function W.ClassIcon(parent, size, layer)
  local tex = parent:CreateTexture(nil, layer or "ARTWORK")
  tex:SetSize(size or 14, size or 14)
  W.SetSmoothTexture(tex, W.CLASS_ICONS)
  function tex:SetClass(classFile)
    local coords = classFile and type(CLASS_ICON_TCOORDS) == "table" and CLASS_ICON_TCOORDS[classFile]
    if type(coords) == "table" and coords[4] then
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

--- Quest-log row highlight under a row; W.SetRowState shows it for hover/selection.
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
    hl:SetAlpha(0.5)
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

--- UICheckButtonTemplate with our own GameFontHighlight label (clickable too).
--- Set cb.OnValueChanged = function(on) end; cb:SetValue(on) never fires it.
function W.Check(parent, label)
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
  cb.label:SetText(label or "")
  cb:SetHitRectInsets(0, -(cb.label:GetStringWidth() + 6), 0, 0)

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
