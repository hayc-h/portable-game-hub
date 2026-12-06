# FakePC1 = the main PC: has a stale Ember Blade junction, a correct Inkwell junction, a wrong Outer Zone junction,
# a real Schoolyard folder identical to the SSD, an older local Cave Crawlers II save, and an unknown new game.

Write-Host "`n=== unit checks ===" -ForegroundColor Cyan
Check (-not (Get-PathState (Join-Path $U 'does\not\exist')).Exists) "Get-PathState: a missing path is NOT reported as an existing link"
Check (-not (Get-PathState (Join-Path $U 'Documents\No [Such] Folder')).Exists) "Get-PathState: a missing path with [ ] in its name does not exist (regression: Get-Item returns null silently)"
Check ((Expand-Save '%APPDATA%\Ember Blade') -eq (Join-Path $U 'AppData\Roaming\Ember Blade')) "test profile maps %APPDATA% under the fake PC"
Check ((Expand-Save '%PUBLIC%\Documents\x') -eq (Join-Path $U 'Public\Documents\x')) "test profile maps %PUBLIC%"
Check ((Expand-Save '%USERPROFILE%\Documents\Schoolyard Scholarship Edition') -eq (Join-Path $U 'Documents\Schoolyard Scholarship Edition')) "test profile maps %USERPROFILE%"
Check (-not (Test-SafeLocal 'C:\Users\Someone\AppData\Roaming\X' (Join-Path $GS 'X'))) "test mode refuses a local path outside the test profile"
Check (-not (Test-SafeLocal (Join-Path $U 'AppData\Roaming') (Join-Path $GS 'X'))) "refuses a whole Windows folder as a save path"
Check (-not (Test-SafeLocal (Join-Path $GS 'Y') (Join-Path $GS 'X'))) "refuses a local path on the SSD"
Check (-not (Test-SafeLocal '%FOO%\bar\bazzzzz' (Join-Path $GS 'X'))) "refuses an unexpanded variable"
Check ((Resolve-Stored 'Z:\Games\Inkwell\Inkwell.exe') -eq (Join-Path $script:SsdRoot 'Games\Inkwell\Inkwell.exe')) "old Z:\ exe path (unmounted letter) is rebased to the current SSD root"
Check ((To-Token (Join-Path $U 'AppData\LocalLow\Studio\G')) -eq '%LOCALLOW%\Studio\G') "To-Token prefers %LOCALLOW% over %LOCALAPPDATA%"

Write-Host "`n=== startup / migration ===" -ForegroundColor Cyan
$cfgRaw = Get-Content -LiteralPath $script:ConfigPath -Raw
$cfgJ = $cfgRaw | ConvertFrom-Json
Check ($cfgJ.Version -eq 2) "PortableGameHub.json upgraded to Version 2"
Check ($cfgJ.Games.'Harbor City IV'.Exe -eq 'Games\Harbor City IV\Harbor City IV\HarborCity\HarborCity.exe') "existing EXE choice for Harbor City kept"
Check ($cfgJ.Games.'Outer Zone - Rogue'.Exe -eq 'Games\Outer Zone - Rogue\OuterZoneApp.exe') "existing EXE choice for Outer Zone kept"
Check ($cfgJ.MigratedV3 -eq $true) "Update 3 rules migrated once"
Check (@($cfgJ.Games.'Inkwell'.Locations).Count -eq 1 -and $cfgJ.Games.'Inkwell'.Locations[0].Source -eq 'v3-rules') "Inkwell migrated as an unconfirmed v3 location"
Check ($cfgRaw -notmatch '"value"\s*:' ) "JSON arrays are written as plain arrays"
Check ($cfgRaw -match '"Locations":\s*\[') "Locations written as a JSON array"
Check (@($cfgJ.Games.'Schoolyard - Scholarship Edition'.Locations).Count -eq 1 -and $cfgJ.Games.'Schoolyard - Scholarship Edition'.Locations[0].Local -eq '%USERPROFILE%\Documents\Schoolyard Scholarship Edition') "Schoolyard uses the path from the tested Launch-Schoolyard.ps1 (one location, not duplicated)"
Check ($cfgJ.Games.'Brawlforce'.InGame -eq 'Games\Brawlforce\Saves') "Brawlforce 'inside game folder' migrated"
Check ([string]$cfgJ.Games.'Arena Clash - Fighting Souls'.Note -match 'ArenaStudio') "Arena Clash note kept"
Check (Test-Path -LiteralPath ($script:ConfigPath + '.bak')) "PortableGameHub.json.bak written before changing the config"
$lib = @(Get-GameLibrary)
$md = $lib | Where-Object Name -eq 'Cave Crawlers II'
Check ($md.Exe -like '*\Cave Crawlers II\Cave Crawlers II\Crawlers.exe') "Cave Crawlers II uses Crawlers.exe even though the folder has two EXEs"
Check (-not ($lib.Name -contains 'Some Other App')) "library built ($($lib.Count) games)"
# reload: migration and seeding must not repeat
$before = (Get-Content -LiteralPath $script:ConfigPath -Raw)
$script:CfgChanged = $false; $script:Cfg = Load-Config
Check (-not $script:CfgChanged) "second load: no re-migration or re-seeding"

# ---------------- Ember Blade: stale junction -> re-pointed
Plan-Game 'Ember Blade Falls Twice GOTY Edition\emberblade.exe' "sleep 800`r`nappend $RA\Ember Blade\10000000000000001\slot0.dat|played-on-PC1"
Run 'Ember Blade Falls Twice GOTY Edition'
Check (Log-Has 'does not exist on this PC') "stale junction detected"
Check (Is-LinkTo "$RA\Ember Blade" "$GS\Ember Blade") "Ember Blade junction now points at the SSD save"
Check ((Read-T "$GS\Ember Blade\10000000000000001\slot0.dat") -match 'EMBER PORTABLE SAVE' -and (Read-T "$GS\Ember Blade\10000000000000001\slot0.dat") -match 'played-on-PC1') "game wrote through the junction to the SSD; original data kept"
Check (Log-Has "Found expected save file 'slot0.dat'") "slot0.dat found"
Check (Log-Has 'Junction intact') "post-game junction check ran"
Check (Log-Has 'Ready\.') "returned to Ready"

# ---------------- Inkwell: correct junction, v3 rule -> no prompt
Run 'Inkwell'
Check ($script:Prompts.Count -eq 0) "no confirmation needed when the junction already points at the SSD"
Check (Log-Has 'Junction verified') "Inkwell junction verified"
Check (((Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json).Games.Inkwell.Locations[0].Verified) -eq $true) "Inkwell location now marked confirmed"

# ---------------- Outer Zone: junction to a DIFFERENT folder -> must stop
Run 'Outer Zone - Rogue' @($true)
Check (Log-Has 'NOT the portable folder') "wrong junction detected and refused"
Check (Log-Has 'The game was NOT started') "game not started"
Check ((Read-T "$env:PGH_TEST_ROOT\SomewhereElse\Outer Zone\other.sav") -match 'OTHER DATA') "other folder untouched"
Check (Is-LinkTo "$RA\Outer Zone - Rogue" "$env:PGH_TEST_ROOT\SomewhereElse\Outer Zone") "wrong junction left as it was"

# ---------------- Schoolyard: identical local folder -> backup, rename, junction
Plan-Game 'Schoolyard - Scholarship Edition\Schoolyard.exe' "sleep 800`r`nappend $U\Documents\Schoolyard Scholarship Edition\SchoolFile1|played-on-PC1"
Run 'Schoolyard - Scholarship Edition'
$bl = "$U\Documents\Schoolyard Scholarship Edition"
Check (Is-LinkTo $bl "$GS\Schoolyard Scholarship Edition") "Schoolyard junction created"
Check (@(Get-ChildItem "$U\Documents" -Directory -Filter 'Schoolyard Scholarship Edition.pgh-local-*').Count -eq 1) "original local Schoolyard folder kept (renamed)"
Check (@(Get-ChildItem "$GS\_Backups\Schoolyard - Scholarship Edition" -Directory -ErrorAction SilentlyContinue).Count -ge 1) "timestamped backup in Game Saves\_Backups"
Check ((Read-T "$GS\Schoolyard Scholarship Edition\SchoolFile1") -match 'played-on-PC1') "Schoolyard progress on the SSD"

# ---------------- Cave Crawlers II: already running -> refuse
$dex = Join-Path $script:SsdRoot 'Games\Cave Crawlers II\Cave Crawlers II\Crawlers.exe'
Plan-Game 'Cave Crawlers II\Cave Crawlers II\Crawlers.exe' "sleep 6000"
$running = Start-Process $dex -PassThru
Start-Sleep -Milliseconds 400
Run 'Cave Crawlers II'
Check (Log-Has 'already running') "refuses while the game is already running"
Check ((Read-T "$store\SaveGames\slot1.sav") -match 'CC2 LOCAL OLD') "local save untouched"
$running.WaitForExit()

# ---------------- Cave Crawlers II: SaveGames missing on SSD -> abort
Rename-Item "$GS\Cave Crawlers II\SaveGames" 'SaveGames.hidden'
Run 'Cave Crawlers II'
Check (Log-Has 'portable SaveGames folder is missing\. Aborting to protect your saves') "aborts when SaveGames is missing"
Check ((Read-T "$store\SaveGames\slot1.sav") -match 'CC2 LOCAL OLD') "local save untouched"
Rename-Item "$GS\Cave Crawlers II\SaveGames.hidden" 'SaveGames'

# ---------------- Cave Crawlers II: full workflow
Plan-Game 'Cave Crawlers II\Cave Crawlers II\Crawlers.exe' "sleep 1000`r`nappend $store\SaveGames\slot1.sav|played-on-PC1"
Run 'Cave Crawlers II'
$bkDirs = @(Get-ChildItem -LiteralPath (Join-Path (Split-Path -Parent $store) 'Backups') -Directory -ErrorAction SilentlyContinue)
Check ($bkDirs.Count -eq 1 -and $bkDirs[0].Name -match '^1000000000000001_\d{8}_\d{6}$') "local backup in store\...\Backups\1000000000000001_yyyyMMdd_HHmmss (same as the old script)"
Check ((Read-T (Join-Path $bkDirs[0].FullName 'SaveGames\slot1.sav')) -match 'CC2 LOCAL OLD') "backup holds the old local save"
Check ((Read-T "$store\SaveGames\slot1.sav") -match 'CC2 PORTABLE v1') "portable save restored before launch"
Check ((Read-T "$GS\Cave Crawlers II\SaveGames\slot1.sav") -match 'played-on-PC1') "progress copied back to the SSD after exit"
Check ((Read-T "$GS\Cave Crawlers II\SaveGames\local-only.sav") -match 'CC2 LOCAL ONLY') "extra local file also copied back (same as old script's robocopy /E)"
Check (Log-Has 'Your progress has been copied back') "console reports the sync"
Check (@(Get-ChildItem "$GS\_Backups\Cave Crawlers II" -Directory -Filter '*portable-before-sync' -ErrorAction SilentlyContinue).Count -eq 1) "portable save backed up before the sync-back (addition)"
Check ((Get-PathState $store).IsDir -and -not (Get-PathState $store).IsLink) "store folder stays a real folder (copy method, no junction)"

# ---------------- New game: detection finds the AppData folder, user confirms
Plan-Game 'Hollow Test Game\HollowTest.exe' "sleep 800`r`nappend $RA\Hollow Test Game\slot_0.sav|played-on-PC1"
Run 'Hollow Test Game' @($true)
Check (Log-Has 'Candidate folders') "detection found candidate folder"
Check (Is-LinkTo "$RA\Hollow Test Game" "$GS\Hollow Test Game") "junction created to new portable folder"
Check ((Read-T "$GS\Hollow Test Game\slot_0.sav") -match 'HOLLOW LOCAL SAVE' -and (Read-T "$GS\Hollow Test Game\slot_0.sav") -match 'played-on-PC1') "local save copied to SSD, then played through the junction"
Check ((Read-T "$GS\Hollow Test Game\settings.ini") -match 'fullscreen') "settings carried too"
Check (@(Get-ChildItem $RA -Directory -Filter 'Hollow Test Game.pgh-local-*').Count -eq 1) "original kept (renamed)"
Run 'Hollow Test Game'
Check ($script:Prompts.Count -eq 0 -and -not (Log-Has 'Detecting')) "second launch: remembered, no detection, no prompt"

# ---------------- Unknown game: nothing found -> manual dialog -> Skip remembered
Run 'Unknown Game' @(@{ Skip = $true })
Check (Log-Has 'Launching without save setup') "manual dialog offered; skip remembered"
Check (Log-Has 'Game is running') "game launched"
Run 'Unknown Game'
Check ($script:Prompts.Count -eq 0) "second launch: no dialog"

# ---------------- Manual selection with copy + sync
$ctg = Join-Path $U 'AppData\Local\CTG Studio\Profile'
Plan-Game 'Copy Test Game\CopyTest.exe' "sleep 800`r`nappend $ctg\save.dat|played-on-PC1"
Run 'Copy Test Game' @(@{ Path = $ctg; Kind = 'Saves'; PerPC = $false; Copy = $true })
Check ((Read-T "$GS\Copy Test Game\save.dat") -match 'CTG LOCAL' -and (Read-T "$GS\Copy Test Game\save.dat") -match 'played-on-PC1') "manual folder copied to SSD and synced back after play"
Check (-not (Get-PathState $ctg).IsLink) "copy method: no junction"
$e = (Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json).Games.'Copy Test Game'.Locations[0]
Check ($e.Local -eq '%LOCALAPPDATA%\CTG Studio\Profile' -and $e.Portable -eq 'Game Saves\Copy Test Game' -and $e.Method -eq 'CopySync') "remembered as token path + relative SSD path"

# ---------------- Brawlforce: saves inside the game folder -> no scan
Run 'Brawlforce'
Check (Log-Has 'inside the game folder' -and -not (Log-Has 'Detecting')) "Brawlforce launches without detection"

# ---------------- Harbor City on the main PC: no local folder -> junction
Plan-Game 'Harbor City IV\Harbor City IV\HarborCity\HarborCity.exe' "sleep 800"
Run 'Harbor City IV'
Check (Is-LinkTo "$RA\Sample Studio\Harbor City" "$GS\Harbor City") "Harbor City junction created"
Check (Test-Path -LiteralPath "$RA\Sample Studio\Harbor City\savegames\SAVE40001") "Chapter Two save visible through the junction"

# ---------------- SAVE SETUP: add a settings folder to an existing game
$hs = Join-Path $U 'Documents\My Games\Hollow [Test] Game'   # brackets on purpose: wildcard characters in a real path
[void][IO.Directory]::CreateDirectory($hs); Set-Content -LiteralPath "$hs\input.cfg" 'a=jump' -Encoding ASCII
Run 'Hollow Test Game' @('No', @{ Path = $hs; Kind = 'Settings'; PerPC = $true; Copy = $false }) $true
Check (Is-LinkTo $hs "$GS\Hollow Test Game - Settings\_PC-$env:COMPUTERNAME") "per-PC settings folder linked to Game Saves\...\_PC-<computer name>"
Check ((Read-T "$GS\Hollow Test Game - Settings\_PC-$env:COMPUTERNAME\input.cfg") -match 'jump') "settings copied to the per-PC portable folder"
Check (-not (Log-Has 'Starting Hollow')) "SAVE SETUP does not launch the game"

Write-Host "`nlongest single timer step: $($script:LastMaxTick) ms (last run)"




# ---------------- rollback: if linking fails after a folder was renamed aside, the original is put back
$rb = Join-Path $U 'AppData\Roaming\Rollback Test'
[void][IO.Directory]::CreateDirectory($rb); Set-Content -LiteralPath "$rb\keep.sav" 'precious' -Encoding ASCII
$fake = @{ LastAside = $null }
$null = Act-Aside $fake @{ Path = $rb }
Check (-not (Test-Path -LiteralPath $rb) -and $fake.LastAside) "Act-Aside renamed the folder and remembered it"
Undo-Aside $fake
Check ((Read-T "$rb\keep.sav") -match 'precious') "Undo-Aside put the original folder and its file back"
Check (@(Get-ChildItem -LiteralPath (Split-Path -Parent $rb) -Directory -Filter 'Rollback Test.pgh-local-*').Count -eq 0) "no leftover renamed folder after rollback"

# ---------------- sanity: nothing was written outside the test data folder (checked by the runner script after both PCs)


# ---------------- new game whose junction into Game Saves already exists on this PC (what LEARN PATHS used to do, now automatic on first PLAY)
Run 'Junction Found Game'
Check (Log-Has 'Found an existing junction') "detection found the existing junction into Game Saves"
Check ($script:Prompts.Count -eq 0) "no prompt needed for an existing, correct junction"
$jl = (Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json).Games.'Junction Found Game'.Locations[0]
Check ($jl.Local -eq '%APPDATA%\JFG Data' -and $jl.Portable -eq 'Game Saves\Junction Found Game' -and $jl.Source -eq 'detected-junction') "remembered as token path + relative SSD path"
Check (Is-LinkTo "$RA\JFG Data" "$GS\Junction Found Game") "existing junction left in place"
