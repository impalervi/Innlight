local ADDON, NS = ...

-- Map reveal: every zone drawn as discovered (spec 4.3).
-- Blizzard's base map art is the undiscovered look; each discovered area is an overlay
-- piece drawn on top. The game lists only the pieces this character explored
-- (C_MapExplorationInfo); the static table in Data/Reveal.lua fills in the rest, keyed by
-- the map's art id. This file merges the two and cuts pieces into tiles, so the UI only
-- places textures. Contract for the UI: NS.Reveal.Pieces and NS.Reveal.TileSpecs.
NS.Reveal = NS.Reveal or {}

--- File ids never handed to the UI: files known to crash the Forever client on load.
NS.Reveal.BAD_IDS = NS.Reveal.BAD_IDS or {
  [135757] = true,
}

local TILE = 256    -- an overlay file covers at most TILE x TILE pixels of the art layer
local MIN_FILE = 16 -- smallest overlay file edge; files are padded to a power of two

-- Static pieces by art id, parsed once: [artID] = { piece, ... } (false when the art has none).
local staticByArt = {}

local function IsBad(id)
  return NS.Reveal.BAD_IDS[id] == true
end

-- A positional id list from `source` (numbers, or digits inside a string): a bad or
-- unreadable id becomes false so the ids after it keep their tile positions.
local function IdList(source)
  local ids = {}
  if type(source) == "string" then
    for digits in source:gmatch("%d+") do
      local id = tonumber(digits)
      ids[#ids + 1] = (id and not IsBad(id)) and id or false
    end
  elseif type(source) == "table" then
    for i = 1, #source do
      local id = tonumber(source[i])
      ids[i] = (id and not IsBad(id)) and id or false
    end
  end
  return ids
end

-- A piece table, or nil when the rectangle is not four positive sizes / readable offsets.
local function MakePiece(x, y, w, h, ids)
  x, y, w, h = tonumber(x), tonumber(y), tonumber(w), tonumber(h)
  if not (x and y and w and h) or w <= 0 or h <= 0 then return nil end
  return { x = x, y = y, w = w, h = h, ids = ids }
end

-- Parses one art's static table ({ ["w:h:x:y"] = "id, id, ..." }) into pieces, top to
-- bottom then left to right, so the drawing order does not depend on table iteration.
local function ParseStatic(raw)
  local list = {}
  for rect, idText in pairs(raw) do
    if type(rect) == "string" then
      local w, h, x, y = rect:match("^(%d+):(%d+):(%d+):(%d+)$")
      local piece = w and MakePiece(x, y, w, h, IdList(idText))
      if piece then list[#list + 1] = piece end
    end
  end
  table.sort(list, function(a, b)
    if a.y ~= b.y then return a.y < b.y end
    if a.x ~= b.x then return a.x < b.x end
    if a.w ~= b.w then return a.w < b.w end
    return a.h < b.h
  end)
  return list
end

-- The parsed static pieces for `artID` (cached), or an empty list.
local function StaticPieces(artID)
  if not artID then return {} end
  local cached = staticByArt[artID]
  if cached == nil then
    local raw = type(NS.MapReveal) == "table" and NS.MapReveal[artID]
    cached = type(raw) == "table" and ParseStatic(raw) or false
    staticByArt[artID] = cached
  end
  return cached or {}
end

local function ArtID(mapID)
  if not C_Map or type(C_Map.GetMapArtID) ~= "function" then return nil end
  local ok, artID = pcall(C_Map.GetMapArtID, mapID)
  return ok and tonumber(artID) or nil
end

-- The pieces the game says this character explored, mouse-over-only ones left out.
local function ExploredPieces(mapID)
  local list = {}
  local api = C_MapExplorationInfo
  if not api or type(api.GetExploredMapTextures) ~= "function" then return list end
  local ok, infos = pcall(api.GetExploredMapTextures, mapID)
  if not ok or type(infos) ~= "table" then return list end
  for _, info in ipairs(infos) do
    if type(info) == "table" and not info.isShownByMouseOver then
      local piece = MakePiece(info.offsetX, info.offsetY, info.textureWidth, info.textureHeight,
        IdList(info.fileDataIDs))
      if piece then list[#list + 1] = piece end
    end
  end
  return list
end

-- True when rectangle `inner` lies entirely inside rectangle `outer`.
local function Inside(inner, outer)
  return inner.x >= outer.x and inner.y >= outer.y
    and inner.x + inner.w <= outer.x + outer.w
    and inner.y + inner.h <= outer.y + outer.h
end

--- Every overlay piece of `mapID` as a new list of { x, y, w, h, ids }: the explored
--- pieces the game reports (mouse-over-only ones skipped), then each static piece of the
--- map's art whose rectangle no explored piece already covers. x, y are the top-left
--- corner and w, h the size, in art-layer pixels; ids are the file ids row by row, 256 px
--- tiles, with false in place of a bad id (NS.Reveal.BAD_IDS). Static piece tables are
--- shared between calls: read only.
function NS.Reveal.Pieces(mapID)
  mapID = tonumber(mapID)
  if not mapID then return {} end
  local pieces = ExploredPieces(mapID)
  local explored = #pieces
  for _, piece in ipairs(StaticPieces(ArtID(mapID))) do
    local covered = false
    for i = 1, explored do
      if Inside(piece, pieces[i]) then
        covered = true
        break
      end
    end
    if not covered then pieces[#pieces + 1] = piece end
  end
  return pieces
end

-- The smallest power of two from MIN_FILE that holds `px` pixels.
local function FileSize(px)
  local size = MIN_FILE
  while size < px do size = size * 2 end
  return size
end

--- Cuts `piece` ({ x, y, w, h, ids }) into tiles: a new list of { fileID, x, y, pixelW,
--- pixelH, fileW, fileH }. Tiles are TILE (256) px squares from the piece's top-left
--- corner, row by row; the last row and column are trimmed to what is left of the piece.
--- x, y are the tile's top-left corner in art-layer pixels, pixelW/H the size it is drawn
--- at, fileW/H the size of its file (padded to a power of two from 16), so the visible
--- part is the texture coordinates 0..pixelW/fileW by 0..pixelH/fileH. Missing and bad
--- ids are left out.
function NS.Reveal.TileSpecs(piece)
  local specs = {}
  if type(piece) ~= "table" or type(piece.ids) ~= "table" then return specs end
  local x, y = tonumber(piece.x), tonumber(piece.y)
  local w, h = tonumber(piece.w), tonumber(piece.h)
  if not (x and y and w and h) or w <= 0 or h <= 0 then return specs end
  local cols, rows = math.ceil(w / TILE), math.ceil(h / TILE)
  for row = 0, rows - 1 do
    local pixelH = math.min(TILE, h - row * TILE)
    for col = 0, cols - 1 do
      local fileID = tonumber(piece.ids[row * cols + col + 1])
      if fileID and not IsBad(fileID) then
        local pixelW = math.min(TILE, w - col * TILE)
        specs[#specs + 1] = {
          fileID = fileID,
          x = x + col * TILE,
          y = y + row * TILE,
          pixelW = pixelW,
          pixelH = pixelH,
          fileW = FileSize(pixelW),
          fileH = FileSize(pixelH),
        }
      end
    end
  end
  return specs
end
