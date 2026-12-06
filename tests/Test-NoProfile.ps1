# Proves PGH_TEST_PROFILE is inert unless set to a real value. Loads functions only (PGH_HEADLESS), against the TEST SSD copy.
param([string]$Mode = 'unset')
. "$PSScriptRoot\_TestEnv.ps1"
Remove-Item Env:\PGH_TEST_PROFILE -ErrorAction SilentlyContinue
if ($Mode -eq 'empty') { $env:PGH_TEST_PROFILE = '' }
if ($Mode -eq 'spaces') { $env:PGH_TEST_PROFILE = '   ' }
$env:PGH_HEADLESS = '1'; $env:PGH_QUIET = '1'
. "$env:PGH_TEST_ROOT\SSD\Portable System\Portable Game Hub.ps1"
$ok = $true
$ok = $ok -and ($null -eq $script:TestProfile -or $script:TestProfile -eq '')
$ok = $ok -and ((Token-Path '%APPDATA%') -eq $env:APPDATA)
$ok = $ok -and ((Token-Path '%LOCALAPPDATA%') -eq $env:LOCALAPPDATA)
$ok = $ok -and ((Token-Path '%USERPROFILE%') -eq $env:USERPROFILE)
$ok = $ok -and ((Token-Path '%PUBLIC%') -eq $env:PUBLIC)
$ok = $ok -and ((Expand-Save '%APPDATA%\X Game') -eq (Join-Path $env:APPDATA 'X Game'))
# the "outside the test profile" refusal must NOT be active: a real-looking path passes the safety check
$ok = $ok -and (Test-SafeLocal (Join-Path $env:APPDATA 'Some Game') "$env:PGH_TEST_ROOT\SSD\Game Saves\Some Game")
"mode=$Mode  APPDATA=$(Token-Path '%APPDATA%')  inert=$ok"
exit $(if ($ok) { 0 } else { 1 })
