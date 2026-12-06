# Headless tests for the Release 1.0 features. Runs against the dummy SSD only (the test data folder).
param([string]$Root = '')
. "$PSScriptRoot\_TestEnv.ps1"
if (-not $Root) { $Root = "$env:PGH_TEST_ROOT\SSD" }
$ErrorActionPreference = 'Stop'
if (-not $Root.StartsWith("$env:PGH_TEST_ROOT", [StringComparison]::OrdinalIgnoreCase)) { throw 'Root must be under the test data folder' }
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC1"
$env:PGH_HEADLESS = '1'; $env:PGH_QUIET = '1'; $env:PGH_NOSOUND = '1'
. (Join-Path $Root 'Portable System\Portable Game Hub.ps1')
$ErrorActionPreference = 'Stop'
$global:Pass = 0; $global:Fail = 0
$script:Answers = New-Object System.Collections.Queue
function Ask-YesNo([string]$text, [string]$title) { if ($script:Answers.Count -eq 0) { throw "UNEXPECTED PROMPT: $title" }; return [bool]$script:Answers.Dequeue() }
function Ask-YesNoCancel([string]$text, [string]$title) { if ($script:Answers.Count -eq 0) { throw "UNEXPECTED PROMPT: $title" }; return [string]$script:Answers.Dequeue() }
function Check([bool]$c, [string]$w) { if ($c) { $global:Pass++; Write-Host "  PASS  $w" -ForegroundColor Green } else { $global:Fail++; Write-Host "  FAIL  $w" -ForegroundColor Red } }
function Log-Has([string]$p) { return (@($script:HeadlessLog | Where-Object { $_ -match $p }).Count -gt 0) }
function Pump([int]$timeout = 60) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($script:Sess -and $sw.Elapsed.TotalSeconds -lt $timeout) {
        try { Advance-Session } catch { Write-Console "HARNESS: step threw: $($_.Exception.Message)"; try { Abort-Session 'harness abort' } catch { $script:Sess = $null; $script:Busy = $false } }
        Start-Sleep -Milliseconds 25
    }
    if ($script:Sess) { Write-Host '  TIMEOUT' -ForegroundColor Red; $global:Fail++; $script:Sess = $null; $script:Busy = $false }
}
function Lib([string]$name) { $script:Games = @(Get-GameLibrary); return ($script:Games | Where-Object { $_.Name -eq $name } | Select-Object -First 1) }
function Put([string]$path, [string]$text) { [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $text) }
function Get-Txt([string]$p) { if ([IO.File]::Exists($p)) { return ([IO.File]::ReadAllText($p)).Trim() }; return $null }
$Dummy = "$env:PGH_TEST_ROOT\_out\DummyGame.exe"
$GS = Join-Path $script:SsdRoot 'Game Saves'; $BK = $script:BackupRoot
function New-RelGame([string]$name) {
    $d = Join-Path $script:GamesRoot $name; [void][IO.Directory]::CreateDirectory($d)
    Copy-Item $Dummy (Join-Path $d "$name.exe") -Force
    return $d
}
function Set-Locs([string]$name, $locs) { $e = Get-GameCfg $name $true; $e.Locations = @($locs); [void](Save-Config) }
function New-Loc([string]$kind, [string]$rel, [string]$local, [string]$method) { return [ordered]@{ Kind = $kind; Portable = $rel; Local = $local; Method = $method; Policy = 'Ask'; PerPC = $false; Verified = $false; Source = 'test' } }
function Bk([string]$game, [string]$stamp, [string]$label, [hashtable]$files) {
    $d = Join-Path $BK "$(Safe-Name $game)\$stamp-$label"; [void][IO.Directory]::CreateDirectory($d)
    foreach ($k in $files.Keys) { Put (Join-Path $d $k) $files[$k] }
    return $d
}

Write-Host "`n=== P1 restore a backup ===" -ForegroundColor Cyan
$gd = New-RelGame 'Rel Restore'
Set-Locs 'Rel Restore' @((New-Loc 'Saves' 'Game Saves\Rel Restore' '%APPDATA%\RelRestore' 'Junction'))
$cur = Join-Path $GS 'Rel Restore'; Put "$cur\slot1.sav" 'CURRENT'; Put "$cur\extra.sav" 'EXTRA'
$b1 = Bk 'Rel Restore' '20250101-100000' 'local-Saves' @{ 'slot1.sav' = 'OLD'; 'slot2.sav' = 'OLD2' }
$b2 = Bk 'Rel Restore' '20250102-110000' 'portable-before-sync' @{ 'other\file.dat' = 'DIFFERENT' }
$b3 = Join-Path $BK 'Rel Restore\20250103-120000-local-Saves'; [void][IO.Directory]::CreateDirectory($b3)
[void][IO.Directory]::CreateDirectory((Join-Path $BK 'Rel Restore\notes-by-hand'))
$list = @(Get-BackupList 'Rel Restore')
Check ($list.Count -eq 3) "backup list shows the 3 timestamped folders and ignores odd names (got $($list.Count))"
Check ($list[0].Leaf -like '20250103*') 'newest first'
$st = Get-DirStats $b1; Check ($st.Files -eq 2 -and $st.Bytes -gt 0) 'file count and size of a backup'
$g = Lib 'Rel Restore'
$bi = $list | Where-Object { $_.Path -eq $b1 }; $bi.Files = 2; $bi.Done = $true
$r = Resolve-RestoreTarget $g $bi
Check ($r.Target -and $r.Target.Where -eq 'portable' -and (Same-Path $r.Target.Path $cur)) 'junction game: restore target is the portable folder'
Check ($null -eq (Test-RestoreTarget $r.Target)) 'restore target passes the safety check'
Check (-not (Test-LayoutMatch $b2 $cur)) 'a different-layout backup is detected'
Check (Test-LayoutMatch $b1 $cur) 'a same-layout backup matches'
$script:HeadlessLog.Clear()
[void](Start-RestoreSession $g $bi $r.Target); Pump
Check ((Get-Txt "$cur\slot1.sav") -eq 'OLD') 'restore: file from the backup is back'
Check ((Get-Txt "$cur\slot2.sav") -eq 'OLD2') 'restore: second file restored'
Check ((Get-Txt "$cur\extra.sav") -eq 'EXTRA') 'restore: files not in the backup are NOT deleted'
$pre = @(Get-ChildItem "$BK\Rel Restore" -Directory | Where-Object { $_.Name -match 'pre-restore$' })
Check ($pre.Count -eq 1 -and (Get-Txt "$($pre[0].FullName)\slot1.sav") -eq 'CURRENT') 'restore: a verified backup of the CURRENT save was made first'
Check (Log-Has 'Restore finished and verified') 'restore: confirmed in the console'
Check (-not $script:Busy) 'restore: session ended'
$orig = ${function:Test-GameRunning}; ${function:Test-GameRunning} = { param($f) $true }
$script:HeadlessLog.Clear(); Put "$cur\slot1.sav" 'KEEP'
[void](Start-RestoreSession $g $bi $r.Target); Pump
Check (((Get-Txt "$cur\slot1.sav") -eq 'KEEP') -and (Log-Has 'is running')) 'restore refused while the game is running; nothing changed'
${function:Test-GameRunning} = $orig
$be = $list | Where-Object { $_.Path -eq $b3 }
$script:HeadlessLog.Clear(); [void](Start-RestoreSession $g $be $r.Target); Pump
Check ((Log-Has 'backup is empty') -and ((Get-Txt "$cur\slot1.sav") -eq 'KEEP')) 'empty backup: clear message, current save untouched'
$bd = $list | Where-Object { $_.Path -eq $b2 }
$script:HeadlessLog.Clear(); [void](Start-RestoreSession $g $bd $r.Target); Pump
Check (((Get-Txt "$cur\other\file.dat") -eq 'DIFFERENT') -and ((Get-Txt "$cur\slot2.sav") -eq 'OLD2')) 'different layout: restored beside the current files, nothing deleted'
$gd2 = New-RelGame 'Rel Copy'
$locl = Expand-Save '%APPDATA%\RelCopy'
Set-Locs 'Rel Copy' @((New-Loc 'Saves' 'Game Saves\Rel Copy' '%APPDATA%\RelCopy' 'CopySync'))
Put "$locl\a.sav" 'LOCALNOW'
$c1 = Bk 'Rel Copy' '20250105-090000' 'local-Saves' @{ 'a.sav' = 'LOCALOLD' }
$gc = Lib 'Rel Copy'; $cb = @(Get-BackupList 'Rel Copy')[0]; $cb.Files = 1; $cb.Done = $true
$rc = Resolve-RestoreTarget $gc $cb
Check ($rc.Target.Where -eq 'local' -and (Same-Path $rc.Target.Path $locl)) 'copy-sync game: restore target is the local folder'
$script:HeadlessLog.Clear(); [void](Start-RestoreSession $gc $cb $rc.Target); Pump
Check ((Get-Txt "$locl\a.sav") -eq 'LOCALOLD') 'copy-sync restore wrote the local folder'
Check (@(Get-ChildItem "$BK\Rel Copy" -Directory | Where-Object { $_.Name -match 'pre-restore$' }).Count -eq 1) 'copy-sync restore backed up the local save first'

Write-Host "`n=== P2 backup cleanup ===" -ForegroundColor Cyan
$now = [datetime]'2026-06-30 12:00:00'
function Mk-Many([string]$game, [int]$n, [datetime]$newest, [int]$stepDays) {
    for ($i = 0; $i -lt $n; $i++) { $t = $newest.AddDays(-$i * $stepDays); [void](Bk $game ($t.ToString('yyyyMMdd-HHmmss')) 'local-Saves' @{ 'f.sav' = "v$i" }) }
}
Set-Setting 'KeepBackups' 10; Set-Setting 'KeepDays' 14
Mk-Many 'Clean Old' 13 ([datetime]'2026-03-01 10:00:00') 3
Mk-Many 'Clean Few' 6 ([datetime]'2026-01-01 10:00:00') 5
Mk-Many 'Clean Young' 12 $now.AddHours(-1) 1
Mk-Many 'Clean Mixed' 12 $now.AddDays(-2) 3
Put (Join-Path $BK 'Clean Old\readme.txt') 'not a backup'
[void][IO.Directory]::CreateDirectory((Join-Path $BK 'Clean Old\my-own-folder'))
$plan = @(Get-CleanupPlan $now)
$by = @{}; foreach ($p in $plan) { $by[$p.Game] = 1 + [int]$by[$p.Game] }
Check ($by['Clean Old'] -eq 3) "13 old backups: the 3 oldest are planned (got $($by['Clean Old']))"
Check (-not $by.ContainsKey('Clean Few')) 'fewer than 10 backups: nothing planned'
Check (-not $by.ContainsKey('Clean Young')) 'backups younger than 14 days are never planned'
Check ($by['Clean Mixed'] -eq 2) "mixed ages: only the old ones beyond 10 are planned (got $($by['Clean Mixed']))"
Check (@($plan | Where-Object { $_.Leaf -notmatch $script:BackupPat }).Count -eq 0) 'odd names (readme.txt, my-own-folder) are never planned'
Set-Setting 'KeepBackups' 1; Set-Setting 'KeepDays' 1
$pl1 = @(Get-CleanupPlan $now | Where-Object { $_.Game -eq 'Clean Few' })
Check ($pl1.Count -eq 5) 'keep 1: the newest backup of a game is always kept (5 of 6 planned)'
Set-Setting 'KeepBackups' 10; Set-Setting 'KeepDays' 14
Check ($null -ne (Test-BackupDeletable (Join-Path $script:SsdRoot 'Games'))) 'refuses a folder outside Game Saves\_Backups'
Check ($null -ne (Test-BackupDeletable (Join-Path $BK 'Clean Old\my-own-folder'))) 'refuses a folder that is not a timestamped backup'
Check ($null -ne (Test-BackupDeletable "$BK\Clean Old\..\Clean Old\20260301-100000-local-Saves")) 'refuses paths containing ..'
Check ($null -ne (Test-BackupDeletable $BK)) 'refuses the backup root itself'
$deep = Join-Path $BK 'Clean Old\20260301-100000-local-Saves\20260101-000000-local-Saves'; [void][IO.Directory]::CreateDirectory($deep)
Check ($null -ne (Test-BackupDeletable $deep)) 'refuses a nested folder (only whole timestamped folders directly in the game folder)'
Remove-Item $deep -Force
$ro = Bk 'Clean Ro' '20240101-000000' 'local-Saves' @{ 'r.sav' = 'x' }; (Get-Item "$ro\r.sav").IsReadOnly = $true
$rr = Remove-OneBackup $ro
Check ($rr.Ok -and -not (Test-Path $ro)) 'read-only files do not block removal'
$busyBk = Bk 'Clean Ro' '20240102-000000' 'local-Saves' @{ 'u.sav' = 'x' }
$fs = [IO.File]::Open("$busyBk\u.sav", 'Open', 'Read', 'None')
$res = Remove-OneBackup $busyBk
$fs.Close()
Check ((-not $res.Ok) -and (Test-Path $busyBk)) 'a backup folder in use is skipped, not forced'
$lk = Bk 'Clean Ro' '20240103-000000' 'local-Saves' @{ 'k.sav' = 'x' }
$tgt = Join-Path $script:SsdRoot 'Games\Rel Restore'
cmd.exe /c "mklink /J `"$lk\link`" `"$tgt`"" | Out-Null
$rl = Remove-OneBackup $lk
Check ((-not $rl.Ok) -and (Test-Path "$tgt\Rel Restore.exe")) 'a backup containing a link is refused and the link target is untouched'
cmd.exe /c "rmdir `"$lk\link`"" | Out-Null
$games0 = @(Get-ChildItem (Join-Path $script:SsdRoot 'Games') -Directory).Count
$savesBefore = @(Get-ChildItem $cur -Recurse -File).Count
$plan = @(Get-CleanupPlan $now)
$script:HeadlessLog.Clear()
[void](Start-CleanupSession $plan); Pump
$remain = @(Get-ChildItem "$BK\Clean Old" -Directory | Where-Object { $_.Name -match $script:BackupPat })
Check ($remain.Count -eq 10) "cleanup removed exactly the planned folders (Clean Old now has $($remain.Count))"
Check ((Test-Path "$BK\Clean Old\my-own-folder") -and (Test-Path "$BK\Clean Old\readme.txt")) 'unrelated folders and files in _Backups were left alone'
Check ((@(Get-ChildItem $cur -Recurse -File).Count -eq $savesBefore) -and (@(Get-ChildItem (Join-Path $script:SsdRoot 'Games') -Directory).Count -eq $games0)) 'saves and game folders untouched'
Check (Log-Has 'Removed old backup') 'removal is logged in the console'

Write-Host "`n=== P3 safe eject ===" -ForegroundColor Cyan
Check ((Get-SafeState).Safe) 'idle: SAFE TO UNPLUG'
$script:Busy = $true; Check ((-not (Test-CanExit)) -and (-not (Get-SafeState).Safe)) 'busy: closing is blocked and the footer says do not unplug'; $script:Busy = $false
Check (Test-CanExit) 'idle: exit is allowed'
$script:SsdProbe = { $false }
Check (-not (Test-SsdPresent)) 'probe: SSD reported missing'
Start-Session (Lib 'Rel Restore') $false
Check (-not $script:Busy) 'PLAY with the SSD missing does not start anything'
$script:SsdProbe = $null; Check-Ssd
$gl = Lib 'Rel Restore'
$script:HeadlessLog.Clear()
[void](Start-CustomSession $gl @((S-Do 'say' 'Act-Say' @{ Msg = 'step one' }), (S-Do 'say' 'Act-Say' @{ Msg = 'step two' }), (S-Do 'finish' 'Act-Finish' @{})) 'test')
$script:SsdProbe = { $false }; Check-Ssd
Check ($script:SsdLost -and (Log-Has 'SSD is no longer available')) 'SSD loss detected with a clear error'
Check ((Get-SafeState).Text -match 'REMOVED') 'footer text tells the SSD was removed'
Check (Test-CanExit) 'exit is allowed when the SSD is gone (nothing left to protect)'
Pump 5
Check (-not $script:Busy) 'the interrupted job was stopped, nothing left running'
$script:SsdProbe = $null; Check-Ssd
Check ((-not $script:SsdLost) -and (Log-Has 'available again')) 'SSD back: state recovers'
$script:Busy = $false; $script:Sess = $null

Write-Host "`n=== P4 history ===" -ForegroundColor Cyan
$hp = Get-HistoryPath
$es = @(Get-HistoryEntries 50)
Check ($es.Count -ge 3) "restore / cleanup sessions were written to the history ($($es.Count))"
Check (@($es | Where-Object { $_.Kind -eq 'restore' -and $_.Game -eq 'Rel Restore' }).Count -ge 1) 'history has the restore with game and kind'
$r0 = @($es | Where-Object { $_.Kind -eq 'restore' -and @($_.Backups).Count -ge 1 })[0]
Check ($null -ne $r0 -and [bool]$r0.PC -and @($r0.Synced).Count -ge 1) 'history lists the backup made and what was synced'
Check ((Get-Content $hp -Raw) -notmatch '(?i)password|token|secret') 'no sensitive words in the history'
$kept = ${function:Get-HistoryPath}; ${function:Get-HistoryPath} = { 'Z:\no\such\drive\h.jsonl' }
$err = $null; try { Write-History @{ Hist = (New-Hist 'X' 'play'); Name = 'X'; Entry = $null } 'ok' } catch { $err = $_ }
Check ($null -eq $err) 'a history write failure never throws (never blocks a launch)'
${function:Get-HistoryPath} = $kept
$script:HistoryMaxBytes = 200
Write-History @{ Hist = (New-Hist 'Rot' 'play'); Name = 'Rot'; Entry = $null } 'ok'; Write-History @{ Hist = (New-Hist 'Rot' 'play'); Name = 'Rot'; Entry = $null } 'ok'
Check (@(Get-ChildItem (Split-Path $hp) -Filter 'history-*.jsonl').Count -ge 1) 'a large history is rotated (renamed, not deleted)'
$script:HistoryMaxBytes = 1MB
$row = Format-HistoryRow ([pscustomobject]@{ Time = '2026-01-02T03:04:05'; Game = 'G'; Kind = 'play'; Seconds = 3700; Warnings = @('w'); Errors = @() })
Check (($row -match '1h 1m') -and ($row -match 'warning')) 'history row shows play time and warnings'

Write-Host "`n=== P5/P6/P8 play time, favourites, sort, hide, search ===" -ForegroundColor Cyan
$script:ShowRecentSection = $true
Add-PlayTime 'Rel Restore' 125; Add-PlayTime 'Rel Restore' 60
Check ([int](Get-GameField 'Rel Restore' 'PlaySeconds' 0) -eq 185) 'play time accumulates in PortableGameHub.json'
Mark-Played 'Rel Restore' ([datetime]::Now.AddMinutes(-5)); Mark-Played 'Rel Copy' ([datetime]::Now.AddMinutes(-1))
[void](Set-GameField 'Rel Copy' 'Fav' $true)
$script:AllGames = @(Get-GameLibrary)
Set-Setting 'Sort' 'AZ'
$dl = @(Get-DisplayList)
Check ($dl[0].IsHeader -and $dl[0].Name -match 'RECENT') 'a "Recently played" section is at the top'
Check (@($dl | Where-Object { $_.Section -eq 'Recent' }).Count -le 3) 'recent section is short (max 3)'
$script:ShowRecentSection = $false; $flat = @(Get-DisplayList); Check (@($flat | Where-Object { $_.IsHeader -or $_.Section -eq 'Recent' }).Count -eq 0) 'grid mode: the list is flat (no headers, no duplicate recent tiles)'
Set-Setting 'Sort' 'Fav'; $dl = @(Get-DisplayList | Where-Object { -not $_.IsHeader -and $_.Section -ne 'Recent' })
Check ($dl[0].Name -eq 'Rel Copy') 'favourites-first puts the favourite on top'
Set-Setting 'Sort' 'Recent'; $dl = @(Get-DisplayList | Where-Object { -not $_.IsHeader -and $_.Section -ne 'Recent' })
Check ($dl[0].Name -eq 'Rel Copy') 'recently-played sort puts the newest first'
Set-Setting 'Sort' 'AZ'
[void](Set-GameField 'Rel Copy' 'Hidden' $true); $script:AllGames = @(Get-GameLibrary)
Check (@(Get-DisplayList | Where-Object { $_.Name -eq 'Rel Copy' }).Count -eq 0) 'hidden game is not listed'
$script:ShowHidden = $true; Check (@(Get-DisplayList | Where-Object { $_.Name -eq 'Rel Copy' }).Count -ge 1) 'SHOW HIDDEN lists it again'
$script:ShowHidden = $false; [void](Set-GameField 'Rel Copy' 'Hidden' $false)
$script:AllGames = @(Get-GameLibrary)
$script:ListFilter = 'restore'; $dl = @(Get-DisplayList | Where-Object { -not $_.IsHeader })
Check (($dl.Count -ge 1) -and (@($dl | Where-Object { $_.Name -notmatch 'Restore' }).Count -eq 0)) 'search filters the list'
$script:ListFilter = ''
$cfgTxt = [IO.File]::ReadAllText($script:ConfigPath)
Check ((($cfgTxt | ConvertFrom-Json).Games.'Rel Restore'.PlaySeconds) -eq 185) 'config file is valid JSON with the stored play time'
[IO.File]::WriteAllText("$($script:ConfigPath).tmp", '{ broken')
Load-Config
Check ([int](Get-GameField 'Rel Restore' 'PlaySeconds' 0) -eq 185) 'a half-written .tmp file does not corrupt the config'
Remove-Item "$($script:ConfigPath).tmp" -ErrorAction SilentlyContinue
$big = 1..150 | ForEach-Object { New-GameItem "Game $('{0:D3}' -f $_)" "C:\x\$_" $null 'x' @() (Get-ModeChip 'Configured') (Get-SaveChip 'none') }
$script:AllGames = @($big)
$sw = [Diagnostics.Stopwatch]::StartNew(); 1..20 | ForEach-Object { $null = Get-DisplayList }; $sw.Stop()
Check ($sw.ElapsedMilliseconds -lt 3000) "150 games: 20 list rebuilds in $($sw.ElapsedMilliseconds) ms"
$script:AllGames = @(Get-GameLibrary)

Write-Host "`n=== P9 launch options ===" -ForegroundColor Cyan
$plan = New-LaunchPlan 'C:\x\game.exe' '-windowed -w 1280' '' $false
Check (($plan.Args -eq '-windowed -w 1280') -and ($plan.WorkDir -eq 'C:\x') -and (-not $plan.Admin)) 'default plan: args kept, working dir = game folder'
$plan = New-LaunchPlan 'C:\x\game.exe' '' "$env:PGH_TEST_ROOT\SSD" $true
Check (($plan.WorkDir -eq "$env:PGH_TEST_ROOT\SSD") -and $plan.Admin) 'working dir override and admin flag'
$plan = New-LaunchPlan 'C:\x\game.exe' '' 'C:\no\such\folder' $false
Check ($plan.WorkDirMissing -and ($plan.WorkDir -eq 'C:\x')) 'missing start-in folder falls back to the game folder'
Check ((Format-LaunchLine (New-LaunchPlan 'C:\x\g.exe' '-a' '' $true)) -match 'administrator') 'command line text mentions administrator when set'
$gd3 = New-RelGame 'Rel Launch'
$out = Join-Path $script:SsdRoot 'Launch-Out'; if (Test-Path $out) { Remove-Item $out -Recurse -Force }
Put "$gd3\Rel Launch.pgh-test.txt" "logargs $out\run.txt`nsleep 800`nexit 3"
Set-Locs 'Rel Launch' @()
[void][IO.Directory]::CreateDirectory("$gd3\work")
[void](Set-GameField 'Rel Launch' 'NoSaves' $true)
[void](Set-GameField 'Rel Launch' 'Launch' ([ordered]@{ Args = '-foo "bar baz"'; WorkDir = 'Games\Rel Launch\work'; Admin = $false }))
$script:HeadlessLog.Clear(); $gl = Lib 'Rel Launch'
Start-Session $gl $false; Pump 60
$ra = Get-Txt "$out\run.txt"
Check (($ra -match 'foo') -and ($ra -match 'bar baz')) "arguments reached the game ($ra)"
Check ($ra -match [regex]::Escape('Rel Launch\work')) 'working directory override was used'
Check (Log-Has 'Game exit code: 3') 'the session still monitored the process to its exit (code 3)'
Check (-not $script:Busy) 'session finished'
Check ([int](Get-GameField 'Rel Launch' 'PlaySeconds' 0) -ge 1) 'play time was recorded for the game'
$hl = @(Get-HistoryEntries 5)[0]; Check (($hl.Game -eq 'Rel Launch') -and ($hl.ExitCode -eq 3)) 'history records the exit code'

Write-Host "`n=== P10 helper programs ===" -ForegroundColor Cyan
$hd = $gd3
Copy-Item $Dummy "$hd\pre.exe" -Force; Copy-Item $Dummy "$hd\post.exe" -Force; Copy-Item $Dummy "$hd\bad.exe" -Force
Put "$hd\pre.pgh-test.txt" "append $out\order.txt|pre"; Put "$hd\post.pgh-test.txt" "append $out\order.txt|post"
Put "$hd\bad.pgh-test.txt" "append $out\order.txt|bad`nexit 9"
Put "$hd\Rel Launch.pgh-test.txt" "append $out\order.txt|game"
[void](Set-GameField 'Rel Launch' 'Launch' ([ordered]@{ Args = ''; WorkDir = ''; Admin = $false }))
[void](Set-GameField 'Rel Launch' 'Pre' @((New-Helper "$hd\pre.exe" '')))
[void](Set-GameField 'Rel Launch' 'Post' @((New-Helper "$hd\post.exe" '')))
$script:HeadlessLog.Clear(); Start-Session (Lib 'Rel Launch') $false; Pump 90
$ord = ((Get-Txt "$out\order.txt") -replace "`r`n", ',')
Check ($ord -eq 'pre,game,post') "helpers run in order: pre, game, post ($ord)"
Remove-Item "$out\order.txt" -Force
[void](Set-GameField 'Rel Launch' 'Pre' @((New-Helper "$hd\bad.exe" '')))
$script:HeadlessLog.Clear(); Start-Session (Lib 'Rel Launch') $false; Pump 90
Check (((Get-Txt "$out\order.txt") -match 'game') -and (Log-Has 'not required')) 'optional helper failure is a warning; the game still launches'
Remove-Item "$out\order.txt" -Force
$h = New-Helper "$hd\bad.exe" ''; $h.Required = $true; [void](Set-GameField 'Rel Launch' 'Pre' @($h))
$script:HeadlessLog.Clear(); Start-Session (Lib 'Rel Launch') $false; Pump 90
Check (((Get-Txt "$out\order.txt") -notmatch 'game') -and (Log-Has 'required')) 'required helper failure stops the launch'
[void](Set-GameField 'Rel Launch' 'Pre' @()); [void](Set-GameField 'Rel Launch' 'Post' @())
Remove-Item "$out\order.txt" -Force -ErrorAction SilentlyContinue
$script:HeadlessLog.Clear(); Start-Session (Lib 'Rel Launch') $false; Pump 60
Check ((Get-Txt "$out\order.txt") -eq 'game') 'nothing runs that is not configured'
Remove-Item "$out\order.txt" -Force -ErrorAction SilentlyContinue
$mh = New-Helper 'C:\nope\missing.exe' ''; [void](Set-GameField 'Rel Launch' 'Pre' @($mh))
$script:HeadlessLog.Clear(); Start-Session (Lib 'Rel Launch') $false; Pump 60
Check ((Log-Has 'program not found') -and ((Get-Txt "$out\order.txt") -match 'game')) 'a missing optional helper is skipped with a warning'
[void](Set-GameField 'Rel Launch' 'Pre' @())

Write-Host "`n=== P11 per-PC settings ===" -ForegroundColor Cyan
$gd4 = New-RelGame 'Rel PerPc'
Set-Locs 'Rel PerPc' @((New-Loc 'Settings' 'Game Saves\Rel PerPc' '%APPDATA%\RelPerPc' 'Junction'))
$shared = Join-Path $GS 'Rel PerPc'; Put "$shared\opts.ini" 'SHARED'; Put "$shared\sub\x.cfg" 'X'
$pl = (Get-GameCfg 'Rel PerPc' $false).Locations[0]
$gp = Lib 'Rel PerPc'
$script:HeadlessLog.Clear()
[void](Start-CustomSession $gp @((S-Do 'pcplan' 'Act-PerPcPlan' @{ Loc = $pl; Mode = 'On'; Chosen = $null }), (S-Do 'finish' 'Act-Finish' @{})) 'perpc'); Pump
$mine = "$shared\_PC-$($env:COMPUTERNAME)"
Check ($pl.PerPC -eq $true) 'ON: the per-PC flag is saved in the config'
Check (((Get-Txt "$mine\opts.ini") -eq 'SHARED') -and ((Get-Txt "$mine\sub\x.cfg") -eq 'X')) "ON: shared settings copied into this PC's folder"
Check (@(Get-ChildItem $mine -Recurse -Directory | Where-Object { $_.Name -like '_PC-*' }).Count -eq 0) 'ON: the copy did not recurse into the per-PC folders'
Check ((Get-Txt "$shared\opts.ini") -eq 'SHARED') 'ON: the shared folder is unchanged'
Check (@(Get-ChildItem "$BK\Rel PerPc" -Directory | Where-Object { $_.Name -match 'settings-before-perpc' }).Count -eq 1) 'ON: a verified backup of the shared settings was made first'
Check ((Portable-Abs $pl) -eq $mine) 'the save logic now resolves this PC to its own folder'
Put "$mine\opts.ini" 'THISPC'; Put "$shared\_PC-OTHERPC\opts.ini" 'OTHER'
$script:HeadlessLog.Clear()
[void](Start-CustomSession $gp @((S-Do 'pcplan' 'Act-PerPcPlan' @{ Loc = $pl; Mode = 'Off'; Chosen = "$shared\_PC-OTHERPC" }), (S-Do 'finish' 'Act-Finish' @{})) 'perpc'); Pump
Check ($pl.PerPC -eq $false) 'OFF: the per-PC flag is cleared'
Check ((Get-Txt "$shared\opts.ini") -eq 'OTHER') "OFF: the chosen PC's settings are now the shared ones"
Check (((Get-Txt "$mine\opts.ini") -eq 'THISPC') -and (Test-Path "$shared\_PC-OTHERPC\opts.ini")) 'OFF: per-PC folders are kept, nothing deleted'
Check (@(Get-ChildItem "$BK\Rel PerPc" -Directory | Where-Object { $_.Name -match 'shared-before-perpc-off' }).Count -eq 1) 'OFF: the old shared settings were backed up'
Check (@(Get-ChildItem "$BK\Rel PerPc" -Directory | Where-Object { $_.Name -match 'settings-_PC-' }).Count -ge 1) "OFF: the other PCs' settings were backed up"

Write-Host "`n=== P12 button names and sounds ===" -ForegroundColor Cyan
Set-Setting 'Glyphs' 'Xbox'; $x = Expand-Glyphs 'Press {A} or {B}, {LB}/{RB}, {Y}'
Set-Setting 'Glyphs' 'PlayStation'; $p = Expand-Glyphs 'Press {A} or {B}, {LB}/{RB}, {Y}'
Set-Setting 'Glyphs' 'Auto'; $script:PadKind = 'PlayStation'; $a = Expand-Glyphs '{A}'; $script:PadKind = 'Xbox'; $a2 = Expand-Glyphs '{A}'
Check (($x -ne $p) -and ($p -match 'CROSS|Cross')) "Xbox and PlayStation wording differ ($x | $p)"
Check ($a -ne $a2) 'Auto follows the detected pad kind'
$wav = New-ToneWav 600 60 0.2
Check ($wav -and $wav.Length -gt 100) 'generated sound has data (no files used)'
Check (@(Get-ChildItem $script:HubDir -Recurse -Include *.wav, *.mp3 -ErrorAction SilentlyContinue).Count -eq 0) 'no sound files are shipped or written'

Write-Host "`n=== P13 scale math ===" -ForegroundColor Cyan
Check ((Get-UiScale 1920 1080) -eq 1.0) '1920x1080 = 100%'
Check ([Math]::Abs((Get-UiScale 3840 2160) - 2.0) -lt 0.001) '4K = 200%'
Check (((Get-UiScale 1280 720) -lt 0.7) -and ((Get-UiScale 1280 720) -gt 0.6)) '1280x720 scales down'
Check ((Get-UiScale 800 600) -ge 0.45) 'tiny windows are clamped'
Check ((Get-UiScale 0 0) -eq 1.0) 'unmeasured window = 100%'

Write-Host "`n=== Release 1.1 grid navigation and DirectInput map ===" -ForegroundColor Cyan
# n=10 tiles, 4 columns:  row0 0-3, row1 4-7, row2 8-9
Check ((Get-GridTarget 3 10 4 'Right') -eq 4) 'Right at the end of a row wraps to the next row'
Check ((Get-GridTarget 4 10 4 'Left') -eq 3) 'Left at the start of a row wraps to the previous row'
Check ((Get-GridTarget 0 10 4 'Left') -eq 0 -and (Get-GridTarget 9 10 4 'Right') -eq 9) 'Left on first / Right on last stay'
Check ((Get-GridTarget 2 10 4 'Up') -eq 2 -and (Get-GridTarget 6 10 4 'Up') -eq 2) 'Up: one row, stays on the first row'
Check ((Get-GridTarget 1 10 4 'Down') -eq 5 -and (Get-GridTarget 5 10 4 'Down') -eq 9) 'Down: one row; a short last row is reached via its last tile'
Check ((Get-GridTarget 9 10 4 'Down') -eq 9 -and (Get-GridTarget 8 10 4 'Down') -eq 8) 'Down on the last row stays'
Check ((Get-GridTarget 0 1 4 'Down') -eq 0 -and (Get-GridTarget 0 0 4 'Down') -eq -1) 'one tile / empty list are safe'
function Pad-Of($pov, $btn) { $s = Convert-WinMMState $pov $btn; return (@($s.Keys | Where-Object { $s[$_] }) -join ',') }
Check ((Pad-Of 65535 2) -eq 'A') 'DirectInput: Cross (button 1) = A (launch)'
Check ((Pad-Of 65535 1) -eq 'A') 'DirectInput: Square (button 0) = A as well'
Check ((Pad-Of 65535 4) -eq 'B') 'DirectInput: Circle (button 2) = B'
Check ((Pad-Of 65535 8) -eq 'Y') 'DirectInput: Triangle (button 3) = Y (options)'
Check ((Pad-Of 65535 16) -eq 'LB' -and (Pad-Of 65535 32) -eq 'RB') 'DirectInput: L1 / R1 = LB / RB'
Check ((Pad-Of 0 0) -eq 'Up' -and (Pad-Of 18000 0) -eq 'Down' -and (Pad-Of 27000 0) -eq 'Left' -and (Pad-Of 9000 0) -eq 'Right') 'DirectInput hat = D-pad'
$old = $script:DInputMap['Y']; $script:DInputMap['Y'] = 1024
Check ((Pad-Of 65535 1024) -eq 'Y' -and (Pad-Of 65535 8) -eq '') 'changing ONE table entry ($script:DInputMap) remaps a button'
$script:DInputMap['Y'] = $old
$xs = Convert-XInputState 0x1000 0 0; Check ($xs.A -and -not $xs.B) 'XInput A 0x1000'
$xs = Convert-XInputState 0x2000 0 0; Check ($xs.B -and -not $xs.A) 'XInput B 0x2000'
$xs = Convert-XInputState 0x8000 0 0; Check ($xs.Y -and -not $xs.A) 'XInput Y 0x8000'
Write-Host "`n=== focus gate: pad only works while the hub is active ===" -ForegroundColor Cyan
$script:FakeRaw = New-PadState
function Get-PadRawState { $s = New-PadState; foreach ($k in @($script:FakeRaw.Keys)) { $s[$k] = [bool]$script:FakeRaw[$k] }; return $s }
$script:FocusProbe = { $false }; $script:FakeRaw['A'] = $true; $script:FakeRaw['Down'] = $true
$s1 = Get-PadState
Check ((-not $s1.A) -and (-not $s1.Down)) 'hub in the background: held buttons and directions are ignored'
$script:FakeRaw['A'] = $false; $script:FakeRaw['Down'] = $false; $script:FakeRaw['B'] = $true
Check (-not (Get-PadState).B) 'hub in the background: a new press is ignored too'
$script:FakeRaw['B'] = $false
$script:FakeRaw['A'] = $true                  # the player is still holding A (e.g. the button that quit the game)
$script:FocusProbe = { $true }
Check (-not (Get-PadState).A) 'focus returns while A is held: A is ignored'
Start-Sleep -Milliseconds 700
Check (-not (Get-PadState).A) 'still held after 700 ms: still ignored'
$script:FakeRaw['A'] = $false
Check (-not (Get-PadState).A) 'released: nothing happens yet'
Start-Sleep -Milliseconds 300
$script:FakeRaw['A'] = $true
Check (-not (Get-PadState).A) 'a press 0.3 s after release is still inside the half-second delay'
$script:FakeRaw['A'] = $false; Start-Sleep -Milliseconds 700; [void](Get-PadState)
$script:FakeRaw['A'] = $true
Check ((Get-PadState).A) 'after release plus the delay, input works again'
$script:FocusProbe = { $false }; Check (-not (Get-PadState).A) 'losing focus again blocks input immediately'
$script:FocusProbe = $null; ${function:Get-PadRawState} = $null
Write-Host "`nRELEASE RESULT: $global:Pass passed, $global:Fail failed" -ForegroundColor $(if ($global:Fail) { 'Red' } else { 'Green' })
exit $global:Fail
