param([string]$Driver = "$PSScriptRoot\PadSimDriver.ps1", [string]$LogFile = '')
. "$PSScriptRoot\_TestEnv.ps1"
if (-not $LogFile) { $LogFile = "$env:PGH_TEST_ROOT\_out\padsim-log.txt" }
$ErrorActionPreference = 'Stop'
$ssd = "$env:PGH_TEST_ROOT\SSD"; $dir = "$ssd\Portable System"
$src = [IO.File]::ReadAllText("$dir\Portable Game Hub.ps1")
$marker = '$null = $script:Window.ShowDialog()'
if (-not $src.Contains($marker)) { throw 'marker not found' }
$copy = "$dir\Portable Game Hub.padsim.ps1"
[IO.File]::WriteAllText($copy, $src.Replace($marker, ". '$Driver'`n" + $marker), (New-Object Text.UTF8Encoding($true)))
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC1"; $env:PGH_NOSOUND = '1'
$p = Start-Process powershell.exe -ArgumentList '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$copy`"" -PassThru -WindowStyle Hidden
if (-not $p.WaitForExit(150000)) { Stop-Process -Id $p.Id -Force; 'TIMEOUT - killed the test process' }
Remove-Item -LiteralPath $copy -ErrorAction SilentlyContinue
Get-Content $LogFile | Where-Object { $_ }
