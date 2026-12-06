## Portable Game Hub v1.3

First public release: a controller-friendly launcher on an external drive that carries your game saves between Windows PCs.

**Back up your saves before using it.**

### Highlights
- Save manager using junctions or copy-and-sync, with verified timestamped backups and restore
- Automatic save detection, plus a controller-friendly folder picker
- Steam-library style cover grid
- Optional SteamGridDB artwork with your own API key

### Install
Download `Portable-Game-Hub-v1.3.zip`, extract it into `<drive>:\Portable System\`, put games in `<drive>:\Games\`, and start `Portable Game Hub.exe` (unsigned) or `Start Portable Game Hub.vbs`.

### Changed from private 1.3 builds
- No built-in per-game save rules. Rules already stored in an existing `PortableGameHub.json` keep working.
- Emulator-specific save hints were removed.

### Not yet verified
Real games, physical controllers, the real SteamGridDB API and real external-drive use were not covered by the automated tests.
