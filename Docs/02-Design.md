# Innlight: design and prototype spec

**Innlight** ("every lit inn is a mage waiting"). Slash commands `/inn` and `/innlight`.

## 1. One-line pitch

A sleek map of Azeroth that lights up every inn where a mage can be reached with a Scroll of
Liminal Passage, with one click to ask, one key to step through, and your own words and tip.

## 2. Principles

1. **UI first.** WoW-native and quiet: one window built from Blizzard's own templates, laid
   out like the World Map with its quest log. Motion is subtle (fades), never flashy.
2. **The map is the real map.** We instantiate Blizzard's own map canvas, so pan, zoom,
   drill-down and art are exactly what the player already knows from the World Map.
3. **Markers are destinations, not people.** One marker per settlement that has at least
   one reachable mage. Counts and names live in the tooltip and the side panel.
4. **Presence over scanning.** Live data comes from the shared network library. `/who`
   scans are an explicit, user-triggered fallback for one destination at a time.
5. **Interoperate, don't fragment.** Ship LibSharedScrollsNetwork-3.0 unmodified. Never
   invent a fifth wire protocol.
6. **Never act for the player.** Invites, scroll reading and summons are hardware clicks on
   secure buttons. Whispers are either sent on a click or pre-filled in the chat box.

## 3. Scope by version

| Version | Goal | Contents |
|---|---|---|
| v0.1 spike | Validate the two risky assumptions in-game | Window shell, embedded `MapCanvasFrameTemplate` with demo markers, fallback canvas, `/inn api` diagnostics, library wired for listing and host display |
| v0.2 | Real trips | Ask / Answered flow, invite accept, secure "step through" button, summon accept, Arrived; whisper template + tip settings; host-side "someone is coming" toast |
| v0.3 | Direct destination scan | `/who` scan for a chosen zone using the Forever platform shim; zone-level markers tagged "scan" with age |
| v0.4 | Data | Curated settlement table from innkeeper positions; in-game `/inn mark` collector; nearest-settlement matching |
| v1.0 | Polish | Minimap button, onboarding card, favourites, keybinding, settings page, light theme, optional bridges to Magetunnel / LLPN / LPN presence |

## 4. Architecture

```
Innlight/
  Innlight.toc
  Libs/LibStub, Libs/LibSharedScrollsNetwork-3.0   (vendored, unmodified, MIT)
  Core/Init.lua        namespace, saved variables, slash commands, event hub
  Core/Platform.lua    Forever shim: project detection, SendWho wrapper, name helpers
  Core/Theme.lua       design tokens + tiny style helpers
  Core/Maps.lua        world map discovery, zone index by name, projection utilities
  Core/Model.lua       destinations model (settlements with hosts), merge rules, events
  Core/Network.lua     wrapper around LibSharedScrollsNetwork (listing, hosts, asks)
  Core/Scan.lua        /who direct-destination scan (v0.3)
  Core/Trip.lua        the trip state machine (v0.2)
  Data/Settlements.lua inn settlements: zone name -> { {name, x, y}, ... }
  UI/Templates.xml     pin template (MapCanvasPinMixin-based)
  UI/Widgets.lua       wrappers over Blizzard templates (buttons, checks, insets, list)
  UI/Window.lua        main window shell and layout
  UI/MapView.lua       embedded map canvas + data provider + fallback canvas
  UI/ListView.lua      right sidebar: search, host switch, destinations list
  UI/MapPreview.lua    compact mode: static zone map of the selected destination
  UI/DetailView.lua    selected destination: hosts, ask, whisper, invite, scan
  UI/Settings.lua      settings pane
  scripts/deploy.ps1   mirror to the _forever_ install (full sweep)
  Docs/
```

All files start with `local ADDON, NS = ...` and attach to `NS`. No Ace3. LibStub only
for the network library (and later LibDataBroker/LibDBIcon for the minimap button).

### 4.1 Saved variables (`InnlightDB`)

```lua
NS.DEFAULTS = {
  shareLocation = true,      -- share where you rest (lib:SetOpen); replaces listMe
  friendsOnly = false,       -- lib:SetAudience("friends")
  spareSlots = 1,            -- lib:SetSpareSlots
  confirmVisitors = false,   -- lib:SetInviteCheck popup
  whisper = "Hi {name}! Could I liminal-passage to you in {town}? {tip}",
  tipText = "I'll tip you on arrival!", -- {tip} in the whisper; empty means no tip
  showSelf = true,           -- show own position on the map
  showOnlineList = true,     -- list the Liminal Network section
  window = { x = nil, y = nil }, -- saved window position
  debug = false,             -- debug chatter (/inn debug)
  compact = false,           -- compact window (spec 5.5), /inn compact
  worldMapSpots = true,      -- our discs on Blizzard's world map (spec 5.6)
  worldMapSpotAlpha = 0.6,   -- their resting opacity
  hideOtherFaction = false,  -- leave the other faction's inns out of lists and "?" discs
}
```

Not defaults but kept in `InnlightDB`: `sharingNoticeShown` (the one-time sharing notice,
4.5).

Placeholders in `whisper`: `{name}` host first name, `{town}` settlement or subzone,
`{zone}`, `{tip}` the tip text, trimmed (empty: no tip).
Output is capped at 255 bytes.

Migration (on load, before the defaults fill gaps): the old default text "Tip on arrival!"
(never edited) is replaced by the new default; a saved `tipType == "gold"` becomes
`tipText = "I'll tip <tipGold or 1>g on arrival."` and a saved `tipType == "none"` becomes
`tipText = ""`, once; then `tipType` and `tipGold` are dropped (there is no tip switch any
more, an empty tip text means no tip).

### 4.2 Model

```lua
destination = {
  key       = "Elwynn Forest/Goldshire",  -- zoneName .. "/" .. townName
  town      = "Goldshire",                -- settlement name; the zone name for zone-level
  zone      = "Elwynn Forest",
  mapID     = 1429,                       -- zone uiMapID (resolved at runtime by name)
  x, y      = 0.437, 0.658,               -- normalized on mapID
  level     = "town" | "zone",            -- marker granularity
  city      = true | nil,                 -- a capital: the whole zone is this destination
  transient = true | nil,                 -- an empty zone pick (EnsureZone), not a real find
  hosts     = { { name, full, class, level, faction, since, source = "net"|"scan", x, y } },
  updated   = time(),
}
```

Merge rules:
- Capitals are one destination. `Data/Settlements.lua` marks Stormwind, Ironforge,
  Darnassus, Orgrimmar, Thunder Bluff and Undercity with `city = true`; every host in such
  a zone (network or scan) lands on that city entry, town-level, whatever its position or
  subzone.
- Elsewhere a library host with `map`,`x`,`y` matches the nearest settlement of the zone
  within 0.06 normalized distance. `map` may be the zone or one of its child maps (walked
  up through parents; the point is projected onto the zone map). Else, if `subzone` equals
  a settlement name (case-insensitive), that settlement; else the zone-level destination at
  the zone's centre, named after the zone (`town = zoneName`).
- `/who` results are stored per destination key and expire after 15 minutes (a search that
  got no answer, `timedOut`, after 60 s, see 4.7). A whole-zone search lands on the
  zone-wide destination (the city in a capital zone); a town search (plain text
  `"<town>"`, see 4.7) lands on that settlement's town-level destination at the
  settlement's coordinates (key `zoneName .. "/" .. townName`). Both are tagged `scan`,
  and each destination carries its own `scannedAt`. In a capital zone the city's town
  search and the zone search are one record. A player a town search found shows on that
  town only, not again on the zone-level destination; if two town searches of a zone list
  the same player, the newer one keeps them. A scanned player who is also a network host is
  listed once, as the network host: the full names must be equal ("First-Surname" link
  form folded), or the scanned name has no surname and equals the host's first name. A
  scanned "First Other" is never hidden behind a network "First".
- Host order inside a destination (`NS.Model.SortHosts`): network hosts first, in the
  order the library returned them, then scanned players in the order `/who` returned
  them. Never sorted by level.
- Model fires `NS.Events:Fire("DESTINATIONS_CHANGED")`; UI refreshes are coalesced to one
  per frame with a dirty flag.

Selection and empty zones:
- `NS.Model.EnsureZone(zoneID) -> dest`: the zone's existing zone-wide destination, or a
  new empty one (`hosts = {}`, `transient = true`) stored in `NS.Model.destinations`, so
  any zone picked in the UI opens even with nobody there.
- `NS.Model.EnsureTown(zoneID, townName) -> dest`: the same for one settlement of the zone
  (case-insensitive): its existing town-level destination or a new empty transient one at
  the settlement's coordinates. A capital zone gives its city destination whatever the
  name; no name, or the zone's own name, gives `EnsureZone`'s destination; an unknown
  map or a name that is not a settlement of that zone gives nil.
- `NS.Model.ScanInfo(zoneID, townName) -> scannedAt, count, capped, found, timedOut | nil`:
  the latest unexpired search of that place (the town's own search for a settlement, else
  the whole-zone search); `count` = players kept, `found` = players there before the
  `NS.SCAN_MAX` cut, `timedOut` = the `/who` got no answer (count 0 means unknown).
- `NS.SettlementsByZone(zoneID) -> { {name, x, y, city}, ... } | nil`: a zone's
  settlements in data order (read-only entries), for the UI's town picker;
  `NS.Model.ZoneForSettlement(name) -> zoneID, zoneName, townName | nil`
  (case-insensitive).
- Kept destinations: `NS.Model.keepKeys` is a set `{ [key] = true }` (the current search's
  destination keys, see below; the UI may add its own) and `NS.Model.keepKey` (set by the
  UI) is the selected destination's key, kept the same way. `Rebuild` keeps every kept
  destination (same table, emptied, `transient`) when no host lands there any more and
  drops every other empty one. A transient destination that gains hosts stops being
  transient. A kept destination whose search found nobody stays empty and transient with
  `scannedAt` set, so the UI can show "0 scanned".
- `NS.Model.Sorted()` leaves out empty transient destinations.
- `NS.Model.SourceSummary(dest) -> "net" | "scan" | "mixed"` for the list dot: green when
  any host is a network host, amber only when every host is scan-only.

Search plans (Forever runs every `/who` only inside a hardware event, so a zone search is
a plan the UI walks one click at a time; never chained):
- `Data/Settlements.lua` capitals carry `region` (the surrounding zone): Stormwind ->
  Elwynn Forest, Ironforge -> Dun Morogh, Darnassus -> Teldrassil, Orgrimmar -> Durotar,
  Thunder Bluff -> Mulgore, Undercity -> Tirisfal Glades.
  `NS.Model.CapitalsInRegion(zoneID) -> { {zoneID = capital zone, name = city}, ... }`.
- `NS.Model.SearchPlan(zoneID, townName?) -> plan | nil`: `{ kind = "zone"|"town"|"capital",
  zoneID, zoneName, townName, steps }`, each step `{ kind, zoneID, zoneName, townName,
  label, key, destKey }`. Zone search (no town, or the zone's own name): one `zone` step
  (label = zone name); the zone's towns and the region's capital are not added as extra
  steps. Town search: one `town` step; a capital zone: one `capital` step
  (`plan.townName` = the city). `key`/`destKey` is the destination the step fills,
  created empty and transient (`EnsureTown`/`EnsureZone` rules). nil for an unknown map
  or a name that is not a settlement of the zone.
- `NS.Model.SetCurrentSearch(plan|nil)` / `GetCurrentSearch()`: while a plan is current
  its keys are in `keepKeys` (missing step destinations are re-created on `Rebuild`);
  clearing or replacing it takes out only its own keys, so its empty destinations go on
  the next `Rebuild`. Fires `SEARCH_CHANGED(plan|nil)`. `InCurrentSearch(destKey) -> bool`.
- `NS.Model.StepStatus(step) -> { searchedAt, count, found, capped, timedOut, online,
  scanned }`: `ScanInfo` of the step's place plus its destination's hosts (`online` =
  source `net`, `scanned` = source `scan`). `NS.Model.NextStep(plan?) -> step, index |
  nil`: the first step not searched in the last 15 minutes, or whose search got no answer. `NS.Model.RunStep(step) -> ok, why` =
  `NS.Scan.Request(step.zoneID, step.townName)`, called by the UI inside the click.

### 4.3 Maps (`Core/Maps.lua`)

- `NS.Maps.WorldMapID()`: walk `C_Map.GetMapInfo(parentMapID)` up from
  `C_Map.GetBestMapForUnit("player")` until `mapType == Enum.UIMapType.World`; cache.
  Fallback 947.
- `NS.Maps.IndexZones()`: `C_Map.GetMapChildrenInfo(worldID, nil, true)` -> table
  `nameLower -> mapID` for mapType Zone and Continent; include capitals. When the call
  fails the index stays unbuilt and the next lookup retries, at most every 30 s.
- `Core/Reveal.lua` (every zone drawn as discovered): `NS.Reveal.Pieces(mapID)` -> list of
  `{ x, y, w, h, ids }`, the pieces `C_MapExplorationInfo.GetExploredMapTextures` returns
  (mouse-over-only ones skipped) plus the static pieces of `NS.MapReveal[artID]`
  (Data/Reveal.lua, OpenMap, MIT) not covered by an explored one; the static table is
  parsed once per art id. `NS.Reveal.TileSpecs(piece)` -> list of `{ fileID, x, y,
  pixelW, pixelH, fileW, fileH }` (256 px tiles, last row/column trimmed, file sizes
  padded to a power of two from 16). Ids in `NS.Reveal.BAD_IDS` (135757) are never
  handed out. The UI only places the textures.
- `NS.Maps.Project(fromMapID, x, y, toMapID)`: identity if equal; else
  `C_Map.GetMapRectOnMap(fromMapID, toMapID)` lerp when it returns a rect; else
  `GetWorldPosFromMapPos` then `GetMapPosFromWorldPos(continent, pos, toMapID)`. Returns
  nil when the point is not on `toMapID`.

### 4.4 Map engine (`UI/MapView.lua`)

Primary path, all calls wrapped in `pcall` with a one-line diagnostic on failure:

```lua
local canvas = CreateFrame("Frame", "InnlightMapCanvas", parent, "MapCanvasFrameTemplate")
canvas:SetAllPoints(parent)
canvas:SetShouldZoomInOnClick(true)
canvas:SetShouldNavigateOnClick(true)
canvas:SetShouldPanOnClick(false)
canvas:SetShouldZoomInstantly(false)
canvas:SetMouseWheelZoomMode(Enum.UIMapMouseWheelZoomBehavior and ... or MAP_CANVAS_MOUSE_WHEEL_ZOOM_BEHAVIOR_SMOOTH)
canvas:GetPinFrameLevelsManager():AddFrameLevel("PIN_FRAME_LEVEL_INNLIGHT")
canvas:AddDataProvider(NS.MapView.provider)   -- CreateFromMixins(MapCanvasDataProviderMixin)
canvas:SetMapID(NS.Maps.WorldMapID())
```

Data provider: `OnAdded`, `OnMapChanged -> RefreshAllData`, `RemoveAllData ->
RemoveAllPinsByTemplate("InnlightPinTemplate")`, `RefreshAllData` projects every
destination onto `self:GetMap():GetMapID()` and calls `AcquirePin("InnlightPinTemplate",
destination)`. Pin mixin: `OnLoad` -> `UseFrameLevelType("PIN_FRAME_LEVEL_INNLIGHT")`,
`SetScalingLimits(1, 1.0, 1.0)` is NOT used (default 1/canvasScale keeps pins constant);
`OnAcquired(dest)` -> `SetPosition(px, py)`, fill texture/count; `OnMouseEnter/Leave`
tooltip; `OnClick` selects the destination (left) or navigates up (right, handled by canvas).

Zone-level vs town-level: at World or Continent map show one pin per zone (sum of hosts);
at Zone map show town pins. Decide by `C_Map.GetMapInfo(mapID).mapType`.

Navigation helpers: `MapView:ShowDestination(dest)` sets map to `dest.mapID` and pans to the
pin: `canvas.ScrollContainer:SetPanTarget(x, y)`; zoom via
`canvas.ScrollContainer:SetZoomTarget(canvas.ScrollContainer:GetScaleForMaxZoom())`.
"World" button: `canvas:SetMapID(worldID)`. "Up" button: `canvas:NavigateToParentMap()`.

Self marker: the player's own position via `C_Map.GetPlayerMapPosition` projected like a
destination; drawn with a distinct small pin when `showSelf`.

Fallback path (if `MapCanvasFrameTemplate` is missing or `SetMapID` errors): a static
fit-to-view canvas built from `C_Map.GetMapArtLayers` + `GetMapArtLayerTextures`, pooled
textures, click-to-drill-down via `C_Map.GetMapInfoAtPosition`, right-click up, pooled pin
buttons. Smoothness is not expected on this path; its job is to keep the window usable.

`/inn api` prints which path is active and the availability of each API used.

### 4.5 Network (`Core/Network.lua`)

```lua
local lib = LibStub("LibSharedScrollsNetwork-3.0")
NS.Network.SetShare(on)     -- the share setting only: db.shareLocation = on; lib:SetOpen(on)
NS.Network.ApplySettings()  -- at login and after any other network setting changes:
  lib:SetAudience(db.friendsOnly and "friends" or "all")
  lib:SetSpareSlots(db.spareSlots)
  lib:SetInviteCheck(NS.Network, db.confirmVisitors and ConfirmVisitor or nil)
Login: lib:SetOpen(db.shareLocation) once, then ApplySettings()
lib.RegisterCallback(NS.Network, "HostsChanged", ...)   -> Model.SetNetworkHosts(lib:GetHosts())
lib.RegisterCallback(NS.Network, "ListingChanged" | "ConnectionChanged" | "Answered" | "Coming" | "Cancelled" | "Arrived" | "NewerProtocol", ...)
Window OnShow -> lib:Refresh(false)   (no owner: the channel is held for the session)
```

- Location sharing is automatic: `db.shareLocation` (default on) replaces the old "list me
  as a host" switch `listMe`. A saved `listMe` is dropped without carrying its value over
  (it only ever defaulted off; it was never a real opt-out), and the player is told once
  in chat: "Innlight now shares your inn with other Liminal Network users while you rest.
  Turn it off in Settings if you prefer." (`db.sharingNoticeShown`).
- `lib:SetOpen` is called only from the share setting (`NS.Network.SetShare(on)`: the
  settings toggle and `/inn share on|off`) and once at login, never from `ApplySettings`
  (AGENTS.md). `NS.Network.SetOpen` is an alias of `SetShare` for older callers.
- `confirmVisitors`: the check shows `StaticPopupDialogs["INNLIGHT_VISITOR"]` ("<name>
  (<class> <level>) wants to teleport to you. Let them?"). Accept -> `answer(true)`,
  Decline/Escape -> `answer(false, "busy")`; a timeout is left to the library (it says
  "busy" after 20 s).
- `NS.Network.Status()` -> `{ listed, listedWhy, connected, connectedWhy, hosts, online,
  sharing }`; `online` = hosts on the shared list, `hosts` = every host shown (scans too).
- `NS.Network.Ask(name)`, `NS.Network.Arrived(name)` are guarded passthroughs.

Rules from AGENTS.md: never touch `LiminalPassageNet` or the `LiminalPassage` prefix
ourselves; never read lib internals; show host text as plain text; the scroll is read from a
secure button only.

### 4.6 Trip (`Core/Trip.lua`)

The scroll takes a mage to ANY party member resting at an inn or city. Core keeps one trip
at a time as state the UI renders; nothing here reads the scroll (only a secure button the
player clicks does) and **nothing accepts a party invite**: the player clicks the game's own
invite dialog. The one thing taken for the player is the summon, and only from the host
within 2 minutes of the player reading the scroll.

- `NS.Trip.CanTeleportTo(fullName) -> ok, why`, why in `"notmage" | "noscroll" |
  "notresting" | "notinparty" | "combat"` (checked in that order; resting is the player's
  own `IsResting()`). `NS.Trip.Explain(why)` gives the tooltip sentence.
- `NS.Trip.InParty(fullName) -> unit|nil` and `NS.Model.HostInParty(host|name) -> unit|nil`
  (`NS.Platform.PartyUnitFor`: case-insensitive, "First-Surname" accepted; two full names
  must match in full, and only a name missing its surname matches on the first name; an
  exact full name wins). `NS.Platform.SameName(a, b, strict)`: `strict` (the summoner check)
  also requires a first-name-only match to be unambiguous in the group.
- `NS.Trip.MacroFor(fullName)` -> `"/target partyN\n/use [@partyN,nocombat] item:213548"`
  (or `raidN`); nil when they are not in the group. Only the unit token and item id go in the
  macro, never a name another player sent. The UI sets it on a secure button out of combat.
- States, forward only: `requested` (Passage sent) -> `invited` (the library's yes, detail =
  who invites; or `PARTY_INVITE_REQUEST` from the host or that leader) -> `party` (host in
  the group, detail = unit; `Start` and a Passage answer re-check the roster at once, so a
  host already in the group reaches it with no roster event) -> `cast`
  (`UNIT_SPELLCAST_START/SUCCEEDED` on the player whose spell id is the scroll's
  (`C_Item.GetItemSpell(213548)` -> name, spellID; table or bare id accepted), else whose
  spell name is the item's spell name or contains "Liminal"; or the scroll count dropping by
  one) -> `summoned` (`CONFIRM_SUMMON` whose summoner is the host by the strict name check,
  **only while the trip is `cast` and the cast was at most 2 minutes ago**:
  `C_SummonInfo.ConfirmSummon` in pcall, falling back to the globals; detail `"confirm"`
  when the call failed and the popup is left for the player. In every other state, a summon
  from the host (warlock, meeting stone, ritual, a stale cast) is left to the player and
  ConfirmSummon is never called) -> `arrived`. From `cast` on, until the trip expires, the
  position is sampled every second and on `ZONE_CHANGED_NEW_AREA` / `PLAYER_ENTERING_WORLD`:
  a teleport (a jump of more than 100 yards or a continent change; on a zone event with no
  comparable position, the zone change itself) is the arrival only when a summon from the
  host was taken in the last 60 s: our ConfirmSummon worked, or the host's popup closed
  early (`GetSummonConfirmTimeLeft`, guarded, went from > 1.5 s to 0: the player clicked it,
  however late). With no popup timer on the client, a teleport while `summoned` counts.
  `CANCEL_SUMMON` after the host's popup (not within 10 s of our own confirm) ends the trip
  (`NS.Trip.Cancel("declined")`: TRIP_CHANGED(host, nil, "declined"), lib `Cancel` for a
  Passage trip). On arrival: `NS.Network.Arrived(name)` (lib `Arrived`), then
  `C_PartyInfo.LeaveParty()` when `db.leavePartyAfterTrip` (default off) and the player was
  not grouped when the trip started. An arrived trip shows for 30 s, then clears. No
  progress for 10 minutes cancels it.
- `NS.Trip.Start(fullName, source)`: source `"passage"` (from `NS.Network.Ask`, state
  `requested`) or `"manual"`. Manual trips start by themselves for a mage with no trip under
  way: an invite from a listed host (any destination) -> `invited`; a listed host joining
  the group -> `party`. "Joining" is relative to a roster snapshot: the first
  `PLAYER_ENTERING_WORLD` after a login or /reload takes the baseline (roster checks in the
  next 5 s only record), and each roster check compares with the previous snapshot, so
  members already in the group before a /reload never start one. Not for a mage on the way
  to the player (VISITOR coming), nor while a visitor who arrived or cancelled, or a host
  whose trip just ended, is still in the group (the quiet list). A manual `invited` trip
  clears on `PARTY_INVITE_CANCEL` ("invitecancel") or 60 s after the invite with no group
  change ("noinvite").
- `NS.Trip.Status() -> { host, state, since (time()), detail, source, leader, unit }` or nil
  when there is no trip; `NS.Trip.StateFor(fullName) -> state, detail`;
  `NS.Trip.Label(state)`; `NS.Trip.Cancel()` clears it and calls lib `Cancel` for a Passage
  trip. `/inn trip` prints it, `/inn cancel` cancels.
- Events: `TRIP_CHANGED(fullName, state, detail)` on every change (state nil = trip ended,
  detail the reason: an answer such as `"busy"`, `"cancelled"`, `"expired"`, `"done"`,
  `"declined"`, `"invitecancel"`, `"noinvite"`);
  `PARTY_CHANGED` once per frame after `GROUP_ROSTER_UPDATE` / invite events.
- Passage answers (`Core/Network.lua`): `Answered` records `host.answer` (`"yes" | "busy" |
  "rest" | "combat" | "no" | "noanswer" | "offline" | "unlisted" | "closed"`) and
  `host.answerAt` (kept across rebuilds for 15 minutes), feeds the trip (a no ends a trip
  still `requested`) and fires `TRIP_CHANGED`. Chat lines only in debug.

Host side: `Coming`/`Cancelled`/`Arrived` fire `VISITOR(kind, name, mage)` (kind
`"coming" | "cancelled" | "arrived"`) for the UI toast, chat only in debug; with
`confirmVisitors` on, the popup above decides each invite. A visitor that arrived or
cancelled goes on the quiet list (kept while they are in the group), so the mage now
resting and listed in the player's party does not start a trip of the player's.

UI (`UI/DetailView.lua`): the trip banner shows for any trip under way, whatever destination
is shown; the Passage icon rests (dimmed) while a trip to that host is under way in any
state, so a second click cannot get the library's "asking".

### 4.7 Scan (`Core/Scan.lua`, v0.3)

`NS.Scan.Request(zoneID, townName?)` from a hardware click/Enter/slash: the Platform shim
forces `SetWhoToUi(true)`, sends one `/who` with no class filter (any class can host),
waits for `WHO_LIST_UPDATE` (8 s timeout), reads `GetNumWhoResults/GetWhoInfo`: excludes
the player, dedupes, filters rows by area (below), keeps the first `NS.SCAN_MAX` (20) in
the order the server sent them (never sorted). `capped` when the raw count is >= 50.
Feeds `Model.SetScanResults(zoneID, zoneName, players, townName, capped, found, timedOut)`
(15 min TTL) and enforces a 5 s cooldown. Never auto-chained: every `/who` is sent from
its own click or key press (`NS.Model.RunStep`, 4.2). `/inn scan <zone or town>` sends one
`/who` the same way.

Zone search: a single step. `z-"<localized zone>"`; the `z-` filter is a substring match
("Ironforge" also finds "Old Ironforge"), so a row is kept when its `area` is the zone or
resolves to it; an unreadable (secret) `area` is trusted to the filter. The zone's towns
and its region's capital are not walked as extra steps.

Town search: the plain-text query `"<town>"` (the same as a hand-typed `/who Darkshire`;
the `z-` filter did not match town names on Forever), using the name as written in
`NS.Settlements` (the game's subzone name, e.g. "The Crossroads"). Rows still name the
zone, and plain text also matches player and guild names, so: a row whose `area` names the
town is kept; a row placed only by its zone is dropped when the player's name or guild
contains the town's name; an unreadable `area` is dropped. Results are attributed to that
settlement (4.2). A capital's city searches its whole zone (`z-"Stormwind City"`; the city
is the zone) but keeps `townName`; a name that is not a settlement of the zone falls back
to a whole-zone search with `townName = nil`. `NS.Scan.Status()` reports `townName` (nil
for a whole-zone search) and `timedOut`. `NS.Scan.Resolve(query)` returns `zoneID,
zoneName, townName`.

Timeout: no `WHO_LIST_UPDATE` in 8 s is NOT "0 players": a server throttle or a silently
blocked `SendWho` looks the same. It is stored with `timedOut = true` and expires after
60 s; `NS.Model.ScanInfo` returns `scannedAt, count, capped, found, timedOut`,
`NS.Model.StepStatus` carries `timedOut`, `NS.Model.NextStep` offers the step again, and
the UI shows "No answer · try again".

Chat: the "Searched <place>: N players" / "(first 20 shown)" / "(50+ there, list
capped)" / "no answer" lines and the per-row diagnostics are debug-only (`/inn debug`).
Only a search that could not be sent ("Search not sent: ...") prints normally.

Window cleanup: right before `SendWho` it snapshots which of `PVEFrame`, `LFGParentFrame`,
`FriendsFrame`, `WhoFrame`, `LFGWhoListFrame` are visible, and takes a second snapshot
1.5 s after the send (`C_Timer.After`, guarded). Only windows that turned visible within
those 1.5 s count as opened by the `/who`; a window that appears later was opened by the
player and is never closed. On results or timeout (and again 0.2 s later), and at the
1.5 s snapshot when the search has already finished, those windows are closed with
`HideUIPanel` (pcall, `frame:Hide()` as fallback). There is no "failed once" memo: a
blocked hide in combat arrives as an `ADDON_ACTION_BLOCKED` event no pcall can catch, so
nothing is closed in combat at all. A child of a window the player already had open is
left alone, and `SetWhoToUi` is restored to Blizzard's rule (on while `LFGWhoListFrame`
or `WhoFrame` is visible). Events: `SCAN_STARTED(zoneID, zoneName,
townName)`, `SCAN_FINISHED(zoneID, zoneName, count, capped, found, townName)`,
`SCAN_FAILED(zoneID, why, townName)`; `townName` is nil for a whole-zone search.

## 5. UI spec (WoW-native)

The window looks like the World Map with its quest-log sidebar: Blizzard templates and
proven texture paths only, no flat panel fills. Indicators are the game's own art (friends
list status dots, class icons, minimap-button pins), never home-made circles.

### 5.1 Window (1000 x 640, `ButtonFrameTemplate`, `InnlightFrame`)

```
 (mug) ------------------------- Innlight ---------------------------------- [_][x]
 |  Azeroth > Eastern Kingdoms > Elwynn Forest   hint | [Elwynn Forest          ] v|
 | +-------------------------------------------------+| Searched ----------------- |
 | |                                                 || [-] Elwynn Forest 3 players|
 | |                                                 ||   o Stormwind     2 online |
 | |                                                 ||     Goldshire   0 scanned  |
 | |                                                 ||     Elwynn F… not searched |
 | |             (map canvas, Inset)                 |+----------------------------+
 | |                                                 || Goldshire                  |
 | |                                                 || Elwynn Forest . 2 players  |
 | |                                                 || (M) Jaina      [P][W][I][T]|
 | |                                                 ||     Level 60 . listed 5m   |
 | |                                                 || (P) Modera        [W][I][T]|
 | |                                                 ||     Level 45 . scanned 2m  |
 | |                                                 || -------------------------- |
 | |                                                 || [ Search Elwynn… (3 of 3) ]|
 | +-------------------------------------------------+| Searched 2m ago . 0 players|
 | o Connected . 12 Liminal Network players online             (scroll) x3  (gear) |
```

- Shell: `ButtonFrameTemplate` with `SetTitle("Innlight")` and the portrait set to
  `Interface\Minimap\Tracking\Innkeeper` over the minimap's dark disc. Dragged by the title area,
  closes on Escape (`UISpecialFrames`), fades in over 120 ms, position saved in `db.window`.
  `MEDIUM` strata and `SetToplevel(true)`: other panels may cover it, a click on it raises it.
  Not clamped (`SetClampedToScreen(false)`): it may hang off any edge; on show and after a
  drag it is nudged back only as far as needed to keep 40 px of the title bar on screen.
  Fallback when the template is missing: `BackdropTemplate` with
  `UI-DialogBox-Background`/`-Border`, `UIPanelCloseButton`, same layout.
- Compact/Full switch: the world map's own maximize / minimize pair,
  `CreateFrame("Frame", nil, window, "MaximizeMinimizeButtonFrameTemplate")` (pcall), anchored
  RIGHT to the template's `CloseButton` LEFT, raised above the title bar and the drag area
  (which stops short of it). `SetOnMaximizedCallback` opens the full window,
  `SetOnMinimizedCallback` the compact one; a callback only acts while the mouse is over the
  switch (a call the template makes on its own is undone a frame later). Only one of the
  pair shows, so a click always switches to the other mode (`not db.compact`), whichever
  callback the template runs, and the look is re-applied a frame later. Its state follows
  `db.compact` (full: maximized, the minimize button shows; compact: minimized, the
  maximize button) from creation on, and whenever the mode changes another way (`/inn
  compact`), through the template's skip-callback form `Maximize(true)` / `Minimize(true)`
  (which also sets the template's own minimized state; the look setters alone left it
  behind, so the first click did nothing) with the callbacks muted, else
  `SetMaximizedLook` / `SetMinimizedLook`, else the `MaximizeButton` / `MinimizeButton`
  children by hand; re-applied after the template's own OnShow. Tooltips "Full window" /
  "Compact window".
  Without the template (or its two buttons, or a close button) the bottom bar gets a
  "Compact"/"Full" `UIPanelButtonTemplate` left of the gear instead. With `/inn debug` on, the
  build prints which switch was used and which mixin methods the client has.
- Map (left): the template's `.Inset`, cut 300 px short of the right edge; a plain Frame
  inset 4 px inside it hosts `NS.MapView.Create`. The strip above it shows the current map
  as a breadcrumb (gold current, grey parents) and a grey usage hint.
- Sidebar (right, 300 px, title bar to button bar): two `InsetFrameTemplate` boxes. The top
  one (40 % of the height) holds a `SearchBoxTemplate` ("Search a zone or town") with the
  "Zones" world-zones dropdown at its right (the search box takes whatever width the
  dropdown leaves), a grey hint line under it, then the destination list; the bottom one
  (60 %) the destination detail.
- Search: typing shows suggestions and the hint says "Press Enter to search <Town or Zone>":
  the highlighted (else the first) suggestion's town or zone, or, with none shown, what
  `NS.Scan.Resolve` makes of the text. The list itself is not filtered by the text. From 2
  characters on, a suggestion list drops under
  the box (an `InsetFrameTemplate` popup over an opaque `WHITE8x8` backing, `DIALOG` strata,
  up to 8 `GameFontHighlight` rows with the `UI-QuestTitleHighlight` hover), drawn from the
  dropdown's entries (below). A zone whose name matches brings its towns first, then itself:
  "duskwood" lists "Duskwood / Darkshire" (searches Darkshire), then "Duskwood" (the
  whole zone). Other matches stand alone: a town by its own name ("dark" also finds
  "Duskwood / Darkshire"), a capital by its city or zone name ("Stormwind"), any other place
  by its name (a name found on two continents gets its continent in grey). Zone blocks and
  single matches sort names starting with the text first, then names containing it, then
  alphabetically. Up/Down move the highlight (`OnArrowPressed`), Enter picks the highlighted
  (else the first) suggestion, leaving the box closes it. With no suggestion shown,
  Enter resolves the text the same way; an unknown name shows "No zone or town named that"
  for 3 s.
- Picking a place (suggestion, dropdown, Enter) searches it: `NS.Model.SearchPlan(zoneID,
  townName)` builds its plan (`{ zoneID, zoneName, townName, steps = { { kind =
  "capital"|"town"|"zone", zoneID, townName, label, key } } }`: one step for a town, a
  capital or a zone) and
  `NS.Model.SetCurrentSearch(plan)` makes it the current search (event `SEARCH_CHANGED`).
  The picked name stays in the box ("Darkshire", "Elwynn Forest", "Stormwind"; not
  cleared). Then, in the same handler (OnEnterPressed, the suggestion's OnClick, the menu
  callback: /who needs that hardware event), the first step's /who goes out with
  `NS.Model.RunStep(step)` unless a /who runs or its cooldown lasts (`NS.Scan.Status()`
  busy / cooldown: nothing is sent and nothing is reported as an error, the Search button
  already reads "Searching…" / "Search again in Ns"), and the first step's destination
  opens: the stored one by `step.key`, else `NS.Model.EnsureZone` (zone step) /
  `NS.Model.EnsureTown` (town or capital step), made empty and transient when nobody is
  known there; `NS.Model.keepKey = dest.key`, `SELECT_DESTINATION(key, dest)` and
  `NS.MapView:ShowDestination(dest)`. Continents (no plan) open the `SELECT_ZONE`
  placeholder and are never searched; a Core without `SearchPlan` falls back to
  `SELECT_ZONE` plus one `NS.Scan.Request`. When the box becomes empty (the text deleted,
  the clear button, or Escape, which empties it) `NS.Model.SetCurrentSearch(nil)` ends the
  search: Searched goes away and only Liminal Network stays; a selected destination of that
  search without network players is closed (`SELECT_DESTINATION(nil)`), and the compact
  window returns to its list. Every Core call is guarded (`UI/Widgets.lua` plan helpers).
- World-zones dropdown: `CreateFrame("DropdownButton", nil, parent,
  "WowStyle1DropdownTemplate")` (guarded) with `SetupMenu`: one submenu per continent, then
  "Other", each ONE flat list sorted by label (case-insensitive, so a zone sits right before
  its towns), no nested submenus. Entries: every `NS.Maps.byID` place with `continent` =
  that continent, `depth <= 2` and mapType Zone or Micro, one row per name (the shallowest
  map, a Zone before a Micro) ("Dun Morogh"); one entry per settlement outside the capitals
  (`NS.Settlements`, zone resolved with `NS.Maps.ZoneID`) as "Zone / Town" ("Dun Morogh /
  Kharanos", "Elwynn Forest / Goldshire"); and each capital (`city = true`) by its city name
  ("Ironforge", "Stormwind") on its continent (the index's `continent`, else the first
  Continent up its `C_Map` parents) even when the index nests it under a zone, replacing the
  index's own entry for that map or name ("Stormwind City"). "Other": Zone/Micro maps on no
  continent, at most two Zone/Micro levels under a world map (islands, other worlds, e.g.
  Zephras Isle). Long submenus scroll (`SetScrollMode`, guarded). Picking an entry searches
  it as above: a zone the whole zone, a "Zone / Town" entry that town, a capital its city. The button is the template as the
  game draws it, art untouched, default text "Zones" (`SetDefaultText`, guarded), at the
  template's own height; only a template width over 100 px is narrowed to 100 (a template
  with no size gets 100 x 24). The menu opens under it, right-aligned. Without the template
  or `SetupMenu`: a borderless 24 px "v" glyph button (`GameFontNormal`, white-square hover)
  opening our own popup list (same inset style, continent headers in gold, then that
  continent's entries as above, all at one indent in `GameFontHighlight`, mouse-wheel
  scrolling).
- Location sharing has no button: Core shares the player's inn automatically while resting
  (`db.shareLocation`). Settings keeps it as the checkbox "Share my inn with other Innlight
  users while resting" (`NS.Network.SetShare(on)`; the other network checkboxes call
  `NS.Network.ApplySettings()`).
- List sections: Searched, then Liminal Network, each under a small gold header row
  (`GameFontNormalSmall` caps label and a faint gold 1 px rule to the row's end; not
  clickable, no hover). Searched shows the current search only (`NS.Model.GetCurrentSearch()`),
  nothing from earlier searches: a gold zone header with `plan.zoneName` (collapsible, its
  own collapse state, the grey total of its steps), then one row per plan step in plan order,
  named by the step's label, with its counts from `NS.Model.StepStatus(step)` (`{ searchedAt,
  count, online, scanned, capped }`): "3 online · 20 scanned" / "0 scanned" once searched,
  "not searched yet" before ("2 online · not searched yet" when network players are there).
  Every step has its row, also before its search and when it found nobody. "Elwynn Forest"
  lists Elwynn Forest under the "Elwynn Forest" header; "Darkshire" lists Darkshire under
  "Duskwood". A step whose last /who got no answer (`timedOut`) reads "No answer · try
  again". Clicking a step row opens its destination (as a
  pick does, without a search). Liminal Network holds every destination with network players
  (`NS.Model.SourceSummary(dest) ~= "scan"`) that is not part of the current search
  (`NS.Model.InCurrentSearch(key)`), by zone name, drawn dimmed: name, count, dot, toggle and
  "spot unknown" at alpha 0.55, full alpha while hovered or selected (zone headers too); so
  Stormwind returns there once the search is cleared, and scan-only places leave the list.
  Settings "Show players online without searching" (`db.showOnlineList`, default on)
  hides Liminal Network entirely when off; the map pins stay. An empty section has no header;
  with both empty the empty-list text shows ("No Liminal Network players are listed right
  now. Search a zone or town to see who is there.", or with Liminal Network off "Search a
  zone or town to see who is there. Players online elsewhere are hidden (Settings).").
- List rows: quest-log style. Zone headers in `GameFontNormal` gold with a
  `UI-MinusButton-Up`/`UI-PlusButton-Up` collapse toggle and a grey count; town rows indented,
  `GameFontHighlight` name, right-aligned count. The 14 px green friends-list "online" dot
  appears only when `NS.Model.SourceSummary(dest) ~= "scan"` (someone there runs the add-on
  and is resting); scan-only rows have no dot (the name keeps its place) and read "3
  scanned" in grey `GameFontDisableSmall`; mixed rows read "2 online · 3 scanned", network
  rows "2 online". No amber icon anywhere (the away icon reads as a clock). Hovering a
  destination row shows its name (white), its zone in grey when the name is not the zone's
  own, and the count line ("2 online · 3 scanned"); no explanation sentences. A town search's
  players sit on the town row under its
  zone header ("Stranglethorn Vale" > "Booty Bay   8 scanned"). A zone-wide destination's
  row shows the zone's own name (Core sets `town` to it); only a whole-zone search outside a
  capital (a zone-level row with scanned players) adds a grey `GameFontDisableSmall`
  "· spot unknown"; town rows and capitals never do. Hover shows `UI-QuestTitleHighlight`
  at 0.5, the selected row keeps it at 0.8. Pooled rows, mouse-wheel scrolling, a 6 px
  rounded thumb at 40 % white.
- Detail (bottom 60 % of the sidebar, its own `InsetFrameTemplate`), three parts:
  - Header, fixed: town in `GameFontNormalLarge` (Booty Bay), then zone and count in grey
    (Stranglethorn Vale · 8 players). A zone-wide
    destination is titled with the zone; its line reads "Exact spot unknown · scanned
    players show here" while it is transient or holds only /who players, else zone and
    count.
  - Players, in their own scroll area (`W.ScrollArea`; the scrollbar's room is taken only
    while the rows overflow): every host of the destination, up to 20, in 30 px rows. A
    16 px class icon, the name in its class colour (`GameFontHighlight`) over "Level 60 ·
    listed 5m" / "Level 45 · scanned 2m ago" (`GameFontDisableSmall`), and right-aligned
    20 px icon buttons, 3 px apart, each with a tooltip: Passage (network hosts only:
    `NS.Network.Ask`, never a whisper; "Request passage: their add-on invites you to the
    party so you can use the scroll."), Whisper (the chat box with the template), Invite
    (`C_PartyInfo.InviteUnit`, fallback `InviteUnit`), Teleport. Hovering the row itself
    (not an icon) shows the player: the name in its class colour, "Level 60 Mage" (localized
    class, `LOCALIZED_CLASS_NAMES_MALE`), "Zone: <dest.zone>" and, for a town-level
    destination, "Town: <dest.town>" (gold), then "listed 5m ago" (`host.since`) for a
    network player or "scanned 2m ago" (`host.scannedAt`, else `dest.scannedAt`) for one /who
    found (grey); it follows the row through refreshes. Each
    icon is cropped to 0.08-0.92 inside a 1 px `WHITE8x8` border at 20 % black, with the
    additive white-square hover (`WHITE8x8` at 18 %). Hovering a row (or its icons) shows the
    quest-log highlight at 0.5. "No players known here yet. Search it to look." / "Looking for players…" when empty.
  - Party: a player in your group (`NS.Model.HostInParty(host)`, else
    `NS.Platform.PartyUnitFor`) keeps the quest-log highlight at 0.35 for good (1.0 on hover,
    `row.lit` in `W.SetRowState`), "in your party" in gold in the meta line, and a bright
    Teleport icon. Rows follow `PARTY_CHANGED` (and `GROUP_ROSTER_UPDATE`).
  - Trip and answer state: while a Passage answer (`host.answer` / `host.answerAt`, shown up
    to 15 min) or a trip (`NS.Trip.StateFor(full)`, `NS.Trip.Status()`) is on, a short state
    replaces the age in the meta line: a trip past the answer first ("In your party · use
    Teleport", "Scroll used…", "Summon accepted…" in gold, "Arrived" in green), then the
    answer ("Invited by <leader>" in gold while the trip is on; "Busy, try later", "Not
    resting", "In combat", "Declined", "No answer", "Offline", "No longer listed" in grey),
    then an early trip state ("Request sent…", "Invite pending"; labels unknown to the UI come
    from `NS.Trip.Label`). An answer older than a new request does not count. In your party,
    with the trip possible (`NS.Trip.CanTeleportTo`) but the scroll not usable yet
    (`C_Item.IsUsableItem(213548)`, else `IsUsableItem`), it reads grey "waiting for them to
    rest at an inn". The level drops when the line would be cut. Rows follow `TRIP_CHANGED`
    and `DESTINATIONS_CHANGED`. The Passage icon rests (dimmed, the click does nothing, the
    tooltip says why) while a request waits for its answer (trip "requested", no answer) and
    for 60 s after a "no" or "busy", waking on time.
  - Trip banner: when `NS.Trip.Status().host` is one of the destination's players, one line
    over the players, "Trip to <name>: <state>" (`GameFontHighlightSmall`, state coloured as
    above), with a 64 px "Cancel" `UIPanelButtonTemplate` on its right calling
    `NS.Trip.Cancel()` (hidden without it). Gone when there is no trip.
  - Search (a /who), fixed at the bottom, under a 1 px `WHITE8x8` divider at 25 % white: a
    full-width 28 px button. With a current search plan, and the selected destination one
    of its steps (or nothing selected), the button walks the plan, one /who per click (every
    /who needs its own click): "Search <next step label> (i of n)" ("Search Goldshire (2 of
    3)") while steps remain (`NS.Model.NextStep(plan)`), just "Search Goldshire" for a
    one-step plan, and "Search again" once every step is done, which restarts from step 1 (a
    step then counts as done only when searched after the restart). The click calls
    `NS.Model.RunStep(step)` inside the OnClick, then opens that step's destination. A
    destination outside the plan (a Liminal Network row, a pin) is searched on its own: a
    town outside the capitals (`level == "town"`, not `dest.city`) reads "Search <Town>"
    and sends `NS.Scan.Request(dest.mapID, dest.town)`; anything else reads "Search <Zone>"
    (the map's own name) and sends `NS.Scan.Request(dest.mapID)`. The place is cut with "…"
    to fit the button (the " (i of n)" stays whole). It reads "Searching…" while a /who runs
    and "Search again in 4s" during the cooldown (disabled, counts down), with a centred
    `GameFontDisableSmall` line under it about the selected destination: "Not searched yet",
    "Searched just now · 7 players" / "Searched 2m ago · 0 players" (its step's
    `NS.Model.StepStatus`, else `NS.Model.ScanInfo(dest.mapID, town or nil)`), plus " (50+,
    list capped)" when its last /who was capped, or "Searching <Other place>…" while another
    town or zone is searched (`NS.Scan.Status().townName`, a capital's city counting as its
    zone). It follows `SEARCH_CHANGED`. Tooltip: "Search" / "Runs a /who for players in
    <place>. Shows who is there right now. The game allows one search every few seconds."
    Player rows keep "scanned 2m ago" for players found that way.
- Teleport: shown on every row; desaturated at 40 % alpha (the mouse stays on for the
  tooltip) while `NS.Trip.CanTeleportTo(full)` is false and the player is not in your party,
  the tooltip giving `NS.Trip.Explain(why)` (its "read the scroll" shown as "use the
  scroll") over the grey description. Tooltip "Teleport" / "Targets <name> and uses the
  Scroll of Liminal Passage on them. Both of you must be resting at an inn or city." The
  click is one `SecureActionButtonTemplate` button shared by all
  rows (`type` "macro", `RegisterForClicks("LeftButtonUp")`, `PreClick` sets `macrotext`
  from `NS.Trip.MacroFor(full)` unless `InCombatLockdown()`: "/target partyN" then
  "/use [@partyN,nocombat] item:213548"). It is parented to `UIParent`
  and laid over a row's Teleport icon only while the mouse is on it and teleporting is
  possible, out of combat; `PLAYER_REGEN_DISABLED` unanchors and hides it. So no protected
  frame sits inside the window, which stays free to refresh, scroll, move and close on
  Escape in combat. Rows refresh on `GROUP_ROSTER_UPDATE`, `PLAYER_UPDATE_RESTING` and
  `PLAYER_REGEN_ENABLED`, and every 20 s while shown.
- Button bar: friends-list connection dot (green when connected, grey otherwise) and
  "Connected · 1 Liminal Network player online" / "Connected · N Liminal Network players
  online" on the left, the same in the compact window (cut short if the bar is too narrow)
  (`NS.Network.Status().online`, else `NS.Model.CountHosts()`; "Connecting..." while
  joining, "Not connected (why)" otherwise; "Searching <Town or Zone>…" while a /who runs
  ("Searching Goldshire…"), then "Searched <Town or Zone>: N players" for a few seconds (the
  town from `NS.Scan.Status().townName` / SCAN_FINISHED's trailing `townName`; a capital's
  city reads as its zone); a busy / cooldown refusal is not reported).
  Hovering the dot and text shows "N Liminal Network players online" (singular for 1), then
  in grey "Players running Innlight or a compatible add-on, resting at an inn or city right
  now. They can be reached with Passage." and "Scanned players come from /who." (the same in
  both window sizes). Then the Scroll of Liminal Passage: its 20 px bag icon
  (`{ item = 213548 }` through `W.ApplyIconSpec`) and the count carried, "x3"
  (`GameFontHighlightSmall`; `NS.Platform.ScrollCount()`, else `C_Item.GetItemCount`;
  refreshed on `BAG_UPDATE_DELAYED` and on show; icon desaturated at 0). Hovering it shows
  the item's own tooltip (`GameTooltip:SetItemByID`) plus a grey line "Use it on a party
  member resting at an inn or city to teleport to them." Then (only when the title-bar
  switch is missing) the "Compact"/"Full" button, and a 20 px gear (`UI-OptionsButton`) on
  the right. No version in the bar: it shows only in the Settings About block. The gear
  swaps the sidebar for Settings (section 6): one `InsetFrameTemplate` over the whole
  sidebar in both window sizes, above the list's search layer, its scroll area filling the
  pane between the title and Back and the About block; the window keeps whether it is open
  across mode switches.
- Visitor toast (host side, registered at load, no window needed): `VISITOR(kind, name,
  mage)` shows a small box near the top centre of the screen (`TooltipBorderedFrameTemplate`,
  else `InsetFrameTemplate`, else the tooltip backdrop; `HIGH` strata) for 8 s, fading in
  and out with `NS.Style.Fade`: "coming" reads "<Name> (<Class> <level>) is on the way to
  you" (`GameFontNormal`, the name in its class colour) over a grey "Stay at the inn until
  they arrive"; "arrived" reads "<Name> arrived"; "cancelled" "<Name> is no longer coming".
  One at a time (a new one replaces the old), a click hides it, never on screen in combat:
  one arriving then, or one showing when combat starts, waits for `PLAYER_REGEN_ENABLED`.
  Chat prints no visitor lines or Passage answers.
- Settings: "Leave the party after I arrive" (`db.leavePartyAfterTrip`). The whisper
  template box and its Preview show the template in use (`NS.WhisperTemplate()`): a saved
  template still equal to an earlier default follows the current default.
- Login line (Core/Init.lua, PLAYER_LOGIN): one chat line "Innlight v<version> by <author>
  (<character>) loaded. Type /inn to open the map, /inn help for all commands." The addon
  name is in the logo lettering's blue (`|cff0c9cd8`, also the prefix of every NS.Print line),
  the character name in mage teal, the commands in white.
- Settings About block (pinned to the bottom of the Settings pane in both window sizes,
  outside its scroll area, section 6): a faint 1 px rule (`WHITE8x8`, 12 % white), "Innlight
  v<NS.ADDON_VERSION>" (`GameFontNormal`), then "by <NS.ADDON_AUTHOR>
  (<NS.ADDON_CHARACTER>)" (`GameFontHighlightSmall`, the character name in mage teal
  `|cff69ccf0`), the whole block at alpha 0.7. Hovering the author line shows a "Credits"
  tooltip with the `NS.ADDON_CREDITS` lines (grey, wrapped); no credits are drawn in the pane.

### 5.2 Pins

One style for every pin (town, zone-level, continent/world aggregate, and the compact
preview): a minimap button, built like LibDBIcon's (31 px button) scaled to a 26 px pin.
`MiniMap-TrackingBorder` ring 44 px at TOPLEFT (0,0); `UI-Minimap-Background` disc 17 px at
(6,-4). No innkeeper icon and no corner badge. The selected pin wears a 40 px additive accent
glow at 0.45 (0.2 on hover).

What the disc shows (a scan count is only a floor, capped at `NS.SCAN_MAX`, so it is never
drawn as a number):
- **Network players there** (any host with `source == "net"`): their exact count, centred on
  the disc above the ring, white `GameFontHighlight` on town pins, gold `GameFontNormal` on
  zone-level and aggregate pins, plus a 14 px friends-list "online" dot (`StatusIcon-Online`)
  on the ring's top-right edge.
- **Only scanned players**: no number. The disc is lit (a 17 px white `TempPortraitAlphaMask`
  disc over the backing, tinted 0.30/0.32/0.38) with a 14 px "people" glyph centred on it:
  the first atlas that `C_Texture.GetAtlasInfo` knows of `socialqueuing-icon-group`,
  `groupfinder-icon-friend`, `UI-HUD-UnitFrame-Player-Group-FriendOnlineIcon` (via
  `W.ApplyIconSpec`); none resolving leaves the lit disc bare.
- **Nobody known yet** (e.g. the preview of a searched town): the bare disc.
- **Suggestion pins**: a "?" (below).

Aggregate (zone) discs on continent and world maps follow the same rules with the sums of
their zone's destinations. The compact preview pin uses the same art (scaled with it).
Tooltip: town, zone, "n online · n scanned" ("20+ scanned" when the place's last search hit
the server cap or the `NS.SCAN_MAX` cut), up to six class-coloured names.

The self marker is the 16 px friends-list "online" dot tinted with the player's class colour.
It answers hover only (mouse motion on, clicks off, below the destination pins): tooltip
"This is you!" and a grey "<Zone> · <Subzone>" (`GetZoneText` / `GetSubZoneText`).

**Suggestion pins** (where nobody is known yet; one click searches the place). Same
template, a gold `GameFontNormal` "?" at alpha 0.8, no green dot, no glow/selection (no
key, never a Model destination). Built by `ComputeVisiblePins` as `dest.suggestion` entries:
- Zone map: one on every settlement of the zone (`NS.SettlementsByZone`) without a pin of
  its own. None in a capital zone.
- Faction: `NS.Model.OwnFaction(s)` is the pure test (no faction tag, the player's faction
  unknown, or equal to it); `NS.Model.UsableSettlement(s)` is `OwnFaction(s) or not
  db.hideOtherFaction`. Suggestion pins, the place list (dropdown and suggestions) and
  `CapitalsInRegion` offer only usable settlements. `NS.Model.PrimaryTown(zoneID)` stays
  faction-aware whatever the setting: the capital, else the first `OwnFaction` settlement,
  else (setting off) the first settlement, else nil. Discs with players are never filtered.
- Continent map: one at the centre of every zone under it (depth 1, Zone/Micro, plus
  capitals deeper in the tree) that has `NS.Model.PrimaryTown` and no aggregate pin.
- World (Azeroth) map: the same, for the zones of every continent, placed with
  `NS.Maps.ZoneCenter(zoneID, worldMapID)`; zones whose centre does not project onto the
  world map are skipped. Count discs there drill into their zone, as on a continent.
Tooltip "<Town> · <Zone>" and a grey "Click to search for players here". Click fires
`SEARCH_REQUESTED(zoneID, town)` (`town` nil for a capital), searched in the same click.
Zones/towns with players keep their count disc and its click behaviour.

`UI-Minimap-Background` is an opaque near-black disc (RGB 10,10,10, checked by decoding the
file), so it cannot be tinted: the glow uses the white `TempPortraitAlphaMask` disc instead,
which has a full mip chain and is always loaded with `TRILINEAR` filtering
(`W.SetSmoothTexture`); the lit disc is the same white disc, tinted. The old jagged look came from the default LINEAR filter at 8 px.

### 5.3 Assets and tokens

Templates: `ButtonFrameTemplate`, `InsetFrameTemplate`, `UIPanelButtonTemplate`,
`UICheckButtonTemplate`, `SearchBoxTemplate`, `InputBoxTemplate`, `UIPanelCloseButton`,
`UIPanelScrollFrameTemplate` (player list scrolling, guarded: a plain `ScrollFrame` with
the slim thumb when it is missing), `SecureActionButtonTemplate` (the shared Teleport
click), `WowStyle1DropdownTemplate` (the world-zones dropdown, guarded),
`MaximizeMinimizeButtonFrameTemplate` (the Compact/Full switch, guarded; its art is the
template's own),
`BackdropTemplate` (fallbacks only). Fonts: `GameFontNormal`, `GameFontNormalLarge`,
`GameFontHighlight`, `GameFontHighlightSmall`, `GameFontDisableSmall`.

Native textures, every one in use by add-ons on WoW Forever:

| Use | Path |
|---|---|
| Status dots (connection, town rows with a network player, self pin); the away icon is not shown | `Interface\FriendsFrame\StatusIcon-Online` / `-Offline` |
| Player row icons: Passage / Whisper / Invite / Teleport, bottom-bar scroll (TexCoord 0.08-0.92 for item/spell icons) | Never a raw `Interface\Icons` path: `W.ICON_PASSAGE` / `ICON_WHISPER` / `ICON_INVITE` / `ICON_TELEPORT` / `ICON_SCROLL` candidate lists through `W.ApplyIconSpec` (atlases validated with `C_Texture.GetAtlasInfo`, spell icons, item icons; a letter label otherwise). Passage and the scroll use the scroll's item icon (213548) |
| Icon button and glyph button hover (ADD, 18 %) | `Interface\Buttons\WHITE8x8` |
| Host class icon (`CLASS_ICON_TCOORDS`, hidden when unknown) | `Interface\GLUES\CHARACTERCREATE\UI-CHARACTERCREATE-CLASSES` |
| Pin ring | `Interface\Minimap\MiniMap-TrackingBorder` |
| Pin disc, portrait backing | `Interface\Minimap\UI-Minimap-Background` |
| Portrait | `Interface\Minimap\Tracking\Innkeeper` |
| Pin glow, list thumb caps (TRILINEAR) | `Interface\CharacterFrame\TempPortraitAlphaMask` |
| Row highlight | `Interface\QuestFrame\UI-QuestTitleHighlight` |
| Collapse toggles, gear | `Interface\Buttons\UI-PlusButton-Up` / `UI-MinusButton-Up` / `UI-OptionsButton` |
| Flat fills (dividers, thumb, preview backdrop, icon button borders) | `Interface\Buttons\WHITE8x8` |

Atlases are not used; any future one must be listed in `NS.UI_ATLAS_CANDIDATES` (probed by
`/inn api`) and guarded with `C_Texture.GetAtlasInfo` plus a plain-texture fallback.
`Core/Theme.lua` keeps the colour tokens (`accent`, `dim`, `bg`, ...) for the glow, tooltip
lines and the preview backdrop.

### 5.4 Motion

- Map: Blizzard's own canvas; selecting a destination opens its zone map.
- Fades only: the window fades in, the visitor toast fades in and out. No bounce, no
  flipbooks.

### 5.5 Compact mode

`db.compact`, toggled by the title-bar maximize / minimize switch (else the bottom-bar
"Compact"/"Full" button) or `/inn compact`. The same
window is re-laid out at 360 x 480 (top-left corner kept): the map inset, the map strip and
the MapView frame are hidden, never destroyed, and the sidebar fills the width below the
portrait. The search box moves into the band beside the portrait, like the Collections
journal's (it belongs to the sidebar, not to the list inset, so it stays when the list
gives way); the hint heads the list inset.

```
 (mug) ----------- Innlight -------- [^][x]
 |      [Search a zone or town.........] |
 | +-----------------------------------+ |
 | | Goldshire                  [Back] | |
 | | Elwynn Forest . 2 players         | |
 | | +-------------------------------+ | |
 | | | zone map 300 x 150, pin       | | |
 | | +-------------------------------+ | |
 | | (M) Jaina          [A][W][I][T] ^ | |
 | |     Level 60 . listed 5m        # | |
 | | (M) Antonidas      [A][W][I][T] v | |
 | | --------------------------------- | |
 | | [ Search Elwynn Forest (3 of 3) ] | |
 | |    Searched 2m ago . 2 players    | |
 | +-----------------------------------+ |
 | o Connected . 12 Lim… (scroll) x3    * |
```

- The world-zones dropdown moves up with the search box, at its right (the search box
  again takes the width it leaves).
- Two states: the list (hint, then search results in the rest of the height; pooled rows,
  mouse wheel, slim thumb), or, once a destination is opened (a row click or a pick in the
  search box), the detail in the list inset's place (the list inset is hidden). Back,
  typing in the search box, or emptying it returns to the list.
- Detail layout, no section headings: the header (title with Back, the zone line with the
  count) and the 300 x 150 map preview in its `InsetFrameTemplate` stay fixed at the top;
  the player rows (the same 30 px rows as the full window) scroll in their own area, back at
  the top whenever another destination opens; the Search section stays fixed at the bottom.
- `UI/MapPreview.lua`: a static render of the destination's zone. An art frame sized
  `layerWidth x layerHeight` from `C_Map.GetMapArtLayers(mapID)[1]` holds the tiles of
  `C_Map.GetMapArtLayerTextures(mapID, 1)` (row-major, `tileWidth x tileHeight`) and the
  reveal overlays drawn exactly like the map view (`GetExploredMapTextures` plus
  `NS.MapReveal[GetMapArtID(mapID)]`). It is scaled with `SetScale` to fit 300 x 150 and
  centred in a parent that clips its children; textures are pooled and the art is redrawn
  only when the map changes. Town-level destinations get a 22 px pin (the same template,
  scaled) at `dest.x, dest.y`; zone-level ones get none. `NS.MapPreview.Show(dest)` /
  `Hide()`. Hidden in full mode.

### 5.6 Spots on the game's world map (`UI/WorldMapPins.lua`)

- Our discs also appear on Blizzard's own world map (`WorldMapFrame`): a data provider of
  ours (`MapCanvasDataProviderMixin`, added once with `WorldMapFrame:AddDataProvider` at
  login or when `Blizzard_WorldMap` loads) draws, for the map shown, exactly the pins our map
  would draw there (`NS.MapView.VisiblePinsFor(mapID)`: town discs, aggregate zone discs,
  "?" discs). Dungeon and orphan maps get none.
- `InnlightWorldPinTemplate` inherits `InnlightPinTemplate`'s art; its mixin
  (`InnlightWorldPinMixin`, built from `InnlightPinMixin`) rests at `db.worldMapSpotAlpha`
  (default 0.6, 0.2 .. 1) and goes fully opaque with the usual tooltip on hover. Its size
  depends on the map's `mapType` (read once per draw, passed to `OnAcquired`): zone maps
  1.0x → 1.3x over the zoom with the 28 px emblem; continents 0.7x → 1.0x, emblem 23 px;
  the world map 0.6x → 0.85x, emblem 22 px (`SIZE_*` constants, tuned in game). Pooled pins
  get the size on every acquire and the emblem back to 28 px on release. Frame level:
  `PIN_FRAME_LEVEL_AREA_POI`. Its
  pass-through calls (`SetPassThroughButtons`, `SetPropagateMouseClicks`) are no-ops, since
  they are protected when the map opens through the M key.
- A left click calls `NS.Window.OpenCompactAt(dest)`: the window switches to compact mode,
  fires `SEARCH_REQUESTED` like a search-box pick (a "?" disc: its town, a capital by its
  zone; an aggregate disc: the zone's primary town; a destination: its place and key), then
  shows. The /who stays inside the click. Blizzard's map is never navigated or touched.
- Strata: `WorldMapFrame` sits above our `MEDIUM` window. Whenever the window is shown while
  the world map is shown, opened from a disc (even when already shown), or clicked while
  still under the open map (`GLOBAL_MOUSE_DOWN` with the mouse focus inside the window), it
  takes `WorldMapFrame:GetFrameStrata()` (guarded; `HIGH` when unreadable, never lower than
  `MEDIUM`) and `Raise()`s; both being top-level in that strata, a click raises either. On
  hide it returns to `MEDIUM`. Every strata change also calls `NS.MapView.AlignStrata(strata)`,
  which re-applies the strata to the embedded map's canvas, ScrollContainer and Child (they
  carry an explicit strata from creation; levels kept), so the map never drops behind the
  window in full mode.
- Redrawn on `DESTINATIONS_CHANGED` only while the world map is open; otherwise marked stale
  and redrawn when it opens, and on `FACTION_FILTER_CHANGED`. Setting `worldMapSpots`
  (default on, "Show inn spots on the world map", or the button on the world map) removes
  them at once when turned off; "Spot opacity" (`worldMapSpotAlpha`)
  re-applies the resting alpha to the discs on the open map at once
  (`NS.WorldMapPins.SetAlpha`, else a redraw).

### 5.7 Minimap button (`UI/MinimapButton.lua`)

- A LibDataBroker-1.1 `launcher` object "Innlight" shown by LibDBIcon-1.0 (both vendored
  unmodified in `Libs/`, with CallbackHandler-1.0), registered at `PLAYER_LOGIN` with
  `db.minimap` (default `{ hide = false }`; LibDBIcon keeps `minimapPos` / `lock` there).
- Icon (interim, a designed one comes later): `C_Item.GetItemIconByID(213548)` (the
  Scroll of Liminal Passage), guarded, retried once 5 s after login; fallback
  `Interface\Minimap\Tracking\Innkeeper` (proven on this client). No raw icon paths.
- Left-click: `NS.Window.Toggle()`. Right-click: compact / full switch, as `/inn compact`.
- Tooltip: "Innlight", the status line ("Connected · N Liminal Network players online",
  "Connecting...", "Not connected (why)") from `NS.Network.Status()`, then grey
  "Left-click: open" and "Right-click: compact / full"; rebuilt on `NETWORK_STATUS`
  while shown over the button.
- "Show minimap button" (Settings, Map section) and `/inn minimap` set `db.minimap.hide`
  and call `LibDBIcon:Show/Hide("Innlight")` at once. Every library call is pcall-guarded:
  without LibDBIcon the addon loads and the button is simply absent.

## 6. Settings pane

The "Settings" title (top left) and Back (top right) stay fixed at the top and the About
block (5.1) at the bottom, under the same faint rule in both window sizes; the controls sit
in a `W.ScrollArea` between them (the scrollbar's room is taken only while they overflow;
they scroll in both the compact window and the full one's 300 px sidebar). The pane is a
Blizzard-style options page built from a declarative list of rows in `UI/Settings.lua`: one
layout pass measures every row at the current content width (wrapped labels and texts
included) and stacks them, so the spacing is computed, never tuned per row.

Layout: each section opens with a gold `GameFontNormal` header (`W.SectionHeader`) and a
thin rule 4 px under it (`W.Divider`: 1 px of WHITE8x8 at 25% white). Content keeps a 10 px
margin left and right, 10 px between a section's rule and its first row, 6 px between rows
and 14 px between sections. Checkboxes (`UICheckButtonTemplate`) line their drawn box up
with the header; every label starts 4 px right of the box on one left edge, its first line
centred on the box, and a label too long for the width wraps (the row grows). Each checkbox
has a tooltip unless noted.

1. **Liminal Network**
   - "Show me as available on the Liminal Network" (`db.shareLocation`, through
     `NS.Network.SetShare`); tooltip: "While you rest at an inn or in a city, other Liminal
     Network players see you on their map and a mage can request passage to you. Turn it off
     to stay off the list."
   - "Friends & guild only" (`db.friendsOnly`, `NS.Network.ApplySettings`).
   - "Ask me before a network mage joins my party" (`db.confirmVisitors`; tooltip: "When
     off, a mage who requests passage is invited to your party automatically. When on, you
     get a popup first.").
2. **Travel**
   - The template: a multi-line edit box in an inset across the content width, at least
     three lines tall (taller when the text needs it), saved as you type.
   - A live "Preview: …" line (`GameFontDisableSmall`, wraps) showing `NS.FormatWhisper` on
     the text being typed with Jaina / Goldshire / Elwynn Forest and the current tip,
     refreshed on every edit of either box; then the placeholder legend.
   - "Tip text" with its box (`InputBoxTemplate`, `db.tipText`, default "I'll tip you on
     arrival!", saved as you type) on one line, the box taking the rest of the width; then
     a grey hint (wraps) "Inserted where your whisper template says {tip}. Leave it empty
     for no tip text, or remove the {tip} marker." There is no tip checkbox: `{tip}` is the
     trimmed text, empty when the box is empty. No gold amount.
   - "Leave the party after I arrive" (`db.leavePartyAfterTrip`).
3. **Map**
   - "Show inn spots on the world map" (`db.worldMapSpots`, default on; 5.6), followed,
     indented 16 px, by "Spot opacity" (`W.SliderWithInput`): the label above a slider
     (`MinimalSliderWithSteppersTemplate` through its `Init(value, min, max, steps,
     formatters)` API and `OnValueChanged` callback, else `UISliderTemplate`, each created
     in pcall; obey-step-on-drag) with a numeric `InputBoxTemplate` box (44 px) and "%" to
     its right; the slider takes the width the box leaves (`row:SetLayoutWidth`).
     `db.worldMapSpotAlpha`, 20% .. 100% in 5% steps, default 60%, applied to the discs on
     the open world map (`NS.WorldMapPins.SetAlpha`). Dragging updates the box at once and
     applies at most once per 0.1 s, then the final value on mouse-up; a typed number is
     clamped to 20..100 and rounded to 5 on Enter or when the box loses focus (Escape
     restores the value). When neither slider template builds, `-` / `+`
     `UIPanelButtonTemplate` buttons around the box stand in. The whole row greys out and
     stops taking input while the spots are off.
   - "Show me on the map" (`db.showSelf`; no tooltip).
   - "Hide the other faction's inns" (`db.hideOtherFaction`, default off, through
     `NS.Model.SetHideOtherFaction`, which fires `FACTION_FILTER_CHANGED(on)`: the list drops
     its cached place list (`NS.ListView.ResetPlaces`) and refreshes, our map and the world
     map discs redraw). Tooltip: "The other faction's towns and capitals, and zones with no other inn, disappear from the
     Zones list, the search suggestions and the "?" discs on both maps. Places where players
     were found always stay."
   - "Show the Liminal Network list" (`db.showOnlineList`, default on): the list's Liminal
     Network section (5.1); when off the list only shows the current search. Tooltip:
     "Lists every place where a Liminal Network player is resting right now, even when you
     have not searched for it. Map pins are always shown."

There is no Advanced section and no debug checkbox: `db.debug` is toggled only by
`/inn debug`.

`NS.FormatWhisper(host, dest, template)` replaces every `{word}` in one `gsub` pass with a
replacement function: name / town / zone / tip in any case (`{Name}`, `{NAME}`), unknown
words left as typed, values never read as patterns; a blank template falls back to the
default, control characters become spaces, 255 bytes at most. Spare chat slots has no
control (`db.spareSlots` keeps its default, 1). Minimap button (later). Save on change.

## 7. In-game validation order (spikes)

1. `MapCanvasFrameTemplate` embeds, renders Azeroth, zooms with the wheel, drills down on
   click, and `AcquirePin` works with our template. (`/inn api`, `/inn demo`)
2. Library connects (`IsConnected()`), lists the player while resting, and other addons'
   hosts appear (`/inn status`). Confirms addon messages over a custom channel on Forever.
3. `SetPanTarget`/`SetZoomTarget` glide behaves; pin size stays constant across zoom.
4. Secure "Step through" button fires the item from a click while in a party and resting.
5. `/who` from a hardware click with the shim; results arrive in `WHO_LIST_UPDATE`.

## 8. Open questions for the user

- Hosting: should non-mage characters be able to list themselves as hosts (the library
  allows any class; a Warrior standing in Goldshire can host a mage)? Recommended yes.
- Bridges to the other three islands in v1.0: worth the channel slots?
