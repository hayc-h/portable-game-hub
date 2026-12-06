# Portable Game Hub - changes

## 1.0.0 - first public release

Earlier version numbers (1.0 to 1.3) were internal builds. Everything in them is included here.

### Saves
- Save manager using directory junctions, or copy before launch and sync back after exit.
- Automatic detection of save and settings folders; folders found by name need your confirmation.
- Manual setup with an in-app folder and file picker and an on-screen keyboard.
- Verified, timestamped backups, restore, and optional cleanup of old backups.
- Conflicting saves are never merged silently. Optional per-PC settings.
- Safe-to-unplug indicator and handling for a lost drive.

### Library and interface
- Steam-library style grid of 2:3 covers with corner badges, scaling from small screens to 4K.
- Favourites, sorting, hiding, search, letter jump, last played, play time and session history.
- Game options panel: choose EXE, open folder, save setup, check saves, restore, launch options, art.
- Launch options (arguments, start-in folder, run as administrator) and pre/post helper programs.
- Clickable header chips with keyboard shortcuts (Enter, O, Esc, T, S, L, F, M, F1). To type a name starting with O, T, S, L, F or M, hold Shift for the first letter.
- KEY screen explaining every badge, chip and button.
- BACK buttons in panels and in the folder picker.
- Console tab showing every step, generated sounds and subtle fades.

### Controllers
- Controller-first navigation, Xbox and PlayStation button names, a controller test screen, and input only while the hub is the active window.

### Artwork (optional)
- SteamGridDB artwork with your own API key: automatic matching, per-game search, local files, hero and logo.

### Launcher
- `Portable Game Hub.exe` (source in `src\launcher`, built by `build.ps1`) and a `.vbs` alternative.
- No built-in per-game save rules. Rules already stored in an existing config keep working.