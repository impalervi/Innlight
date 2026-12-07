# Innlight

A sleek map of inns where a mage can be reached with the **Scroll of Liminal Passage** on WoW Forever.

Innlight is built on **LibSharedScrollsNetwork-3.0**, so it shares hosts with every addon using that library for seamless cross-addon communication.

## Status

v1.0.0, first public release

## Installing

Innlight runs on **WoW Forever** only.

- **CurseForge:** once it is listed, install it with the CurseForge app or download the zip
  from the project page and install it manually as below.
- **Manual:** download `Innlight-<version>.zip`, extract it and copy the `Innlight` folder into
  `World of Warcraft\_forever_\Interface\AddOns\`, so the path ends in
  `Interface\AddOns\Innlight\Innlight.toc`. Restart the game or `/reload`.

## Slash Commands

- `/inn` (or `/innlight`) — Open or close the window
- `/inn api` — Print API diagnostics
- `/inn demo` — Toggle demo hosts
- `/inn status` — Print listing / connection / host status
- `/inn share on|off` — Share where you rest so mages can teleport to you
- `/inn scan <zone or town>` — Search that zone or town for players (one /who)
- `/inn compact` — Switch between the compact and the full window
- `/inn minimap` — Show or hide the minimap button
- `/inn debug` — Toggle debug chatter
- `/inn mapdebug` — Print map canvas internals
- `/inn probe [mapID] [fileID]` — List file ids a map would load, flag a match
- `/inn maps <name>` — Search the zone index (e.g. `/inn maps zephras`)
- `/inn help` — Show the command list

## Deployment

Deploy to your WoW Forever install:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/deploy.ps1
```

Or on macOS/Linux:

```bash
./scripts/deploy.sh
```

## Building a release

1. `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bump-version.ps1 <version>`:
   sets `## Version` in `Innlight.toc` and `NS.ADDON_VERSION` in `Core/Init.lua`, and creates
   `Changelogs/v<version>.txt` from a template.
2. Write the player-facing notes in `Changelogs/v<version>.txt`.
3. `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/publish.ps1` (or
   `scripts\publish.cmd`): checks the two versions match and the changelog is filled in,
   runs luacheck, and builds `dist/Innlight-<version>.zip` with a top-level `Innlight/`
   folder. Add `-Deploy` to also run `scripts/deploy.ps1`.

## Credits

- **LibSharedScrollsNetwork-3.0** by exeDavid (MIT)
- **CallbackHandler-1.0** (Ace3 project), **LibDataBroker-1.1** (tekkub) and **LibDBIcon-1.0**
  (funkehdude): bundled unmodified for the minimap button; each is distributed under its own
  upstream terms (see the libraries' project pages on CurseForge / WowAce).
- Map reveal data from **OpenMap** (MIT, see LICENSES/OpenMap-MIT.txt); map art is Blizzard's

## License

MIT — See LICENSE for details. `Data/Reveal.lua` comes from OpenMap (MIT, see
LICENSES/OpenMap-MIT.txt).
