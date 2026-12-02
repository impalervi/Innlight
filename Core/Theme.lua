local ADDON, NS = ...

-- Colour tokens and tiny style helpers (spec Docs/02-Design.md 5). The window itself is
-- built from Blizzard templates; these tokens tint dots, pins and map overlay text.
NS.Theme = {
  bg      = {0.071, 0.075, 0.094}, -- window
  surface = {0.106, 0.114, 0.141}, -- panes
  raised  = {0.141, 0.153, 0.188}, -- rows hover / inputs
  edge    = {0.220, 0.235, 0.290}, -- 1px borders
  text    = {0.925, 0.933, 0.953},
  dim     = {0.580, 0.600, 0.660},
  accent  = {0.410, 0.800, 0.940}, -- mage blue
  ok      = {0.420, 0.820, 0.520},
  warn    = {0.950, 0.720, 0.300},
  bad     = {0.900, 0.380, 0.380},
  font      = "Fonts\\FRIZQT__.TTF",
  fontSmall = "Fonts\\ARIALN.TTF",
  radius  = 0, -- flat; no rounded corners (WoW cannot without art)
}

NS.Style = NS.Style or {}

local WHITE8X8 = "Interface\\Buttons\\WHITE8x8"

--- Creates (or reuses) a BACKGROUND texture tinted to `color`, filling `frame`.
function NS.Style.Fill(frame, color, alpha)
  if not frame then return nil end
  local tex = frame.innlightFill
  if not tex then
    tex = frame:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints(frame)
    tex:SetTexture(WHITE8X8)
    frame.innlightFill = tex
  end
  color = color or NS.Theme.surface
  tex:SetVertexColor(color[1], color[2], color[3], alpha or 1)
  return tex
end

--- Four 1px edge textures around `frame`. Returns a table with a SetColor(color) method
--- so the border colour can be updated later (e.g. on hover/selection).
function NS.Style.Border(frame, color, thickness)
  if not frame then return nil end
  thickness = thickness or 1
  color = color or NS.Theme.edge

  local border = frame.innlightBorder
  if not border then
    border = {}
    border.top = frame:CreateTexture(nil, "BORDER")
    border.bottom = frame:CreateTexture(nil, "BORDER")
    border.left = frame:CreateTexture(nil, "BORDER")
    border.right = frame:CreateTexture(nil, "BORDER")
    border.top:SetTexture(WHITE8X8)
    border.bottom:SetTexture(WHITE8X8)
    border.left:SetTexture(WHITE8X8)
    border.right:SetTexture(WHITE8X8)
    frame.innlightBorder = border
  end

  border.top:ClearAllPoints()
  border.top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
  border.top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
  border.top:SetHeight(thickness)

  border.bottom:ClearAllPoints()
  border.bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
  border.bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
  border.bottom:SetHeight(thickness)

  border.left:ClearAllPoints()
  border.left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
  border.left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
  border.left:SetWidth(thickness)

  border.right:ClearAllPoints()
  border.right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
  border.right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
  border.right:SetWidth(thickness)

  function border.SetColor(c)
    c = c or color
    local a = c[4] or 1
    border.top:SetVertexColor(c[1], c[2], c[3], a)
    border.bottom:SetVertexColor(c[1], c[2], c[3], a)
    border.left:SetVertexColor(c[1], c[2], c[3], a)
    border.right:SetVertexColor(c[1], c[2], c[3], a)
  end

  border.SetColor(color)
  return border
end

--- A FontString sized and coloured from the theme.
function NS.Style.Text(parent, size, color, font)
  local fs = parent:CreateFontString(nil, "OVERLAY")
  fs:SetFont(font or NS.Theme.font, size or 12, "")
  color = color or NS.Theme.text
  fs:SetTextColor(color[1], color[2], color[3], color[4] or 1)
  return fs
end

--- Fades `frame` to `toAlpha` over `duration` seconds using the Blizzard fade helpers
--- when available, otherwise jumps straight there.
function NS.Style.Fade(frame, toAlpha, duration)
  if not frame then return end
  duration = duration or 0.12
  local fromAlpha = frame:GetAlpha() or 1

  if toAlpha > fromAlpha and UIFrameFadeIn then
    local ok = pcall(UIFrameFadeIn, frame, duration, fromAlpha, toAlpha)
    if ok then return end
  elseif toAlpha < fromAlpha and UIFrameFadeOut then
    local ok = pcall(UIFrameFadeOut, frame, duration, fromAlpha, toAlpha)
    if ok then return end
  end

  frame:SetAlpha(toAlpha)
end
