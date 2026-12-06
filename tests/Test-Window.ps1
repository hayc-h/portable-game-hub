. "$PSScriptRoot\_TestEnv.ps1"
# Starts the REAL window against the test SSD (fake PC2 profile), presses PLAY through UI Automation, checks it stays responsive.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$ssd = "$env:PGH_TEST_ROOT\SSD"; $hub = "$ssd\Portable System\Portable Game Hub.ps1"
$script:pass = 0; $script:fail = 0
function Check([bool]$c, [string]$w) { if ($c) { $script:pass++; Write-Host "  PASS  $w" -ForegroundColor Green } else { $script:fail++; Write-Host "  FAIL  $w" -ForegroundColor Red } }

# 1) the in-app dialogs, controller mapping and edge tracker (headless; the harness mocks the dialogs elsewhere)
$o = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $PSScriptRoot 'Test-Pad.ps1') | Select-String 'PAD RESULT'
Check ($LASTEXITCODE -eq 0) "controller mapping + in-app dialogs suite ($o)"

# 2) the real window
Set-Content -LiteralPath "$ssd\Games\Brawlforce\Brawlforce_beta.pgh-test.txt" -Value 'sleep 7000' -Encoding ASCII
$env:PGH_TEST_PROFILE = "$env:PGH_TEST_ROOT\FakePC2"
$err = Join-Path $env:TEMP 'pgh_win_err.txt'; $out = Join-Path $env:TEMP 'pgh_win_out.txt'
$p = Start-Process powershell.exe -ArgumentList '-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-STA','-File',"`"$hub`"" -PassThru -WindowStyle Hidden -RedirectStandardError $err -RedirectStandardOutput $out
# The PowerShell host also has a console window; locate the WPF window by process id + title via UI Automation.
$root = $null
$pc = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
for ($i = 0; $i -lt 60 -and -not $root; $i++) {
    Start-Sleep -Milliseconds 500
    foreach ($w in [System.Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $pc)) { if ($w.Current.Name -eq 'Portable Game Hub') { $root = $w } }
}
Check ($null -ne $root) "window opened with the title 'Portable Game Hub'"
function Step([string]$m) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $m) }
function Find-ById([string]$id) { $c = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id); return $root.FindFirst('Descendants', $c) }
Step 'window found, locating buttons'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class Mouse { [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, UIntPtr e); [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); }'
function Click-At($el, [int]$times) {
    try { [void][Mouse]::SetForegroundWindow([IntPtr]$root.Current.NativeWindowHandle) } catch {}   # a window started hidden can sit behind other windows; real mouse clicks would hit those
    Start-Sleep -Milliseconds 300
    $r = $el.Current.BoundingRectangle
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
    Start-Sleep -Milliseconds 150
    for ($k = 0; $k -lt $times; $k++) { [Mouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [Mouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 60 }
}
Step 'window found, locating the game grid'
$gl = $null; for ($w0 = 0; $w0 -lt 60 -and -not $gl; $w0++) { $gl = Find-ById 'GameList'; if (-not $gl) { Start-Sleep -Milliseconds 500 } }
Check ($null -ne $gl) 'game grid exists'
Check ($null -ne (Find-ById 'BarTitle')) 'info bar exists'
Check ($null -eq (Find-ById 'PlayButton')) 'the old PLAY button column is gone (tiles launch)'
$nameCond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Brawlforce')
$tile = $null
for ($w = 0; $w -lt 40 -and -not $tile; $w++) { Start-Sleep -Milliseconds 500; $tile = $root.FindFirst('Descendants', $nameCond) }
Check ($null -ne $tile) 'the Brawlforce tile is in the grid (found by name through UI Automation)'
Start-Sleep -Seconds 4   # let the background exe scan finish
Step 'double-clicking the tile'
$play = $null
for ($try = 0; $try -lt 3 -and -not (Get-Process -Name 'Brawlforce_beta' -ErrorAction SilentlyContinue); $try++) {
    $tile = $root.FindFirst('Descendants', $nameCond); try { $tile.GetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern).ScrollIntoView() } catch {}
    Click-At $tile 2
    Start-Sleep -Seconds 3
}Step 'PLAY invoked'
$resp = @(); $sawGame = $false
for ($i = 0; $i -lt 10; $i++) {
    Start-Sleep -Milliseconds 700
    $sw = [Diagnostics.Stopwatch]::StartNew(); $st = $root.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Current.WindowInteractionState; $null = Find-ById 'FooterText'; $sw.Stop()
    $resp += (($st -ne 'NotResponding') -and $sw.ElapsedMilliseconds -lt 2000)
    if (Get-Process -Name 'Brawlforce_beta' -ErrorAction SilentlyContinue) { $sawGame = $true }
}
Check $sawGame "the dummy game was started by double-clicking its tile"
Check (@($resp | Where-Object { -not $_ }).Count -eq 0) "window stayed responsive while the game ran ($($resp.Count) checks)"
for ($i = 0; $i -lt 30 -and (Get-Process -Name 'Brawlforce_beta' -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
Start-Sleep -Seconds 8
# the console lives in the CONSOLE tab; select it first (an unselected tab is not in the UI Automation tree)
try { $tabs = Find-ById 'MainTabs'; foreach ($ti in $tabs.FindAll('Children', [System.Windows.Automation.Condition]::TrueCondition)) { if ($ti.Current.Name -eq 'CONSOLE') { $ti.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select() } } } catch {}
Start-Sleep -Milliseconds 800
$con = $null; for ($w1 = 0; $w1 -lt 20 -and -not $con; $w1++) { $con = Find-ById 'ConsoleOutput'; if (-not $con) { Start-Sleep -Milliseconds 500 } }
$txt = ''
if ($con) { try { $txt = $con.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1) } catch { try { $txt = $con.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { $txt = "(could not read: $($_.Exception.Message))" } } }
Step ("console control found: $($null -ne $con); text length: $($txt.Length); build banner: $(if ($txt -match 'Update 4\.1') { '4.1' } elseif ($txt -match 'Update 4') { '4 (old)' } else { '?' })")
Check ($txt -match 'Game is running') "CONSOLE shows the game running"
Check ($txt -match 'Game closed') "CONSOLE shows the game closed"
Check ($txt -match 'Ready\.') "dashboard returned to Ready"
Check ($txt -match 'TEST MODE') "TEST MODE banner shown (PGH_TEST_PROFILE is set)"
Check (($root.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Current.WindowInteractionState) -ne 'NotResponding') "window responsive after the game exited"
$wp = $root.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern); $wp.Close()
[void]$p.WaitForExit(10000)
Check $p.HasExited "window closes cleanly"
$e = ''; if (Test-Path $err) { $e = (Get-Content $err -Raw) }
Check ([string]::IsNullOrWhiteSpace($e)) "no errors written to stderr$(if ($e) { ': ' + $e.Substring(0,[Math]::Min(300,$e.Length)) })"
Write-Host "`nWINDOW RESULT: $($script:pass) passed, $($script:fail) failed"
if ($txt) { Write-Host "`n--- console text ---"; $txt }
exit $script:fail
