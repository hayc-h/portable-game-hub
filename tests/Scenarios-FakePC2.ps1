# FakePC2 = the SECOND PC: a brand-new empty profile. The SSD is the one FakePC1 already used (remembered config, progress made on PC1).
# Goal: the same saves show up here automatically, with nothing configured by hand.

Write-Host "`n=== second PC: starting state ===" -ForegroundColor Cyan
Check (@(Get-ChildItem -LiteralPath "$U\AppData\Roaming" -Force).Count -eq 0) "FakePC2 profile starts empty (no junctions, no saves)"
$cfgJ = Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json
Check ($cfgJ.Version -eq 2 -and $cfgJ.Games.'Copy Test Game'.Locations[0].Local -eq '%LOCALAPPDATA%\CTG Studio\Profile') "config written by PC1 is read on PC2 (token paths, no PC1 absolute paths)"
Check ((Get-Content -LiteralPath $script:ConfigPath -Raw) -notmatch 'FakePC1') "config contains no FakePC1 absolute path"

# ---------------- Ember Blade: the reported failure on the second PC
Plan-Game 'Ember Blade Falls Twice GOTY Edition\emberblade.exe' "sleep 600"
Run 'Ember Blade Falls Twice GOTY Edition'
Check ($script:Prompts.Count -eq 0) "Ember Blade: no prompt, no manual setup"
Check (Is-LinkTo "$RA\Ember Blade" "$GS\Ember Blade") "Ember Blade: junction created on PC2"
Check ((Read-T "$RA\Ember Blade\10000000000000001\slot0.dat") -match 'EMBER PORTABLE SAVE' -and (Read-T "$RA\Ember Blade\10000000000000001\slot0.dat") -match 'played-on-PC1') "Ember Blade: slot0.dat with PC1 progress visible at %APPDATA%\Ember Blade"
Check (Test-Path -LiteralPath "$RA\Ember Blade\10000000000000001\slot0.dat.bak") "Ember Blade: slot0.dat.bak visible too"

# ---------------- Harbor City: the other reported failure
Plan-Game 'Harbor City IV\Harbor City IV\HarborCity\HarborCity.exe' "sleep 600"
Run 'Harbor City IV'
Check (Is-LinkTo "$RA\Sample Studio\Harbor City" "$GS\Harbor City") "Harbor City: junction created on PC2"
Check ((Read-T "$RA\Sample Studio\Harbor City\savegames\SAVE40001") -match 'CHAPTER TWO PROGRESS') "Harbor City: Chapter Two save visible through the junction"

# ---------------- Schoolyard
Plan-Game 'Schoolyard - Scholarship Edition\Schoolyard.exe' "sleep 600"
Run 'Schoolyard - Scholarship Edition'
Check (Is-LinkTo "$U\Documents\Schoolyard Scholarship Edition" "$GS\Schoolyard Scholarship Edition") "Schoolyard: junction created on PC2"
Check ((Read-T "$U\Documents\Schoolyard Scholarship Edition\SchoolFile1") -match 'played-on-PC1') "Schoolyard: PC1 progress visible"

# ---------------- Inkwell (confirmed on PC1, no local folder here) + an EMPTY local folder case
[void][IO.Directory]::CreateDirectory("$RA\Inkwell")
Run 'Inkwell'
Check ($script:Prompts.Count -eq 0) "Inkwell: confirmed on PC1, so no prompt on PC2"
Check (Is-LinkTo "$RA\Inkwell" "$GS\Inkwell") "Inkwell: empty local folder replaced by a junction"
Check ((Read-T "$RA\Inkwell\inkwell_player_data_v1_slot_0.sav") -match 'INKWELL PORTABLE') "Inkwell: portable save visible"

# ---------------- Outer Zone: unconfirmed rule; local folder that DIFFERS from the SSD. First answer = no (cancel), then yes.
[void][IO.Directory]::CreateDirectory("$RA\Outer Zone - Rogue"); Set-Content -LiteralPath "$RA\Outer Zone - Rogue\profile.sav" 'OUTERZONE PC2 LOCAL (different)' -Encoding ASCII
Run 'Outer Zone - Rogue' @($true, $false)
Check (Log-Has 'DIFFERS') "Outer Zone: conflict detected"
Check (Log-Has 'Cancelled by user') "Outer Zone: cancelled by user"
Check (-not (Log-Has 'Game is running')) "Outer Zone: game not started after cancel"
Check ((Read-T "$RA\Outer Zone - Rogue\profile.sav") -match 'PC2 LOCAL') "Outer Zone: local save untouched after cancel"
Check ((Read-T "$GS\Outer Zone - Rogue\profile.sav") -match 'OUTERZONE PORTABLE') "Outer Zone: SSD save untouched after cancel"
Run 'Outer Zone - Rogue' @($true, $true)
Check (Is-LinkTo "$RA\Outer Zone - Rogue" "$GS\Outer Zone - Rogue") "Outer Zone: after YES, junction to the SSD save"
Check (@(Get-ChildItem -LiteralPath $RA -Directory -Filter 'Outer Zone - Rogue.pgh-local-*').Count -eq 1) "Outer Zone: the different local save was kept (renamed)"
$bk = @(Get-ChildItem -LiteralPath "$GS\_Backups\Outer Zone - Rogue" -Directory -ErrorAction SilentlyContinue)
Check ($bk.Count -ge 1 -and (Read-T (Join-Path $bk[-1].FullName 'profile.sav')) -match 'PC2 LOCAL') "Outer Zone: timestamped backup holds the local save"
Check ((Read-T "$GS\Outer Zone - Rogue\profile.sav") -match 'OUTERZONE PORTABLE') "Outer Zone: the SSD save was NOT overwritten by the local one"

# ---------------- Cave Crawlers II on a PC that has never run it
Plan-Game 'Cave Crawlers II\Cave Crawlers II\Crawlers.exe' "sleep 800`r`nappend $store\SaveGames\slot1.sav|played-on-PC2"
Run 'Cave Crawlers II'
Check (-not (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $store) 'Backups'))) "CC2: nothing local to back up, so no Backups folder (same as the old script)"
Check (Log-Has 'Restoring portable saves to this PC completed and verified') "CC2: portable save restored to the store folder"
$md = Read-T "$GS\Cave Crawlers II\SaveGames\slot1.sav"
Check ($md -match 'played-on-PC1' -and $md -match 'played-on-PC2') "CC2: progress from PC1 was restored, PC2 progress copied back"
Check ((Get-PathState $store).IsDir -and -not (Get-PathState $store).IsLink) "CC2: store folder is a real folder"

# ---------------- Remembered games from PC1: no detection, no prompts
Plan-Game 'Hollow Test Game\HollowTest.exe' "sleep 600"
Run 'Hollow Test Game'
Check ($script:Prompts.Count -eq 0 -and -not (Log-Has 'Detecting')) "Hollow: remembered on PC1, nothing asked on PC2"
Check (Is-LinkTo "$RA\Hollow Test Game" "$GS\Hollow Test Game") "Hollow: saves junction created on PC2"
Check ((Read-T "$RA\Hollow Test Game\slot_0.sav") -match 'played-on-PC1') "Hollow: PC1 progress visible"
$hs = Join-Path $U 'Documents\My Games\Hollow [Test] Game'
Check (Is-LinkTo $hs "$GS\Hollow Test Game - Settings\_PC-$env:COMPUTERNAME") "Hollow: per-PC settings junction created (path with [ ] in it)"
Check ((Read-T "$hs\input.cfg") -match 'jump') "Hollow: settings visible"

Plan-Game 'Copy Test Game\CopyTest.exe' "sleep 600`r`nappend $U\AppData\Local\CTG Studio\Profile\save.dat|played-on-PC2"
Run 'Copy Test Game'
Check ($script:Prompts.Count -eq 0) "Copy Test: no prompt on PC2"
$ctgp = Read-T "$GS\Copy Test Game\save.dat"
Check ($ctgp -match 'CTG LOCAL' -and $ctgp -match 'played-on-PC1' -and $ctgp -match 'played-on-PC2') "Copy Test: restored on PC2, PC2 progress synced back"

# ---------------- Old rule, SSD folder missing -> must STOP and not create an empty folder
Run 'Paw Quest III' @($true)
Check (Log-Has 'Not creating an empty save folder') "Paw Quest III: portable folder missing -> stopped"
Check (-not (Test-Path -LiteralPath "$GS\Paw Quest III")) "Paw Quest III: no empty folder created on the SSD"
Check (-not (Test-Path -LiteralPath "$U\AppData\LocalLow\Sample Studio\Paw Quest III")) "Paw Quest III: no junction or folder created locally"
Check (-not (Log-Has 'Game is running')) "Paw Quest III: game not started"

# ---------------- 3.1 'Manual' games stay as they were
Run 'Arena Clash - Fighting Souls'
Check ($script:Prompts.Count -eq 0) "Arena Clash: no dialog or prompt"
Check (Log-Has 'no save redirection is set up' -and (Log-Has 'ArenaStudio')) "Arena Clash: warning plus the 3.1 note about the original location"
Check (Log-Has 'Game is running') "Arena Clash: game launches"
Check ((Read-T "$GS\Arena Clash\SAVE.sav") -match 'arena') "Arena Clash: portable folder untouched"
Run 'Street Tales 4'
Check ($script:Prompts.Count -eq 0 -and (Log-Has 'Game is running')) "Street Tales 4: launches, no dialog"

# ---------------- remembered skip, in-game saves
Run 'Unknown Game'
Check ($script:Prompts.Count -eq 0 -and (Log-Has 'Game is running')) "Unknown Game: remembered skip, no dialog"
Run 'Brawlforce'
Check (Log-Has 'inside the game folder' -and -not (Log-Has 'Detecting')) "Brawlforce: no detection"

# ---------------- CHECK SAVES is read-only
$null = $script:HeadlessLog.Clear()
$script:GameList = [pscustomobject]@{ SelectedItem = ($script:Games | ? Name -eq 'Ember Blade Falls Twice GOTY Edition') }
$before = (Get-ChildItem -LiteralPath $GS -Recurse -Force | Measure-Object).Count
Show-SaveStatus
$after = (Get-ChildItem -LiteralPath $GS -Recurse -Force | Measure-Object).Count
Check ($before -eq $after -and (Log-Has 'junction already points at the portable folder')) "CHECK SAVES reports the state and changes nothing"
Write-Host "`nlongest single timer step: $($script:LastMaxTick) ms (last run)"
