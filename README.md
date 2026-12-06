# Portable Game Hub

MADE WITH AI!

Version 1.0.0

A controller-friendly game launcher for Windows that lives on an external drive and takes your save files with you from PC to PC.

> **Back up your saves before you use this.** The hub moves, copies and links save folders. It is designed to be careful, but it is a hobby project with no warranty, and most of its testing used dummy games. Keep your own separate copy of any save you care about.

![The game grid](docs/images/grid.png)

## Features

- **Save manager**: connects a game's save or settings folder to the drive, either with a **directory junction** or with **copy before launch, sync back after exit** for games that do not work through a junction.
- **Automatic detection**: finds existing junctions into `Game Saves`, folders named like the game that hold save or settings files, and saves already inside the game folder. Folders found by name are only used after you confirm them.
- **Manual setup** with an in-app folder and file picker you can drive entirely with a controller, including an on-screen keyboard.
- **Backups and restore**: timestamped backups, restore from the list, and optional cleanup of old backups.
- **Per-PC settings**: keep graphics or control settings separate for each computer while progress stays shared.
- **SteamGridDB artwork** (optional, needs your own free API key).
- **Cover grid UI** that scales from small screens to 4K, with favourites, sorting, hiding, search and letter jump.
- Launch options (arguments, start-in folder, run as administrator), pre/post helper programs, play time, session history and a safe-to-unplug indicator.

Headless or command-line launching of a single game is **not** included.

| Options | Folder picker |
|---|---|
| ![Game options](docs/images/options.png) | ![Folder picker](docs/images/folder-picker.png) |

| Restore backup | Artwork search |
|---|---|
| ![Restore a backup](docs/images/restore-backup.png) | ![Artwork search](docs/images/artwork-search.png) |

Screenshots show made-up test games.

## How it works

The hub is one PowerShell script with a WPF window. It treats the folder above its own as the drive root:

```
X:\
  Portable System\    the hub, its config, artwork and logs
  Games\              one folder per game
  Game Saves\         portable saves; backups go to Game Saves\_Backups
```

When you launch a game it:

1. Checks the game is not already running.
2. Re-checks the remembered save locations on this PC. Locations are stored as `%APPDATA%`-style tokens and drive paths are stored relative, so a new drive letter or user name does not matter.
3. For an unknown game, searches the standard save folders (never the whole drive), and asks you if the result is not certain.
4. Prepares and verifies the folder, then launches the game.
5. Waits for the game and its helper processes to exit, then checks the junction or copies the save back and verifies it.

The CONSOLE tab shows every step.

## Install and first run

Requirements: Windows 10 or 11 with Windows PowerShell 5.1. The drive must be one thing Windows can write to; junctions are created on the PC's own disk, so that disk must be NTFS. No administrator rights are needed.

1. Download `Portable-Game-Hub-v1.0.0.zip` from the Releases page.
2. Extract it into `X:\Portable System\` (your drive letter).
3. Put each game in its own folder under `X:\Games\`.
4. Start `Portable Game Hub.exe` or `Start Portable Game Hub.vbs`.
5. Pick a game and press **A** / Enter. Use **CHECK SAVES** (read-only) first if you want to see what the hub would do.

The EXE is unsigned, so Windows SmartScreen may warn about it. The `.vbs` does the same job, and you can build the EXE yourself with `build.ps1`. Both start PowerShell with `-ExecutionPolicy Bypass` for this one script.

You do not need to create a config. `PortableGameHub.example.json` only shows the format.

### SteamGridDB artwork (optional)

Go to **MORE > SETTINGS > STEAMGRIDDB**, enter your own key (steamgriddb.com > Preferences > API) and use **TEST KEY**. The key is stored in `Portable System\steamgriddb.key`. It is stored as plain text: do not share that file or give someone a drive that contains it. Art is added automatically only on a confident match; otherwise pick it yourself from **ART** in the game's options. Artwork belongs to its creators and publishers; it is cached for your personal use, so do not redistribute it. This project is not affiliated with SteamGridDB.

## Controls

| Action | Xbox | PlayStation | Keyboard | Mouse |
|---|---|---|---|---|
| Move | D-pad / left stick | D-pad / left stick | Arrows | Click |
| Launch | A | Cross (or Square) | Enter | Double-click, LAUNCH chip |
| Game options | Y | Triangle | O, Space or Menu key | Right-click, OPTIONS chip |
| Back / clear search | B | Circle | Esc | BACK chip or button |
| Switch HOME / CONSOLE | LB / RB | L1 / R1 | T or Ctrl+Tab | Tab header, TABS chip |
| Sort | X | Square* | S or F3 | SORT chip |
| Next letter | RT (LT back) | R2 (L2 back) | L or Page Down (Page Up back) | LETTER chip |
| Search | View | Share | F or Ctrl+F | SEARCH chip |
| MORE menu | Menu | Options | M or F4 | MORE chip |
| Key (badge legend) | Menu > KEY | Options > KEY | F1 | KEY chip |

\*On generic DirectInput pads, Square launches by default; see the button table below.

The header chips show keyboard keys while no controller is detected. **Tab / Shift+Tab** moves between the grid and the chips. Type a game's name to jump to it; if it starts with O, T, S, L, F or M, hold **Shift** for the first letter. F2 toggles favourite and F5 refreshes. Controller input is read only while the hub is the active window. B never closes the hub.
In the folder picker: **A** opens or selects, **B** goes up one level, **LB / RB** switch between quick locations and folders.

**PlayStation pads** that appear as generic DirectInput controllers use the button table `$script:DInputMap` near the top of the script. Button numbers vary between pads and drivers: check yours in **MORE > CONTROLLER TEST** and edit the table if needed.

## The Key

Every badge, chip and button is explained in the app: **KEY** in the header, **F1**, or **MENU > KEY**.

![The Key](docs/images/key-1080p.png)

## Safety design

- Your save files are not deleted. When a local folder has to make way for a junction, it is backed up and renamed to `*.pgh-local-<time>`.
- An empty local folder may be replaced by a junction.
- Conflicting local and portable saves are never merged silently: you are asked. Locations configured as "portable wins" back up the local copy and then restore the portable one.
- A junction pointing somewhere unexpected stops the launch.
- If a known game's portable folder is missing, the hub stops instead of creating an empty one.
- Copies are verified (file size, and SHA-256 for sets under 200 MB). Robocopy is used without `/MIR` or `/PURGE`.
- Restore makes a fresh backup of the current save first.
- **CLEAN BACKUPS** is the only feature that deletes backup folders, and only after you confirm. It keeps the newest 10 per game and nothing younger than 14 days by default.
- The config is written through a temporary file and keeps a `.bak`.

## Testing and limitations

Tested with automated suites on dummy data and simulated PCs (see [TEST_REPORT.md](TEST_REPORT.md)). Not every real game or controller has been tried, and neither has the real SteamGridDB API or a physical external drive. **Back up your saves first.**

- Windows only.
- Detection is a heuristic. Check what it proposes.
- The hub cannot know whether a game really reads the folder you chose. Verify with a save you can afford to lose.
- Games that store saves in the registry or only in a cloud service are not handled.
- Launchers that start another program and exit are followed on a best-effort basis. An elevated game started from a non-elevated hub is watched by program name only.
- Do not unplug the drive unless the footer says **SAFE TO UNPLUG**.

## Development

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1 -Package   # EXE and release zip in dist\
powershell -ExecutionPolicy Bypass -File tests\Run-All.ps1    # core save tests
```

See [CONTRIBUTING.md](CONTRIBUTING.md). Licensed under the [MIT License](LICENSE).
