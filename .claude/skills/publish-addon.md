---
name: publish-addon
description: Release checklist for Innlight (WoW Forever) - changelog, version bump, lint, zip, deploy, in-game smoke test
user_invocable: true
---

# Publish Innlight

Cut a release zip of Innlight and put it in front of the user for an in-game check.
Scripts live in `scripts/`; run them from the repo root (`D:\Programming\WoWAddons\Innlight`).

## Standing rules (read first)

- **No merge, tag or push until the user confirms in-game.** "Zip built" and "deployed" are
  not confirmation. Stop after step 6 and wait for an explicit "works" from the user.
- **No AI attribution** in commits, tags or PR text (no `Co-Authored-By`, no "Generated with").
- Never edit `Libs/LibSharedScrollsNetwork-3.0`.

## 1. Changelog

`Changelogs/v<version>.txt`, plain text:

```
v<version>

New Features
- One short line: the feature and what the player can do with it

Improvements
- ...

Bug Fixes
- ...
```

- Same headings as Hearth & Seek (New Features / Improvements / Bug Fixes). The first
  release's header was `v1.0.0 — Initial Release`.
- Keep only sections that have bullets. One bullet per change, one line, no trailing period,
  no "Title — description" prefix; keep it brief (see v1.0.0.txt).
- Write for players: what they see and do. No internals, no review fixes, no refactors,
  no file names, no tooling.
- Show the draft to the user and wait for approval before packaging.

## 2. Version

- New version: `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bump-version.ps1 <version>`.
  It updates `## Version` in `Innlight.toc` and `NS.ADDON_VERSION` in `Core/Init.lua`,
  creates the changelog from a template if missing, and prints the diff.
- Check `## Interface:` in `Innlight.toc` is the current Forever build (16001 at the time of
  writing). If Forever has patched, ask the user for the new number; cross-check the
  `## Interface:` of other Forever-only addons under
  `D:\Games\World of Warcraft\_forever_\Interface\AddOns\`. An outdated Interface marks the
  addon "Out of date" for players: release blocker.
- The zip and the dev mirror are derived from the TOC by `scripts/manifest.ps1`: the TOC,
  every file it (and its XML files) loads, the textures the TOC/Lua name under `Media\`, the
  `README.md` and the licence files (`LICENSE`, `LICENSES/`, each bundled library's own
  LICENSE). Nothing else ships. A new texture ships only once the TOC or a Lua file references it; publish prints
  what it left out.

## 3. Lint

`..\HearthAndSeek\Tools\bin\luacheck.exe . --config .luacheckrc` must report 0 errors
(publish runs it too and stops on errors). Fix warnings before a release.

## 4. Zip

`powershell -NoProfile -ExecutionPolicy Bypass -File scripts/publish.ps1`

Checks version sync and the changelog (no `TODO` left), runs luacheck, and writes
`dist/Innlight-<version>.zip` with a top-level `Innlight/` folder holding the game files
(`Innlight.toc`, `Core/`, `Data/`, `UI/`, `Libs/`, the referenced `Media/*.tga`) plus
`README.md` and the licence files (`LICENSE`, `LICENSES/`, LibSharedScrollsNetwork's LICENSE).
`Art/`, `Docs/`, `scripts/`, `Media/screenshots/`, library docs and spare textures never ship.
List the zip, check the "Left out" lines publish printed, report path and size.

## 5. Deploy

Routine: `scripts/publish.ps1 -Deploy` (`scripts/deploy.ps1` copies the manifest files into
`_forever_` and removes anything else from the installed folder, so mirror = zip).
To test the exact package instead (the release rehearsal, done before every upload):
`scripts/install-zip.ps1` removes the installed `Innlight` folder and extracts the newest
`dist/Innlight-*.zip` into `Interface\AddOns`, then lists what landed. SavedVariables live
under `WTF\` and are not touched. The user then restarts the client (new textures need a
full start) and runs `Docs/03-Testing.md`.

## 6. In-game smoke test

Ask the user to `/reload` (or restart if the TOC changed) and run `Docs/03-Testing.md`:

1. Diagnostics
2. Window shell
3. Search
4. Player rows
5. Compact mode
6. Sharing and settings
7. Crash log: finding a bad file id (only if the client crashed)
8. Other commands

Plus: the About block in Settings reads `Innlight v<version>`, and nothing raises a Lua error.

## 7. After the user confirms

Only now: commit (no attribution footer), merge, tag `v<version>`, push, and upload the zip
with the changelog text to CurseForge — each step on the user's go-ahead.
