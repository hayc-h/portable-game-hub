# Dot-sourced by a copy of the hub: renders HOME / CONSOLE at several window sizes and the new screens, and checks nothing is clipped.
$script:CapDir = "$env:PGH_TEST_ROOT\_shots\scale"
New-Item -ItemType Directory -Force $script:CapDir | Out-Null
$script:CapLog = "$env:PGH_TEST_ROOT\_out\scale-log.txt"
Set-Content -LiteralPath $script:CapLog -Value '' -Encoding ASCII
function CLog([string]$m) { Add-Content -LiteralPath $script:CapLog -Value $m }
function Snap($visual, [string]$name) {
    $w = [int][Math]::Ceiling($visual.ActualWidth); $h = [int][Math]::Ceiling($visual.ActualHeight)
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($visual)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create((Join-Path $script:CapDir "$name.png")); $enc.Save($fs); $fs.Close()
    CLog "saved $name.png (${w}x${h})"
}
function CPost([scriptblock]$sb) { $script:CPostQ = $sb; [void][System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ & $script:CPostQ }) }
function CIndex([string]$name) { for ($i = 0; $i -lt $script:Games.Count; $i++) { if ($script:Games[$i].Name -eq $name) { return $i } }; return -1 }
function CWait([scriptblock]$cond, [int]$max) { return @{ Wait = $cond; Max = $max; N = 0 } }
function CTop { return $script:DlgStack[$script:DlgStack.Count - 1] }
$script:CSteps = New-Object System.Collections.ArrayList
function CAdd($s) { [void]$script:CSteps.Add($s) }

# every element must lie inside the window (except content that lives in a ScrollViewer, which scrolls by design)
function Test-Clip([string]$tag) {
    $host_ = $script:ScaleHost; $bad = @()
    $stack = New-Object System.Collections.Stack; $stack.Push(@($script:Window.Content, $false))
    while ($stack.Count -gt 0) {
        $pair = $stack.Pop(); $v = $pair[0]; $inScroll = $pair[1]
        if ($v -isnot [System.Windows.Media.Visual]) { continue }
        $isScroll = ($v -is [System.Windows.Controls.ScrollViewer])
        if (($v -is [System.Windows.FrameworkElement]) -and $v.ActualWidth -gt 0 -and $v.IsVisible -and -not $inScroll -and (($v -is [System.Windows.Controls.TextBlock]) -or ($v -is [System.Windows.Controls.Button]))) {
            try {
                $r = $v.TransformToAncestor($host_).TransformBounds((New-Object System.Windows.Rect(0, 0, $v.ActualWidth, $v.ActualHeight)))
                if ($r.Left -lt -1 -or $r.Top -lt -1 -or $r.Right -gt $host_.ActualWidth + 1 -or $r.Bottom -gt $host_.ActualHeight + 1) { $bad += "$($v.GetType().Name)[$($v.Name)$($v.Text)$($v.Content)] $([int]$r.Left),$([int]$r.Top)-$([int]$r.Right),$([int]$r.Bottom)" }
            } catch {}
        }
        $n = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($v)
        for ($i = 0; $i -lt $n; $i++) { $stack.Push(@([System.Windows.Media.VisualTreeHelper]::GetChild($v, $i), ($inScroll -or $isScroll))) }
    }
    $sc = $script:RootScale.ScaleX
    CLog ("CLIP {0}: window {1}x{2} scale {3:N2} -> {4} element(s) outside the window{5}" -f $tag, [int]$host_.ActualWidth, [int]$host_.ActualHeight, $sc, $bad.Count, $(if ($bad.Count) { ': ' + ($bad | Select-Object -First 4) -join ' | ' } else { '' }))
}
function Find-Scrolls { $out = @(); $st = New-Object System.Collections.Stack; $st.Push($script:Window.Content)
    while ($st.Count -gt 0) { $v = $st.Pop(); if ($v -isnot [System.Windows.Media.Visual]) { continue }; if ($v -is [System.Windows.Controls.ScrollViewer]) { $out += $v }
        $n = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($v); for ($i = 0; $i -lt $n; $i++) { $st.Push([System.Windows.Media.VisualTreeHelper]::GetChild($v, $i)) } }
    return $out }

# sample data so the screenshots show favourites, recently played, play time
CAdd {
    [void](Set-GameField 'Inkwell' 'Fav' $true); Mark-Played 'Inkwell' ([datetime]::Now.AddHours(-3)); Add-PlayTime 'Inkwell' 7500
    Mark-Played 'Brawlforce' ([datetime]::Now.AddDays(-1)); Add-PlayTime 'Brawlforce' 2400
    $bk = Join-Path $script:BackupRoot 'Inkwell'
    foreach ($d in @('20261201-201500-local-Saves', '20261203-093000-portable-before-sync', '20261205-221000-pre-restore')) { $p = Join-Path $bk $d; [void][IO.Directory]::CreateDirectory($p); [IO.File]::WriteAllText("$p\save.dat", ('x' * 4000)); [IO.File]::WriteAllText("$p\opts.ini", 'a=b') }
    Add-Type -AssemblyName System.Drawing; $bmp = New-Object System.Drawing.Bitmap(320, 180); $g2 = [System.Drawing.Graphics]::FromImage($bmp); $g2.Clear([System.Drawing.Color]::FromArgb(255, 140, 40, 70)); $g2.FillEllipse([System.Drawing.Brushes]::Gold, 100, 30, 120, 120); $g2.Dispose(); $cv = "$env:PGH_TEST_ROOT\cover-demo.png"; $bmp.Save($cv, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose(); [void](Import-Cover 'Brawlforce' $cv)
    Refresh-Library; $script:GameList.SelectedIndex = (CIndex 'Inkwell')
}
CAdd (CWait { $script:PlayButton.IsEnabled } 60)
CAdd { $script:Window.WindowState = 'Normal'; $script:Window.Left = 0; $script:Window.Top = 0 }
$sizes = @(@(1280, 720), @(1366, 768), @(1600, 900), @(1920, 1080), @(2560, 1440), @(3840, 2160), @(3440, 1440), @(1024, 768), @(1280, 1024))
foreach ($s in $sizes) {
    $w = $s[0]; $h = $s[1]
    CAdd ([scriptblock]::Create("`$script:Window.Width = $w; `$script:Window.Height = $h"))
    CAdd { Start-Sleep -Milliseconds 700 }
    CAdd ([scriptblock]::Create("Snap `$script:Window 'scale-home-${w}x${h}'; Test-Clip 'HOME ${w}x${h}'"))
}
CAdd { $script:Window.Width = 1280; $script:Window.Height = 720; Start-Sleep -Milliseconds 500 }
CAdd { $script:MainTabs.SelectedIndex = 1; Start-Sleep -Milliseconds 500 }
CAdd { Snap $script:Window 'scale-console-1280x720'; Test-Clip 'CONSOLE 1280x720'; $script:MainTabs.SelectedIndex = 0 }
CAdd { foreach ($sv in (Find-Scrolls)) { CLog ("scroll viewer {0}x{1} scrollable height {2:N0}" -f [int]$sv.ActualWidth, [int]$sv.ActualHeight, $sv.ScrollableHeight) } }
CAdd { $script:Window.Width = 1920; $script:Window.Height = 1080; Start-Sleep -Milliseconds 500 }
CAdd { foreach ($sv in (Find-Scrolls)) { CLog ("1080p scroll viewer {0}x{1} scrollable height {2:N0}" -f [int]$sv.ActualWidth, [int]$sv.ActualHeight, $sv.ScrollableHeight) } }
CAdd { $n = 0; while ((Step-ImgLoad) -and $n++ -lt 400) {}; $script:ImgLastApply = [datetime]::MinValue; Flush-Images; Start-Sleep -Milliseconds 300; $b = $script:AllGames | ? { $_.Name -eq 'Brawlforce' }; Add-Content "$env:PGH_TEST_ROOT\_out\img-diag.txt" ("cover=[$($b.Cover)] exe=[$($b.Exe)] cache=$($script:ImgCache.Count) iconSrc=$($null -ne $b.IconSrc) queue=$($script:ImgQueue.Count) file=[$(Get-ImageFile $b)]") }
CAdd { try { $sel = $script:GameList.SelectedIndex; $script:GameList.ItemsSource = $null; $script:GameList.ItemsSource = $script:Games; $script:GameList.SelectedIndex = $sel; $script:GameList.UpdateLayout(); Add-Content "$env:PGH_TEST_ROOT\_out\img-diag.txt" 'reassign ok' } catch { Add-Content "$env:PGH_TEST_ROOT\_out\img-diag.txt" ('manual refresh threw ' + $_.Exception.Message) } }
CAdd { }
CAdd { }
CAdd { function Find-Img($o) { if ($o -is [System.Windows.Controls.Image]) { return $o }; for ($i = 0; $i -lt [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($o); $i++) { $r = Find-Img ([System.Windows.Media.VisualTreeHelper]::GetChild($o, $i)); if ($r) { return $r } }; return $null }; $c = $script:GameList.ItemContainerGenerator.ContainerFromIndex(0); $im = Find-Img $c; Add-Content "$env:PGH_TEST_ROOT\_out\img-diag.txt" ('visual image: src=' + ($null -ne $im.Source) + ' size=' + $im.ActualWidth + 'x' + $im.ActualHeight + ' item0=' + $script:Games[0].Name + ' same=' + [object]::ReferenceEquals($script:Games[0], ($script:AllGames | ? { $_.Name -eq $script:Games[0].Name })) + ' itemIcon=' + ($null -ne $script:Games[0].IconSrc)) }
CAdd { $script:GameList.SelectedIndex = 7 }
CAdd { Start-Sleep -Milliseconds 500 }
CAdd { Snap $script:Window 'home-grid-selection-1920x1080' }
CAdd { $script:GameList.SelectedIndex = $script:Games.Count - 1 }
CAdd { Start-Sleep -Milliseconds 600 }
CAdd { Snap $script:Window 'home-grid-last-tile-scrolled-1920x1080'; Test-Clip 'HOME last tile 1920x1080' }
CAdd { $script:GameList.SelectedIndex = (CIndex 'Inkwell') }
CAdd { CPost { Show-GameOptions } }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { Start-Sleep -Milliseconds 600 }
CAdd { Snap $script:Window 'home-options-panel-open-1920x1080' }
CAdd { Snap (CTop).W 'options-panel-only' }
CAdd { $t = CTop; & $t.OnEvent $t 'B' }
CAdd (CWait { $script:DlgStack.Count -eq 0 } 40)
# new screens
CAdd { CPost { Show-RestoreScreen } }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { Start-Sleep -Milliseconds 800 }
CAdd { Snap (CTop).W 'screen-restore-backup' }
CAdd { CPost { $t = CTop; & $t.OnEvent $t 'A' } }
CAdd (CWait { $script:DlgStack.Count -eq 2 } 40)
CAdd { Start-Sleep -Milliseconds 500 }
CAdd { Snap (CTop).W 'screen-restore-confirm' }
CAdd { $t = CTop; & $t.OnEvent $t 'B' }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { $t = CTop; & $t.OnEvent $t 'B' }
CAdd (CWait { $script:DlgStack.Count -eq 0 } 40)
CAdd { CPost { Show-MoreMenu } }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { Start-Sleep -Milliseconds 500 }
CAdd { Snap (CTop).W 'screen-more-menu' }
CAdd { $t = CTop; & $t.OnEvent $t 'B' }
CAdd (CWait { $script:DlgStack.Count -eq 0 } 40)
CAdd { CPost { Show-LaunchOptions } }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { Start-Sleep -Milliseconds 500 }
CAdd { Snap (CTop).W 'screen-launch-options' }
CAdd { $t = CTop; & $t.OnEvent $t 'B' }
CAdd (CWait { $script:DlgStack.Count -eq 0 } 40)
CAdd { CPost { Show-SettingsMenu } }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { Start-Sleep -Milliseconds 500 }
CAdd { Snap (CTop).W 'screen-settings' }
CAdd { $t = CTop; & $t.OnEvent $t 'B' }
CAdd (CWait { $script:DlgStack.Count -eq 0 } 40)
CAdd { CPost { Show-ControllerTest } }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { Start-Sleep -Milliseconds 600 }
CAdd { Snap (CTop).W 'screen-controller-test' }
CAdd { $t = CTop; & $t.OnEvent $t 'Start' }
CAdd (CWait { $script:DlgStack.Count -eq 0 } 40)
CAdd { CPost { Show-NotSafeMessage } }
CAdd (CWait { $script:DlgStack.Count -eq 1 } 40)
CAdd { Start-Sleep -Milliseconds 500 }
CAdd { Snap (CTop).W 'screen-not-safe-to-close' }
CAdd { $t = CTop; & $t.OnEvent $t 'A' }
CAdd (CWait { $script:DlgStack.Count -eq 0 } 40)
CAdd { CLog 'SCALE DONE'; $script:Window.Close() }

$script:CDrv = New-Object Windows.Threading.DispatcherTimer
$script:CDrv.Interval = [TimeSpan]::FromMilliseconds(250)
$script:CTotal = 0
$script:CDrv.Add_Tick({
    try {
        if (-not $script:Window.IsLoaded) { return }
        $script:CTotal++
        if ($script:CTotal -gt 900) { CLog 'global timeout'; $script:Window.Close(); return }
        if ($script:CSteps.Count -eq 0) { return }
        $s = $script:CSteps[0]
        if ($s -is [hashtable]) { if (& $s.Wait) { $script:CSteps.RemoveAt(0) } else { $s.N++; if ($s.N -gt $s.Max) { CLog "wait timed out: $($s.Wait)"; $script:CSteps.RemoveAt(0) } }; return }
        $script:CSteps.RemoveAt(0)
        & $s
    } catch { CLog "step threw: $($_.Exception.Message)" }
})
$script:CDrv.Start()
