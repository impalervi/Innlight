# Research synthesis: mage passage network addon for WoW Forever

Date: 2026-12-01. Compiled from code analysis of four shipped mage-network addons
(Magetunnel, Liminal Passage Network, LLPN, Forever Mage Network), OpenMap, the user's own
CogwheelRecruiter and HearthAndSeek projects, the LibSharedScrollsNetwork-3.0 source, and
web research.

## 1. The platform

- **WoW Forever** is Blizzard's "Classic+" (launched 2026-11-04). Codename *Camelot*.
  TOC `## Interface: 16001`, `GetBuildInfo()` reports "1.60.1",
  `WOW_PROJECT_ID == WOW_PROJECT_CAMELOT`.
- **The API is the modern retail stack** (C_Map, C_ChatInfo, C_FriendList, C_Item,
  C_PartyInfo, C_NameUtil, secret values, Midnight-era restrictions) over a level 1-60
  classic world plus new zones (Hyjal, Shen'dralas, Riverglades, Zephras Isle). Old classic
  globals (GetItemInfo, GetSpellInfo, UnitAura...) are gone.
- The map stack is present: `C_Map.GetMapArtLayers/GetMapArtLayerTextures`,
  `WorldMapFrame:AddDataProvider`, `MapCanvasDataProviderMixin`, `MapCanvasPinMixin`,
  `ScrollContainer:GetCurrentZoomRange`, `SetMouseWheelZoomMode` are used by CampingKit,
  Zygor, RXP and OpenMap on this install. Classic-era uiMapIDs are still valid
  (LibSharedScrollsNetwork hard-codes capitals 1453-1458). Nobody on this install creates a
  standalone `MapCanvasFrameTemplate` yet, so that is our first in-game spike.
- Forever quirks already documented in `CogwheelRecruiter/Forever/Platform.lua`:
  - force `C_FriendList.SetWhoToUi(true)` before `SendWho`, restore after;
  - the Who results UI is `LFGWhoListFrame` (Group Finder), not FriendsFrame;
  - player names are "First Surname" with no realm;
    `C_NameUtil.ReplaceSurnameSeparatorWithLinkSeparator` for exact queries;
  - `SendWho` is protected and hardware-event gated; disabling the clicked button
    *before* the call silently blocks it;
  - chat payloads can be secret values (`issecretvalue()` guard before pattern matching);
  - (un)registering events on Blizzard frames is guarded.

## 2. The mechanic

- Item **213548 "Scroll of Liminal Passage"**, consumable, stack 5, mage-only.
  Tooltip: *"Teleport to a party member. Both you and the target must be resting at an inn
  or city."* The traveller (caster) must be grouped with the host and **both** must be
  resting. Resting is `IsResting()` (true in inns and capitals). A Cozy Sleeping Bag also
  grants resting but the scroll cannot reach a player in one, except inside a capital
  (LibSharedScrollsNetwork checks auras 1331671 and 429960 for that).
- No cooldown documented. Level and acquisition details conflict across sources and do not
  matter to the addon.
- Casting: every shipped addon leaves the item use to a player click. Magetunnel drives it
  with a SecureActionButton macrotext
  `/target [@unit,exists,nocombat] unit` + `/use [@unit,exists,nocombat] item:213548`,
  refreshed in `PreClick`. Nobody calls `UseItemByName` from Lua (it would be blocked).
- After the cast the game offers the traveller a summon dialog (`CONFIRM_SUMMON`); accept
  only when the summoner is the host.
- Arrival detection used by LLPN: spellcast name containing "Liminal", bag-count delta,
  position jump of 25-50 yd, and the summon dialog.
- The social flow is always: traveller asks host, host invites, traveller reads scroll
  while both rest, optional tip by trade on arrival.

## 3. The four reference addons

| | Magetunnel (`Liminal`) | Liminal Passage Network (`LPN`) | LLPN | Forever Mage Network |
|---|---|---|---|---|
| Transport | addon msg over hidden channel **MageNet** + GUILD; WHISPER 1:1 | GUILD, PARTY/RAID, BNet game data, channel **LiminalPassageNet**, whisper gossip mesh | addon msg over hidden channel **LLPNet** | WHISPER only (opt-in "likes"); no presence |
| Prefix | `Liminal` | `LPN_NET_V1` | `LLPN` | `FMN` |
| Schema | `~`-delimited, 1-letter kind, additive per-field versioning | `\|`-delimited, 1-letter kind, version only in prefix | `~`-delimited, kind-tagged, version field | n/a |
| Heartbeat / TTL | 120 s / 300 s | 60 s / 240 s | 90 s / 2x beat + 30 | n/a |
| Discovery fallback | `/who` scrape with chat parsing | none | manual Who tab | `/who` only |
| Map | custom canvas, live Blizzard art tiles, fit-to-view, no pan/zoom, badge per zone | custom canvas, live art tiles, cursor-centred zoom 1.0-3.5, drag pan, drill-down, one pin per location | none | overlay on WorldMapFrame |
| UI | raw frames, 7-theme token system, pooled 16-row list, flipbook animation | classic Blizzard dialog chrome | raw frames, 3 palettes, large feature set (food/water/portal broker) | tooltip-skin single window |
| Resting check | `IsResting()` + toggle + scroll count | `IsResting()` + toggle | `IsResting()`, excludes sleeping bag | `IsResting()` + grouped |
| License | LICENSE file present | none stated | none stated | All Rights Reserved; Places.lua data is MIT via AllTheThings |

What is worth borrowing (ideas, never code):

- Magetunnel: theme-token table with a contrast corrector for light themes; the secure
  macro teleport button; additive protocol versioning; jittered replies.
- LPN: pre-clustering hosts into locations before drawing pins; pooled tiles and pins;
  a four-tier coordinate projection fallback; the "random mage, skip recently messaged"
  picker; the 1-click "invite mage" banner for hosts.
- LLPN: arrival detection trio; staleness = 2 x heartbeat + buffer; tip fee field.
- FMN: pre-filling the chat edit box instead of sending whispers blind.

## 4. The interoperability answer

Other networks on CurseForge: *Liminal Passage* by cptn-cosmo (prefix `LIMPASS`, channel
`LiminalPassage`), *LiminalNetwork* by blakeanedved, *Liminal Link* by esidebill, *Portaxi*
(channel `PortaxiNet`, mage portals + warlock summons).

**LibSharedScrollsNetwork-3.0** (https://github.com/exeDavid/LibSharedScrollsNetwork,
MIT, r9, Interface 16001) is a real, open, embeddable library that already powers
LiminalNetwork and Liminal Link. Verified from source:

- prefix `LiminalPassage`, hidden channel `LiminalPassageNet`, protocol `"1"`,
  caret-delimited `op^protocol^fields...`, fields sanitised to 48 bytes, 255-byte messages;
- hosts carry name, zone, subzone, class, level, faction, server number, uiMapID, x, y;
- it lists the player (any class) while resting, out of the group finder, with room in the
  group; answers asks; sends the party invite itself; tracks trips (Coming / Cancelled /
  Arrived); handles channel slots, passworded or banned channels, cross-server whisper
  failures, and newer protocol versions;
- LibStub-versioned: the newest copy any loaded addon carries takes over.

Conclusion: adopt the library as the presence and invite layer. We get instant interop
with every addon that embeds it, and we do not have to design, ship or police a wire
protocol. Optional later: listen-only bridges that decode Magetunnel, LLPN and LPN presence
messages into our model, each costing one of the ~10 chat channel slots. There is no
community standard beyond this library; nobody is bridging today.

## 5. /who scanning facts

- All scanners converged on **5 s between queries, 8 s answer timeout, 50-result cap**.
- Query shapes: `c-"Mage" z-"Zone"` or the plain zone name.
- `/who` returns only the **zone**, never the subzone, and cannot tell whether a player is
  resting. A hard scan can prove "a mage is in Elwynn Forest" but never "in the Goldshire
  inn". Settlement-level markers are only possible from broadcast presence.
- Scans are therefore one-shot, user-triggered "direct destination" queries, never a live
  map layer. CogwheelRecruiter's Forever platform shim is reusable as-is.

## 6. Map rendering options

1. **Own `MapCanvasFrameTemplate` instance** (Blizzard's engine behind the World Map, Flight
   Map and Battlefield Map): native art tiles, smooth zoom toward a target, drag pan, click
   drill-down, pooled pins that stay constant size on screen, data providers. No art
   redistribution, no secure WorldMapFrame taint. Untested on Forever: spike #1.
   Fallback: a hand-built canvas from `C_Map.GetMapArtLayerTextures` like Magetunnel/LPN.
2. Overlay on the real WorldMapFrame through a data provider (CampingKit does this on
   Forever). Cheap, but we want our own window; keep as an optional extra later.
3. OpenMap-style stitched world: ships pre-baked Blizzard art (licence-ambiguous), huge.
   Only its easing math is worth borrowing: zoom moves in log space,
   `z = exp(log z + (log target - log z) * (1 - exp(-dt * 14)))`, anchored at the cursor;
   glides use smoothstep over 0.4 s.

Pin constant size: the default `MapCanvasPinMixin` behaviour sets pin scale to
1 / canvasScale, so pins stay the same size on screen while the map zooms.

Projection between maps: `C_Map.GetMapRectOnMap(zoneID, targetID)` lerp when the zone is a
descendant of the shown map, otherwise `GetWorldPosFromMapPos` then
`GetMapPosFromWorldPos`.

## 7. Data

- No shipped addon has a curated inn list with coordinates we may reuse. Magetunnel has
  settlement names per zone plus town coordinates (its own data); FMN's Places.lua is MIT
  via AllTheThings but is generic POI geometry, not inns.
- Best own source: innkeeper NPC coordinates (Wowhead Forever, or in-game). The user already
  owns a scraping pipeline (HearthAndSeek Tools/). Cheapest bootstrap: an in-game
  `/inn mark` command that records the current map, position and subzone while standing at
  an innkeeper, then exporting the saved variable to `Data/Settlements.lua`.
- Host positions from the library (map, x, y) are matched to the nearest settlement within
  a small radius; unmatched hosts fall back to a zone-level marker.
- uiMapIDs are resolved at runtime by indexing every descendant of the world map by name,
  so Forever's new zones need no hand-maintained ID table.

## 8. Comms constraints

- `C_ChatInfo.SendAddonMessage` to `CHANNEL` works on retail-stack clients; LLPN, Magetunnel
  and the library rely on it on Forever. LPN added a visible-chat fallback for when a
  channel refuses addon messages; the library handles passworded and banned channels.
- 255 bytes per message, 16-char prefix, roughly a 10-message burst then 1 message/s per
  prefix. Trial accounts may be unable to send addon messages (unverified).
- A character can join at most 10 channels; General, Trade, LocalDefense, LFG and World
  take about five. The library's `SetSpareSlots(n)` keeps room for the player's own.
