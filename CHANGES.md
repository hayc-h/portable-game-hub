# Portable Game Hub - changes

## Unreleased (after v1.3)
- Header hints are clickable chips with keyboard shortcuts (Enter, O, Esc, T, S, L, F, M, F1); panels have a BACK button.
- Typing a name that starts with O, T, S, L, F or M now needs Shift for the first letter.
- KEY screen explaining every badge, chip and button, built from the same list the tiles use.

## v1.3 public release
- Removed the built-in per-game save rules and the emulator-specific save hints. Saved rules in an existing config keep working.
- Launcher source (`src\launcher`) and `build.ps1` added; tests use relative paths and fictional games.

Built from Release 1.2.

## Release 1.3: Steam-library style cover grid
- Tiles are bare 2:3 portrait covers (artwork fills the tile, rounded corners). No card, no title, no big letter.
- Placeholder when there is no art: gradient in a name-derived colour + the name in large wrapped text + small EXE icon.
- Status only as corner badges with tooltips: `!` (needs setup / choose EXE / confirm on play), star (favourite),
  `J` / `C` / `G` (save method), `ART ?` (art not matched). Hidden games are dimmed. Details stay in the bottom bar.
- Selection: 5 px yellow outline + 5 % scale-up animation (`DoubleAnimation`, 140 ms); the tile is raised above its neighbours.
  Item margin 12 and list padding keep the enlarged tile inside the scroll area. `Ensure-TileVisible` scrolls the selected tile fully into view
  and leaves part of the row above / below visible where there is room.
- Size: `Get-TileDims` picks the column count from the panel width and the UI scale (7 at 1080p, about 11 at 4K) and
  stretches the tile to fill the row evenly; `Apply-TileSize` pushes it into the window resources (`TileW` / `TileH`, DynamicResource), so resizing does not rebuild the list.
- Bug found while testing and fixed: `Get-GridCols` compared tile corners; the scaled selected tile's corner moves, so with the first
  tile selected it reported 1 column (Up / Down would have broken). It now compares tile centres.
- Not done: a separate "Recently played" row (the grid stays one flat list so four-direction navigation is unchanged; use SORT > RECENTLY PLAYED).

## Release 1.2: SteamGridDB artwork
- New: SETTINGS > STEAMGRIDDB (masked key entry, paste, TEST KEY, automatic art on/off, hero + logo on/off, tile shape,
  fetch missing art, remove key), automatic art with confident-match rules, ART search screen per game (grid / hero / logo / icon,
  local file, reset to default), REFRESH ART, FETCH MISSING ART FOR ALL GAMES, hero + logo in the bottom bar.
- Network: background RunspacePool, TLS 1.2, one API call at a time with a 350 ms gap, 429 / Retry-After handling, offline and bad-key
  short-circuits, JSON <= 1 MB, pictures <= 8 MB with magic-byte checks, https only.
- Storage: `Portable System\steamgriddb.key` (personal, never logged), `Portable System\Covers\*.png`, relative paths + `ArtSource`,
  `ArtStatus`, `ArtTried` in `PortableGameHub.json`.

## Unchanged (compared with 1.1)
Checked by comparing every function with Release 1.1 (292 functions): none removed, none of `Plan-*`, `Act-*`, `Advance-Session` (step runner),
backup / restore / history, the controller focus gate or `Handle-MainEvent` changed. Changed (15): Dlg-PadTick (also polls the art queue),
Get-GridCols, Get-ImageFile, Get-ImgStamp (art paths), Kb-OnKey, Kb-Refresh, Show-PadKeyboard (mask + paste), New-DlgCtx (`OnTick`),
New-GameItem, Show-GameOptions (ART, REFRESH ART), Show-MoreMenu (+FETCH MISSING ART), Show-SettingsMenu (+STEAMGRIDDB), Step-ImgLoad,
Update-Details, Update-UiScale. 80 functions added (art / SteamGridDB, tile sizing, ART screen).
# Release 1.1 notes (kept)

Built from Release 1.0.

## Release 1.1: HOME is now a game grid
- Left list + right panel replaced by a scrollable grid of large tiles (icon or cover, name, save-method /
  warning chips). Columns reflow with the window; the whole window scales for 4K and small screens.
- Selected tile: yellow border drawn inside the tile (no clipping), always scrolled into view.
  Info bar at the bottom: name, position, last played, play time, save status.
- Controls: D-pad / left stick in four directions (Left/Right wrap across rows), A / Cross launches,
  Y / Triangle opens that game's options panel (CHOOSE EXE, OPEN FOLDER, SAVE SETUP, CHECK SAVES,
  RESTORE BACKUP, LAUNCH OPTIONS, favourite, hide, cover art, per-PC), B / Circle closes the panel / goes
  back and never closes the hub. LB / RB still switch tabs. Header hints: A Launch, Y Options, B Back
  (Xbox / PlayStation labels as before). X sort, LT / RT letters, View search, Menu = MORE.
- Keyboard: arrows, Enter, Space (or Menu key) = options, Esc. Mouse: click, double-click, right-click.
- PlayStation pads through WinMM: all button numbers are in one table, `$script:DInputMap`.
- Icons / covers load incrementally. Fixed: a PowerShell-wrapped `BitmapImage` never showed in the tiles
  (WPF binding error); the image is now unwrapped, so EXE icons and covers appear.
- MORE menu: REFRESH THE LIBRARY. The "Recently played" duplicate section is off in the grid (`$script:ShowRecentSection`).
- Removed: hero panel and its ten panel buttons (PLAY, CHOOSE EXE, ... now live in the options panel / A).

## Unchanged (compared with 1.0)
Save logic (Plan-Junction, Plan-Copy, conflict rules, Backup-Dest, Act-Robo verification), the step runner,
dialogs, focus gate, tabs. Checked by comparing every function with 1.0: 244 functions, only these differ - Convert-WinMMState (button table), Get-DisplayList, Get-SaveChip, New-GameItem, Rebuild-GameList, Set-PadFocus (shim), Show-MoreMenu (+REFRESH), Show-SaveStatus, Step-ImgLoad (image fix), Update-Details (info bar), Update-Hints, Handle-MainEvent (new button map). Removed: Press-PanelButton. Added: Find-ItemUnder, Get-GridCols, Get-GridTarget, Move-Grid, Show-GameOptions. No Plan-*, Act-*, Advance-Session, Backup, restore or history function changed.

# Release 1.0 notes (kept)

Built from Update 4.2.

## New
Restore backup, backup cleanup, safe eject / SSD-loss handling, session history, last played + play time,
favourites / sort / hide / search / letter jump, game icons + covers, launch options, helper programs,
per-PC settings toggle, Xbox/PlayStation button names, generated sounds + subtle fades, window scaling,
controller test and "why PLAY did nothing" messages, focus gate for controller input,
`Portable Game Hub.exe` launcher.

## Changes to existing code (declared)
Save logic (Plan-Junction, Plan-Copy, conflict rules, Backup-Dest, Act-Robo verification) is unchanged.
Changed functions that touch sessions, all small hooks:
- `S-Robo` gained an optional `Xd` exclusion list and `Files-Copied` an optional skip list (needed so the
  per-PC copy does not recurse into the `_PC-*` folders). Default behaviour identical.
- `Advance-Session`: game branch records last-seen time / exit code and supports `Test-ProcExited`; new
  `helper` step kind; `Hist-Robo` after a verified copy.
- `Act-Identify`, `Act-EnqPost`: queue the optional pre / post helper steps.
- `Act-Launch`: starts the game through the launch plan (arguments, start-in folder, admin) and records the
  play start.
- `Act-Finish`, `Abort-Session`, `Start-Session`, `Write-Console`: history, play-time flush, SSD / busy
  guards and feedback messages.
- `Act-SetupStart`: existing-setup prompt may offer PER-PC SETTINGS (tests keep the 3-way prompt).
- `Load-Config`: reads the optional `Settings` block. New optional JSON fields: Fav, Hidden, PlaySeconds,
  LastPlayed, Cover, Launch, Pre, Post.
- `Get-PadState` is now a focus-gated wrapper around `Get-PadRawState`; pad mapping gained X, Y, Start, Back,
  LT, RT. Dialog engine, browser, keyboard: scaling, glyph names, free-text / image modes.
- Found and fixed during testing: the incremental EXE scan never refreshed the list when it finished.

## Not changed
Hub script is not touched by the EXE launcher; `Start Portable Game Hub.vbs` is kept.