. "$PSScriptRoot\_TestEnv.ps1"
# Runs the REAL hub window (key-test copy with a driver injected before the window is shown) and checks that every badge in the code is in the KEY, and drives the KEY screen.
$ErrorActionPreference = 'Stop'
$ssd = "$env:PGH_TEST_ROOT\SSD"; $dir = "$ssd\Portable System"
$src = [IO.File]::ReadAllText("$dir\Portable Game Hub.ps1")
$marker = '$null = $script:Window.ShowDialog()'
if (-not $src.Contains($marker)) { throw 'marker not found' }
$patched = $src.Replace($marker, ". '$PSScriptRoot\KeyDriver.ps1'`n" + $marker)
$copy = "$dir\Portable Game Hub.keytest.ps1"
[IO.File]::WriteAllText($copy, $patched, (New-Object Text.UTF8Encoding($true)))
Set-Content -LiteralPath "$ssd\Games\Brawlforce\Brawlforce_beta.pgh-test.txt" -Value 'sleep 2500' -Encoding ASCII
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC2"
$err = Join-Path $env:TEMP 'pgh_key_err.txt'; $out = Join-Path $env:TEMP 'pgh_key_out.txt'
Remove-Item -LiteralPath "$env:PGH_TEST_ROOT\_out\key-checks.txt" -ErrorAction SilentlyContinue
$p = Start-Process powershell.exe -ArgumentList '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$copy`"" -PassThru -WindowStyle Hidden -RedirectStandardError $err -RedirectStandardOutput $out
if (-not $p.WaitForExit(240000)) { Stop-Process -Id $p.Id -Force; 'TIMEOUT - killed the key-test process' }
Remove-Item -LiteralPath $copy -ErrorAction SilentlyContinue
Get-Content "$env:PGH_TEST_ROOT\_out\key-checks.txt" | Where-Object { $_ }
'--- stderr:'; if (Test-Path $err) { Get-Content $err | Select-Object -First 10 }
$res = @(Get-Content "$env:PGH_TEST_ROOT\_out\key-checks.txt" -ErrorAction SilentlyContinue)
if (-not ($res -match 'KEY RESULT: \d+ passed, 0 failed')) { 'TEST FAILED'; exit 1 }
exit 0
