# Innkeeper data pipeline

Generates `Data/Settlements.lua` (the inn table the addon ships) and `innkeepers.csv`
(one row per innkeeper NPC, with verification notes). `Data/Settlements.lua` is a generated
file: change `build.py` and regenerate, never hand-edit it.

Not part of the addon package: `Tools/` is not in `Innlight.toc`, and `scripts/manifest.ps1`
builds the zip from the TOC.

## Files

| File | What it is |
| --- | --- |
| `build.py` | The generator. Reads `oog_parsed.json` + `cache/tt_*.json`, applies the hand-curated `META` (per NPC: subzone, faction, include, note) and `CITY` (capitals / Shen'dralas) tables, and checks (default) or writes (`--write`, which also refreshes `innkeepers.csv`) `Data/Settlements.lua`. |
| `fetch.py` | Downloads the Out of Games innkeeper list, then each NPC's OOG page and Wowhead tooltip JSON into `cache/` (skips files already cached; 1.1 s between requests). Needs `requests`. |
| `parse.py` | Parses the cached OOG NPC pages (`cache/oog_npc_*.html`) into `oog_parsed.json` (name, zone, x, y, side, title). |
| `fextra.py` | Lookup helper: fetches a Fextralife wiki zone page and prints its innkeeper mentions and named areas. Used by hand to pick subzone names for the new Forever zones (`python fextra.py Mount_Hyjal`). |
| `oog_parsed.json` | Parsed OOG coordinates (the coordinate source for the Lua). |
| `cache/tt_<npcId>.json` | Wowhead Forever tooltip JSON per NPC (zone id + map coords, used to cross-check). |
| `innkeepers.csv` | Build output: every NPC, including the ones left out of the Lua and why. |

## Data sources

- **Out of Games, WoW Forever NPC pages** (`outof.games/realms/forever/npcs/innkeepers/` and
  `/realms/forever/npc/<id>/`): names, zones, coordinates, side.
- **Wowhead Forever tooltips** (`nether.wowhead.com/forever/tooltip/npc/<id>`): map coords used
  to verify OOG's (within 0.6); disagreements are listed by `build.py` and noted in META.
- **Fextralife WoW Forever wiki** (`wowforever.wiki.fextralife.com`): subzone names for the new
  zones (Azshara, Mount Hyjal, Riverglades, Shen'dralas, Zephras Isle).

## Regenerate

```
python build.py --check   # default: unified diff vs Data/Settlements.lua, exit 1 if different
python build.py --write   # overwrite Data/Settlements.lua
```

Runs from any directory, offline, from the cached JSON only (standard library, Python 3).

## Refreshing or adding an inn

The scraped HTML (`cache/*.html`) is not kept in the repo. To refresh from the web:
`python fetch.py`, then `python parse.py`, then `python build.py --check`.

A new inn needs two things: its `cache/tt_<npcId>.json` tooltip (and an entry in
`oog_parsed.json`, which `fetch.py` + `parse.py` produce), and a `META` row in `build.py`
(`npcId: (subzone, faction or None for neutral, 1 to include / 0 to skip, note)`); `build.py`
stops with a `KeyError` on any NPC that has no META row.
