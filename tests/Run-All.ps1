. "$PSScriptRoot\_TestEnv.ps1"
# Rebuilds the fake SSD, runs FakePC1 then FakePC2 against the same SSD.
$ErrorActionPreference = 'Continue'
$tools = $PSScriptRoot
& "$tools\Setup-TestSSD.ps1" | Out-Null
$rc1 = 0; $rc2 = 0
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$tools\Test-Hub.ps1" -PC FakePC1 | Tee-Object -FilePath "$env:PGH_TEST_ROOT\_out\result-FakePC1.txt"
$rc1 = $LASTEXITCODE
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$tools\Test-Hub.ps1" -PC FakePC2 | Tee-Object -FilePath "$env:PGH_TEST_ROOT\_out\result-FakePC2.txt"
$rc2 = $LASTEXITCODE
Write-Host "`nFakePC1 exit=$rc1  FakePC2 exit=$rc2"
exit ($rc1 + $rc2)
