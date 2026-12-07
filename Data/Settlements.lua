-- Inn settlements: zone name (the client's map name) -> list of inns.
--   { name = "<town, as the game names the subzone>", x, y (0-1 on the zone map),
--     faction = "Alliance"|"Horde" (omitted when both can use it),
--     city = true + region = "<surrounding zone>" for the six capitals }
-- NS.SettlementsByZone(zoneID) and NS.Model.PrimaryTown(zoneID) read this table.
--
-- Innkeeper positions for WoW Forever (generated 2026-12-04 by build.py).
-- Coordinates: outof.games Forever NPC pages, cross-checked against Wowhead Forever tooltip
-- map data (nether.wowhead.com/forever/tooltip/npc/<id>); all agree within 0.6 except
-- Light's Hope (Wowhead has only stale classic coords; Forever's EPL map is shifted).
-- Subzones for new zones from wowforever.wiki.fextralife.com. Details: innkeepers.csv.
local ADDON, NS = ...

NS.Settlements = {
  ["Arathi Highlands"] = {
    { name = "Hammerfall", x = 0.738, y = 0.325, faction = "Horde" }, -- Innkeeper Adegwa (9501)
  },
  ["Ashenvale"] = {
    { name = "Astranaar", x = 0.370, y = 0.492, faction = "Alliance" }, -- Innkeeper Kimlya (6738)
    { name = "Splintertree Post", x = 0.740, y = 0.607, faction = "Horde" }, -- Innkeeper Kaylisk (12196)
  },
  ["Azshara"] = {
    { name = "Talrendis Point", x = 0.126, y = 0.774, faction = "Alliance" }, -- Berdun Cliffbrew (240482)
  },
  ["Badlands"] = {
    { name = "Kargath", x = 0.028, y = 0.459, faction = "Horde" }, -- Innkeeper Shul'kar (9356)
  },
  ["Darkshore"] = {
    { name = "Auberdine", x = 0.370, y = 0.441, faction = "Alliance" }, -- Innkeeper Shaussiy (6737)
  },
  ["Darnassus"] = {
    { name = "Darnassus", x = 0.674, y = 0.157, city = true, faction = "Alliance", region = "Teldrassil" }, -- Innkeeper Saelienne (6735), Craftsmen's Terrace
  },
  ["Desolace"] = {
    { name = "Nijel's Point", x = 0.663, y = 0.066, faction = "Alliance" }, -- Innkeeper Lyshaerya (11103)
    { name = "Shadowprey Village", x = 0.241, y = 0.682, faction = "Horde" }, -- Innkeeper Sikewa (11106)
  },
  ["Dun Morogh"] = {
    { name = "Kharanos", x = 0.474, y = 0.525, faction = "Alliance" }, -- Innkeeper Belm (1247)
  },
  ["Durotar"] = {
    { name = "Razor Hill", x = 0.515, y = 0.416, faction = "Horde" }, -- Innkeeper Grosk (6928)
  },
  ["Duskwood"] = {
    { name = "Darkshire", x = 0.739, y = 0.444, faction = "Alliance" }, -- Innkeeper Trelayne (6790)
  },
  ["Dustwallow Marsh"] = {
    { name = "Theramore Isle", x = 0.666, y = 0.452, faction = "Alliance" }, -- Innkeeper Janene (6272)
  },
  ["Eastern Plaguelands"] = {
    { name = "Light's Hope Chapel", x = 0.718, y = 0.485 }, -- Jessica Chambers (16256)
  },
  ["Elwynn Forest"] = {
    { name = "Goldshire", x = 0.438, y = 0.658, faction = "Alliance" }, -- Innkeeper Farley (295)
  },
  ["Feralas"] = {
    { name = "Camp Mojache", x = 0.748, y = 0.452, faction = "Horde" }, -- Innkeeper Greul (7737)
    { name = "Feathermoon Stronghold", x = 0.310, y = 0.435, faction = "Alliance" }, -- Innkeeper Shyria (7736)
  },
  ["Hillsbrad Foothills"] = {
    { name = "Southshore", x = 0.512, y = 0.589, faction = "Alliance" }, -- Innkeeper Anderson (2352)
    { name = "Tarren Mill", x = 0.628, y = 0.190, faction = "Horde" }, -- Innkeeper Shay (2388)
  },
  ["Ironforge"] = {
    { name = "Ironforge", x = 0.182, y = 0.515, city = true, faction = "Alliance", region = "Dun Morogh" }, -- Innkeeper Firebrew (5111), The Commons
  },
  ["Loch Modan"] = {
    { name = "Thelsamar", x = 0.355, y = 0.484, faction = "Alliance" }, -- Innkeeper Hearthstove (6734)
  },
  ["Mount Hyjal"] = {
    { name = "Elderwild", x = 0.143, y = 0.517 }, -- Ortak Lomgok (244512, Horde 12.9,52.9) + Caitir Flinthew (258380, Alliance 15.7,50.5): one inn per faction, midpoint used
    { name = "Summit of Eternity", x = 0.709, y = 0.516 }, -- Sebelia (243815)
  },
  ["Mulgore"] = {
    { name = "Bloodhoof Village", x = 0.459, y = 0.642, faction = "Horde" }, -- Innkeeper Kauth (6747)
  },
  ["Orgrimmar"] = {
    { name = "Orgrimmar", x = 0.541, y = 0.684, city = true, faction = "Horde", region = "Durotar" }, -- Innkeeper Gryshka (6929), Valley of Strength
  },
  ["Redridge Mountains"] = {
    { name = "Lakeshire", x = 0.219, y = 0.448, faction = "Alliance" }, -- Innkeeper Brianna (6727)
  },
  ["Riverglades"] = {
    { name = "Farholde Keep", x = 0.646, y = 0.842, faction = "Alliance" }, -- Barracks Master Harlan (257595)
    { name = "Powderfuse Port", x = 0.788, y = 0.540 }, -- Innkeeper Zizplink (255894)
    { name = "Rog'mar", x = 0.580, y = 0.451, faction = "Horde" }, -- Innkeeper Toka (256675)
  },
  ["Shen'dralas"] = {
    { name = "Shen'dralas", x = 0.424, y = 0.697, city = true }, -- Adarien (252691); the inn has no own subzone, so the zone is the place
  },
  ["Silithus"] = {
    { name = "Cenarion Hold", x = 0.519, y = 0.392 }, -- Calandrath (15174)
  },
  ["Silverpine Forest"] = {
    { name = "The Sepulcher", x = 0.432, y = 0.413, faction = "Horde" }, -- Innkeeper Bates (6739)
  },
  ["Stonetalon Mountains"] = {
    { name = "Stonetalon Peak", x = 0.358, y = 0.057, faction = "Alliance" }, -- Innkeeper Faralia (16458)
    { name = "Sun Rock Retreat", x = 0.475, y = 0.621, faction = "Horde" }, -- Innkeeper Jayka (7731)
  },
  ["Stormwind City"] = {
    { name = "Stormwind", x = 0.604, y = 0.753, city = true, faction = "Alliance", region = "Elwynn Forest" }, -- Innkeeper Allison (6740), Trade District
  },
  ["Stranglethorn Vale"] = {
    { name = "Booty Bay", x = 0.270, y = 0.773 }, -- Innkeeper Skindle (6807)
    { name = "Grom'gol Base Camp", x = 0.315, y = 0.298, faction = "Horde" }, -- Innkeeper Thulbek (5814)
  },
  ["Swamp of Sorrows"] = {
    { name = "Stonard", x = 0.452, y = 0.567, faction = "Horde" }, -- Innkeeper Karakul (6930)
  },
  ["Tanaris"] = {
    { name = "Gadgetzan", x = 0.525, y = 0.279 }, -- Innkeeper Fizzgrimble (7733)
  },
  ["Teldrassil"] = {
    { name = "Dolanaar", x = 0.556, y = 0.598, faction = "Alliance" }, -- Innkeeper Keldamyr (6736)
  },
  ["The Barrens"] = {
    { name = "Camp Taurajo", x = 0.456, y = 0.590, faction = "Horde" }, -- Innkeeper Byula (7714)
    { name = "Ratchet", x = 0.621, y = 0.394 }, -- Innkeeper Wiley (6791)
    { name = "The Crossroads", x = 0.520, y = 0.299, faction = "Horde" }, -- Innkeeper Boorand Plainswind (3934)
  },
  ["The Hinterlands"] = {
    { name = "Aerie Peak", x = 0.142, y = 0.416, faction = "Alliance" }, -- Innkeeper Thulfram (7744)
    { name = "Revantusk Village", x = 0.781, y = 0.814, faction = "Horde" }, -- Lard (14731)
  },
  ["Thousand Needles"] = {
    { name = "Freewind Post", x = 0.461, y = 0.515, faction = "Horde" }, -- Innkeeper Abeqwa (11116)
  },
  ["Thunder Bluff"] = {
    { name = "Thunder Bluff", x = 0.458, y = 0.647, city = true, faction = "Horde", region = "Mulgore" }, -- Innkeeper Pala (6746), Lower Rise
  },
  ["Tirisfal Glades"] = {
    { name = "Brill", x = 0.617, y = 0.521, faction = "Horde" }, -- Innkeeper Renee (5688)
  },
  ["Undercity"] = {
    { name = "Undercity", x = 0.677, y = 0.379, city = true, faction = "Horde", region = "Tirisfal Glades" }, -- Innkeeper Norman (6741), The Trade Quarter
  },
  ["Westfall"] = {
    { name = "Sentinel Hill", x = 0.529, y = 0.537, faction = "Alliance" }, -- Innkeeper Heather (8931)
  },
  ["Wetlands"] = {
    { name = "Menethil Harbor", x = 0.107, y = 0.610, faction = "Alliance" }, -- Innkeeper Helbrek (1464)
  },
  ["Winterspring"] = {
    { name = "Everlook", x = 0.614, y = 0.388 }, -- Innkeeper Vizzie (11118)
  },
  ["Zephras Isle"] = {
    { name = "Shen'dar Village", x = 0.430, y = 0.432 }, -- Coriella Calmbreeze (254089)
    { name = "Valanaar", x = 0.622, y = 0.726 }, -- Donaal Downbreeze (255940)
  },
}
