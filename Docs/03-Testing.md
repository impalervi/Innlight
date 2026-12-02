# In-game test checklist (v0.1 spike)

Run on WoW Forever with the addon deployed. Paste the chat output of steps 1 and 2 back
into the dev session; it decides the map engine and the network approach.

1. `/inn api`
   - Expect every line "yes". The critical ones: MapCanvasFrameTemplate, MapCanvasPinMixin,
     C_Map.GetMapRectOnMap, C_Map.GetMapChildrenInfo, JoinTemporaryChannel,
     C_ChatInfo.SendAddonMessage. Note the "world map id" and "map engine" lines.
2. `/inn` then `/inn demo`
   - Window opens with a dark flat shell, the map shows Azeroth, and ten demo hosts appear
     as a few pins (one per zone at world/continent level) and in the left list.
   - Mouse wheel zooms smoothly; left-click on a continent/zone drills down; right-click
     goes up; drag pans. Pins keep the same size on screen while zooming.
   - Click "Goldshire" in the list: the map switches to Elwynn Forest and glides to the pin.
   - Hover a pin: tooltip with town, zone, count and names.
   - Click World, Up, Me, +, - buttons.
3. `/inn status` and the status bar
   - "connected: true" after a few seconds means the shared channel joined (addon messages
     over a custom channel work on this client). If "false (slots)", lower spare slots in
     settings. If "false (password)" or "(banned)", report it.
   - Stand in an inn, toggle "Listed" on: the dot turns green and `/inn status` says listed.
   - Any host from another addon using the same library (LiminalNetwork, Liminal Link)
     appears in the list within ~90 s.
4. Settings (gear): change the whisper template and tip; `/reload`; confirm they persist.
5. Errors: install BugSack output if anything red appears; copy the first error.

What is NOT in v0.1: asking/inviting flow, the secure "step through" button, /who scan,
curated inn coordinates (demo coordinates are approximate), minimap button.
