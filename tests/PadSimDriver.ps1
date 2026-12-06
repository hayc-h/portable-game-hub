# Dot-sourced by a copy of the hub. Replaces Get-PadState with a scripted pad so the REAL path (tracker -> Handle-MainEvent -> PLAY) is exercised.
$script:SimLog = "$env:PGH_TEST_ROOT\_out\padsim-log.txt"
Set-Content -LiteralPath $script:SimLog -Value '' -Encoding ASCII
function SLog([string]$m) { Add-Content -LiteralPath $script:SimLog -Value $m }
$script:SimState = New-PadState
function Get-PadState { $s = New-PadState; foreach ($k in @($script:SimState.Keys)) { $s[$k] = [bool]$script:SimState[$k] }; return $s }
function SimPress([string]$k, [int]$holdMs = 220) {
    $script:SimState[$k] = $true
    $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromMilliseconds($holdMs); $t.Tag = $k
    $t.Add_Tick({ param($s, $e) $script:SimState[$s.Tag] = $false; $s.Stop() }); $t.Start()
}
function SIndex([string]$n) { for ($i = 0; $i -lt $script:Games.Count; $i++) { if ($script:Games[$i].Name -eq $n) { return $i } }; return -1 }
$script:SSteps = New-Object System.Collections.ArrayList
function SAdd($s) { [void]$script:SSteps.Add($s) }
function SWait([scriptblock]$c, [int]$max, [string]$what) { return @{ Wait = $c; Max = $max; N = 0; What = $what } }
SAdd { $script:GameList.SelectedIndex = (SIndex 'Brawlforce'); SLog "selected Brawlforce idx=$($script:GameList.SelectedIndex) exe=$($script:GameList.SelectedItem.Exe) area=$script:FocusArea busy=$script:Busy" }
SAdd { Start-Sleep -Milliseconds 700 }
SAdd { SLog 'A pressed with focus on the LIST'; SimPress 'A' }
SAdd (SWait { $script:Busy } 12 'session starts (list focus)')
SAdd { SLog "busy=$script:Busy console tab=$($script:MainTabs.SelectedIndex)" }
SAdd (SWait { -not $script:Busy } 80 'session ends')
SAdd { Start-Sleep -Milliseconds 800; $script:MainTabs.SelectedIndex = 0; $script:GameList.SelectedIndex = (SIndex 'Brawlforce'); SLog "tab=$($script:MainTabs.SelectedIndex) sel=$($script:GameList.SelectedItem.Name)" }
SAdd { Start-Sleep -Milliseconds 500 }
SAdd { SLog 'Y (Triangle) pressed: options panel'; SimPress 'Y' }
SAdd (SWait { $script:DlgStack.Count -eq 1 } 12 'options panel opens on Y')
SAdd { SLog "panel open=$($script:DlgStack.Count -eq 1) title=$($script:DlgStack[0].DTitle.Text)"; SimPress 'Down' 120 }
SAdd { Start-Sleep -Milliseconds 700; SLog "panel selection after Down=$($script:DlgStack[0].DList.SelectedIndex)"; SimPress 'B' 150 }
SAdd (SWait { $script:DlgStack.Count -eq 0 } 12 'panel closes on B')
SAdd { SLog "panel closed=$($script:DlgStack.Count -eq 0) window visible=$($script:Window.IsVisible)" }
SAdd { Start-Sleep -Milliseconds 800; SLog 'A pressed again on the grid'; SimPress 'A' }
SAdd (SWait { $script:Busy } 12 'second session starts')
SAdd { SLog "busy=$script:Busy" }
SAdd (SWait { -not $script:Busy } 200 'session ends 2')
SAdd { Start-Sleep -Milliseconds 800; SLog 'DONE'; $script:Window.Close() }
$script:SN = 0
$script:SDrv = New-Object Windows.Threading.DispatcherTimer
$script:SDrv.Interval = [TimeSpan]::FromMilliseconds(250)
$script:SDrv.Add_Tick({
    try {
        if (-not $script:Window.IsLoaded) { return }
        $script:SN++
         if ($script:SN -gt 900) { SLog 'global timeout'; $script:Window.Close(); return }
        if ($script:SSteps.Count -eq 0) { return }
        $s = $script:SSteps[0]
        if ($s -is [hashtable]) { if (& $s.Wait) { $script:SSteps.RemoveAt(0) } else { $s.N++; if ($s.N -gt $s.Max) { SLog "TIMEOUT: $($s.What)"; $script:SSteps.RemoveAt(0) } }; return }
        $script:SSteps.RemoveAt(0); & $s
    } catch { SLog "step threw: $($_.Exception.Message)" }
})
$script:SDrv.Start()
