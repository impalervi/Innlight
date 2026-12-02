# Innlight: design and prototype spec

Working name **Innlight** ("every lit inn is a mage waiting"). Slash commands `/inn` and
`/innlight`. The name is a placeholder until the user confirms; renaming touches the folder,
the TOC, the saved-variable name and the slash commands only.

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
  listMe = false,            -- host switch, passed to lib:SetOpen
  friendsOnly = false,       -- lib:SetAudience("friends")
  spareSlots = 1,            -- lib:SetSpareSlots
  confirmVisitors = false,   -- lib:SetInviteCheck popup
  whisperOnAsk = true,       -- also send the whisper when asking through the network
  whisper = "Hi {name}! Could I liminal-passage to you in {town}? {tip}",
  tipType = "gold",          -- "none" | "gold" | "text"
  tipGold = 1,               -- gold amount for tipType == "gold"
  tipText = "Tip on arrival!",
  showSelf = true,           -- show own position on the map
  theme = "dark",
  window = { x = nil, y = nil, w = 980, h = 620 },
  settlements = {},          -- user-marked inns from /inn mark (v0.4)
  compact = false,           -- compact window (spec 5.5), /inn compact
}
```

Placeholders in `whisper`: `{name}` host first name, `{town}` settlement or subzone,
`{zone}`, `{tip}` expands from the tip settings ("I'll tip 1g" / custom text / empty).
Output is capped at 255 bytes.

### 4.2 Model

```lua
destination = {
  key      = "Elwynn Forest/Goldshire",   -- zoneName .. "/" .. townName
  town     = "Goldshire",                 -- settlement name, or zone name for zone-level
  zone     = "Elwynn Forest",
  mapID    = 1429,                        -- zone uiMapID (resolved at runtime by name)
  x, y     = 0.437, 0.658,                -- normalized on mapID
  level    = "town" | "zone",             -- marker granularity
  hosts    = { { name, full, class, level, faction, since, source = "net"|"scan", x, y } },
  updated  = time(),
}
```

Merge rules:
- A library host with `map`,`x`,`y` matches the nearest settlement on the same zone within
  0.06 normalized distance; else, if `subzone` equals a settlement name, that settlement;
  else a zone-level destination at the zone's centre (`C_Map.GetMapRectOnMap` centre).
- `/who` results are always zone-level, tagged `scan`, and expire after 15 minutes.
- Model fires `NS.Events:Fire("DESTINATIONS_CHANGED")`; UI refreshes are coalesced to one
  per frame with a dirty flag.

### 4.3 Maps (`Core/Maps.lua`)

- `NS.Maps.WorldMapID()`: walk `C_Map.GetMapInfo(parentMapID)` up from
  `C_Map.GetBestMapForUnit("player")` until `mapType == Enum.UIMapType.World`; cache.
  Fallback 947.
- `NS.Maps.IndexZones()`: `C_Map.GetMapChildrenInfo(worldID, nil, true)` -> table
  `nameLower -> mapID` for mapType Zone and Continent; include capitals.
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
lib:SetOpen(db.listMe); lib:SetAudience(db.friendsOnly and "friends" or "all")
lib:SetSpareSlots(db.spareSlots)
lib.RegisterCallback(NS.Network, "HostsChanged", "OnHostsChanged")   -> Model:SetNetworkHosts(lib:GetHosts())
lib.RegisterCallback(NS.Network, "ListingChanged" | "ConnectionChanged" | "Answered" | "Coming" | "Cancelled" | "Arrived" | "NewerProtocol", ...)
Window OnShow -> lib:Refresh(false, NS.Network); OnHide -> lib:Release(NS.Network)
```

Rules from AGENTS.md: never touch `LiminalPassageNet` or the `LiminalPassage` prefix
ourselves; never read lib internals; show host text as plain text; the scroll is read from a
secure button only.

### 4.6 Trip (`Core/Trip.lua`, v0.2)

States: idle -> asking (lib:Ask) -> invited (PARTY_INVITE_REQUEST from host or named
leader; accept with `AcceptGroup()`, hide popup once `IsInGroup()`) -> ready (both resting,
host in party: show the "Step through" secure button whose macro is refreshed in PreClick:
`/target partyN` + `/use [@partyN] item:213548`) -> summoned (`CONFIRM_SUMMON` dialog,
accept only when `GetSummonConfirmSummoner()` equals the host) -> arrived (position jump or
zone change; `lib:Arrived(name)`; optional thanks whisper; optional `LeaveParty`). Any abort:
`lib:Cancel(name)`.

Host side: `Coming` callback shows a quiet toast "Jaina is on her way (Elwynn Forest)"; with
`confirmVisitors` on, `SetInviteCheck` shows an accept/decline card.

### 4.7 Scan (`Core/Scan.lua`, v0.3)

`NS.Scan.Zone(zoneName)` from a hardware click: Platform shim forces `SetWhoToUi(true)`,
sends `c-"Mage" z-"<zone>"`, waits for `WHO_LIST_UPDATE` (8 s timeout), reads
`C_FriendList.GetNumWhoResults/GetWhoInfo`, restores the UI flag, feeds
`Model:SetScanResults(zone, names)`, enforces a 5 s cooldown, and marks the zone destination
as "scanned n s ago, n mages (resting unknown)". Never auto-chained across zones.

## 5. UI spec (WoW-native)

The window looks like the World Map with its quest-log sidebar: Blizzard templates and
proven texture paths only, no flat panel fills. Indicators are the game's own art (friends
list status dots, class icons, minimap-button pins), never home-made circles.

### 5.1 Window (1000 x 640, `ButtonFrameTemplate`, `InnlightFrame`)

```
 (mug) ------------------------- Innlight -------------------------------------- [x]
 |  Azeroth > Eastern Kingdoms > Elwynn Forest   hint |  [Search a zone or town....] |
 | +-------------------------------------------------+|  Press Enter to scan Elwynn  |
 | |                                                 ||  [    List me as a host    ] |
 | |                                                 ||  [-] Elwynn Forest   3 mages|
 | |                                                 ||       o Goldshire    2 mages|
 | |             (map canvas, Inset)                 ||       o Anywhere...  1 mage |
 | |                                                 |+----------------------------+
 | |                                                 || Goldshire                  |
 | |                                                 || Elwynn Forest . 2 mages    |
 | |                                                 || (M) Jaina   Level 60 . 5m  |
 | |                                                 || [Ask Jaina][Whisper][Invite]|
 | |                                                 || -------------------------- |
 | |                                                 || [        Scan Zone        ]|
 | +-------------------------------------------------+|  Scanned 2m ago . 3 mages  |
 | o Connected . 10 hosts                              v0.1.0  [Compact]  (gear) |
```

- Shell: `ButtonFrameTemplate` with `SetTitle("Innlight")` and the portrait set to
  `Interface\Minimap\Tracking\Innkeeper` over the minimap's dark disc. Dragged by the title area,
  clamped, closes on Escape (`UISpecialFrames`), fades in over 120 ms, position saved in
  `db.window`. Fallback when the template is missing: `BackdropTemplate` with
  `UI-DialogBox-Background`/`-Border`, `UIPanelCloseButton`, same layout.
- Map (left): the template's `.Inset`, cut 300 px short of the right edge; a plain Frame
  inset 4 px inside it hosts `NS.MapView.Create`. The strip above it shows the current map
  as a breadcrumb (gold current, grey parents) and a grey usage hint.
- Sidebar (right, 300 px, title bar to button bar): an `InsetFrameTemplate` with a
  `SearchBoxTemplate` ("Search a zone or town"), a grey hint line under it, the host button,
  then the destination list.
- Search: typing filters the list (a text that names a zone also matches all of that zone's
  destinations) and the hint says "Press Enter to scan <Zone>" when `NS.Scan.Resolve` knows
  the text. Enter calls `NS.Scan.Request(zoneID)` inside the key press (the /who hardware
  event) and opens the zone: its town / zone-level destination if one exists, else a
  placeholder for the zone that adopts the real destination when the scan lands. An unknown
  name shows "No zone or town named that" for 3 s. Scans happen only here and on the Scan
  button: one zone, on the player's own key press or click.
- Host button: a full-width 26 px `UIPanelButtonTemplate` under the search box. Off: the
  plain red button, "List me as a host" (gold). On (`db.listMe`, resting or not): it looks
  switched on: a 14 px `StatusIcon-Online` dot before a green "Listed as a host", an additive
  `WHITE8x8` wash tinted (0.2, 0.9, 0.3) at 0.22 over the button (2 px inside its edge) and
  the button highlight locked on. The button never says "waiting to rest". Tooltip: line 1
  the state; line 2 (grey) "You are listed to other players only while resting at an inn or
  in a city, because the scroll needs the host to rest."; line 3 (amber), only when on but
  not listed, the library's reason (`listedWhy`: `notresting` "Not resting right now: nobody
  can see you yet.", `finder`, `full`, `owncode`, each one short sentence). Click toggles
  `db.listMe` and `NS.Network.SetOpen`. Settings keeps the same switch as a checkbox.
- List: quest-log style. Zone headers in `GameFontNormal` gold with a
  `UI-MinusButton-Up`/`UI-PlusButton-Up` collapse toggle and a grey count; town rows indented
  with a 14 px friends-list status dot (green: a network host; amber: only mages seen by
  /who), `GameFontHighlight` name, right-aligned count. Hover shows `UI-QuestTitleHighlight`
  at 0.5, the selected row keeps it at 0.8. Pooled rows, mouse-wheel scrolling, a 6 px
  rounded thumb at 40 % white.
- Detail (bottom of the sidebar, 239 px, its own `InsetFrameTemplate`; the list above
  shrinks to make room): town in `GameFontNormalLarge`, zone and count in grey, up to six
  host rows (14 px class icon, class-coloured name, level and "listed 5m" in grey; mages from
  /who add an amber dot and "scanned 3m ago"; click to pick), then two button sections:
  - Actions: Ask <name>, Whisper, Invite (`C_PartyInfo.InviteUnit`, fallback `InviteUnit`),
    three equal-width 22 px `UIPanelButtonTemplate` buttons filling the row, 4 px apart
    (a long "Ask <name>" ends in "...").
  - Scan, under a 1 px `WHITE8x8` divider at 25 % white: a full-width 28 px "Scan Zone"
    button and a centred `GameFontDisableSmall` line under it: "Not scanned yet",
    "Scanning…" (disabled), "Scan again in 4s" (disabled, counts down every second),
    "Scanned just now · 3 mages" / "Scanned 2m ago · 0 mages" (from `NS.Model.ScanInfo`),
    plus " (50+, list capped)" when the last /who of this zone was capped.
  The panel content sits in a scroll area (`W.ScrollArea`), which in full mode fits exactly.
- Button bar: friends-list connection dot and "Connected · N hosts" on the left ("Scanning
  <Zone>…" while a /who runs, then the result for a few seconds); version, a
  "Compact"/"Full" `UIPanelButtonTemplate` and a 20 px gear (`UI-OptionsButton`) on the
  right. The gear swaps the sidebar for Settings.

### 5.2 Pins

One style for every pin (town, zone-level, continent/world aggregate, and the compact
preview): a minimap button, built like LibDBIcon's (31 px button) scaled to a 26 px pin, with
the host count on its disc. `MiniMap-TrackingBorder` ring 44 px at TOPLEFT (0,0);
`UI-Minimap-Background` disc 17 px at (6,-4); the count centred on the disc above the ring,
white `GameFontHighlight` on town pins, gold `GameFontNormal` on zone-level and aggregate
pins (a place with nobody known yet, e.g. the preview of a searched town, shows the bare
disc). No innkeeper icon and no corner badge. The selected pin wears a 40 px additive accent
glow at 0.45 (0.2 on hover). The self marker is the 12 px friends-list "online" dot.
Tooltip: town, zone, "n listed · n seen by /who", up to six class-coloured names.

`UI-Minimap-Background` is an opaque near-black disc (RGB 10,10,10, checked by decoding the
file), so it cannot be tinted: the glow uses the white `TempPortraitAlphaMask` disc instead,
which has a full mip chain and is always loaded with `TRILINEAR` filtering
(`W.SetSmoothTexture`). The old jagged look came from the default LINEAR filter at 8 px.

### 5.3 Assets and tokens

Templates: `ButtonFrameTemplate`, `InsetFrameTemplate`, `UIPanelButtonTemplate`,
`UICheckButtonTemplate`, `SearchBoxTemplate`, `InputBoxTemplate`, `UIPanelCloseButton`,
`UIPanelScrollFrameTemplate` (compact detail scrolling, guarded: a plain `ScrollFrame` with
the slim thumb when it is missing), `BackdropTemplate` (fallbacks only). Fonts: `GameFontNormal`, `GameFontNormalLarge`,
`GameFontHighlight`, `GameFontHighlightSmall`, `GameFontDisableSmall`.

Native textures, every one in use by add-ons on WoW Forever:

| Use | Path |
|---|---|
| Status dots (host button, connection, town rows, scan hosts, self pin) | `Interface\FriendsFrame\StatusIcon-Online` / `-Away` / `-Offline` |
| Host class icon (`CLASS_ICON_TCOORDS`, hidden when unknown) | `Interface\GLUES\CHARACTERCREATE\UI-CHARACTERCREATE-CLASSES` |
| Pin ring | `Interface\Minimap\MiniMap-TrackingBorder` |
| Pin disc, portrait backing | `Interface\Minimap\UI-Minimap-Background` |
| Portrait | `Interface\Minimap\Tracking\Innkeeper` |
| Pin glow, list thumb caps (TRILINEAR) | `Interface\CharacterFrame\TempPortraitAlphaMask` |
| Row highlight | `Interface\QuestFrame\UI-QuestTitleHighlight` |
| Collapse toggles, gear | `Interface\Buttons\UI-PlusButton-Up` / `UI-MinusButton-Up` / `UI-OptionsButton` |
| Flat fills (dividers, thumb, preview backdrop, host button wash) | `Interface\Buttons\WHITE8x8` |

Atlases are not used; any future one must be listed in `NS.UI_ATLAS_CANDIDATES` (probed by
`/inn api`) and guarded with `C_Texture.GetAtlasInfo` plus a plain-texture fallback.
`Core/Theme.lua` keeps the colour tokens (`accent`, `dim`, `bg`, ...) for the glow, tooltip
lines and the preview backdrop.

### 5.4 Motion

- Map: Blizzard's own canvas; selecting a destination opens its zone map.
- Fades only: the window fades in. No bounce, no flipbooks.

### 5.5 Compact mode

`db.compact`, toggled by the bottom-bar "Compact"/"Full" button or `/inn compact`. The same
window is re-laid out at 360 x 480 (top-left corner kept): the map inset, the map strip and
the MapView frame are hidden, never destroyed, and the sidebar fills the width below the
portrait. The search box moves into the band beside the portrait, like the Collections
journal's; the hint and the host button head the list inset. Both stay fixed at the top;
what is below them scrolls.

```
 (mug) ----------- Innlight ----------- [x]
 |      [Search a zone or town.........] |
 | +-----------------------------------+ |
 | | Press Enter to scan Elwynn Forest | |
 | | [       List me as a host       ] | |
 | +-----------------------------------+ |
 | | Goldshire               [Back]  ^ | |
 | | Elwynn Forest                   # | |
 | | MAP                             # | |
 | | +---------------------------+   | | |
 | | | zone map 300 x 150, pin   |   | | |
 | | +---------------------------+   | | |
 | | MAGES . 2                       | | |
 | | +---------------------------+   | | |
 | | | (M) Jaina   Level 60 . 5m |   | | |
 | | +---------------------------+   | | |
 | | [Ask Jaina] [Whisper] [Invite]  | | |
 | | -----------------------------   | | |
 | | [         Scan Zone         ]   | | |
 | |   Scanned 2m ago . 2 mages      v | |
 | +-----------------------------------+ |
 | o Connected . 10 hosts  [Full] (gear) |
```

- Two states: the list (search results, the rest of the height; pooled rows, mouse wheel,
  slim thumb), or, once a destination is opened (a row click or Enter in the search box),
  the detail below the header. Back, or typing in the search box, returns to the list.
- Detail layout, in a scroll area (`W.ScrollArea`: `UIPanelScrollFrameTemplate` in a pcall
  for the native scrollbar, hidden while everything fits; else a plain `ScrollFrame` with
  mouse-wheel scrolling and the slim thumb), back at the top whenever another destination
  opens: title with Back, the zone line (where; the count moves to the MAGES heading), then
  two sections, each a small gold `GameFontNormal` heading over its own
  `InsetFrameTemplate`: "MAP" (the 300 x 150 preview) and "MAGES · n" (up to ten host rows,
  the inset sized to them; "No mages known here yet" / "Looking for mages…" when empty),
  then the same two button sections as the full window (actions; divider; Scan Zone and its
  status line).
- `UI/MapPreview.lua`: a static render of the destination's zone. An art frame sized
  `layerWidth x layerHeight` from `C_Map.GetMapArtLayers(mapID)[1]` holds the tiles of
  `C_Map.GetMapArtLayerTextures(mapID, 1)` (row-major, `tileWidth x tileHeight`) and the
  reveal overlays drawn exactly like the map view (`GetExploredMapTextures` plus
  `NS.MapReveal[GetMapArtID(mapID)]`). It is scaled with `SetScale` to fit 300 x 150 and
  centred in a parent that clips its children; textures are pooled and the art is redrawn
  only when the map changes. Town-level destinations get a 22 px pin (the same template,
  scaled) at `dest.x, dest.y`; zone-level ones get none. `NS.MapPreview.Show(dest)` /
  `Hide()`. Hidden in full mode.

## 6. Settings pane

Listed (switch), Friends & guild only, Confirm each visitor, Spare chat slots (0-9),
Whisper template (multi-line edit box with placeholder legend), Tip (None / Gold [amount] /
Custom text [box]), Also whisper when asking, Show me on the map, Theme (Dark/Light later),
Minimap button (later). Save on change.

## 7. In-game validation order (spikes)

1. `MapCanvasFrameTemplate` embeds, renders Azeroth, zooms with the wheel, drills down on
   click, and `AcquirePin` works with our template. (`/inn api`, `/inn demo`)
2. Library connects (`IsConnected()`), lists the player while resting, and other addons'
   hosts appear (`/inn status`). Confirms addon messages over a custom channel on Forever.
3. `SetPanTarget`/`SetZoomTarget` glide behaves; pin size stays constant across zoom.
4. Secure "Step through" button fires the item from a click while in a party and resting.
5. `/who` from a hardware click with the shim; results arrive in `WHO_LIST_UPDATE`.

## 8. Open questions for the user

- Name: Innlight (recommended), Hearthway, Vellum, or Threshold (clashes with the
  `/threshold` loot command).
- Hosting: should non-mage characters be able to list themselves as hosts (the library
  allows any class; a Warrior standing in Goldshire can host a mage)? Recommended yes.
- Tip default: 1 g? Or none?
- Bridges to the other three islands in v1.0: worth the channel slots?
