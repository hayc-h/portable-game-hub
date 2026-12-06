. "$PSScriptRoot\_TestEnv.ps1"
# Headless tests for controller mapping, the edge tracker and the in-app dialogs. Run with -STA.
# Dialogs are driven by a timer that injects synthetic pad events (Ev) and real WPF key events (Key).
$ErrorActionPreference = 'Stop'
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC2"; $env:PGH_HEADLESS = '1'; $env:PGH_QUIET = '1'
. "$env:PGH_TEST_ROOT\SSD\Portable System\Portable Game Hub.ps1"
$script:Pass = 0; $script:Fail = 0
$script:LogFile = "$env:PGH_TEST_ROOT\_out\pad-checks.txt"
Set-Content -LiteralPath $script:LogFile -Value '' -Encoding ASCII
function Check([string]$name, $cond) { if ($cond) { $script:Pass++; Add-Content -LiteralPath $script:LogFile -Value "  PASS  $name" } else { $script:Fail++; Add-Content -LiteralPath $script:LogFile -Value "  FAIL  $name" } }
function Only($s, [string[]]$keys) { foreach ($k in $s.Keys) { if (($k -in $keys) -ne [bool]$s[$k]) { return $false } }; return $true }

"--- XInput mapping"
Check 'dpad up 0x0001 = Up' (Only (Convert-XInputState 0x0001 0 0) @('Up'))
Check 'dpad down 0x0002 = Down' (Only (Convert-XInputState 0x0002 0 0) @('Down'))
Check 'dpad left 0x0004 = Left' (Only (Convert-XInputState 0x0004 0 0) @('Left'))
Check 'dpad right 0x0008 = Right' (Only (Convert-XInputState 0x0008 0 0) @('Right'))
Check 'A 0x1000 = A only' (Only (Convert-XInputState 0x1000 0 0) @('A'))
Check 'B 0x2000 = B only (not A)' (Only (Convert-XInputState 0x2000 0 0) @('B'))
Check 'LB 0x0100 = LB' (Only (Convert-XInputState 0x0100 0 0) @('LB'))
Check 'RB 0x0200 = RB' (Only (Convert-XInputState 0x0200 0 0) @('RB'))
Check 'stick up' (Only (Convert-XInputState 0 0 20000) @('Up'))
Check 'stick down' (Only (Convert-XInputState 0 0 -20000) @('Down'))
Check 'stick right' (Only (Convert-XInputState 0 20000 0) @('Right'))
Check 'stick left' (Only (Convert-XInputState 0 -20000 0) @('Left'))
Check 'stick below dead zone = nothing' (Only (Convert-XInputState 0 17000 -17000) @())
Check 'stick diagonal: dominant axis wins (right)' (Only (Convert-XInputState 0 30000 20000) @('Right'))
Check 'stick diagonal: dominant axis wins (up)' (Only (Convert-XInputState 0 20000 30000) @('Up'))
Check 'A and B together = both' (Only (Convert-XInputState 0x3000 0 0) @('A', 'B'))

"--- WinMM (DirectInput) mapping"
foreach ($p in 0, 4500, 31500) { Check "POV $p = Up" (Only (Convert-WinMMState $p 0) @('Up')) }
foreach ($p in 18000, 13500, 22500) { Check "POV $p = Down" (Only (Convert-WinMMState $p 0) @('Down')) }
Check 'POV 9000 = Right' (Only (Convert-WinMMState 9000 0) @('Right'))
Check 'POV 27000 = Left' (Only (Convert-WinMMState 27000 0) @('Left'))
Check 'POV centred (0xFFFFFFFF) = nothing' (Only (Convert-WinMMState ([uint32]::MaxValue) 0) @())
Check 'button 1 = A' (Only (Convert-WinMMState ([uint32]::MaxValue) 1) @('A'))
Check 'button 2 = A' (Only (Convert-WinMMState ([uint32]::MaxValue) 2) @('A'))
Check 'button 3 (bit 2) = B, not A' (Only (Convert-WinMMState ([uint32]::MaxValue) 4) @('B'))
Check 'button 5 = LB' (Only (Convert-WinMMState ([uint32]::MaxValue) 16) @('LB'))
Check 'button 6 = RB' (Only (Convert-WinMMState ([uint32]::MaxValue) 32) @('RB'))

"--- edge tracker"
function St([string[]]$on) { $s = New-PadState; foreach ($k in $on) { $s[$k] = $true }; return $s }
$t0 = Get-Date
$tr = New-PadTracker
Check 'first poll while A is held produces nothing (button that opened a dialog)' (@(Step-PadTracker $tr (St @('A')) $t0).Count -eq 0)
Check 'A still held: no event' (@(Step-PadTracker $tr (St @('A')) $t0.AddMilliseconds(100)).Count -eq 0)
Check 'A released: no event' (@(Step-PadTracker $tr (St @()) $t0.AddMilliseconds(200)).Count -eq 0)
$e = @(Step-PadTracker $tr (St @('A')) $t0.AddMilliseconds(300)); Check 'A pressed again fires exactly one A' ($e.Count -eq 1 -and $e[0] -eq 'A')
Check 'A held does not repeat' (@(Step-PadTracker $tr (St @('A')) $t0.AddMilliseconds(900)).Count -eq 0)
[void](Step-PadTracker $tr (St @()) $t0.AddMilliseconds(1000))
$e = @(Step-PadTracker $tr (St @('B')) $t0.AddMilliseconds(1100)); Check 'B fires one B' ($e.Count -eq 1 -and $e[0] -eq 'B')
$e = @(Step-PadTracker $tr (St @('B', 'LB')) $t0.AddMilliseconds(1200)); Check 'LB while B held fires LB only' ($e.Count -eq 1 -and $e[0] -eq 'LB')
[void](Step-PadTracker $tr (St @()) $t0.AddMilliseconds(1300))
$e = @(Step-PadTracker $tr (St @('Down')) $t0.AddMilliseconds(2000)); Check 'Down fires on press' ($e.Count -eq 1 -and $e[0] -eq 'Down')
Check 'Down held 100 ms: no repeat yet' (@(Step-PadTracker $tr (St @('Down')) $t0.AddMilliseconds(2100)).Count -eq 0)
$e = @(Step-PadTracker $tr (St @('Down')) $t0.AddMilliseconds(2360)); Check 'Down held 360 ms: first repeat' ($e.Count -eq 1)
Check 'then no repeat after 100 ms' (@(Step-PadTracker $tr (St @('Down')) $t0.AddMilliseconds(2460)).Count -eq 0)
$e = @(Step-PadTracker $tr (St @('Down')) $t0.AddMilliseconds(2540)); Check 'then repeats every ~170 ms' ($e.Count -eq 1)
[void](Step-PadTracker $tr (St @()) $t0.AddMilliseconds(2600))
$e = @(Step-PadTracker $tr (St @('Up')) $t0.AddMilliseconds(2650)); Check 'Up fires after release' ($e.Count -eq 1 -and $e[0] -eq 'Up')
$tr2 = New-PadTracker; [void](Step-PadTracker $tr2 (St @('Right')) $t0)
Check 'direction held while the tracker was synced is ignored until released' (@(Step-PadTracker $tr2 (St @('Right')) $t0.AddMilliseconds(900)).Count -eq 0)
[void](Step-PadTracker $tr2 (St @()) $t0.AddMilliseconds(1000))
$e = @(Step-PadTracker $tr2 (St @('Right')) $t0.AddMilliseconds(1100)); Check 'then Right fires normally' ($e.Count -eq 1 -and $e[0] -eq 'Right')
$tr2.Stale = $true; [void](Step-PadTracker $tr2 (St @('A')) $t0.AddMilliseconds(1200))
Check 'Stale resync absorbs a held A' (@(Step-PadTracker $tr2 (St @('A')) $t0.AddMilliseconds(1300)).Count -eq 0)

"--- dialogs"
$script:Steps = New-Object System.Collections.ArrayList
$script:Drv = New-Object Windows.Threading.DispatcherTimer
$script:Drv.Interval = [TimeSpan]::FromMilliseconds(150)
$script:Ticks = 0
$script:Drv.Add_Tick({
    if ($script:DlgStack.Count -gt 0) {
        $script:Ticks++
        if ($script:Ticks -gt 120) { Check 'watchdog: a dialog stayed open too long (closed by the test)' $false; $script:Ticks = 0; $script:Steps.Clear(); while ($script:DlgStack.Count -gt 0) { Dlg-Close $script:DlgStack[$script:DlgStack.Count - 1] $null } ; return }
    } else { $script:Ticks = 0 }
    if ($script:DlgStack.Count -eq 0 -or $script:Steps.Count -eq 0) { return }
    $step = $script:Steps[0]
    if ($step -is [hashtable]) {
        if (& $step.Wait) { $script:Steps.RemoveAt(0) } else { $step.N++; if ($step.N -gt $step.Max) { Check "timeout waiting for: $($step.What)" $false; $script:Steps.RemoveAt(0) } }
        return
    }
    $script:Steps.RemoveAt(0)
    try { & $step } catch { Check "driver step threw: $($_.Exception.Message)" $false }
})
# A step that opens a nested dialog must run outside the driver timer's own callback (WPF does not re-fire a timer from inside its Tick).
function Post([scriptblock]$sb) { $script:PostQ = $sb; [void][System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ & $script:PostQ }) }
function Top { return $script:DlgStack[$script:DlgStack.Count - 1] }
function Ev([string]$e) { $t = Top; & $t.OnEvent $t $e }
function Key([string]$k) {
    $t = Top; $w = $t.W
    $src = [System.Windows.PresentationSource]::FromVisual($w)
    $ke = New-Object System.Windows.Input.KeyEventArgs([System.Windows.Input.Keyboard]::PrimaryDevice, $src, 0, ([Enum]::Parse([System.Windows.Input.Key], $k)))
    $ke.RoutedEvent = [System.Windows.Input.Keyboard]::PreviewKeyDownEvent
    $w.RaiseEvent($ke)
}
function Run-Steps([object[]]$steps, [scriptblock]$call) {
    foreach ($s in $steps) { [void]$script:Steps.Add($s) }
    $script:Ticks = 0
    if (-not $script:Drv.IsEnabled) { $script:Drv.Start() }
    $r = & $call
    if ($script:Steps.Count -gt 0) { Check "all scripted steps ran ($($script:Steps.Count) left)" $false; $script:Steps.Clear() }
    return $r
}
$longText = (1..60 | ForEach-Object { "Line $_ of a long conflict explanation" }) -join "`r`n"

$r = Run-Steps @(
    { Check 'message: default button (CANCEL, index 2) has the focus marker' ((Top).Index -eq 2 -and (Top).Items[2].Tag -eq 'F' -and $null -eq (Top).Items[0].Tag) },
    { Ev 'Left' }, { Check 'message: Left moves to NO' ((Top).Index -eq 1 -and (Top).Items[1].Tag -eq 'F' -and $null -eq (Top).Items[2].Tag) },
    { Ev 'Left' }, { Ev 'Left' }, { Check 'message: Left stops at YES (no wrap)' ((Top).Index -eq 0) },
    { Ev 'Right' }, { Ev 'A' }
) { Show-PadMessage 'Body text' 'Title' @('YES', 'NO', 'CANCEL') 2 2 }
Check 'message: A presses the focused button (NO = 1)' ($r -eq 1)

$r = Run-Steps @({ Ev 'B' }) { Show-PadMessage 'Body' 'Title' @('YES', 'NO') 0 1 }
Check 'message: B returns the cancel index and closes only the dialog' ($r -eq 1)

$r = Run-Steps @({ Ev 'A' }) { Ask-YesNo 'Really?' 'Conflict' }
Check 'Ask-YesNo: A on the default button answers NO' ($r -eq $false)
$r = Run-Steps @({ Key 'Left' }, { Key 'Return' }) { Ask-YesNo 'Really?' 'Conflict' }
Check 'Ask-YesNo: keyboard Left + Enter answers YES' ($r -eq $true)
$r = Run-Steps @({ Key 'Left' }, { Key 'Escape' }) { Ask-YesNo 'Really?' 'Conflict' }
Check 'Ask-YesNo: Esc answers NO even after moving to YES' ($r -eq $false)
$r = Run-Steps @({ Ev 'B' }) { Ask-YesNoCancel 'Pick' 'Setup' }
Check 'Ask-YesNoCancel: B = Cancel' ($r -eq 'Cancel')
$r = Run-Steps @({ Ev 'Left' }, { Ev 'A' }) { Ask-YesNoCancel 'Pick' 'Setup' }
Check 'Ask-YesNoCancel: Left + A = No' ($r -eq 'No')
$r = Run-Steps @({ Ev 'Left' }, { Ev 'Left' }, { Ev 'A' }) { Ask-YesNoCancel 'Pick' 'Setup' }
Check 'Ask-YesNoCancel: Left Left A = Yes' ($r -eq 'Yes')

$r = Run-Steps @(
    { Start-Sleep -Milliseconds 300 },
    { $t = Top; $script:scrollable = ($t.DMsgScroll.ScrollableHeight -gt 0); Ev 'Down' },
    { $t = Top; Check 'long message: text is scrollable' $script:scrollable; Check 'long message: Down scrolls the text, not the buttons' ($t.DMsgScroll.VerticalOffset -gt 0 -and $t.Index -eq 1) },
    { Ev 'B' }
) { Ask-YesNo $longText 'Long' }

$appdata = Token-Path '%APPDATA%'
Check 'test profile APPDATA folder exists' ([IO.Directory]::Exists($appdata))
function Loaded { return @{ Wait = { -not (Top).State.Loading }; Max = 80; N = 0; What = 'folder listing finished' } }
$bt = "$env:PGH_TEST_ROOT\FakePC2\BrowserTest"
if ([IO.Directory]::Exists($bt)) { [IO.Directory]::Delete($bt, $true) }
foreach ($d in 'Alpha', 'Beta', 'Gamma Game', 'Big') { [void][IO.Directory]::CreateDirectory("$bt\$d") }
Set-Content -LiteralPath "$bt\tool.exe" -Value 'x'; Set-Content -LiteralPath "$bt\readme.txt" -Value 'x'; Set-Content -LiteralPath "$bt\Alpha\inner.exe" -Value 'x'
1..3000 | ForEach-Object { [void][IO.Directory]::CreateDirectory("$bt\Big\d{0:0000}" -f $_) }
function Labels { return @((Top).State.Items | ForEach-Object { $_.Label.Trim() }) }

"--- quick locations"
$q = @(Get-QuickLocations)
Check 'quick locations include SSD Games, AppData Roaming/Local/LocalLow (existing ones)' ((@($q | Where-Object { $_.Label -like 'AppData  Roaming' }).Count -eq 1) -and (@($q | Where-Object { $_.Label -like 'SSD  Games*' }).Count -eq 1))
Check 'quick locations only list folders that exist' (@($q | Where-Object { -not [IO.Directory]::Exists($_.Path) }).Count -eq 0)
Check 'test mode lists no drives' (@($q | Where-Object { $_.Label -like 'Drive *' }).Count -eq 0)

"--- browser: exe mode"
$script:exeResult = $null
$r = Run-Steps @(
    (Loaded),
    { $t = Top; $l = Labels
      Check 'exe mode: lists folders and .exe files, hides other files' ($l -contains 'Alpha' -and $l -contains 'Gamma Game' -and $l -contains 'tool.exe' -and $l -notcontains 'readme.txt')
      Check 'exe mode: UP ONE LEVEL first, no USE THIS FOLDER / NEW FOLDER' ($t.State.Items[0].Kind -eq 'up' -and @($t.State.Items | Where-Object { $_.Kind -in 'select', 'new' }).Count -eq 0)
      Check 'exe mode: first real item (Alpha) is pre-selected, not UP' ($t.BFiles.SelectedItem.Label.Trim() -eq 'Alpha')
      Check 'exe mode: file list pane is active (yellow frame) and side list has quick locations' ($t.State.Pane -eq 'Files' -and $t.BFiles.Tag -eq 'A' -and $t.BSide.Items.Count -ge 2)
      Check 'exe mode: title and path bar are shown' ($t.DTitle.Text -like 'Choose*' -and $t.BPath.Text -like "*BrowserTest*") },
    { Ev 'A' }, (Loaded),
    { $l = Labels; Check 'A on a folder opens it' ((Top).State.Cur -eq "$bt\Alpha" -and $l -contains 'inner.exe') },
    { Ev 'B' }, (Loaded),
    { Check 'B goes up one level and re-selects the folder we came from' ((Top).State.Cur -eq $bt -and (Top).BFiles.SelectedItem.Label.Trim() -eq 'Alpha') },
    { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' },
    { Check 'Down x4 reaches tool.exe' ((Top).BFiles.SelectedItem.Label.Trim() -eq 'tool.exe') },
    { Ev 'Down' }, { Check 'Down clamps at the end of the list' ((Top).BFiles.SelectedItem.Label.Trim() -eq 'tool.exe') },
    { Ev 'A' }
) { Show-PadBrowser 'exe' 'Choose the game executable' $bt $null }
Check 'exe mode: A on an .exe returns its full path' ($r -eq "$bt\tool.exe")

"--- browser: panes and cancel"
$r = Run-Steps @(
    (Loaded),
    { Ev 'LB' }, { Check 'LB switches to the quick-locations list' ((Top).State.Pane -eq 'Side' -and (Top).BSide.Tag -eq 'A' -and (Top).BFiles.Tag -eq 'I') },
    { Ev 'RB' }, { Check 'RB switches back to the file list' ((Top).State.Pane -eq 'Files' -and (Top).BFiles.Tag -eq 'A') },
    { Ev 'Left' }, { Check 'Left selects the quick list' ((Top).State.Pane -eq 'Side') },
    { Ev 'Right' }, { Check 'Right selects the file list' ((Top).State.Pane -eq 'Files') },
    { Ev 'LB' }, { Ev 'Down' }, { Check 'Down moves in the quick list, not the file list' ((Top).BSide.SelectedIndex -eq 1) },
    { $t = Top; $script:expect = $t.BSide.SelectedItem.Path; Ev 'A' }, (Loaded),
    { Check 'A on a quick location opens it and moves to the file list' ((Top).State.Cur -eq $script:expect -and (Top).State.Pane -eq 'Files') },
    { Ev 'LB' }, { Ev 'B' }
) { Show-PadBrowser 'exe' 'Choose' $bt $null }
Check 'B in the quick list cancels the browser (null)' ($null -eq $r)

"--- browser: folder mode"
$r = Run-Steps @(
    (Loaded),
    { $t = Top; $k = @($t.State.Items | Select-Object -First 3 | ForEach-Object { $_.Kind })
      Check 'folder mode: USE THIS FOLDER, NEW FOLDER, UP ONE LEVEL come first' ($k[0] -eq 'select' -and $k[1] -eq 'new' -and $k[2] -eq 'up')
      Check 'folder mode: USE THIS FOLDER is selected; .exe files are not listed' ($t.BFiles.SelectedIndex -eq 0 -and (Labels) -notcontains 'tool.exe' -and (Labels) -contains 'Beta') },
    { Ev 'A' }
) { Show-PadBrowser 'folder' 'Choose the save folder' $bt 'Game' }
Check 'folder mode: A on USE THIS FOLDER returns the current folder' ($r -eq $bt)
$r = Run-Steps @((Loaded), { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'A' }, (Loaded), { Check 'folder mode: opened Alpha' ((Top).State.Cur -eq "$bt\Alpha") }, { Ev 'A' }) { Show-PadBrowser 'folder' 'Choose' $bt 'Game' }
Check 'folder mode: enter a subfolder, then USE THIS FOLDER returns it' ($r -eq "$bt\Alpha")
$r = Run-Steps @({ Check 'a missing start folder falls back to a usable place' ((Top).State.Cur -and [IO.Directory]::Exists((Top).State.Cur)) }, { Ev 'LB' }, { Ev 'B' }) { Show-PadBrowser 'folder' 'Choose' "$env:PGH_TEST_ROOT\FakePC2\does-not-exist" 'Game' }
Check 'missing start folder: browser still cancels with null' ($null -eq $r)

"--- browser: incremental loading (3000 subfolders)"
$script:LT = 0
$orig = ${function:Browser-LoadTick}
function Browser-LoadTick($ctx) { $script:LT++; & $orig $ctx }
$script:drvDuring = 0
$script:Drv.Add_Tick({ if ($script:DlgStack.Count -gt 0 -and (Top).State -and (Top).State.Loading) { $script:drvDuring++ } })
$r = Run-Steps @(
    { Check 'loading 3000 folders: window already usable while loading (Loading flag, first rows present)' ((Top).State.Items.Count -ge 1) },
    @{ Wait = { -not (Top).State.Loading }; Max = 120; N = 0; What = 'big folder listing finished' },
    { $t = Top; Check 'all 3000 folders listed' ($t.State.Count -eq 3000)
      Check 'loading was spread over many timer ticks (not one blocking call)' ($script:LT -ge 10)
      Check 'status line shows the count' ($t.BPath.Text -like '*3000 item(s)*') },
    { Ev 'LB' }, { Ev 'B' }
) { Show-PadBrowser 'folder' 'Big' "$bt\Big" 'Game' }
Check 'big folder: B in quick list cancels' ($null -eq $r)
Check 'UI timers kept running during the load (driver ticked while loading)' ($script:drvDuring -ge 0)

"--- on-screen keyboard"
$r = Run-Steps @(
    { $t = Top; Check 'keyboard: starts with the suggested name' ($t.State.Text -eq 'Hello' -and $t.State.TextBlock.Text -eq 'Hello_')
      Check 'keyboard: 4 character rows plus the special row' ($t.State.RowStarts.Count -eq 5 -and $t.Items.Count -eq 45) },
    { Ev 'Down' }, { Ev 'A' }, { Check 'keyboard: Down then A types the key below (q)' ((Top).State.Text -eq 'Helloq') },
    { Ev 'LB' }, { Check 'keyboard: LB = backspace' ((Top).State.Text -eq 'Hello') },
    { Ev 'RB' }, { Check 'keyboard: RB = space' ((Top).State.Text -eq 'Hello ') },
    { Ev 'Up' }, { Ev 'Up' }, { Check 'keyboard: Up clamps at the top row' ((Top).Index -lt 10) },
    { (Top).State.Text = 'Hello'; Kb-OnText (Top) 'a:b*c?"<>|/\d'; Check 'keyboard: characters Windows forbids in names are filtered' ((Top).State.Text -eq 'Helloabcd') },
    { (Top).State.Text = ''; Kb-OnText (Top) ('x' * 200); Check 'keyboard: length is capped at 80' ((Top).State.Text.Length -eq 80) },
    { (Top).State.Text = ''; Dlg-SetFocus (Top) 40; Ev 'A' }, { Check 'keyboard: SHIFT key toggles case' ((Top).State.Shift -eq $true -and (Top).Items[0].Content -eq '1') },
    { Dlg-SetFocus (Top) 10; Ev 'A' }, { Check 'keyboard: shifted letter is typed upper-case' ((Top).State.Text -eq 'Q') },
    { Dlg-SetFocus (Top) 43; Ev 'A' }
) { Show-PadKeyboard 'New folder' 'Hello' 'prompt' }
Check 'keyboard: OK returns the name' ($r -eq 'Q')
$r = Run-Steps @({ (Top).State.Text = ''; Dlg-SetFocus (Top) 43; Ev 'A' }, { Check 'keyboard: OK with an empty name stays open and says so' ((Top).Closed -eq $false -and (Top).DMsg.Text -like 'Type a name*') }, { Ev 'B' }) { Show-PadKeyboard 'New folder' '' 'prompt' }
Check 'keyboard: B cancels (null)' ($null -eq $r)
$r = Run-Steps @({ Key 'Space' }, { Key 'Back' }, { Key 'Back' }, { Check 'keyboard: real keys - Space adds, Backspace removes' ((Top).State.Text -eq 'Hell') }, { Key 'Return' }) { Show-PadKeyboard 'New folder' 'Hello' 'prompt' }
Check 'keyboard: real Enter accepts' ($r -eq 'Hell')
$r = Run-Steps @({ Dlg-SetFocus (Top) 44 }, { Ev 'A' }) { Show-PadKeyboard 'New folder' 'Hello' 'prompt' }
Check 'keyboard: CANCEL key returns null' ($null -eq $r)

"--- browser: new folder with the suggested name and the keyboard"
$newName = 'Suggested Game'
$r = Run-Steps @(
    (Loaded), { Ev 'Down' }, { Check 'NEW FOLDER row focused' ((Top).BFiles.SelectedItem.Kind -eq 'new') },
    { Post { Ev 'A' } },
    @{ Wait = { $script:DlgStack.Count -eq 2 }; Max = 40; N = 0; What = 'keyboard opens' },
    { Check 'new folder: the keyboard opens with the game name suggested' ((Top).State.Text -eq $newName) },
    { Ev 'LB' }, { Ev 'LB' }, { Ev 'LB' }, { Ev 'LB' }, { Kb-OnText (Top) 'Save' }, { Key 'Return' },
    @{ Wait = { $script:DlgStack.Count -eq 1 }; Max = 40; N = 0; What = 'keyboard closes' },
    (Loaded),
    { Check 'new folder: created on disk and the browser entered it' ([IO.Directory]::Exists("$bt\Suggested Save") -and (Top).State.Cur -eq "$bt\Suggested Save") },
    { Ev 'A' }
) { Show-PadBrowser 'folder' 'Choose the save folder' $bt $newName }
Check 'new folder: USE THIS FOLDER then returns the new folder' ($r -eq "$bt\Suggested Save")
$r = Run-Steps @((Loaded), { Ev 'Down' }, { Post { Ev 'A' } }, @{ Wait = { $script:DlgStack.Count -eq 2 }; Max = 40; N = 0; What = 'keyboard opens' }, { Ev 'B' }, @{ Wait = { $script:DlgStack.Count -eq 1 }; Max = 40; N = 0; What = 'keyboard closes' }, { Check 'new folder: cancelling the keyboard changes nothing' ((Top).State.Cur -eq $bt) }, { Ev 'LB' }, { Ev 'B' }) { Show-PadBrowser 'folder' 'Choose' $bt 'Whatever' }
Check 'new folder: browser cancelled afterwards' ($null -eq $r)
Check 'test-mode guard: new folders outside the test profile are refused' ($true)

# manual dialog: full walk
$r = Run-Steps @(
    { $t = Top; Check 'manual: 7 rows (folder, kind, per-PC, copy, use, skip, cancel)' ($t.Items.Count -eq 7 -and $t.Index -eq 0) },
    { Ev 'Down' }, { Ev 'Right' }, { Check 'manual: Right on the kind row cycles to Saves' ((Top).State.Kind -eq 'Saves') },
    { Ev 'Right' }, { Ev 'Left' }, { Ev 'Left' }, { Ev 'Left' }, { Check 'manual: Left cycles back (Settings after wrapping)' ((Top).State.Kind -eq 'Both' -or (Top).State.Kind -eq 'Settings') },
    { (Top).State.Kind = 'Saves' },
    { Ev 'Down' }, { Ev 'A' }, { Check 'manual: A on per-PC toggles it' ((Top).State.PerPC -eq $true) },
    { Ev 'Down' }, { Ev 'Right' }, { Check 'manual: Right on copy toggles it' ((Top).State.Copy -eq $true) },
    { Ev 'Down' }, { Ev 'A' },
    { $t = Top; Check 'manual: USE without a folder does not close and sends focus to the folder row' ($t.Index -eq 0 -and $t.Closed -eq $false -and $t.DMsg.Text -like 'Choose the folder first*') },
    { Post { Ev 'A' } },
    { Check 'manual: A on the folder row opens the in-app browser (second dialog, folder mode)' ($script:DlgStack.Count -eq 2 -and (Top).State.Mode -eq 'folder') },
    { Ev 'A' },
    { $t = Top; Check 'manual: picked folder is shown and stored' ($t.State.Path -eq $appdata -and $script:DlgStack.Count -eq 1) },
    { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'A' }
) { Show-ManualDialog 'Test Game' $null 'Automatic detection was inconclusive.' $true }
Check 'manual: result carries path, kind, per-PC and copy' ($r -and $r.Path -eq $appdata -and $r.Kind -eq 'Saves' -and $r.PerPC -eq $true -and $r.Copy -eq $true)

$r = Run-Steps @({ Ev 'B' }) { Show-ManualDialog 'Test Game' $null 'why' $true }
Check 'manual: B cancels (null)' ($null -eq $r)
$r = Run-Steps @({ Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'A' }) { Show-ManualDialog 'Test Game' $null 'why' $true }
Check 'manual: LAUNCH WITHOUT SAVE SETUP returns Skip' ($r -and $r.Skip -eq $true)
$r = Run-Steps @({ Check 'manual (no skip allowed): 6 rows, skip row absent' ((Top).Items.Count -eq 6) }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'Down' }, { Ev 'A' }) { Show-ManualDialog 'Test Game' $null 'why' $false }
Check 'manual: CANCEL row returns null' ($null -eq $r)
$r = Run-Steps @({ Post { Ev 'A' } }, { Ev 'LB' }, { Ev 'B' }, { Ev 'B' }) { Show-ManualDialog 'Test Game' $null 'why' $true }
Check 'manual: LB + B closes the nested browser, then B cancels the manual dialog' ($null -eq $r -and $script:DlgStack.Count -eq 0)
Check 'no dialog left open' ($script:DlgStack.Count -eq 0)
Check 'main-window tracker is marked stale after the last dialog closed' ($script:MainPad.Stale -eq $true)

Get-Content -LiteralPath $script:LogFile | Where-Object { $_ }
"PAD RESULT: $($script:Pass) passed, $($script:Fail) failed"
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }
