# Dot-sourced by the nav-test copy of the hub, right before the window is shown (so $script: = the hub's script scope).
# Release 1.1 (game grid). A timer injects the same events the controller timer produces (Handle-MainEvent) and real WPF key / mouse events.
$script:NavLog = "$env:PGH_TEST_ROOT\_out\chip-checks.txt"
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

function Click([string]$id) { $script:HintChips[$id].RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
function Top { return $script:DlgStack[$script:DlgStack.Count - 1] }
function ClickBack { (Top).W.FindName('DBack').RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
function Label([string]$id) { return $script:HintChips[$id].Content.Children[0].Child.Text }
function On([string]$id) { return $script:HintChips[$id].IsEnabled }
function Sort-Now { return [string](Get-Setting 'Sort' 'AZ') }
function Reset-Type { $script:TypeBuf = ''; $script:TypeAt = [datetime]::MinValue }
function Closed { return (NWait { $script:DlgStack.Count -eq 0 } 30 'panel closes') }
function Opened([string]$what) { return (NWait { $script:DlgStack.Count -eq 1 } 40 $what) }
$none = [System.Windows.Input.ModifierKeys]::None
$shift = [System.Windows.Input.ModifierKeys]::Shift
$ctrl = [System.Windows.Input.ModifierKeys]::Control

NAdd (NWait { (@($script:Games | Where-Object { $_.ModeText -eq 'SCANNING...' }).Count -eq 0) -and $script:Games.Count -ge 8 } 80 'background exe scan finishes')
NAdd { Set-Setting 'Sort' 'AZ'; Rebuild-GameList $null; $script:GameList.SelectedIndex = 0; Set-PadFocus 'List' }
NAdd { NCheck 'nine chips, each with a tooltip naming its key' ($script:HintChips.Count -eq 9 -and @($script:HintChips.Values | Where-Object { $_.ToolTip -match '\(.+\)' }).Count -eq 9) }

# labels. The pad summary is set by hand; stop the 2 s poll from overwriting it.
NAdd { $script:RealCheck = ${function:Check-PadConnection}; Set-Item function:script:Check-PadConnection {}; $script:PadSummary = '0/0'; Update-Hints }
NAdd { NCheck 'no controller: chips show keys' ((@('Launch','Options','Back','Tabs','Sort','Letter','Search','More','Key' | ForEach-Object { Label $_ }) -join ',') -ceq 'Enter,O,Esc,T,S,L,F,M,F1') }
NAdd { $script:PadSummary = '1/0'; $script:PadKind = 'Xbox'; Update-Hints }
NAdd { NCheck 'Xbox pad: Xbox names' ((Label 'Launch') -ceq 'A' -and (Label 'Tabs') -ceq 'LB / RB' -and (Label 'More') -ceq 'MENU') }
NAdd { $script:PadSummary = '0/1'; $script:PadKind = 'PlayStation'; Update-Hints }
NAdd { NCheck 'PlayStation pad: PlayStation names' ((Label 'Launch') -ceq 'CROSS' -and (Label 'Options') -ceq 'TRIANGLE' -and (Label 'Letter') -ceq 'L2 / R2') }
NAdd { Set-Setting 'Glyphs' 'Xbox'; $script:PadSummary = '0/0'; Update-Hints }
NAdd { NCheck 'button names forced in SETTINGS win over keys' ((Label 'Launch') -ceq 'A'); Set-Setting 'Glyphs' 'Auto'; $script:PadKind = 'Xbox'; Update-Hints }

# enabled / greyed out
NAdd { NCheck 'HOME with a selection: all enabled except Back (nothing to go back from)' ((On 'Launch') -and (On 'Options') -and (On 'Sort') -and (On 'Letter') -and (On 'Search') -and -not (On 'Back')) }
NAdd { $script:GameList.SelectedIndex = -1; Update-HintState }
NAdd { NCheck 'no game selected: Launch, Options, Letter greyed out' (-not (On 'Launch') -and -not (On 'Options') -and -not (On 'Letter') -and (On 'More')); $script:GameList.SelectedIndex = 0 }

# clicking each chip
NAdd { Click 'Tabs' }
NAdd { NCheck 'click Tabs: CONSOLE' ($script:MainTabs.SelectedIndex -eq 1); NCheck 'on CONSOLE only Tabs and More stay enabled' ((On 'Tabs') -and (On 'More') -and -not (On 'Launch') -and -not (On 'Sort') -and -not (On 'Search')) }
NAdd { Click 'Tabs' }
NAdd { NCheck 'click Tabs again: HOME' ($script:MainTabs.SelectedIndex -eq 0) }
NAdd { Click 'Sort' }
NAdd { NCheck 'click Sort: next mode' ((Sort-Now) -eq 'Recent'); Set-Setting 'Sort' 'AZ'; Rebuild-GameList $null; $script:GameList.SelectedIndex = 0 }
NAdd { Click 'Letter' }
NAdd { NCheck 'click Letter: next letter group' ((NSel) -gt 0 -and $script:Games[(NSel)].Initial -ne $script:Games[0].Initial); $script:GameList.SelectedIndex = 0 }
NAdd { Click 'Options' }
NAdd (Opened 'Options chip opens the panel')
NAdd { NCheck 'click Options: panel for the selected game' ((Top).DTitle.Text -like "Options - $($script:Games[0].Name)"); ClickBack }
NAdd (Closed)
NAdd { NCheck 'BACK in the panel closes it, app stays open' ($script:Window.IsVisible) }
NAdd { Click 'More' }
NAdd (Opened 'More chip opens the menu')
NAdd { NCheck 'click More: MENU' ((Top).DTitle.Text -eq 'Menu'); ClickBack }
NAdd (Closed)
NAdd { Click 'Search' }
NAdd (Opened 'Search chip opens search')
NAdd { NCheck 'click Search: search keyboard' ((Top).DTitle.Text -eq 'Search games') }
NAdd { $k = Top; 'o', 's', 'l', 'f', 'm', 't' | ForEach-Object { & $k.OnText $k $_ } }
NAdd { NCheck 'shortcut letters type normally in the search box' ((Top).State.Text -ceq 'oslfmt' -and (Sort-Now) -eq 'AZ' -and $script:DlgStack.Count -eq 1); ClickBack }
NAdd (Closed)
NAdd { Set-ListFilter 'Brawl' }
NAdd { NCheck 'a search is active: Back enabled' (On 'Back'); Click 'Back' }
NAdd { NCheck 'click Back: search cleared, app open, Back greyed again' (-not $script:ListFilter -and $script:Window.IsVisible -and -not (On 'Back')) }
NAdd { $script:GameList.SelectedIndex = (NIndexOf 'Brawlforce'); Click 'Launch' }
NAdd (NWait { $script:Busy } 20 'Launch chip starts a session')
NAdd (NWait { -not $script:Busy } 120 'session finishes')
NAdd { NCheck 'click Launch: the selected game ran' ((NConsole) -match 'Session finished: Brawlforce'); $script:MainTabs.SelectedIndex = 0; $script:GameList.SelectedIndex = 0; Set-PadFocus 'List'; Reset-Type }

# keyboard shortcuts (real key events)
NAdd { [void](NKey 'T') }
NAdd { NCheck 'key T: CONSOLE' ($script:MainTabs.SelectedIndex -eq 1); [void](NKey 'T') }
NAdd { NCheck 'key T: HOME' ($script:MainTabs.SelectedIndex -eq 0); [void](NKey 'S') }
NAdd { NCheck 'key S: sort' ((Sort-Now) -eq 'Recent'); Set-Setting 'Sort' 'AZ'; Rebuild-GameList $null; $script:GameList.SelectedIndex = 0; [void](NKey 'L') }
NAdd { NCheck 'key L: next letter' ($script:Games[(NSel)].Initial -ne $script:Games[0].Initial); $script:GameList.SelectedIndex = 0; NPost { [void](NKey 'O') } }
NAdd (Opened 'key O')
NAdd { NCheck 'key O: options' ((Top).DTitle.Text -like 'Options*'); $t = Top; & $t.OnEvent $t 'B' }
NAdd (Closed)
NAdd { NPost { [void](NKey 'M') } }
NAdd (Opened 'key M')
NAdd { NCheck 'key M: menu' ((Top).DTitle.Text -eq 'Menu'); $t = Top; & $t.OnEvent $t 'B' }
NAdd (Closed)
NAdd { NPost { [void](NKey 'F') } }
NAdd (Opened 'key F')
NAdd { NCheck 'key F: search' ((Top).DTitle.Text -eq 'Search games'); $t = Top; & $t.OnEvent $t 'B' }
NAdd (Closed)
NAdd { Set-ListFilter 'Brawl'; [void](NKey 'Escape') }
NAdd { NCheck 'key Esc: clears the search, never closes' (-not $script:ListFilter -and $script:Window.IsVisible); $script:GameList.SelectedIndex = (NIndexOf 'Brawlforce'); [void](NKey 'Return') }
NAdd { NCheck 'key Enter: launches' $script:Busy }
NAdd (NWait { -not $script:Busy } 120 'session finishes')
NAdd { $script:MainTabs.SelectedIndex = 0; $script:GameList.SelectedIndex = 0; Set-PadFocus 'List'; Reset-Type }

# no clash with type-to-jump
NAdd { NCheck 'Shift+letter is left for type-to-jump' (-not (Invoke-HintKey 'S' $shift $null) -and (Sort-Now) -eq 'AZ') }
NAdd { Type-Ahead 'S'; NCheck 'inside a typed word the letters are not shortcuts' (-not (Invoke-HintKey 'T' $none $null) -and $script:MainTabs.SelectedIndex -eq 0); Reset-Type }
NAdd { NCheck 'Ctrl+S is not a shortcut' (-not (Invoke-HintKey 'S' $ctrl $null) -and (Sort-Now) -eq 'AZ') }
NAdd { [void](Invoke-HintKey 'Tab' $ctrl $null) }
NAdd { NCheck 'Ctrl+Tab switches tabs' ($script:MainTabs.SelectedIndex -eq 1); [void](Invoke-HintKey 'Tab' $ctrl $null) }

# Tab focus
NAdd { $script:GameList.SelectedIndex = 0; Set-PadFocus 'List' }
NAdd { [void](NKey 'Tab') }
NAdd { NCheck 'Tab goes from the grid to the first chip' ($script:HintChips['Launch'].IsKeyboardFocused) }
NAdd { [void](NKey 'Tab'); [void](NKey 'Tab') }
NAdd { NCheck 'Tab skips the greyed-out Back chip' ($script:HintChips['Tabs'].IsKeyboardFocused) }
NAdd { [void](Invoke-HintKey 'Tab' $shift $null) }
NAdd { NCheck 'Shift+Tab goes backwards' ($script:HintChips['Options'].IsKeyboardFocused) }
NAdd { [void](Invoke-HintKey 'Tab' $none $null); [void](Invoke-HintKey 'Tab' $none $null) }
NAdd { NCheck 'on the Sort chip' ($script:HintChips['Sort'].IsKeyboardFocused); NCheck 'Enter on a chip is not taken as Launch' (-not (NKey 'Return') -and -not $script:Busy) }
NAdd {
    $src = [System.Windows.PresentationSource]::FromVisual($script:Window)
    $ke = New-Object System.Windows.Input.KeyEventArgs([System.Windows.Input.Keyboard]::PrimaryDevice, $src, 0, [System.Windows.Input.Key]::Return)
    $ke.RoutedEvent = [System.Windows.Input.Keyboard]::KeyDownEvent; $script:HintChips['Sort'].RaiseEvent($ke)
}
NAdd { NCheck 'Enter on the focused chip presses it and focus stays there' ((Sort-Now) -eq 'Recent' -and $script:HintChips['Sort'].IsKeyboardFocused -and -not $script:Busy); Set-Setting 'Sort' 'AZ'; Rebuild-GameList $null; $script:GameList.SelectedIndex = 0 }
NAdd { [void](NKey 'Right') }
NAdd { NCheck 'an arrow returns to the grid and moves one tile' ($script:GameList.IsKeyboardFocusWithin -and (NSel) -eq 1) }
NAdd { for ($i = 0; $i -lt 9; $i++) { [void](NKey 'Tab') } }
NAdd { NCheck 'Tab wraps round to the grid, selection unchanged' ($script:GameList.IsKeyboardFocusWithin -and (NSel) -eq 1) }
NAdd { [void]$script:HintChips['Sort'].Focus(); $m = New-Object System.Windows.Input.MouseButtonEventArgs([System.Windows.Input.Mouse]::PrimaryDevice, 0, [System.Windows.Input.MouseButton]::Left); $m.RoutedEvent = [System.Windows.UIElement]::PreviewMouseLeftButtonDownEvent; $script:HintChips['Sort'].RaiseEvent($m); Click 'Sort' }
NAdd { NCheck 'a mouse click on a chip runs it and hands focus back to the grid' ((Sort-Now) -eq 'Recent' -and $script:GameList.IsKeyboardFocusWithin); Set-Setting 'Sort' 'AZ' }
NAdd { NPost { $script:PickResult = Show-PadBrowser 'folder' 'Pick a folder' (Join-Path $env:PGH_TEST_PROFILE 'AppData\Roaming') 'x' } }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and -not (Top).State.Loading } 60 'folder picker')
NAdd { $script:PickStart = [string](Top).State.Cur; ClickBack }
NAdd (NWait { $script:DlgStack.Count -eq 1 -and -not (Top).State.Loading } 60 'folder picker after BACK')
NAdd { NCheck 'BACK in the folder picker goes up one level, like B' ([string](Top).State.Cur -eq (Browser-Parent $script:PickStart)); $script:PickN = 0 }
for ($i = 0; $i -lt 12; $i++) { NAdd { if ($script:DlgStack.Count -gt 0 -and -not (Top).State.Loading) { ClickBack } } }
NAdd { NCheck 'repeated BACK closes the picker without choosing; the app stays open' ($script:DlgStack.Count -eq 0 -and -not $script:PickResult -and $script:Window.IsVisible) }
NAdd { Set-Item function:script:Check-PadConnection $script:RealCheck }
NAdd { $s = "CHIP RESULT: $($script:NPass) passed, $($script:NFail) failed"; Add-Content -LiteralPath $script:NavLog -Value $s; $script:Window.Close() }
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
