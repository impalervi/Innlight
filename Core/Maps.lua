local ADDON, NS = ...

-- World map discovery, zone index by name, and projection utilities (spec 4.3).
NS.Maps = NS.Maps or {}
NS.Maps.byName = NS.Maps.byName or {}

local FALLBACK_WORLD_ID = 947

local worldMapID = nil
local indexed = false

--- The Blizzard mapType for `mapID`, or nil when unavailable.
function NS.Maps.MapType(mapID)
  if not mapID or not C_Map or not C_Map.GetMapInfo then return nil end
  local ok, info = pcall(C_Map.GetMapInfo, mapID)
  if not ok or not info then return nil end
  return info.mapType
end

--- Walks up from the player's current map to the enclosing World map, caching the result.
function NS.Maps.WorldMapID()
  if worldMapID then return worldMapID end

  if not C_Map or not C_Map.GetMapInfo then
    NS.Print("C_Map unavailable; world map id falls back to " .. FALLBACK_WORLD_ID)
    worldMapID = FALLBACK_WORLD_ID
    return worldMapID
  end

  local mapID
  if C_Map.GetBestMapForUnit then
    local okBest, best = pcall(C_Map.GetBestMapForUnit, "player")
    if okBest then mapID = best end
  end
  mapID = mapID or FALLBACK_WORLD_ID

  local worldType = Enum and Enum.UIMapType and Enum.UIMapType.World
  local guard = 0
  while mapID and guard < 10 do
    guard = guard + 1
    if worldType and NS.Maps.MapType(mapID) == worldType then
      worldMapID = mapID
      return worldMapID
    end
    local ok, info = pcall(C_Map.GetMapInfo, mapID)
    if not ok or not info or not info.parentMapID or info.parentMapID == 0 then
      break
    end
    mapID = info.parentMapID
  end

  NS.Print("could not walk to a World map; falling back to " .. FALLBACK_WORLD_ID)
  worldMapID = FALLBACK_WORLD_ID
  return worldMapID
end

--- Indexes every zone/continent under the world map by lowercase name into
--- NS.Maps.byName[lower] = { mapID, name, mapType, parent }.
function NS.Maps.IndexZones()
  wipe(NS.Maps.byName)

  if not C_Map or not C_Map.GetMapChildrenInfo then
    NS.Print("C_Map.GetMapChildrenInfo unavailable; zone index is empty")
    indexed = true
    return
  end

  local world = NS.Maps.WorldMapID()
  -- Index every descendant; on a name collision prefer Zone, then Micro, then Continent.
  local T = Enum and Enum.UIMapType or {}
  local rank = { [T.Zone or 3] = 3, [T.Micro or 5] = 2, [T.Continent or 2] = 1 }

  local ok, children = pcall(C_Map.GetMapChildrenInfo, world, nil, true)
  if not ok or not children then
    NS.Print("GetMapChildrenInfo failed while indexing zones")
    indexed = true
    return
  end

  for _, info in ipairs(children) do
    if info.name and info.name ~= "" then
      local key = info.name:lower()
      local existing = NS.Maps.byName[key]
      local newRank = rank[info.mapType] or 0
      if not existing or newRank > (rank[existing.mapType] or 0) then
        NS.Maps.byName[key] = {
          mapID = info.mapID,
          name = info.name,
          mapType = info.mapType,
          parent = info.parentMapID,
        }
      end
    end
  end

  indexed = true
end

--- The uiMapID for a zone/continent name (case-insensitive), or nil if unknown.
function NS.Maps.ZoneID(name)
  if type(name) ~= "string" or name == "" then return nil end
  if not indexed then NS.Maps.IndexZones() end
  local entry = NS.Maps.byName[name:lower()]
  return entry and entry.mapID
end

--- Projects a normalized point on `fromMapID` onto `toMapID`. Identity when the maps are
--- the same; a rect lerp when `fromMapID` is a descendant of `toMapID`; otherwise a
--- world-position round trip. Returns nil when the point does not fall on `toMapID`.
function NS.Maps.Project(fromMapID, x, y, toMapID)
  if not fromMapID or not toMapID or not x or not y then return nil end
  if fromMapID == toMapID then return x, y end
  if not C_Map then return nil end

  if C_Map.GetMapRectOnMap then
    local ok, left, right, top, bottom = pcall(C_Map.GetMapRectOnMap, fromMapID, toMapID)
    if ok and left and right and top and bottom then
      local width, height = right - left, bottom - top
      if width > 0 and height > 0 then
        return left + x * width, top + y * height
      end
    end
  end

  if C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos then
    local point = CreateVector2D and CreateVector2D(x, y) or { x = x, y = y }
    local okWorld, continentID, worldPos = pcall(C_Map.GetWorldPosFromMapPos, fromMapID, point)
    if okWorld and type(continentID) == "number" and type(worldPos) == "table" then
      -- Returns (uiMapID, mapPosition); be tolerant of a (mapPosition) only shape.
      local okMap, first, second = pcall(C_Map.GetMapPosFromWorldPos, continentID, worldPos, toMapID)
      local toPos = (type(second) == "table" and second) or (type(first) == "table" and first) or nil
      if okMap and toPos and toPos.x and toPos.y
        and toPos.x >= 0 and toPos.x <= 1 and toPos.y >= 0 and toPos.y <= 1 then
        return toPos.x, toPos.y
      end
    end
  end

  return nil
end

--- The centre of `zoneMapID` expressed in `onMapID`'s normalized space, via the rect lerp
--- when available, else the projection of the zone's own centre point.
function NS.Maps.ZoneCenter(zoneMapID, onMapID)
  if not zoneMapID then return nil end
  onMapID = onMapID or zoneMapID

  if zoneMapID ~= onMapID and C_Map and C_Map.GetMapRectOnMap then
    local ok, left, right, top, bottom = pcall(C_Map.GetMapRectOnMap, zoneMapID, onMapID)
    if ok and left and right and top and bottom and right > left and bottom > top then
      return (left + right) / 2, (top + bottom) / 2
    end
  end

  return NS.Maps.Project(zoneMapID, 0.5, 0.5, onMapID)
end

--- The zone-level map for any map id: walks up until the parent is a continent/world.
--- Returns zoneMapID, localizedName. Locale independent, unlike ZoneID(name).
function NS.Maps.ZoneFromMap(mapID)
  if not mapID or not C_Map or not C_Map.GetMapInfo then return nil end
  local T = Enum and Enum.UIMapType or {}
  local top = { [T.Continent or 2] = true, [T.World or 1] = true, [T.Cosmic or 0] = true }
  local current, guard = mapID, 0
  while current and guard < 10 do
    guard = guard + 1
    local ok, info = pcall(C_Map.GetMapInfo, current)
    if not ok or not info then return nil end
    local parentID = info.parentMapID
    local okP, parent = pcall(C_Map.GetMapInfo, parentID or 0)
    if not parentID or parentID == 0 or not okP or not parent or top[parent.mapType] then
      return current, info.name
    end
    current = parentID
  end
  return nil
end

--- True when `ancestorID` is `mapID` itself or one of its parents.
function NS.Maps.IsAncestor(ancestorID, mapID)
  if not ancestorID or not mapID or not C_Map or not C_Map.GetMapInfo then return false end
  local current, guard = mapID, 0
  while current and guard < 10 do
    guard = guard + 1
    if current == ancestorID then return true end
    local ok, info = pcall(C_Map.GetMapInfo, current)
    if not ok or not info or not info.parentMapID or info.parentMapID == 0 then
      return false
    end
    current = info.parentMapID
  end
  return false
end

function NS.Maps.Init()
  NS.Maps.WorldMapID()
  NS.Maps.IndexZones()
end
