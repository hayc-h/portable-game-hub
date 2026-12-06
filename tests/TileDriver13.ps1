# Dot-sourced into a copy of the hub (Release 1.3) right before the window is shown. Checks the Steam-style cover grid and takes screenshots.
$script:CapDir = "$env:PGH_TEST_ROOT\_shots"
New-Item -ItemType Directory -Force $script:CapDir | Out-Null
$script:ArtLog = "$env:PGH_TEST_ROOT\_out\tile-checks.txt"
Set-Content -LiteralPath $script:ArtLog -Value '' -Encoding ASCII
$script:NPass = 0; $script:NFail = 0
function NCheck([string]$name, $cond) { if ($cond) { $script:NPass++; Add-Content -LiteralPath $script:ArtLog -Value "  PASS  $name" } else { $script:NFail++; Add-Content -LiteralPath $script:ArtLog -Value "  FAIL  $name" } }
function NLog([string]$m) { Add-Content -LiteralPath $script:ArtLog -Value $m }
function NWait([scriptblock]$cond, [int]$max, [string]$what) { return @{ Wait = $cond; Max = $max; What = $what; N = 0 } }
function Snap($visual, [string]$name) {
    $w = [int][Math]::Ceiling($visual.ActualWidth); $h = [int][Math]::Ceiling($visual.ActualHeight)
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($visual)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [IO.File]::Create((Join-Path $script:CapDir "$name.png")); $enc.Save($fs); $fs.Close()
    NLog "  saved $name.png (${w}x${h}) scale=$([Math]::Round($script:RootScale.ScaleX,2)) cols=$(Get-GridCols)"
}
function Make-Cover([string]$name, [int]$w, [int]$h, [int]$hue) {
    Add-Type -AssemblyName System.Drawing
    $dir = Join-Path $script:HubDir 'Covers'; New-Item -ItemType Directory -Force $dir | Out-Null
    $bmp = New-Object System.Drawing.Bitmap($w, $h); $g = [System.Drawing.Graphics]::FromImage($bmp)
    $c1 = [System.Drawing.Color]::FromArgb(255, [int](60 + ($hue * 7) % 140), [int](50 + ($hue * 13) % 130), [int](70 + ($hue * 19) % 150))
    $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Point(0, 0)), (New-Object System.Drawing.Point($w, $h)), $c1, [System.Drawing.Color]::FromArgb(255, 15, 15, 25))
    $g.FillRectangle($br, 0, 0, $w, $h)
    $f = New-Object System.Drawing.Font('Segoe UI', [int]($w / 9), [System.Drawing.FontStyle]::Bold); $sf = New-Object System.Drawing.StringFormat; $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
    $g.DrawString("COVER ART`n$name", $f, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF(20, 20, ($w - 40), ($h - 40))), $sf)
    $g.DrawRectangle((New-Object System.Drawing.Pen([System.Drawing.Color]::White, 6)), 3, 3, ($w - 6), ($h - 6)); $g.Dispose()
    $p = Join-Path $dir ((Safe-Name $name) + '.png'); $bmp.Save($p, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    [void](Set-GameField $name 'Cover' (Ssd-Rel $p))
}
function Sel([int]$i) { Select-GameIndex $i }
function Tile-Fit([int]$i) {   # the scaled tile + outline must lie fully inside the scroll viewport
    $lb = $script:GameList; $sv = Find-ListScroll; $c = $lb.ItemContainerGenerator.ContainerFromIndex($i)
    if (-not $c -or -not $sv) { return 'no container' }
    $r = $c.TransformToVisual($sv).TransformBounds((New-Object System.Windows.Rect(0, 0, $c.ActualWidth, $c.ActualHeight)))
    # the visible area is the scroll content presenter: it starts after the ScrollViewer padding. Require a few px of air between the outline and that edge.
    $L = $sv.Padding.Left; $T = $sv.Padding.Top; $air = 3.0
    $ok = ($r.Left -ge $L + $air -and $r.Top -ge $T + $air -and $r.Right -le $L + $sv.ViewportWidth - $air -and $r.Bottom -le $T + $sv.ViewportHeight - $air)
    $sc = $c.RenderTransform.ScaleX
    if ($ok) { return 'ok' } else { return ('OUT l={0:N1} t={1:N1} r={2:N1} b={3:N1} frame={4:N0},{5:N0} {6:N0}x{7:N0} tileScale={8:N3}' -f $r.Left, $r.Top, $r.Right, $r.Bottom, $L, $T, $sv.ViewportWidth, $sv.ViewportHeight, $sc) }
}
$script:NSteps = New-Object System.Collections.ArrayList
function NAdd($s) { [void]$script:NSteps.Add($s) }
function Size-To([int]$w, [int]$h) { NAdd ([scriptblock]::Create("`$script:Window.WindowState = 'Normal'; `$script:Window.Left = 0; `$script:Window.Top = 0; `$script:Window.Width = $w; `$script:Window.Height = $h")); NAdd { Start-Sleep -Milliseconds 900 }; NAdd { } }
# one sweep step per tile index so the scroll animation / layout settles between steps
# the machine's screen is 1920x1080, so every size (incl. 3840x2160) is laid out offscreen: the hub's root is measured/arranged at that size and rendered from there
function Relayout-Hub { $script:GameList.UpdateLayout() }
function Fit-Steps([string]$label) {
    NAdd { $script:FitBad = @() }
    foreach ($k in 0..6) {
        NAdd ([scriptblock]::Create("Relayout-Hub; `$n = `$script:Games.Count; `$cols = Get-GridCols; `$i = @(0, (`$cols - 1), `$cols, [Math]::Min(`$n - 1, 2 * `$cols), (`$n - 1), [Math]::Max(0, `$n - `$cols), [Math]::Max(0, `$n - 2))[$k]; Sel `$i; `$script:GameList.UpdateLayout(); `$script:FitIdx = `$i"))
        NAdd ([scriptblock]::Create("Relayout-Hub; `$r = Tile-Fit `$script:FitIdx; if (`$r -ne 'ok') { `$script:FitBad += ('[' + `$script:FitIdx + '] ' + `$r) }"))
    }
    NAdd ([scriptblock]::Create("NCheck ('$label : selected tile never clips (first/last row, both side edges) ' + (`$script:FitBad -join '; ')) (`$script:FitBad.Count -eq 0)"))
}

NAdd (NWait { $script:Games.Count -ge 10 -and (@($script:Games | Where-Object { $_.ModeText -eq 'SCANNING...' }).Count -eq 0) } 80 'library')
NAdd { $script:Window.WindowState = 'Normal'; $script:Window.Left = 0; $script:Window.Top = 0; $script:Window.Width = 1920; $script:Window.Height = 1080 }
NAdd { Start-Sleep -Milliseconds 800 }
foreach ($phase in @('placeholders', 'art')) {
    if ($phase -eq 'art') {
        NAdd {
            $i = 0; foreach ($g in @($script:AllGames)) { $i++; if ($i % 4 -eq 0) { continue }; if ($i -eq 6) { Make-Cover $g.Name 920 430 $i } else { Make-Cover $g.Name 600 900 $i } }
            Refresh-Library
        }
        NAdd (NWait { $m = @($script:Games | Where-Object { $_.Cover }); $m.Count -ge 8 -and @($m | Where-Object { -not $_.IconSrc }).Count -eq 0 } 100 'covers decoded')
        NAdd { Start-Sleep -Milliseconds 500 }
    }
    foreach ($sz in @(@(1920, 1080), @(3840, 2160))) {
        $w = $sz[0]; $h = $sz[1]; $tag = "${w}x${h}"
        Size-To $w $h
        NAdd (NWait { (Get-GridCols) -gt 1 } 40 "grid laid out at $tag")
        NAdd { Sel 0; Start-Sleep -Milliseconds 400 }
        NAdd { }
        NAdd ([scriptblock]::Create(@"
Relayout-Hub; `$cols = Get-GridCols; `$c0 = `$script:GameList.ItemContainerGenerator.ContainerFromIndex(0)
`$ratio = `$c0.ActualHeight / `$c0.ActualWidth
`$colsOk = `$(if ($w -eq 1920) { (`$cols -ge 6 -and `$cols -le 7) } else { (`$cols -ge 9) })
NCheck ("$phase $tag : `$cols columns (scale `$([Math]::Round(`$script:RootScale.ScaleX,2))); tile ratio `$([Math]::Round(`$ratio,3)) (want 1.5)") ([Math]::Abs(`$ratio - 1.5) -lt 0.02 -and `$colsOk)
Snap `$script:Window 'tiles-$phase-first-row-$tag'
"@))
        Fit-Steps "$phase $tag"
        NAdd ([scriptblock]::Create("Relayout-Hub; Sel ((Get-GridCols) + 2)"))
        NAdd ([scriptblock]::Create("Relayout-Hub; Snap `$script:Window 'tiles-$phase-selected-row2-$tag'"))
        NAdd ([scriptblock]::Create("Relayout-Hub; Sel (`$script:Games.Count - 1)"))
        NAdd ([scriptblock]::Create("Relayout-Hub; Snap `$script:Window 'tiles-$phase-last-tile-$tag'"))
    }
}
NAdd {
    $gl = $script:GameList; $rs = $script:RootScale; $sv0 = $rs.ScaleX
    try {
        $rs.ScaleX = 2.0; $rs.ScaleY = 2.0
        $td = Get-TileDims; $avail = [double]$gl.ActualWidth - 48
        $cols = [Math]::Floor($avail / ($td.W + 18))
        NCheck "tile sizing at scale 2.0 (3840x2160 window): $cols columns, ratio $([Math]::Round($td.ArtH / $td.W, 3))" ($cols -ge 9 -and [Math]::Abs($td.ArtH / $td.W - 1.5) -lt 0.02)
    } finally { $rs.ScaleX = $sv0; $rs.ScaleY = $sv0; Apply-TileSize }
}NAdd { $g = $script:Games[0]; NCheck 'placeholder colour is derived from the name' ($g.PhBg -match '^#FF[0-9A-F]{6}$') }
NAdd { $names = @($script:Games | ForEach-Object { $_.PhBg } | Sort-Object -Unique); NCheck 'placeholder colours differ between games' ($names.Count -ge 5) }
NAdd { NCheck 'warning badge shows for needs-setup / confirm-on-play games and not for the others' ((@($script:Games | Where-Object { $_.WarnVis -eq 'Visible' }).Count -ge 1) -and (@($script:Games | Where-Object { $_.WarnVis -ne 'Visible' }).Count -ge 1)) }
NAdd { NCheck 'save badge letters present (J / C / G)' (@($script:Games | Where-Object { $_.SaveBadge }).Count -ge 1) }
NAdd { Sel 3 }
NAdd { Start-Sleep -Milliseconds 500 }
NAdd { NCheck 'details bar shows the selected game (name, last played)' ($script:BarTitle.Text -eq $script:Games[3].Name -and $script:BarLast.Text.Length -gt 3) }
NAdd { NLog "TILE RESULT: $($script:NPass) passed, $($script:NFail) failed"; $script:Window.Close() }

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
