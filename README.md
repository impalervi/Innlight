# Innlight

A sleek map of inns where a mage can be reached with the **Scroll of Liminal Passage** on WoW Forever.

Innlight is built on **LibSharedScrollsNetwork-3.0**, so it shares hosts with every addon using that library for seamless cross-addon communication.

## Status

v0.1 prototype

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

## Credits

- **LibSharedScrollsNetwork-3.0** by exeDavid (MIT)
- **CallbackHandler-1.0** (Ace3 project), **LibDataBroker-1.1** (tekkub) and **LibDBIcon-1.0**
  (funkehdude): bundled unmodified for the minimap button; each is distributed under its own
  upstream terms (see the libraries' project pages on CurseForge / WowAce).
- Map reveal data from **OpenMap** (MIT, see LICENSES/OpenMap-MIT.txt); map art is Blizzard's

## License

MIT — See LICENSE for details. `Data/Reveal.lua` comes from OpenMap (MIT, see
LICENSES/OpenMap-MIT.txt).
