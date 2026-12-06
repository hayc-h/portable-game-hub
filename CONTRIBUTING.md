# Contributing

## Before you open a pull request

- Target Windows PowerShell 5.1.
- Never add code that deletes or overwrites save data without a verified backup and, where there is a choice, a confirmation.
- Run the tests that cover your change. Anything touching save handling needs `tests\Run-All.ps1`.
- Do not commit keys, configs, artwork, real save files or screenshots that show your user name or paths.

## Tests

All test data is created under `.testdata\` (ignored by git), or under `PGH_TEST_ROOT` if set. The dummy game is compiled from `tests\DummyGame.cs`.

```powershell
cd tests
powershell -ExecutionPolicy Bypass -File Run-All.ps1
```

Every other suite expects a fresh test drive first:

```powershell
powershell -ExecutionPolicy Bypass -File Setup-TestSSD.ps1
powershell -ExecutionPolicy Bypass -STA -File Test-Release.ps1
```

Suites: `Test-Release`, `Test-Pad`, `Test-Nav`, `Test-Window`, `Test-PadSim`, `Test-NoProfile`, `Test-Scale`, `Test-Sgdb`, `Test-Art`, `Test-Tiles13`, `Test-Chips`, `Test-Key`. Add any new badge to `$script:BadgeDefs`; `Test-Key` checks for this.

Some open real windows. `Test-Window` moves the mouse, so leave the PC alone while it runs. Run suites one at a time; they are timing-sensitive.

## Reporting a bug

Include your Windows version, the save method (junction or copy-sync) and the relevant CONSOLE lines. **Remove your user name, PC name and any API key first.**
