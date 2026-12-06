# Headless test harness for Portable Game Hub Update 4. Run one process per fake PC:
#   powershell -NoProfile -File Test-Hub.ps1 -PC FakePC1 [-Root the test data folder]
param([string]$PC = 'FakePC1', [string]$Root = '', [string]$Only = '')
. "$PSScriptRoot\_TestEnv.ps1"
if (-not $Root) { $Root = "$env:PGH_TEST_ROOT\SSD" }
$ErrorActionPreference = 'Stop'
if (-not $Root.StartsWith("$env:PGH_TEST_ROOT", [StringComparison]::OrdinalIgnoreCase)) { throw 'Root must be under the test data folder' }
$env:PGH_TEST_PROFILE = Join-Path "$env:PGH_TEST_ROOT" $PC
$env:PGH_HEADLESS = '1'
$env:PGH_QUIET = '1'
$Hub = Join-Path $Root 'Portable System\Portable Game Hub.ps1'
. $Hub
$ErrorActionPreference = 'Stop'

$global:Pass = 0; $global:Fail = 0
$script:Answers = New-Object System.Collections.Queue
$script:Prompts = New-Object System.Collections.Generic.List[string]
function Ask-YesNo([string]$text, [string]$title) {
    $script:Prompts.Add($title)
    if ($script:Answers.Count -eq 0) { throw "UNEXPECTED PROMPT: $title" }
    $a = $script:Answers.Dequeue(); return [bool]$a
}
function Ask-YesNoCancel([string]$text, [string]$title) {
    $script:Prompts.Add($title)
    if ($script:Answers.Count -eq 0) { throw "UNEXPECTED PROMPT: $title" }
    return [string]$script:Answers.Dequeue()
}
function Show-ManualDialog([string]$game, $portableMatch, [string]$why, [bool]$allowSkip) {
    $script:Prompts.Add("ManualDialog:$game")
    if ($script:Answers.Count -eq 0) { throw "UNEXPECTED MANUAL DIALOG: $game" }
    return $script:Answers.Dequeue()
}

function Check([bool]$cond, [string]$what) {
    if ($cond) { $global:Pass++; Write-Host "  PASS  $what" -ForegroundColor Green }
    else { $global:Fail++; Write-Host "  FAIL  $what" -ForegroundColor Red }
}
function Log-Has([string]$pattern) { return (@($script:HeadlessLog | Where-Object { $_ -match $pattern }).Count -gt 0) }
function Read-T([string]$p) { if (Test-Path -LiteralPath $p) { return (Get-Content -LiteralPath $p -Raw) }; return '' }
function Plan-Game([string]$exeRel, [string]$plan) {
    $exe = Join-Path $script:SsdRoot "Games\$exeRel"
    Set-Content -LiteralPath ([IO.Path]::Combine((Split-Path -Parent $exe), [IO.Path]::GetFileNameWithoutExtension($exe) + '.pgh-test.txt')) -Value $plan -Encoding ASCII
}
function Run([string]$name, [object[]]$answers = @(), [bool]$setup = $false, [int]$timeout = 120) {
    Write-Host "`n=== $PC : $(if ($setup) { 'SAVE SETUP' } else { 'PLAY' }) $name ===" -ForegroundColor Cyan
    $script:Answers.Clear(); foreach ($a in $answers) { $script:Answers.Enqueue($a) }
    $script:Prompts.Clear(); $script:HeadlessLog.Clear()
    $script:Games = @(Get-GameLibrary)
    $g = $script:Games | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if (-not $g) { throw "game not in library: $name" }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Start-Session $g $setup
    $maxTick = 0
    while ($script:Sess -and $sw.Elapsed.TotalSeconds -lt $timeout) {
        $t0 = [Diagnostics.Stopwatch]::StartNew()
        try { Advance-Session } catch { Write-Console "HARNESS: step threw: $($_.Exception.Message)"; try { Abort-Session "harness abort" } catch { $script:Sess = $null; $script:Busy = $false } }
        if ($t0.ElapsedMilliseconds -gt $maxTick) { $maxTick = $t0.ElapsedMilliseconds }
        Start-Sleep -Milliseconds 25
    }
    if ($script:Sess) { Write-Host "  TIMEOUT" -ForegroundColor Red; $global:Fail++; $script:Sess = $null; $script:Busy = $false }
    $script:LastMaxTick = $maxTick
    if ($env:PGH_SHOWLOG -eq '1' -or $global:ShowNext) { $script:HeadlessLog | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray } }
    Check ($script:Answers.Count -eq 0) "all scripted answers were used (prompts: $($script:Prompts -join '; '))"
    Check (-not (Log-Has 'HARNESS: step threw|Session error|ERROR in step')) "no unexpected script errors"
}
function Dump-Log { $script:HeadlessLog | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray } }
function Is-LinkTo([string]$l, [string]$target) { $st = Get-PathState $l; return ($st.IsLink -and (Same-Path (Norm-Target $st.Target) $target)) }

$U = $env:PGH_TEST_PROFILE
$GS = Join-Path $script:SsdRoot 'Game Saves'
$RA = Join-Path $U 'AppData\Roaming'
$store = Join-Path $U 'Public\Documents\SampleStore\Cave Crawlers II\1000000000000001'
. (Join-Path $PSScriptRoot "Scenarios-$PC.ps1")

Write-Host "`n$PC RESULT: $global:Pass passed, $global:Fail failed" -ForegroundColor $(if ($global:Fail) { 'Red' } else { 'Green' })
exit $global:Fail

