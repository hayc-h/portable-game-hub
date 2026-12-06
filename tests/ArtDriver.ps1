# Dot-sourced into a copy of the hub (Release 1.2) right before the window is shown. Drives the SteamGridDB screens against the mock server.
$script:CapDir = "$env:PGH_TEST_ROOT\_shots"
New-Item -ItemType Directory -Force $script:CapDir | Out-Null
$script:ArtLog = "$env:PGH_TEST_ROOT\_out\art-checks.txt"
Set-Content -LiteralPath $script:ArtLog -Value '' -Encoding ASCII
$script:NPass = 0; $script:NFail = 0
$GoodKey = 'GOODKEY123456'
function NCheck([string]$name, $cond) { if ($cond) { $script:NPass++; Add-Content -LiteralPath $script:ArtLog -Value "  PASS  $name" } else { $script:NFail++; Add-Content -LiteralPath $script:ArtLog -Value "  FAIL  $name" } }
function NLog([string]$m) { Add-Content -LiteralPath $script:ArtLog -Value $m }
function NEv([string]$e) { Handle-MainEvent $e }
function NPost([scriptblock]$sb) { $script:NPostQ = $sb; [void][System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ & $script:NPostQ }) }
function NConsole { return (New-Object System.Windows.Documents.TextRange($script:ConsoleOutput.Document.ContentStart, $script:ConsoleOutput.Document.ContentEnd)).Text }
function NIndexOf([string]$name) { for ($i = 0; $i -lt $script:Games.Count; $i++) { if ($script:Games[$i].Name -eq $name) { return $i } }; return -1 }
function NWait([scriptblock]$cond, [int]$max, [string]$what) { return @{ Wait = $cond; Max = $max; What = $what; N = 0 } }
function Top { return $script:DlgStack[$script:DlgStack.Count - 1] }
function Snap($visual, [string]$name) {
    $w = [int][Math]::Ceiling($visual.ActualWidth); $h = [int][Math]::Ceiling($visual.ActualHeight)
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($visual)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create((Join-Path $script:CapDir "$name.png")); $enc.Save($fs); $fs.Close()
    NLog "  saved $name.png (${w}x${h})"
}
function Find-Img($o) { if ($o -is [System.Windows.Controls.Image]) { return $o }; for ($i = 0; $i -lt [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($o); $i++) { $r = Find-Img ([System.Windows.Media.VisualTreeHelper]::GetChild($o, $i)); if ($r) { return $r } }; return $null }
function All-Text($o, $acc) {
    if ($o -is [System.Windows.Controls.TextBlock]) { [void]$acc.Add([string]$o.Text) }
    if ($o -is [System.Windows.Controls.ContentControl] -and $o.Content -is [string]) { [void]$acc.Add([string]$o.Content) }
    if ($o -is [System.Windows.Media.Visual] -or $o -is [System.Windows.Media.Media3D.Visual3D]) { for ($i = 0; $i -lt [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($o); $i++) { All-Text ([System.Windows.Media.VisualTreeHelper]::GetChild($o, $i)) $acc } }
}
function Screen-Has([string]$s) {
    $acc = New-Object System.Collections.ArrayList
    All-Text $script:Window $acc; foreach ($d in $script:DlgStack) { All-Text $d.W $acc }
    foreach ($t in $acc) { if ($t.Contains($s)) { return $true } }
    return $false
}
function ItemImgSrc([string]$name) { $i = NIndexOf $name; if ($i -lt 0) { return $false }; $c = $script:GameList.ItemContainerGenerator.ContainerFromIndex($i); if (-not $c) { return $false }; $im = Find-Img $c; return ($im -and $null -ne $im.Source) }
function BatchIdle { return ($script:ArtTasks.Count -eq 0 -and $script:ArtTodo.Count -eq 0 -and $script:SgdbQueue.Count -eq 0 -and $script:SgdbRun.Count -eq 0) }
function Hash-Of([string]$p) { if ($p -and [IO.File]::Exists($p)) { return (Get-FileHash -LiteralPath $p).Hash } return '' }

$script:NSteps = New-Object System.Collections.ArrayList
function NAdd($s) { [void]$script:NSteps.Add($s) }

# ---------- start: portrait tiles, no key yet
NAdd (NWait { $script:Games.Count -ge 10 -and (@($script:Games | Where-Object { $_.ModeText -eq 'SCANNING...' }).Count -eq 0) } 80 'library')
NAdd { $script:Window.WindowState = 'Normal'; $script:Window.Left = 0; $script:Window.Top = 0; $script:Window.Width = 1920; $script:Window.Height = 1080 }
NAdd { Start-Sleep -Milliseconds 900 }
NAdd { NCheck 'tiles are 2:3 portrait covers by default' ([Math]::Abs($script:Games[0].ArtH / $script:Games[0].TileW - 1.5) -lt 0.02); NCheck 'no key at start: no art requests were made' ($script:SgdbCount.Api -eq 0 -and -not (Get-SgdbKey)); Snap $script:Window 'art-01-grid-before-art' }

# ---------- SETTINGS > STEAMGRIDDB, key entry (masked), test
NAdd { NPost { Show-SettingsMenu } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'settings menu')
NAdd { $t = Top; NCheck 'settings menu lists STEAMGRIDDB' ($t.DList.Items.Count -eq 6 -and $t.DList.Items[4].Content -like 'STEAMGRIDDB*'); $t.DList.SelectedIndex = 4; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DTitle.Text -eq 'SteamGridDB' } 30 'STEAMGRIDDB screen')
NAdd { Start-Sleep -Milliseconds 500 }
NAdd { $t = Top; NCheck 'STEAMGRIDDB screen: key shown as "not set"' ($t.DList.Items[0].Content -like '*not set*'); NCheck 'STEAMGRIDDB screen has KEY / TEST / AUTOMATIC / HERO+LOGO / TILE SHAPE / FETCH / REMOVE / BACK rows' ($t.DList.Items.Count -eq 8 -and $t.DList.Items[1].Content -eq 'TEST KEY' -and $t.DList.Items[5].Content -like 'FETCH MISSING ART*'); Snap $t.W 'art-02-settings-steamgriddb-no-key'
      $t.DList.SelectedIndex = 1; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DTitle.Text -like 'SteamGridDB key*' -and (Top).DMsg.Text -like '*No SteamGridDB key*' } 30 'TEST KEY without a key says so')
NAdd { NCheck 'TEST KEY with no key: clear message' $true; Snap (Top).W 'art-03-test-key-missing'; $x = Top; & $x.OnEvent $x 'A' }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DTitle.Text -eq 'SteamGridDB' } 30 'back on the STEAMGRIDDB screen')
NAdd { $t = Top; $t.DList.SelectedIndex = 0; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).State.Mask } 30 'masked keyboard opens')
NAdd { $k = Top; & $k.OnText $k $GoodKey; $shown = $k.State.TextBlock.Text
      NCheck 'typed key is shown as dots only' ($shown -notmatch '[A-Za-z0-9]' -and $shown.Length -eq $GoodKey.Length + 1)
      NCheck 'the keyboard screen does not show the key anywhere' (-not (Screen-Has $GoodKey)); Snap $k.W 'art-04-key-entry-masked' }
NAdd { $k = Top; [System.Windows.Clipboard]::SetText("  $GoodKey`r`n"); Kb-Back $k; 1..20 | ForEach-Object { Kb-Back $k }; Kb-Paste $k }
NAdd { $k = Top; NCheck 'paste (Ctrl+V path) puts the clipboard text in, line break dropped' ($k.State.Text.Trim() -eq $GoodKey -or $k.State.Text -eq "  $GoodKey"); [System.Windows.Clipboard]::Clear() }
NAdd { $k = Top; Kb-Accept $k }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DTitle.Text -like 'SteamGridDB key*' -and (Top).DButtons.Children.Count -eq 2 } 30 'test-now question')
NAdd { NCheck 'the key file was written next to the config' ([IO.File]::Exists((Get-SgdbKeyPath)) -and ([IO.File]::ReadAllText((Get-SgdbKeyPath)).Trim() -eq $GoodKey)); $m = Top; & $m.OnEvent $m 'Left' }
NAdd { $m = Top; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DMsg.Text -like '*The key works*' } 60 'TEST KEY succeeds against the mock')
NAdd { NCheck 'TEST KEY with a good key says it works' $true; Snap (Top).W 'art-05-test-key-ok'; $x = Top; & $x.OnEvent $x 'A' }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DTitle.Text -eq 'SteamGridDB' } 30 'back on the STEAMGRIDDB screen')
NAdd { $t = Top; NCheck 'STEAMGRIDDB screen shows the key as saved + hidden (no characters)' ($t.DList.Items[0].Content -like '*saved on this drive (13 characters, hidden)*' -and -not (Screen-Has $GoodKey)); Snap $t.W 'art-06-settings-steamgriddb-key-saved' }
# invalid key
NAdd { [void](Set-SgdbKey 'WRONGKEY123456'); $t = Top; $t.DList.SelectedIndex = 1; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DMsg.Text -like '*did not accept*' } 60 'TEST KEY with a wrong key')
NAdd { NCheck 'TEST KEY with a wrong key: clear message (HTTP 401)' ((Top).DMsg.Text -like '*HTTP 401*'); NCheck 'the wrong key is not shown either' (-not (Screen-Has 'WRONGKEY123456')); Snap (Top).W 'art-07-test-key-invalid'; $x = Top; & $x.OnEvent $x 'A' }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).DTitle.Text -eq 'SteamGridDB' } 30 'back on the STEAMGRIDDB screen')
NAdd { [void](Set-SgdbKey $GoodKey); $t = Top; $t.DList.SelectedIndex = 5; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { (BatchIdle) -and @($script:AllGames | Where-Object { Test-ArtHas $_.Name 'grid' }).Count -ge 6 } 250 'FETCH MISSING ART finishes in the background')
NAdd (NWait { (NConsole) -match 'Art: finished:' } 40 'batch summary line in CONSOLE')
NAdd { NLog ('  stats: ' + ($script:ArtStats | ConvertTo-Json -Compress)); NCheck 'the batch ran while the dialog stayed usable and finished (at least 6 games ended up with a cover)' (@($script:AllGames | Where-Object { Test-ArtHas $_.Name 'grid' }).Count -ge 6); NCheck 'footer / CONSOLE report progress' ((NConsole) -match 'Art: looking up' -and (NConsole) -match 'Art: finished:') }
NAdd { $x = Top; & $x.OnEvent $x 'B' }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'settings menu again')
NAdd { $x = Top; & $x.OnEvent $x 'B' }
NAdd (NWait { $script:DlgStack.Count -eq 0 } 30 'settings closed')

# ---------- the grid with art
NAdd (NWait { $it = $script:Games | Where-Object { $_.Name -eq 'Inkwell' } | Select-Object -First 1; $it -and $it.Cover -and $it.IconSrc -and $it.HeroPath -and $it.LogoPath -and (BatchIdle) } 160 'Inkwell tile has its art, hero and logo')
NAdd { $script:GameList.SelectedIndex = (NIndexOf 'Inkwell') }
NAdd { }
NAdd { Start-Sleep -Milliseconds 800 }
NAdd { }
NAdd { NCheck 'tiles of matched games show their picture' ((ItemImgSrc 'Inkwell') -and (ItemImgSrc 'Brawlforce') -and (ItemImgSrc 'Harbor City IV'))
      NCheck 'details bar: hero is the faded background and the logo is shown' ($script:BarHeroBorder.Background -ne $null -and $script:BarLogo.Visibility -eq 'Visible' -and $script:BarLogo.Source -ne $null)
      Snap $script:Window 'art-08-grid-with-art-hero-logo-details' }
NAdd { $i = NIndexOf 'Hollow Test Game'; $script:GameList.SelectedIndex = $i }
NAdd { }
NAdd { Start-Sleep -Milliseconds 700 }
NAdd { NCheck 'ambiguous game: left without art and flagged ART NOT MATCHED (tile chip and details bar)' ($script:BarChipArt.Text -eq 'ART NOT MATCHED' -and $script:BarChipArtBorder.Visibility -eq 'Visible' -and $script:BarLogo.Visibility -eq 'Collapsed')
      Snap $script:Window 'art-09-grid-flag-art-not-matched' }

# ---------- options panel and the ART screen
NAdd { $script:GameList.SelectedIndex = (NIndexOf 'Inkwell'); NPost { Show-GameOptions } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'options panel')
NAdd { $t = Top; NCheck 'options panel has ART and REFRESH ART' ($t.DList.Items[8].Content -like 'ART*' -and $t.DList.Items[9].Content -like 'REFRESH ART*' -and $t.DList.Items.Count -eq 12); Start-Sleep -Milliseconds 300; Snap $t.W 'art-10-options-panel-art-rows'; $t.DList.SelectedIndex = 8; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).State.Searched -and -not (Top).State.Searching } 60 'ART screen shows the search results')
NAdd { Start-Sleep -Milliseconds 400 }
NAdd { $t = Top; $rows = @($t.State.Rows | ForEach-Object { $_.Kind }); NCheck 'ART screen: search term, type, results, local file, reset, close' ($rows[0] -eq 'term' -and $rows[1] -eq 'type' -and $rows -contains 'result' -and $rows -contains 'file' -and $rows -contains 'reset' -and $rows[-1] -eq 'close')
      NCheck 'the search starts with the game name' ($t.State.Term -eq 'Inkwell'); Snap $t.W 'art-11-art-screen-search-results' }
NAdd { $t = Top; $t.DList.SelectedIndex = 2; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $c = Top; $c.State.Stage -eq 'browse' -and $c.State.PV -and $c.State.PV.Items.Count -ge 3 } 60 'previews list')
NAdd (NWait { $c = Top; $ok = $true; foreach ($li in $c.State.PV.Items) { if ($null -eq $li.Content.Children[0].Source) { $ok = $false } }; $ok } 80 'previews load incrementally')
NAdd { Start-Sleep -Milliseconds 400 }
NAdd { $c = Top; NCheck 'browse: only clean static pictures (4 of 8 in the mock list)' ($c.State.PV.Items.Count -eq 4); NCheck 'browse: best picture is selected first' ($c.State.PV.SelectedItem.Tag.Id -eq 7); Snap $c.W 'art-12-art-browse-grid-previews' }
NAdd { $c = Top; & $c.OnEvent $c 'Right' }
NAdd { $c = Top; NCheck 'browse: D-pad Right moves to the next preview' ($c.State.PV.SelectedIndex -eq 1) ; & $c.OnEvent $c 'RB' }
NAdd (NWait { $c = Top; $c.State.Type -eq 'hero' -and $c.State.PV.Items.Count -eq 1 -and $null -ne $c.State.PV.Items[0].Content.Children[0].Source } 60 'hero previews')
NAdd { Start-Sleep -Milliseconds 300 }
NAdd { $c = Top; NCheck 'RB switches the picture type to HERO (the NSFW one is not offered)' ($c.State.PV.Items.Count -eq 1); Snap $c.W 'art-13-art-browse-hero'; & $c.OnEvent $c 'LB' }
NAdd (NWait { $c = Top; $c.State.Type -eq 'grid' -and $c.State.PV.Items.Count -eq 4 -and $null -ne $c.State.PV.Items[3].Content.Children[0].Source } 60 'grid previews again')
NAdd { $c = Top; $c.State.PV.SelectedIndex = 1; $script:HashBefore = Hash-Of (Ssd-Abs ([string](Get-GameField 'Inkwell' 'Cover' ''))); NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $c = Top; $c.State.Stage -eq 'main' -and $c.State.Msg -like 'Applied*' } 60 'A applies the picture and goes back')
NAdd { NCheck 'A applied the selected picture (image id 1) and recorded where it came from' (([string](Get-GameField 'Inkwell' 'ArtSource' '')) -match 'image=1$'); NCheck 'the stored picture changed' ((Hash-Of (Ssd-Abs ([string](Get-GameField 'Inkwell' 'Cover' '')))) -ne $script:HashBefore); Snap (Top).W 'art-14-art-screen-applied' }
# change the search term with the on-screen keyboard
NAdd { $t = Top; $t.DList.SelectedIndex = 0; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 2 } 30 'search keyboard')
NAdd { $k = Top; NCheck 'search keyboard starts with the current term, not masked' ($k.State.Text -eq 'Inkwell' -and -not $k.State.Mask); 1..10 | ForEach-Object { Kb-Back $k }; & $k.OnText $k 'paw quest'; Kb-Accept $k }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).State.Searched -and -not (Top).State.Searching -and (Top).State.Term -eq 'paw quest' } 40 'new search finished')
NAdd { $t = Top; NCheck 'new term: results are the two Paw Quest games' (@($t.State.Results).Count -eq 2 -and $t.State.Results[0].name -like 'Paw Quest*') }
# local file option opens the in-app browser; B cancels
NAdd { $t = Top; $fi = 0; for ($i = 0; $i -lt $t.State.Rows.Count; $i++) { if ($t.State.Rows[$i].Kind -eq 'file') { $fi = $i } }; $t.DList.SelectedIndex = $fi; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 2 -and (Top).State.Mode -eq 'image' } 40 'local file browser (image mode)')
NAdd { NCheck 'CHOOSE FROM A LOCAL FILE opens the in-app file browser' $true; $b = Top; & $b.OnEvent $b 'B' }
NAdd { $n = 0; while ($script:DlgStack.Count -gt 1 -and $n++ -lt 8) { $b = Top; & $b.OnEvent $b 'B' } }
NAdd { Start-Sleep -Milliseconds 400 }
NAdd { NCheck 'back on the ART screen after cancelling the browser' ($script:DlgStack.Count -eq 1 -and (Top).State.Stage -eq 'main') }
# reset to default
NAdd { $t = Top; $ri = 0; for ($i = 0; $i -lt $t.State.Rows.Count; $i++) { if ($t.State.Rows[$i].Kind -eq 'reset') { $ri = $i } }; $t.DList.SelectedIndex = $ri; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 2 -and (Top).DButtons.Children.Count -eq 2 } 30 'reset question')
NAdd { $m = Top; & $m.OnEvent $m 'Left' }
NAdd { NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and (Top).State.Msg -like 'Reset*' } 40 'reset done')
NAdd { NCheck 'RESET TO DEFAULT: art removed from the game, EXE icon again, automatic art leaves it alone' (-not (Test-ArtHas 'Inkwell' 'grid') -and -not (Test-ArtHas 'Inkwell' 'hero') -and -not (Test-ArtHas 'Inkwell' 'logo') -and -not (Test-ArtNeeds 'Inkwell')); Snap $script:Window 'art-15-grid-after-reset' }
NAdd { $x = Top; & $x.OnEvent $x 'B' }
NAdd (NWait { $script:DlgStack.Count -eq 0 } 30 'ART screen closed')
NAdd { NPost { Show-GameOptions } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'options panel again')
# REFRESH ART
NAdd { $t = Top; $t.DList.SelectedIndex = 9; NPost { $x = Top; & $x.OnEvent $x 'A' } }
NAdd (NWait { (Test-ArtHas 'Inkwell' 'grid') -and (BatchIdle) } 80 'REFRESH ART brings the art back')
NAdd { NCheck 'REFRESH ART looked the game up again and re-added its art' ((Test-ArtHas 'Inkwell' 'grid') -and [string](Get-GameField 'Inkwell' 'ArtStatus' '') -eq 'ok') }
NAdd (NWait { $script:DlgStack.Count -eq 0 } 30 'panel closed')

# ---------- offline / failures never block launching a game
NAdd { $script:SavedBase = $script:SgdbBase; $script:SgdbBase = 'http://127.0.0.1:1/api/v2'; Sgdb-ResetState; [void](Art-Refresh 'Inkwell'); $script:GameList.SelectedIndex = (NIndexOf 'Brawlforce') }
NAdd { NEv 'A' }
NAdd { NCheck 'A launches the game while art lookups are failing' ($script:Busy -eq $true) }
NAdd (NWait { -not $script:Busy } 150 'the game session finishes')
NAdd { $txt = NConsole; NCheck 'session finished normally' ($txt -match 'Session finished: Brawlforce'); NCheck 'offline: short message in CONSOLE, hub carries on' ($txt -match 'cannot be reached'); $script:SgdbBase = $script:SavedBase; Sgdb-ResetState }
NAdd (NWait { BatchIdle } 60 'art queue idle')
NAdd { $script:MainTabs.SelectedIndex = 0 }

# ---------- tile shape
NAdd { Set-Setting 'TileShape' 'Landscape'; Refresh-Library }
NAdd { Start-Sleep -Milliseconds 600 }
NAdd { }
NAdd { NCheck 'TILE SHAPE: LANDSCAPE gives wide tiles' ($script:Games[0].ArtH / $script:Games[0].TileW -lt 0.6); Snap $script:Window 'art-16-grid-landscape-tiles'; Set-Setting 'TileShape' 'Portrait'; Refresh-Library }
NAdd { Start-Sleep -Milliseconds 500 }
NAdd { }

# ---------- privacy
NAdd { $txt = NConsole; NCheck 'the key never appeared in the CONSOLE' (-not $txt.Contains($GoodKey) -and -not $txt.Contains('WRONGKEY123456'))
      $leak = 0; foreach ($f in (Get-ChildItem $script:HubDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'steamgriddb.key' -and $_.Extension -in '.json', '.jsonl', '.log', '.txt', '.bak' })) { if ([IO.File]::ReadAllText($f.FullName).Contains($GoodKey)) { $leak++ } }
      NCheck 'the key is not in the config, history or logs' ($leak -eq 0)
      NCheck 'no key text on the main window or any dialog' (-not (Screen-Has $GoodKey)) }
NAdd { NLog "ART RESULT: $($script:NPass) passed, $($script:NFail) failed"; $script:Window.Close() }

$script:NDrv = New-Object Windows.Threading.DispatcherTimer
$script:NDrv.Interval = [TimeSpan]::FromMilliseconds(250)
$script:NTotal = 0
$script:NDrv.Add_Tick({
    try {
        if (-not $script:Window.IsLoaded) { return }
        $script:NTotal++
        if ($script:NTotal -gt 2400) { NLog 'FAIL  global timeout'; $script:Window.Close(); return }
        if ($script:NSteps.Count -eq 0) { return }
        $s = $script:NSteps[0]
        if ($s -is [hashtable]) {
            $ok = $false; try { $ok = [bool](& $s.Wait) } catch {}
            if ($ok) { $script:NSteps.RemoveAt(0) }
            else { $s.N++; if ($s.N -gt $s.Max) { NCheck "timeout waiting for: $($s.What)" $false; $script:NSteps.RemoveAt(0) } }
            return
        }
        $script:NSteps.RemoveAt(0)
        & $s
    } catch { NLog "  FAIL  step threw: $($_.Exception.Message)" }
})
$script:NDrv.Start()
