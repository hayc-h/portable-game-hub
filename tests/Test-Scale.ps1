. "$PSScriptRoot\_TestEnv.ps1"
$ErrorActionPreference = 'Stop'
$ssd = "$env:PGH_TEST_ROOT\SSD"; $dir = "$ssd\Portable System"
$src = [IO.File]::ReadAllText("$dir\Portable Game Hub.ps1")
$marker = '$null = $script:Window.ShowDialog()'
if (-not $src.Contains($marker)) { throw 'marker not found' }
$copy = "$dir\Portable Game Hub.scale.ps1"
[IO.File]::WriteAllText($copy, $src.Replace($marker, ". '$PSScriptRoot\ScaleDriver.ps1'`n" + $marker), (New-Object Text.UTF8Encoding($true)))
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC1"
$p = Start-Process powershell.exe -ArgumentList '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$copy`"" -PassThru -WindowStyle Hidden
if (-not $p.WaitForExit(280000)) { Stop-Process -Id $p.Id -Force; 'TIMEOUT - killed the capture process' }
Remove-Item -LiteralPath $copy -ErrorAction SilentlyContinue
Get-Content "$env:PGH_TEST_ROOT\_out\scale-log.txt" | Where-Object { $_ }
