local ADDON, NS = ...

-- Demo settlement coordinates, normalized 0-1 on each zone's own map. These are
-- hand-eyeballed placeholders, approximate and for v0.1 demo purposes only -- they are
-- NOT innkeeper-accurate and must be replaced by real innkeeper positions collected
-- in-game (see Docs/02-Design.md 4.4, "/inn mark", v0.4).
NS.Settlements = {
  ["Elwynn Forest"] = {
    { name = "Goldshire", x = 0.437, y = 0.658 },
  },
  ["Stormwind City"] = {
    { name = "Stormwind", x = 0.55, y = 0.60 },
  },
  ["Westfall"] = {
    { name = "Sentinel Hill", x = 0.564, y = 0.474 },
  },
  ["Redridge Mountains"] = {
    { name = "Lakeshire", x = 0.265, y = 0.461 },
  },
  ["Duskwood"] = {
    { name = "Darkshire", x = 0.739, y = 0.444 },
  },
  ["Dun Morogh"] = {
    { name = "Kharanos", x = 0.467, y = 0.524 },
  },
  ["Ironforge"] = {
    { name = "Ironforge", x = 0.50, y = 0.50 },
  },
  ["Loch Modan"] = {
    { name = "Thelsamar", x = 0.335, y = 0.490 },
  },
  ["Wetlands"] = {
    { name = "Menethil Harbor", x = 0.105, y = 0.606 },
  },
  ["Hillsbrad Foothills"] = {
    { name = "Southshore", x = 0.513, y = 0.587 },
    { name = "Tarren Mill", x = 0.618, y = 0.195 },
  },
  ["Stranglethorn Vale"] = {
    { name = "Booty Bay", x = 0.270, y = 0.775 },
  },
  ["Durotar"] = {
    { name = "Razor Hill", x = 0.520, y = 0.410 },
  },
  ["Orgrimmar"] = {
    { name = "Orgrimmar", x = 0.50, y = 0.50 },
  },
  ["The Barrens"] = {
    { name = "Crossroads", x = 0.520, y = 0.300 },
    { name = "Ratchet", x = 0.628, y = 0.373 },
    { name = "Camp Taurajo", x = 0.449, y = 0.592 },
  },
  ["Tirisfal Glades"] = {
    { name = "Brill", x = 0.612, y = 0.522 },
  },
  ["Undercity"] = {
    { name = "Undercity", x = 0.50, y = 0.50 },
  },
  ["Mulgore"] = {
    { name = "Bloodhoof Village", x = 0.471, y = 0.580 },
  },
  ["Thunder Bluff"] = {
    { name = "Thunder Bluff", x = 0.50, y = 0.50 },
  },
  ["Darkshore"] = {
    { name = "Auberdine", x = 0.367, y = 0.457 },
  },
  ["Ashenvale"] = {
    { name = "Astranaar", x = 0.345, y = 0.485 },
  },
  ["Teldrassil"] = {
    { name = "Dolanaar", x = 0.558, y = 0.595 },
  },
  ["Darnassus"] = {
    { name = "Darnassus", x = 0.50, y = 0.50 },
  },
  ["Tanaris"] = {
    { name = "Gadgetzan", x = 0.519, y = 0.286 },
  },
  ["Winterspring"] = {
    { name = "Everlook", x = 0.614, y = 0.385 },
  },
}
