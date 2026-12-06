# Test report - Portable Game Hub v1.0.0

All tests ran on dummy data (a fake drive and two fake PC profiles) with `PGH_TEST_PROFILE`. The SteamGridDB tests talk only to a
local mock server (`tests\Mock-Sgdb.ps1`, 127.0.0.1:8765). Run on Windows 11 on a single PC.

## Results
| Suite | Result |
|---|---|
| Run-All (FakePC1 + FakePC2) | 111 + 74 passed, 0 failed |
| Test-Release (headless feature tests) | 126 passed |
| Test-Pad (controller mapping + in-app dialogs) | 132 passed |
| Test-Nav (real window, keyboard / pad navigation, options panel) | 38 passed |
| Test-Window (real window, UI Automation, mouse double-click launches a dummy game) | 15 passed |
| Test-PadSim (simulated pad on the real window) | completed |
| Test-NoProfile (PGH_TEST_PROFILE inert when unset) | exit code 0 |
| Test-Scale (clipping check at 9 window sizes + CONSOLE) | 0 elements outside the window |
| Test-Sgdb (headless, mock API) | 79 passed |
| Test-Art (real window + mock API) | 41 passed |
| Test-Tiles13 (cover grid) | 13 passed |

Test-Pad and Test-Window are timing-sensitive: run them alone.

## Header chips and Key screen
| Suite | Result |
|---|---|
| Test-Chips (header chips and shortcuts) | 44 passed |
| Test-Key (badge list completeness, KEY screen) | 20 passed |

The other suites above were re-run after these were added with the same results.

## Not covered
- The real SteamGridDB API. The mock follows the v2 behaviour as understood when it was written; parameter and field names,
  status codes, rate limits and endpoints are unconfirmed. Use TEST KEY first, then check CONSOLE.
- Real games, physical controllers, a physical external drive.
- A true 3840x2160 window (the test screen was 1920x1080) and Windows scaling other than 100 %.
- The smoothness of animations.
- Real Ctrl+V key presses in the key field (the paste function itself was tested).
