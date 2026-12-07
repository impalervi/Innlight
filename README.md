<p align="center">
  <img src="Art/logo-horizontal.png" alt="Innlight" width="640">
</p>

<p align="center">
  <em>Every lit inn is a mage waiting.</em><br>
  A map of every inn where a mage can reach you with the Scroll of Liminal Passage, for <strong>World of Warcraft: Forever</strong>.
</p>

<p align="center">
  <a href="https://github.com/impalervi/Innlight/releases"><img alt="Version" src="https://img.shields.io/badge/version-1.0.0-69ccf0"></a>
  <img alt="Game" src="https://img.shields.io/badge/WoW-Forever-f2b84c">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-MIT-lightgrey"></a>
</p>

---

## What it does

The Scroll of Liminal Passage lets a mage teleport to a party member, as long as both are resting
at an inn or in a city. Innlight turns that into a map:

- **The real map, lit by inns.** Blizzard's own world map inside a native window. Every known inn
  shows a disc; inns where someone you can travel to is resting light up with a lantern.
- **The Liminal Network.** Innlight is built on LibSharedScrollsNetwork-3.0, the shared network
  used by several Liminal Passage addons, so their players appear on your map and yours on theirs.
  While you rest at an inn or in a city, other network players can find you and a mage can request
  passage to you.
- **Search anywhere.** Click a `?` disc, pick a place from the Zones list, or type a town name: one
  `/who` finds the players there, including people without any addon.
- **One-click travel.** Each player row has **Passage** (their addon invites you), **Whisper**,
  **Invite** and **Teleport**. Teleport targets your host and uses the scroll; the summon is
  accepted only for that host, right after you used it. Party members are highlighted, and a trip
  banner follows you until you arrive.
- **Your own words.** Write the whisper with `{name}`, `{town}`, `{zone}` and `{tip}` and watch the
  live preview.
- **Compact mode**, a **minimap button**, optional inn discs on **Blizzard's world map**, and host
  toasts when a visitor is on the way.

## Installing

Innlight runs on **WoW Forever** only.

- **CurseForge:** install it with the CurseForge app, or download the zip from the project page.
- **Manual:** download `Innlight-<version>.zip` from the [releases](https://github.com/impalervi/Innlight/releases),
  extract it, and copy the `Innlight` folder into `World of Warcraft\_forever_\Interface\AddOns\`
  so that the path ends in `Interface\AddOns\Innlight\Innlight.toc`. Restart the game.

## Using it

Open the window with `/inn` or the minimap button (left-click opens, right-click switches to the
compact window). Pick a zone or town from the **Zones** list, start typing in the search box, or
click a disc on the map. The **Searched** section shows what you looked for; the **Liminal
Network** section shows every place where a network player is resting right now.

| Command | Does |
|---|---|
| `/inn`, `/innlight` | Open or close the window |
| `/inn scan <zone or town>` | Open the window and search that place |
| `/inn share on\|off` | Share where you rest so mages can teleport to you |
| `/inn compact` | Switch between the compact and the full window |
| `/inn minimap` | Show or hide the minimap button |
| `/inn trip`, `/inn cancel` | Show or cancel the current trip |
| `/inn status` | Connection, listing and online counts |
| `/inn help` | The full list, including the diagnostic commands |

Settings live behind the gear in the window: Liminal Network (sharing, friends & guild only, a
confirmation before a mage joins your party), Travel (whisper template, tip text, leave the party
after arriving), and Map (world-map discs and their opacity, minimap button).

## Building from source

```powershell
# mirror the repo into your WoW Forever install (set wowDir in deploy.config.json first)
powershell -ExecutionPolicy Bypass -File scripts/deploy.ps1

# bump the version in the TOC and Core/Init.lua and scaffold the changelog
powershell -ExecutionPolicy Bypass -File scripts/bump-version.ps1 <version>

# lint, check the changelog and build dist/Innlight-<version>.zip (add -Deploy to mirror too)
powershell -ExecutionPolicy Bypass -File scripts/publish.ps1
```

`scripts/deploy.sh` does the mirroring on macOS and Linux. Design notes, research and the
in-game test checklist are under `Docs/`.

## Credits

- **LibSharedScrollsNetwork-3.0** by exeDavid (MIT): the shared Liminal Network.
- **CallbackHandler-1.0** (Ace3 project), **LibDataBroker-1.1** (tekkub) and **LibDBIcon-1.0**
  (funkehdude), bundled unmodified for the minimap button; each is distributed under its own
  upstream terms (see the libraries' project pages on CurseForge / WowAce).
- Map reveal data from **OpenMap** (MIT, see `LICENSES/OpenMap-MIT.txt`); map art is Blizzard's.
- Innkeeper positions compiled from Wowhead's and Out of Games' Forever databases.
- Written by ImpalerV (Marvi Sparkweaver).

## License

MIT, see [LICENSE](LICENSE). `Data/Reveal.lua` comes from OpenMap under its MIT licence
(`LICENSES/OpenMap-MIT.txt`). World of Warcraft and its map art are property of Blizzard
Entertainment.
