# Dot-sourced by the nav-test copy of the hub, right before the window is shown (so $script: = the hub's script scope).
# Release 1.1 (game grid). A timer injects the same events the controller timer produces (Handle-MainEvent) and real WPF key / mouse events.
$script:NavLog = "$env:PGH_TEST_ROOT\_out\nav-checks.txt"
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

NAdd (NWait { (@($script:Games | Where-Object { $_.ModeText -eq 'SCANNING...' }).Count -eq 0) -and $script:Games.Count -ge 8 } 80 'background exe scan finishes')
NAdd { $script:Cols = Get-GridCols; NCheck "grid has several columns ($($script:Cols)) and at least 8 games" ($script:Cols -ge 3 -and $script:Games.Count -ge 8) }
NAdd { $script:GameList.SelectedIndex = 0; Set-PadFocus 'List' }
NAdd { NCheck 'start: first tile selected, bar shows its name' ((NSel) -eq 0 -and $script:BarTitle.Text -eq $script:Games[0].Name) }
NAdd { NEv 'Down' }
NAdd { NCheck 'Down moves one row (index + columns)' ((NSel) -eq $script:Cols -and $script:BarTitle.Text -eq $script:Games[$script:Cols].Name) }
NAdd { NEv 'Up' }
NAdd { NCheck 'Up moves back one row' ((NSel) -eq 0) }
NAdd { NEv 'Up' }
NAdd { NCheck 'Up on the first row stays put' ((NSel) -eq 0) }
NAdd { NEv 'Left' }
NAdd { NCheck 'Left on the first tile stays put' ((NSel) -eq 0) }
NAdd { NEv 'Right' }
NAdd { NCheck 'Right moves to the next tile' ((NSel) -eq 1) }
NAdd { $script:GameList.SelectedIndex = ($script:Cols - 1); NEv 'Right' }
NAdd { NCheck 'Right at the end of a row wraps to the start of the next row' ((NSel) -eq $script:Cols) }
NAdd { NEv 'Left' }
NAdd { NCheck 'Left at the start of a row wraps to the end of the previous row' ((NSel) -eq ($script:Cols - 1)) }
NAdd { $n = $script:Games.Count; $script:GameList.SelectedIndex = $n - 1; NEv 'Down'; NEv 'Right' }
NAdd { NCheck 'Down / Right on the very last tile stay put' ((NSel) -eq ($script:Games.Count - 1)) }
NAdd { $n = $script:Games.Count; $lastRow = [Math]::Floor(($n - 1) / $script:Cols); $script:GameList.SelectedIndex = (($lastRow - 1) * $script:Cols); NEv 'Down' }
NAdd { $n = $script:Games.Count; $lastRow = [Math]::Floor(($n - 1) / $script:Cols); NCheck 'Down into the last row lands on a tile that exists' ((NSel) -ge ($lastRow * $script:Cols) -and (NSel) -le ($n - 1)) }
NAdd { $script:GameList.SelectedIndex = 0; NEv 'RT' }
NAdd { NCheck 'RT jumps to the next letter group' ((NSel) -gt 0 -and $script:Games[(NSel)].Initial -ne $script:Games[0].Initial) }
NAdd { NEv 'LT' }
NAdd { NCheck 'LT jumps back to the previous letter group' ((NSel) -eq 0) }
NAdd { $script:GameList.SelectedIndex = $script:Games.Count - 1 }
NAdd { Start-Sleep -Milliseconds 400 }
NAdd { $c = $script:GameList.ItemContainerGenerator.ContainerFromIndex($script:GameList.SelectedIndex); $p = $c.TranslatePoint((New-Object System.Windows.Point(0, 0)), $script:GameList); NCheck 'the selected tile is scrolled fully into view (inside the list bounds)' ($p.Y -ge -1 -and ($p.Y + $c.ActualHeight) -le ($script:GameList.ActualHeight + 1) -and $p.X -ge -1 -and ($p.X + $c.ActualWidth) -le ($script:GameList.ActualWidth + 1)) }
NAdd { $script:GameList.SelectedIndex = 0 }

# Y opens the options panel; it is fully controller-navigable; B closes it and never the app
NAdd { NPost { NEv 'Y' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'options panel opens on Y')
NAdd { $t = $script:DlgStack[0]; NCheck 'options panel lists CHOOSE EXE / OPEN FOLDER / SAVE SETUP / CHECK SAVES / RESTORE / LAUNCH OPTIONS' ($t.DTitle.Text -like 'Options*' -and $t.DList.Items.Count -ge 12 -and ($t.DList.Items[0].Content -eq 'CHOOSE EXE') -and ($t.DList.Items[3].Content -eq 'CHECK SAVES') -and ($t.DList.Items[4].Content -eq 'RESTORE BACKUP') -and ($t.DList.Items[5].Content -like 'LAUNCH OPTIONS*')) }
NAdd { $t = $script:DlgStack[0]; & $t.OnEvent $t 'Down'; & $t.OnEvent $t 'Down' }
NAdd { $t = $script:DlgStack[0]; NCheck 'panel: D-pad Down moves the selection' ($t.DList.SelectedIndex -eq 2) }
NAdd { [void](NKey 'Right'); [void](NKey 'Down') }
NAdd { NCheck 'while the panel is open the grid ignores keys' ((NSel) -eq 0) }
NAdd { $t = $script:DlgStack[0]; & $t.OnEvent $t 'B' }
NAdd (NWait { $script:DlgStack.Count -eq 0 } 30 'panel closes on B')
NAdd { NCheck 'B closed the panel only; app alive and same tile selected' ($script:Window.IsVisible -and (NSel) -eq 0) }
NAdd { NEv 'B'; NEv 'B' }
NAdd { NCheck 'B on the grid never closes the app' ($script:Window.IsVisible) }

# CHECK SAVES from the panel
NAdd { NPost { NEv 'Y' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'panel opens again')
NAdd { $t = $script:DlgStack[0]; $t.DList.SelectedIndex = 3; NPost { $x = $script:DlgStack[0]; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 0 -and $script:MainTabs.SelectedIndex -eq 1 } 40 'CHECK SAVES runs and shows the CONSOLE')
NAdd { NCheck 'CHECK SAVES from the panel ran the read-only check' ((NConsole) -match 'CHECK \(read-only') }
NAdd { NEv 'LB' }
NAdd { NCheck 'LB goes back to HOME' ($script:MainTabs.SelectedIndex -eq 0) }
NAdd { NEv 'RB' }
NAdd { NCheck 'RB goes to CONSOLE' ($script:MainTabs.SelectedIndex -eq 1) }
NAdd { NEv 'Down'; NEv 'Up'; NEv 'A'; NEv 'Y' }
NAdd { NCheck 'on CONSOLE the grid buttons do nothing (no dialog, no session)' ($script:DlgStack.Count -eq 0 -and -not $script:Busy) }
NAdd { NEv 'LB' }

# CHOOSE EXE from the panel opens the in-app browser
NAdd { $script:GameList.SelectedIndex = (NIndexOf 'Brawlforce'); NPost { NEv 'Y' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 30 'panel opens for Brawlforce')
NAdd { $t = $script:DlgStack[0]; NCheck 'panel title names the game' ($t.DTitle.Text -like '*Brawlforce*'); NPost { $x = $script:DlgStack[0]; & $x.OnEvent $x 'A' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and $script:DlgStack[0].State -and $script:DlgStack[0].State.Mode -eq 'exe' } 40 'CHOOSE EXE opens the in-app browser')
NAdd { $t = $script:DlgStack[0]; NCheck 'browser in exe mode with quick locations' ($t.State.Mode -eq 'exe' -and $t.BSide.Items.Count -ge 2) }
NAdd { $t = $script:DlgStack[0]; & $t.OnEvent $t 'LB' }
NAdd { $t = $script:DlgStack[0]; & $t.OnEvent $t 'B' }
NAdd (NWait { $script:DlgStack.Count -eq 0 } 30 'browser closes')
NAdd { NCheck 'app alive after the browser' ($script:Window.IsVisible) }

# keyboard mirror
NAdd { $script:GameList.SelectedIndex = 0 }
NAdd { NCheck 'key Right is handled' (NKey 'Right') }
NAdd { NCheck 'key Right moved one tile' ((NSel) -eq 1) }
NAdd { [void](NKey 'Down') }
NAdd { NCheck 'key Down moves one row (no double handling)' ((NSel) -eq (1 + $script:Cols)) }
NAdd { [void](NKey 'Left'); [void](NKey 'Up') }
NAdd { NCheck 'keys Left / Up move back' ((NSel) -eq 0) }
NAdd { NCheck 'key Escape is handled and does not close the window' ((NKey 'Escape') -and $script:Window.IsVisible) }
NAdd { NPost { [void](NKey 'Space') } }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 40 'Space opens the options panel')
NAdd { $t = $script:DlgStack[0]; & $t.OnEvent $t 'B' }
NAdd (NWait { $script:DlgStack.Count -eq 0 } 30 'panel closes')

# mouse: right-click opens options for that tile; double-click launches
NAdd { $script:GameList.SelectedIndex = 0; NMouse 'Right' 2 }
NAdd (NWait { $script:DlgStack.Count -eq 1 } 40 'right-click opens the options panel')
NAdd { NCheck 'right-click selected the clicked tile and opened ITS options' ((NSel) -eq 2 -and $script:DlgStack[0].DTitle.Text -like "*$($script:Games[2].Name)*") }
NAdd { $t = $script:DlgStack[0]; & $t.OnEvent $t 'B' }
NAdd (NWait { $script:DlgStack.Count -eq 0 } 30 'panel closes')

# A / Enter / double-click launch; a second A does not start a second session
NAdd { $i = NIndexOf 'Brawlforce'; $script:GameList.SelectedIndex = $i }
NAdd { NEv 'A' }
NAdd { NCheck 'A on a tile starts the session' ($script:Busy -eq $true) }
NAdd { NEv 'A' }
NAdd (NWait { -not $script:Busy } 120 'session finishes')
NAdd { $txt = NConsole; NCheck 'session ran once and finished' ((([regex]::Matches($txt, 'Selected: Brawlforce')).Count -eq 1) -and $txt -match 'Session finished: Brawlforce') }
NAdd { $script:MainTabs.SelectedIndex = 0; $script:GameList.SelectedIndex = (NIndexOf 'Brawlforce'); NMouse 'Double' (NIndexOf 'Brawlforce') }
NAdd { NCheck 'double-click launches the game' ($script:Busy -eq $true) }
NAdd (NWait { -not $script:Busy } 120 'second session finishes')
NAdd { $script:MainTabs.SelectedIndex = 0; $script:GameList.SelectedIndex = (NIndexOf 'Brawlforce'); [void](NKey 'Return') }
NAdd { NCheck 'Enter launches the game' ($script:Busy -eq $true) }
NAdd (NWait { -not $script:Busy } 120 'third session finishes')

# a real session that needs the manual dialog: opens in-app, B cancels it
NAdd { $script:MainTabs.SelectedIndex = 0; $script:GameList.SelectedIndex = (NIndexOf 'Unknown Game'); NEv 'A' }
NAdd (NWait { $script:DlgStack.Count -ge 1 } 200 'manual dialog appears during the session')
NAdd { $t = $script:DlgStack[0]; NCheck 'session opened the in-app manual dialog for Unknown Game' ($t.DTitle.Text -like '*Unknown Game*' -and $t.Items.Count -eq 7) }
NAdd { $t = $script:DlgStack[0]; & $t.OnEvent $t 'B' }
NAdd (NWait { -not $script:Busy } 120 'session ends after the dialog is cancelled')
NAdd { NCheck 'cancelling the dialog stops the session cleanly' ((NConsole) -match 'Setup cancelled by user' -and $script:Window.IsVisible) }

NAdd { $s = "NAV RESULT: $($script:NPass) passed, $($script:NFail) failed"; Add-Content -LiteralPath $script:NavLog -Value $s; $script:Window.Close() }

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
