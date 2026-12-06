. "$PSScriptRoot\_TestEnv.ps1"
# Windowed test of the SteamGridDB screens against the mock server (Release 1.2). Run Setup-TestSSD.ps1 first.
$ErrorActionPreference = 'Stop'
$ssd = "$env:PGH_TEST_ROOT\SSD"; $dir = "$ssd\Portable System"
$port = 8765
$src = [IO.File]::ReadAllText("$dir\Portable Game Hub.ps1")
$marker = '$null = $script:Window.ShowDialog()'
if (-not $src.Contains($marker)) { throw 'marker not found' }
$copy = "$dir\Portable Game Hub.art.ps1"
[IO.File]::WriteAllText($copy, $src.Replace($marker, ". '$PSScriptRoot\TileDriver13.ps1'`n" + $marker), (New-Object Text.UTF8Encoding($true)))
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC1"; $env:PGH_NOSOUND = '1'
$env:PGH_SGDB_UNUSED = "http://127.0.0.1:$port/api/v2"; $env:PGH_SGDB_DELAY_MS = '15'
$mock = $null
try {
    $p = Start-Process powershell.exe -ArgumentList '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$copy`"" -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit(560000)) { Stop-Process -Id $p.Id -Force; 'TIMEOUT - killed the window process' }
} finally {
    
    Remove-Item -LiteralPath $copy -ErrorAction SilentlyContinue
}
Get-Content "$env:PGH_TEST_ROOT\_out\tile-checks.txt" | Where-Object { $_ }



