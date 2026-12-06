# Dot-sourced by the nav-test copy of the hub, right before the window is shown (so $script: = the hub's script scope).
# Release 1.1 (game grid). A timer injects the same events the controller timer produces (Handle-MainEvent) and real WPF key / mouse events.
$script:NavLog = "$env:PGH_TEST_ROOT\_out\key-checks.txt"
Set-Content -LiteralPath $script:NavLog -Value '' -Encoding ASCII
$script:NPass = 0; $script:NFail = 0
function NCheck([string]$name, $cond) { if ($cond) { $script:NPass++; Add-Content -LiteralPath $script:NavLog -Value "  PASS  $name" } else { $script:NFail++; Add-Content -LiteralPath $script:NavLog -Value "  FAIL  $name" } }
function NEv([string]$e) { Handle-MainEvent $e }
function NKey([string]$k) {
    $w = $script:Window
    $src = [System.Windows.PresentationSource]::FromVisual($w)
    $ke = New-Object System.Windows.Input.KeyEventArgs([System.Windows.Input.Keyboard]::PrimaryDevice, $src, 0, ([Enum]::Parse([System.Windows.Input.Key], $k)))
    $ke.RoutedEvent = [System.Windows.Input.Keyboard]::PreviewKeyDownEvent
    $w.RaiseEvent($ke)
    return $ke.Handled
}
function NPost([scriptblock]$sb) { $script:NPostQ = $sb; [void][System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ & $script:NPostQ }) }
function NConsole { return (New-Object System.Windows.Documents.TextRange($script:ConsoleOutput.Document.ContentStart, $script:ConsoleOutput.Document.ContentEnd)).Text }
function NIndexOf([string]$name) { for ($i = 0; $i -lt $script:Games.Count; $i++) { if ($script:Games[$i].Name -eq $name) { return $i } }; return -1 }
function NWait([scriptblock]$cond, [int]$max, [string]$what) { return @{ Wait = $cond; Max = $max; What = $what; N = 0 } }
function NSel { return $script:GameList.SelectedIndex }
function NMouse([string]$kind, [int]$idx) {
    $c = $script:GameList.ItemContainerGenerator.ContainerFromIndex($idx)
    $e = New-Object System.Windows.Input.MouseButtonEventArgs([System.Windows.Input.Mouse]::PrimaryDevice, 0, $(if ($kind -eq 'Right') { [System.Windows.Input.MouseButton]::Right } else { [System.Windows.Input.MouseButton]::Left }))
    if ($kind -eq 'Right') { $e.RoutedEvent = [System.Windows.UIElement]::PreviewMouseRightButtonDownEvent } else { $e.RoutedEvent = [System.Windows.Controls.Control]::MouseDoubleClickEvent }
    $e.Source = $c
    $script:GameList.RaiseEvent($e)
}

$script:NSteps = New-Object System.Collections.ArrayList
function NAdd($s) { [void]$script:NSteps.Add($s) }

function Top { return $script:DlgStack[$script:DlgStack.Count - 1] }
function KeyIds { return @((Top).DMsgScroll.Content.Children | Where-Object { $_.Tag } | ForEach-Object { [string]$_.Tag }) }
function Ev([string]$e) { $t = Top; & $t.OnEvent $t $e }
$script:Src = [IO.File]::ReadAllText((Join-Path $script:HubDir 'Portable Game Hub.ps1'))
function Closed { return (NWait { $script:DlgStack.Count -eq 0 } 30 'KEY closes') }
function Opened { return (NWait { $script:DlgStack.Count -eq 1 -and (Top).DTitle.Text -eq 'Key' } 40 'KEY opens') }

NAdd (NWait { (@($script:Games | Where-Object { $_.ModeText -eq 'SCANNING...' }).Count -eq 0) -and $script:Games.Count -ge 8 } 80 'background exe scan finishes')

# ---- nothing in the code may be missing from the list
NAdd {
    $tpl = [regex]::Match($script:Src, '(?s)<ListBox\.ItemTemplate>(.*?)</ListBox\.ItemTemplate>').Groups[1].Value
    $vis = @([regex]::Matches($tpl, 'Visibility="\{Binding (\w+)\}"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
    NCheck "tile template has no hand-written badge (only art / placeholder layers: $($vis -join ','))" (($vis -join ',') -eq 'HasArt,NoArt' -and $tpl.Contains('@@BADGES@@'))
    $literal = @([regex]::Matches($tpl, '<TextBlock Text="([^{"][^"]*)"') | ForEach-Object { $_.Groups[1].Value })
    NCheck "tile template draws no literal mark ($($literal -join ','))" ($literal.Count -eq 0)
    $slots = @($script:BadgeSlots.Keys); $used = @($script:BadgeDefs | Where-Object { $_.Where -eq 'tile' } | ForEach-Object { $_.Slot })
    NCheck 'every badge slot has an entry in the list, and the reverse' (@($slots | Where-Object { $_ -notin $used }).Count -eq 0 -and @($used | Where-Object { $_ -notin $slots }).Count -eq 0)
    $ids = @([regex]::Matches($script:Src, "Get-Badge(?:Tip)? '([\w-]+)'|\`$s?id = '([\w-]+)'") | ForEach-Object { $_.Groups[1].Value + $_.Groups[2].Value } | Sort-Object -Unique)
    $missing = @($ids | Where-Object { $_ -notin @($script:BadgeDefs | ForEach-Object { $_.Id }) })
    NCheck "every badge id used by the code exists ($($ids.Count) ids; missing: $($missing -join ','))" ($ids.Count -ge 8 -and $missing.Count -eq 0)
    $libSrc = [regex]::Match($script:Src, '(?s)function Get-GameLibrary.*?\r?\n\}').Value
    $modes = @([regex]::Matches($libSrc, '\$mode = ["'']([^"''\r\n]+)["'']') | ForEach-Object { $_.Groups[1].Value -replace '\$\(\$cands\.Count\)', '3' })
    $bad = @($modes | Where-Object { -not (Get-ModeChip $_).Id })
    NCheck "every game state the library can set has a chip entry ($($modes.Count) states; missing: $($bad -join ','))" ($modes.Count -ge 5 -and $bad.Count -eq 0)
    $st = @([regex]::Matches($script:Src, "(?:Set-ArtStatus \S+|\.Status = |ArtStatus'\] = )\s*'(\w+)'") | ForEach-Object { $_.Groups[1].Value }) + 'nomatch', 'ambiguous', 'noart'
    $bad = @($st | Sort-Object -Unique | Where-Object { $_ -notin 'ok', 'reset', 'match', 'none' -and -not (Get-ArtStatusText $_) })
    NCheck "every art status that is shown has an entry (missing: $($bad -join ','))" ($bad.Count -eq 0)
    $foot = @([regex]::Matches($script:Src, "'((?:SAFE TO|DO NOT) UNPLUG[^'\r\n]*)'") | ForEach-Object { $_.Groups[1].Value })
    $bad = @($foot | Where-Object { $x = $_; -not ($script:BadgeDefs | Where-Object { $_.Where -eq 'footer' -and $x -match $_.Match }) })
    NCheck 'every footer indicator has an entry' ($foot.Count -ge 2 -and $bad.Count -eq 0)
    $chipText = @('inside game folder', 'not managed', 'detected on first PLAY', 'Junction', 'Copy + sync', 'Junction + Copy + sync', 'Junction (2 folders) - confirm on first PLAY') | ForEach-Object { (Get-SaveChip "Save: $_").Text }
    $known = @($script:BadgeDefs | Where-Object { $_.Where -eq 'save' } | ForEach-Object { $_.Text })
    $bad = @($chipText | ForEach-Object { $_ -split '\s{2}-\s{2}|\s{2}' } | Where-Object { ($_ -replace '^x\d+$', 'x2') -notin $known })
    NCheck "every part of every save chip is in the list (missing: $($bad -join ','))" ($bad.Count -eq 0)
    $ring = [regex]::Match($script:Src, '(?s)<Style x:Key="TileItem".*?</Style>\s*<Style TargetType="ListBox">').Value
    $colours = @([regex]::Matches($ring, 'Property="BorderBrush" Value="(#\w+)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $bad = @($colours | Where-Object { $_ -notin @($script:BadgeDefs | Where-Object { $_.Where -eq 'outline' } | ForEach-Object { $_.Color }) })
    NCheck "every tile outline colour is explained ($($colours -join ','))" ($colours.Count -ge 2 -and $bad.Count -eq 0)
}

# ---- tiles carry the list's marks and tooltips
NAdd {
    $items = @($script:AllGames)
    $marks = @($script:BadgeDefs | Where-Object { $_.Where -eq 'tile' } | ForEach-Object { $_.Symbol })
    NCheck 'every save mark on a tile is from the list, with its meaning as tooltip' (@($items | Where-Object { $_.SaveBadge }).Count -gt 0 -and @($items | Where-Object { $_.SaveBadge -and ($_.SaveBadge -notin $marks -or $_.SaveTip -notmatch ':') }).Count -eq 0)
    NCheck 'warning tiles have a tooltip saying why' (@($items | Where-Object { $_.WarnVis -eq 'Visible' }).Count -gt 0 -and @($items | Where-Object { $_.WarnVis -eq 'Visible' -and -not $_.WarnTip }).Count -eq 0)
}

# ---- the screen: chip, F1, MENU, scrolling, closing
NAdd { $script:HintChips['Key'].RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
NAdd (Opened)
NAdd {
    $ids = KeyIds; $miss = @($script:BadgeDefs | Where-Object { $_.Id -notin $ids } | ForEach-Object { $_.Id })
    NCheck "the KEY shows every entry ($($script:BadgeDefs.Count); missing: $($miss -join ','))" ($miss.Count -eq 0)
    NCheck 'the KEY lists every header button' (@($script:HintDefs | Where-Object { "button-$($_.Id)" -notin $ids }).Count -eq 0)
    NCheck 'the KEY is longer than the screen, so it scrolls' ((Top).DMsgScroll.ScrollableHeight -gt 0)
}
NAdd { $c = Top; $c.W.UpdateLayout(); $root = $c.W.Content; $pt = $c.DHint.TransformToAncestor($c.W).Transform((New-Object System.Windows.Point(0, $c.DHint.ActualHeight)))
    NCheck 'the hint line is fully inside the live KEY window' ($pt.Y -le $c.W.ActualHeight -and $c.W.ActualHeight -lt $c.W.MaxHeight) }
NAdd { Ev 'Down'; Ev 'Down' }
NAdd { $script:Off = (Top).DMsgScroll.VerticalOffset; NCheck 'D-pad Down scrolls' ($script:Off -gt 0); Ev 'Up' }
NAdd { NCheck 'D-pad Up scrolls back' ((Top).DMsgScroll.VerticalOffset -lt $script:Off); Ev 'RB' }
NAdd { NCheck 'RB pages down' ((Top).DMsgScroll.VerticalOffset -gt $script:Off); Ev 'LB'; Ev 'B' }
NAdd (Closed)
NAdd { NCheck 'B closes the KEY, app stays open' ($script:Window.IsVisible); NPost { [void](NKey 'F1') } }
NAdd (Opened)
NAdd {
    $w = (Top).W; $src = [System.Windows.PresentationSource]::FromVisual($w)
    foreach ($k in 'Down', 'Escape') { $ke = New-Object System.Windows.Input.KeyEventArgs([System.Windows.Input.Keyboard]::PrimaryDevice, $src, 0, [System.Windows.Input.Key]::$k); $ke.RoutedEvent = [System.Windows.Input.Keyboard]::PreviewKeyDownEvent; $w.RaiseEvent($ke) }
}
NAdd (Closed)
NAdd { NPost { NEv 'Start' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'MENU opens')
NAdd { $t = Top; $t.DList.SelectedIndex = 15; NCheck 'MENU has a KEY row' ([string]$t.DList.Items[15].Content -like 'KEY*'); NPost { Ev 'A' } }
NAdd (Opened)
NAdd { (Top).W.FindName('DBack').RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
NAdd (Closed)

# ---- screenshots. The dialog is laid out at the size and scale it would have on each screen, then rendered.
function Shot([double]$sw, [double]$sh, [string]$name, [int]$page = 0) {
    $c = Top; $sc = Get-UiScale $sw ($sh - 40)
    $w = [Math]::Round([Math]::Min($sw * 0.96, 1440 * $sc)); $h = [Math]::Round(($sh - 40) * 0.95)
    # lay out in design units, then render at the screen's UI scale through the bitmap DPI
    $el = $c.DFrame; $el.LayoutTransform = $null
    $c.DMsgScroll.MaxHeight = $h / $sc - 290
    $size = New-Object System.Windows.Size(($w / $sc), ($h / $sc))
    $el.Measure($size); $el.Arrange((New-Object System.Windows.Rect($size))); $el.UpdateLayout()
    $c.DMsgScroll.ScrollToVerticalOffset($page * $c.DMsgScroll.ViewportHeight * 0.95); $el.UpdateLayout()
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]$w, [int][Math]::Round($el.ActualHeight * $sc), (96 * $sc), (96 * $sc), [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($el)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder; $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create("$env:PGH_TEST_ROOT\_shots\$name.png"); $enc.Save($fs); $fs.Close()
}
NAdd { NPost { Show-KeyScreen } }
NAdd (Opened)
NAdd { Shot 1920 1080 'key-1080p' }
NAdd { Shot 3840 2160 'key-4k' }
NAdd { Shot 1920 1080 'key-1080p-page2' 1 }
NAdd { Shot 1920 1080 'key-1080p-page3' 2 }
NAdd { Shot 1920 1080 'key-1080p-page4' 3 }
NAdd { Ev 'B' }
NAdd (Closed)
NAdd { $s = "KEY RESULT: $($script:NPass) passed, $($script:NFail) failed"; Add-Content -LiteralPath $script:NavLog -Value $s; $script:Window.Close() }
$script:NDrv = New-Object Windows.Threading.DispatcherTimer
$script:NDrv.Interval = [TimeSpan]::FromMilliseconds(220)
$script:NTotal = 0
$script:NDrv.Add_Tick({
    try {
        if (-not $script:Window.IsLoaded) { return }
        $script:NTotal++
        if ($script:NTotal -gt 1200) { Add-Content -LiteralPath $script:NavLog -Value 'FAIL  global timeout'; $script:Window.Close(); return }
        if ($script:NSteps.Count -eq 0) { return }
        $s = $script:NSteps[0]
        if ($s -is [hashtable]) {
            if (& $s.Wait) { $script:NSteps.RemoveAt(0) }
            else { $s.N++; if ($s.N -gt $s.Max) { NCheck "timeout waiting for: $($s.What)" $false; $script:NSteps.RemoveAt(0) } }
            return
        }
        $script:NSteps.RemoveAt(0)
        & $s
    } catch { Add-Content -LiteralPath $script:NavLog -Value "  FAIL  step threw: $($_.Exception.Message)" }
})
$script:NDrv.Start()
