# Headless tests for the SteamGridDB artwork code (Release 1.2 / 1.3). Talks ONLY to the local mock (Mock-Sgdb.ps1); never the internet.
# Run Setup-TestSSD.ps1 first (fresh SSD), then:  powershell -STA -File Test-Sgdb.ps1
param([string]$Root = '', [int]$Port = 8765)
. "$PSScriptRoot\_TestEnv.ps1"
if (-not $Root) { $Root = "$env:PGH_TEST_ROOT\SSD" }
$ErrorActionPreference = 'Stop'
if (-not $Root.StartsWith("$env:PGH_TEST_ROOT", [StringComparison]::OrdinalIgnoreCase)) { throw 'Root must be under the test data folder' }
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC1"
$env:PGH_HEADLESS = '1'; $env:PGH_QUIET = '1'; $env:PGH_NOSOUND = '1'
$env:PGH_SGDB_BASE = "http://127.0.0.1:$Port/api/v2"; $env:PGH_SGDB_DELAY_MS = '15'
$GoodKey = 'GOODKEY123456'
$mock = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $PSScriptRoot 'Mock-Sgdb.ps1') + '"'), '-Port', $Port -PassThru -WindowStyle Hidden
try {
    $up = $false; for ($i = 0; $i -lt 60 -and -not $up; $i++) { try { $up = ((Invoke-RestMethod "http://127.0.0.1:$Port/_ping" -TimeoutSec 2) -eq 'ok') } catch { Start-Sleep -Milliseconds 250 } }
    if (-not $up) { throw 'mock server did not start' }
    . (Join-Path $Root 'Portable System\Portable Game Hub.ps1')
    $ErrorActionPreference = 'Continue'
    $global:Pass = 0; $global:Fail = 0
    function Check([bool]$c, [string]$w) { if ($c) { $global:Pass++; Write-Host "  PASS  $w" -ForegroundColor Green } else { $global:Fail++; Write-Host "  FAIL  $w" -ForegroundColor Red } }
    function Stats { return (Invoke-RestMethod "http://127.0.0.1:$Port/_stats") }
    function Reset-Mock { [void](Invoke-RestMethod "http://127.0.0.1:$Port/_reset") }
    function Log-Has([string]$p) { return (@($script:HeadlessLog | Where-Object { $_ -match $p }).Count -gt 0) }
    function Run-Batch([int]$ms = 60000) { $n = Art-QueueMissing $false; $ok = Wait-Sgdb { $script:ArtTasks.Count -eq 0 -and $script:ArtTodo.Count -eq 0 -and $script:SgdbQueue.Count -eq 0 -and $script:SgdbRun.Count -eq 0 } $ms; return @{ N = $n; Done = $ok } }
    function Status-Of([string]$n) { return [string](Get-GameField $n 'ArtStatus' '') }
    function Png-Ok([string]$p) { try { $bi = Read-Bitmap $p 0; return ($bi.PixelWidth -gt 0) } catch { return $false } }
    $cfgPath = $script:ConfigPath

    Write-Host "`n=== pure logic: normalising, matching, picking ===" -ForegroundColor Cyan
    Check ((Get-ArtKey 'Ember Blade Falls Twice GOTY Edition') -eq 'ember blade falls twice') 'edition words are ignored in titles'
    Check ((Get-ArtKey 'Schoolyard - Scholarship Edition') -eq (Get-ArtKey 'Schoolyard: Scholarship Edition')) 'punctuation does not matter'
    Check ((Get-ArtKey 'The Witcher 3') -eq 'witcher 3') 'a leading "The" is ignored'
    Check ((Get-ArtKey ('Pok' + [char]0xE9 + 'mon')) -eq 'pokemon') 'accents are folded'
    $m = Select-ArtMatch 'Inkwell' @(@{ id = 1; name = 'Inkwell' }, @{ id = 2; name = "Inkwell: Don't Spill" }); Check ($m.Status -eq 'match' -and $m.Game.id -eq 1) 'exact title match'
    $m = Select-ArtMatch 'Borderlands 2' @(@{ id = 1; name = 'Borderlands 3' }, @{ id = 2; name = 'Borderlands' }); Check ($m.Status -eq 'none') 'Borderlands 2 is NOT matched to Borderlands 3 (numbers must agree)'
    $m = Select-ArtMatch 'Paw Quest' @(@{ id = 1; name = 'Paw Quest II' }, @{ id = 2; name = 'Paw Quest III' }); Check ($m.Status -eq 'ambiguous') 'similar titles without a clear winner -> ambiguous'
    $m = Select-ArtMatch 'Hollow Test Game' @(@{ id = 1; name = 'Hollow Test Game' }, @{ id = 2; name = 'Hollow Test Game' }); Check ($m.Status -eq 'ambiguous') 'two different games with the same exact title -> ambiguous'
    $m = Select-ArtMatch 'Junction Found Game' @(@{ id = 1; name = 'Junction Found Game' }, @{ id = 2; name = 'Junction Found Game'; verified = $true }); Check ($m.Status -eq 'match' -and $m.Game.id -eq 2) 'one verified entry among exact titles wins'
    $m = Select-ArtMatch 'Hollow Knight' @(@{ id = 1; name = 'Hollow Knight: Silksong' }); Check ($m.Status -ne 'match') 'a longer different title is not accepted'
    $m = Select-ArtMatch 'Totally Unknown' @(); Check ($m.Status -eq 'none') 'no results -> none'
    $m = Select-ArtMatch 'Half-Life' @(@{ id = 1; name = 'Half-Life' }, @{ id = 2; name = 'Half-Life 2' }, @{ id = 3; name = 'Half-Life: Alyx' }); Check ($m.Status -eq 'match' -and $m.Game.id -eq 1) 'Half-Life is not confused with Half-Life 2'
    Check ((Get-ArtSimplified 'Schoolyard - Scholarship Edition') -eq 'Schoolyard' -and (Get-ArtSimplified 'Game (2019) [x64]') -eq 'Game') 'simplified search term'
    $items = @(
        @{ id = 1; score = 10; width = 600; height = 900; url = 'https://x/a.png'; nsfw = $false }, @{ id = 2; score = 999; width = 600; height = 900; url = 'https://x/b.png'; nsfw = $true },
        @{ id = 3; score = 998; width = 600; height = 900; url = 'https://x/c.png'; humor = $true }, @{ id = 4; score = 997; width = 600; height = 900; url = 'https://x/d.webm' },
        @{ id = 5; score = 80; width = 460; height = 215; url = 'https://x/e.png' }, @{ id = 6; score = 60; width = 600; height = 900; url = 'https://x/f.png' }, @{ id = 7; score = 995; width = 600; height = 900; url = 'https://x/g.png'; epilepsy = $true })
    $c = @(Select-ArtCandidates $items 'grid' $true)
    Check ($c.Count -eq 3 -and $c[0].Id -eq 6 -and $c[1].Id -eq 1 -and $c[2].Id -eq 5) 'candidates: no NSFW / humour / epilepsy / animated; 600x900 first, highest score first, wrong shape last'
    Check ((Get-ArtListPath 'grid' 100 0 $true) -match 'dimensions=600x900' -and (Get-ArtListPath 'grid' 100 0 $true) -match 'nsfw=false' -and (Get-ArtListPath 'grid' 100 0 $true) -match 'humor=false' -and (Get-ArtListPath 'grid' 100 0 $true) -match 'types=static') 'grid request asks for 600x900, static, nsfw=false, humor=false'
    Check ((Get-ArtListPath 'grid' 100 1 $true) -match 'nsfw=false' -and (Get-ArtListPath 'grid' 100 1 $true) -notmatch 'dimensions') 'fallback request keeps the safety filters'
    Check (([Net.ServicePointManager]::SecurityProtocol -band [Net.SecurityProtocolType]::Tls12) -ne 0) 'TLS 1.2 is enabled'

    Write-Host "`n=== the API key: file, format, privacy ===" -ForegroundColor Cyan
    Check (-not (Get-SgdbKey)) 'no key at first'
    $r = Sgdb-Enqueue @{ Path = '/search/autocomplete/test' }; [void](Wait-Sgdb { $r.Done } 5000)
    Check ($r.Result.Kind -eq 'nokey') 'missing key: clear "nokey" result without any network call'
    Check ((Stats).api -eq 0) 'no request reached the server without a key'
    Check ((Art-QueueMissing $true) -eq 0 -and (Log-Has 'No SteamGridDB key is saved')) 'fetch-all without a key says so (and queues nothing)'
    Check (-not (Set-SgdbKey 'bad key with spaces') -and -not (Set-SgdbKey 'abc') -and -not (Set-SgdbKey "ok`r`nInjected: header")) 'bad key formats are refused'
    Check ((Set-SgdbKey "  $GoodKey  ") -and (Get-SgdbKey) -eq $GoodKey) 'valid key saved (surrounding spaces trimmed)'
    $kp = Get-SgdbKeyPath
    Check ((Split-Path $kp -Parent) -eq $script:HubDir -and (Split-Path $kp -Leaf) -eq 'steamgriddb.key' -and ([IO.File]::ReadAllText($kp).Trim() -eq $GoodKey)) 'key is stored in Portable System\steamgriddb.key next to the config'
    Check (-not ((Get-Content $cfgPath -Raw) -match $GoodKey)) 'the key is not in PortableGameHub.json'
    Check ((Sgdb-Redact "failed for $GoodKey here") -notmatch $GoodKey) 'redaction removes the key from any message'

    Write-Host "`n=== invalid key ===" -ForegroundColor Cyan
    [void](Set-SgdbKey 'WRONGKEY123456'); Reset-Mock
    $r = Sgdb-Enqueue @{ Path = '/search/autocomplete/inkwell' }; [void](Wait-Sgdb { $r.Done } 8000)
    Check ($r.Result.Kind -eq 'badkey' -and $r.Result.Status -eq 401) 'HTTP 401 is reported as "badkey"'
    Check ($script:SgdbKeyBad -and (Log-Has 'did not accept the API key')) 'a clear message tells the user the key was rejected'
    $n0 = (Stats).api; $r = Sgdb-Enqueue @{ Path = '/search/autocomplete/inkwell' }; [void](Wait-Sgdb { $r.Done } 3000)
    Check ($r.Result.Kind -eq 'badkey' -and (Stats).api -eq $n0) 'after a rejected key nothing more is sent to the server'
    $rb = Run-Batch 15000
    Check ($rb.N -ge 1 -and $rb.Done) 'a batch with a bad key ends quickly (no hang)'
    Check ((Stats).api -eq $n0) 'the batch with a bad key sent nothing either'
    Check ((Test-ArtHas 'Inkwell' 'grid') -eq $false -and (Status-Of 'Inkwell') -eq '') 'bad key: games keep placeholders, nothing is flagged'
    $script:ArtTodo.Clear(); $script:ArtTasks.Clear()

    Write-Host "`n=== automatic art against the mock ===" -ForegroundColor Cyan
    [void](Set-SgdbKey $GoodKey); Reset-Mock
    foreach ($d in 'Borderlands 2', 'Paw Quest', 'Noart Game', 'Unknown Thing', 'Ratelimit Game') { [void][IO.Directory]::CreateDirectory((Join-Path $script:GamesRoot $d)) }
    [IO.File]::WriteAllText((Join-Path $script:GamesRoot 'Harbor City IV\steam_appid.txt'), "4242`r`n")
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $b = Run-Batch 90000
    $st = Stats
    Check $b.Done "the batch finished by itself ($([int]$sw.Elapsed.TotalSeconds) s, $($b.N) games queued, $($st.api) API calls, $($st.img) pictures)"
    foreach ($g in 'Inkwell', 'Brawlforce', 'Schoolyard - Scholarship Edition', 'Ember Blade Falls Twice GOTY Edition', 'Harbor City IV', 'Junction Found Game', 'Cave Crawlers II') {
        $p = Ssd-Abs ([string](Get-GameField $g 'Cover' ''))
        Check ($p -and [IO.File]::Exists($p) -and (Png-Ok $p) -and (Status-Of $g) -eq 'ok') "confident match -> grid art stored and readable: $g"
    }
    $cv = [string](Get-GameField 'Inkwell' 'Cover' '')
    Check ($cv -like 'Portable System\Covers\*' -and -not [IO.Path]::IsPathRooted($cv)) "the path in PortableGameHub.json is relative to the SSD ($cv)"
    Check (([string](Get-GameField 'Inkwell' 'ArtSource' '')) -match 'image=7') 'the best clean 600x900 picture was chosen (NSFW / humour / animated / epilepsy skipped)'
    Check ((Test-ArtHas 'Inkwell' 'hero') -and (Test-ArtHas 'Inkwell' 'logo')) 'hero and logo were fetched too'
    $bi = Read-Bitmap (Ssd-Abs ([string](Get-GameField 'Inkwell' 'Cover' ''))) 0; Check ($bi.PixelWidth -le 640 -and $bi.PixelHeight -gt $bi.PixelWidth) "stored grid is a portrait picture <= 640 px wide ($($bi.PixelWidth)x$($bi.PixelHeight))"
    Check ($st.paths -match 'grids/game/100\?dimensions=600x900' -and ($st.paths -match 'nsfw=false').Count -ge 5 -and ($st.paths -match 'humor=false').Count -ge 5) 'every picture request carried the nsfw=false / humor=false filters'
    Check (@($st.auth | Where-Object { $_ -eq 'False' }).Count -eq 0) 'every API call carried the key as a Bearer header'
    Check (([string](Get-GameField 'Brawlforce' 'ArtSource' '')) -match 'image=22') 'an over-size best picture (9 MB) was skipped; the next best was used'
    Check (([string](Get-GameField 'Schoolyard - Scholarship Edition' 'ArtSource' '')) -match 'image=32') 'a download that is not a picture was skipped; the next best was used'
    Check ((@($st.paths) -join ' ') -match 'games/steam/4242' -and (@($st.paths) -join ' ') -notmatch 'autocomplete/harbor') 'steam_appid.txt: looked up by Steam app id, no name search needed'
    Check ((Status-Of 'Hollow Test Game') -eq 'ambiguous' -and -not (Test-ArtHas 'Hollow Test Game' 'grid')) 'ambiguous match (two games, same title): no art, flagged'
    Check ((Status-Of 'Paw Quest') -eq 'ambiguous' -and -not (Test-ArtHas 'Paw Quest' 'grid')) 'ambiguous match (similar titles): no art, flagged'
    Check ((Status-Of 'Borderlands 2') -eq 'nomatch' -and -not (Test-ArtHas 'Borderlands 2' 'grid')) 'no match (only Borderlands 3 exists): no art, flagged'
    Check ((Status-Of 'Unknown Thing') -eq 'nomatch' -and (Status-Of 'Paw Quest III') -eq 'nomatch') 'no results at all: no art, flagged'
    Check ((Status-Of 'Noart Game') -eq 'noart') 'matched game with no suitable pictures: flagged NO ART FOUND'
    Check ((Status-Of 'Ratelimit Game') -eq 'ok') 'a game that hit the rate limit still got its art afterwards'
    Check ($st.rate -eq 1 -and (Log-Has 'rate limit \(HTTP 429\)')) 'rate limit: HTTP 429 seen once, the hub paused and said so'
    $it = New-GameItem 'Borderlands 2' (Join-Path $script:GamesRoot 'Borderlands 2') $null 'x' @() (Get-ModeChip 'Needs setup') (Get-SaveChip 'Not set up')
    Check ($it.ArtText -eq 'ART NOT MATCHED' -and $it.ArtVis -eq 'Visible') 'the tile item carries the "ART NOT MATCHED" flag'
    $it2 = New-GameItem 'Inkwell' (Join-Path $script:GamesRoot 'Inkwell') $null 'x' @() (Get-ModeChip 'Needs setup') (Get-SaveChip 'Not set up')
    Check ($it2.ArtText -eq '' -and $it2.Cover -and $it2.HeroPath -and $it2.LogoPath -and $it2.TileW -eq 220) 'a game with art has no flag and carries cover / hero / logo paths'
    Check ((Log-Has 'Art: Inkwell - art added') -and (Log-Has 'Art: finished:') -and (Log-Has 'Art: Hollow Test Game - not matched')) 'CONSOLE lines: per game result and a final summary'
    Check (-not ((Get-Content $cfgPath -Raw) -match $GoodKey)) 'the key is still not in PortableGameHub.json'

    Write-Host "`n=== cache reuse ===" -ForegroundColor Cyan
    $s1 = Stats; $r2 = Run-Batch 20000; $s2 = Stats
    Check ($r2.N -eq 0 -and $s2.api -eq $s1.api -and $s2.img -eq $s1.img) 'second run: nothing queued, ZERO requests (cached art and flagged games are not asked again)'
    Remove-Item (Ssd-Abs ([string](Get-GameField 'Junction Found Game' 'Cover' ''))) -Force
    $r3 = Run-Batch 30000; $s3 = Stats
    Check ($r3.N -eq 1 -and (Test-ArtHas 'Junction Found Game' 'grid') -and $s3.img -ge $s2.img + 1) 'a missing cover file is downloaded again - and only that one'
    $s4 = Stats; Check (Art-Refresh 'Inkwell'); [void](Wait-Sgdb { $script:ArtTasks.Count -eq 0 -and $script:ArtTodo.Count -eq 0 -and $script:SgdbQueue.Count -eq 0 -and $script:SgdbRun.Count -eq 0 } 30000)
    Check ((Stats).api -gt $s4.api -and (Status-Of 'Inkwell') -eq 'ok' -and (Test-ArtHas 'Inkwell' 'grid')) 'REFRESH ART looks the game up again (explicit request)'
    # an interrupted match (grid saved, hero + logo still owed) is finished by the next batch, without downloading the grid again
    $e = Get-GameCfg 'Inkwell' $true; foreach ($k2 in 'Hero', 'Logo') { $fp = Ssd-Abs ([string]$e[$k2]); if ($fp -and [IO.File]::Exists($fp)) { Remove-Item $fp -Force }; $e.Remove($k2) }; $e['ArtExtrasPending'] = $true; [void](Save-Config)
    Check ((Test-ArtNeeds 'Inkwell') -and -not (Test-ArtHas 'Inkwell' 'hero')) 'an interrupted match (grid saved, hero / logo owed) is picked up again'
    $s5 = Stats; $r5 = Run-Batch 35000; $s6 = Stats
    Check ($r5.N -ge 1 -and (Test-ArtHas 'Inkwell' 'hero') -and (Test-ArtHas 'Inkwell' 'logo') -and -not [bool](Get-GameField 'Inkwell' 'ArtExtrasPending' $false) -and $s6.img -eq $s5.img + 2) 'the owed hero + logo were fetched (2 pictures), the grid was not downloaded again'
    $s7 = Stats; $r7 = Run-Batch 36000; Check ($r7.N -eq 0 -and (Stats).api -eq $s7.api) 'and then nothing is owed any more: zero requests'
    $e = Get-GameCfg 'Hollow Test Game' $true; $e['ArtTried'] = (Get-Date).ToUniversalTime().AddDays(-40).ToString('o'); [void](Save-Config)
    Check ((Test-ArtNeeds 'Hollow Test Game')) 'a "not matched" flag is retried after 30 days'
    Reset-ArtDefault 'Inkwell'
    Check (-not (Test-ArtHas 'Inkwell' 'grid') -and -not (Test-ArtHas 'Inkwell' 'hero') -and (Status-Of 'Inkwell') -eq 'reset' -and -not (Test-ArtNeeds 'Inkwell')) 'RESET TO DEFAULT removes all art and stops automatic art from re-adding it'

    Write-Host "`n=== local file import and limits ===" -ForegroundColor Cyan
    Add-Type -AssemblyName System.Drawing
    $lf = "$env:PGH_TEST_ROOT\local-art.png"; $bm = New-Object System.Drawing.Bitmap(800, 1200); $gg = [System.Drawing.Graphics]::FromImage($bm); $gg.Clear([System.Drawing.Color]::DarkGreen); $gg.Dispose(); $bm.Save($lf, [System.Drawing.Imaging.ImageFormat]::Png); $bm.Dispose()
    [void](Import-ArtFile 'Inkwell' 'grid' $lf $true)
    $p = Get-ArtFilePath 'Inkwell' 'grid'; $bi = Read-Bitmap $p 0
    Check ((Test-ArtHas 'Inkwell' 'grid') -and $bi.PixelWidth -eq 640) 'a local picture is imported, capped to 640 px wide and stored under Covers'
    $wide = "$env:PGH_TEST_ROOT\too-wide.png"; $bm = New-Object System.Drawing.Bitmap(9000, 40); $bm.Save($wide, [System.Drawing.Imaging.ImageFormat]::Png); $bm.Dispose()
    $threw = $false; try { [void](Import-ArtFile 'Inkwell' 'grid' $wide $false) } catch { $threw = $true }
    Check $threw 'a picture with absurd dimensions (9000 px) is refused'
    $junk = "$env:PGH_TEST_ROOT\junk.png"; [IO.File]::WriteAllText($junk, 'not an image'); $threw = $false; try { [void](Import-ArtFile 'Inkwell' 'grid' $junk $false) } catch { $threw = $true }
    Check $threw 'a file that is not a picture is refused'
    Check ((Test-SgdbUrlAllowed 'https://cdn2.steamgriddb.com/a.png') -and -not (Test-SgdbUrlAllowed 'ftp://x/a.png') -and -not (Test-SgdbUrlAllowed 'file:///c:/x.png') -and -not (Test-SgdbUrlAllowed 'http://evil.example/a.png') -and (Test-SgdbUrlAllowed "http://127.0.0.1:$Port/img/a.png")) 'only https addresses are fetched (plus the loopback mock in test mode)'

    Write-Host "`n=== JSON size limit ===" -ForegroundColor Cyan
    $r = Sgdb-Enqueue @{ Path = '/search/autocomplete/huge%20game' }; [void](Wait-Sgdb { $r.Done } 15000)
    Check ($r.Result.Kind -eq 'toolarge') 'an API answer over 1 MB is refused'

    Write-Host "`n=== offline ===" -ForegroundColor Cyan
    $saveBase = $script:SgdbBase; $script:SgdbBase = 'http://127.0.0.1:1/api/v2'; Sgdb-ResetState
    [void][IO.Directory]::CreateDirectory((Join-Path $script:GamesRoot 'Offline Test Game'))
    $sw = [Diagnostics.Stopwatch]::StartNew(); $r = Run-Batch 30000
    Check ($r.Done -and $sw.Elapsed.TotalSeconds -lt 25) "offline: the batch ends cleanly in $([int]$sw.Elapsed.TotalSeconds) s (no hang)"
    Check ((Log-Has 'cannot be reached') -and -not (Test-ArtHas 'Offline Test Game' 'grid') -and (Status-Of 'Offline Test Game') -eq '') 'offline: short message, placeholder kept, nothing flagged (it will be retried)'
    $script:SgdbBase = $saveBase; Sgdb-ResetState

    Write-Host "`n=== timeout ===" -ForegroundColor Cyan
    $oldT = $script:SgdbTimeoutMs; $script:SgdbTimeoutMs = 1500
    $r = Sgdb-Enqueue @{ Path = '/search/autocomplete/slow%20game' }; $ok = Wait-Sgdb { $r.Done } 15000
    Check ($ok -and $r.Result.Kind -eq 'timeout') 'a slow answer ends as "timeout" (the UI never waits on it)'
    $script:SgdbTimeoutMs = $oldT; Start-Sleep -Seconds 6; Sgdb-ResetState

    Write-Host "`n=== privacy: the key never appears anywhere ===" -ForegroundColor Cyan
    $all = @(); $all += $script:HeadlessLog
    foreach ($f in (Get-ChildItem (Join-Path $Root 'Portable System') -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'steamgriddb.key' -and $_.Extension -in '.json', '.jsonl', '.log', '.txt', '.bak', '.ps1' })) { $all += [IO.File]::ReadAllText($f.FullName) }
    Check (@($all | Where-Object { $_ -and $_.ToString().Contains($GoodKey) }).Count -eq 0) 'the key is not in the console text, logs, history, config or any other text file'
    Check (@($script:HeadlessLog | Where-Object { $_ -match 'Bearer' }).Count -eq 0) 'no Authorization header text in the console'

    Write-Host "`nSGDB RESULT: $($global:Pass) passed, $($global:Fail) failed" -ForegroundColor Cyan
    exit $global:Fail
} finally {
    try { if ($mock -and -not $mock.HasExited) { Stop-Process -Id $mock.Id -Force } } catch {}
    try { if ($script:SgdbPool) { $script:SgdbPool.Close() } } catch {}
}
