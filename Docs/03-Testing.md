# In-game test checklist (current build)

Run on WoW Forever (`_forever_`, Interface 16001) after a full deploy
(`powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy.ps1`) and a `/reload`.
Turn `/inn debug` on while testing: the search result lines and per-row diagnostics only
print in debug mode. Paste any chat output or error back into the dev session.

## 1. Diagnostics

After `/reload`, chat shows one line: "Innlight v<version> by ImpalerV (Marvi Sparkweaver)
loaded. Type /inn to open the map, /inn help for all commands." The name is in the logo's
blue, the character name in mage teal, the commands in white. It appears once.

1. `/inn api`
   - Every line should read "yes". Critical: `MapCanvasFrameTemplate`, `MapCanvasPinMixin`,
     `C_Map.GetMapRectOnMap`, `C_Map.GetMapChildrenInfo`, `C_FriendList.SendWho`,
     `C_FriendList.SetWhoToUi`, `SecureActionButtonTemplate`, and the window templates
     (`ButtonFrameTemplate`, `InsetFrameTemplate`, `SearchBoxTemplate`, ...).
   - Note "world map id", "map engine", "window shell", "capital zones in the map index
     n/6" and the row icon lines.
2. `/inn status`: "sharing location", "listed", "connected", "online". `connected: true`
   a few seconds after login means the Liminal Network channel joined.

## 2. Window shell

1. `/inn` (or `/innlight`) toggles the window: a `ButtonFrameTemplate` frame titled
   "Innlight" with the innkeeper portrait. Drag it by the title; Escape closes it; reopen
   and it remembers its position.
2. Left: the map with the breadcrumb strip above it. Right sidebar (300 px): the search box
   with the "Zones" dropdown at its right, the destination list under it, the detail box
   below. Bottom bar: connection dot and "Connected · N Liminal Network players online",
   the scroll icon with its count, the gear.
3. Map: wheel zooms smoothly, left-click drills down, right-click goes up, drag pans; pins
   keep their size. Every zone draws as discovered (reveal overlay), also zones this
   character never explored.
4. `/inn demo`: ten fake hosts appear as pins and under Liminal Network. Toggle it off again.

## 3. Search

1. Type "dusk" in the search box: suggestions list "Duskwood / Darkshire" then "Duskwood";
   the hint reads "Press Enter to search ...". Up/Down move the highlight.
2. Enter on "Duskwood / Darkshire": one `/who Darkshire` goes out (debug shows
   `who query: Darkshire`). Searched shows a "Duskwood" header with a Darkshire row; the
   detail lists the players found. Players whose name or guild contains "Darkshire" but
   who stand elsewhere in Duskwood are dropped (debug: "dropped (another zone, or matched
   by name or guild)").
3. Pick a zone from the Zones dropdown (e.g. Westfall): a single step, `z-"Westfall"`, one
   row under Searched. No extra capital or town steps.
4. Search button (bottom of the detail): "Searching…" while the /who runs, then "Search
   again in Ns" counting down the 5 s cooldown; the line under it reads "Searched just now
   · N players" (" (50+, list capped)" in a busy zone).
5. Timeout: if no answer arrives in 8 s (server throttle), the step reads "No answer · try
   again", the Search button offers it again, and the result is forgotten after 60 s. It
   must never read "0 players" for 15 minutes.
6. Who windows: the group finder / Who list must not stay open after a search. Open the
   Friends frame yourself a few seconds after a search: it must stay open. With the Who
   list already open before searching, it stays open and keeps its results.
7. Clear the search box: Searched goes away, Liminal Network stays.
8. `/inn scan Booty Bay`, `/inn scan Westfall`: opens the window and searches there (one
   /who). `/inn scan nowhere` prints "unknown zone or town".

## 4. Player rows

Each player row shows the class icon, the name in class colour, "Level N · listed 5m" or
"scanned 2m ago", and icons with tooltips:
- Passage (network players only): asks over the library; their add-on invites you.
- Whisper: opens the chat box with the whisper template filled in.
- Invite: invites the player to your party.
- Teleport: desaturated with the reason in its tooltip until you are a mage, carry the
  scroll, rest, and the player is in your party; then a click uses the scroll on them.
  Also check it in combat: no error, the button is simply unavailable.

## 5. Compact mode

The top-right maximize / minimize button switches to the compact window (no map: search,
list, detail with a small map preview) and back; `/inn compact` does the same. Both
remember the mode after `/reload`.

## 6. Sharing and settings

1. Rest in an inn with "Share my inn..." on: `/inn status` says listed; another Liminal
   Network add-on sees you within ~90 s.
2. `/inn share off` then `/inn status`: not listed. `/inn share on` lists you again. The
   Settings checkbox must follow the same value.
3. Gear: change the whisper template and tip, "Ask me before a network mage joins my
   party", "Show players online without searching"; `/reload`; values persist.
4. An old saved variables file with `listMe` prints once: "Innlight now shares your inn
   with other Liminal Network users while you rest. Turn it off in Settings if you
   prefer." It never prints again.

## 7. World map discs and the faction filter

1. Fresh saved variables (or `worldMapSpots` never set): open the world map (M). Our discs
   show without touching Settings, at the "Spot opacity" alpha, opaque on hover.
2. The round button in the map's top-left corner: a click turns the discs off (button
   greyed and faded), another turns them back on; its tooltip says "On"/"Off". With the
   Settings pane open, its checkbox and the opacity slider follow each click. `/reload`
   keeps the choice.
3. Disc sizes, `/inn demo` on, a lit disc (lantern emblem) and a "?" disc in view each time:
   - a zone map (Elwynn Forest): the usual size, growing a little as you zoom in;
   - a continent (Eastern Kingdoms, Kalimdor): clearly smaller, the emblem no longer
     towering over the "?" discs;
   - the world map (Azeroth): smaller still.
   Go zone → continent → zone a few times: a disc never keeps the other map's size. Our own
   window's map keeps its old sizes.
4. Settings -> Map, "Hide the other faction's inns" (off by default). Off: an Alliance
   character sees Tarren Mill, Orgrimmar and Thunder Bluff in the Zones list, the
   suggestions ("tarr") and as "?" discs. Turn it on: they leave the dropdown, the
   suggestions and the "?" discs on our map and on the open world map at once, no
   `/reload`. Zones with players (`/inn demo`: Orgrimmar) keep their disc. Turn it off:
   everything is back.
5. Either way, a Horde character clicking the Hillsbrad Foothills disc on the world map
   searches Tarren Mill, never Southshore.

## 8. Crash log: finding a bad file id

If the client crashes with "Async Reading: FileData ID NNNNNN" in the crash log:
1. Note the id and the map that was open (`/inn mapdebug` prints the canvas map id).
2. Start the game, do not open that map, and run `/inn probe <mapID> <fileID>`. It lists
   every texture path the add-on uses, the map's art tiles, its explored pieces and the
   reveal table ids WITHOUT loading anything, and flags a match with "<== MATCH".
3. Report the matching line. A reveal id is added to `NS.Reveal.BAD_IDS`
   (Core/Reveal.lua); a texture path is replaced with a proven one.

## 9. Other commands

`/inn maps <name>` searches the zone index (e.g. `/inn maps zephras`); `/inn help` prints the
command list; any unknown command prints it too.

Errors: with BugSack installed, copy the first error of a session.
