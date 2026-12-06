# Portable System - Release 1.3 (Windows PowerShell 5.1)  [Release 1.2 SteamGridDB artwork + Steam-library style cover grid: 2:3 art-only tiles, corner badges, animated selection]
# Keep this file in the SSD's "Portable System" folder and start it with "Start Portable Game Hub.vbs".
# Universal Portable Save Manager: no per-game BAT/PS1 launchers are needed.
# Configuration: PortableGameHub.json (same folder). PortableSaves.json from Update 3 is only READ (once, to migrate).
#
# Test-only switches. They do NOTHING unless the environment variable is set; a normal launch never sets them.
#   PGH_TEST_PROFILE = <folder>   every Windows save location (%APPDATA%, Documents, Public ...) is mapped under <folder>
#   PGH_HEADLESS     = 1          load the functions only, without opening the window (used by the test harness)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
# PowerShell 5.1 otherwise writes some arrays as {"value":[...],"Count":n} in JSON.
try { Remove-TypeData -TypeName System.Array -ErrorAction Stop } catch {}

# ============================================================ paths / state
$script:HubDir = $PSScriptRoot
$script:SsdRoot = (Split-Path -Parent $PSScriptRoot).TrimEnd('\')
$script:GamesRoot = Join-Path $script:SsdRoot "Games"
$script:SavesRoot = Join-Path $script:SsdRoot "Game Saves"
$script:BackupRoot = Join-Path $script:SavesRoot "_Backups"
$script:ConfigPath = Join-Path $script:HubDir "PortableGameHub.json"
$script:OldSavesPath = Join-Path $script:HubDir "PortableSaves.json"     # Update 3 rules file: READ ONLY
$script:Games = @()
$script:SelectedIndex = 0
$script:Notes = New-Object System.Collections.Generic.List[string]
$script:CfgReadFailed = $false
$script:CfgChanged = $false
$script:Window = $null
$script:ConsoleOutput = $null
$script:HeadlessLog = New-Object System.Collections.Generic.List[string]

# Session state: the UI thread never waits; the timer advances one step per tick.
$script:Busy = $false
$script:Sess = $null
$script:InTick = $false
$script:Scan = $null

# ---- Windows save-location tokens, resolved on whichever PC the SSD is plugged into
$script:TestProfile = $null
if ($env:PGH_TEST_PROFILE) { $script:TestProfile = $env:PGH_TEST_PROFILE.Trim().TrimEnd('\') }
if ($script:TestProfile) {
    $tp = $script:TestProfile
    $script:Tokens = @(
        @{ T = '%LOCALLOW%';     P = (Join-Path $tp 'AppData\LocalLow') },
        @{ T = '%MYDOCUMENTS%';  P = (Join-Path $tp 'Documents') },
        @{ T = '%SAVEDGAMES%';   P = (Join-Path $tp 'Saved Games') },
        @{ T = '%LOCALAPPDATA%'; P = (Join-Path $tp 'AppData\Local') },
        @{ T = '%APPDATA%';      P = (Join-Path $tp 'AppData\Roaming') },
        @{ T = '%PUBLIC%';       P = (Join-Path $tp 'Public') },
        @{ T = '%USERPROFILE%';  P = $tp }
    )
} else {
    $script:Tokens = @(
        @{ T = '%LOCALLOW%';     P = (Join-Path $env:USERPROFILE 'AppData\LocalLow') },
        @{ T = '%MYDOCUMENTS%';  P = [Environment]::GetFolderPath('MyDocuments') },
        @{ T = '%SAVEDGAMES%';   P = (Join-Path $env:USERPROFILE 'Saved Games') },
        @{ T = '%LOCALAPPDATA%'; P = $env:LOCALAPPDATA },
        @{ T = '%APPDATA%';      P = $env:APPDATA },
        @{ T = '%PUBLIC%';       P = $env:PUBLIC },
        @{ T = '%USERPROFILE%';  P = $env:USERPROFILE }
    ) | Where-Object { $_.P }
}
function Token-Path([string]$token) { foreach ($t in $script:Tokens) { if ($t.T -eq $token) { return $t.P } }; return $null }

# ============================================================ controller interop
if (-not ("PGH.Input" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace PGH {
  [StructLayout(LayoutKind.Sequential)] public struct XINPUT_GAMEPAD {
    public ushort wButtons; public byte bLeftTrigger; public byte bRightTrigger;
    public short sThumbLX; public short sThumbLY; public short sThumbRX; public short sThumbRY;
  }
  [StructLayout(LayoutKind.Sequential)] public struct XINPUT_STATE { public uint dwPacketNumber; public XINPUT_GAMEPAD Gamepad; }
  [StructLayout(LayoutKind.Sequential)] public struct JOYINFOEX {
    public uint dwSize; public uint dwFlags; public uint dwXpos; public uint dwYpos;
    public uint dwZpos; public uint dwRpos; public uint dwUpos; public uint dwVpos;
    public uint dwButtons; public uint dwButtonNumber; public uint dwPOV;
    public uint dwReserved1; public uint dwReserved2;
  }
  public static class Input {
    [DllImport("xinput1_4.dll", EntryPoint="XInputGetState")] public static extern uint XInputGetState(uint index, out XINPUT_STATE state);
    [DllImport("winmm.dll")] public static extern int joyGetPosEx(uint id, ref JOYINFOEX info);
  }
}
"@
}

# ============================================================ console output (works with or without the window)
function Write-Console([string]$Message) {
    try { Hist-Capture $Message } catch {}
    $line = "[" + (Get-Date).ToString("HH:mm:ss") + "] " + $Message
    if ($script:ConsoleOutput) {
        Add-ConsoleLine ((Get-Date).ToString("HH:mm:ss")) $Message
    } else {
        $script:HeadlessLog.Add($line)
        if ($env:PGH_QUIET -ne '1') { Write-Host $line }
    }
}
$script:ConBrushes = $null
function Get-ConBrush([string]$hex) {
    if (-not $script:ConBrushes) { $script:ConBrushes = @{} }
    if (-not $script:ConBrushes.ContainsKey($hex)) {
        $b = [System.Windows.Media.SolidColorBrush][System.Windows.Media.ColorConverter]::ConvertFromString($hex)
        $b.Freeze(); $script:ConBrushes[$hex] = $b
    }
    return $script:ConBrushes[$hex]
}
# Colours one CONSOLE line: red = error, amber = warning, green = ok/verified, cyan = launcher, dim = separators.
function Add-ConsoleLine([string]$stamp, [string]$msg) {
    $hex = '#D5E0F2'
    if ($msg -match '^[=\-]{8,}') { $hex = '#47587A' }
    elseif ($msg -match 'ERROR|FAILED|did not succeed|NOT started|Timer error|Session error') { $hex = '#FF8585' }
    elseif ($msg -match 'WARNING|NOTE:|Cancelled|cancelled|DIFFERS|stale|not touched|Stopping') { $hex = '#FFCB6B' }
    elseif ($msg -match 'verified|Ready\.|synchronised|copied back|Junction intact|Junction verified|is running|Session finished') { $hex = '#7FE3A8' }
    elseif ($msg -match '^\[Launcher\]') { $hex = '#7DD3FC' }
    $p = New-Object System.Windows.Documents.Paragraph
    $p.Margin = New-Object System.Windows.Thickness(0, 0, 0, 2)
    $r1 = New-Object System.Windows.Documents.Run("$stamp  "); $r1.Foreground = (Get-ConBrush '#5E7194')
    $tag = ''; $body = $msg
    if ($msg -match '^(\[(?:Launcher|Save Manager)\])\s*(.*)$') { $tag = $Matches[1]; $body = $Matches[2] }
    [void]$p.Inlines.Add($r1)
    if ($tag) {
        $r2 = New-Object System.Windows.Documents.Run("$tag  "); $r2.FontWeight = [System.Windows.FontWeights]::Bold
        $r2.Foreground = (Get-ConBrush $(if ($tag -eq '[Launcher]') { '#38BDF8' } else { '#A78BFA' }))
        [void]$p.Inlines.Add($r2)
    }
    $r3 = New-Object System.Windows.Documents.Run($body); $r3.Foreground = (Get-ConBrush $hex)
    [void]$p.Inlines.Add($r3)
    $script:ConsoleOutput.Document.Blocks.Add($p)
    $script:ConsoleOutput.ScrollToEnd()
}
function Write-SM([string]$m) { Write-Console "[Save Manager] $m" }
function Write-LN([string]$m) { Write-Console "[Launcher] $m" }
function Set-Footer([string]$t) { if ($script:FooterText) { $script:FooterText.Text = $t } }

# ============================================================ controller input: pure mapping + edge tracker (no window needed)
# Events produced for the UI: Up Down Left Right A B LB RB.
# XInput:  D-pad Up 0x0001, Down 0x0002, Left 0x0004, Right 0x0008, LB 0x0100, RB 0x0200, A 0x1000, B 0x2000; left stick beyond +-18000.
# WinMM (DirectInput pads, e.g. PlayStation without an XInput wrapper): POV hat, buttons 1/2 = A (Square/Cross), 3 = B (Circle), 5/6 = LB/RB.
# Release 1.0 adds X 0x4000, Y 0x8000, Start 0x0010, Back 0x0020 and the triggers (>100 of 255). WinMM: Triangle = Y, L2/R2 = LT/RT, Share = Back, Options = Start.
$script:PadKeys = @('A', 'B', 'LB', 'RB', 'X', 'Y', 'Start', 'Back', 'LT', 'RT')
function New-PadState { return @{ Up = $false; Down = $false; Left = $false; Right = $false; A = $false; B = $false; LB = $false; RB = $false; X = $false; Y = $false; Start = $false; Back = $false; LT = $false; RT = $false } }
function Convert-XInputState([int]$buttons, [int]$lx, [int]$ly, [int]$lt = 0, [int]$rt = 0) {
    $s = New-PadState
    if ($buttons -band 0x0001) { $s.Up = $true }
    if ($buttons -band 0x0002) { $s.Down = $true }
    if ($buttons -band 0x0004) { $s.Left = $true }
    if ($buttons -band 0x0008) { $s.Right = $true }
    $ax = [Math]::Abs($lx); $ay = [Math]::Abs($ly)
    if ($ay -gt 18000 -and $ay -ge $ax) { if ($ly -gt 0) { $s.Up = $true } else { $s.Down = $true } }
    elseif ($ax -gt 18000) { if ($lx -gt 0) { $s.Right = $true } else { $s.Left = $true } }
    if ($buttons -band 0x1000) { $s.A = $true }
    if ($buttons -band 0x2000) { $s.B = $true }
    if ($buttons -band 0x0100) { $s.LB = $true }
    if ($buttons -band 0x0200) { $s.RB = $true }
    if ($buttons -band 0x4000) { $s.X = $true }
    if ($buttons -band 0x8000) { $s.Y = $true }
    if ($buttons -band 0x0010) { $s.Start = $true }
    if ($buttons -band 0x0020) { $s.Back = $true }
    if ($lt -gt 100) { $s.LT = $true }
    if ($rt -gt 100) { $s.RT = $true }
    return $s
}
# ---- DirectInput / WinMM button map. Values are bit masks of the joyGetPosEx dwButtons value: button number N (0-based) = 1 shl N.
#     Typical generic DualShock 4 / DualSense in WinMM:  0 Square, 1 Cross, 2 Circle, 3 Triangle, 4 L1, 5 R1, 6 L2, 7 R2, 8 Share, 9 Options.
#     If a pad reports different numbers, change ONLY this table (use MORE > CONTROLLER TEST to read the numbers: "DirectInput pad ... buttons 0x..").
#     A = Square OR Cross on purpose: Cross is the same physical position as the Xbox A button, and some pads report it as button 0.
$script:DInputMap = [ordered]@{ A = 3; B = 4; Y = 8; LB = 16; RB = 32; LT = 64; RT = 128; Back = 256; Start = 512; X = 0 }
function Convert-WinMMState([uint32]$pov, [uint32]$btn) {
    $s = New-PadState
    if ($pov -eq 0 -or $pov -eq 4500 -or $pov -eq 31500) { $s.Up = $true }
    elseif ($pov -eq 18000 -or $pov -eq 13500 -or $pov -eq 22500) { $s.Down = $true }
    elseif ($pov -eq 9000) { $s.Right = $true }
    elseif ($pov -eq 27000) { $s.Left = $true }
    foreach ($k in $script:DInputMap.Keys) { $m = [uint32]$script:DInputMap[$k]; if ($m -ne 0 -and ($btn -band $m) -ne 0) { $s[$k] = $true } }
    return $s
}
function Merge-PadState($a, $b) { foreach ($k in @($a.Keys)) { if ($b[$k]) { $a[$k] = $true } }; return $a }
# Reads every pad. WinMM is only consulted when no XInput pad is connected: an Xbox pad also shows up in WinMM
# (its B button is WinMM button 2) and would otherwise be counted twice.
# ---- focus gate: the pad only controls the hub while the hub (or one of its own dialogs) is the active window.
Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
namespace PGH { public static class Fg {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  public static uint ForegroundPid() { uint p; IntPtr h = GetForegroundWindow(); if (h == IntPtr.Zero) return 0; GetWindowThreadProcessId(h, out p); return p; }
} }
"@ -ErrorAction SilentlyContinue
$script:FocusProbe = $null          # tests can replace this (scriptblock returning $true/$false)
$script:PadGate = @{ Active = $false; Wait = $true; ResumeAt = [datetime]::MinValue }
$script:GraceMs = 500
function Test-HubActive {
    if ($script:FocusProbe) { try { return [bool](& $script:FocusProbe) } catch { return $false } }
    if ($env:PGH_HEADLESS -eq '1' -or -not $script:Window) { return $true }
    try {
        if ([PGH.Fg]::ForegroundPid() -ne [uint32]$PID) { return $false }          # another app (or the game) has the foreground
        if ($script:Window.WindowState -eq 'Minimized') { return $false }
        if ($script:Window.IsActive) { return $true }
        foreach ($c in @($script:DlgStack)) { if ($c.WinRef -and $c.WinRef.IsActive) { return $true } }
        return $false
    } catch { return $false }
}
function Get-PadState {
    $active = Test-HubActive
    $g = $script:PadGate
    if (-not $active) { $g.Active = $false; $g.Wait = $true; return (New-PadState) }
    $raw = Get-PadRawState
    $now = Get-Date
    if (-not $g.Active) { $g.Active = $true; $g.Wait = $true; $g.ResumeAt = $now.AddMilliseconds($script:GraceMs) }   # focus just came back
    if ($g.Wait) {
        $held = $false; foreach ($k in (@('Up', 'Down', 'Left', 'Right') + $script:PadKeys)) { if ($raw[$k]) { $held = $true } }
        if ($held) { $g.ResumeAt = $now.AddMilliseconds($script:GraceMs) }      # anything still held must be let go first
        elseif ($now -ge $g.ResumeAt) { $g.Wait = $false }
        if ($g.Wait) { return (New-PadState) }
    }
    return $raw
}
function Get-PadRawState {
    $s = New-PadState; $xin = $false
    for ($i = 0; $i -lt 4; $i++) {
        $state = New-Object PGH.XINPUT_STATE
        if ([PGH.Input]::XInputGetState([uint32]$i, [ref]$state) -eq 0) {
            $xin = $true; $script:PadKind = 'Xbox'
            [void](Merge-PadState $s (Convert-XInputState ([int]$state.Gamepad.wButtons) ([int]$state.Gamepad.sThumbLX) ([int]$state.Gamepad.sThumbLY) ([int]$state.Gamepad.bLeftTrigger) ([int]$state.Gamepad.bRightTrigger)))
        }
    }
    if (-not $xin) {
        for ($i = 0; $i -lt 4; $i++) {
            $ji = New-Object PGH.JOYINFOEX
            $ji.dwSize = 52
            $ji.dwFlags = 0xFF
            if ([PGH.Input]::joyGetPosEx([uint32]$i, [ref]$ji) -eq 0) { $script:PadKind = 'PlayStation'; [void](Merge-PadState $s (Convert-WinMMState $ji.dwPOV $ji.dwButtons)) }
        }
    }
    return $s
}
# Edge tracker: A/B/LB/RB fire once per press; directions fire on press, then repeat while held (350 ms, then every 170 ms).
# A tracker starts "stale": its first poll only records what is already held, so a button that opened a dialog cannot also press inside it.
function New-PadTracker { return @{ Prev = @{ A = $false; B = $false; LB = $false; RB = $false; X = $false; Y = $false; Start = $false; Back = $false; LT = $false; RT = $false }; Dir = $null; Block = $null; LastNav = [datetime]::MinValue; Delay = 350; Stale = $true } }
function Step-PadTracker($tr, $st, [datetime]$now) {
    $ev = @()
    $dir = $null
    if ($st.Up) { $dir = 'Up' } elseif ($st.Down) { $dir = 'Down' } elseif ($st.Left) { $dir = 'Left' } elseif ($st.Right) { $dir = 'Right' }
    if ($tr.Stale) {
        $tr.Stale = $false; $tr.Block = $dir; $tr.Dir = $null; $tr.LastNav = $now; $tr.Delay = 350
        foreach ($k in $script:PadKeys) { $tr.Prev[$k] = [bool]$st[$k] }
        return @()
    }
    if ($tr.Block) { if ($dir -eq $tr.Block) { $dir = $null } else { $tr.Block = $null } }
    if ($dir) {
        if ($dir -ne $tr.Dir) { $ev += $dir; $tr.LastNav = $now; $tr.Delay = 350 }
        elseif (($now - $tr.LastNav).TotalMilliseconds -ge $tr.Delay) { $ev += $dir; $tr.LastNav = $now; $tr.Delay = 170 }
    }
    $tr.Dir = $dir
    foreach ($k in $script:PadKeys) { if ($st[$k] -and -not $tr.Prev[$k]) { $ev += $k }; $tr.Prev[$k] = [bool]$st[$k] }
    return $ev
}

# ============================================================ shared WPF styles (main window + in-app dialogs)
$script:SharedStylesXaml = @'
    <!-- ===== buttons: rounded, hover, press, disabled and a bright yellow FOCUS RING (Tag="F" = focused by controller/keyboard) ===== -->
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="Background" Value="#22304D"/>
      <Setter Property="BorderBrush" Value="#3A4D75"/>
      <Setter Property="BorderThickness" Value="2"/>
      <Setter Property="Padding" Value="22,12"/>
      <Setter Property="FontSize" Value="22"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="8"/>
      <Setter Property="HorizontalContentAlignment" Value="Center"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Border x:Name="Ring" Margin="-7" CornerRadius="21" BorderBrush="#FFE680" BorderThickness="4" Opacity="0" IsHitTestVisible="False">
                <Border.Effect><DropShadowEffect Color="#FFD84D" BlurRadius="26" ShadowDepth="0" Opacity="0.9"/></Border.Effect>
              </Border>
              <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                      BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="14" Padding="{TemplateBinding Padding}">
                <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
              </Border>
              <Border x:Name="Hover" Background="#FFFFFF" Opacity="0" CornerRadius="14" IsHitTestVisible="False"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Hover" Property="Opacity" Value="0.14"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#5CC4FF"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Bd" Property="BorderBrush" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="Tag" Value="F">
                <Setter TargetName="Ring" Property="Opacity" Value="1"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#FFFFFF"/>
                <Setter TargetName="Hover" Property="Opacity" Value="0.18"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Hover" Property="Opacity" Value="0.30"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.4"/>
                <Setter Property="Foreground" Value="#9AA9C4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== dark, slim scrollbar ===== -->
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="14"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb"><Border CornerRadius="6" Background="#3C4F78" Margin="3,2"/></ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
'@

# ============================================================ in-app dialogs (controller + keyboard + mouse)
$script:DlgStack = New-Object System.Collections.ArrayList
$script:MainPad = New-PadTracker

$script:DlgSkeleton = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Portable Game Hub" WindowStyle="None" ResizeMode="NoResize" ShowInTaskbar="False" SizeToContent="Height"
        Background="#0E1526" Foreground="#F4F7FF" FontFamily="Segoe UI" UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Window.Resources>
@@STYLES@@
    <Style x:Key="DlgItem" TargetType="ListBoxItem">
      <Setter Property="Margin" Value="0,0,0,8"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="Bd" Background="#141D33" BorderBrush="#26365A" BorderThickness="3" CornerRadius="14" Padding="20,12">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="#3F5A92"/></Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#1B4C94"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#FFE680"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Border Name="DFrame" BorderBrush="#7AD0FF" BorderThickness="4" Background="#0E1526">
    <Grid Margin="44,34,44,28">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <TextBlock Name="DTitle" Grid.Row="0" FontSize="36" FontWeight="Bold" Foreground="#FFFFFF" TextWrapping="Wrap" Margin="0,0,150,0"/>
      <Button Name="DBack" Grid.Row="0" Content="BACK" ToolTip="Back / close this panel  (Esc)" Focusable="False" FontSize="16" Padding="18,6" HorizontalAlignment="Right" VerticalAlignment="Top"/>
      <ScrollViewer Name="DMsgScroll" Grid.Row="1" VerticalScrollBarVisibility="Hidden" Margin="0,14,0,10" MaxHeight="400">
        <TextBlock Name="DMsg" FontSize="24" Foreground="#DCE6F7" TextWrapping="Wrap" LineHeight="34"/>
      </ScrollViewer>
      <ListBox Name="DList" Grid.Row="2" Visibility="Collapsed" MaxHeight="470" Margin="0,6,0,0" Background="Transparent" BorderThickness="0"
               FontSize="24" Foreground="#FFFFFF" ItemContainerStyle="{StaticResource DlgItem}" ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
      <StackPanel Name="DRows" Grid.Row="2" Visibility="Collapsed" Margin="0,6,0,0"/>
      <StackPanel Name="DButtons" Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,10,0,0"/>
      <TextBlock Name="DHint" Grid.Row="4" FontSize="18" Foreground="#9FB6DA" HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" Margin="0,16,0,0"/>
    </Grid>
  </Border>
</Window>
'@

function New-DlgCtx([string]$title, [string]$accent, [string]$hint) {
    $w = [Windows.Markup.XamlReader]::Parse($script:DlgSkeleton.Replace('@@STYLES@@', $script:SharedStylesXaml))
    $c = @{ W = $w; Items = @(); Actions = @(); Index = 0; Result = $null; Closed = $false; State = @{}; OnEvent = $null; OnPick = $null; OnBack = $null; OnKey = $null; OnText = $null; OnTick = $null; FullSize = $false }
    foreach ($n in 'DFrame', 'DTitle', 'DMsgScroll', 'DMsg', 'DList', 'DRows', 'DButtons', 'DHint') { $c[$n] = $w.FindName($n) }
    $c.DTitle.Text = $title
    $c.DTitle.Foreground = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($accent)
    $c.DFrame.BorderBrush = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($accent)
    $c.DHint.Text = $hint
    $w.Tag = $c
    return $c
}
function Dlg-SetFocus($ctx, [int]$i) {
    $items = @($ctx.Items)
    if ($items.Count -eq 0) { return }
    $i = [Math]::Max(0, [Math]::Min($items.Count - 1, $i))
    $ctx.Index = $i
    for ($k = 0; $k -lt $items.Count; $k++) { $items[$k].Tag = $(if ($k -eq $i) { 'F' } else { $null }) }
    try { [void]$items[$i].Focus(); $items[$i].BringIntoView() } catch {}
}
function Dlg-Move($ctx, [int]$d) { Dlg-SetFocus $ctx ($ctx.Index + $d) }
function Dlg-Click($ctx) {
    $items = @($ctx.Items)
    if ($items.Count -eq 0) { return }
    $b = $items[$ctx.Index]
    if ($b.IsEnabled) { $b.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
}
# Mouse or keyboard click on a dialog button: remember which one, then run its action.
function Invoke-DlgClick($btn) {
    $w = [System.Windows.Window]::GetWindow($btn); if (-not $w) { return }
    $ctx = $w.Tag
    $i = [array]::IndexOf(@($ctx.Items), $btn)
    if ($i -lt 0) { return }
    Dlg-SetFocus $ctx $i
    $act = $ctx.Actions[$i]
    if ($act) { & $act $ctx }
}
function Add-DlgButton($ctx, $btn, [scriptblock]$action, $parent) {
    $btn.Name = 'DB' + @($ctx.Items).Count
    $btn.Add_Click({ param($s, $e) try { Invoke-DlgClick $s } catch { Write-Console "Dialog error: $($_.Exception.Message)" } })
    $ctx.Items = @($ctx.Items) + @($btn)
    $ctx.Actions = @($ctx.Actions) + @($action)
    [void]$parent.Children.Add($btn)
}
function Dlg-Close($ctx, $result) { $ctx.Result = $result; $ctx.Closed = $true; try { $ctx.W.Close() } catch {} }
function Dlg-Key($sender, $e) {
    $ctx = $sender.Tag; if (-not $ctx -or -not $ctx.OnEvent) { return }
    if ($ctx.OnKey) { if (& $ctx.OnKey $ctx $e) { $e.Handled = $true; return } }
    $ev = $null
    switch ($e.Key.ToString()) {
        'Up' { $ev = 'Up' } 'Down' { $ev = 'Down' } 'Left' { $ev = 'Left' } 'Right' { $ev = 'Right' }
        'Return' { $ev = 'A' } 'Escape' { $ev = 'B' } 'Back' { $ev = 'B' } 'Prior' { $ev = 'LB' } 'Next' { $ev = 'RB' }
    }
    if ($ev) { $e.Handled = $true; Play-Ui (Sound-For $ev); & $ctx.OnEvent $ctx $ev }
}
function Dlg-PadTick($ctx) {
    try {
        try { Step-Sgdb } catch {}      # background SteamGridDB jobs keep finishing while a dialog is open
        if ($ctx.Closed -or $script:DlgStack.Count -eq 0) { return }
        if ($ctx.OnTick) { try { & $ctx.OnTick $ctx } catch {} ; if ($ctx.Closed) { return } }
        if (-not [object]::ReferenceEquals($script:DlgStack[$script:DlgStack.Count - 1], $ctx)) { $ctx.Tracker.Stale = $true; return }
        foreach ($ev in @(Step-PadTracker $ctx.Tracker (Get-PadState) (Get-Date))) {
            if ($ctx.Closed) { break }
            Play-Ui (Sound-For $ev)
            & $ctx.OnEvent $ctx $ev
        }
    } catch { try { Write-Console "Dialog error: $($_.Exception.Message)" } catch {} }
}
# Shows a prepared dialog modally. The dialog polls the controller itself; the main window ignores the pad while any dialog is open.
function Show-PadModal($ctx) {
    $w = $ctx.W
    try {
        $owner = $null
        if ($script:DlgStack.Count -gt 0) { $owner = $script:DlgStack[$script:DlgStack.Count - 1].W } elseif ($script:Window) { $owner = $script:Window }
        if ($owner) { $w.Owner = $owner; $w.WindowStartupLocation = 'CenterOwner' } else { $w.WindowStartupLocation = 'CenterScreen' }
    } catch { $w.WindowStartupLocation = 'CenterScreen' }
    $wa = [System.Windows.SystemParameters]::WorkArea
    $sc = Get-UiScale $wa.Width $wa.Height
    try { $ctx.DFrame.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($sc, $sc) } catch {}
    try { $ctx.DHint.Text = Expand-Glyphs $ctx.DHint.Text } catch {}
    $w.Width = [Math]::Min($wa.Width * 0.96, 1440 * $sc); $w.MaxHeight = $wa.Height * 0.95
    if ($ctx.FullSize) { $w.Width = [Math]::Max(900, $wa.Width * 0.9); $w.Height = [Math]::Max(600, $wa.Height * 0.9); $w.MaxHeight = $wa.Height }
    $w.Add_PreviewTextInput({ param($s, $e) try { $cx = $s.Tag; if ($cx.OnText) { & $cx.OnText $cx $e.Text; $e.Handled = $true } } catch {} })
    $ctx.Tracker = New-PadTracker
    $back = $w.FindName('DBack')
    if ($back) { $back.Add_Click({ param($s, $e) try { $cx = [System.Windows.Window]::GetWindow($s).Tag; if ($cx.OnEvent) { Play-Ui (Sound-For 'B'); & $cx.OnEvent $cx 'B' } } catch { Write-Console "Dialog error: $($_.Exception.Message)" } }) }
    $w.Add_PreviewKeyDown({ param($s, $e) try { Dlg-Key $s $e } catch { Write-Console "Dialog error: $($_.Exception.Message)" } })
    $w.Add_Loaded({ param($s, $e) try { Dlg-SetFocus $s.Tag $s.Tag.Index; [void]$s.Activate(); if ($s.Tag.DMsgScroll.ScrollableHeight -gt 0 -and $s.Tag.DTitle.Text -ne 'Key') { $s.Tag.DHint.Text = "UP / DOWN scrolls the text.   " + $s.Tag.DHint.Text } } catch {} })
    $t = New-Object Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(60)
    $t.Tag = $ctx
    $t.Add_Tick({ param($s, $e) Dlg-PadTick $s.Tag })
    $ctx.WinRef = $w
    [void]$script:DlgStack.Add($ctx)
    $t.Start()
    try { [void]$w.ShowDialog() }
    finally {
        $t.Stop()
        $script:DlgStack.Remove($ctx)
        if ($script:DlgStack.Count -eq 0) { $script:MainPad.Stale = $true }
    }
    return $ctx.Result
}

# ---- message dialog with big buttons. Returns the index of the chosen button (the cancel index for B / Esc).
function Dlg-MessageEvent($ctx, [string]$ev) {
    switch ($ev) {
        'Left' { Dlg-Move $ctx -1 }
        'Right' { Dlg-Move $ctx 1 }
        'Up' { if ($ctx.DMsgScroll.ScrollableHeight -gt 0 -and $ctx.DMsgScroll.VerticalOffset -gt 0) { $ctx.DMsgScroll.ScrollToVerticalOffset([Math]::Max(0, $ctx.DMsgScroll.VerticalOffset - 68)) } else { Dlg-Move $ctx -1 } }
        'Down' { if ($ctx.DMsgScroll.ScrollableHeight -gt 0 -and $ctx.DMsgScroll.VerticalOffset -lt $ctx.DMsgScroll.ScrollableHeight) { $ctx.DMsgScroll.ScrollToVerticalOffset($ctx.DMsgScroll.VerticalOffset + 68) } else { Dlg-Move $ctx 1 } }
        'A' { Dlg-Click $ctx }
        'B' { Dlg-Close $ctx $ctx.State.Cancel }
    }
}
function Show-PadMessage([string]$text, [string]$title, [string[]]$labels, [int]$default, [int]$cancel, [string]$accent = '#FFCB6B') {
    $c = New-DlgCtx $title $accent 'D-PAD / STICK  MOVE      {A}  CHOOSE      {B}  CANCEL'
    $c.DMsg.Text = $text
    $c.State.Cancel = $cancel; $c.Result = $cancel; $c.Index = $default
    $c.OnEvent = ${function:Dlg-MessageEvent}
    $i = 0
    foreach ($l in $labels) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $l; $b.MinWidth = 230; $b.FontSize = 26; $b.Padding = '26,16'; $b.Margin = '12,8,12,8'
        if ($i -eq $default) { $b.Background = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#1F6FD0') }
        Add-DlgButton $c $b ({ param($ctx) Dlg-Close $ctx $ctx.Index }) $c.DButtons
        $i++
    }
    return [int](Show-PadModal $c)
}
function Ask-YesNo([string]$text, [string]$title) {
    return ((Show-PadMessage $text $title @('YES', 'NO') 1 1 '#FFCB6B') -eq 0)
}
function Ask-YesNoCancel([string]$text, [string]$title) {
    $r = Show-PadMessage $text $title @('YES', 'NO', 'CANCEL') 2 2 '#7AD0FF'
    return @('Yes', 'No', 'Cancel')[$r]
}

# ---- on-screen controller keyboard (also accepts a real keyboard). Returns the typed name or $null.
#      D-pad moves, A types the focused key, LB = backspace, RB = space, B = cancel, Enter (real keyboard) = OK.
$script:KbRows = @('1234567890', 'qwertyuiop', 'asdfghjkl-', "zxcvbnm._'")
function Kb-Refresh($ctx) {
    $st = $ctx.State
    $st.TextBlock.Text = $(if ($st.Mask) { ([string][char]0x25CF) * $st.Text.Length } else { $st.Text }) + '_'
    for ($i = 0; $i -lt $st.Keys.Count; $i++) {
        $k = [string]$st.Keys[$i]
        if ($k.Length -eq 1 -and [char]::IsLetter($k[0])) { $ctx.Items[$i].Content = $(if ($st.Shift) { $k.ToUpper() } else { $k.ToLower() }) }
    }
    $st.ShiftBtn.Content = $(if ($st.Shift) { 'SHIFT  ON' } else { 'SHIFT' })
}
function Kb-Add($ctx, [string]$s) {
    $st = $ctx.State
    foreach ($ch in $s.ToCharArray()) {
        if ((-not $st.Free -and '\/:*?"<>|'.IndexOf($ch) -ge 0) -or [char]::IsControl($ch)) { continue }
        if ($st.Text.Length -ge $(if ($st.Free) { 300 } else { 80 })) { break }
        $st.Text += [string]$ch
    }
    Kb-Refresh $ctx
}
function Kb-Back($ctx) { $st = $ctx.State; if ($st.Text.Length -gt 0) { $st.Text = $st.Text.Substring(0, $st.Text.Length - 1) }; Kb-Refresh $ctx }
function Kb-Accept($ctx) {
    $n = $(if ($ctx.State.Free) { $ctx.State.Text.Trim() } else { $ctx.State.Text.Trim().TrimEnd('.').Trim() })
    if (-not $n -and -not $ctx.State.AllowEmpty) { $ctx.DMsg.Text = 'Type a name first (A on a letter), then choose OK.'; return }
    Dlg-Close $ctx $n
}
function Kb-Press($ctx) {
    $st = $ctx.State; $k = [string]$st.Keys[$ctx.Index]
    switch ($k) {
        'SHIFT' { $st.Shift = -not $st.Shift; Kb-Refresh $ctx }
        'SPACE' { Kb-Add $ctx ' ' }
        'DEL' { Kb-Back $ctx }
        'OK' { Kb-Accept $ctx }
        'CANCEL' { Dlg-Close $ctx $null }
        default { Kb-Add $ctx $(if ($st.Shift) { $k.ToUpper() } else { $k.ToLower() }) }
    }
}
function Kb-Move($ctx, [int]$dr, [int]$dc) {
    $st = $ctx.State; $i = $ctx.Index
    $r = 0; for ($k = 0; $k -lt $st.RowStarts.Count; $k++) { if ($st.RowStarts[$k] -le $i) { $r = $k } }
    $c = $i - $st.RowStarts[$r]
    if ($dr -ne 0) {
        $r2 = [Math]::Max(0, [Math]::Min($st.RowStarts.Count - 1, $r + $dr))
        if ($r2 -eq $r) { return }
        if ($st.RowLens[$r] -gt $st.RowLens[$r2]) { $c2 = [int][Math]::Floor($c * $st.RowLens[$r2] / $st.RowLens[$r]) }
        elseif ($st.RowLens[$r] -lt $st.RowLens[$r2]) { $c2 = [int]($c * $st.RowLens[$r2] / $st.RowLens[$r] + ($st.RowLens[$r2] / $st.RowLens[$r] - 1) / 2) }
        else { $c2 = $c }
        $c2 = [Math]::Max(0, [Math]::Min($st.RowLens[$r2] - 1, $c2))
        Dlg-SetFocus $ctx ($st.RowStarts[$r2] + $c2)
    } else {
        $c2 = [Math]::Max(0, [Math]::Min($st.RowLens[$r] - 1, $c + $dc))
        Dlg-SetFocus $ctx ($st.RowStarts[$r] + $c2)
    }
}
function Dlg-KeyboardEvent($ctx, [string]$ev) {
    switch ($ev) {
        'Up' { Kb-Move $ctx -1 0 } 'Down' { Kb-Move $ctx 1 0 } 'Left' { Kb-Move $ctx 0 -1 } 'Right' { Kb-Move $ctx 0 1 }
        'A' { Dlg-Click $ctx }
        'B' { Dlg-Close $ctx $null }
        'LB' { Kb-Back $ctx }
        'RB' { Kb-Add $ctx ' ' }
    }
}
# paste (Ctrl+V / Shift+Insert): the clipboard text goes through the same filter as typed keys; control characters (line breaks) are dropped
function Kb-Paste($ctx) { try { if ([System.Windows.Clipboard]::ContainsText()) { Kb-Add $ctx ([System.Windows.Clipboard]::GetText()) } } catch {} }
function Kb-OnKey($ctx, $e) {
    switch ($e.Key.ToString()) {
        'Back' { Kb-Back $ctx; return $true }
        'Space' { Kb-Add $ctx ' '; return $true }
        'Return' { Kb-Accept $ctx; return $true }
        'V' { if ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) { Kb-Paste $ctx; return $true } }
        'Insert' { if ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Shift) { Kb-Paste $ctx; return $true } }
    }
    return $false
}
function Kb-OnText($ctx, [string]$t) { Kb-Add $ctx $t }
function Show-PadKeyboard([string]$title, [string]$initial, [string]$prompt, [bool]$free = $false, [bool]$allowEmpty = $false, [bool]$mask = $false) {
    $c = New-DlgCtx $title '#FFE680' 'D-PAD  MOVE      {A}  TYPE      {LB}  BACKSPACE      {RB}  SPACE      {B}  CANCEL      (real keyboard: type or paste with Ctrl+V, Enter = OK)'
    $c.DMsg.Text = $prompt
    $c.DMsg.FontSize = 20; $c.DMsg.LineHeight = 28; $c.DMsgScroll.MaxHeight = 120
    $c.DRows.Visibility = 'Visible'
    $bc = New-Object System.Windows.Media.BrushConverter
    $st = $c.State
    $st.Text = $(if ($free) { [string]$initial } else { Safe-Name $initial }); $st.Free = $free; $st.AllowEmpty = $allowEmpty; $st.Mask = $mask; $st.Shift = $false; $st.Keys = @(); $st.RowStarts = @(); $st.RowLens = @()
    $box = New-Object System.Windows.Controls.Border
    $box.Background = $bc.ConvertFromString('#070A12'); $box.BorderBrush = $bc.ConvertFromString('#7AD0FF'); $box.BorderThickness = (New-Object System.Windows.Thickness(3))
    $box.CornerRadius = (New-Object System.Windows.CornerRadius(14)); $box.Padding = (New-Object System.Windows.Thickness(22, 10, 22, 10)); $box.Margin = (New-Object System.Windows.Thickness(8, 2, 8, 12))
    $tb = New-Object System.Windows.Controls.TextBlock; $tb.FontSize = 36; $tb.FontWeight = 'SemiBold'; $tb.Foreground = $bc.ConvertFromString('#FFFFFF'); $tb.TextTrimming = 'CharacterEllipsis'
    $box.Child = $tb; $st.TextBlock = $tb
    [void]$c.DRows.Children.Add($box)
    $act = ({ param($ctx) Kb-Press $ctx })
    $n = 0
    foreach ($row in (@($script:KbRows) + $(if ($free) { @($script:KbFreeRow) } else { @() }))) {
        $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'; $sp.HorizontalAlignment = 'Center'
        $st.RowStarts += $n; $st.RowLens += $row.Length
        foreach ($ch in $row.ToCharArray()) {
            $b = New-Object System.Windows.Controls.Button
            $b.Content = [string]$ch; $b.Width = 104; $b.Height = 76; $b.FontSize = 30; $b.Padding = '0'; $b.Margin = '7,5,7,5'
            Add-DlgButton $c $b $act $sp; $st.Keys += [string]$ch; $n++
        }
        [void]$c.DRows.Children.Add($sp)
    }
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'; $sp.HorizontalAlignment = 'Center'
    $st.RowStarts += $n; $st.RowLens += 5
    foreach ($k in 'SHIFT', 'SPACE', 'DEL', 'OK', 'CANCEL') {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $k; $b.Height = 76; $b.FontSize = 24; $b.Margin = '7,10,7,5'
        $b.Width = $(switch ($k) { 'SPACE' { 330 } 'OK' { 190 } default { 190 } })
        if ($k -eq 'OK') { $b.Background = $bc.ConvertFromString('#1F6FD0') }
        if ($k -eq 'SHIFT') { $st.ShiftBtn = $b }
        Add-DlgButton $c $b $act $sp; $st.Keys += $k; $n++
    }
    [void]$c.DRows.Children.Add($sp)
    $c.OnEvent = ${function:Dlg-KeyboardEvent}; $c.OnKey = ${function:Kb-OnKey}; $c.OnText = ${function:Kb-OnText}
    $c.Index = 0
    Kb-Refresh $c
    return (Show-PadModal $c)
}

# ---- in-app browser panel: mode 'exe' (folders + .exe files) or 'folder' (folders + USE THIS FOLDER + NEW FOLDER).
#      Returns the chosen path or $null.  Left list = quick locations, right list = folder contents (loaded a little per timer tick).
#      D-pad/stick Up/Down move, A opens/selects, B goes up (or goes to the quick list, then cancels), LB/RB or Left/Right switch lists.
$script:BrowserSkeleton = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Portable Game Hub" WindowStyle="None" ResizeMode="NoResize" ShowInTaskbar="False"
        Background="#0E1526" Foreground="#F4F7FF" FontFamily="Segoe UI" UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Window.Resources>
@@STYLES@@
    <Style x:Key="BrItem" TargetType="ListBoxItem">
      <Setter Property="Margin" Value="0,0,0,6"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="Bd" Background="#141D33" BorderBrush="#26365A" BorderThickness="3" CornerRadius="12" Padding="16,9">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="#3F5A92"/></Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#14315E"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#4E8CD8"/>
              </Trigger>
              <MultiDataTrigger>
                <MultiDataTrigger.Conditions>
                  <Condition Binding="{Binding Tag, RelativeSource={RelativeSource AncestorType=ListBox}}" Value="A"/>
                  <Condition Binding="{Binding IsSelected, RelativeSource={RelativeSource Self}}" Value="True"/>
                </MultiDataTrigger.Conditions>
                <Setter TargetName="Bd" Property="Background" Value="#1B4C94"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#FFE680"/>
              </MultiDataTrigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <DataTemplate x:Key="BrRow">
      <TextBlock Text="{Binding Label}" Foreground="{Binding Fg}" FontSize="23" TextTrimming="CharacterEllipsis"/>
    </DataTemplate>
  </Window.Resources>
  <Border Name="DFrame" BorderBrush="#7AD0FF" BorderThickness="4" Background="#0E1526">
    <Grid Margin="36,26,36,20">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <TextBlock Name="DTitle" Grid.Row="0" FontSize="34" FontWeight="Bold" Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" Margin="0,0,150,0"/>
      <Button Name="DBack" Grid.Row="0" Content="BACK" ToolTip="Up one level / close  (Esc)" Focusable="False" FontSize="16" Padding="18,6" HorizontalAlignment="Right" VerticalAlignment="Top"/>
      <TextBlock Name="BPath" Grid.Row="1" FontSize="20" Foreground="#9AD7FF" TextTrimming="CharacterEllipsis" Margin="0,6,0,12"/>
      <Grid Grid.Row="2">
        <Grid.ColumnDefinitions><ColumnDefinition Width="440"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <Border Name="BSideFrame" Grid.Column="0" BorderBrush="#26365A" BorderThickness="3" CornerRadius="16" Background="#0A1020" Margin="0,0,18,0" Padding="8">
          <DockPanel>
            <TextBlock DockPanel.Dock="Top" Text="QUICK LOCATIONS" FontSize="16" FontWeight="Bold" Foreground="#8FD0FF" Margin="10,6,0,8"/>
            <ListBox Name="BSide" Tag="I" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource BrItem}" ItemTemplate="{StaticResource BrRow}" ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
          </DockPanel>
        </Border>
        <Border Name="BFileFrame" Grid.Column="1" BorderBrush="#FFE680" BorderThickness="3" CornerRadius="16" Background="#0A1020" Padding="8">
          <DockPanel>
            <TextBlock Name="BFilesHead" DockPanel.Dock="Top" Text="FOLDER CONTENTS" FontSize="16" FontWeight="Bold" Foreground="#8FD0FF" Margin="10,6,0,8"/>
            <ListBox Name="BFiles" Tag="A" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource BrItem}" ItemTemplate="{StaticResource BrRow}" ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
          </DockPanel>
        </Border>
      </Grid>
      <TextBlock Name="DHint" Grid.Row="3" FontSize="18" Foreground="#9FB6DA" HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" Margin="0,14,0,0"/>
    </Grid>
  </Border>
</Window>
'@
function Get-QuickLocations {
    $q = @()
    $desk = if ($script:TestProfile) { Join-Path $script:TestProfile 'Desktop' } else { [Environment]::GetFolderPath('Desktop') }
    $pub = Token-Path '%PUBLIC%'
    $pics = if ($script:TestProfile) { Join-Path $script:TestProfile 'Pictures' } else { [Environment]::GetFolderPath('MyPictures') }
    $dl = if ($script:TestProfile) { Join-Path $script:TestProfile 'Downloads' } else { Join-Path $env:USERPROFILE 'Downloads' }
    $list = @(
        @('SSD  Games folder', $script:GamesRoot),
        @('AppData  Roaming', (Token-Path '%APPDATA%')),
        @('AppData  Local', (Token-Path '%LOCALAPPDATA%')),
        @('AppData  LocalLow', (Token-Path '%LOCALLOW%')),
        @('Documents', (Token-Path '%MYDOCUMENTS%')),
        @('Saved Games', (Token-Path '%SAVEDGAMES%')),
        @('Public Documents', $(if ($pub) { Join-Path $pub 'Documents' } else { $null })),
        @('Desktop', $desk),
        @('Pictures', $pics),
        @('Downloads', $dl)
    )
    foreach ($l in $list) {
        if ($l[1] -and [IO.Directory]::Exists($l[1])) { $q += [pscustomobject]@{ Label = $l[0]; Path = $l[1]; Kind = 'dir'; Fg = '#FFFFFF' } }
    }
    # drives: not listed in test mode (the test profile must never wander onto real drives)
    if (-not $script:TestProfile) {
        try {
            foreach ($d in [IO.DriveInfo]::GetDrives()) {
                if (-not $d.IsReady) { continue }
                $vol = ''; try { $vol = $d.VolumeLabel } catch {}
                $q += [pscustomobject]@{ Label = ("Drive {0}  {1}" -f $d.Name, $vol).TrimEnd(); Path = $d.Name; Kind = 'dir'; Fg = '#B9D7FF' }
            }
        } catch {}
    }
    return $q
}
function New-BrowserCtx([string]$title, [string]$hint) {
    $w = [Windows.Markup.XamlReader]::Parse($script:BrowserSkeleton.Replace('@@STYLES@@', $script:SharedStylesXaml))
    $c = @{ W = $w; Items = @(); Actions = @(); Index = 0; Result = $null; Closed = $false; State = @{}; OnEvent = $null; OnKey = $null; OnText = $null; FullSize = $true }
    foreach ($n in 'DFrame', 'DTitle', 'BPath', 'BSide', 'BSideFrame', 'BFiles', 'BFileFrame', 'BFilesHead', 'DHint') { $c[$n] = $w.FindName($n) }
    $c.DTitle.Text = $title; $c.DHint.Text = $hint
    $w.Tag = $c
    return $c
}
function Browser-Leaf([string]$p) { try { return [IO.Path]::GetFileName($p.TrimEnd('\')) } catch { return '' } }
function Browser-Parent([string]$p) { try { return [IO.Path]::GetDirectoryName($p.TrimEnd('\')) } catch { return $null } }
function Browser-Status($ctx) {
    $st = $ctx.State
    $t = if ($st.Cur) { [string]$st.Cur } else { '(choose a quick location)' }
    if ($st.Loading) { $t += "      loading...  $($st.Count) found" } elseif ($st.Cur) { $t += "      $($st.Count) item(s)" }
    if ($st.Err) { $t += "      CANNOT READ: $($st.Err)" }
    if ($ctx.BPath.Text -ne $t) { $ctx.BPath.Text = $t }
}
function Browser-AddItem($ctx, [string]$label, [string]$kind, [string]$path, [string]$fg) {
    $st = $ctx.State
    $it = [pscustomobject]@{ Label = $label; Kind = $kind; Path = $path; Fg = $fg }
    [void]$st.Items.Add($it)
    if ($kind -eq 'dir' -or $kind -eq 'file') { $st.Count++ }
    $idx = $st.Items.Count - 1
    if (-not $st.UserMoved) {
        if ($st.Reselect) {
            if ($kind -eq 'dir' -and (Browser-Leaf $path) -ieq $st.Reselect) { $ctx.BFiles.SelectedIndex = $idx; try { $ctx.BFiles.ScrollIntoView($it) } catch {}; $st.Reselect = $null; $st.FirstReal = $true }
        } elseif ($st.Mode -ne 'folder' -and ($kind -eq 'dir' -or $kind -eq 'file') -and -not $st.FirstReal) {
            $ctx.BFiles.SelectedIndex = $idx; $st.FirstReal = $true
        }
    }
}
# Starts (re)loading a folder. The listing is read a little at a time by Browser-LoadTick so the window never freezes.
function Browser-Load($ctx, $path, $reselect) {
    $st = $ctx.State
    $st.Items.Clear()
    $st.Cur = $path; $st.Reselect = $reselect; $st.UserMoved = $false; $st.FirstReal = $false; $st.Err = $null; $st.Count = 0
    $st.DirEnum = $null; $st.FileEnum = $null
    if ($path) {
        if ($st.Mode -eq 'folder') {
            Browser-AddItem $ctx '>>  USE THIS FOLDER' 'select' $path '#FFE680'
            Browser-AddItem $ctx '+   NEW FOLDER...' 'new' $path '#9AF0B8'
        }
        if (Browser-Parent $path) { Browser-AddItem $ctx '<<  UP ONE LEVEL' 'up' '' '#B9D7FF' }
        try { $st.DirEnum = [IO.Directory]::EnumerateDirectories($path).GetEnumerator() } catch { $st.Err = $_.Exception.Message }
        if ($st.Mode -eq 'exe') { try { $st.FileEnum = [IO.Directory]::EnumerateFiles($path, '*.exe').GetEnumerator() } catch { if (-not $st.Err) { $st.Err = $_.Exception.Message } } }
        if ($st.Mode -eq 'image') { try { $st.FileEnum = [IO.Directory]::EnumerateFiles($path).GetEnumerator() } catch { if (-not $st.Err) { $st.Err = $_.Exception.Message } } }
        $st.Phase = 'dirs'; $st.Loading = $true
    } else { $st.Phase = 'done'; $st.Loading = $false }
    $ctx.BFiles.SelectedIndex = $(if ($st.Items.Count -gt 0) { 0 } else { -1 })
    $ctx.BFilesHead.Text = $(if ($st.Mode -eq 'exe') { 'FOLDERS AND .EXE FILES' } elseif ($st.Mode -eq 'image') { 'FOLDERS AND PICTURES' } else { 'FOLDERS' })
    if ($st.Timer) { $st.Timer.Start() }
    Browser-Status $ctx
}
function Browser-LoadTick($ctx) {
    $st = $ctx.State
    if (-not $st.Loading) { $st.Timer.Stop(); Browser-Status $ctx; return }
    $sw = [Diagnostics.Stopwatch]::StartNew(); $n = 0
    while ($sw.ElapsedMilliseconds -lt 12 -and $n -lt 300 -and $st.Loading) {
        if ($st.Phase -eq 'dirs') {
            $ok = $false
            if ($st.DirEnum) { try { $ok = $st.DirEnum.MoveNext() } catch { $ok = $false; $st.Err = $_.Exception.Message } }
            if (-not $ok) { $st.Phase = 'files'; continue }
            $d = $st.DirEnum.Current
            try { if ([IO.File]::GetAttributes($d) -band [IO.FileAttributes]::System) { continue } } catch {}
            Browser-AddItem $ctx ('   ' + [IO.Path]::GetFileName($d)) 'dir' $d '#FFFFFF'; $n++
        } elseif ($st.Phase -eq 'files') {
            $ok = $false
            if ($st.FileEnum) { try { $ok = $st.FileEnum.MoveNext() } catch { $ok = $false; $st.Err = $_.Exception.Message } }
            if (-not $ok) { $st.Phase = 'done'; $st.Loading = $false; continue }
            $f = $st.FileEnum.Current
            if ($st.Mode -eq 'image' -and $f -notmatch '(?i)\.(png|jpe?g|bmp|gif)$') { continue }
            Browser-AddItem $ctx ('   ' + [IO.Path]::GetFileName($f)) 'file' $f '#7DD3FC'; $n++
        } else { $st.Loading = $false }
    }
    if (-not $st.Loading) { $st.Timer.Stop() }
    Browser-Status $ctx
}
function Browser-SetPane($ctx, [string]$pane) {
    $bc = New-Object System.Windows.Media.BrushConverter
    $ctx.State.Pane = $pane
    $side = ($pane -eq 'Side')
    $ctx.BSide.Tag = $(if ($side) { 'A' } else { 'I' }); $ctx.BFiles.Tag = $(if ($side) { 'I' } else { 'A' })
    $ctx.BSideFrame.BorderBrush = $bc.ConvertFromString($(if ($side) { '#FFE680' } else { '#26365A' }))
    $ctx.BFileFrame.BorderBrush = $bc.ConvertFromString($(if ($side) { '#26365A' } else { '#FFE680' }))
    if ($side -and $ctx.BSide.SelectedIndex -lt 0 -and $ctx.BSide.Items.Count -gt 0) { $ctx.BSide.SelectedIndex = 0 }
    try { if ($side) { [void]$ctx.BSide.Focus() } else { [void]$ctx.BFiles.Focus() } } catch {}
}
function Browser-Move($ctx, [int]$d) {
    $lb = if ($ctx.State.Pane -eq 'Side') { $ctx.BSide } else { $ctx.BFiles }
    $n = $lb.Items.Count
    if ($n -eq 0) { return }
    $lb.SelectedIndex = [Math]::Max(0, [Math]::Min($n - 1, $lb.SelectedIndex + $d))
    try { $lb.ScrollIntoView($lb.SelectedItem) } catch {}
    if ($lb -eq $ctx.BFiles) { $ctx.State.UserMoved = $true }
}
function Browser-Up($ctx) {
    $st = $ctx.State
    $p = $(if ($st.Cur) { Browser-Parent $st.Cur } else { $null })
    if ($p) { Browser-Load $ctx $p (Browser-Leaf $st.Cur) } else { Browser-SetPane $ctx 'Side' }
}
function Browser-NewFolder($ctx) {
    $st = $ctx.State
    if (-not $st.Cur) { return }
    $name = Show-PadKeyboard 'New folder' $st.Suggest "Name for the new folder inside:`r`n$($st.Cur)"
    if (-not $name) { return }
    $p = [IO.Path]::Combine($st.Cur, $name)
    if ($script:TestProfile -and -not (Under-Path $p $script:TestProfile)) {
        [void](Show-PadMessage "TEST MODE: new folders may only be created under the test profile ($($script:TestProfile))." 'New folder' @('OK') 0 0 '#FF8585'); return
    }
    try { [void][IO.Directory]::CreateDirectory($p) }
    catch { [void](Show-PadMessage "Could not create the folder:`r`n$($_.Exception.Message)" 'New folder' @('OK') 0 0 '#FF8585'); return }
    Browser-Load $ctx $p $null
    Browser-SetPane $ctx 'Files'
}
function Browser-Activate($ctx) {
    $st = $ctx.State
    if ($st.Pane -eq 'Side') {
        $it = $ctx.BSide.SelectedItem
        if ($it) { Browser-Load $ctx $it.Path $null; Browser-SetPane $ctx 'Files' }
        return
    }
    $it = $ctx.BFiles.SelectedItem
    if (-not $it) { return }
    switch ($it.Kind) {
        'select' { Dlg-Close $ctx $st.Cur }
        'new' { Browser-NewFolder $ctx }
        'up' { Browser-Up $ctx }
        'dir' { Browser-Load $ctx $it.Path $null }
        'file' { Dlg-Close $ctx $it.Path }
    }
}
function Dlg-BrowserEvent($ctx, [string]$ev) {
    $st = $ctx.State
    switch ($ev) {
        'Left' { Browser-SetPane $ctx 'Side' }
        'Right' { Browser-SetPane $ctx 'Files' }
        'LB' { Browser-SetPane $ctx $(if ($st.Pane -eq 'Side') { 'Files' } else { 'Side' }) }
        'RB' { Browser-SetPane $ctx $(if ($st.Pane -eq 'Side') { 'Files' } else { 'Side' }) }
        'Up' { Browser-Move $ctx -1 }
        'Down' { Browser-Move $ctx 1 }
        'A' { Browser-Activate $ctx }
        'B' { if ($st.Pane -eq 'Side') { Dlg-Close $ctx $null } else { Browser-Up $ctx } }
    }
}
function Browser-OnKey($ctx, $e) {
    switch ($e.Key.ToString()) {
        'Prior' { Browser-Move $ctx -10; return $true }
        'Next' { Browser-Move $ctx 10; return $true }
        'Tab' { Browser-SetPane $ctx $(if ($ctx.State.Pane -eq 'Side') { 'Files' } else { 'Side' }); return $true }
    }
    return $false
}
function Browser-MouseItem($sender, $e) {
    $w = [System.Windows.Window]::GetWindow($sender); if (-not $w) { return $null }
    try {
        $d = $e.OriginalSource -as [System.Windows.DependencyObject]
        $c = [System.Windows.Controls.ItemsControl]::ContainerFromElement($sender, $d)
        if ($c) { return @{ Ctx = $w.Tag; Item = $sender.ItemContainerGenerator.ItemFromContainer($c) } }
    } catch {}
    return @{ Ctx = $w.Tag; Item = $null }
}
function Show-PadBrowser([string]$mode, [string]$title, [string]$start, [string]$suggest) {
    $hint = 'D-PAD / STICK  MOVE      {A}  OPEN / SELECT      {B}  UP / CANCEL      {LB} / {RB}  SWITCH LIST'
    $c = New-BrowserCtx $title $hint
    $st = $c.State
    $st.Mode = $mode; $st.Suggest = $suggest; $st.Pane = 'Files'; $st.Loading = $false; $st.Cur = $null
    $st.Items = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $c.BFiles.ItemsSource = $st.Items
    $quick = @(Get-QuickLocations)
    $c.BSide.ItemsSource = $quick
    $c.OnEvent = ${function:Dlg-BrowserEvent}; $c.OnKey = ${function:Browser-OnKey}
    # mouse: click a quick location to open it; click a row to focus that list; double-click a row to open it
    $c.BSide.Add_PreviewMouseLeftButtonUp({ param($s, $e) try { $m = Browser-MouseItem $s $e; if ($m.Item) { $m.Ctx.BSide.SelectedItem = $m.Item; Browser-SetPane $m.Ctx 'Side'; Browser-Activate $m.Ctx } } catch {} })
    $c.BFiles.Add_PreviewMouseLeftButtonDown({ param($s, $e) try { $w = [System.Windows.Window]::GetWindow($s); Browser-SetPane $w.Tag 'Files' } catch {} })
    $c.BFiles.Add_MouseDoubleClick({ param($s, $e) try { $m = Browser-MouseItem $s $e; if ($m.Item) { Browser-Activate $m.Ctx } } catch {} })
    # where to start: the given folder if it exists, else the usual place for this mode
    $startPath = $null
    if ($start -and [IO.Directory]::Exists($start)) { $startPath = $start }
    else {
        $pref = $(if ($mode -eq 'exe') { $script:GamesRoot } elseif ($mode -eq 'image') { Token-Path '%MYDOCUMENTS%' } else { Token-Path '%APPDATA%' })
        if ($pref -and [IO.Directory]::Exists($pref)) { $startPath = $pref } elseif ($quick.Count -gt 0) { $startPath = $quick[0].Path }
    }
    $t = New-Object Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(20); $t.Tag = $c
    $t.Add_Tick({ param($s, $e) try { Browser-LoadTick $s.Tag } catch { $s.Tag.State.Loading = $false; $s.Stop() } })
    $st.Timer = $t
    Browser-SetPane $c 'Files'
    Browser-Load $c $startPath $null
    try { $r = Show-PadModal $c } finally { $t.Stop() }
    if ($r -is [string] -and $r) { return $r }
    return $null
}

# ---- manual save-folder dialog: every row is reachable by D-pad. Returns @{Path;Kind;PerPC;Copy}, @{Skip=$true} or $null.
function Dlg-RowButton([string]$label, [string]$value) {
    $b = New-Object System.Windows.Controls.Button
    $b.HorizontalContentAlignment = 'Stretch'; $b.Padding = '24,12'; $b.Margin = '8,5,8,5'; $b.FontSize = 23
    $g = New-Object System.Windows.Controls.Grid
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = '420'
    $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = '*'
    [void]$g.ColumnDefinitions.Add($c1); [void]$g.ColumnDefinitions.Add($c2)
    $t1 = New-Object System.Windows.Controls.TextBlock; $t1.Text = $label; $t1.FontWeight = 'Bold'; $t1.VerticalAlignment = 'Center'
    $t2 = New-Object System.Windows.Controls.TextBlock; $t2.Text = $value; $t2.TextWrapping = 'Wrap'; $t2.VerticalAlignment = 'Center'
    $t2.Foreground = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#9AD7FF')
    [System.Windows.Controls.Grid]::SetColumn($t2, 1)
    [void]$g.Children.Add($t1); [void]$g.Children.Add($t2)
    $b.Content = $g
    return $b
}
function Dlg-RowValue($btn, [string]$v) { $btn.Content.Children[1].Text = $v }
$script:KindNames = @('Both', 'Saves', 'Settings')
$script:KindLabels = @{ Both = 'Both saves and settings'; Saves = 'Saves / progress only'; Settings = 'Settings / configuration only' }
function Dlg-ManualEvent($ctx, [string]$ev) {
    $it = @($ctx.Items)
    switch ($ev) {
        'Up' { Dlg-Move $ctx -1 }
        'Down' { Dlg-Move $ctx 1 }
        'Left' { Dlg-ManualAdjust $ctx -1 }
        'Right' { Dlg-ManualAdjust $ctx 1 }
        'A' { Dlg-Click $ctx }
        'B' { Dlg-Close $ctx $null }
    }
}
# Left/Right changes the value of the option rows (row 1 = kind, 2 = per-PC, 3 = copy).
function Dlg-ManualAdjust($ctx, [int]$d) {
    $s = $ctx.State; $it = @($ctx.Items)
    if ($ctx.Index -eq 1) {
        $k = [Array]::IndexOf($script:KindNames, $s.Kind); $k = ($k + $d + 3) % 3; $s.Kind = $script:KindNames[$k]
        Dlg-RowValue $it[1] ('<  ' + $script:KindLabels[$s.Kind] + '  >')
    } elseif ($ctx.Index -eq 2) { $s.PerPC = -not $s.PerPC; Dlg-RowValue $it[2] $(if ($s.PerPC) { 'ON  - separate data for each PC' } else { 'OFF - same data on every PC' }) }
    elseif ($ctx.Index -eq 3) { $s.Copy = -not $s.Copy; Dlg-RowValue $it[3] $(if ($s.Copy) { 'ON  - copy before launch, sync after exit' } else { 'OFF - connect with a junction' }) }
}
function Show-ManualDialog([string]$game, $portableMatch, [string]$why, [bool]$allowSkip) {
    $c = New-DlgCtx "Where does $game keep its data on THIS PC?" '#7AD0FF' 'D-PAD / STICK  MOVE      LEFT / RIGHT  CHANGE A VALUE      {A}  CHOOSE      {B}  CANCEL'
    $pm = if ($portableMatch) { "Portable data already exists on the SSD: $($portableMatch.Path). It will be used; the folder you choose is connected to it." } else { "No portable data exists for this game yet. The contents of the folder you choose are backed up and copied to the SSD." }
    $c.DMsg.Text = "$why`r`n$pm`r`nYou only need to do this once per game."
    $c.DMsg.FontSize = 20; $c.DMsg.LineHeight = 28; $c.DMsgScroll.MaxHeight = 190
    $c.DRows.Visibility = 'Visible'
    $c.State.Path = ''; $c.State.Kind = 'Both'; $c.State.PerPC = $false; $c.State.Copy = $false; $c.State.Title = "Choose the folder for $game"; $c.State.Suggest = (Safe-Name $game)
    $c.OnEvent = ${function:Dlg-ManualEvent}
    $rows = $c.DRows
    # 0: folder
    Add-DlgButton $c (Dlg-RowButton 'FOLDER ON THIS PC' 'not chosen yet  -  press A to browse') ({ param($ctx)
        $start = $ctx.State.Path
        if (-not $start) { $start = $null }
        $r = Show-PadBrowser 'folder' $ctx.State.Title $start $ctx.State.Suggest
        if ($r -is [string] -and $r) { $ctx.State.Path = $r; Dlg-RowValue $ctx.Items[0] $r }
    }) $rows
    # 1..3 options (A cycles / toggles as well as Left/Right)
    Add-DlgButton $c (Dlg-RowButton 'THIS FOLDER CONTAINS' ('<  ' + $script:KindLabels['Both'] + '  >')) ({ param($ctx) Dlg-ManualAdjust $ctx 1 }) $rows
    Add-DlgButton $c (Dlg-RowButton 'KEEP SEPARATE FOR EACH PC' 'OFF - same data on every PC') ({ param($ctx) Dlg-ManualAdjust $ctx 1 }) $rows
    Add-DlgButton $c (Dlg-RowButton 'COPY INSTEAD OF JUNCTION' 'OFF - connect with a junction') ({ param($ctx) Dlg-ManualAdjust $ctx 1 }) $rows
    # 4: use
    $use = New-Object System.Windows.Controls.Button; $use.Content = 'USE THIS FOLDER'; $use.FontSize = 26; $use.FontWeight = 'Bold'; $use.Margin = '8,14,8,5'; $use.Padding = '24,14'
    $use.Background = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#1F6FD0')
    Add-DlgButton $c $use ({ param($ctx)
        $s = $ctx.State
        if (-not $s.Path) { $ctx.DMsg.Text = 'Choose the folder first: open the FOLDER ON THIS PC row (A) and pick it.'; $ctx.DMsg.Foreground = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#FF8585'); Dlg-SetFocus $ctx 0; return }
        Dlg-Close $ctx @{ Path = $s.Path; Kind = $s.Kind; PerPC = [bool]$s.PerPC; Copy = [bool]$s.Copy }
    }) $rows
    # 5: skip (optional)
    if ($allowSkip) {
        $sk = New-Object System.Windows.Controls.Button; $sk.Content = 'LAUNCH WITHOUT SAVE SETUP'; $sk.Margin = '8,5,8,5'
        Add-DlgButton $c $sk ({ param($ctx) Dlg-Close $ctx @{ Skip = $true } }) $rows
    }
    $cn = New-Object System.Windows.Controls.Button; $cn.Content = 'CANCEL'; $cn.Margin = '8,5,8,5'
    Add-DlgButton $c $cn ({ param($ctx) Dlg-Close $ctx $null }) $rows
    $c.Index = 0
    return (Show-PadModal $c)
}

# ============================================================ path helpers
function Norm([string]$p) { if (-not $p) { return "" }; return $p.Trim().Replace('/', '\').TrimEnd('\') }
function Norm-Target([string]$t) { if (-not $t) { return "" }; $t = $t -replace '^\\\?\?\\', ''; $t = $t -replace '^\\\\\?\\', ''; return (Norm $t) }
function Same-Path([string]$a, [string]$b) { return ((Norm $a) -ieq (Norm $b)) }
function Under-Path([string]$child, [string]$root) { return ((Norm $child) + '\').StartsWith((Norm $root) + '\', [StringComparison]::OrdinalIgnoreCase) }

function Expand-Save([string]$p) {
    if (-not $p) { return $null }
    foreach ($t in $script:Tokens) { $p = $p -ireplace [regex]::Escape($t.T), $t.P.Replace('$', '$$') }
    if (-not $script:TestProfile) { $p = [Environment]::ExpandEnvironmentVariables($p) }
    return (Norm $p)
}
function To-Token([string]$path) {
    foreach ($t in ($script:Tokens | Sort-Object { $_.P.Length } -Descending)) {
        $pre = (Norm $t.P) + '\'
        if ($path.StartsWith($pre, [StringComparison]::OrdinalIgnoreCase)) { return ($t.T + '\' + $path.Substring($pre.Length)) }
    }
    return $path
}
function Rel-Of([string]$root, [string]$full) {
    $r = (Norm $root) + '\'
    if ($full.StartsWith($r, [StringComparison]::OrdinalIgnoreCase)) { return $full.Substring($r.Length) }
    return $full
}
function Ssd-Rel([string]$full) { return (Rel-Of $script:SsdRoot $full) }
function Ssd-Abs([string]$rel) { if (-not $rel) { return $null }; return (Norm (Join-Path $script:SsdRoot $rel)) }
# Rebases stored exe paths so a different drive letter still works (old configs stored X:\...).
function Resolve-Stored([string]$p) {
    if (-not $p) { return $null }
    if (-not [IO.Path]::IsPathRooted($p)) { $c = Join-Path $script:SsdRoot $p; if (Test-Path -LiteralPath $c) { return $c }; return $null }
    if (Test-Path -LiteralPath $p) { return $p }
    $i = $p.IndexOf('\Games\', [StringComparison]::OrdinalIgnoreCase)
    if ($i -ge 0) { $c = Join-Path $script:SsdRoot $p.Substring($i + 1); if (Test-Path -LiteralPath $c) { return $c } }
    return $null
}
function Norm-Name([string]$s) { if (-not $s) { return "" }; return (($s.ToLower()) -replace '[^a-z0-9]', '') }
function Safe-Name([string]$s) { return (($s -replace '[\\/:*?"<>|]', '') -replace '\s+', ' ').Trim() }

# ============================================================ config (PortableGameHub.json, schema v2)
# { Version:2, MigratedV3:bool, Games:{ "<Games folder name>": { Exe, Locations:[...], InGame, NoSaves, Note, Seeded } } }
# Location: Kind (Saves|Settings|Both), Portable (relative to SSD), Local (token path), Method (Junction|CopySync),
#           Policy (Ask|PortableWins), PerPC, Verified, LastVerified, Source, and optional RequireSub, LocalBackup, ProcessName, Expect.
function ConvertTo-Hash($o) {
    if ($null -eq $o) { return $null }
    if ($o -is [string] -or $o -is [ValueType]) { return $o }
    if ($o -is [System.Collections.IDictionary]) {
        $h = [ordered]@{}; foreach ($k in $o.Keys) { $h[[string]$k] = ConvertTo-Hash $o[$k] }; return $h
    }
    if ($o -is [System.Management.Automation.PSCustomObject]) {
        $h = [ordered]@{}
        foreach ($p in $o.PSObject.Properties) { if ($p.MemberType -eq 'NoteProperty') { $h[$p.Name] = ConvertTo-Hash $p.Value } }
        return $h
    }
    if ($o -is [System.Collections.IEnumerable]) {
        $l = New-Object System.Collections.ArrayList
        foreach ($i in $o) { [void]$l.Add((ConvertTo-Hash $i)) }
        return ,$l.ToArray()
    }
    return $o
}
function Opt($h, [string]$key) { if ($h -is [System.Collections.IDictionary] -and $h.Contains($key)) { return $h[$key] }; return $null }

function New-Location([string]$kind, [string]$portableRel, [string]$local, [string]$method) {
    return [ordered]@{ Kind = $kind; Portable = $portableRel; Local = $local; Method = $method; Policy = 'Ask'; PerPC = $false; Verified = $false; Source = 'seed' }
}
function Has-Portable($entry, [string]$rel) {
    foreach ($l in @($entry.Locations)) { if ($l -and (Same-Path ([string]$l.Portable) $rel)) { return $true } }
    return $false
}

function Load-Config {
    $cfg = [ordered]@{ Version = 2; MigratedV3 = $false; Settings = [ordered]@{}; Games = [ordered]@{} }
    if (Test-Path -LiteralPath $script:ConfigPath) {
        try {
            $raw = Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json
            if ($raw.PSObject.Properties['MigratedV3']) { $cfg.MigratedV3 = [bool]$raw.MigratedV3 }
            if ($raw.PSObject.Properties['Settings'] -and $raw.Settings) { $cfg.Settings = ConvertTo-Hash $raw.Settings }
            if ($raw.Games) {
                foreach ($p in $raw.Games.PSObject.Properties) {
                    if ($p.Value -is [string]) {
                        # Update 1-3 format: "Game": "Games\\...\\game.exe"
                        $cfg.Games[$p.Name] = [ordered]@{ Exe = $p.Value; Locations = @() }
                        $script:CfgChanged = $true
                    } else {
                        $h = ConvertTo-Hash $p.Value
                        if (-not $h.Contains('Locations') -or $null -eq $h.Locations) { $h.Locations = @() }
                        $h.Locations = @($h.Locations | Where-Object { $_ })
                        $cfg.Games[$p.Name] = $h
                    }
                }
            }
            if (-not $raw.PSObject.Properties['Version'] -or $raw.Version -ne 2) { $script:CfgChanged = $true }
        } catch {
            $script:Notes.Add("WARNING: PortableGameHub.json could not be read ($($_.Exception.Message)). Using an empty configuration; the file will NOT be overwritten this session.")
            $script:CfgReadFailed = $true
        }
    }

    # One-time migration of the Update 3 rules file. It is only read, never written.
    if (-not $script:CfgReadFailed -and -not $cfg.MigratedV3 -and (Test-Path -LiteralPath $script:OldSavesPath)) {
        try {
            $old = Get-Content -LiteralPath $script:OldSavesPath -Raw | ConvertFrom-Json
            foreach ($p in $old.Games.PSObject.Properties) {
                $e = $p.Value; $m = [string]$e.SaveMethod
                if (-not $cfg.Games.Contains($p.Name)) { $cfg.Games[$p.Name] = [ordered]@{ Locations = @() } }
                $g = $cfg.Games[$p.Name]
                if ($e.Note -and -not (Opt $g 'Note')) { $g.Note = [string]$e.Note }
                # 3.1 "Manual" games (still need inspection) stay unmanaged exactly as in 3.1 until the user runs SAVE SETUP.
                if ($m -match '^(?i)manual$' -and -not (Opt $g 'NoSaves') -and @($g.Locations).Count -eq 0) { $g.NoSaves = $true; $g.NoSavesReason = 'v3-manual' }
                if ($m -match '^(?i)junction$' -and $e.LocalSave -and $e.PortableSave) {
                    if (-not (Has-Portable $g ([string]$e.PortableSave))) {
                        $loc = New-Location 'Saves' ([string]$e.PortableSave) ([string]$e.LocalSave) 'Junction'
                        $loc.Source = 'v3-rules'
                        $g.Locations = @($g.Locations) + @($loc)
                        $script:Notes.Add("Migrated from PortableSaves.json (to be confirmed on first launch): $($p.Name) -> $($e.LocalSave)")
                    }
                } elseif ($m -match '^(?i)portable$' -and $e.PortableSave -and -not (Opt $g 'InGame')) {
                    $g.InGame = [string]$e.PortableSave
                }
            }
            $cfg.MigratedV3 = $true
            $script:CfgChanged = $true
        } catch { $script:Notes.Add("WARNING: PortableSaves.json could not be read for migration ($($_.Exception.Message)). It was not changed.") }
    }
    return $cfg
}

function Save-Config {
    if ($script:CfgReadFailed) { Write-SM "Configuration NOT saved: the existing PortableGameHub.json could not be read, so it is left untouched."; return $false }
    try {
        $tmp = $script:ConfigPath + ".tmp"
        if (Test-Path -LiteralPath $script:ConfigPath) { Copy-Item -LiteralPath $script:ConfigPath -Destination ($script:ConfigPath + ".bak") -Force }
        ($script:Cfg | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $tmp -Encoding UTF8
        $null = Get-Content -LiteralPath $tmp -Raw | ConvertFrom-Json      # must parse before it replaces the real file
        Move-Item -LiteralPath $tmp -Destination $script:ConfigPath -Force
        return $true
    } catch { Write-SM "ERROR: could not save PortableGameHub.json: $($_.Exception.Message)"; return $false }
}

function Get-GameCfg([string]$name, [bool]$create) {
    if (-not $script:Cfg.Games.Contains($name)) {
        if (-not $create) { return $null }
        $script:Cfg.Games[$name] = [ordered]@{ Locations = @() }
    }
    $g = $script:Cfg.Games[$name]
    if (-not $g.Contains('Locations') -or $null -eq $g.Locations) { $g.Locations = @() }
    return $g
}
function Portable-Abs($loc) {
    $rel = [string]$loc.Portable
    if ((Opt $loc 'PerPC')) { $rel = $rel.TrimEnd('\') + '\_PC-' + $env:COMPUTERNAME }
    return (Ssd-Abs $rel)
}

# ============================================================ file helpers
function Get-PathState([string]$p) {
    $r = [pscustomobject]@{ Exists = $false; IsDir = $false; IsLink = $false; Target = '' }
    if (-not $p) { return $r }
    # .NET is literal (no wildcard handling for [ ] in names) and also works for dangling junctions.
    # (Get-Item can return $null WITHOUT an error for a missing path containing brackets, so it is not used for existence.)
    $a = $null
    try { $a = [IO.File]::GetAttributes($p) } catch { return $r }
    $r.Exists = $true
    $r.IsDir = (($a -band [IO.FileAttributes]::Directory) -ne 0)
    if (($a -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        $r.IsLink = $true
        try {
            $item = Get-Item -LiteralPath $p -Force -ErrorAction Stop
            if ($item) { $t = $item.Target; if ($t -is [array]) { $t = $t[0] }; if ($t) { $r.Target = [string]$t } }
        } catch {}
    }
    return $r
}

# All files under $d. Follows $d itself (it may be a junction) but never follows junctions nested inside it.
function Files-In([string]$d) {
    $out = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    if (-not $d -or -not [IO.Directory]::Exists($d)) { return @() }
    $stack = New-Object System.Collections.Generic.Stack[System.IO.DirectoryInfo]
    $stack.Push((New-Object System.IO.DirectoryInfo($d)))
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        try { foreach ($f in $cur.GetFiles()) { $out.Add($f) } } catch {}
        try { foreach ($s in $cur.GetDirectories()) { if (($s.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) { $stack.Push($s) } } } catch {}
    }
    return $out.ToArray()
}
function Items-In([string]$d) { if (-not $d -or -not [IO.Directory]::Exists($d)) { return 0 }; return @(Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue).Count }

# True only if every file under $src exists under $dst with the same size (and SHA256 when the total is small).
function Files-Copied([string]$src, [string]$dst, [string[]]$skip = @()) {
    $sf = @(Files-In $src); $total = 0
    if ($skip.Count -gt 0) { $sf = @($sf | Where-Object { $segs = @((Rel-Of $src $_.FullName).Split('\')); $keep = $true; for ($i = 0; $i -lt $segs.Count - 1; $i++) { foreach ($p in $skip) { if ($segs[$i] -like $p) { $keep = $false } } }; $keep }) }
    foreach ($f in $sf) { $total += $f.Length }
    $hash = ($total -lt 200MB)
    foreach ($f in $sf) {
        $d = Join-Path $dst (Rel-Of $src $f.FullName)
        if (-not [IO.File]::Exists($d)) { return $false }
        if (([IO.FileInfo]$d).Length -ne $f.Length) { return $false }
        if ($hash -and ((Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $d -Algorithm SHA256).Hash)) { return $false }
    }
    return $true
}
function Dirs-Identical([string]$a, [string]$b) {
    if (@(Files-In $a).Count -ne @(Files-In $b).Count) { return $false }
    return (Files-Copied $a $b)
}

function Get-DocsNote([string]$localToken) {
    if (-not $localToken -or $script:TestProfile) { return $null }
    if ($localToken -match '^(?i)%USERPROFILE%\\Documents\\|^(?i)%MYDOCUMENTS%\\') {
        $a = Norm (Join-Path $env:USERPROFILE 'Documents'); $b = Norm ([Environment]::GetFolderPath('MyDocuments'))
        if (-not (Same-Path $a $b)) { return "NOTE: on this PC the Documents folder is redirected ($b), which differs from $a. If the game does not see its save, use SAVE SETUP and choose the folder the game really uses." }
    }
    return $null
}

# ============================================================ detection: identity, portable match, bounded scan
$script:ScanSkip = '^(Temp|Packages|Microsoft|Google|Mozilla|NVIDIA|NVIDIA Corporation|D3DSCache|Discord|Programs|Adobe|Comms|ConnectedDevices|CrashDumps|PeerDistRepub|Spotify|Overwolf|BraveSoftware|JetBrains|Code|npm-cache|pip|Package Cache|Docker|slack|Zoom|Temporary Internet Files|History|Cache|GPUCache|Code Cache|ShaderCache|Crashpad|CrashReports|Logs|Steam|EpicGamesLauncher|Unity|UnrealEngine|Epic|Battle.net|Ubisoft Game Launcher|Origin|Electronic Arts|WebKit|WebView2|EBWebView)$'
$script:JunkFile = '(?i)\.(log|tmp|dmp|mdmp|etl|cache|crash|lock|pdb)$|^(output_log|player\.log|crash|shadercache)'
$script:JunkDir = '(?i)^(cache|gpucache|shadercache|logs?|crashes|crashpad|crashdumps|temp|tmp|d3dscache|webcache|shader_cache|unity)$'
$script:CfgExt = '(?i)\.(ini|cfg|conf|config|settings|xml|json|prefs|vdf|opt|set|properties|toml|yaml|yml)$'
$script:CfgName = '(?i)(setting|config|option|pref|graphic|video|audio|input|control|keybind|keymap|display|gameusersettings)'

function Get-Identity($g) {
    $id = [ordered]@{ Tokens = @(); Publisher = ''; Exe = ''; Folder = $g.Folder }
    $toks = New-Object System.Collections.Generic.List[string]
    $toks.Add((Norm-Name $g.Name))
    foreach ($p in @($g.Name -split '\s+-\s+|:')) { $n = Norm-Name $p; if ($n.Length -ge 5 -and -not $toks.Contains($n)) { $toks.Add($n) } }
    if ($g.Exe) {
        $stem = Norm-Name ([IO.Path]::GetFileNameWithoutExtension($g.Exe)); $id.Exe = [IO.Path]::GetFileName($g.Exe)
        if ($stem.Length -ge 4 -and -not $toks.Contains($stem)) { $toks.Add($stem) }
        try {
            $vi = (Get-Item -LiteralPath $g.Exe).VersionInfo
            if ($vi.ProductName) { $n = Norm-Name $vi.ProductName; if ($n.Length -ge 5 -and -not $toks.Contains($n)) { $toks.Add($n) } }
            if ($vi.CompanyName) { $id.Publisher = Norm-Name $vi.CompanyName }
        } catch {}
        $p = Join-Path (Split-Path -Parent $g.Exe) 'steam_appid.txt'
        if (Test-Path -LiteralPath $p) { try { $a = ([string](Get-Content -LiteralPath $p -TotalCount 1)).Trim(); if ($a -match '^\d{3,9}$' -and -not $toks.Contains($a)) { $toks.Add($a) } } catch {} }
    }
    $id.Tokens = $toks.ToArray()
    return $id
}

function Name-Score([string]$nn, $id) {
    $best = 0
    foreach ($t in $id.Tokens) {
        if (-not $t -or -not $nn) { continue }
        if ($nn -eq $t) { $best = [Math]::Max($best, 3) }
        elseif ($t -match '^\d+$') { continue }
        elseif ($t.Length -ge 5 -and $nn.Length -ge 5 -and ($nn.Contains($t) -or $t.Contains($nn))) { $best = [Math]::Max($best, 1) }
    }
    return $best
}

function Find-PortableMatch($id) {
    $res = @()
    if (-not [IO.Directory]::Exists($script:SavesRoot)) { return $res }
    foreach ($d in (Get-ChildItem -LiteralPath $script:SavesRoot -Directory -ErrorAction SilentlyContinue)) {
        if ($d.Name -like '_*') { continue }
        $sc = Name-Score (Norm-Name $d.Name) $id
        if ($sc -gt 0) { $res += [pscustomobject]@{ Path = $d.FullName; Score = $sc; Name = $d.Name } }
    }
    return @($res | Sort-Object Score -Descending)
}

function Classify-Folder([string]$dir) {
    $sv = 0; $cf = 0; $n = 0
    foreach ($f in (@(Files-In $dir) | Select-Object -First 400)) {
        if ($f.Name -match $script:JunkFile) { continue }
        $relParts = @((Rel-Of $dir $f.DirectoryName) -split '\\')
        if (@($relParts | Where-Object { $_ -match $script:JunkDir }).Count -gt 0) { continue }
        $n++
        $isCfg = ($f.Name -match $script:CfgName -and $f.Name -match $script:CfgExt) -or ($f.Extension -match '(?i)^\.(ini|cfg|conf|config|settings|prefs)$')
        if ($isCfg) { $cf++ } else { $sv++ }
    }
    $kind = 'Unknown'
    if ($sv -gt 0 -and $cf -gt 0) { $kind = 'Both' } elseif ($sv -gt 0) { $kind = 'Saves' } elseif ($cf -gt 0) { $kind = 'Settings' }
    return [pscustomobject]@{ Kind = $kind; Files = $n; SaveFiles = $sv; CfgFiles = $cf }
}

function Start-Scan($id) {
    $q = New-Object System.Collections.Generic.Stack[object]
    $roots = @(
        @((Token-Path '%APPDATA%'), 3), @((Token-Path '%LOCALAPPDATA%'), 3), @((Token-Path '%LOCALLOW%'), 3),
        @((Token-Path '%MYDOCUMENTS%'), 3), @((Join-Path (Token-Path '%MYDOCUMENTS%') 'My Games'), 2),
        @((Token-Path '%SAVEDGAMES%'), 2), @((Join-Path (Token-Path '%PUBLIC%') 'Documents'), 3),
        @((Join-Path (Token-Path '%USERPROFILE%') 'Documents'), 3)
    )
    $seen = @{}
    foreach ($r in $roots) {
        if ($r[0] -and [IO.Directory]::Exists($r[0]) -and -not $seen.ContainsKey($r[0].ToLower())) {
            $seen[$r[0].ToLower()] = $true
            $q.Push([pscustomobject]@{ Path = $r[0]; Depth = 0; Max = $r[1] })
        }
    }
    $script:Scan = [pscustomobject]@{ Queue = $q; Id = $id; Junctions = (New-Object System.Collections.ArrayList); Cands = (New-Object System.Collections.ArrayList); Visited = 0; Started = (Get-Date) }
}

# Processes a bounded slice of folders per timer tick. Returns $true when finished.
function Step-Scan {
    $sc = $script:Scan; $n = 0
    $limitReached = ($sc.Visited -gt 6000) -or (((Get-Date) - $sc.Started).TotalSeconds -gt 45)
    while ($sc.Queue.Count -gt 0 -and $n -lt 35 -and -not $limitReached) {
        $n++; $cur = $sc.Queue.Pop(); $sc.Visited++
        try {
            foreach ($sub in (New-Object System.IO.DirectoryInfo($cur.Path)).GetDirectories()) {
                if (($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $st = Get-PathState $sub.FullName; $t = Norm-Target $st.Target
                    if ($t -and $t.IndexOf('\Game Saves\', [StringComparison]::OrdinalIgnoreCase) -ge 0) { [void]$sc.Junctions.Add([pscustomobject]@{ Path = $sub.FullName; Target = $t }) }
                    continue
                }
                $s = Name-Score (Norm-Name $sub.Name) $sc.Id
                if ($sub.Name -match $script:ScanSkip -and $s -eq 0) { continue }
                if ($s -gt 0) { [void]$sc.Cands.Add([pscustomobject]@{ Path = $sub.FullName; Score = $s }) }
                if (($cur.Depth + 1) -lt $cur.Max) { $sc.Queue.Push([pscustomobject]@{ Path = $sub.FullName; Depth = ($cur.Depth + 1); Max = $cur.Max }) }
            }
        } catch {}
    }
    if ($limitReached -and $sc.Queue.Count -gt 0) { Write-SM "Search limit reached; using what was found so far." }
    return ($sc.Queue.Count -eq 0 -or $limitReached)
}

# Drops candidates nested inside another candidate, classifies the rest, rejects folders with only junk.
function Final-Candidates($sc) {
    $out = @()
    foreach ($c in @($sc.Cands | Sort-Object { $_.Path.Length })) {
        $nested = $false
        foreach ($o in $out) { if (Under-Path $c.Path $o.Path) { $nested = $true; break } }
        if ($nested) { continue }
        $cl = Classify-Folder $c.Path
        if ($cl.Kind -eq 'Unknown') { continue }
        $out += [pscustomobject]@{ Path = $c.Path; Score = $c.Score; Kind = $cl.Kind; Files = $cl.Files }
    }
    return @($out | Sort-Object Score -Descending | Select-Object -First 4)
}

function Game-Inside-Saves([string]$folder) {
    foreach ($d in (Get-ChildItem -LiteralPath $folder -Directory -Recurse -Depth 2 -ErrorAction SilentlyContinue)) {
        if ($d.Name -match '(?i)^(saves?|savedata|save_?data|savegames?|profiles?|mgspw_savedata_win)$' -and @(Files-In $d.FullName).Count -gt 0) { return $d.FullName }
    }
    return $null
}

# ============================================================ step primitives (each step is data; the timer runs one per tick)
function S-Do([string]$label, [string]$fn, $data) { return @{ K = 'do'; Label = $label; Fn = $fn; D = $data } }
function S-Robo([string]$src, [string]$dst, [string]$label, [bool]$verify, [string[]]$xd = @()) { return @{ K = 'robo'; Label = $label; Src = $src; Dst = $dst; Verify = $verify; Xd = @($xd) } }
function Q-Next($s, $steps) { $arr = [object[]]@($steps); if ($arr.Count -gt 0) { $s.Steps.InsertRange(0, $arr) } }
function Q-End($s, $step) { [void]$s.Steps.Add($step) }
function Backup-Dest([string]$game, [string]$label) {
    return (Join-Path $script:BackupRoot ((Safe-Name $game) + '\' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + $label))
}

function Test-SafeLocal([string]$L, [string]$P) {
    $root = $script:SsdRoot + '\'
    if (-not $P -or -not (Norm $P).StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { Write-SM "ERROR: portable path is not inside the SSD: $P"; return $false }
    if (-not $L -or $L.Length -lt 12 -or $L.Contains('%') -or (Under-Path $L $script:SsdRoot) -or (Same-Path $L $P)) { Write-SM "ERROR: local save path looks unsafe: $L"; return $false }
    if (-not [IO.Path]::IsPathRooted($L)) { Write-SM "ERROR: local save path is not a full path: $L"; return $false }
    foreach ($t in $script:Tokens) { if (Same-Path $L $t.P) { Write-SM "ERROR: local save path is a whole Windows folder ($L). Refusing."; return $false } }
    if ($script:TestProfile -and -not (Under-Path $L $script:TestProfile)) { Write-SM "ERROR (test mode): $L is outside the test profile $($script:TestProfile). Refusing."; return $false }
    return $true
}

# ---- actions (invoked by name; each returns 'next', 'again' or 'fail')
function Act-MkDir($s, $d) {
    if ([IO.Directory]::Exists($d.Path)) { return 'next' }
    try { [void][IO.Directory]::CreateDirectory($d.Path); Write-SM "Created folder: $($d.Path)"; return 'next' } catch { Write-SM "ERROR: cannot create $($d.Path): $($_.Exception.Message)"; return 'fail' }
}
function Act-Aside($s, $d) {
    $aside = $d.Path + '.pgh-local-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    try { Move-Item -LiteralPath $d.Path -Destination $aside -ErrorAction Stop } catch { Write-SM "ERROR: could not move the local folder aside (is the game running?): $($_.Exception.Message)"; return 'fail' }
    $s.LastAside = @{ From = $d.Path; To = $aside }
    Write-SM "Original local folder kept (renamed, not deleted): $aside"; return 'next'
}
# If linking fails after a folder was renamed aside, put the original folder back so the user is left as they started.
function Undo-Aside($s) {
    $a = $s.LastAside
    if (-not $a) { return }
    $s.LastAside = $null
    if ((Get-PathState $a.From).Exists) { Write-SM "NOTE: the original folder is still at $($a.To) (something else now exists at $($a.From))."; return }
    try { [IO.Directory]::Move($a.To, $a.From); Write-SM "Restored the original local folder to $($a.From) (nothing was lost)." }
    catch { Write-SM "WARNING: could not restore the original folder automatically. It is safe at: $($a.To)" }
}
# Creates a directory junction with mklink. (New-Item -ItemType Junction treats [ ] in a path as wildcards.)
function New-JunctionLink([string]$link, [string]$target) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:ComSpec
    $psi.Arguments = '/d /c mklink /J "' + $link + '" "' + $target + '"'
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEnd() + $p.StandardError.ReadToEnd()
    if (-not $p.WaitForExit(15000)) { try { $p.Kill() } catch {}; return "mklink did not finish in time" }
    if ($p.ExitCode -ne 0) { return ($out.Trim()) }
    return $null
}
function Act-RemoveEmpty($s, $d) {
    if (@(Files-In $d.Path).Count -gt 0) { Write-SM "ERROR: folder is no longer empty; stopping."; return 'fail' }
    $st = Get-PathState $d.Path
    if ($st.IsLink) { Write-SM "ERROR: $($d.Path) is now a link; stopping."; return 'fail' }
    try { Remove-Item -LiteralPath $d.Path -Recurse -Force -ErrorAction Stop; Write-SM "Removed empty local folder (no files in it): $($d.Path)"; return 'next' } catch { Write-SM "ERROR: $($_.Exception.Message)"; return 'fail' }
}
function Act-RemoveLink($s, $d) {
    $st = Get-PathState $d.Path
    if (-not $st.IsLink) { Write-SM "ERROR: $($d.Path) is not a link any more; stopping."; return 'fail' }
    # Directory.Delete(non-recursive) on a junction removes only the link, never the target's files.
    try { [IO.Directory]::Delete($d.Path, $false); Write-SM "Removed stale link (no files touched): $($d.Path)"; return 'next' } catch { Write-SM "ERROR: could not remove link: $($_.Exception.Message)"; return 'fail' }
}
function Act-Link($s, $d) {
    $L = $d.Local; $P = $d.Portable
    $parent = Split-Path -Parent $L
    if ($parent -and -not [IO.Directory]::Exists($parent)) { try { [void][IO.Directory]::CreateDirectory($parent); Write-SM "Created parent folder: $parent" } catch { Write-SM "ERROR: cannot create $parent : $($_.Exception.Message)"; return 'fail' } }
    if (-not [IO.Directory]::Exists($P)) { Write-SM "ERROR: junction target does not exist: $P"; Undo-Aside $s; return 'fail' }
    if ((Get-PathState $L).Exists) { Write-SM "ERROR: something already exists at $L; not creating the junction."; return 'fail' }
    Write-SM "Creating junction: $L -> $P"
    $err = $null
    try { $err = New-JunctionLink $L $P } catch { $err = $_.Exception.Message }
    if ($err) { Write-SM "ERROR: could not create junction: $err"; Undo-Aside $s; return 'fail' }
    $r = Act-VerifyLink $s $d
    if ($r -eq 'fail') { Undo-Aside $s }
    return $r
}
function Act-VerifyLink($s, $d) {
    $st = Get-PathState $d.Local
    if ($st.IsLink -and (Same-Path (Norm-Target $st.Target) $d.Portable) -and (@(Files-In $d.Local).Count -eq @(Files-In $d.Portable).Count)) {
        Write-SM "Junction verified: $($d.Local) -> $($d.Portable) ($(@(Files-In $d.Portable).Count) file(s) readable through it)"; return 'next'
    }
    Write-SM "ERROR: junction verification FAILED (target '$($st.Target)'). The game will not be launched."
    if ($st.IsLink -and -not $d.KeepOnFail) { try { [IO.Directory]::Delete($d.Local, $false); Write-SM "The new link was removed again; no files were touched." } catch {} }
    return 'fail'
}
function Act-Remember($s, $d) {
    $d.Loc.Verified = $true; $d.Loc.LastVerified = (Get-Date).ToString('s'); $d.Loc.LastPC = $env:COMPUTERNAME
    [void](Save-Config); return 'next'
}
function Act-PostCheck($s, $d) {
    $st = Get-PathState $d.Local
    if ($st.IsLink -and (Same-Path (Norm-Target $st.Target) $d.Portable)) { Write-SM "Junction intact. $($d.Kind) remain stored on the portable SSD."; return 'next' }
    Write-SM "WARNING: the junction at $($d.Local) is no longer intact. Check it before the next launch."; $s.Warn = $true; return 'next'
}
function Act-PostSync($s, $d) {
    $L = $d.Local; $P = $d.Portable
    if (@(Files-In $L).Count -eq 0) { Write-SM "WARNING: no local files found after the game closed. Portable data left unchanged."; $s.Warn = $true; return 'next' }
    $new = @()
    if (@(Files-In $P).Count -gt 0) { $new += (S-Robo $P (Backup-Dest $s.Name 'portable-before-sync') "Backup of the portable $($d.Kind) before sync" $true) }
    $new += (S-Do 'mkdir' 'Act-MkDir' @{ Path = $P })
    $new += (S-Robo $L $P "Saving progress to SSD ($($d.Kind))" $true)
    $new += (S-Do 'synced' 'Act-Say' @{ Msg = "Your progress has been copied back to the portable SSD ($P)." })
    Q-Next $s $new
    return 'next'
}
function Act-Say($s, $d) { Write-SM $d.Msg; return 'next' }

# ---- junction planner
function Plan-Junction($s, $loc, [string]$L, [string]$P) {
    $name = $s.Name; $kind = $loc.Kind
    $new = New-Object System.Collections.ArrayList
    $linkData = @{ Local = $L; Portable = $P }
    $pf = @(Files-In $P); $pDir = [IO.Directory]::Exists($P)
    $st = Get-PathState $L
    if ($st.Exists -and -not $st.IsDir) { Write-SM "ERROR: a FILE exists at the local save path ($L). Stopping; nothing changed."; return 'fail' }
    $lf = @(); if ($st.Exists -and -not $st.IsLink) { $lf = @(Files-In $L) }
    Write-SM "$kind : portable = $P ($(if ($pDir) { "$($pf.Count) file(s)" } else { 'not created yet' }))"
    if (-not $pDir -and $lf.Count -eq 0 -and -not (Allow-NewPortable $loc)) {
        Write-SM "ERROR: the portable save folder was not found: $P"
        Write-SM "Not creating an empty save folder (that would silently start a new save). Check the folder name under Game Saves on the SSD, or use SAVE SETUP."
        return 'fail'
    }
    Write-SM "Checking local path: $L"
    $exp = Opt $loc 'Expect'
    if ($exp) {
        $hit = @($pf | Where-Object { $_.Name -ieq [string]$exp })
        if ($hit.Count -gt 0) { Write-SM "Found expected save file '$exp' in the portable save ($($hit.Count))." } else { Write-SM "WARNING: expected save file '$exp' is not in the portable save." }
    }
    $dn = Get-DocsNote ([string]$loc.Local); if ($dn) { Write-SM $dn }

    if ($st.IsLink) {
        $tn = Norm-Target $st.Target
        if ($tn -and (Same-Path $tn $P)) {
            Write-SM "Existing junction already points at the portable folder."
            [void]$new.Add((S-Do 'verify' 'Act-VerifyLink' (@{ KeepOnFail = $true } + $linkData)))
        } elseif ($tn -and -not [IO.Directory]::Exists($tn)) {
            Write-SM "Existing junction points to '$tn', which does not exist on this PC (old drive letter?). Only the link will be re-pointed."
            [void]$new.Add((S-Do 'unlink' 'Act-RemoveLink' @{ Path = $L }))
            if (-not $pDir) { [void]$new.Add((S-Do 'mkdir' 'Act-MkDir' @{ Path = $P })) }
            [void]$new.Add((S-Do 'link' 'Act-Link' $linkData))
        } else {
            Write-SM "ERROR: $L is a link to '$tn', which is NOT the portable folder. Stopping so nothing is followed or overwritten. Fix or remove that link manually."
            return 'fail'
        }
    }
    elseif (-not $st.Exists -or $lf.Count -eq 0) {
        if ($pf.Count -eq 0) { Write-SM "No existing data on either side; the game will save straight to the SSD." }
        if (-not $pDir) { [void]$new.Add((S-Do 'mkdir' 'Act-MkDir' @{ Path = $P })) }
        if ($st.Exists) { Write-SM "Local folder exists but has no files; it will be replaced by the junction."; [void]$new.Add((S-Do 'rmempty' 'Act-RemoveEmpty' @{ Path = $L })) }
        else { Write-SM "No local folder yet." }
        [void]$new.Add((S-Do 'link' 'Act-Link' $linkData))
    }
    else {
        Write-SM "Local $kind folder has $($lf.Count) file(s) on this PC."
        if ($pf.Count -eq 0) {
            Write-SM "Portable folder is empty or missing: the local data is backed up, copied to the SSD and verified, then linked."
            [void]$new.Add((S-Robo $L (Backup-Dest $name "local-$kind") "Backup of local $kind" $true))
            if (-not $pDir) { [void]$new.Add((S-Do 'mkdir' 'Act-MkDir' @{ Path = $P })) }
            [void]$new.Add((S-Robo $L $P "Copy of local $kind to SSD" $true))
            [void]$new.Add((S-Do 'aside' 'Act-Aside' @{ Path = $L }))
            [void]$new.Add((S-Do 'link' 'Act-Link' $linkData))
        } else {
            if (Dirs-Identical $L $P) { Write-SM "Local data is identical to the portable data." }
            else {
                Write-SM "WARNING: local $kind DIFFERS from the portable $kind."
                $q = "$name has $kind on THIS PC that differ from the portable $kind on the SSD.`r`n`r`nYES = use the portable data. The local folder is backed up to Game Saves\_Backups and renamed (kept, never deleted).`r`nNO = cancel; nothing changes.`r`n`r`nLocal: $L`r`nPortable: $P"
                if (-not (Ask-YesNo $q "Save conflict - $name")) { Write-SM "Cancelled by user. Nothing was changed."; return 'fail' }
            }
            [void]$new.Add((S-Robo $L (Backup-Dest $name "local-$kind") "Backup of local $kind" $true))
            [void]$new.Add((S-Do 'aside' 'Act-Aside' @{ Path = $L }))
            [void]$new.Add((S-Do 'link' 'Act-Link' $linkData))
        }
    }
    [void]$new.Add((S-Do 'remember' 'Act-Remember' @{ Loc = $loc }))
    Q-Next $s $new
    [void]$s.PostSteps.Add((S-Do 'postcheck' 'Act-PostCheck' @{ Local = $L; Portable = $P; Kind = $kind }))
    return 'next'
}

# ---- copy-before-launch / sync-after-exit planner
function Plan-Copy($s, $loc, [string]$L, [string]$P) {
    $name = $s.Name; $kind = $loc.Kind
    $new = New-Object System.Collections.ArrayList
    $st = Get-PathState $L
    if ($st.Exists -and ($st.IsLink -or -not $st.IsDir)) { Write-SM "ERROR: the local save path is a link or a file, which the copy method will not touch ($L)."; return 'fail' }
    $req = Opt $loc 'RequireSub'
    $portableWins = ((Opt $loc 'Policy') -eq 'PortableWins')

    if ($portableWins) {
        # Portable-wins copy method: back up local, restore portable, play, copy back.
        if (-not [IO.Directory]::Exists($P)) { Write-SM "ERROR: portable save folder not found: $P"; return 'fail' }
        if ($req -and -not [IO.Directory]::Exists((Join-Path $P $req))) { Write-SM "ERROR: portable $req folder is missing. Aborting to protect your saves."; return 'fail' }
        $parent = Split-Path -Parent $L
        [void]$new.Add((S-Do 'mkdir' 'Act-MkDir' @{ Path = $parent }))
        if ($st.Exists -and (Items-In $L) -gt 0) {
            if ((Opt $loc 'LocalBackup') -eq 'LocalParent') {
                $bk = Join-Path $parent ('Backups\' + (Split-Path -Leaf $L) + '_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
            } else { $bk = Backup-Dest $name "local-$kind" }
            Write-SM "Backing up existing PC saves to $bk"
            [void]$new.Add((S-Robo $L $bk "Local save backup" $true))
        }
        [void]$new.Add((S-Robo $P $L "Restoring portable saves to this PC" $true))
    } else {
        $pf = @(Files-In $P); $lf = @(Files-In $L)
        Write-SM "$kind (copy + sync): portable $($pf.Count) file(s), local $($lf.Count) file(s)"
        if ($pf.Count -gt 0) {
            if ($lf.Count -eq 0) { [void]$new.Add((S-Robo $P $L "Restore of $kind to this PC" $true)) }
            elseif (Dirs-Identical $L $P) { Write-SM "Local data already identical to the portable data. No restore needed." }
            else {
                $q = "$name has local $kind that differ from the portable $kind.`r`n`r`nYES = back up the local copy (Game Saves\_Backups), rename it, and restore the portable data.`r`nNO = cancel; nothing changes."
                if (-not (Ask-YesNo $q "Save conflict - $name")) { Write-SM "Cancelled by user. Nothing was changed."; return 'fail' }
                [void]$new.Add((S-Robo $L (Backup-Dest $name "local-$kind") "Backup of local $kind" $true))
                [void]$new.Add((S-Do 'aside' 'Act-Aside' @{ Path = $L }))
                [void]$new.Add((S-Robo $P $L "Restore of $kind to this PC" $true))
            }
        } elseif ($lf.Count -gt 0) {
            Write-SM "Portable folder is empty: copying this PC's $kind to the SSD first (backup + verify)."
            [void]$new.Add((S-Robo $L (Backup-Dest $name "local-$kind") "Backup of local $kind" $true))
            [void]$new.Add((S-Do 'mkdir' 'Act-MkDir' @{ Path = $P }))
            [void]$new.Add((S-Robo $L $P "Copy of local $kind to SSD" $true))
        } else {
            if (-not [IO.Directory]::Exists($P) -and -not (Allow-NewPortable $loc)) { Write-SM "ERROR: the portable save folder was not found: $P. Not creating an empty save folder."; return 'fail' }
            [void]$new.Add((S-Do 'mkdir' 'Act-MkDir' @{ Path = $P }))
        }
    }
    [void]$new.Add((S-Do 'remember' 'Act-Remember' @{ Loc = $loc }))
    Q-Next $s $new
    [void]$s.PostSteps.Add((S-Do 'postsync' 'Act-PostSync' @{ Local = $L; Portable = $P; Kind = $kind }))
    $s.NeedsPost = $true
    return 'next'
}

# A brand-new empty portable folder may only be created for a location set up in this app (detected/manual) that was never confirmed.
# Known/seeded/migrated games whose SSD folder is missing STOP instead (never silently start a new empty save).
function Allow-NewPortable($loc) { return (((Opt $loc 'Source') -match '^(detected|manual)') -and -not (Opt $loc 'Verified')) }

function Act-PlanLocation($s, $d) {
    $loc = $d.Loc
    $L = Expand-Save ([string]$loc.Local); $P = Portable-Abs $loc
    Write-SM "Checking $($s.Name) $($loc.Kind) configuration (method: $($loc.Method))..."
    if (-not (Test-SafeLocal $L $P)) { return 'fail' }
    if ((Opt $loc 'Source') -eq 'v3-rules' -and -not (Opt $loc 'Verified')) {
        $st = Get-PathState $L
        if (-not ($st.IsLink -and (Same-Path (Norm-Target $st.Target) $P))) {
            $q = "The save location for $($s.Name) comes from the old Update 3 rules file and has not been confirmed yet:`r`n`r`n$L`r`n`r`nYES = this is correct, connect it to the portable save ($P).`r`nNO = do not use it; detect or choose the folder instead.`r`n`r`nYou are only asked once."
            if (-not (Ask-YesNo $q "Confirm save location - $($s.Name)")) {
                Write-SM "Old path not used. Removing it from the configuration (nothing on disk is changed) and detecting instead."
                $s.Entry.Locations = @(@($s.Entry.Locations) | Where-Object { -not [object]::ReferenceEquals($_, $loc) })
                [void](Save-Config)
                Q-Next $s (Detect-Steps)
                return 'next'
            }
            Write-SM "Path confirmed by user."
        }
    }
    if ($loc.Method -eq 'CopySync') { return (Plan-Copy $s $loc $L $P) }
    return (Plan-Junction $s $loc $L $P)
}

function Add-Location($entry, [string]$kind, [string]$portableRel, [string]$local, [string]$method, [string]$source, [bool]$perPC) {
    $loc = New-Location $kind $portableRel (To-Token $local) $method
    $loc.Source = $source; $loc.PerPC = $perPC
    $entry.Locations = @($entry.Locations) + @($loc)
    return $loc
}

# ============================================================ session steps: identify, detect, decide, launch
function Detect-Steps { return @((S-Do 'dstart' 'Act-DetectStart' @{}), (S-Do 'dstep' 'Act-DetectStep' @{}), (S-Do 'ddecide' 'Act-DetectDecide' @{})) }
function Launch-Chain { return @((S-Do 'launch' 'Act-Launch' @{}), @{ K = 'game'; Label = 'wait' }, (S-Do 'post' 'Act-EnqPost' @{}), (S-Do 'finish' 'Act-Finish' @{})) }

function Test-GameRunning([string]$folder) {
    $pre = (Norm $folder) + '\'
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        try { if ($p.Id -ne $PID -and $p.Path -and $p.Path.StartsWith($pre, [StringComparison]::OrdinalIgnoreCase)) { return $true } } catch {}
    }
    return $false
}

function Act-Identify($s, $d) {
    $g = $s.G; $entry = Get-GameCfg $g.Name $true
    $s.Entry = $entry
    Write-LN "Selected: $($g.Name)"
    Write-LN "Executable: $($g.Exe)"
    if (-not (Test-Path -LiteralPath $g.Exe)) { Write-LN "ERROR: game executable not found: $($g.Exe)"; return 'fail' }
    if (Test-GameRunning $g.Folder) { Write-LN "ERROR: $($g.Name) is already running. Close it before launching it from the hub."; return 'fail' }
    foreach ($l in @($entry.Locations)) {
        $pn = Opt $l 'ProcessName'
        if ($pn -and (Get-Process -Name $pn -ErrorAction SilentlyContinue)) { Write-LN "ERROR: $($g.Name) is already running ($pn). Close it before using this launcher."; return 'fail' }
    }
    if ((Opt $entry 'Note')) { Write-SM "Note: $($entry.Note)" }
    $locs = @($entry.Locations)
    if ($locs.Count -gt 0) {
        $steps = @(); foreach ($l in $locs) { $steps += (S-Do 'plan' 'Act-PlanLocation' @{ Loc = $l }) }
        Q-Next $s $steps
    } elseif ((Opt $entry 'InGame')) {
        Write-SM "Save data is stored inside the game folder ($($entry.InGame)), so it is already on the SSD. No redirection needed."
    } elseif ((Opt $entry 'NoSaves')) {
        Write-SM "WARNING: no save redirection is set up for $($g.Name) (skipped earlier, or it still needs inspection). It will use its normal save location on this PC; the portable save folder is NOT touched. Use SAVE SETUP when you are ready to configure it."
    } else {
        Write-SM "No remembered save setup for this game. Detecting save and settings locations (bounded search of standard folders)..."
        Q-Next $s (Detect-Steps)
    }
    if (-not $s.SetupOnly) { foreach ($x in (Get-HelperSteps $g.Name 'Pre')) { Q-End $s $x }; foreach ($x in (Launch-Chain)) { Q-End $s $x } }
    else { Q-End $s (S-Do 'finish' 'Act-Finish' @{}) }
    return 'next'
}
function Act-DetectStart($s, $d) {
    $s.Id = Get-Identity $s.G
    Write-SM ("Looking for: " + ($s.Id.Tokens -join ', '))
    Start-Scan $s.Id; return 'next'
}
function Act-DetectStep($s, $d) { if (Step-Scan) { return 'next' }; return 'again' }

function Act-Manual($s, $d) {
    $g = $s.G; $entry = $s.Entry
    if (-not $s.Id) { $s.Id = Get-Identity $g }
    $p0 = $d.P0
    if (-not $p0) {
        $pm = @(Find-PortableMatch $s.Id)
        if ($pm.Count -eq 1 -or ($pm.Count -gt 1 -and $pm[0].Score -gt $pm[1].Score)) { $p0 = $pm[0] }
    }
    $r = Show-ManualDialog $g.Name $p0 $d.Why (-not $s.SetupOnly)
    if (-not $r) { Write-SM "Setup cancelled by user. Nothing was changed."; return 'fail' }
    if ($r.Skip) { $entry.NoSaves = $true; [void](Save-Config); Write-SM "Launching without save setup (remembered). Use SAVE SETUP later to configure this game."; return 'next' }
    $chosen = Norm $r.Path
    if (Under-Path $chosen $script:SsdRoot) { Write-SM "ERROR: that folder is on the SSD itself. Choose the folder on this PC where the game keeps its data."; return 'fail' }
    $kind = $r.Kind
    $rel = if ($p0) { Ssd-Rel $p0.Path } else { 'Game Saves\' + (Safe-Name $g.Name) }
    if ($kind -eq 'Settings' -and -not $p0) { $rel += ' - Settings' }
    foreach ($l in @($entry.Locations)) { if (Same-Path ([string]$l.Portable) $rel) { $rel = $rel + ' - ' + $kind; break } }
    $meth = if ($r.Copy) { 'CopySync' } else { 'Junction' }
    $loc = Add-Location $entry $kind $rel $chosen $meth 'manual' $r.PerPC
    $entry.NoSaves = $false
    [void](Save-Config)
    Write-SM "Remembered: $(To-Token $chosen) ($kind, $meth) -> $rel"
    Q-Next $s @((S-Do 'plan' 'Act-PlanLocation' @{ Loc = $loc }))
    return 'next'
}

function Act-DetectDecide($s, $d) {
    $g = $s.G; $entry = $s.Entry; $sc = $script:Scan
    Write-SM "Search finished ($($sc.Visited) folders examined)."
    $pm = @(Find-PortableMatch $s.Id)
    $p0 = $null
    if ($pm.Count -gt 0 -and ($pm.Count -eq 1 -or $pm[0].Score -gt $pm[1].Score)) { $p0 = $pm[0] }
    elseif ($pm.Count -gt 1) { Write-SM "Several portable folders look similar ($(($pm | ForEach-Object { $_.Name }) -join ', ')); not guessing." }
    if ($p0) { Write-SM "Existing portable data found: $($p0.Path)" }
    $new = @()
    # 1) junctions on this PC that already point into Game Saves for this game
    foreach ($j in $sc.Junctions) {
        $tName = Norm-Name (Split-Path -Leaf $j.Target)
        $rel = $null
        $k = $j.Target.IndexOf('\Game Saves\', [StringComparison]::OrdinalIgnoreCase)
        if ($k -ge 0) { $rel = $j.Target.Substring($k + 1) }
        if (-not $rel) { continue }
        if (($p0 -and (Same-Path $rel (Ssd-Rel $p0.Path))) -or (Name-Score $tName $s.Id) -gt 0) {
            if (-not [IO.Directory]::Exists((Ssd-Abs $rel))) { Write-SM "Found a junction $($j.Path) -> $($j.Target), but $rel is not on this SSD. Ignored."; continue }
            $cl = Classify-Folder (Ssd-Abs $rel)
            $kind = if ($cl.Kind -ne 'Unknown') { $cl.Kind } else { 'Saves' }
            Write-SM "Found an existing junction: $($j.Path) -> $($j.Target)"
            $loc = Add-Location $entry $kind $rel $j.Path 'Junction' 'detected-junction' $false
            $new += (S-Do 'plan' 'Act-PlanLocation' @{ Loc = $loc })
        }
    }
    if ($new.Count -gt 0) { [void](Save-Config); Q-Next $s $new; return 'next' }
    # 2) name-matched folders that contain real save/settings files (asks before using them)
    $cands = @(Final-Candidates $sc)
    if ($cands.Count -gt 0) {
        $txt = ($cands | ForEach-Object { "- $($_.Path)   [$($_.Kind), $($_.Files) file(s)]" }) -join "`r`n"
        Write-SM "Candidate folders:`r`n$txt"
        $q = "$($g.Name): these folders on this PC look like its saves/settings:`r`n`r`n$txt`r`n`r`nYES = use them (existing data is backed up first, then redirected to the SSD).`r`nNO = choose the folder yourself."
        if (Ask-YesNo $q "Confirm detected folders - $($g.Name)") {
            $base = if ($p0) { Ssd-Rel $p0.Path } else { 'Game Saves\' + (Safe-Name $g.Name) }
            $i = 0
            foreach ($c in $cands) {
                $rel = if ($i -eq 0) { $base } else { $base + ' - Extra ' + $i }
                $meth = if ($c.Path -match '\\(MicrosoftStore|Packages|WindowsApps)\\') { 'CopySync' } else { 'Junction' }
                $loc = Add-Location $entry $c.Kind $rel $c.Path $meth 'detected-name' $false
                $new += (S-Do 'plan' 'Act-PlanLocation' @{ Loc = $loc }); $i++
            }
            [void](Save-Config); Q-Next $s $new; return 'next'
        }
        Q-Next $s @((S-Do 'manual' 'Act-Manual' @{ P0 = $p0; Why = "You declined the detected folders." }))
        return 'next'
    }
    # 3) saves already inside the game folder (already portable)
    if (-not $p0) {
        $ins = Game-Inside-Saves $g.Folder
        if ($ins) {
            Write-SM "Save data is stored inside the game folder ($ins), so it is already portable. No redirection needed (remembered)."
            $entry.InGame = (Ssd-Rel $ins); [void](Save-Config); return 'next'
        }
    }
    # 4) manual selection
    Q-Next $s @((S-Do 'manual' 'Act-Manual' @{ P0 = $p0; Why = "Automatic detection was inconclusive." }))
    return 'next'
}

function Act-SetupStart($s, $d) {
    $g = $s.G; $entry = Get-GameCfg $g.Name $true; $s.Entry = $entry
    Write-SM "SAVE SETUP: $($g.Name)"
    $has = (@($entry.Locations).Count -gt 0) -or (Opt $entry 'InGame') -or (Opt $entry 'NoSaves')
    if ($has) {
        $cur = (@($entry.Locations) | ForEach-Object { "- $($_.Local)  ->  $($_.Portable)  [$($_.Method), $($_.Kind)]" }) -join "`r`n"
        if ((Opt $entry 'InGame')) { $cur += "`r`n- saves inside the game folder: $($entry.InGame)" }
        if ((Opt $entry 'NoSaves')) { $cur += "`r`n- save setup skipped" }
        $a = Ask-SetupChoice "Current save setup for $($g.Name):`r`n$cur`r`n`r`nYES = forget it and set up again (existing junctions and files are NOT touched).`r`nNO = keep it and add another folder (for example a separate settings folder).`r`nCANCEL = do nothing." "Save setup - $($g.Name)" (@(Get-SettingsLocations $entry).Count -gt 0)
        if ($a -eq 'Cancel') { Write-SM "Cancelled."; return 'fail' }
        if ($a -eq 'PerPC') { Q-Next $s @((S-Do 'pcstart' 'Act-PerPcStart' @{}), (S-Do 'finish' 'Act-Finish' @{})); return 'next' }
        if ($a -eq 'Yes') {
            $entry.Locations = @(); $entry.NoSaves = $false; if ($entry.Contains('InGame')) { $entry.Remove('InGame') }
            [void](Save-Config); Write-SM "Previous setup forgotten (nothing on disk was changed)."
        }
    }
    Q-Next $s @((S-Do 'manual' 'Act-Manual' @{ Why = "SAVE SETUP: choose the folder where this game keeps its data on this PC." }), (S-Do 'finish' 'Act-Finish' @{}))
    return 'next'
}

function Act-Launch($s, $d) {
    $g = $s.G
    Write-LN "Starting $($g.Name)..."
    Set-Footer "Launching $($g.Name)..."
    $plan = Get-LaunchPlan $g
    $sp = @{ FilePath = $plan.FilePath; WorkingDirectory = $plan.WorkDir; PassThru = $true }
    if ($plan.Args) { $sp.ArgumentList = $plan.Args }
    if ($plan.NeedsPrompt) { $sp.Verb = 'RunAs'; Write-LN "Starting as administrator - Windows will ask for permission." }
    if ($plan.Args -or $plan.Admin -or $plan.WorkDirMissing) { Write-LN ((Format-LaunchLine $plan) -replace "`r`n", '  |  ') }
    try { $p = Start-Process @sp } catch { Write-LN "ERROR: could not start the game: $($_.Exception.Message)"; return 'fail' }
    try { $null = $p.Handle } catch {}
    $s.Proc = $p; $s.Launched = $true
    $s.PlayStart = Get-Date; $s.LastSeen = $s.PlayStart; $s.PlayCounted = 0; $s.PlayFlushAt = $s.PlayStart
    if ($plan.Admin) { $s.AdminName = [IO.Path]::GetFileNameWithoutExtension($plan.FilePath) }
    try { Mark-Played $g.Name $s.PlayStart } catch {}
    Write-LN "Game is running (PID $($p.Id)). The dashboard stays usable."
    Set-Footer "$($g.Name) is running..."
    return 'next'
}
function Act-EnqPost($s, $d) {
    Write-SM "Game closed."
    $post = @($s.PostSteps.ToArray()) + @(Get-HelperSteps $s.Name 'Post')
    if ($post.Count -gt 0) { Q-Next $s $post }
    return 'next'
}
function Act-Finish($s, $d) {
    $name = $s.Name
    Write-LN "Session finished: $name"
    $warn = $s.Warn
    Write-History $s $(if ($warn) { 'warnings' } else { 'ok' })
    Reset-Run
    if ($warn) { Set-Footer "$name - SAVE WARNING, see CONSOLE tab."; Write-LN "Ready (with save warnings - see above)." }
    else { Set-Footer "$name done. Ready."; Write-LN "Ready." }
    try { if ($script:Window) { $script:Window.Activate() | Out-Null } } catch {}
    if (-not $script:SsdLost) { Refresh-Library }
    return 'done'
}

# ============================================================ runner
function Reset-Run { $script:Sess = $null; $script:Busy = $false; Update-Details }

function Abort-Session([string]$msg) {
    $s = $script:Sess; if (-not $s) { return }
    Write-SM $msg
    $s.Cur = $null
    if ($s.Launched) {
        $s.Warn = $true; $s.Steps.Clear(); Q-End $s (S-Do 'finish' 'Act-Finish' @{})
        Write-SM "A post-game step failed. Review the messages above; local data was not deleted."
    } else {
        if (@('restore', 'perpc', 'cleanup') -contains [string]$s.Kind) { Write-LN "The $($s.Kind) job stopped. Nothing was deleted." }
        elseif ($s.SetupOnly) { Write-LN "Save setup stopped. Nothing was deleted." }
        else { Write-LN "Launch cancelled: save preparation did not succeed. The game was NOT started. No data was deleted." }
        Write-History $s 'stopped'; $n = $s.Name; Reset-Run
        Set-Footer "Stopped: $n (see CONSOLE)."
    }
}

function Advance-Session {
    $s = $script:Sess
    if (-not $s) { return }
    $c = $s.Cur
    if ($c) {
        if ($c.K -eq 'robo') {
            if (-not $c.Proc.HasExited) { return }
            $code = $c.Proc.ExitCode; $s.Cur = $null
            if ($code -ge 8) { Abort-Session "ERROR: $($c.Label) failed (robocopy exit code $code)."; return }
            if ($c.Verify -and -not (Files-Copied $c.Src $c.Dst @($c.Xd))) { Abort-Session "ERROR: $($c.Label): verification FAILED. Source data is untouched."; return }
            Write-SM "$($c.Label) completed and verified."
            Hist-Robo $s $c
            return
        }
        if ($c.K -eq 'helper') {
            $done = Test-ProcExited $c.Proc
            if (-not $done) {
                if (((Get-Date) - $c.Started).TotalSeconds -gt $script:HelperTimeout) {
                    $s.Cur = $null
                    if ($c.Required) { Abort-Session "ERROR: required $($c.Label) did not finish within $($script:HelperTimeout) s."; return }
                    Write-LN "WARNING: $($c.Label) is still running after $($script:HelperTimeout) s; continuing without waiting."; $s.Warn = $true
                }
                return
            }
            $code = $null; try { $code = $c.Proc.ExitCode } catch {}
            Read-HelperOutput $c
            $s.Cur = $null
            if ($null -ne $code -and $code -ne 0) {
                if ($c.Required) { Abort-Session "ERROR: required $($c.Label) failed (exit code $code)."; return }
                Write-LN "WARNING: $($c.Label) exited with code $code (not required - continuing)."; $s.Warn = $true
            } else { Write-LN "$($c.Label) finished (exit code $code)." }
            return
        }
        if ($c.K -eq 'game') {
            $now = Get-Date
            if (-not $c.ExitAt) {
                if (-not (Test-ProcExited $s.Proc)) { $s.LastSeen = $now; Flush-PlayTime $s $false; return }
                $c.ExitAt = $now; $code = $null; try { $code = $s.Proc.ExitCode } catch {}
                if ($s.Hist) { $s.Hist.Exit = $code }
                Write-LN "Game exit code: $code. Checking that no other game process is still running..."
                return
            }
            if (($now - $c.ExitAt).TotalSeconds -lt 5) { return }
            if ($c.Last -and ($now - $c.Last).TotalSeconds -lt 1.5) { return }
            $c.Last = $now
            if ((Test-GameRunning $s.G.Folder) -or ($s.AdminName -and (Get-Process -Name $s.AdminName -ErrorAction SilentlyContinue))) { $s.LastSeen = $now; if (-not $c.Said) { Write-LN "Game files are still in use by another process; waiting..."; $c.Said = $true }; return }
            $s.Cur = $null
            Flush-PlayTime $s $true
            return
        }
    }
    if ($s.Steps.Count -eq 0) { Reset-Run; return }
    $st = $s.Steps[0]; $s.Steps.RemoveAt(0)
    if ($st.K -eq 'robo') {
        Write-SM "$($st.Label)..."
        try {
            # Never /MIR or /PURGE: robocopy may add or update files but never deletes anything. /XJ = do not follow junctions.
            $a = '"' + (Norm $st.Src) + '" "' + (Norm $st.Dst) + '" /E /COPY:DAT /DCOPY:DAT /R:2 /W:2 /XJ /NP /NFL /NDL /NJH /NJS' + $(if (@($st.Xd).Count -gt 0) { ' /XD ' + ((@($st.Xd) | ForEach-Object { '"' + $_ + '"' }) -join ' ') } else { '' })
            $st.Proc = Start-Process -FilePath robocopy.exe -ArgumentList $a -WindowStyle Hidden -PassThru
            $null = $st.Proc.Handle; $s.Cur = $st
        } catch { Abort-Session "ERROR: could not start robocopy: $($_.Exception.Message)" }
        return
    }
    if ($st.K -eq 'game') { $s.Cur = $st; return }
    $r = $null
    try { $r = & $st.Fn $s $st.D } catch { Abort-Session "ERROR in step '$($st.Label)': $($_.Exception.Message)"; return }
    $r = @($r)[-1]
    if ($r -eq 'again') { $s.Steps.Insert(0, $st) }
    elseif ($r -eq 'fail') { Abort-Session "Stopping: step '$($st.Label)' did not succeed." }
}

function Start-Session($g, [bool]$setupOnly) {
    if (-not $g -or $g.IsHeader) { return }
    if (-not $script:SsdLost -and -not (Test-SsdPresent)) { Handle-SsdLost }
    if ($script:SsdLost) { Set-Footer 'The SSD is not available - reconnect it first.'; return }
    if ($script:Busy) { Set-Footer 'A job is already running - wait for it to finish.'; return }
    if (-not $setupOnly -and -not $g.Exe) { Set-Footer "$($g.Name) has no launch executable yet ($($g.ModeText)) - use CHOOSE EXE."; Write-LN "PLAY is not available for $($g.Name): no launch executable yet. Use CHOOSE EXE."; return }
    $script:Busy = $true
    if ($script:PlayButton) { $script:PlayButton.IsEnabled = $false }
    Set-Footer $(if ($setupOnly) { "Save setup: $($g.Name)..." } else { "Preparing $($g.Name)..." })
    Write-Console "========================================"
    if ($script:MainTabs) { $script:MainTabs.SelectedIndex = 1 }
    $script:Sess = @{ G = $g; Name = $g.Name; Steps = (New-Object System.Collections.ArrayList); PostSteps = (New-Object System.Collections.ArrayList)
                      Cur = $null; Proc = $null; Launched = $false; Warn = $false; Entry = $null; Id = $null; SetupOnly = $setupOnly; NeedsPost = $false; Kind = $(if ($setupOnly) { 'setup' } else { 'play' }); Hist = (New-Hist $g.Name $(if ($setupOnly) { 'setup' } else { 'play' })) }
    if ($setupOnly) { Q-End $script:Sess (S-Do 'setup' 'Act-SetupStart' @{}) }
    else { Q-End $script:Sess (S-Do 'identify' 'Act-Identify' @{}) }
}
function Start-SelectedGame { if ($script:GameList) { Start-Session $script:GameList.SelectedItem $false } }
function Start-SaveSetup { if ($script:GameList) { Start-Session $script:GameList.SelectedItem $true } }

# ============================================================ library
function Get-ExeCandidates([string]$folder) {
    $skip = '(?i)(unins|uninstall|setup|install|redist|crash|report|vc_redist|dxsetup|eossdk|benchmark|dedicatedserver|server|launcherpatch)'
    return @(Get-ChildItem -LiteralPath $folder -Filter *.exe -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch $skip -and $_.FullName -notmatch '(?i)\\(redist|redistributables|_commonredist|support|directx|vcredist)\\' })
}

function Get-SaveLabel([string]$name) {
    $e = Get-GameCfg $name $false
    if (-not $e) { return "Save: detected on first PLAY" }
    $locs = @($e.Locations)
    if ($locs.Count -gt 0) {
        $m = @($locs | ForEach-Object { if ($_.Method -eq 'CopySync') { 'Copy + sync' } else { 'Junction' } } | Select-Object -Unique) -join ' + '
        $lbl = "Save: $m"
        if ($locs.Count -gt 1) { $lbl += " ($($locs.Count) folders)" }
        if (@($locs | Where-Object { (Opt $_ 'Source') -eq 'v3-rules' -and -not (Opt $_ 'Verified') }).Count -gt 0) { $lbl += " - confirm on first PLAY" }
        return $lbl
    }
    if ((Opt $e 'InGame')) { return "Save: inside game folder" }
    if ((Opt $e 'NoSaves')) { return "Save: not managed" }
    return "Save: detected on first PLAY"
}

# ---- display-only helpers for the interface (colours, chip text). They do not read or change any save data.
# THE ONE LIST of every badge and indicator. Tiles, details-bar chips, tooltips and the KEY screen are all built from it.
#   Where: tile (corner badge) | outline | mode / save / art (details-bar chips) | footer
$script:BadgeDefs = @(
    @{ Id = 'warn';     Where = 'tile'; Slot = 'warn'; Symbol = '!';     Fg = '#FFC24D'; Name = 'Needs attention';      Meaning = 'The game needs its EXE chosen, or its save location confirmed on the next launch. Hover it to see which.' }
    @{ Id = 'fav';      Where = 'tile'; Slot = 'fav';  Symbol = [string][char]0x2605; Fg = '#FFD76A'; Name = 'Favourite'; Meaning = 'You marked this game as a favourite.' }
    @{ Id = 'junction'; Where = 'tile'; Slot = 'save'; Symbol = 'J';     Fg = '#9FD6FF'; Name = 'Junction';             Meaning = 'Saves are linked straight to the drive. Also shown when a game uses a junction for some folders and copy + sync for others.' }
    @{ Id = 'copy';     Where = 'tile'; Slot = 'save'; Symbol = 'C';     Fg = '#9FD6FF'; Name = 'Copy and sync';        Meaning = 'Saves are copied from the drive before play and synced back when you quit.' }
    @{ Id = 'ingame';   Where = 'tile'; Slot = 'save'; Symbol = 'G';     Fg = '#9FD6FF'; Name = 'Saves in game folder'; Meaning = 'Saves already live inside the game folder, so they travel with the game.' }
    @{ Id = 'art';      Where = 'tile'; Slot = 'art';  Symbol = 'ART ?'; Fg = '#FFD27A'; Name = 'No artwork picked';    Meaning = 'SteamGridDB had no confident match, or no suitable picture. Use ART in the game options.' }

    @{ Id = 'selected'; Where = 'outline'; Color = '#FFE680'; Thick = 5; Dim = 1.0; Name = 'Yellow outline'; Meaning = 'The selected game.' }
    @{ Id = 'hover';    Where = 'outline'; Color = '#8FC4FF'; Thick = 3; Dim = 1.0; Name = 'Blue outline';   Meaning = 'The mouse pointer is over this tile.' }
    @{ Id = 'hidden';   Where = 'outline'; Color = '#00000000'; Thick = 0; Dim = 0.5; Name = 'Faded tile';   Meaning = 'A hidden game, listed because SHOW HIDDEN GAMES is on.' }

    @{ Id = 'configured';   Where = 'mode'; Match = '^Configured$';      Text = 'CONFIGURED';    Bg = '#1E2A45'; Fg = '#C3D1EA'; Name = 'Configured';     Meaning = 'The EXE for this game has been chosen and saved.' }
    @{ Id = 'autoexe';      Where = 'mode'; Match = '^Auto-detected$';   Text = 'AUTO-DETECTED'; Bg = '#1E2A45'; Fg = '#C3D1EA'; Name = 'Auto-detected';  Meaning = 'Only one program was found, so it is used.' }
    @{ Id = 'scanning';     Where = 'mode'; Match = '^Scanning';         Text = 'SCANNING...';   Bg = '#1E2A45'; Fg = '#C3D1EA'; Name = 'Scanning';       Meaning = 'The game folder is still being searched for programs.' }
    @{ Id = 'needssetup';   Where = 'mode'; Match = '^Needs setup$';     Text = 'NEEDS SETUP';   Bg = '#5A430F'; Fg = '#FFD27A'; Name = 'Needs setup';    Meaning = 'No usable EXE yet. Open the game options and choose CHOOSE EXE.' }
    @{ Id = 'chooseexe';    Where = 'mode'; Match = 'launch options';    Text = '2 LAUNCH OPTIONS - CHOOSE EXE'; Bg = '#5A430F'; Fg = '#FFD27A'; Name = 'Choose EXE'; Meaning = 'Several programs were found (the number varies). Pick one with CHOOSE EXE.' }
    @{ Id = 'noexe';        Where = 'mode'; Match = '^No EXE';           Text = 'NO EXE FOUND';  Bg = '#5A430F'; Fg = '#FFD27A'; Name = 'No EXE found';   Meaning = 'No program was found in the game folder. Use CHOOSE EXE.' }

    @{ Id = 'save-detect';   Where = 'save'; Text = 'AUTO-DETECT ON PLAY';  Bg = '#14444A'; Fg = '#8EEAF2'; Name = 'Auto-detect on play'; Meaning = "Press A to launch: the hub finds this game's saves and settings and sets them up once." }
    @{ Id = 'save-junction'; Where = 'save'; Text = 'JUNCTION';             Bg = '#12406E'; Fg = '#9AD7FF'; Name = 'Junction';            Meaning = 'Saves and settings are linked straight to the SSD, so every PC sees the same progress.' }
    @{ Id = 'save-copy';     Where = 'save'; Text = 'COPY + SYNC';          Bg = '#3A2A6B'; Fg = '#D3C4FF'; Name = 'Copy and sync';       Meaning = 'Saves are copied from the SSD before play and synced back when you quit.' }
    @{ Id = 'save-mixed';    Where = 'save'; Text = 'JUNCTION + COPY';      Bg = '#3A2A6B'; Fg = '#D3C4FF'; Name = 'Both methods';        Meaning = 'Some folders are linked to the SSD, others are copied before play and synced back afterwards.' }
    @{ Id = 'save-ingame';   Where = 'save'; Text = 'SAVES IN GAME FOLDER'; Bg = '#12432C'; Fg = '#8DEFB3'; Name = 'Saves in game folder'; Meaning = 'Saves already live inside the game folder on the SSD, so they travel with the game.' }
    @{ Id = 'save-none';     Where = 'save'; Text = 'NOT MANAGED';          Bg = '#38405A'; Fg = '#D0D8EA'; Name = 'Not managed';         Meaning = 'No save redirection for this game. Its portable folder is not touched. Use SAVE SETUP when you are ready.' }
    @{ Id = 'save-folders';  Where = 'save'; Text = 'x2';                   Bg = '#12406E'; Fg = '#9AD7FF'; Name = 'Number of folders';   Meaning = 'Added after the method when more than one folder is managed (x2, x3...).' }
    @{ Id = 'save-confirm';  Where = 'save'; Text = 'CONFIRM ON PLAY';      Bg = '#5A430F'; Fg = '#FFD27A'; Name = 'Confirm on play';     Meaning = 'Launch once (A) to confirm where this game keeps its saves on this PC.' }

    @{ Id = 'art-nomatch'; Where = 'art'; Match = '^(nomatch|ambiguous)$'; Text = 'ART NOT MATCHED'; Bg = '#4A3A12'; Fg = '#FFD27A'; Name = 'Art not matched'; Meaning = 'SteamGridDB could not pick the game with confidence. Choose it yourself with ART.' }
    @{ Id = 'art-none';    Where = 'art'; Match = '^noart$';               Text = 'NO ART FOUND';    Bg = '#4A3A12'; Fg = '#FFD27A'; Name = 'No art found';    Meaning = 'The game was matched, but there is no suitable picture for it.' }

    @{ Id = 'safe'; Where = 'footer'; Match = '^SAFE TO UNPLUG';  Text = 'SAFE TO UNPLUG'; Bg = '#00000000'; Fg = '#7FE3A8'; Name = 'Safe to unplug'; Meaning = 'Nothing is running or being copied.' }
    @{ Id = 'busy'; Where = 'footer'; Match = '^DO NOT UNPLUG';   Text = 'DO NOT UNPLUG';  Bg = '#00000000'; Fg = '#FFCB6B'; Name = 'Do not unplug';  Meaning = 'A game is running or saves are being copied. The words after it say which.' }
)
function Get-Badge([string]$id) { foreach ($d in $script:BadgeDefs) { if ($d.Id -eq $id) { return $d } }; throw "unknown badge '$id'" }
# the corner badge XAML: the tile template and the KEY screen both use this, so they look identical
$script:BadgeSlots = [ordered]@{
    warn = @{ H = 'Left';  V = 'Top';    Size = 15; Weight = 'Black';  Pill = $false; Text = '{Binding WarnMark}';  Fg = '#FFC24D'; Vis = 'WarnVis';      Tip = 'WarnTip' }
    fav  = @{ H = 'Right'; V = 'Top';    Size = 14; Weight = 'Normal'; Pill = $false; Text = '{Binding StarText}';  Fg = '#FFD76A'; Vis = 'StarVis';      Tip = 'StarTip' }
    save = @{ H = 'Left';  V = 'Bottom'; Size = 12; Weight = 'Bold';   Pill = $false; Text = '{Binding SaveBadge}'; Fg = '#9FD6FF'; Vis = 'SaveBadgeVis'; Tip = 'SaveTip' }
    art  = @{ H = 'Right'; V = 'Bottom'; Size = 11; Weight = 'Bold';   Pill = $true;  Text = '{Binding ArtMark}';   Fg = '#FFD27A'; Vis = 'ArtVis';       Tip = 'ArtTip' }
}
function Get-BadgeXaml([string]$slot, [string]$text, [string]$extra) {
    $s = $script:BadgeSlots[$slot]
    $shape = $(if ($s.Pill) { 'Padding="8,2"' } else { 'Width="22" Height="22"' })
    $mid = $(if ($s.Pill) { '' } else { ' HorizontalAlignment="Center" VerticalAlignment="Center"' })
    return "<Border Background=`"#C0000000`" CornerRadius=`"11`" $shape HorizontalAlignment=`"$($s.H)`" VerticalAlignment=`"$($s.V)`" Margin=`"8`" $extra><TextBlock Text=`"$text`" FontSize=`"$($s.Size)`" FontWeight=`"$($s.Weight)`" Foreground=`"$($s.Fg)`"$mid/></Border>"
}
function Get-TileBadgeXaml { return (@($script:BadgeSlots.Keys | ForEach-Object { $s = $script:BadgeSlots[$_]; Get-BadgeXaml $_ $s.Text "Visibility=`"{Binding $($s.Vis)}`" ToolTip=`"{Binding $($s.Tip)}`"" }) -join "`n") }
function Get-BadgeTip([string]$id) { $d = Get-Badge $id; return "$($d.Name): $(($d.Meaning) -replace '\(A\)', "($(Glyph 'A'))")" }

function Get-SaveChip([string]$label) {
    $kind = 'detect'; $id = 'save-detect'
    if ($label -match 'inside game folder') { $kind = 'ingame'; $id = 'save-ingame' }
    elseif ($label -match 'not managed') { $kind = 'none'; $id = 'save-none' }
    elseif ($label -notmatch 'detected on first PLAY') {
        $hasCopy = ($label -match 'Copy'); $hasJ = ($label -match 'Junction')
        if ($hasCopy -and $hasJ) { $kind = 'copy'; $id = 'save-mixed' }
        elseif ($hasCopy) { $kind = 'copy'; $id = 'save-copy' }
        elseif ($hasJ) { $kind = 'junction'; $id = 'save-junction' }
    }
    $d = Get-Badge $id
    $r = [pscustomobject]@{ Kind = $kind; Id = $id; Text = $d.Text; Bg = $d.Bg; Fg = $d.Fg; Desc = $d.Meaning }
    if ($kind -in 'junction', 'copy') {
        if ($label -match '\((\d+) folders\)') { $r.Text += "  x$($Matches[1])" }
        if ($label -match 'confirm on first PLAY') { $c = Get-Badge 'save-confirm'; $r.Kind = 'confirm'; $r.Text += "  -  $($c.Text)"; $r.Bg = $c.Bg; $r.Fg = $c.Fg; $r.Desc = $c.Meaning }
    }
    return $r
}
function Get-ModeChip([string]$mode) {
    $d = $script:BadgeDefs | Where-Object { $_.Where -eq 'mode' -and $mode -match $_.Match } | Select-Object -First 1
    if (-not $d) { return [pscustomobject]@{ Id = $null; Text = $mode.ToUpper(); Bg = '#1E2A45'; Fg = '#C3D1EA' } }
    return [pscustomobject]@{ Id = $d.Id; Text = $mode.ToUpper(); Bg = $d.Bg; Fg = $d.Fg }
}
function Test-ExeCandidate([string]$full) {
    $skip = '(?i)(unins|uninstall|setup|install|redist|crash|report|vc_redist|dxsetup|eossdk|benchmark|dedicatedserver|server|launcherpatch)'
    return ([IO.Path]::GetFileName($full) -notmatch $skip -and $full -notmatch '(?i)\\(redist|redistributables|_commonredist|support|directx|vcredist)\\')
}
# ---- incremental exe scan (interface mode): a little per timer tick, so a huge game folder never freezes the window.
#      Headless (tests) keeps the old synchronous scan. Junction/reparse folders are not followed (no loops).
$script:ExeCache = @{}
$script:ScanQueue = New-Object System.Collections.Generic.Queue[string]
$script:ScanCur = $null
$script:LibDirty = $false
$script:LibLastBuild = [datetime]::MinValue
function New-ExeScan([string]$folder) {
    $st = New-Object System.Collections.Generic.Stack[string]; $st.Push($folder)
    return @{ Folder = $folder; Stack = $st; Found = (New-Object System.Collections.ArrayList); Done = $false }
}
function Step-ExeScan($sc, [int]$budgetMs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $budgetMs -and $sc.Stack.Count -gt 0) {
        $d = $sc.Stack.Pop()
        try { foreach ($f in [IO.Directory]::EnumerateFiles($d, '*.exe')) { if (Test-ExeCandidate $f) { [void]$sc.Found.Add((New-Object IO.FileInfo($f))) } } } catch {}
        try {
            foreach ($sub in [IO.Directory]::EnumerateDirectories($d)) {
                try { if (([IO.File]::GetAttributes($sub) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue } } catch { continue }
                $sc.Stack.Push($sub)
            }
        } catch {}
    }
    if ($sc.Stack.Count -eq 0) { $sc.Done = $true }
    return $sc.Done
}
function Get-ExeCandidatesCached([string]$folder) {
    if ($script:ExeCache.ContainsKey($folder)) { return $script:ExeCache[$folder] }
    if ($script:Window) {
        if (-not $script:ScanQueue.Contains($folder) -and -not ($script:ScanCur -and $script:ScanCur.Folder -eq $folder)) { $script:ScanQueue.Enqueue($folder) }
        return $null
    }
    $c = @(Get-ExeCandidates $folder); $script:ExeCache[$folder] = $c
    return $c
}
function Step-LibScan {
    if (-not $script:ScanCur) { if ($script:ScanQueue.Count -eq 0) { return $false }; $script:ScanCur = New-ExeScan ($script:ScanQueue.Dequeue()) }
    if (Step-ExeScan $script:ScanCur 8) { $script:ExeCache[$script:ScanCur.Folder] = @($script:ScanCur.Found); $script:ScanCur = $null; $script:LibDirty = $true }
    return $true
}

# ---- library items
$script:PhColors = @('#2B4C7E', '#5B3A8C', '#2F6F5E', '#8A4B2F', '#7A2F4B', '#3B5F8A', '#6B5B2F', '#35607A')
# placeholder colour: the hue comes from the name, so every game keeps its own steady colour (muted and dark enough for white text)
function Get-PlaceholderColor([int]$seed) {
    $hue = ($seed * 37) % 360; $s = 0.46; $v = 0.52
    $c = $v * $s; $hp = $hue / 60.0; $x = $c * (1 - [Math]::Abs(($hp % 2) - 1)); $m = $v - $c
    switch ([int][Math]::Floor($hp)) { 0 { $r = $c; $g = $x; $b = 0 } 1 { $r = $x; $g = $c; $b = 0 } 2 { $r = 0; $g = $c; $b = $x } 3 { $r = 0; $g = $x; $b = $c } 4 { $r = $x; $g = 0; $b = $c } default { $r = $c; $g = 0; $b = $x } }
    return ('#FF{0:X2}{1:X2}{2:X2}' -f [int](($r + $m) * 255), [int](($g + $m) * 255), [int](($b + $m) * 255))
}
function Get-Initial([string]$n) {
    foreach ($ch in $n.ToCharArray()) { if ([char]::IsLetter($ch)) { return ([string]$ch).ToUpper() }; if ([char]::IsDigit($ch)) { return '#' } }
    return '#'
}
function ConvertTo-UtcStamp($s) {
    if (-not $s) { return $null }
    try { return [datetime]::Parse([string]$s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch { return $null }
}
function New-GameItem([string]$name, [string]$folder, $exe, [string]$status, $cands, $mc, $sc) {
    $e = Get-GameCfg $name $false
    $fav = $false; $hid = $false; $ps = 0; $lp = $null; $cover = $null; $hero = $null; $logo = $null; $iart = $null; $ast = ''
    $td = Get-TileDims
    if ($e) {
        $fav = [bool](Opt $e 'Fav'); $hid = [bool](Opt $e 'Hidden')
        try { $ps = [int](Opt $e 'PlaySeconds') } catch { $ps = 0 }
        $lp = ConvertTo-UtcStamp (Opt $e 'LastPlayed')
        $cv = Opt $e 'Cover'; if ($cv) { $cover = Ssd-Abs ([string]$cv) }
        $cv = Opt $e 'Hero'; if ($cv) { $hero = Ssd-Abs ([string]$cv) }
        $cv = Opt $e 'Logo'; if ($cv) { $logo = Ssd-Abs ([string]$cv) }
        $cv = Opt $e 'IconArt'; if ($cv) { $iart = Ssd-Abs ([string]$cv) }
        $ast = [string](Opt $e 'ArtStatus')
    }
    $arttext = $(if ($cover) { '' } else { Get-ArtStatusText $ast })
    $h = 0; foreach ($ch in $name.ToCharArray()) { $h = ($h * 31 + [int]$ch) % 100003 }
    $warn = $false; $warnTip = ''
    if ($mc.Id -in 'needssetup', 'noexe', 'chooseexe') { $warn = $true; $warnTip = Get-BadgeTip $mc.Id }
    elseif ($sc.Text -match '(?i)CONFIRM') { $warn = $true; $warnTip = Get-BadgeTip 'save-confirm' }
    $sid = ''; $u = ([string]$sc.Text).ToUpper()
    if ($u -match 'JUNCTION') { $sid = 'junction' } elseif ($u -match 'COPY') { $sid = 'copy' } elseif ($u -match 'GAME FOLDER') { $sid = 'ingame' }
    $sbadge = $(if ($sid) { (Get-Badge $sid).Symbol } else { '' })
    return [pscustomobject]@{ Name = $name; Folder = $folder; Exe = $exe; Status = $status; Candidates = $cands
        ModeText = $mc.Text; ModeBg = $mc.Bg; ModeFg = $mc.Fg
        SaveText = $sc.Text; SaveBg = $sc.Bg; SaveFg = $sc.Fg; SaveDesc = $sc.Desc
        Fav = $fav; Hidden = $hid; PlaySeconds = $ps; LastPlayedUtc = $lp; Cover = $cover
        LastPlayedText = $(if ($lp) { $lp.ToLocalTime().ToString('yyyy-MM-dd HH:mm') } else { '' })
        StarVis = $(if ($fav) { 'Visible' } else { 'Collapsed' }); StarText = $(if ($fav) { (Get-Badge 'fav').Symbol } else { '' }); StarTip = (Get-BadgeTip 'fav'); WarnMark = (Get-Badge 'warn').Symbol; ArtMark = (Get-Badge 'art').Symbol; ArtTip = $(if ($arttext) { "$arttext. " + (Get-BadgeTip 'art') } else { '' }); HiddenText = $(if ($hid) { 'HIDDEN' } else { '' })
        Initial = (Get-Initial $name); PhBg = (Get-PlaceholderColor $h)
        HasArt = $(if ($cover -or $iart) { 'Visible' } else { 'Collapsed' }); NoArt = $(if ($cover -or $iart) { 'Collapsed' } else { 'Visible' }); TileOpacity = $(if ($hid) { (Get-Badge 'hidden').Dim } else { 1.0 })
        WarnVis = $(if ($warn) { 'Visible' } else { 'Collapsed' }); WarnTip = $warnTip
        SaveBadge = $sbadge; SaveBadgeVis = $(if ($sbadge) { 'Visible' } else { 'Collapsed' }); SaveTip = $(if ($sid) { (Get-BadgeTip $sid) + "  [$($sc.Text)]" } else { '' })
        HeroPath = $hero; LogoPath = $logo; IconArt = $iart; ArtText = $arttext; ArtVis = $(if ($arttext) { 'Visible' } else { 'Collapsed' }); TileW = $td.W; ArtH = $td.ArtH
        IconSrc = $null; IsHeader = $false; Section = 'All' }
}
function New-HeaderItem([string]$text) {
    $mc = [pscustomobject]@{ Text = ''; Bg = '#00000000'; Fg = '#FFFFFF'; Desc = '' }
    $it = New-GameItem $text '' $null '' @() $mc $mc
    $it.IsHeader = $true; $it.Section = 'Header'; $it.PhBg = '#00000000'; $it.Initial = ''
    return $it
}

function Get-GameLibrary {
    $items = @()
    if (-not [IO.Directory]::Exists($script:GamesRoot)) { return $items }
    foreach ($dir in (Get-ChildItem -LiteralPath $script:GamesRoot -Directory | Sort-Object Name)) {
        if ($dir.Name -match '^(?i)Modrinth App$') { continue }
        $e = Get-GameCfg $dir.Name $false
        $exe = $null; $mode = "Needs setup"; $cands = @()
        if ($e -and (Opt $e 'Exe')) { $exe = Resolve-Stored ([string]$e.Exe); if ($exe) { $mode = "Configured" } }
        if (-not $exe) {
            $cl = Get-ExeCandidatesCached $dir.FullName
            if ($null -eq $cl) { $mode = 'Scanning...' }
            else {
                $cands = @($cl)
                if ($cands.Count -eq 1) { $exe = $cands[0].FullName; $mode = "Auto-detected" }
                elseif ($cands.Count -gt 1) { $mode = "$($cands.Count) launch options - CHOOSE EXE" }
                else { $mode = "No EXE found" }
            }
        }
        $saveLbl = Get-SaveLabel $dir.Name; $sc = Get-SaveChip $saveLbl; $mc = Get-ModeChip $mode
        $items += (New-GameItem $dir.Name $dir.FullName $exe "$mode   |   $saveLbl" $cands $mc $sc)
    }
    return $items
}

# ---- list model: filter, sort, hide, "recently played" section
$script:AllGames = @()
$script:DispReal = @()
$script:ListFilter = ''
$script:ShowHidden = $false
$script:SortNames = @{ AZ = 'A-Z'; Recent = 'RECENTLY PLAYED'; Fav = 'FAVOURITES FIRST' }
$script:ShowRecentSection = $false      # the grid shows one flat list; use SORT > RECENTLY PLAYED
function Get-DisplayList {
    $nf = Norm-Name $script:ListFilter
    $vis = @($script:AllGames | Where-Object { ($script:ShowHidden -or -not $_.Hidden) -and (-not $nf -or ((Norm-Name $_.Name) -like "*$nf*")) })
    $mode = [string](Get-Setting 'Sort' 'AZ')
    switch ($mode) {
        'Recent' { $sorted = @($vis | Sort-Object @{ Expression = { if ($_.LastPlayedUtc) { $_.LastPlayedUtc.Ticks } else { 0 } }; Descending = $true }, Name) }
        'Fav' { $sorted = @($vis | Sort-Object @{ Expression = { if ($_.Fav) { 0 } else { 1 } } }, Name) }
        default { $sorted = @($vis | Sort-Object Name) }
    }
    $out = New-Object System.Collections.ArrayList
    if ($script:ShowRecentSection -and -not $nf -and $mode -ne 'Recent') {
        $rec = @($vis | Where-Object { $_.LastPlayedUtc } | Sort-Object @{ Expression = { $_.LastPlayedUtc.Ticks }; Descending = $true } | Select-Object -First 3)
        if ($rec.Count -gt 0) {
            [void]$out.Add((New-HeaderItem 'RECENTLY PLAYED'))
            foreach ($r in $rec) { $cp = $r.PSObject.Copy(); $cp.Section = 'Recent'; [void]$out.Add($cp) }
            [void]$out.Add((New-HeaderItem 'ALL GAMES'))
        }
    }
    foreach ($s in $sorted) { [void]$out.Add($s) }
    return $out.ToArray()
}
function Update-ListLabel {
    if (-not $script:ListLabel) { return }
    $t = "MY GAMES   -   SORT: $($script:SortNames[[string](Get-Setting 'Sort' 'AZ')])"
    $sel = $script:GameList.SelectedItem
    if ($sel -and -not $sel.IsHeader) { $t += "   -   $($sel.Initial)" }
    if ($script:ListFilter) { $t += "   -   FILTER: '$($script:ListFilter)'  ($(@($script:DispReal).Count))" }
    if ($script:ShowHidden) { $t += '   -   SHOWING HIDDEN' }
    $script:ListLabel.Text = $t
    Update-HintState
}
function Rebuild-GameList([string]$keepName) {
    if (-not $script:GameList) { return }
    $oldIdx = $script:GameList.SelectedIndex
    $script:Games = @(Get-DisplayList)
    $script:DispReal = @($script:Games | Where-Object { -not $_.IsHeader -and $_.Section -ne 'Recent' })
    $script:GameList.ItemsSource = $script:Games
    $hid = @($script:AllGames | Where-Object { $_.Hidden }).Count
    $script:CountLabel.Text = "$(@($script:DispReal).Count) GAMES" + $(if ($hid -gt 0 -and -not $script:ShowHidden) { "  ($hid hidden)" } else { '' })
    $pick = -1
    if ($keepName) { for ($i = 0; $i -lt $script:Games.Count; $i++) { $g = $script:Games[$i]; if (-not $g.IsHeader -and $g.Section -ne 'Recent' -and $g.Name -eq $keepName) { $pick = $i; break } } }
    if ($pick -lt 0 -and $script:Games.Count -gt 0) {
        $from = [Math]::Max(0, [Math]::Min($script:Games.Count - 1, $(if ($oldIdx -ge 0) { $oldIdx } else { $script:SelectedIndex })))
        for ($i = $from; $i -lt $script:Games.Count; $i++) { if (-not $script:Games[$i].IsHeader) { $pick = $i; break } }
        if ($pick -lt 0) { for ($i = $from; $i -ge 0; $i--) { if (-not $script:Games[$i].IsHeader) { $pick = $i; break } } }
    }
    if ($pick -ge 0) { $script:GameList.SelectedIndex = $pick; Update-Details }
    else {
        $script:BarTitle.Text = $(if ($script:ListFilter) { 'No game matches' } else { 'No games found' })
        $script:BarPos.Text = ''
        $script:BarSave.Text = $(if ($script:ListFilter) { "Nothing matches '$($script:ListFilter)'. Press $(Glyph 'B') to clear the search." } else { 'Expected to find a Games folder beside Portable System.' })
        $script:BarLast.Text = ''; $script:BarChipMode.Text = ''; $script:BarChipSave.Text = ''
    }
    Update-ListLabel
}
function Refresh-Library {
    if (-not $script:GameList) { $script:Games = @(Get-GameLibrary); return }
    $keep = $null; $sel = $script:GameList.SelectedItem
    if ($sel -and -not $sel.IsHeader) { $keep = $sel.Name }
    if ($script:GameList.SelectedIndex -ge 0) { $script:SelectedIndex = $script:GameList.SelectedIndex }
    $script:AllGames = @(Get-GameLibrary)
    Apply-Images
    Queue-Images
    $script:LibDirty = $false; $script:LibLastBuild = Get-Date
    Rebuild-GameList $keep
}

# ---- list navigation (headers are skipped), letter jump, type-ahead, search
function Move-ListSelection([int]$d) {
    $lb = $script:GameList; $i = $lb.SelectedIndex + $d
    while ($i -ge 0 -and $i -lt $script:Games.Count -and $script:Games[$i].IsHeader) { $i += $d }
    if ($i -ge 0 -and $i -lt $script:Games.Count) { $lb.SelectedIndex = $i }
}
function Find-ListScroll {
    if ($script:GameScroll) { return $script:GameScroll }
    $q = New-Object System.Collections.Queue; $q.Enqueue($script:GameList)
    while ($q.Count -gt 0) {
        $o = $q.Dequeue(); if ($o -is [System.Windows.Controls.ScrollViewer]) { $script:GameScroll = $o; return $o }
        for ($k = 0; $k -lt [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($o); $k++) { $q.Enqueue([System.Windows.Media.VisualTreeHelper]::GetChild($o, $k)) }
    }
    return $null
}
function Ensure-TileVisible($g) {
    try {
        if (-not $g) { return }
        $lb = $script:GameList; $lb.ScrollIntoView($g)
        $sv = Find-ListScroll; $c = $lb.ItemContainerGenerator.ContainerFromItem($g)
        if (-not $sv -or -not $c -or $sv.ViewportHeight -le 0) { return }
        $c.UpdateLayout()
        $h = $c.ActualHeight; $top = $c.TranslatePoint((New-Object System.Windows.Point(0, ($h / 2))), $sv).Y - $h / 2 - $sv.Padding.Top; $vh = $sv.ViewportHeight
        $peek = [Math]::Min($h * 0.30, [Math]::Max(0.0, ($vh - $h) / 2.0))          # let the row above / below show where there is room
        $want = $null
        if ($top -lt $peek) { $want = $sv.VerticalOffset + $top - $peek } elseif ($top + $h -gt $vh - $peek) { $want = $sv.VerticalOffset + ($top + $h) - ($vh - $peek) }
        if ($null -ne $want) { $sv.ScrollToVerticalOffset([Math]::Max(0.0, $want)) }
    } catch {}
}
function Select-GameIndex([int]$i) {
    if ($i -ge 0 -and $i -lt $script:Games.Count -and -not $script:Games[$i].IsHeader) { $script:GameList.SelectedIndex = $i; try { $script:GameList.ScrollIntoView($script:Games[$i]) } catch {} }
}
# LT / RT: previous / next letter group (first game of the group). Works on whatever order the list is in.
function Jump-Letter([int]$dir) {
    $n = $script:Games.Count; if ($n -eq 0) { return }
    $i = $script:GameList.SelectedIndex; if ($i -lt 0) { return }
    $cur = $script:Games[$i]; if ($cur.IsHeader) { return }
    if ($dir -gt 0) {
        for ($j = $i + 1; $j -lt $n; $j++) { $g = $script:Games[$j]; if (-not $g.IsHeader -and $g.Initial -ne $cur.Initial) { Select-GameIndex $j; return } }
        return
    }
    $j = $i - 1
    while ($j -ge 0 -and ($script:Games[$j].IsHeader -or $script:Games[$j].Initial -eq $cur.Initial)) {
        if (-not $script:Games[$j].IsHeader -and $script:Games[$j].Initial -eq $cur.Initial) { $j-- ; continue }
        $j--
    }
    $firstOfCur = $i
    for ($k = $i - 1; $k -ge 0; $k--) { $g = $script:Games[$k]; if ($g.IsHeader) { break }; if ($g.Initial -eq $cur.Initial) { $firstOfCur = $k } else { break } }
    if ($firstOfCur -lt $i) { Select-GameIndex $firstOfCur; return }
    if ($j -ge 0) {
        $L = $script:Games[$j].Initial; $first = $j
        for ($k = $j - 1; $k -ge 0; $k--) { $g = $script:Games[$k]; if ($g.IsHeader) { break }; if ($g.Initial -eq $L) { $first = $k } else { break } }
        Select-GameIndex $first
    }
}
$script:TypeBuf = ''; $script:TypeAt = [datetime]::MinValue
function Type-Ahead([string]$text) {
    if (-not $text -or $script:Games.Count -eq 0) { return }
    $now = Get-Date
    if (($now - $script:TypeAt).TotalMilliseconds -gt 1200) { $script:TypeBuf = '' }
    $script:TypeAt = $now; $script:TypeBuf += $text
    $b = $script:TypeBuf
    for ($i = 0; $i -lt $script:Games.Count; $i++) { $g = $script:Games[$i]; if (-not $g.IsHeader -and $g.Section -ne 'Recent' -and $g.Name.StartsWith($b, [StringComparison]::OrdinalIgnoreCase)) { Select-GameIndex $i; Set-Footer "Jump: $b"; return } }
    for ($i = 0; $i -lt $script:Games.Count; $i++) { $g = $script:Games[$i]; if (-not $g.IsHeader -and $g.Section -ne 'Recent' -and $g.Name.IndexOf($b, [StringComparison]::OrdinalIgnoreCase) -ge 0) { Select-GameIndex $i; Set-Footer "Jump: $b"; return } }
    Set-Footer "No game starts with '$b'."
}
function Start-Search {
    if ($script:Busy -and $false) { return }
    $r = Show-PadKeyboard 'Search games' $script:ListFilter "Type part of a game's name. Empty + OK clears the search." $true $true
    if ($null -eq $r) { return }
    Set-ListFilter ([string]$r)
}
function Set-ListFilter([string]$f) {
    $sel = $script:GameList.SelectedItem; $keep = $(if ($sel -and -not $sel.IsHeader) { $sel.Name } else { $null })
    $script:ListFilter = $f.Trim()
    Rebuild-GameList $keep
    Set-Footer $(if ($script:ListFilter) { "Search: '$($script:ListFilter)' - $(@($script:DispReal).Count) match(es). $(Glyph 'B') clears it." } else { 'Search cleared.' })
}

# ---- favourites, sorting, hiding
function Toggle-Favourite {
    $g = $script:GameList.SelectedItem; if (-not $g -or $g.IsHeader) { return }
    $new = -not [bool](Get-GameField $g.Name 'Fav' $false)
    [void](Set-GameField $g.Name 'Fav' $new)
    Refresh-Library
    Set-Footer $(if ($new) { "$($g.Name) added to favourites." } else { "$($g.Name) removed from favourites." })
}
function Cycle-Sort {
    $modes = @('AZ', 'Recent', 'Fav'); $cur = [string](Get-Setting 'Sort' 'AZ')
    $next = $modes[(([array]::IndexOf($modes, $cur)) + 1) % 3]
    Set-Setting 'Sort' $next
    $sel = $script:GameList.SelectedItem; $keep = $(if ($sel -and -not $sel.IsHeader) { $sel.Name } else { $null })
    Rebuild-GameList $keep
    Set-Footer "Sorted by $($script:SortNames[$next])."
}
function Toggle-Hidden([string]$name) {
    $new = -not [bool](Get-GameField $name 'Hidden' $false)
    [void](Set-GameField $name 'Hidden' $new)
    Refresh-Library
    Set-Footer $(if ($new) { "$name hidden. Open the menu and choose SHOW HIDDEN GAMES to see it again." } else { "$name is visible again." })
}
function Toggle-ShowHidden {
    $script:ShowHidden = -not $script:ShowHidden
    $sel = $script:GameList.SelectedItem; $keep = $(if ($sel -and -not $sel.IsHeader) { $sel.Name } else { $null })
    Rebuild-GameList $keep
    Set-Footer $(if ($script:ShowHidden) { 'Showing hidden games.' } else { 'Hidden games are hidden.' })
}

# ---- game icons and cover art. Icons come from the game's EXE (cached on the SSD); a custom cover can be picked in the in-app browser.
if (-not ('PGH.Shell' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace PGH {
  public static class Shell {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern uint PrivateExtractIcons(string file, int index, int cx, int cy, IntPtr[] phicon, uint[] piconid, uint nIcons, uint flags);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);
  }
}
"@
}
$script:ImgCache = @{}
$script:ImgQueue = New-Object System.Collections.Generic.Queue[string]
$script:ImgDirty = $false
$script:ImgLastApply = [datetime]::MinValue
function Get-CacheDir([string]$sub) { $d = Join-Path $script:HubDir $sub; return $d }
function Save-ExeIcon([string]$exe, [string]$png) {
    $h = New-Object 'IntPtr[]' 1; $id = New-Object 'uint32[]' 1
    $n = [PGH.Shell]::PrivateExtractIcons($exe, 0, 256, 256, $h, $id, 1, 0)
    if ($n -lt 1 -or $h[0] -eq [IntPtr]::Zero) { return $false }
    try {
        $bs = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($h[0], [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bs))
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $png))
        $fs = [IO.File]::Create($png); try { $enc.Save($fs) } finally { $fs.Close() }
        return $true
    } catch { return $false } finally { [void][PGH.Shell]::DestroyIcon($h[0]) }
}
function Read-Bitmap([string]$file, [int]$width) {
    $fs = [IO.File]::OpenRead($file)
    try {
        $bi = New-Object System.Windows.Media.Imaging.BitmapImage
        $bi.BeginInit(); $bi.StreamSource = $fs; $bi.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        if ($width -gt 0) { $bi.DecodePixelWidth = $width }
        $bi.EndInit(); $bi.Freeze(); return $bi
    } finally { $fs.Close() }
}
function Get-ImageFile($g) {
    if ($g.Cover -and (Test-Path -LiteralPath $g.Cover)) { return $g.Cover }
    if ($g.IconArt -and (Test-Path -LiteralPath $g.IconArt)) { return $g.IconArt }
    if ($g.Exe -and (Test-Path -LiteralPath $g.Exe)) {
        $png = Join-Path (Get-CacheDir 'Cache\icons') ((Safe-Name $g.Name) + '.png')
        $fresh = $false
        try { $fresh = ([IO.File]::Exists($png) -and [IO.File]::GetLastWriteTimeUtc($png) -ge [IO.File]::GetLastWriteTimeUtc($g.Exe)) } catch {}
        if (-not $fresh) { [void](Save-ExeIcon $g.Exe $png) }
        if ([IO.File]::Exists($png)) { return $png }
    }
    return $null
}
function Get-ImgStamp($g) {
    $f = $(if ($g.Cover) { $g.Cover } elseif ($g.IconArt) { $g.IconArt } else { $g.Exe })
    $t = 0; try { if ($f -and [IO.File]::Exists($f)) { $t = [IO.File]::GetLastWriteTimeUtc($f).Ticks } } catch {}
    return "$f|$t"
}
function Queue-Images {
    foreach ($g in $script:AllGames) {
        $stamp = Get-ImgStamp $g
        if (-not $script:ImgCache.ContainsKey($g.Name) -or $script:ImgCache[$g.Name].Stamp -ne $stamp) {
            if (-not $script:ImgQueue.Contains($g.Name)) { $script:ImgQueue.Enqueue($g.Name) }
        }
    }
}
function Apply-Images {
    foreach ($g in $script:AllGames) { if ($script:ImgCache.ContainsKey($g.Name)) { $g.IconSrc = $script:ImgCache[$g.Name].Src } }
}
function Step-ImgLoad {
    if ($script:ImgQueue.Count -eq 0) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($script:ImgQueue.Count -gt 0 -and $sw.ElapsedMilliseconds -lt 12) {
        $name = $script:ImgQueue.Dequeue()
        $g = $script:AllGames | Where-Object { $_.Name -eq $name } | Select-Object -First 1
        if (-not $g) { continue }
        $src = $null
        # .psobject.BaseObject: a PowerShell-wrapped BitmapImage does not bind to Image.Source (WPF reports UpdateTargetError), the raw object does
        try { $f = Get-ImageFile $g; if ($f) { $src = (Read-Bitmap $f 400).psobject.BaseObject } } catch {}
        $script:ImgCache[$name] = @{ Stamp = (Get-ImgStamp $g); Src = $src }
        $script:ImgDirty = $true
    }
    return $true
}
function Flush-Images {
    if (-not $script:ImgDirty) { return }
    if ($script:ImgQueue.Count -gt 0 -and ((Get-Date) - $script:ImgLastApply).TotalMilliseconds -lt 400) { return }
    $script:ImgDirty = $false; $script:ImgLastApply = Get-Date
    Apply-Images
    foreach ($it in @($script:Games)) { if (-not $it.IsHeader -and $script:ImgCache.ContainsKey($it.Name)) { $it.IconSrc = $script:ImgCache[$it.Name].Src } }
    try { $script:GameList.Items.Refresh() } catch {}
    Update-Details
}
function Import-Cover([string]$name, [string]$srcFile) {
    $bi = Read-Bitmap $srcFile 0
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $tb = $bi
    if ($bi.PixelWidth -gt 640) { $tb = New-Object System.Windows.Media.Imaging.TransformedBitmap($bi, (New-Object System.Windows.Media.ScaleTransform((640.0 / $bi.PixelWidth), (640.0 / $bi.PixelWidth)))) }
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($tb))
    $dir = Get-CacheDir 'Covers'
    [void][IO.Directory]::CreateDirectory($dir)
    $dst = Join-Path $dir ((Safe-Name $name) + '.png')
    $fs = [IO.File]::Create($dst); try { $enc.Save($fs) } finally { $fs.Close() }
    [void](Set-GameField $name 'Cover' (Ssd-Rel $dst))
    return $dst
}
function Choose-Cover {
    $g = $script:GameList.SelectedItem; if (-not $g -or $g.IsHeader -or $script:Busy) { return }
    $p = Show-PadBrowser 'image' "Choose cover art for $($g.Name)" $null $null
    if ($p) {
        try { [void](Import-Cover $g.Name $p); Write-LN "Cover art set for $($g.Name)."; Refresh-Library; Set-Footer "Cover art set for $($g.Name)." }
        catch { Write-LN "ERROR: could not use that picture: $($_.Exception.Message)"; Show-PadInfo "That picture could not be used:`r`n$($_.Exception.Message)" 'Cover art' '#FF8585' }
    }
}
function Remove-Cover {
    $g = $script:GameList.SelectedItem; if (-not $g -or $g.IsHeader) { return }
    $e = Get-GameCfg $g.Name $false
    if ($e -and $e.Contains('Cover')) { $e.Remove('Cover'); [void](Save-Config); Write-LN "Cover art removed for $($g.Name) (the picture file stays in the Covers folder)." }
    Refresh-Library
}

# ---- play time. Measured from game start until the game and its child processes have exited; saved every few minutes while playing,
#      so a crash or forced close loses at most that interval and never leaves a half-written config (Save-Config writes atomically).
$script:PlayFlushSeconds = 300
function Add-PlayTime([string]$name, [double]$seconds) {
    if ($seconds -le 0) { return }
    $e = Get-GameCfg $name $true
    $cur = 0; try { $cur = [double](Opt $e 'PlaySeconds') } catch {}
    $e.PlaySeconds = [int][Math]::Round($cur + $seconds)
    [void](Save-Config)
}
function Mark-Played([string]$name, [datetime]$when) {
    $e = Get-GameCfg $name $true
    $e.LastPlayed = $when.ToUniversalTime().ToString('s') + 'Z'
    [void](Save-Config)
}
function Flush-PlayTime($s, [bool]$force) {
    if (-not $s.PlayStart -or -not $s.LastSeen) { return }
    $now = Get-Date
    if (-not $force -and $s.PlayFlushAt -and ($now - $s.PlayFlushAt).TotalSeconds -lt $script:PlayFlushSeconds) { return }
    $total = [Math]::Max(0, ($s.LastSeen - $s.PlayStart).TotalSeconds)
    $delta = $total - [double]$s.PlayCounted
    if ($delta -ge 1 -or ($force -and $delta -gt 0)) { try { Add-PlayTime $s.Name $delta; $s.PlayCounted = $total } catch { Write-SM "WARNING: play time could not be saved: $($_.Exception.Message)" } }
    $s.PlayFlushAt = $now
}

function Update-Details {
    if (-not $script:GameList) { return }
    $g = $script:GameList.SelectedItem
    if (-not $g -or $g.IsHeader) { return }
    $pos = 0; $i = 0; foreach ($x in @($script:DispReal)) { $i++; if ($x.Name -eq $g.Name) { $pos = $i; break } }
    $script:BarPos.Text = "$pos / $(@($script:DispReal).Count)"
    $script:BarTitle.Text = $g.Name
    $bc = New-Object System.Windows.Media.BrushConverter
    $script:BarChipMode.Text = $g.ModeText; $script:BarChipMode.Foreground = $bc.ConvertFromString($g.ModeFg); $script:BarChipModeBorder.Background = $bc.ConvertFromString($g.ModeBg)
    $script:BarChipSave.Text = $g.SaveText; $script:BarChipSave.Foreground = $bc.ConvertFromString($g.SaveFg); $script:BarChipSaveBorder.Background = $bc.ConvertFromString($g.SaveBg)
    Ensure-TileVisible $g
    try {
        $md = $script:BadgeDefs | Where-Object { $_.Where -eq 'mode' -and $g.ModeText -match $_.Match } | Select-Object -First 1
        $script:BarChipModeBorder.ToolTip = $(if ($md) { Get-BadgeTip $md.Id } else { $null })
        $script:BarChipSaveBorder.ToolTip = $g.SaveDesc
        $ad = $script:BadgeDefs | Where-Object { $_.Where -eq 'art' -and $_.Text -eq $g.ArtText } | Select-Object -First 1
        $script:BarChipArtBorder.ToolTip = $(if ($ad) { Get-BadgeTip $ad.Id } else { $null })
    } catch {}
    $pl = $(if ($g.LastPlayedUtc) { "Last played  $($g.LastPlayedText)" } else { 'Not played from the hub yet' })
    if ($g.PlaySeconds -gt 0) { $pl += "      Play time  $(Format-PlayTime $g.PlaySeconds)" }
    $script:BarLast.Text = $pl
    try {
        if ($g.ArtText) { $script:BarChipArt.Text = $g.ArtText; $script:BarChipArtBorder.Visibility = 'Visible' } else { $script:BarChipArtBorder.Visibility = 'Collapsed' }
        $script:DetailWant = $g; $script:DetailAt = Get-Date
    } catch {}
    $script:BarSave.Text = $(if ($g.Exe) { $g.SaveDesc } else { "$($g.ModeText) - open OPTIONS ($(Glyph 'Y')) and choose CHOOSE EXE. $($g.SaveDesc)" })
    if ($script:LastDetailName -ne $g.Name) {
        $script:LastDetailName = $g.Name
        try { $da = New-Object System.Windows.Media.Animation.DoubleAnimation(0.4, 1.0, (New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds(160)))); $script:BarInfo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $da) } catch {}
    }
}
$script:LastDetailName = $null


function Set-GameExe([string]$name, [string]$exe) {
    $e = Get-GameCfg $name $true
    $root = $script:SsdRoot + '\'
    $e.Exe = if ($exe.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $exe.Substring($root.Length) } else { $exe }
    [void](Save-Config)
}

# ============================================================ CHECK SAVES (read-only)
function Show-SaveStatusBase {
    $g = $script:GameList.SelectedItem
    if (-not $g) { return }
    if ($script:MainTabs) { $script:MainTabs.SelectedIndex = 1 }
    Write-Console "----------------------------------------"
    Write-SM "CHECK (read-only, nothing is changed): $($g.Name)"
    $e = Get-GameCfg $g.Name $false
    if ($e -and (Opt $e 'Note')) { Write-SM "Note: $($e.Note)" }
    if (-not $e -or ((@($e.Locations).Count -eq 0) -and -not (Opt $e 'InGame') -and -not (Opt $e 'NoSaves'))) {
        Write-SM "No save setup remembered yet. Pressing PLAY will detect it."
    }
    if ($e -and (Opt $e 'InGame')) { Write-SM "Saves inside the game folder: $(Ssd-Abs $e.InGame) ($(@(Files-In (Ssd-Abs $e.InGame)).Count) file(s))" }
    if ($e -and (Opt $e 'NoSaves')) { Write-SM "No save redirection for this game (skipped, or still needs inspection). Its portable folder is not touched." }
    foreach ($loc in @($e.Locations)) {
        if (-not $loc) { continue }
        $P = Portable-Abs $loc; $L = Expand-Save ([string]$loc.Local)
        Write-SM "[$($loc.Kind) | $($loc.Method) | source: $(Opt $loc 'Source') | confirmed: $([bool](Opt $loc 'Verified'))]"
        if (-not [IO.Directory]::Exists($P)) { Write-SM "  Portable folder NOT FOUND: $P" }
        else {
            $files = @(Files-In $P)
            Write-SM "  Portable folder: $P ($($files.Count) file(s))"
            foreach ($f in ($files | Select-Object -First 12)) { Write-SM ("     {0}  ({1:N0} KB, {2:yyyy-MM-dd HH:mm})" -f (Rel-Of $P $f.FullName), ($f.Length / 1KB), $f.LastWriteTime) }
            if ($files.Count -gt 12) { Write-SM "     ... and $($files.Count - 12) more" }
            $rs = Opt $loc 'RequireSub'; if ($rs) { Write-SM "  Required subfolder '$rs': $(if ([IO.Directory]::Exists((Join-Path $P $rs))) { 'present' } else { 'MISSING (launch will stop)' })" }
        }
        Write-SM "  Local path on this PC: $L"
        $st = Get-PathState $L
        if (-not $st.Exists) { Write-SM "  Local state: does not exist$(if ($loc.Method -eq 'Junction') { ' (a junction will be created on PLAY)' } else { ' (portable data will be restored on PLAY)' })." }
        elseif ($st.IsLink) {
            $tn = Norm-Target $st.Target
            if (Same-Path $tn $P) { Write-SM "  Local state: junction already points at the portable folder. OK." }
            elseif ($tn -and -not [IO.Directory]::Exists($tn)) { Write-SM "  Local state: STALE junction -> $tn (target missing). It will be re-pointed on PLAY." }
            else { Write-SM "  Local state: link to $tn, which is NOT the portable folder. PLAY will stop." }
        } elseif ($st.IsDir) {
            $lf = @(Files-In $L)
            Write-SM "  Local state: real folder with $($lf.Count) file(s)."
            if ($lf.Count -gt 0 -and [IO.Directory]::Exists($P)) { if (Dirs-Identical $L $P) { Write-SM "     identical to the portable data." } else { Write-SM "     DIFFERS from the portable data$(if ((Opt $loc 'Policy') -eq 'PortableWins') { ' (it will be backed up, then the portable save restored over it)' } else { ' (you will be asked before anything changes)' })." } }
        } else { Write-SM "  Local state: a FILE is in the way. PLAY will stop." }
        $dn = Get-DocsNote ([string]$loc.Local); if ($dn) { Write-SM "  $dn" }
    }
}

# ============================================================ UI helpers
function Select-LaunchExe {
    $g = $script:GameList.SelectedItem
    if (-not $g -or $script:Busy) { return }
    $path = Show-PadBrowser 'exe' "Choose the game executable for $($g.Name)" $g.Folder $null
    if ($path) {
        Set-GameExe $g.Name $path
        Refresh-Library
        Set-Footer "Launch executable saved for $($g.Name)."
    }
}
function Open-SelectedFolder {
    $g = $script:GameList.SelectedItem
    if ($g) { Start-Process explorer.exe -ArgumentList "`"$($g.Folder)`"" }
}

# ============================================================ RELEASE 1.1: grid navigation and the per-game options panel
function Get-GridCols {
    $lb = $script:GameList
    try {
        $first = $lb.ItemContainerGenerator.ContainerFromIndex(0)
        if ($first -and $first.ActualWidth -gt 0) {
            $y0 = $first.TranslatePoint((New-Object System.Windows.Point(($first.ActualWidth / 2), ($first.ActualHeight / 2))), $lb).Y; $cols = 1
            for ($i = 1; $i -lt $lb.Items.Count; $i++) {
                $c = $lb.ItemContainerGenerator.ContainerFromIndex($i); if (-not $c) { break }
                if ([Math]::Abs($c.TranslatePoint((New-Object System.Windows.Point(($c.ActualWidth / 2), ($c.ActualHeight / 2))), $lb).Y - $y0) -gt 2) { break }
                $cols++
            }
            return $cols
        }
    } catch {}
    return [Math]::Max(1, [int][Math]::Floor(([double]$lb.ActualWidth - 48) / ([double](Get-TileDims).W + 24)))
}
# Left/Right step one tile and wrap over row ends; Up/Down move one row (a short last row is reached with Down); nothing past the first/last row.
function Get-GridTarget([int]$i, [int]$n, [int]$cols, [string]$dir) {
    if ($n -le 0) { return -1 }
    switch ($dir) {
        'Left' { if ($i -gt 0) { return $i - 1 } }
        'Right' { if ($i -lt $n - 1) { return $i + 1 } }
        'Up' { if ($i - $cols -ge 0) { return $i - $cols } }
        'Down' {
            if ($i + $cols -lt $n) { return $i + $cols }
            if ([Math]::Floor($i / $cols) -lt [Math]::Floor(($n - 1) / $cols)) { return $n - 1 }
        }
    }
    return $i
}
function Move-Grid([string]$dir) {
    $n = $script:Games.Count; if ($n -eq 0) { return }
    $i = $script:GameList.SelectedIndex; if ($i -lt 0) { Select-GameIndex 0; return }
    $t = Get-GridTarget $i $n (Get-GridCols) $dir
    if ($t -ne $i -and $t -ge 0) { Select-GameIndex $t }
}
function Show-GameOptions {
    $g = $script:GameList.SelectedItem
    if (-not $g -or $g.IsHeader) { return }
    $favT = $(if ($g.Fav) { 'REMOVE FROM FAVOURITES' } else { 'ADD TO FAVOURITES' })
    $hidT = $(if ($g.Hidden) { 'UNHIDE THIS GAME' } else { 'HIDE THIS GAME' })
    $rows = @('CHOOSE EXE', 'OPEN FOLDER', 'SAVE SETUP', 'CHECK SAVES', 'RESTORE BACKUP', 'LAUNCH OPTIONS  (arguments, start-in folder, administrator, helper programs)', $favT, $hidT,
              'ART  (search SteamGridDB, local picture, reset to default)', 'REFRESH ART  (look this game up again)', 'PER-PC SETTINGS', 'MORE  (history, clean backups, settings, controller test, exit)')
    $i = Show-PadMenu "Options - $($g.Name)" "$($g.ModeText)   |   $($g.SaveText)" $rows '#7AD0FF' 0 'D-PAD / STICK  MOVE      {A}  CHOOSE      {B}  BACK TO THE GAMES'
    if ($i -lt 0) { return }
    if ($script:Busy -and @(0, 2, 4, 5, 7, 10) -contains $i) { Set-Footer 'A job is running - wait for it to finish first.'; return }
    switch ($i) {
        0 { Select-LaunchExe }
        1 { Open-SelectedFolder }
        2 { Start-SaveSetup }
        3 { try { Show-SaveStatus } catch { Write-Console "ERROR: $($_.Exception.Message)" } }
        4 { Show-RestoreScreen }
        5 { Show-LaunchOptions }
        6 { Toggle-Favourite }
        7 { Toggle-Hidden $g.Name }
        8 { Show-ArtScreen }
        9 { if (Art-Refresh $g.Name) { Set-Footer "Refreshing the art for $($g.Name) in the background - progress is shown in CONSOLE." } }
        10 { [void](Show-PerPcScreen $g) }
        11 { Show-MoreMenu }
    }
}
function Find-ItemUnder($o) {
    for ($k = 0; $k -lt 40 -and $o -and $o -isnot [System.Windows.Controls.ListBoxItem]; $k++) {
        $p = $null
        try { $p = [System.Windows.Media.VisualTreeHelper]::GetParent($o) } catch { try { $p = [System.Windows.LogicalTreeHelper]::GetParent($o) } catch {} }
        $o = $p
    }
    if ($o -is [System.Windows.Controls.ListBoxItem]) { return $o }
    return $null
}

# ============================================================ RELEASE 1.0 core: settings, button names, sounds, scaling, menu dialog
function Get-Setting([string]$name, $default) {
    try { $s = $script:Cfg.Settings; if ($s -is [System.Collections.IDictionary] -and $s.Contains($name)) { return $s[$name] } } catch {}
    return $default
}
function Set-Setting([string]$name, $value) {
    if (-not $script:Cfg.Contains('Settings') -or $script:Cfg.Settings -isnot [System.Collections.IDictionary]) { $script:Cfg.Settings = [ordered]@{} }
    $script:Cfg.Settings[$name] = $value
    [void](Save-Config)
}
function Get-GameField([string]$name, [string]$field, $default) {
    $e = Get-GameCfg $name $false
    if ($e) { $v = Opt $e $field; if ($null -ne $v) { return $v } }
    return $default
}
function Set-GameField([string]$name, [string]$field, $value) {
    $e = Get-GameCfg $name $true
    $e[$field] = $value
    return (Save-Config)
}

# ---- button names. Xbox and PlayStation labels, chosen from the pad that is connected (or a manual override in SETTINGS).
$script:PadKind = 'Xbox'
$script:GlyphNames = @{
    Xbox        = @{ A = 'A'; B = 'B'; X = 'X'; Y = 'Y'; LB = 'LB'; RB = 'RB'; LT = 'LT'; RT = 'RT'; Start = 'MENU'; Back = 'VIEW' }
    PlayStation = @{ A = 'CROSS'; B = 'CIRCLE'; X = 'SQUARE'; Y = 'TRIANGLE'; LB = 'L1'; RB = 'R1'; LT = 'L2'; RT = 'R2'; Start = 'OPTIONS'; Back = 'SHARE' }
}
function Get-GlyphKind {
    $m = [string](Get-Setting 'Glyphs' 'Auto')
    if ($m -eq 'Xbox' -or $m -eq 'PlayStation') { return $m }
    return $script:PadKind
}
function Glyph([string]$k) { $t = $script:GlyphNames[(Get-GlyphKind)]; if ($t.ContainsKey($k)) { return $t[$k] }; return $k }
function Expand-Glyphs([string]$s) {
    if (-not $s) { return $s }
    return [regex]::Replace($s, '\{(A|B|X|Y|LB|RB|LT|RT|Start|Back)\}', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) Glyph $m.Groups[1].Value })
}

# ---- quiet navigation sounds, generated in memory (no files). Muted with SETTINGS; PGH_NOSOUND=1 silences test runs.
$script:Snd = $null
function New-ToneWav([int]$hz, [int]$ms, [double]$vol) {
    $rate = 22050; $n = [int]($rate * $ms / 1000)
    $ms2 = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms2)
    $bw.Write([byte[]][char[]]'RIFF'); $bw.Write([int](36 + $n * 2)); $bw.Write([byte[]][char[]]'WAVEfmt ')
    $bw.Write([int]16); $bw.Write([int16]1); $bw.Write([int16]1); $bw.Write([int]$rate); $bw.Write([int]($rate * 2)); $bw.Write([int16]2); $bw.Write([int16]16)
    $bw.Write([byte[]][char[]]'data'); $bw.Write([int]($n * 2))
    for ($i = 0; $i -lt $n; $i++) {
        $env = [Math]::Min(1.0, [Math]::Min($i / 200.0, ($n - $i) / 400.0))
        $bw.Write([int16]([Math]::Sin(2 * [Math]::PI * $hz * $i / $rate) * 32767 * $vol * $env))
    }
    $bw.Flush(); return $ms2.ToArray()
}
function Get-UiSound([string]$k) {
    if (-not $script:Snd) {
        $script:Snd = @{}
        $def = @{ nav = @(880, 35, 0.10); ok = @(1240, 70, 0.13); back = @(560, 60, 0.11) }
        foreach ($n in $def.Keys) {
            try {
                $b = New-ToneWav $def[$n][0] $def[$n][1] $def[$n][2]
                $p = New-Object System.Media.SoundPlayer((New-Object System.IO.MemoryStream(, $b)))
                $p.Load(); $script:Snd[$n] = $p
            } catch {}
        }
    }
    return $script:Snd[$k]
}
function Sound-For([string]$ev) { switch ($ev) { 'A' { return 'ok' } 'B' { return 'back' } default { return 'nav' } } }
function Play-Ui([string]$k) {
    if ($env:PGH_NOSOUND -eq '1') { return }
    if (-not (Get-Setting 'Sound' $true)) { return }
    try { $p = Get-UiSound $k; if ($p) { $p.Play() } } catch {}
}

# ---- screen scaling. The layout is designed for 1920 x 1080 and scaled uniformly to the window, so nothing clips at any size or DPI.
function Get-UiScale([double]$w, [double]$h) {
    if ($w -le 0 -or $h -le 0) { return 1.0 }
    return [Math]::Max(0.45, [Math]::Min(3.0, [Math]::Min($w / 1920.0, $h / 1080.0)))
}
function Update-UiScale {
    if (-not $script:ScaleHost -or -not $script:RootScale) { return }
    $sc = Get-UiScale $script:ScaleHost.ActualWidth $script:ScaleHost.ActualHeight
    if ([Math]::Abs($sc - $script:RootScale.ScaleX) -gt 0.002) { $script:RootScale.ScaleX = $sc; $script:RootScale.ScaleY = $sc }
    Apply-TileSize
}

# ---- menu dialog: a vertical list of large rows. Items are strings or @{ Text; Fg }. Returns the chosen index, or -1 (B / Esc).
function Dlg-MenuEvent($ctx, [string]$ev) {
    $lb = $ctx.DList; $n = $lb.Items.Count
    switch ($ev) {
        'Up' { if ($lb.SelectedIndex -gt 0) { $lb.SelectedIndex-- } }
        'Down' { if ($lb.SelectedIndex -lt $n - 1) { $lb.SelectedIndex++ } }
        'LB' { $lb.SelectedIndex = [Math]::Max(0, $lb.SelectedIndex - 5) }
        'RB' { $lb.SelectedIndex = [Math]::Min($n - 1, $lb.SelectedIndex + 5) }
        'A' { if ($lb.SelectedIndex -ge 0) { Dlg-Close $ctx $lb.SelectedIndex } }
        'B' { Dlg-Close $ctx -1 }
    }
    try { if ($lb.SelectedItem) { $lb.ScrollIntoView($lb.SelectedItem) } } catch {}
}
function Show-PadMenu([string]$title, [string]$text, $items, [string]$accent = '#7AD0FF', [int]$start = 0, [string]$hint = '') {
    if (-not $hint) { $hint = 'D-PAD / STICK  MOVE      {A}  CHOOSE      {B}  BACK' }
    $c = New-DlgCtx $title $accent $hint
    $c.Result = -1
    if ($text) { $c.DMsg.Text = (Expand-Glyphs $text) } else { $c.DMsgScroll.Visibility = 'Collapsed' }
    $c.DList.Visibility = 'Visible'; $c.DList.MaxHeight = 560
    $bc = New-Object System.Windows.Media.BrushConverter
    foreach ($it in @($items)) {
        $li = New-Object System.Windows.Controls.ListBoxItem
        $txt = $it; $fg = $null
        if ($it -is [System.Collections.IDictionary]) { $txt = [string]$it.Text; $fg = $it.Fg }
        $li.Content = [string]$txt
        if ($fg) { $li.Foreground = $bc.ConvertFromString([string]$fg) }
        [void]$c.DList.Items.Add($li)
    }
    if ($c.DList.Items.Count -gt 0) { $c.DList.SelectedIndex = [Math]::Max(0, [Math]::Min($c.DList.Items.Count - 1, $start)) }
    $c.OnEvent = ${function:Dlg-MenuEvent}
    $c.DList.Add_MouseDoubleClick({ param($s, $e) try { $w = [System.Windows.Window]::GetWindow($s); if ($s.SelectedIndex -ge 0) { Dlg-Close $w.Tag $s.SelectedIndex } } catch {} })
    return [int](Show-PadModal $c)
}
function Show-PadInfo([string]$text, [string]$title, [string]$accent = '#7AD0FF') { [void](Show-PadMessage $text $title @('OK') 0 0 $accent) }

# ---- small formatting helpers
function Format-Size([double]$b) {
    if ($b -ge 1GB) { return ('{0:N1} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N1} MB' -f ($b / 1MB)) }
    if ($b -ge 1KB) { return ('{0:N0} KB' -f ($b / 1KB)) }
    return ('{0:N0} B' -f $b)
}
function Format-PlayTime([double]$sec) {
    $sec = [Math]::Max(0, [int]$sec)
    $h = [int][Math]::Floor($sec / 3600); $m = [int][Math]::Floor(($sec % 3600) / 60)
    if ($h -gt 0) { return "${h}h ${m}m" }
    if ($m -gt 0) { return "${m}m" }
    if ($sec -gt 0) { return "$sec s" }
    return '0m'
}

$script:KbFreeRow = '-=/\:".,' + "'" + '_'
# ============================================================ RELEASE 1.0 features A: custom sessions, backup restore, backup cleanup, safe eject, history
function Test-GameBusy($g) {
    if (Test-GameRunning $g.Folder) { return $true }
    $e = Get-GameCfg $g.Name $false
    if ($e) { foreach ($l in @($e.Locations)) { if (-not $l) { continue }; $pn = Opt $l 'ProcessName'; if ($pn -and (Get-Process -Name $pn -ErrorAction SilentlyContinue)) { return $true } } }
    return $false
}
# A session that is not a game launch (restore, per-PC switch, cleanup). Same runner, same CONSOLE, same Busy rules.
function Start-CustomSession($g, $steps, [string]$kind) {
    if ($script:Busy) { Set-Footer 'Another job is still running - wait for it to finish.'; return $false }
    if ($script:SsdLost) { Set-Footer 'The SSD is not available.'; return $false }
    $script:Busy = $true
    if ($script:PlayButton) { $script:PlayButton.IsEnabled = $false }
    Write-Console "========================================"
    if ($script:MainTabs) { $script:MainTabs.SelectedIndex = 1 }
    $s = @{ G = $g; Name = $g.Name; Steps = (New-Object System.Collections.ArrayList); PostSteps = (New-Object System.Collections.ArrayList)
            Cur = $null; Proc = $null; Launched = $false; Warn = $false; Entry = (Get-GameCfg $g.Name $false); Id = $null; SetupOnly = $true; NeedsPost = $false; Kind = $kind; Hist = (New-Hist $g.Name $kind) }
    $script:Sess = $s
    foreach ($st in @($steps)) { Q-End $s $st }
    return $true
}

# ---------------- P1: restore a backup
$script:BackupPat = '^(\d{8})-(\d{6})-(.+)$'
function Get-BackupListIn([string]$gameDir) {
    $out = @()
    if (-not [IO.Directory]::Exists($gameDir)) { return $out }
    foreach ($sub in [IO.Directory]::GetDirectories($gameDir)) {
        $leaf = [IO.Path]::GetFileName($sub)
        if ($leaf -notmatch $script:BackupPat) { continue }
        $m1 = $Matches[1]; $m2 = $Matches[2]; $lab = $Matches[3]
        $when = $null
        try { $when = [datetime]::ParseExact($m1 + $m2, 'yyyyMMddHHmmss', [Globalization.CultureInfo]::InvariantCulture) } catch { continue }
        $out += [pscustomobject]@{ Path = $sub; Leaf = $leaf; When = $when; Label = $lab; Files = 0; Bytes = 0; Done = $false; Enum = $null }
    }
    return @($out | Sort-Object When -Descending)
}
function Get-BackupList([string]$game) { return (Get-BackupListIn (Join-Path $script:BackupRoot (Safe-Name $game))) }
function Get-DirStats([string]$p) {
    $f = 0; $b = 0
    try { foreach ($fi in (New-Object IO.DirectoryInfo($p)).EnumerateFiles('*', [IO.SearchOption]::AllDirectories)) { $f++; $b += $fi.Length } } catch {}
    return @{ Files = $f; Bytes = $b }
}
# Counts files and sizes a little at a time. Returns $true while there is still work left.
function Step-StatItems($items, [int]$budgetMs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    foreach ($b in @($items)) {
        if ($b.Done) { continue }
        if (-not $b.Enum) {
            try { $b.Enum = (New-Object IO.DirectoryInfo($b.Path)).EnumerateFiles('*', [IO.SearchOption]::AllDirectories).GetEnumerator() } catch { $b.Done = $true; continue }
            $b.Files = 0; $b.Bytes = 0
        }
        while ($sw.ElapsedMilliseconds -lt $budgetMs) {
            $ok = $false; try { $ok = $b.Enum.MoveNext() } catch { $ok = $false }
            if (-not $ok) { $b.Done = $true; $b.Enum = $null; break }
            $b.Files++; try { $b.Bytes += $b.Enum.Current.Length } catch {}
        }
        if (-not $b.Done) { return $true }
    }
    return $false
}
function Format-BackupRow($b) {
    $st = $(if ($b.Done) { "{0} file(s)   {1}" -f $b.Files, (Format-Size $b.Bytes) } else { 'counting...' })
    return ("{0:yyyy-MM-dd HH:mm:ss}   {1}   {2}" -f $b.When, $b.Label, $st)
}
function Get-TopNames([string]$p) { try { return @([IO.Directory]::GetFileSystemEntries($p) | ForEach-Object { [IO.Path]::GetFileName($_) }) } catch { return @() } }
function Test-LayoutMatch([string]$backupPath, [string]$targetPath) {
    $b = @(Get-TopNames $backupPath); $t = @(Get-TopNames $targetPath)
    if ($b.Count -eq 0 -or $t.Count -eq 0) { return $true }
    foreach ($n in $b) { if ($t -contains $n) { return $true } }
    return $false
}
function Resolve-RestoreTarget($g, $b) {
    $e = Get-GameCfg $g.Name $false; $targets = @()
    if ($e) {
        foreach ($l in @($e.Locations)) {
            if (-not $l) { continue }
            $pAbs = Portable-Abs $l; $lAbs = Expand-Save ([string]$l.Local)
            $isLocal = (([string]$l.Method -eq 'CopySync') -and ((Opt $l 'Policy') -ne 'PortableWins'))
            $targets += [pscustomobject]@{ Kind = [string]$l.Kind; Path = $(if ($isLocal) { $lAbs } else { $pAbs }); Where = $(if ($isLocal) { 'local' } else { 'portable' }); Portable = $pAbs; Local = $lAbs }
        }
        if ((Opt $e 'InGame')) { $ig = Ssd-Abs ([string]$e.InGame); $targets += [pscustomobject]@{ Kind = 'InGame'; Path = $ig; Where = 'portable'; Portable = $ig; Local = $null } }
    }
    if ($targets.Count -eq 0) { return @{ Error = "$($g.Name) has no save setup yet, so there is nowhere to restore to. Use SAVE SETUP first." } }
    $pick = $null
    if ($b.Label -match '^local-(\w+)$') { $k = $Matches[1]; $m = @($targets | Where-Object { $_.Kind -eq $k }); if ($m.Count -eq 1) { $pick = $m[0] } }
    if (-not $pick -and $targets.Count -eq 1) { $pick = $targets[0] }
    if (-not $pick) {
        $rows = @($targets | ForEach-Object { "$($_.Kind)  -  $($_.Where):  $($_.Path)" })
        $i = Show-PadMenu 'Restore into which folder?' "This backup ($($b.Label)) does not say which folder it came from." $rows
        if ($i -lt 0) { return @{ Cancel = $true } }
        $pick = $targets[$i]
    }
    return @{ Target = $pick }
}
function Test-RestoreTarget($t) {
    if ($t.Where -eq 'portable') {
        if (-not (Under-Path $t.Path $script:SsdRoot) -or (Same-Path $t.Path $script:SsdRoot)) { return 'the target is not inside the SSD' }
        if (Under-Path $t.Path $script:BackupRoot) { return 'refusing to restore into the backup folder itself' }
        return $null
    }
    if (-not (Test-SafeLocal $t.Local $t.Portable)) { return 'the local save path looks unsafe (see CONSOLE)' }
    return $null
}
function Get-RestoreText($g, $b, $t) {
    $tf = @(Files-In $t.Path).Count
    $s = "Restore this backup for $($g.Name)?`r`n`r`nBackup: $($b.Leaf)   ($($b.Files) file(s), $(Format-Size $b.Bytes))`r`nRestore into: $($t.Path)`r`n($($t.Kind), $($t.Where) folder - $tf file(s) there now)`r`n`r`n"
    $s += "1. A NEW backup of the current save is made first and verified.`r`n2. The files from this backup are copied over the current ones and verified.`r`n3. Nothing is deleted: files that are not in the backup stay where they are.`r`n"
    if ($tf -gt 0 -and -not (Test-LayoutMatch $b.Path $t.Path)) { $s += "`r`nWARNING: this backup has a different layout (none of its top-level names exist in the current save). Restoring would add its files beside the current ones.`r`n" }
    $s += "`r`nNo is the safe choice."
    return $s
}
function Act-RestoreCheck($s, $d) {
    $g = $s.G; $b = $d.Backup; $t = $d.Target
    if (Test-GameBusy $g) { Write-SM "ERROR: $($g.Name) is running. Close it before restoring a backup."; return 'fail' }
    if (-not [IO.Directory]::Exists($b.Path)) { Write-SM "ERROR: the backup folder no longer exists: $($b.Path)"; return 'fail' }
    $bf = @(Files-In $b.Path)
    if ($bf.Count -eq 0) { Write-SM "ERROR: the backup is empty (0 files). Nothing to restore."; return 'fail' }
    $err = Test-RestoreTarget $t
    if ($err) { Write-SM "ERROR: cannot restore: $err."; return 'fail' }
    $st = Get-PathState $t.Path
    if ($st.Exists -and -not $st.IsDir) { Write-SM "ERROR: a file is in the way at $($t.Path)."; return 'fail' }
    if ($st.IsLink -and $t.Where -eq 'local') { Write-SM "ERROR: the local folder is a link; the copy method will not write through it ($($t.Path))."; return 'fail' }
    $tf = @(Files-In $t.Path)
    Write-SM "Restore: backup $($b.Leaf) ($($bf.Count) file(s)) -> $($t.Path) ($($tf.Count) file(s) there now)"
    $steps = @()
    if ($tf.Count -gt 0) { $steps += (S-Robo $t.Path (Backup-Dest $g.Name 'pre-restore') 'Backup of the CURRENT save before restoring' $true) }
    else { Write-SM "The current save folder is empty or missing, so there is nothing to back up first." }
    $steps += (S-Do 'mkdir' 'Act-MkDir' @{ Path = $t.Path })
    $steps += (S-Robo $b.Path $t.Path "Restoring $($b.Leaf)" $true)
    $steps += (S-Do 'rsay' 'Act-Say' @{ Msg = "Restore finished and verified. Nothing was deleted; the save you had before is in Game Saves\_Backups\$(Safe-Name $g.Name) (label pre-restore)." })
    Q-Next $s $steps
    return 'next'
}
function Start-RestoreSession($g, $b, $t) {
    return (Start-CustomSession $g @((S-Do 'rcheck' 'Act-RestoreCheck' @{ Backup = $b; Target = $t }), (S-Do 'finish' 'Act-Finish' @{})) 'restore')
}
function Restore-Choose($ctx) {
    $i = $ctx.DList.SelectedIndex; if ($i -lt 0) { return }
    $b = $ctx.State.Backups[$i]; $g = $ctx.State.Game
    if (-not $b.Done) { $st = Get-DirStats $b.Path; $b.Files = $st.Files; $b.Bytes = $st.Bytes; $b.Done = $true; $b.Enum = $null; $ctx.DList.Items[$i].Content = (Format-BackupRow $b) }
    if (Test-GameBusy $g) { Show-PadInfo "$($g.Name) is running. Close the game first, then restore." 'Restore backup' '#FF8585'; return }
    if ($b.Files -eq 0) { Show-PadInfo "This backup is empty (0 files), so there is nothing to restore." 'Restore backup' '#FFCB6B'; return }
    $r = Resolve-RestoreTarget $g $b
    if ($r.Cancel) { return }
    if ($r.Error) { Show-PadInfo $r.Error 'Restore backup' '#FFCB6B'; return }
    $err = Test-RestoreTarget $r.Target
    if ($err) { Show-PadInfo "Cannot restore: $err." 'Restore backup' '#FF8585'; return }
    if (Ask-YesNo (Get-RestoreText $g $b $r.Target) "Restore backup - $($g.Name)") { Dlg-Close $ctx @{ Backup = $b; Target = $r.Target } }
}
function Dlg-RestoreEvent($ctx, [string]$ev) { if ($ev -eq 'A') { Restore-Choose $ctx; return }; Dlg-MenuEvent $ctx $ev }
function Stat-Tick($ctx) {
    $st = $ctx.State
    try {
        $more = Step-StatItems $st.Backups 10
        for ($i = 0; $i -lt $st.Backups.Count; $i++) { $t = Format-BackupRow $st.Backups[$i]; if ($ctx.DList.Items[$i].Content -ne $t) { $ctx.DList.Items[$i].Content = $t } }
        if (-not $more) { $st.Timer.Stop() }
    } catch { try { $st.Timer.Stop() } catch {} }
}
function Show-RestoreScreen {
    $g = $script:GameList.SelectedItem
    if (-not $g -or $g.IsHeader) { return }
    if ($script:Busy) { Set-Footer 'Wait for the current job to finish first.'; return }
    $list = @(Get-BackupList $g.Name)
    if ($list.Count -eq 0) { Show-PadInfo "There are no backups for $($g.Name) yet.`r`nThey are made automatically before the hub changes a save (Game Saves\_Backups\$(Safe-Name $g.Name))." 'Restore backup' '#7AD0FF'; return }
    $c = New-DlgCtx "Restore a backup - $($g.Name)" '#9AF0B8' 'D-PAD / STICK  MOVE      {A}  SELECT A BACKUP      {B}  BACK      {LB} / {RB}  PAGE'
    $c.DMsg.Text = "Newest first. Press {A} on a backup to see exactly what restoring would do. Nothing changes until you confirm." -replace '\{A\}', (Glyph 'A')
    $c.DMsg.FontSize = 20; $c.DMsg.LineHeight = 28; $c.DMsgScroll.MaxHeight = 90
    $c.DList.Visibility = 'Visible'; $c.DList.MaxHeight = 520
    $c.State.Backups = $list; $c.State.Game = $g; $c.Result = $null
    foreach ($b in $list) { $li = New-Object System.Windows.Controls.ListBoxItem; $li.Content = (Format-BackupRow $b); [void]$c.DList.Items.Add($li) }
    $c.DList.SelectedIndex = 0
    $c.OnEvent = ${function:Dlg-RestoreEvent}
    $c.DList.Add_MouseDoubleClick({ param($s, $e) try { $w = [System.Windows.Window]::GetWindow($s); Restore-Choose $w.Tag } catch {} })
    $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromMilliseconds(40); $t.Tag = $c
    $t.Add_Tick({ param($s, $e) Stat-Tick $s.Tag })
    $c.State.Timer = $t; $t.Start()
    try { $r = Show-PadModal $c } finally { $t.Stop() }
    if ($r -is [System.Collections.IDictionary] -and $r.Backup) { [void](Start-RestoreSession $g $r.Backup $r.Target) }
}

# ---------------- P2: backup retention + cleanup. The ONLY place the app deletes anything.
#   Only whole timestamped folders (yyyyMMdd-HHmmss-label) directly inside Game Saves\_Backups\<game>\ are ever removed.
function Get-CleanupPlan([datetime]$now) {
    $keepN = [Math]::Max(1, [int](Get-Setting 'KeepBackups' 10)); $keepD = [Math]::Max(1, [int](Get-Setting 'KeepDays' 14))
    $plan = @()
    if (-not [IO.Directory]::Exists($script:BackupRoot)) { return $plan }
    foreach ($gd in [IO.Directory]::GetDirectories($script:BackupRoot)) {
        $list = @(Get-BackupListIn $gd)
        if ($list.Count -le $keepN) { continue }
        $take = @()
        for ($i = $keepN; $i -lt $list.Count; $i++) { if (($now - $list[$i].When).TotalDays -ge $keepD) { $take += $list[$i] } }
        if ($take.Count -ge $list.Count) { $take = @($take | Select-Object -First ($list.Count - 1)) }   # never the only remaining backup
        foreach ($b in $take) { $b | Add-Member -NotePropertyName Game -NotePropertyValue ([IO.Path]::GetFileName($gd)) -Force; $plan += $b }
    }
    return $plan
}
function Test-BackupDeletable([string]$path) {
    try {
        $p = Norm $path
        if (-not $p -or $p.Contains('..')) { return 'odd path' }
        $leaf = [IO.Path]::GetFileName($p)
        if ($leaf -notmatch $script:BackupPat) { return 'not a backup folder created by this app' }
        $parent = [IO.Path]::GetDirectoryName($p)
        if (-not $parent -or -not (Same-Path ([IO.Path]::GetDirectoryName($parent)) $script:BackupRoot)) { return 'not directly inside Game Saves\_Backups\<game>' }
        if (-not [IO.Directory]::Exists($p)) { return 'folder no longer exists' }
        if (([IO.File]::GetAttributes($p) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return 'it is a link' }
        foreach ($e in [IO.Directory]::EnumerateFileSystemEntries($p, '*', [IO.SearchOption]::AllDirectories)) {
            if (([IO.File]::GetAttributes($e) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return "it contains a link ($e)" }
        }
        return $null
    } catch { return "could not inspect it ($($_.Exception.Message))" }
}
# Deletes one backup folder. Read-only files are made writable first; a folder in use is skipped (never forced).
function Remove-OneBackup([string]$path) {
    $why = Test-BackupDeletable $path
    if ($why) { return @{ Ok = $false; Msg = "skipped: $why" } }
    try {
        foreach ($f in [IO.Directory]::EnumerateFiles($path, '*', [IO.SearchOption]::AllDirectories)) {
            $a = [IO.File]::GetAttributes($f); if ($a -band [IO.FileAttributes]::ReadOnly) { [IO.File]::SetAttributes($f, ($a -band (-bnot [IO.FileAttributes]::ReadOnly))) }
        }
        [IO.Directory]::Delete($path, $true)
        return @{ Ok = $true; Msg = 'removed' }
    } catch { return @{ Ok = $false; Msg = "skipped (in use or not removable): $($_.Exception.Message)" } }
}
function Act-DeleteBackup($s, $d) {
    $r = Remove-OneBackup $d.Path
    if ($r.Ok) { Write-SM "Removed old backup: $($d.Path)  ($($d.Files) file(s), $(Format-Size $d.Bytes))"; $s.Freed = [double]$s.Freed + $d.Bytes }
    else { Write-SM "WARNING: backup not removed - $($r.Msg): $($d.Path)"; $s.Warn = $true }
    return 'next'
}
function Start-CleanupSession($plan) {
    $steps = @(); foreach ($b in $plan) { $steps += (S-Do 'delbk' 'Act-DeleteBackup' @{ Path = $b.Path; Files = $b.Files; Bytes = $b.Bytes }) }
    $steps += (S-Do 'csay' 'Act-Say' @{ Msg = "Backup cleanup finished." })
    $steps += (S-Do 'finish' 'Act-Finish' @{})
    $g = [pscustomobject]@{ Name = 'Backup cleanup'; Folder = $script:BackupRoot }
    return (Start-CustomSession $g $steps 'cleanup')
}
function Dlg-CleanEvent($ctx, [string]$ev) {
    switch ($ev) {
        'Up' { $lb = $ctx.DList; if ($lb.SelectedIndex -gt 0) { $lb.SelectedIndex--; try { $lb.ScrollIntoView($lb.SelectedItem) } catch {} } }
        'Down' { $lb = $ctx.DList; if ($lb.SelectedIndex -lt $lb.Items.Count - 1) { $lb.SelectedIndex++; try { $lb.ScrollIntoView($lb.SelectedItem) } catch {} } }
        'Left' { Dlg-Move $ctx -1 } 'Right' { Dlg-Move $ctx 1 }
        'A' { Dlg-Click $ctx }
        'B' { Dlg-Close $ctx $null }
    }
}
function Clean-Tick($ctx) {
    $st = $ctx.State
    try {
        $more = Step-StatItems $st.Plan 10
        $bytes = 0; $files = 0; $done = 0
        for ($i = 0; $i -lt $st.Plan.Count; $i++) {
            $b = $st.Plan[$i]; $bytes += $b.Bytes; $files += $b.Files; if ($b.Done) { $done++ }
            $t = "$($b.Game)   $(Format-BackupRow $b)"; if ($ctx.DList.Items[$i].Content -ne $t) { $ctx.DList.Items[$i].Content = $t }
        }
        $ctx.DMsg.Text = "$($st.Plan.Count) backup folder(s) would be removed, freeing " + $(if ($more) { "at least $(Format-Size $bytes) (counting...)" } else { (Format-Size $bytes) }) + ".`r`nRule: keep the newest $($st.KeepN) per game; never remove one younger than $($st.KeepD) days or the only one left."
        if (-not $more) { $st.Timer.Stop() }
    } catch { try { $st.Timer.Stop() } catch {} }
}
function Show-CleanScreen {
    if ($script:Busy) { Set-Footer 'Wait for the current job to finish first.'; return }
    $plan = @(Get-CleanupPlan (Get-Date))
    if ($plan.Count -eq 0) { Show-PadInfo "Nothing to clean.`r`nEvery game has $([int](Get-Setting 'KeepBackups' 10)) backups or fewer, or the extra ones are younger than $([int](Get-Setting 'KeepDays' 14)) days." 'Clean backups' '#9AF0B8'; return }
    $c = New-DlgCtx 'Clean old backups' '#FFCB6B' 'UP / DOWN  SCROLL THE LIST      LEFT / RIGHT  CHOOSE A BUTTON      {A}  PRESS      {B}  CANCEL'
    $c.DMsg.FontSize = 20; $c.DMsg.LineHeight = 28; $c.DMsgScroll.MaxHeight = 100
    $c.DList.Visibility = 'Visible'; $c.DList.MaxHeight = 430; $c.Result = $null
    $c.State.Plan = $plan; $c.State.KeepN = [int](Get-Setting 'KeepBackups' 10); $c.State.KeepD = [int](Get-Setting 'KeepDays' 14)
    foreach ($b in $plan) { $li = New-Object System.Windows.Controls.ListBoxItem; $li.Content = "$($b.Game)   $(Format-BackupRow $b)"; [void]$c.DList.Items.Add($li) }
    $c.DList.SelectedIndex = 0
    $c.OnEvent = ${function:Dlg-CleanEvent}
    $b1 = New-Object System.Windows.Controls.Button; $b1.Content = 'REMOVE THESE BACKUPS'; $b1.MinWidth = 330; $b1.FontSize = 24; $b1.Padding = '24,14'
    Add-DlgButton $c $b1 ({ param($ctx)
        $p = $ctx.State.Plan; $by = 0; foreach ($x in $p) { $by += $x.Bytes }
        if (Ask-YesNo "Permanently delete $($p.Count) old backup folder(s) from Game Saves\_Backups?`r`n`r`nThis is the only thing the hub ever deletes. Saves, junctions and game files are never touched.`r`n`r`nNo is the safe choice." 'Confirm cleanup') { Dlg-Close $ctx $p }
    }) $c.DButtons
    $b2 = New-Object System.Windows.Controls.Button; $b2.Content = 'CANCEL'; $b2.MinWidth = 230; $b2.FontSize = 24; $b2.Padding = '24,14'
    Add-DlgButton $c $b2 ({ param($ctx) Dlg-Close $ctx $null }) $c.DButtons
    $c.Index = 1
    $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromMilliseconds(40); $t.Tag = $c
    $t.Add_Tick({ param($s, $e) Clean-Tick $s.Tag })
    $c.State.Timer = $t; $t.Start()
    try { $r = Show-PadModal $c } finally { $t.Stop() }
    if ($r) { [void](Start-CleanupSession @($r)) }
}

# ---------------- P3: safe eject
$script:SsdLost = $false
$script:SsdProbe = $null          # tests can replace this to simulate a missing drive
$script:ExitRequested = $false
$script:NotSafeShown = $false
function Test-SsdPresent {
    if ($script:SsdProbe) { try { return [bool](& $script:SsdProbe) } catch { return $false } }
    try { return ([IO.Directory]::Exists($script:SsdRoot) -and [IO.Directory]::Exists($script:HubDir)) } catch { return $false }
}
function Test-CanExit { return ((-not $script:Busy) -or $script:SsdLost) }
function Get-SafeState {
    if ($script:SsdLost) { return @{ Safe = $false; Text = 'SSD REMOVED  -  RECONNECT IT'; Color = '#FF8585' } }
    if ($script:Busy) {
        $s = $script:Sess; $t = 'DO NOT UNPLUG  -  WORKING'
        if ($s) {
            if ($s.Launched) { $t = 'DO NOT UNPLUG  -  GAME RUNNING' }
            elseif ($s.Cur -and $s.Cur.K -eq 'robo') { $t = 'DO NOT UNPLUG  -  COPYING SAVES' }
            elseif ($s.NeedsPost) { $t = 'DO NOT UNPLUG  -  SAVE SYNC PENDING' }
        }
        return @{ Safe = $false; Text = $t; Color = '#FFCB6B' }
    }
    return @{ Safe = $true; Text = 'SAFE TO UNPLUG'; Color = '#7FE3A8' }
}
function Update-SafeText {
    if (-not $script:SafeText) { return }
    $st = Get-SafeState
    if ($script:SafeText.Text -ne $st.Text) {
        $script:SafeText.Text = $st.Text
        $script:SafeText.ToolTip = Get-BadgeTip $(if ($st.Safe) { 'safe' } else { 'busy' })
        $script:SafeText.Foreground = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($st.Color)
    }
}
function Show-NotSafeMessage {
    if ($script:NotSafeShown) { return }
    $script:NotSafeShown = $true
    try {
        $st = Get-SafeState
        Show-PadInfo "The hub cannot close right now.`r`n`r`n$($st.Text)`r`n`r`nA game is running, or saves are being copied or synced. Closing now could lose progress or leave the SSD half-written.`r`nClose the game first and wait until the footer says SAFE TO UNPLUG, then choose EXIT." 'Not safe to close yet' '#FFCB6B'
    } finally { $script:NotSafeShown = $false }
}
function Exit-Hub {
    if (Test-CanExit) { $script:ExitRequested = $true; try { $script:Window.Close() } catch {} }
    else { Show-NotSafeMessage }
}
function Handle-SsdLost {
    $script:SsdLost = $true
    Write-Console "ERROR: the SSD is no longer available ($($script:SsdRoot)). Pending steps were stopped; nothing more will be written."
    $s = $script:Sess
    if ($s) {
        try { $s.Steps.Clear(); $s.PostSteps.Clear() } catch {}
        if ($s.Cur -and $s.Cur.K -eq 'robo') { try { if (-not $s.Cur.Proc.HasExited) { $s.Cur.Proc.Kill() } } catch {}; $s.Cur = $null }
        if ($s.Launched) {
            $s.Warn = $true
            Q-End $s (S-Do 'lost' 'Act-Say' @{ Msg = "WARNING: the SSD was removed while $($s.Name) was running. Progress was NOT synced back. Reconnect the SSD and check the saves (CHECK SAVES) before playing again." })
        } else {
            Write-LN "Job stopped because the SSD disappeared. Nothing was deleted."
            $s.Cur = $null; Reset-Run
        }
    }
    Set-Footer "SSD NOT AVAILABLE - reconnect it. The hub did not crash; nothing was lost on this PC."
    Update-SafeText
    try { Update-Details } catch {}
}
function Handle-SsdBack {
    $script:SsdLost = $false
    Write-Console "The SSD is available again ($($script:SsdRoot))."
    Set-Footer 'SSD reconnected.'
    try { $script:ExeCache.Clear(); Refresh-Library } catch {}
    Update-SafeText
}
function Check-Ssd {
    $ok = Test-SsdPresent
    if (-not $ok -and -not $script:SsdLost) { Handle-SsdLost }
    elseif ($ok -and $script:SsdLost) { Handle-SsdBack }
}

# ---------------- P4: session history (one JSON line per session, on the SSD; rotated when large; never blocks a launch)
$script:HistoryMaxBytes = 1MB
function Get-HistoryPath { return (Join-Path $script:HubDir 'Logs\history.jsonl') }
function New-Hist([string]$name, [string]$kind) {
    return @{ Start = (Get-Date); Kind = $kind; Game = $name; Backups = (New-Object System.Collections.ArrayList); Synced = (New-Object System.Collections.ArrayList)
              Exit = $null; Warn = (New-Object System.Collections.ArrayList); Err = (New-Object System.Collections.ArrayList) }
}
function Hist-Capture([string]$m) {
    $s = $script:Sess; if (-not $s -or -not $s.Hist) { return }
    $t = ($m -replace '^\[(Launcher|Save Manager)\]\s*', '')
    if ($t.Length -gt 300) { $t = $t.Substring(0, 300) }
    if ($t -match 'ERROR|FAILED|did not succeed|NOT started') { if ($s.Hist.Err.Count -lt 25) { [void]$s.Hist.Err.Add($t) } }
    elseif ($t -match 'WARNING') { if ($s.Hist.Warn.Count -lt 25) { [void]$s.Hist.Warn.Add($t) } }
}
function Hist-Robo($s, $c) {
    try {
        if (-not $s.Hist) { return }
        $dst = [string]$c.Dst
        if (Under-Path $dst $script:BackupRoot) { [void]$s.Hist.Backups.Add((Ssd-Rel $dst)) }
        elseif ($c.Label -match 'Saving progress|Restore|Restoring|Copy of') { [void]$s.Hist.Synced.Add("$($c.Label): $(@(Files-In $dst).Count) file(s) in $dst") }
    } catch {}
}
function Get-HistMethods($entry) {
    $m = @()
    if ($entry) {
        foreach ($l in @($entry.Locations)) { if ($l) { $m += [string]$l.Method } }
        if ((Opt $entry 'InGame')) { $m += 'InGame' }
        if ((Opt $entry 'NoSaves')) { $m += 'None' }
    }
    if ($m.Count -eq 0) { $m = @('None') }
    return @($m | Select-Object -Unique)
}
function Write-History($s, [string]$outcome) {
    try {
        $h = $s.Hist; if (-not $h) { return }
        $end = Get-Date
        $rec = [ordered]@{
            Time = $h.Start.ToString('s'); Ended = $end.ToString('s'); Seconds = [int]($end - $h.Start).TotalSeconds
            PC = $env:COMPUTERNAME; Game = [string]$s.Name; Kind = [string]$h.Kind; Outcome = $outcome
            Methods = @(Get-HistMethods $s.Entry); Backups = @($h.Backups); Synced = @($h.Synced)
            ExitCode = $h.Exit; Warnings = @($h.Warn); Errors = @($h.Err)
        }
        $line = ($rec | ConvertTo-Json -Compress -Depth 5)
        $p = Get-HistoryPath
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $p))
        if ([IO.File]::Exists($p) -and ([IO.FileInfo]$p).Length -gt $script:HistoryMaxBytes) {
            [IO.File]::Move($p, (Join-Path (Split-Path -Parent $p) ('history-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.jsonl')))
        }
        [IO.File]::AppendAllText($p, $line + "`r`n", (New-Object Text.UTF8Encoding($false)))
    } catch { try { $script:HistErr = $_.Exception.Message } catch {} }
}
function Get-HistoryEntries([int]$max) {
    $p = Get-HistoryPath; $out = @()
    if (-not [IO.File]::Exists($p)) { return $out }
    try {
        $lines = [IO.File]::ReadAllLines($p)
        for ($i = $lines.Count - 1; $i -ge 0 -and $out.Count -lt $max; $i--) { if ($lines[$i].Trim()) { try { $out += ($lines[$i] | ConvertFrom-Json) } catch {} } }
    } catch {}
    return $out
}
function Format-HistoryRow($r) {
    $w = @($r.Warnings).Count; $e = @($r.Errors).Count
    $res = $(if ($e -gt 0) { "$e error(s)" } elseif ($w -gt 0) { "$w warning(s)" } else { 'OK' })
    $t = [datetime]::Parse([string]$r.Time, [Globalization.CultureInfo]::InvariantCulture)
    return ("{0:yyyy-MM-dd HH:mm}   {1}   {2}   {3}   {4}" -f $t, $r.Game, ([string]$r.Kind).ToUpper(), (Format-PlayTime $r.Seconds), $res)
}
function Format-HistoryDetail($r) {
    $s = "$($r.Game)  -  $($r.Kind)`r`nStarted $($r.Time) on $($r.PC), $(Format-PlayTime $r.Seconds)`r`nOutcome: $($r.Outcome)   Exit code: $($r.ExitCode)`r`nSave method: $(@($r.Methods) -join ', ')`r`n"
    if (@($r.Backups).Count) { $s += "`r`nBackups created:`r`n  " + (@($r.Backups) -join "`r`n  ") + "`r`n" }
    if (@($r.Synced).Count) { $s += "`r`nSynced:`r`n  " + (@($r.Synced) -join "`r`n  ") + "`r`n" }
    if (@($r.Warnings).Count) { $s += "`r`nWarnings:`r`n  " + (@($r.Warnings) -join "`r`n  ") + "`r`n" }
    if (@($r.Errors).Count) { $s += "`r`nErrors:`r`n  " + (@($r.Errors) -join "`r`n  ") + "`r`n" }
    return $s
}
function Show-History {
    $ents = @(Get-HistoryEntries 150)
    if ($ents.Count -eq 0) { Show-PadInfo 'No sessions recorded yet. Every launch, setup and restore is added here.' 'History' '#7AD0FF'; return }
    $rows = @(); foreach ($r in $ents) {
        $fg = '#FFFFFF'; if (@($r.Errors).Count -gt 0) { $fg = '#FF8585' } elseif (@($r.Warnings).Count -gt 0) { $fg = '#FFCB6B' }
        $rows += @{ Text = (Format-HistoryRow $r); Fg = $fg }
    }
    $i = 0
    while ($true) {
        $i = Show-PadMenu 'Session history' 'Newest first. Amber = warnings, red = errors. Press {A} for details.' $rows '#7AD0FF' ([Math]::Max(0, $i))
        if ($i -lt 0) { break }
        Show-PadInfo (Format-HistoryDetail $ents[$i]) 'Session details' '#7AD0FF'
    }
}

# ============================================================ RELEASE 1.0 features B: launch options, helper steps, per-PC settings, menus, settings, controller test, hints
# ---------------- P9: per-game launch options (arguments, start-in folder, run as administrator)
function Test-Elevated {
    try { $id = [Security.Principal.WindowsIdentity]::GetCurrent(); return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { return $false }
}
function Get-LaunchOpts([string]$name) {
    $r = @{ Args = ''; WorkDir = ''; Admin = $false }
    $lo = Get-GameField $name 'Launch' $null
    if ($lo -is [System.Collections.IDictionary]) {
        if ($lo.Contains('Args') -and $lo.Args) { $r.Args = [string]$lo.Args }
        if ($lo.Contains('WorkDir') -and $lo.WorkDir) { $r.WorkDir = [string]$lo.WorkDir }
        if ($lo.Contains('Admin')) { $r.Admin = [bool]$lo.Admin }
    }
    return $r
}
function New-LaunchPlan([string]$exe, [string]$argText, [string]$workDir, [bool]$admin) {
    $wd = Split-Path -Parent $exe; $missing = $false
    if ($workDir) {
        $w = $workDir; if (-not [IO.Path]::IsPathRooted($w)) { $w = Ssd-Abs $w }
        if ($w -and [IO.Directory]::Exists($w)) { $wd = $w } else { $missing = $true }
    }
    return [pscustomobject]@{ FilePath = $exe; Args = $argText; WorkDir = $wd; WorkDirMissing = $missing; Admin = $admin; NeedsPrompt = ($admin -and -not (Test-Elevated)) }
}
function Get-LaunchPlan($g) {
    $o = Get-LaunchOpts $g.Name
    return (New-LaunchPlan ([string]$g.Exe) $o.Args $o.WorkDir $o.Admin)
}
function Format-LaunchLine($plan) {
    $s = 'Command line:  "' + $plan.FilePath + '"'
    if ($plan.Args) { $s += ' ' + $plan.Args }
    $s += "`r`nStart in:  $($plan.WorkDir)"
    if ($plan.WorkDirMissing) { $s += '   (the chosen folder is missing - the game folder is used instead)' }
    if ($plan.Admin) { $s += "`r`nRun as administrator:  YES" + $(if ($plan.NeedsPrompt) { ' (Windows will ask for permission when the game starts)' } else { ' (the hub is already elevated)' }) }
    return $s
}
function Test-ProcExited($p) {
    try { return [bool]$p.HasExited } catch { return (-not (Get-Process -Id $p.Id -ErrorAction SilentlyContinue)) }
}
function Launch-Refresh($ctx) {
    $st = $ctx.State; $it = @($ctx.Items)
    Dlg-RowValue $it[0] $(if ($st.Args) { $st.Args } else { '(none)  -  press A to type' })
    Dlg-RowValue $it[1] $(if ($st.WorkDir) { $st.WorkDir } else { '(the game folder)  -  press A to change' })
    Dlg-RowValue $it[2] $(if ($st.Admin) { 'ON  -  Windows asks for permission when the game starts' } else { 'OFF' })
    $plan = New-LaunchPlan ([string]$st.Game.Exe) $st.Args $st.WorkDir $st.Admin
    $ctx.DMsg.Text = (Format-LaunchLine $plan)
}
function Dlg-LaunchEvent($ctx, [string]$ev) {
    switch ($ev) {
        'Up' { Dlg-Move $ctx -1 } 'Down' { Dlg-Move $ctx 1 }
        'Left' { if ($ctx.Index -eq 2) { $ctx.State.Admin = -not $ctx.State.Admin; Launch-Refresh $ctx } }
        'Right' { if ($ctx.Index -eq 2) { $ctx.State.Admin = -not $ctx.State.Admin; Launch-Refresh $ctx } }
        'A' { Dlg-Click $ctx }
        'B' { Dlg-Close $ctx $null }
    }
}
function Show-LaunchOptions {
    $g = $script:GameList.SelectedItem
    if (-not $g -or $g.IsHeader) { return }
    if ($script:Busy) { Set-Footer 'Wait for the current job to finish first.'; return }
    if (-not $g.Exe) { Show-PadInfo "Choose the game's executable first (CHOOSE EXE)." 'Launch options' '#FFCB6B'; return }
    $o = Get-LaunchOpts $g.Name
    $c = New-DlgCtx "Launch options - $($g.Name)" '#7AD0FF' 'D-PAD / STICK  MOVE      LEFT / RIGHT  TOGGLE      {A}  CHOOSE      {B}  CANCEL'
    $c.DMsg.FontSize = 19; $c.DMsg.LineHeight = 27; $c.DMsgScroll.MaxHeight = 150
    $c.DRows.Visibility = 'Visible'
    $c.State.Game = $g; $c.State.Args = $o.Args; $c.State.WorkDir = $o.WorkDir; $c.State.Admin = [bool]$o.Admin
    $c.OnEvent = ${function:Dlg-LaunchEvent}
    $rows = $c.DRows
    Add-DlgButton $c (Dlg-RowButton 'LAUNCH ARGUMENTS' '') ({ param($ctx)
        $r = Show-PadKeyboard 'Launch arguments' $ctx.State.Args "Arguments passed to the game, for example -windowed. OK with nothing typed clears them." $true $true
        if ($null -ne $r) { $ctx.State.Args = ([string]$r).Trim(); Launch-Refresh $ctx }
    }) $rows
    Add-DlgButton $c (Dlg-RowButton 'START IN FOLDER' '') ({ param($ctx)
        $i = Show-PadMenu 'Start in folder' 'The folder the game runs from (its working directory).' @('CHOOSE A FOLDER...', 'USE THE GAME FOLDER (default)', 'CANCEL')
        if ($i -eq 0) {
            $start = $(if ($ctx.State.WorkDir) { $ctx.State.WorkDir } else { Split-Path -Parent $ctx.State.Game.Exe })
            $r = Show-PadBrowser 'folder' 'Choose the start-in folder' $start $null
            if ($r) { $ctx.State.WorkDir = $(if (Under-Path $r $script:SsdRoot) { Ssd-Rel $r } else { $r }); Launch-Refresh $ctx }
        } elseif ($i -eq 1) { $ctx.State.WorkDir = ''; Launch-Refresh $ctx }
    }) $rows
    Add-DlgButton $c (Dlg-RowButton 'RUN AS ADMINISTRATOR' '') ({ param($ctx) $ctx.State.Admin = -not $ctx.State.Admin; Launch-Refresh $ctx }) $rows
    Add-DlgButton $c (Dlg-RowButton 'HELPER PROGRAMS' 'before launch / after the game closes  -  press A') ({ param($ctx) Show-HelperScreen $ctx.State.Game }) $rows
    $sv = New-Object System.Windows.Controls.Button; $sv.Content = 'SAVE'; $sv.FontSize = 26; $sv.FontWeight = 'Bold'; $sv.Margin = '8,14,8,5'; $sv.Padding = '24,14'
    $sv.Background = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#1F6FD0')
    Add-DlgButton $c $sv ({ param($ctx)
        $s = $ctx.State
        $lo = [ordered]@{ Args = $s.Args; WorkDir = $s.WorkDir; Admin = [bool]$s.Admin }
        [void](Set-GameField $s.Game.Name 'Launch' $lo)
        Write-LN "Launch options saved for $($s.Game.Name)."
        Dlg-Close $ctx $true
    }) $rows
    $cn = New-Object System.Windows.Controls.Button; $cn.Content = 'CANCEL'; $cn.Margin = '8,5,8,5'
    Add-DlgButton $c $cn ({ param($ctx) Dlg-Close $ctx $null }) $rows
    Launch-Refresh $c
    $c.Index = 0
    [void](Show-PadModal $c)
    Update-Details
}

# ---------------- P10: optional helper programs before launch / after the game closes (only programs you pick in the browser)
$script:HelperTimeout = 120
function Get-Helpers([string]$name, [string]$kind) { $v = Get-GameField $name $kind $null; if ($v) { return @($v) }; return @() }
function New-Helper([string]$exe, [string]$argText) {
    $stored = $(if (Under-Path $exe $script:SsdRoot) { Ssd-Rel $exe } else { $exe })
    return [ordered]@{ Name = [IO.Path]::GetFileName($exe); Exe = $stored; Args = $argText; Required = $false; Wait = $true }
}
function Format-HelperRow([string]$kind, $h) {
    $t = $(if ($kind -eq 'Pre') { 'BEFORE LAUNCH' } else { 'AFTER GAME  ' })
    $t += "   $($h.Name)"
    if ($h.Args) { $t += "  $($h.Args)" }
    $t += '   [' + $(if ([bool](Opt $h 'Required')) { 'required' } else { 'optional' }) + ', ' + $(if ([bool](Opt $h 'Wait')) { 'waits for it' } else { 'does not wait' }) + ']'
    return $t
}
function Add-HelperStep($g, [string]$kind) {
    $p = Show-PadBrowser 'exe' $(if ($kind -eq 'Pre') { 'Choose the program to run BEFORE the game starts' } else { 'Choose the program to run AFTER the game closes' }) $g.Folder $null
    if (-not $p) { return }
    $a = Show-PadKeyboard 'Arguments (optional)' '' "Arguments for $([IO.Path]::GetFileName($p)). OK with nothing typed means none." $true $true
    if ($null -eq $a) { return }
    $list = @(Get-Helpers $g.Name $kind) + @((New-Helper $p ([string]$a).Trim()))
    [void](Set-GameField $g.Name $kind @($list))
    Write-LN "Helper program added ($kind): $p"
}
function Edit-HelperStep($g, [string]$kind, [int]$idx) {
    $list = @(Get-Helpers $g.Name $kind); if ($idx -ge $list.Count) { return }
    $h = $list[$idx]
    $i = Show-PadMenu "Helper - $($h.Name)" (Format-HelperRow $kind $h) @('TOGGLE: REQUIRED (stop the launch if it fails)', 'TOGGLE: WAIT FOR IT TO FINISH', 'CHANGE ARGUMENTS...', 'REMOVE THIS STEP (the program itself is not touched)', 'BACK')
    switch ($i) {
        0 { $h.Required = -not [bool](Opt $h 'Required') }
        1 { $h.Wait = -not [bool](Opt $h 'Wait') }
        2 { $a = Show-PadKeyboard 'Arguments' ([string](Opt $h 'Args')) 'Arguments for this program. OK with nothing typed means none.' $true $true; if ($null -ne $a) { $h.Args = ([string]$a).Trim() } }
        3 { $list = @($list | Where-Object { -not [object]::ReferenceEquals($_, $h) }) }
        default { return }
    }
    [void](Set-GameField $g.Name $kind @($list))
}
function Show-HelperScreen($g) {
    $i = 0
    while ($true) {
        $pre = @(Get-Helpers $g.Name 'Pre'); $post = @(Get-Helpers $g.Name 'Post')
        $rows = @(); $map = @()
        for ($k = 0; $k -lt $pre.Count; $k++) { $rows += (Format-HelperRow 'Pre' $pre[$k]); $map += @{ K = 'Pre'; I = $k } }
        for ($k = 0; $k -lt $post.Count; $k++) { $rows += (Format-HelperRow 'Post' $post[$k]); $map += @{ K = 'Post'; I = $k } }
        $rows += '+   ADD A PROGRAM TO RUN BEFORE LAUNCH'; $map += @{ K = 'AddPre' }
        $rows += '+   ADD A PROGRAM TO RUN AFTER THE GAME CLOSES'; $map += @{ K = 'AddPost' }
        $i = Show-PadMenu "Helper programs - $($g.Name)" "Only programs you choose here are ever run, and only for this game. Their output appears in CONSOLE. A failure is ignored unless you mark the step required." $rows '#7AD0FF' ([Math]::Max(0, [Math]::Min($rows.Count - 1, $i)))
        if ($i -lt 0) { return }
        $m = $map[$i]
        switch ($m.K) {
            'AddPre' { Add-HelperStep $g 'Pre' }
            'AddPost' { Add-HelperStep $g 'Post' }
            default { Edit-HelperStep $g $m.K $m.I }
        }
    }
}
function Read-HelperOutput($c) {
    foreach ($pair in @(@($c.Out, 'out'), @($c.Err, 'err'))) {
        $f = $pair[0]; if (-not $f -or -not [IO.File]::Exists($f)) { continue }
        try {
            $n = 0
            foreach ($ln in [IO.File]::ReadAllLines($f)) { if ($ln.Trim()) { if ($ln.Length -gt 300) { $ln = $ln.Substring(0, 300) }; Write-LN "[$($c.Step.Name)] $ln"; $n++; if ($n -ge 30) { Write-LN "[$($c.Step.Name)] ... (more output in $f)"; break } } }
        } catch {}
    }
}
function Act-RunHelper($s, $d) {
    $h = $d.Step; $label = "$($d.Kind) step '$($h.Name)'"
    $req = [bool](Opt $h 'Required')
    $exe = Resolve-Stored ([string]$h.Exe)
    if (-not $exe) {
        if ($req) { Write-LN "ERROR: required $label cannot run: program not found ($($h.Exe))."; return 'fail' }
        Write-LN "WARNING: $label skipped: program not found ($($h.Exe))."; $s.Warn = $true; return 'next'
    }
    $out = $null; $err = $null
    try {
        $logDir = Join-Path $script:HubDir 'Logs'; [void][IO.Directory]::CreateDirectory($logDir)
        $tag = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 6)
        $out = Join-Path $logDir "helper-$tag.out.txt"; $err = Join-Path $logDir "helper-$tag.err.txt"
    } catch {}
    $sp = @{ FilePath = $exe; WorkingDirectory = (Split-Path -Parent $exe); PassThru = $true; WindowStyle = 'Hidden' }
    if ($out) { $sp.RedirectStandardOutput = $out; $sp.RedirectStandardError = $err }
    if ($h.Args) { $sp.ArgumentList = [string]$h.Args }
    $p = $null
    try { $p = Start-Process @sp } catch {
        if ($req) { Write-LN "ERROR: required $label could not start: $($_.Exception.Message)"; return 'fail' }
        Write-LN "WARNING: $label could not start: $($_.Exception.Message) (continuing)."; $s.Warn = $true; return 'next'
    }
    try { $null = $p.Handle } catch {}
    Write-LN "Started $label (PID $($p.Id))."
    if ([bool](Opt $h 'Wait')) { $s.Cur = @{ K = 'helper'; Label = $label; Proc = $p; Step = $h; Out = $out; Err = $err; Started = (Get-Date); Required = $req } }
    return 'next'
}
function Get-HelperSteps([string]$name, [string]$kind) {
    $steps = @()
    foreach ($h in @(Get-Helpers $name $kind)) { $steps += (S-Do 'helper' 'Act-RunHelper' @{ Step = $h; Kind = $(if ($kind -eq 'Pre') { 'pre-launch' } else { 'post-launch' }) }) }
    return $steps
}

# ---------------- P11: keep settings separate for each PC (visible toggle, never loses data)
function Get-SettingsLocations($entry) {
    if (-not $entry) { return @() }
    return @($entry.Locations | Where-Object { $_ -and (@('Settings', 'Both') -contains [string](Opt $_ 'Kind')) })
}
function Get-PerPcDirs($loc) {
    $p0 = Ssd-Abs ([string]$loc.Portable)
    if (-not $p0 -or -not [IO.Directory]::Exists($p0)) { return @() }
    try { return @([IO.Directory]::GetDirectories($p0, '_PC-*')) } catch { return @() }
}
function Act-PerPcPlan($s, $d) {
    $loc = $d.Loc; $g = $s.G
    if (Test-GameBusy $g) { Write-SM "ERROR: $($g.Name) is running. Close it before changing this setting."; return 'fail' }
    $p0 = Ssd-Abs ([string]$loc.Portable); $pn = $p0.TrimEnd('\') + '\_PC-' + $env:COMPUTERNAME
    $L = Expand-Save ([string]$loc.Local)
    $steps = @()
    if ($d.Mode -eq 'On') {
        Write-SM "Per-PC settings ON for $($g.Name): the shared folder $p0 is backed up, then copied into this PC's own folder $pn."
        if (@(Files-In $p0).Count -gt 0) { $steps += (S-Robo $p0 (Backup-Dest $g.Name 'settings-before-perpc') 'Backup of the shared settings' $true) }
        $steps += (S-Do 'mkdir' 'Act-MkDir' @{ Path = $pn })
        if (@(Files-In $p0).Count -gt 0) { $steps += (S-Robo $p0 $pn "Copy of the shared settings into this PC's folder" $true @('_PC-*')) }
        $steps += (S-Do 'pcapply' 'Act-PerPcApply' @{ Loc = $loc; On = $true; Old = $p0; Local = $L })
    } else {
        $chosen = $d.Chosen
        Write-SM "Per-PC settings OFF for $($g.Name): $(if ($chosen) { "the settings of $([IO.Path]::GetFileName($chosen)) become the shared ones" } else { 'the shared folder is kept as it is' }). Everything is backed up first."
        if (@(Files-In $p0).Count -gt 0) { $steps += (S-Robo $p0 (Backup-Dest $g.Name 'shared-before-perpc-off') 'Backup of the shared settings' $true) }
        foreach ($dir in @(Get-PerPcDirs $loc)) {
            if ($chosen -and (Same-Path $dir $chosen)) { continue }
            if (@(Files-In $dir).Count -gt 0) { $steps += (S-Robo $dir (Backup-Dest $g.Name ('settings-' + [IO.Path]::GetFileName($dir))) "Backup of $([IO.Path]::GetFileName($dir))" $true) }
        }
        if ($chosen) { $steps += (S-Robo $chosen $p0 "Copy of $([IO.Path]::GetFileName($chosen)) into the shared folder" $true) }
        $steps += (S-Do 'pcapply' 'Act-PerPcApply' @{ Loc = $loc; On = $false; Old = $pn; Local = $L })
    }
    Q-Next $s $steps
    return 'next'
}
function Act-PerPcApply($s, $d) {
    $loc = $d.Loc
    $st = Get-PathState $d.Local
    if ($st.IsLink -and (Same-Path (Norm-Target $st.Target) $d.Old)) {
        try { [IO.Directory]::Delete($d.Local, $false); Write-SM "Removed the old link (no files touched); it is re-created for the new folder on PLAY: $($d.Local)" } catch { Write-SM "ERROR: could not remove the old link: $($_.Exception.Message)"; return 'fail' }
    }
    $loc.PerPC = [bool]$d.On
    [void](Save-Config)
    Write-SM $(if ($d.On) { "Settings are now kept separately for each PC (this PC: _PC-$($env:COMPUTERNAME))." } else { 'Settings are now shared by every PC.' })
    return 'next'
}
function Show-PerPcScreen($g) {
    $e = Get-GameCfg $g.Name $false
    $locs = @(Get-SettingsLocations $e)
    if ($locs.Count -eq 0) { Show-PadInfo "$($g.Name) has no folder marked as settings.`r`nUse SAVE SETUP and choose 'Settings' or 'Both' for a folder first." 'Per-PC settings' '#FFCB6B'; return $false }
    $loc = $locs[0]
    if ($locs.Count -gt 1) {
        $i = Show-PadMenu 'Which folder?' 'Choose the settings folder to change.' @($locs | ForEach-Object { "$($_.Kind)   $($_.Local)   [per-PC: $(if ([bool](Opt $_ 'PerPC')) { 'ON' } else { 'OFF' })]" })
        if ($i -lt 0) { return $false }; $loc = $locs[$i]
    }
    $on = [bool](Opt $loc 'PerPC')
    $mode = $null; $chosen = $null
    if (-not $on) {
        $q = "Keep $($g.Name)'s settings separate for each PC?`r`n`r`nFolder: $($loc.Local)`r`nNow: the SAME settings on every PC.`r`n`r`nYES = the shared settings are backed up (and verified), then copied into a folder just for this PC. Other PCs keep using the shared copy until you switch them too.`r`nNO = change nothing.`r`n`r`nNothing is ever deleted."
        if (-not (Ask-YesNo $q "Per-PC settings - $($g.Name)")) { return $false }
        $mode = 'On'
    } else {
        $pcs = @(Get-PerPcDirs $loc)
        $labels = @($pcs | ForEach-Object { "USE THE SETTINGS OF  $([IO.Path]::GetFileName($_).Substring(4))" }) + @('KEEP THE SHARED FOLDER AS IT IS', 'CANCEL')
        $i = Show-PadMenu "Share settings again - $($g.Name)" "Which PC's settings should become the shared settings for every PC?`r`nEverything else is backed up first and nothing is deleted." $labels '#FFCB6B' 0
        if ($i -lt 0 -or $i -eq ($labels.Count - 1)) { return $false }
        if ($i -lt $pcs.Count) { $chosen = $pcs[$i] }
        $mode = 'Off'
    }
    return (Start-CustomSession $g @((S-Do 'pcplan' 'Act-PerPcPlan' @{ Loc = $loc; Mode = $mode; Chosen = $chosen }), (S-Do 'finish' 'Act-Finish' @{})) 'perpc')
}
function Ask-SetupChoice([string]$text, [string]$title, [bool]$hasSettings) {
    if (-not $hasSettings -or $env:PGH_HEADLESS -eq '1') { return (Ask-YesNoCancel $text $title) }
    $r = Show-PadMessage $text $title @('YES', 'NO', 'PER-PC SETTINGS', 'CANCEL') 3 3 '#7AD0FF'
    return @('Yes', 'No', 'PerPC', 'Cancel')[$r]
}
function Act-PerPcStart($s, $d) {
    $g = $s.G
    $steps = @()
    $e = Get-GameCfg $g.Name $false
    $locs = @(Get-SettingsLocations $e)
    if ($locs.Count -eq 0) { return 'next' }
    $loc = $locs[0]
    if ($locs.Count -gt 1) {
        $i = Show-PadMenu 'Which folder?' 'Choose the settings folder to change.' @($locs | ForEach-Object { "$($_.Kind)   $($_.Local)   [per-PC: $(if ([bool](Opt $_ 'PerPC')) { 'ON' } else { 'OFF' })]" })
        if ($i -lt 0) { Write-SM 'Cancelled.'; return 'fail' }; $loc = $locs[$i]
    }
    if (-not [bool](Opt $loc 'PerPC')) {
        if (-not (Ask-YesNo "Keep $($g.Name)'s settings separate for each PC?`r`n`r`nYES = back up the shared settings, then copy them into a folder for this PC.`r`nNO = change nothing." "Per-PC settings - $($g.Name)")) { Write-SM 'Cancelled.'; return 'fail' }
        Q-Next $s @((S-Do 'pcplan' 'Act-PerPcPlan' @{ Loc = $loc; Mode = 'On'; Chosen = $null }))
    } else {
        $pcs = @(Get-PerPcDirs $loc)
        $labels = @($pcs | ForEach-Object { "USE THE SETTINGS OF  $([IO.Path]::GetFileName($_).Substring(4))" }) + @('KEEP THE SHARED FOLDER AS IT IS', 'CANCEL')
        $i = Show-PadMenu "Share settings again - $($g.Name)" "Which PC's settings should become the shared settings?`r`nEverything else is backed up first and nothing is deleted." $labels '#FFCB6B' 0
        if ($i -lt 0 -or $i -eq ($labels.Count - 1)) { Write-SM 'Cancelled.'; return 'fail' }
        $chosen = $(if ($i -lt $pcs.Count) { $pcs[$i] } else { $null })
        Q-Next $s @((S-Do 'pcplan' 'Act-PerPcPlan' @{ Loc = $loc; Mode = 'Off'; Chosen = $chosen }))
    }
    return 'next'
}
# CHECK SAVES extras (read-only): per-PC state, launch line, helpers, backups, play time
function Show-CheckExtras {
    $g = $script:GameList.SelectedItem; if (-not $g -or $g.IsHeader) { return }
    $e = Get-GameCfg $g.Name $false
    foreach ($loc in @(Get-SettingsLocations $e)) {
        $on = [bool](Opt $loc 'PerPC')
        Write-SM "Per-PC settings for $($loc.Local): $(if ($on) { "ON - this PC uses _PC-$($env:COMPUTERNAME)" } else { 'OFF - the same settings on every PC' })"
        $pcs = @(Get-PerPcDirs $loc | ForEach-Object { [IO.Path]::GetFileName($_).Substring(4) })
        if ($pcs.Count -gt 0) { Write-SM "  PC settings folders on the SSD: $($pcs -join ', ')" }
    }
    if ($g.Exe) { foreach ($ln in ((Format-LaunchLine (Get-LaunchPlan $g)) -split "`r`n")) { Write-SM $ln } }
    foreach ($k in 'Pre', 'Post') { foreach ($h in @(Get-Helpers $g.Name $k)) { Write-SM ("Helper: " + (Format-HelperRow $k $h)) } }
    $bl = @(Get-BackupList $g.Name)
    Write-SM $(if ($bl.Count -gt 0) { "Backups: $($bl.Count) (newest $($bl[0].When.ToString('yyyy-MM-dd HH:mm')), $($bl[0].Label))" } else { 'Backups: none yet' })
    if ($g.LastPlayedUtc) { Write-SM "Last played $($g.LastPlayedText); total play time $(Format-PlayTime $g.PlaySeconds)." }
}

# ---------------- settings, menu, controller test, hints
function Show-SettingsMenu {
    $i = 0
    while ($true) {
        $snd = [bool](Get-Setting 'Sound' $true); $gl = [string](Get-Setting 'Glyphs' 'Auto')
        $kn = [int](Get-Setting 'KeepBackups' 10); $kd = [int](Get-Setting 'KeepDays' 14)
        $rows = @("SOUNDS:   $(if ($snd) { 'ON' } else { 'OFF (muted)' })", "BUTTON NAMES:   $gl   (now showing $(Get-GlyphKind))", "KEEP THE NEWEST $kn BACKUPS PER GAME", "NEVER REMOVE BACKUPS YOUNGER THAN $kd DAYS", 'STEAMGRIDDB  (artwork key, automatic art, tile shape)', 'BACK')
        $i = Show-PadMenu 'Settings' "Press $(Glyph 'A') on a row to change it." $rows '#7AD0FF' $i
        if ($i -lt 0 -or $i -eq 5) { break }
        switch ($i) {
            4 { Show-SgdbSettings }
            0 { Set-Setting 'Sound' (-not $snd) }
            1 { $o = @('Auto', 'Xbox', 'PlayStation'); Set-Setting 'Glyphs' $o[(([array]::IndexOf($o, $gl)) + 1) % 3]; Update-Hints }
            2 { $o = @(5, 10, 20, 50); $k = [array]::IndexOf($o, $kn); Set-Setting 'KeepBackups' $o[($k + 1) % $o.Count] }
            3 { $o = @(7, 14, 30, 60); $k = [array]::IndexOf($o, $kd); Set-Setting 'KeepDays' $o[($k + 1) % $o.Count] }
        }
    }
}
function Get-PadRaw {
    $lines = @()
    for ($i = 0; $i -lt 4; $i++) {
        $state = New-Object PGH.XINPUT_STATE
        if ([PGH.Input]::XInputGetState([uint32]$i, [ref]$state) -eq 0) {
            $g = $state.Gamepad
            $lines += ("XInput pad {0}:  buttons 0x{1:X4}   stick {2},{3}   triggers {4}/{5}" -f $i, [int]$g.wButtons, $g.sThumbLX, $g.sThumbLY, $g.bLeftTrigger, $g.bRightTrigger)
        }
    }
    for ($i = 0; $i -lt 4; $i++) {
        $ji = New-Object PGH.JOYINFOEX; $ji.dwSize = 52; $ji.dwFlags = 0xFF
        if ([PGH.Input]::joyGetPosEx([uint32]$i, [ref]$ji) -eq 0) { $lines += ("DirectInput pad {0}:  buttons 0x{1:X}   hat {2}" -f $i, $ji.dwButtons, $ji.dwPOV) }
    }
    if ($lines.Count -eq 0) { $lines = @('No controller found. Plug one in (or pair it); the keyboard and mouse still work.') }
    return $lines
}
function Pad-TestTick($ctx) {
    try {
        $st = $ctx.State
        $s = Get-PadState
        $now = @(); foreach ($k in @('Up', 'Down', 'Left', 'Right') + $script:PadKeys) { if ($s[$k]) { $now += $k } }
        $ctx.DMsg.Text = ((Get-PadRaw) -join "`r`n") + "`r`n`r`nPressed now:  " + $(if ($now.Count) { $now -join '  +  ' } else { '(nothing)' }) + "`r`nLast events:  " + (($st.Log | Select-Object -Last 8) -join '  ')
    } catch {}
}
function Dlg-PadTestEvent($ctx, [string]$ev) {
    $ctx.State.Log = @($ctx.State.Log) + @($ev)
    if ($ev -eq 'Start') { Dlg-Close $ctx $true }
}
function Show-ControllerTest {
    $c = New-DlgCtx 'Controller test' '#9AF0B8' 'Press buttons: they appear below. Close with {Start} or Esc.'
    $c.DMsg.FontSize = 22; $c.DMsg.LineHeight = 32; $c.DMsgScroll.MaxHeight = 420; $c.DMsgScroll.VerticalScrollBarVisibility = 'Hidden'
    $c.State.Log = @()
    $b = New-Object System.Windows.Controls.Button; $b.Content = 'CLOSE'; $b.MinWidth = 230; $b.FontSize = 24
    Add-DlgButton $c $b ({ param($ctx) Dlg-Close $ctx $true }) $c.DButtons
    $c.OnEvent = ${function:Dlg-PadTestEvent}
    $c.OnKey = { param($ctx, $e) if ($e.Key.ToString() -eq 'Escape') { Dlg-Close $ctx $true; return $true }; return $false }
    $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromMilliseconds(100); $t.Tag = $c
    $t.Add_Tick({ param($s, $e) Pad-TestTick $s.Tag })
    $t.Start()
    try { [void](Show-PadModal $c) } finally { $t.Stop() }
}
# ---- KEY: every badge and indicator, drawn from $script:BadgeDefs. Up / Down scroll, LB / RB page, A / B close.
function Dlg-KeyEvent($ctx, [string]$ev) {
    $sv = $ctx.DMsgScroll
    switch ($ev) {
        'Up'   { $sv.ScrollToVerticalOffset([Math]::Max(0.0, $sv.VerticalOffset - 90)) }
        'Down' { $sv.ScrollToVerticalOffset($sv.VerticalOffset + 90) }
        'LB'   { $sv.ScrollToVerticalOffset([Math]::Max(0.0, $sv.VerticalOffset - $sv.ViewportHeight * 0.9)) }
        'RB'   { $sv.ScrollToVerticalOffset($sv.VerticalOffset + $sv.ViewportHeight * 0.9) }
        'A'    { Dlg-Close $ctx $null }
        'B'    { Dlg-Close $ctx $null }
    }
}
function New-KeyXaml([string]$xaml) { return [Windows.Markup.XamlReader]::Parse("<Grid xmlns=`"http://schemas.microsoft.com/winfx/2006/xaml/presentation`">$xaml</Grid>") }
function New-KeyText([string]$text, [int]$size, [string]$colour, [string]$weight = 'Normal') {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $text; $tb.FontSize = $size; $tb.FontWeight = $weight; $tb.TextWrapping = 'Wrap'; $tb.Foreground = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($colour)
    return $tb
}
function Add-KeyRow($panel, [string]$id, $sample, [string]$name, [string]$meaning) {
    $row = New-Object System.Windows.Controls.DockPanel; $row.Margin = '0,5,14,5'; $row.Tag = $id
    $box = New-Object System.Windows.Controls.Border; $box.Width = 340; [System.Windows.Controls.DockPanel]::SetDock($box, 'Left')
    $sample.HorizontalAlignment = 'Left'; $sample.VerticalAlignment = 'Center'; $box.Child = $sample
    $words = New-Object System.Windows.Controls.StackPanel; $words.VerticalAlignment = 'Center'
    [void]$words.Children.Add((New-KeyText $name 20 '#FFFFFF' 'Bold')); [void]$words.Children.Add((New-KeyText $meaning 18 '#DCE6F7'))
    [void]$row.Children.Add($box); [void]$row.Children.Add($words); [void]$panel.Children.Add($row)
}
function New-KeyPanel {
    $panel = New-Object System.Windows.Controls.StackPanel
    $groups = [ordered]@{ tile = 'BADGES ON THE TILES'; outline = 'TILE OUTLINES'; mode = 'DETAILS BAR: THE GAME'; save = 'DETAILS BAR: ITS SAVES'; art = 'DETAILS BAR: ARTWORK'; footer = 'BOTTOM RIGHT' }
    foreach ($w in $groups.Keys) {
        $h = New-KeyText $groups[$w] 18 '#8FD0FF' 'Bold'; $h.Margin = '0,16,0,6'; [void]$panel.Children.Add($h)
        foreach ($d in @($script:BadgeDefs | Where-Object { $_.Where -eq $w })) {
            if ($w -eq 'tile') {
                $s = $script:BadgeSlots[$d.Slot]
                # a small tile swatch with the badge in its real corner
                $sample = New-KeyXaml "<Border Width=`"96`" Height=`"64`" CornerRadius=`"10`" Background=`"#35607A`">$(Get-BadgeXaml $d.Slot $d.Symbol '')</Border>"
                $where = "$($s.V.ToLower())-$($s.H.ToLower()) corner"
                Add-KeyRow $panel $d.Id $sample "$($d.Name)   ($where)" ($d.Meaning -replace '\(A\)', "($(Glyph 'A'))")
                continue
            }
            if ($w -eq 'outline') { $sample = New-KeyXaml "<Border Width=`"96`" Height=`"64`" CornerRadius=`"10`" Background=`"#35607A`" Opacity=`"$($d.Dim.ToString([Globalization.CultureInfo]::InvariantCulture))`" BorderBrush=`"$($d.Color)`" BorderThickness=`"$($d.Thick)`"/>" }
            else {
                $sample = New-KeyXaml "<Border Background=`"$($d.Bg)`" CornerRadius=`"12`" Padding=`"14,4`"><TextBlock FontSize=`"16`" FontWeight=`"Bold`" Foreground=`"$($d.Fg)`"/></Border>"
                $sample.Children[0].Child.Text = $d.Text
            }
            Add-KeyRow $panel $d.Id $sample $d.Name ($d.Meaning -replace '\(A\)', "($(Glyph 'A'))")
        }
    }
    $h = New-KeyText 'CONTROLS   (controller  /  keyboard;  every header chip can also be clicked)' 18 '#8FD0FF' 'Bold'; $h.Margin = '0,16,0,6'; [void]$panel.Children.Add($h)
    $rows = @(@{ Id = 'Move'; Pad = 'D-PAD / STICK'; Key = 'Arrows'; Text = 'MOVE'; Tip = 'Move between games' }) + $script:HintDefs
    foreach ($d in $rows) {
        $label = $(if ($d.Id -eq 'Key') { "MENU > KEY  /  $($d.Key)" } else { "$(Expand-Glyphs $d.Pad)  /  $($d.Key)" })
        Add-KeyRow $panel "button-$($d.Id)" (New-KeyText $label 18 '#FFFFFF' 'Bold') $d.Text $d.Tip
    }
    return $panel
}
function Show-KeyScreen {
    $c = New-DlgCtx 'Key' '#7AD0FF' 'D-PAD / STICK  SCROLL      {LB} / {RB}  PAGE      {B}  CLOSE'
    $c.DMsgScroll.Content = (New-KeyPanel)
    $c.DMsgScroll.VerticalScrollBarVisibility = 'Auto'
    $wa = [System.Windows.SystemParameters]::WorkArea
    $c.DMsgScroll.MaxHeight = [Math]::Max(300.0, $wa.Height * 0.95 / (Get-UiScale $wa.Width $wa.Height) - 230)
    $c.FullSize = $false
    $c.OnEvent = ${function:Dlg-KeyEvent}
    [void](Show-PadModal $c)
}

function Show-MoreMenu {
    $g = $script:GameList.SelectedItem; $has = ($g -and -not $g.IsHeader)
    $favT = $(if ($has -and $g.Fav) { 'REMOVE FROM FAVOURITES' } else { 'ADD TO FAVOURITES' })
    $hidT = $(if ($has -and $g.Hidden) { 'UNHIDE THIS GAME' } else { 'HIDE THIS GAME' })
    $rows = @('SESSION HISTORY', 'CLEAN OLD BACKUPS', 'SETTINGS (sounds, button names, backup rules, SteamGridDB)', 'CONTROLLER TEST', $favT, $hidT,
              $(if ($script:ShowHidden) { 'HIDE THE HIDDEN GAMES AGAIN' } else { 'SHOW HIDDEN GAMES' }),
              "SORT: NEXT MODE   ($(Glyph 'X'))", "SEARCH   ($(Glyph 'Back'))", 'COVER ART: CHOOSE A PICTURE', 'COVER ART: REMOVE', "PER-PC SETTINGS FOR THIS GAME", 'EXIT THE HUB', 'REFRESH THE LIBRARY', 'FETCH MISSING ART FOR ALL GAMES', 'KEY  (what the badges and buttons mean)')
    $i = Show-PadMenu 'Menu' "$(if ($has) { $g.Name } else { '' })" $rows '#7AD0FF' 0 'D-PAD / STICK  MOVE      {A}  CHOOSE      {B}  CLOSE THE MENU'
    switch ($i) {
        0 { Show-History }
        1 { Show-CleanScreen }
        2 { Show-SettingsMenu }
        3 { Show-ControllerTest }
        4 { if ($has) { Toggle-Favourite } }
        5 { if ($has) { Toggle-Hidden $g.Name } }
        6 { Toggle-ShowHidden }
        7 { Cycle-Sort }
        8 { Start-Search }
        9 { Choose-Cover }
        10 { Remove-Cover }
        11 { if ($has) { if ($script:Busy) { Set-Footer 'Wait for the current job to finish first.' } else { [void](Show-PerPcScreen $g) } } }
        12 { Exit-Hub }
        13 { if (-not $script:Busy) { try { $script:ExeCache.Clear() } catch {}; Refresh-Library; Set-Footer 'Library refreshed.' } }
        14 { Art-StartBatch }
        15 { Show-KeyScreen }
    }
}

# header button hints are clickable chips. Each one sends the SAME event as the matching controller button to Handle-MainEvent.
# They show controller names (Xbox / PlayStation), or the keyboard key while no controller is detected and button names are on Auto.
$script:HintKindShown = $null
$script:HintChips = [ordered]@{}
$script:HintDefs = @(
    @{ Id = 'Launch';  Pad = '{A}';           Key = 'Enter'; Text = 'LAUNCH';  Tip = 'Launch the selected game  (Enter)' },
    @{ Id = 'Options'; Pad = '{Y}';           Key = 'O';     Text = 'OPTIONS'; Tip = 'Options for the selected game  (O or Space)' },
    @{ Id = 'Back';    Pad = '{B}';           Key = 'Esc';   Text = 'BACK';    Tip = 'Back: clear the search  (Esc)' },
    @{ Id = 'Tabs';    Pad = '{LB} / {RB}';   Key = 'T';     Text = 'TABS';    Tip = 'Switch HOME / CONSOLE  (T or Ctrl+Tab)' },
    @{ Id = 'Sort';    Pad = '{X}';           Key = 'S';     Text = 'SORT';    Tip = 'Next sort mode  (S or F3)' },
    @{ Id = 'Letter';  Pad = '{LT} / {RT}';   Key = 'L';     Text = 'LETTER';  Tip = 'Next letter group  (L or Page Down; Page Up goes back)' },
    @{ Id = 'Search';  Pad = '{Back}';        Key = 'F';     Text = 'SEARCH';  Tip = 'Search the games  (F or Ctrl+F)' },
    @{ Id = 'More';    Pad = '{Start}';       Key = 'M';     Text = 'MORE';    Tip = 'Open the menu  (M or F4)' },
    @{ Id = 'Key';     Pad = '?';             Key = 'F1';    Text = 'KEY';     Tip = 'What every badge and button means  (F1)' })
function Get-HintEvent([string]$id) {
    switch ($id) {
        'Launch' { 'A' } 'Options' { 'Y' } 'Back' { 'B' } 'Sort' { 'X' } 'Letter' { 'RT' } 'Search' { 'Back' } 'More' { 'Start' }
        'Tabs' { if ($script:MainTabs.SelectedIndex -eq 0) { 'RB' } else { 'LB' } }
    }
}
function Test-HintEnabled([string]$id) {
    if ($id -in 'Tabs', 'More', 'Key') { return $true }
    if ($script:MainTabs.SelectedIndex -ne 0) { return $false }     # the controller buttons do nothing on CONSOLE either
    if ($id -eq 'Back') { return [bool]$script:ListFilter }
    if ($id -eq 'Sort' -or $id -eq 'Search') { return $true }
    $g = $script:GameList.SelectedItem
    return [bool]($g -and -not $g.IsHeader)
}
function Update-HintState {
    if (-not $script:HintChips -or $script:HintChips.Count -eq 0) { return }
    foreach ($id in @($script:HintChips.Keys)) { $script:HintChips[$id].IsEnabled = (Test-HintEnabled $id) }
}
function Invoke-Hint([string]$id) {
    if ($script:DlgStack.Count -gt 0 -or -not (Test-HintEnabled $id)) { return }
    try { if ($id -eq 'Key') { Show-KeyScreen } else { Handle-MainEvent (Get-HintEvent $id) } } catch { Write-Console "ERROR: $($_.Exception.Message)" }
    Update-HintState
}
function Test-KeyboardHints { return ([string](Get-Setting 'Glyphs' 'Auto') -eq 'Auto' -and (-not $script:PadSummary -or $script:PadSummary -eq '0/0')) }
function Update-Hints {
    if (-not $script:HintBar) { return }
    $script:HintKindShown = Get-GlyphKind
    if ($script:HintChips.Count -eq 0) {
        $bc = New-Object System.Windows.Media.BrushConverter
        foreach ($d in $script:HintDefs) {
            $btn = New-Object System.Windows.Controls.Button
            $btn.Style = $script:Window.FindResource('HintChip'); $btn.Tag = $d.Id; $btn.ToolTip = $d.Tip
            [System.Windows.Controls.ToolTipService]::SetShowOnDisabled($btn, $true)
            [System.Windows.Automation.AutomationProperties]::SetName($btn, $d.Text)
            [System.Windows.Automation.AutomationProperties]::SetAutomationId($btn, "Hint$($d.Id)")
            $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
            $bd = New-Object System.Windows.Controls.Border; $bd.Background = $bc.ConvertFromString('#1B2A47'); $bd.BorderBrush = $bc.ConvertFromString('#3A4D75'); $bd.BorderThickness = (New-Object System.Windows.Thickness(1))
            $bd.CornerRadius = (New-Object System.Windows.CornerRadius(10)); $bd.Padding = (New-Object System.Windows.Thickness(12, 4, 12, 4)); $bd.Margin = (New-Object System.Windows.Thickness(0, 0, 8, 0))
            $k = New-Object System.Windows.Controls.TextBlock; $k.FontSize = 15; $k.FontWeight = 'Bold'; $k.Foreground = $bc.ConvertFromString('#FFFFFF'); $bd.Child = $k
            $l = New-Object System.Windows.Controls.TextBlock; $l.Text = $d.Text; $l.FontSize = 15; $l.Foreground = $bc.ConvertFromString('#9FB6DA'); $l.VerticalAlignment = 'Center'
            [void]$sp.Children.Add($bd); [void]$sp.Children.Add($l); $btn.Content = $sp
            $btn.Add_Click({
                param($s, $e)
                # a mouse click hands focus back to the grid; keyboard activation stays on the chip (so a second Enter does not launch a game)
                if ($script:HintByMouse) { $script:HintByMouse = $false; Set-PadFocus 'List' }
                $script:HintClicked = [string]$s.Tag
                [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Invoke-Hint $script:HintClicked })
            })
            $btn.Add_PreviewMouseLeftButtonDown({ $script:HintByMouse = $true })
            $btn.Add_PreviewKeyDown({ $script:HintByMouse = $false })
            $script:HintChips[$d.Id] = $btn
            [void]$script:HintBar.Children.Add($btn)
        }
    }
    $keys = Test-KeyboardHints
    foreach ($d in $script:HintDefs) { $script:HintChips[$d.Id].Content.Children[0].Child.Text = $(if ($keys) { $d.Key } else { Expand-Glyphs $d.Pad }) }
    Update-HintState
}

# ---- keyboard: Tab moves between the grid and the chips; single letters are shortcuts.
function Move-HintFocus([int]$dir) {
    $stops = @($(if ($script:MainTabs.SelectedIndex -eq 0) { $script:GameList } else { $script:ClearConsoleButton }))
    $stops += @($script:HintChips.Values | Where-Object { $_.IsEnabled })
    $cur = -1
    for ($i = 1; $i -lt $stops.Count; $i++) { if ($stops[$i].IsKeyboardFocused) { $cur = $i } }
    if ($cur -lt 0) { $cur = 0 }
    $next = $stops[($cur + $dir + $stops.Count) % $stops.Count]
    [void]$next.Focus()
}
# Returns $true when the key was used here. $mods is the modifier state; $onButton is the chip / button that has keyboard focus, if any.
function Invoke-HintKey([string]$key, [System.Windows.Input.ModifierKeys]$mods, $onButton) {
    $ctrl = [bool]($mods -band [System.Windows.Input.ModifierKeys]::Control)
    if ($key -eq 'Tab') {
        if ($ctrl) { Invoke-Hint 'Tabs'; Set-PadFocus 'List' } else { Move-HintFocus $(if ($mods -band [System.Windows.Input.ModifierKeys]::Shift) { -1 } else { 1 }) }
        return $true
    }
    if ($mods -ne [System.Windows.Input.ModifierKeys]::None) { return $false }     # Shift+letter = type-to-jump, Ctrl / Alt keep their meaning
    $id = @{ O = 'Options'; T = 'Tabs'; S = 'Sort'; L = 'Letter'; F = 'Search'; M = 'More' }[$key]
    if (-not $id) { return $false }
    # in the middle of a type-to-jump word these are ordinary letters
    if ($script:TypeBuf -and ((Get-Date) - $script:TypeAt).TotalMilliseconds -le 1200) { return $false }
    Invoke-Hint $id
    return $true
}
$script:PadSummary = $null
function Get-PadSummary {
    $x = 0; $d = 0
    for ($i = 0; $i -lt 4; $i++) { $st = New-Object PGH.XINPUT_STATE; if ([PGH.Input]::XInputGetState([uint32]$i, [ref]$st) -eq 0) { $x++ } }
    if ($x -eq 0) { for ($i = 0; $i -lt 4; $i++) { $ji = New-Object PGH.JOYINFOEX; $ji.dwSize = 52; $ji.dwFlags = 0xFF; if ([PGH.Input]::joyGetPosEx([uint32]$i, [ref]$ji) -eq 0) { $d++ } } }
    return "$x/$d"
}
function Check-PadConnection {
    $s = Get-PadSummary
    if ($s -eq $script:PadSummary) { return }
    $first = ($null -eq $script:PadSummary)
    $script:PadSummary = $s
    $x, $d = $s.Split('/')
    if ([int]$x -gt 0) { Write-Console "Controller: $x XInput (Xbox-style) pad(s) detected. A / B / D-pad / stick / LB / RB are active." }
    elseif ([int]$d -gt 0) { Write-Console "Controller: $d DirectInput pad(s) detected (PlayStation-style names are used). If a button does nothing, open MENU > CONTROLLER TEST." }
    elseif (-not $first) { Write-Console 'Controller disconnected. Keyboard and mouse still work.' }
    else { Write-Console 'No controller detected yet (keyboard and mouse work). If you have one, plug it in; MENU > CONTROLLER TEST shows what the hub sees.' }
    Update-Hints
}


function Show-SaveStatus { Show-SaveStatusBase; try { Show-CheckExtras } catch { Write-Console "ERROR: $($_.Exception.Message)" } }

# ============================================================ RELEASE 1.2: SteamGridDB artwork
# All network work runs in background runspaces (RunspacePool); the UI timer / dialog timers only poll Step-Sgdb. Nothing here is needed to launch a game.
# The API key lives in "Portable System\steamgriddb.key" (personal, never logged, never in PortableGameHub.json).
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
$script:SgdbBase = $(if ($env:PGH_SGDB_BASE) { $env:PGH_SGDB_BASE.TrimEnd('/') } else { 'https://www.steamgriddb.com/api/v2' })
$script:SgdbTestMode = [bool]$env:PGH_SGDB_BASE          # test hook only: lets the tests talk to a mock server on http://127.0.0.1
$script:SgdbDelayMs = $(if ($env:PGH_SGDB_DELAY_MS) { [int]$env:PGH_SGDB_DELAY_MS } else { 350 })     # polite gap between two API calls
$script:SgdbTimeoutMs = $(if ($env:PGH_SGDB_TIMEOUT_MS) { [int]$env:PGH_SGDB_TIMEOUT_MS } else { 20000 })
$script:SgdbMaxJson = 1048576                            # an API answer larger than 1 MB is refused
$script:SgdbMaxImage = 8388608                           # a picture larger than 8 MB is refused
$script:SgdbMaxJobs = 3                                  # at most 3 requests in flight; only ONE of them may be an API call
$script:ArtMaxTasks = 2                                  # games looked up in parallel
$script:ArtRetryDays = 30                                # a game that was "not matched" is not asked again for this long (REFRESH ART ignores it)

# ---------------- tile shape (portrait posters by default, landscape = the 1.1 look)
# pushes the current tile size into the window resources every tile binds to (DynamicResource, so no rebuild is needed)
function Apply-TileSize {
    if (-not $script:Window) { return }
    $td = Get-TileDims
    try {
        if ([double]$script:Window.Resources['TileW'] -ne $td.W) { $script:Window.Resources['TileW'] = [double]$td.W }
        if ([double]$script:Window.Resources['TileH'] -ne $td.ArtH) { $script:Window.Resources['TileH'] = [double]$td.ArtH }
    } catch {}
}
function Get-TileDims {
    # doubles on purpose: WPF cannot bind an [int] property of these list objects to Width / Height
    # Above 1080p the design scale grows, so the preferred tile shrinks in design units a little: 4K shows about 11 columns where 1080p shows 7.
    # The column count is then fixed and the tile width stretched so every row fills the panel evenly (same gap everywhere, equal margin left and right).
    $s = 1.0; try { if ($script:RootScale) { $s = [double]$script:RootScale.ScaleX } } catch {}
    $f = 1.0 / (1.0 + [Math]::Max(0.0, $s - 1.0) * 0.6)
    $land = ([string](Get-Setting 'TileShape' 'Portrait') -eq 'Landscape')
    $pref = $(if ($land) { 310.0 * $f } else { 220.0 * $f }); $ratio = $(if ($land) { 0.4667 } else { 1.5 })
    $avail = 0.0; try { if ($script:GameList -and $script:GameList.ActualWidth -gt 0) { $avail = [double]$script:GameList.ActualWidth - 28 - 20 } } catch {}   # list padding + room kept for the scrollbar
    $w = [Math]::Round($pref)
    if ($avail -gt 200) { $cols = [Math]::Max(2, [int][Math]::Floor($avail / ($pref + 24))); $w = [Math]::Floor($avail / $cols) - 24 }
    return @{ W = [double]$w; ArtH = [double][Math]::Round($w * $ratio); Portrait = (-not $land) }     # portrait = 2:3, like SteamGridDB 600x900 grids
}
function Get-ArtStatusText($status) { foreach ($d in $script:BadgeDefs) { if ($d.Where -eq 'art' -and [string]$status -match $d.Match) { return $d.Text } }; return '' }

# ---------------- the key
function Get-SgdbKeyPath { return (Join-Path $script:HubDir 'steamgriddb.key') }
$script:SgdbKeyCache = $null; $script:SgdbKeyLoaded = $false
function Test-SgdbKeyFormat([string]$k) { return [bool]($k -match '^[A-Za-z0-9_\-]{8,128}$') }
function Get-SgdbKey {
    if (-not $script:SgdbKeyLoaded) {
        $script:SgdbKeyLoaded = $true
        try { $p = Get-SgdbKeyPath; if ([IO.File]::Exists($p)) { $k = ([IO.File]::ReadAllText($p)).Trim(); if (Test-SgdbKeyFormat $k) { $script:SgdbKeyCache = $k } } } catch {}
    }
    return $script:SgdbKeyCache
}
function Set-SgdbKey([string]$k) {
    $k = $k.Trim()
    if (-not (Test-SgdbKeyFormat $k)) { return $false }
    try {
        $p = Get-SgdbKeyPath; $tmp = $p + '.tmp'
        [IO.File]::WriteAllText($tmp, $k, (New-Object Text.UTF8Encoding($false)))
        [IO.File]::Copy($tmp, $p, $true); [IO.File]::Delete($tmp)
        $script:SgdbKeyCache = $k; $script:SgdbKeyLoaded = $true; Sgdb-ResetState
        return $true
    } catch { return $false }
}
function Remove-SgdbKey { try { $p = Get-SgdbKeyPath; if ([IO.File]::Exists($p)) { [IO.File]::Delete($p) } } catch {}; $script:SgdbKeyCache = $null; $script:SgdbKeyLoaded = $true; Sgdb-ResetState }
function Sgdb-Redact([string]$s) { $k = $script:SgdbKeyCache; if ($k -and $s) { $s = $s.Replace($k, '[key]') }; return $s }
function Art-Say([string]$m) { Write-LN ('Art: ' + (Sgdb-Redact $m)) }

# ---------------- request machinery
$script:SgdbQueue = New-Object System.Collections.ArrayList
$script:SgdbRun = New-Object System.Collections.ArrayList
$script:SgdbPool = $null
$script:SgdbNextApi = [datetime]::MinValue
$script:SgdbPausedUntil = [datetime]::MinValue
$script:SgdbOfflineUntil = [datetime]::MinValue
$script:SgdbKeyBad = $false
$script:SgdbSaid = @{}
$script:InSgdb = $false
$script:SgdbCount = @{ Api = 0; Image = 0 }       # requests actually sent (used by the tests)
function Sgdb-ResetState { $script:SgdbKeyBad = $false; $script:SgdbOfflineUntil = [datetime]::MinValue; $script:SgdbPausedUntil = [datetime]::MinValue; $script:SgdbSaid = @{} }
function Sgdb-SayOnce([string]$id, [string]$msg, [int]$secs = 120) {
    $now = Get-Date
    if ($script:SgdbSaid.ContainsKey($id) -and ($now - $script:SgdbSaid[$id]).TotalSeconds -lt $secs) { return }
    $script:SgdbSaid[$id] = $now
    Art-Say $msg
}
function Test-SgdbUrlAllowed([string]$u) {
    try { $x = [Uri]$u } catch { return $false }
    if ($x.Scheme -eq 'https') { return $true }
    if ($script:SgdbTestMode -and $x.Scheme -eq 'http' -and ($x.Host -eq '127.0.0.1' -or $x.Host -eq 'localhost')) { return $true }
    return $false
}
function New-SgdbResult([string]$kind, [string]$msg = '') { return @{ Ok = ($kind -eq 'ok'); Kind = $kind; Status = 0; Data = $null; File = $null; Error = $msg; RetryAfter = 0 } }
function Get-SgdbKindMessage([string]$kind) {
    switch ($kind) {
        'nokey' { return 'No SteamGridDB key is saved. Open MORE > SETTINGS > STEAMGRIDDB and enter your personal API key.' }
        'badkey' { return 'SteamGridDB did not accept the API key. Check that the whole key was copied from steamgriddb.com > Preferences > API, or enter it again.' }
        'ratelimit' { return 'SteamGridDB is limiting requests right now (rate limit). Wait a minute and try again.' }
        'offline' { return 'SteamGridDB cannot be reached (no internet?). Games keep their placeholders; try again later.' }
        'timeout' { return 'SteamGridDB did not answer in time. Try again later.' }
        'notfound' { return 'SteamGridDB has nothing for that.' }
        'toolarge' { return 'That picture is larger than the safety limit and was skipped.' }
        'badimage' { return 'That download was not a usable picture and was skipped.' }
        'server' { return 'SteamGridDB reported a server problem. Try again later.' }
        default { return 'SteamGridDB request failed.' }
    }
}

# runs inside a background runspace: one GET, size-limited, never throws. Returns @{ Ok; Status; Kind; Body; RetryAfter; Error }.
$script:SgdbWorker = {
    param([string]$Url, [string]$Key, [string]$Dest, [long]$MaxBytes, [int]$TimeoutMs, [bool]$IsImage)
    $r = @{ Ok = $false; Status = 0; Kind = ''; Body = $null; RetryAfter = 0; Error = '' }
    $resp = $null; $fs = $null
    try {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
        $q = [Net.HttpWebRequest]::Create($Url)
        $q.Method = 'GET'; $q.Timeout = $TimeoutMs; $q.ReadWriteTimeout = $TimeoutMs
        $q.UserAgent = 'PortableGameHub/1.2'
        if ($IsImage) { $q.Accept = 'image/png,image/jpeg,image/webp,*/*;q=0.5'; $q.AllowAutoRedirect = $true; $q.MaximumAutomaticRedirections = 3 }
        else { $q.Accept = 'application/json'; $q.AllowAutoRedirect = $false; if ($Key) { $q.Headers.Add('Authorization', 'Bearer ' + $Key) } }
        try { $resp = $q.GetResponse() }
        catch [Net.WebException] {
            $we = $_.Exception
            $resp = $we.Response
            if (-not $resp) { $r.Kind = $(if ($we.Status -eq [Net.WebExceptionStatus]::Timeout) { 'timeout' } else { 'net' }); $r.Error = $we.Status.ToString(); return $r }
            $r.Status = [int]$resp.StatusCode
            $ra = $resp.Headers['Retry-After']; if ($ra) { $n = 0; if ([int]::TryParse($ra, [ref]$n)) { $r.RetryAfter = $n } }
            try { $es = $resp.GetResponseStream(); $b = New-Object byte[] 4096; $n2 = $es.Read($b, 0, 4096); if ($n2 -gt 0) { $r.Body = [Text.Encoding]::UTF8.GetString($b, 0, $n2) } } catch {}
            $r.Kind = 'http'; return $r
        }
        $r.Status = [int]$resp.StatusCode
        if ($r.Status -lt 200 -or $r.Status -ge 300) { $r.Kind = 'http'; return $r }
        if ($resp.ContentLength -gt $MaxBytes) { $r.Kind = 'toolarge'; return $r }
        $in = $resp.GetResponseStream(); $buf = New-Object byte[] 65536; $total = 0L
        if ($IsImage) {
            $dir = [IO.Path]::GetDirectoryName($Dest); if ($dir) { [void][IO.Directory]::CreateDirectory($dir) }
            $part = $Dest + '.part'
            $fs = [IO.File]::Create($part); $first = $null
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                if ($null -eq $first) { $first = New-Object byte[] ([Math]::Min(16, $n)); [Array]::Copy($buf, $first, $first.Length) }
                $total += $n
                if ($total -gt $MaxBytes) { $r.Kind = 'toolarge'; break }
                $fs.Write($buf, 0, $n)
            }
            $fs.Close(); $fs = $null
            if ($r.Kind -eq 'toolarge') { try { [IO.File]::Delete($part) } catch {}; return $r }
            $okMagic = $false
            if ($first -and $first.Length -ge 4) {
                if ($first[0] -eq 0x89 -and $first[1] -eq 0x50 -and $first[2] -eq 0x4E -and $first[3] -eq 0x47) { $okMagic = $true }                 # PNG
                elseif ($first[0] -eq 0xFF -and $first[1] -eq 0xD8 -and $first[2] -eq 0xFF) { $okMagic = $true }                                      # JPEG
                elseif ($first.Length -ge 12 -and $first[0] -eq 0x52 -and $first[1] -eq 0x49 -and $first[2] -eq 0x46 -and $first[3] -eq 0x46 -and $first[8] -eq 0x57 -and $first[9] -eq 0x45 -and $first[10] -eq 0x42 -and $first[11] -eq 0x50) { $okMagic = $true }   # WebP
                elseif ($first[0] -eq 0 -and $first[1] -eq 0 -and $first[2] -eq 1 -and $first[3] -eq 0) { $okMagic = $true }                          # ICO
            }
            if (-not $okMagic -or $total -lt 16) { try { [IO.File]::Delete($part) } catch {}; $r.Kind = 'badimage'; return $r }
            if ([IO.File]::Exists($Dest)) { [IO.File]::Delete($Dest) }
            [IO.File]::Move($part, $Dest)
            $r.Ok = $true; $r.Kind = 'ok'
        } else {
            $ms = New-Object IO.MemoryStream
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $total += $n
                if ($total -gt $MaxBytes) { $r.Kind = 'toolarge'; break }
                $ms.Write($buf, 0, $n)
            }
            if ($r.Kind -eq 'toolarge') { return $r }
            $r.Body = [Text.Encoding]::UTF8.GetString($ms.ToArray())
            $r.Ok = $true; $r.Kind = 'ok'
        }
    } catch {
        $r.Error = $_.Exception.Message
        $r.Kind = $(if ($r.Error -match 'time') { 'timeout' } else { 'net' })
    } finally {
        if ($fs) { try { $fs.Close() } catch {} }
        if ($resp) { try { $resp.Close() } catch {} }
    }
    return $r
}

# Queue one request. $r keys: Path (API, begins with /) or Url + IsImage + Dest; OnDone (scriptblock taking $req,$res); Ctx; Front; IgnoreState.
function Sgdb-Enqueue([hashtable]$r) {
    if (-not $r.ContainsKey('IsImage')) { $r.IsImage = $false }
    $r.Done = $false; $r.Result = $null; $r.Retries = 0; $r.Cancelled = $false; $r.Pre = $null
    if (-not $r.IsImage) { $r.Url = $script:SgdbBase + $r.Path }
    if (-not $r.ContainsKey('Max') -or -not $r.Max) { $r.Max = $(if ($r.IsImage) { $script:SgdbMaxImage } else { $script:SgdbMaxJson }) }
    if (-not $r.IsImage) {
        if (-not (Get-SgdbKey)) { $r.Pre = New-SgdbResult 'nokey' }
        elseif (-not $r.IgnoreState -and $script:SgdbKeyBad) { $r.Pre = New-SgdbResult 'badkey' }
        elseif (-not $r.IgnoreState -and (Get-Date) -lt $script:SgdbOfflineUntil) { $r.Pre = New-SgdbResult 'offline' }
    }
    if (-not $r.Pre -and -not (Test-SgdbUrlAllowed $r.Url)) { $r.Pre = New-SgdbResult 'http' 'Only https addresses are accepted.' }
    if ($r.Front) { $script:SgdbQueue.Insert(0, $r) } else { [void]$script:SgdbQueue.Add($r) }
    return $r
}
function Sgdb-Complete($req, $res) {
    if ($req.Done) { return }
    $req.Done = $true; $req.Result = $res
    if ($req.Cancelled) { return }
    if ($req.OnDone) { try { & $req.OnDone $req $res } catch { try { Write-Console ('WARNING: art step failed: ' + (Sgdb-Redact $_.Exception.Message)) } catch {}; try { if ($req.Ctx -is [hashtable] -and $req.Ctx.ContainsKey('Folder')) { Art-Done $req.Ctx 'failed' 'internal error' } } catch {} } }
}
function Sgdb-FlushQueue([string]$kind) {
    foreach ($q in @($script:SgdbQueue)) { if (-not $q.IsImage -and -not $q.IgnoreState) { [void]$script:SgdbQueue.Remove($q); Sgdb-Complete $q (New-SgdbResult $kind) } }
}
# translate the worker's raw answer, apply the shared state rules (bad key, offline, rate limit)
function Sgdb-Finish($req, $w) {
    $res = New-SgdbResult 'net' 'No answer.'
    if ($w) {
        $res.Status = [int]$w.Status; $res.Error = Sgdb-Redact ([string]$w.Error); $res.RetryAfter = [int]$w.RetryAfter
        switch ([string]$w.Kind) {
            'ok' {
                if ($req.IsImage) { $res.Kind = 'ok'; $res.Ok = $true; $res.File = $req.Dest }
                else {
                    $o = $null
                    try { $o = $w.Body | ConvertFrom-Json } catch { $res.Kind = 'apierror'; $res.Error = 'The answer could not be read.' }
                    if ($o) {
                        if ($o.PSObject.Properties['success'] -and $o.success -eq $false) {
                            $em = ''; try { $em = (@($o.errors) -join ', ') } catch {}
                            $res.Kind = $(if ($em -match 'not found') { 'notfound' } else { 'apierror' }); $res.Error = $em
                        } else { $res.Kind = 'ok'; $res.Ok = $true; $res.Data = $(if ($o.PSObject.Properties['data']) { $o.data } else { $o }) }
                    }
                }
            }
            'http' {
                switch ($res.Status) {
                    { $_ -eq 401 -or $_ -eq 403 } { $res.Kind = $(if ($req.IsImage) { 'http' } else { 'badkey' }) }
                    404 { $res.Kind = 'notfound' }
                    429 { $res.Kind = 'ratelimit' }
                    { $_ -ge 500 } { $res.Kind = 'server' }
                    default { $res.Kind = 'http' }
                }
            }
            'toolarge' { $res.Kind = 'toolarge' }
            'badimage' { $res.Kind = 'badimage' }
            'timeout' { $res.Kind = 'timeout' }
            default { $res.Kind = 'offline' }
        }
    }
    if (-not $req.IsImage) { $script:SgdbNextApi = (Get-Date).AddMilliseconds($script:SgdbDelayMs) }
    switch ($res.Kind) {
        'ratelimit' {
            $wait = [Math]::Max(1, [Math]::Min(120, $(if ($res.RetryAfter -gt 0) { $res.RetryAfter } else { 15 })))
            if ($req.Retries -lt 4) {
                $req.Retries++; $script:SgdbPausedUntil = (Get-Date).AddSeconds($wait)
                Sgdb-SayOnce 'ratelimit' "SteamGridDB rate limit (HTTP 429): pausing $wait s, then carrying on." 30
                $script:SgdbQueue.Insert(0, $req); return
            }
            Art-CancelAll 'ratelimit'
        }
        'badkey' {
            if (-not $req.IgnoreState) { $script:SgdbKeyBad = $true; Sgdb-SayOnce 'badkey' ('WARNING: ' + (Get-SgdbKindMessage 'badkey')) 600; Sgdb-FlushQueue 'badkey'; Art-CancelAll 'badkey' }
        }
        'offline' {
            if (-not $req.IgnoreState) { $script:SgdbOfflineUntil = (Get-Date).AddSeconds(90); Sgdb-SayOnce 'offline' ('WARNING: ' + (Get-SgdbKindMessage 'offline')) 300; Sgdb-FlushQueue 'offline'; Art-CancelAll 'offline' }
        }
        'ok' { $script:SgdbOfflineUntil = [datetime]::MinValue }
    }
    Sgdb-Complete $req $res
}
function Sgdb-Pool {
    if (-not $script:SgdbPool) { $script:SgdbPool = [runspacefactory]::CreateRunspacePool(1, $script:SgdbMaxJobs); $script:SgdbPool.Open() }
    return $script:SgdbPool
}
function Sgdb-Active { return ($script:SgdbQueue.Count -gt 0 -or $script:SgdbRun.Count -gt 0 -or $script:ArtTasks.Count -gt 0 -or $script:ArtTodo.Count -gt 0) }
# called by the main timer and by every dialog timer: reaps finished jobs, starts queued ones (polite: one API call at a time, spaced), pumps the art tasks
function Step-Sgdb {
    if ($script:InSgdb) { return }
    if (-not (Sgdb-Active)) { return }
    $script:InSgdb = $true
    try {
        foreach ($j in @($script:SgdbRun)) {
            $age = ((Get-Date) - $j.Started).TotalMilliseconds
            if ($j.H.IsCompleted) {
                $raw = $null; $psErr = ''; try { $raw = @($j.PS.EndInvoke($j.H)) } catch { $psErr = $_.Exception.Message }
                try { if ($j.PS.HadErrors -and -not $psErr) { $psErr = ([string]($j.PS.Streams.Error | Select-Object -First 1)).Trim() } } catch {}
                try { $j.PS.Dispose() } catch {}
                [void]$script:SgdbRun.Remove($j)
                $w = $null; if ($raw -and $raw.Count -gt 0) { $w = $raw[$raw.Count - 1]; if ($w -is [psobject]) { $w = $w.psobject.BaseObject } }
                if (-not $w -and $psErr) { $w = @{ Ok = $false; Kind = 'net'; Status = 0; Error = $psErr; RetryAfter = 0 } }
                Sgdb-Finish $j.Req $w
            } elseif ($age -gt ($script:SgdbTimeoutMs * 2 + 5000)) {
                try { [void]$j.PS.BeginStop($null, $null) } catch {}
                [void]$script:SgdbRun.Remove($j)
                Sgdb-Finish $j.Req @{ Ok = $false; Kind = 'timeout'; Status = 0; Error = 'timed out' }
            }
        }
        foreach ($q in @($script:SgdbQueue)) { if ($q.Pre) { [void]$script:SgdbQueue.Remove($q); Sgdb-Complete $q $q.Pre } }
        $now = Get-Date; $guard = 0
        while ($script:SgdbRun.Count -lt $script:SgdbMaxJobs -and $script:SgdbQueue.Count -gt 0 -and $now -ge $script:SgdbPausedUntil -and $guard++ -lt 8) {
            $apiRunning = (@($script:SgdbRun | Where-Object { -not $_.Req.IsImage }).Count -gt 0)
            $pick = $null
            foreach ($q in $script:SgdbQueue) {
                if ($q.Cancelled) { $pick = $q; break }
                if ($q.IsImage) { $pick = $q; break }
                if (-not $apiRunning -and $now -ge $script:SgdbNextApi) { $pick = $q; break }
            }
            if (-not $pick) { break }
            [void]$script:SgdbQueue.Remove($pick)
            if ($pick.Cancelled) { $pick.Done = $true; continue }
            $ps = [powershell]::Create(); $ps.RunspacePool = (Sgdb-Pool)
            $key = $(if ($pick.IsImage) { '' } else { [string](Get-SgdbKey) })
            [void]$ps.AddScript($script:SgdbWorker.ToString()).AddArgument([string]$pick.Url).AddArgument($key).AddArgument([string]$pick.Dest).AddArgument([long]$pick.Max).AddArgument([int]$script:SgdbTimeoutMs).AddArgument([bool]$pick.IsImage)
            $h = $ps.BeginInvoke()
            if ($pick.IsImage) { $script:SgdbCount.Image++ } else { $script:SgdbCount.Api++ }
            [void]$script:SgdbRun.Add(@{ Req = $pick; PS = $ps; H = $h; Started = (Get-Date) })
        }
        Art-Pump
    } catch { } finally { $script:InSgdb = $false }
}
# for scripts and tests: pump until the condition is true or the time is up
function Wait-Sgdb([scriptblock]$cond, [int]$timeoutMs = 20000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) { Step-Sgdb; if (& $cond) { return $true }; Start-Sleep -Milliseconds 15 }
    return $false
}

# ---------------- title matching (confident matches only)
function Get-ArtKey([string]$s) {
    if (-not $s) { return '' }
    $s = $s.Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''
    $s = $s.ToLowerInvariant() -replace '[™®©]', '' -replace '&', ' and ' -replace "['’]", ''
    $s = $s -replace '[^a-z0-9]+', ' '
    $noise = @('edition', 'goty', 'deluxe', 'complete', 'ultimate', 'definitive', 'digital', 'portable')
    $t = @($s.Split(' ', [StringSplitOptions]::RemoveEmptyEntries) | Where-Object { $noise -notcontains $_ })
    if ($t.Count -gt 1 -and $t[0] -eq 'the') { $t = @($t | Select-Object -Skip 1) }
    return ($t -join ' ')
}
function Get-ArtSim([string]$a, [string]$b) {
    if ($a -eq $b) { return 1.0 }
    $x = $a.Replace(' ', ''); $y = $b.Replace(' ', '')
    if ($x.Length -lt 2 -or $y.Length -lt 2) { return 0.0 }
    $na = @($a.Split(' ') | Where-Object { $_ -match '^\d+$' }) -join ','; $nb = @($b.Split(' ') | Where-Object { $_ -match '^\d+$' }) -join ','
    if ($na -ne $nb) { return 0.0 }                                   # Borderlands 2 is not Borderlands 3
    $bg = @{}; for ($i = 0; $i -lt $x.Length - 1; $i++) { $k = $x.Substring($i, 2); if ($bg.ContainsKey($k)) { $bg[$k]++ } else { $bg[$k] = 1 } }
    $common = 0; for ($i = 0; $i -lt $y.Length - 1; $i++) { $k = $y.Substring($i, 2); if ($bg.ContainsKey($k) -and $bg[$k] -gt 0) { $common++; $bg[$k]-- } }
    return (2.0 * $common) / (($x.Length - 1) + ($y.Length - 1))
}
function Get-ArtSimplified([string]$name) {
    $s = $name -replace '[_]+', ' ' -replace '\s*[\(\[].*?[\)\]]', ''
    $s = ($s -split '\s+[-–:]\s+')[0]
    return (($s -replace '\s+', ' ').Trim())
}
# Decide among SteamGridDB search results. Returns @{ Status = match|none|ambiguous; Game; Why }.
function Select-ArtMatch([string]$name, $results) {
    $k = Get-ArtKey $name
    $list = @($results | Where-Object { $_ -and $_.name })
    if (-not $k -or $list.Count -eq 0) { return @{ Status = 'none'; Game = $null; Why = 'no results' } }
    $exact = @($list | Where-Object { (Get-ArtKey ([string]$_.name)) -eq $k })
    if ($exact.Count -ge 1) {
        $ids = @($exact | ForEach-Object { [string]$_.id } | Select-Object -Unique)
        if ($ids.Count -eq 1) { return @{ Status = 'match'; Game = $exact[0]; Why = 'exact title' } }
        $ver = @($exact | Where-Object { $_.verified -eq $true })
        if ($ver.Count -eq 1) { return @{ Status = 'match'; Game = $ver[0]; Why = 'exact title, verified entry' } }
        return @{ Status = 'ambiguous'; Game = $null; Why = 'several different games share this title' }
    }
    $sc = @($list | ForEach-Object { [pscustomobject]@{ G = $_; S = (Get-ArtSim $k (Get-ArtKey ([string]$_.name))) } } | Sort-Object S -Descending)
    $top = $sc[0].S; $second = $(if ($sc.Count -gt 1) { $sc[1].S } else { 0.0 })
    if ($top -ge 0.90 -and ($top - $second) -ge 0.15) { return @{ Status = 'match'; Game = $sc[0].G; Why = 'clearly dominant result' } }
    if ($top -lt 0.60) { return @{ Status = 'none'; Game = $null; Why = 'nothing similar enough' } }
    return @{ Status = 'ambiguous'; Game = $null; Why = 'similar titles but no clear winner' }
}
function Get-SteamAppId([string]$folder) {
    try {
        $files = @()
        if ([IO.Directory]::Exists($folder)) {
            $f = Join-Path $folder 'steam_appid.txt'; if ([IO.File]::Exists($f)) { $files += $f }
            foreach ($d in [IO.Directory]::GetDirectories($folder)) { $f = Join-Path $d 'steam_appid.txt'; if ([IO.File]::Exists($f)) { $files += $f } }
        }
        foreach ($f in $files) { $t = ([IO.File]::ReadAllText($f)).Trim(); if ($t -match '^\d{1,9}$' -and [int]$t -gt 0) { return [int]$t } }
    } catch {}
    return 0
}

# ---------------- choosing the best picture
function Get-ArtListPath([string]$type, [int]$gameId, [int]$attempt, [bool]$portrait) {
    $flags = 'nsfw=false&humor=false&epilepsy=false'
    $mimes = 'image/png,image/jpeg,image/webp'
    $seg = switch ($type) { 'grid' { 'grids' } 'hero' { 'heroes' } 'logo' { 'logos' } default { 'icons' } }
    if ($attempt -ge 1) { return "/$seg/game/$gameId`?$flags&types=static" }          # fallback: only the safety filters
    switch ($type) {
        'grid' { $d = $(if ($portrait) { '600x900,342x482,660x930' } else { '920x430,460x215' }); return "/grids/game/$gameId`?dimensions=$d&types=static&mimes=$mimes&$flags" }
        'hero' { return "/heroes/game/$gameId`?dimensions=1920x620,3840x1240,1600x650&types=static&mimes=$mimes&$flags" }
        'logo' { return "/logos/game/$gameId`?types=static&mimes=image/png,image/webp&$flags" }
        default { return "/icons/game/$gameId`?types=static&mimes=$mimes,image/vnd.microsoft.icon&$flags" }
    }
}
# Filters (again, client side) and ranks the picture list: no NSFW / humour / epilepsy / animated, preferred size first, then highest score.
function Select-ArtCandidates($items, [string]$type, [bool]$portrait) {
    $pref = @(switch ($type) {
        'grid' { $(if ($portrait) { @('600x900', '342x482', '660x930') } else { @('920x430', '460x215') }) }
        'hero' { @('1920x620', '3840x1240', '1600x650') }
        default { @() }
    })
    $out = @()
    foreach ($it in @($items)) {
        if (-not $it -or -not $it.url) { continue }
        if ($it.nsfw -eq $true -or $it.humor -eq $true -or $it.epilepsy -eq $true) { continue }
        if ([string]$it.url -match '(?i)\.(webm|gif|apng|mp4)(\?|$)') { continue }
        if ([string]$it.mime -match '(?i)webm|gif|mp4|apng') { continue }
        $w = 0; $h = 0; try { $w = [int]$it.width; $h = [int]$it.height } catch {}
        $dim = "$w`x$h"; $rank = [array]::IndexOf($pref, $dim); if ($rank -lt 0) { $rank = 99 }
        if ($type -eq 'grid' -and $rank -eq 99 -and $w -gt 0 -and $h -gt 0) { if (($h -gt $w) -ne $portrait) { $rank = 120 } }   # wrong orientation last
        if ($type -eq 'icon' -and $w -gt 0 -and $h -gt 0 -and [Math]::Abs($w - $h) -gt 8) { $rank = 120 }
        $sc = 0.0; try { $sc = [double]$it.score } catch {}
        $out += [pscustomobject]@{ Id = $it.id; Url = [string]$it.url; Thumb = [string]$it.thumb; Score = $sc; W = $w; H = $h; Rank = $rank }
    }
    return @($out | Sort-Object @{ Expression = { $_.Rank } }, @{ Expression = { $_.Score }; Descending = $true }, @{ Expression = { [string]$_.Id } })
}

# ---------------- importing a picture (local file or download): decoded, size-capped, stored as PNG under Covers, path recorded relative to the SSD
function Get-ArtField([string]$type) { switch ($type) { 'grid' { return 'Cover' } 'hero' { return 'Hero' } 'logo' { return 'Logo' } default { return 'IconArt' } } }
function Get-ArtFilePath([string]$name, [string]$type) {
    $suffix = switch ($type) { 'grid' { '' } 'hero' { '.hero' } 'logo' { '.logo' } default { '.icon' } }
    return (Join-Path (Get-CacheDir 'Covers') ((Safe-Name $name) + $suffix + '.png'))
}
function Import-ArtFile([string]$name, [string]$type, [string]$srcFile, [bool]$save = $true) {
    $maxW = switch ($type) { 'grid' { 640 } 'hero' { 1920 } 'logo' { 600 } default { 256 } }
    $fs = [IO.File]::OpenRead($srcFile)
    try {
        $dec = [System.Windows.Media.Imaging.BitmapDecoder]::Create($fs, [System.Windows.Media.Imaging.BitmapCreateOptions]::None, [System.Windows.Media.Imaging.BitmapCacheOption]::None)
        $fr = $dec.Frames[0]
        if ($fr.PixelWidth -lt 1 -or $fr.PixelHeight -lt 1 -or $fr.PixelWidth -gt 8192 -or $fr.PixelHeight -gt 8192) { throw "The picture size ($($fr.PixelWidth)x$($fr.PixelHeight)) is not accepted." }
        $ow = $fr.PixelWidth
    } finally { $fs.Close() }
    $bi = Read-Bitmap $srcFile $(if ($ow -gt $maxW) { $maxW } else { 0 })
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bi))
    $dst = Get-ArtFilePath $name $type
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst))
    $tmp = $dst + '.tmp'
    $o = [IO.File]::Create($tmp); try { $enc.Save($o) } finally { $o.Close() }
    [IO.File]::Copy($tmp, $dst, $true); [IO.File]::Delete($tmp)
    $e = Get-GameCfg $name $true
    $e[(Get-ArtField $type)] = (Ssd-Rel $dst)
    if ($save) { [void](Save-Config) }
    return $dst
}
function Set-ArtStatus([string]$name, [string]$status, [bool]$save = $true) {
    $e = Get-GameCfg $name $true
    if ($status) { $e['ArtStatus'] = $status; if ($status -eq 'ok' -or $status -eq 'reset') { if ($e.Contains('ArtTried')) { $e.Remove('ArtTried') } } else { $e['ArtTried'] = (Get-Date).ToUniversalTime().ToString('o') } }
    else { foreach ($k in 'ArtStatus', 'ArtTried') { if ($e.Contains($k)) { $e.Remove($k) } } }
    if ($save) { [void](Save-Config) }
}
function Reset-ArtDefault([string]$name) {
    $e = Get-GameCfg $name $false
    if ($e) { foreach ($k in 'Cover', 'Hero', 'Logo', 'IconArt', 'ArtSource', 'ArtExtrasPending') { if ($e.Contains($k)) { $e.Remove($k) } } }
    Set-ArtStatus $name 'reset' $false
    [void](Save-Config)
}
function Test-ArtHas([string]$name, [string]$type) {
    $v = Get-GameField $name (Get-ArtField $type) $null
    if (-not $v) { return $false }
    $p = Ssd-Abs ([string]$v); return ($p -and [IO.File]::Exists($p))
}
# an automatic match that was cut short (batch stopped, offline, ...) still owes its hero + logo: a later batch finishes that part
function Test-ArtExtrasPending([string]$name) {
    if (-not [bool](Get-Setting 'ArtExtras' $true)) { return $false }
    if (-not [bool](Get-GameField $name 'ArtExtrasPending' $false)) { return $false }
    return [bool]([string](Get-GameField $name 'ArtSource' '') -match 'game=\d+')
}
function Test-ArtNeeds([string]$name) {
    if (Test-ArtHas $name 'grid') { return (Test-ArtExtrasPending $name) }
    $st = [string](Get-GameField $name 'ArtStatus' '')
    if ($st -eq 'reset') { return $false }
    if ($st -in @('nomatch', 'ambiguous', 'noart')) {
        $t = ConvertTo-UtcStamp (Get-GameField $name 'ArtTried' $null)
        if ($t -and ((Get-Date).ToUniversalTime() - $t).TotalDays -lt $script:ArtRetryDays) { return $false }
    }
    return $true
}

# ---------------- automatic art (one task per game; steps are chained by the request callbacks, nothing blocks)
$script:ArtTasks = New-Object System.Collections.ArrayList
$script:ArtTodo = New-Object System.Collections.ArrayList
$script:ArtStats = @{ Total = 0; Done = 0; Added = 0; NoMatch = 0; NoArt = 0; Failed = 0; Skipped = 0 }
$script:ArtBatch = $false
function Get-ArtGameNames {
    $n = @()
    if ($script:AllGames -and @($script:AllGames).Count -gt 0) { $n = @($script:AllGames | ForEach-Object { $_.Name }) }
    elseif ([IO.Directory]::Exists($script:GamesRoot)) { $n = @(Get-ChildItem -LiteralPath $script:GamesRoot -Directory | Where-Object { $_.Name -notmatch '^(?i)Modrinth App$' } | Sort-Object Name | ForEach-Object { $_.Name }) }
    return $n
}
function Art-Queue([string]$name, [bool]$force) {
    foreach ($x in $script:ArtTodo) { if ($x.Name -eq $name) { return } }
    foreach ($x in $script:ArtTasks) { if ($x.Name -eq $name) { return } }
    [void]$script:ArtTodo.Add(@{ Name = $name; Force = $force })
}
# every game that has no art yet (and is not flagged); returns how many were queued
function Art-QueueMissing([bool]$verbose) {
    if (-not (Get-SgdbKey)) { if ($verbose) { Art-Say (Get-SgdbKindMessage 'nokey') }; return 0 }
    $n = 0
    foreach ($name in (Get-ArtGameNames)) { if (Test-ArtNeeds $name) { Art-Queue $name $false; $n++ } }
    if ($n -gt 0) {
        if (-not $script:ArtBatch) { $script:ArtStats = @{ Total = 0; Done = 0; Added = 0; NoMatch = 0; NoArt = 0; Failed = 0; Skipped = 0 }; $script:ArtBatch = $true }
        $script:ArtStats.Total += $n
        Art-Say "looking up $n game(s) without artwork on SteamGridDB in the background (the hub stays usable; progress is shown here)."
    } elseif ($verbose) { Art-Say 'every game already has art or was already checked.' }
    return $n
}
function Art-Pump {
    if ($script:ArtTodo.Count -gt 0 -and ($script:SgdbKeyBad -or (Get-Date) -lt $script:SgdbOfflineUntil)) { Art-CancelAll $(if ($script:SgdbKeyBad) { 'badkey' } else { 'offline' }); return }
    while ($script:ArtTasks.Count -lt $script:ArtMaxTasks -and $script:ArtTodo.Count -gt 0) {
        $it = $script:ArtTodo[0]; $script:ArtTodo.RemoveAt(0)
        $folder = Join-Path $script:GamesRoot $it.Name
        $t = @{ Name = $it.Name; Folder = $folder; Force = [bool]$it.Force; GameId = 0; GameName = ''; Why = ''; Cands = @(); CandIdx = 0; Types = @(); Type = 'grid'; Added = $false; Cancel = $false }
        [void]$script:ArtTasks.Add($t)
        try { Art-Begin $t } catch { Art-Done $t 'failed' $_.Exception.Message }
    }
}
function Art-CancelAll([string]$kind) {
    $had = ($script:ArtTodo.Count + $script:ArtTasks.Count)
    $script:ArtTodo.Clear()
    foreach ($t in @($script:ArtTasks)) { $t.Cancel = $true }
    if ($had -gt 0 -and $script:ArtBatch) { Art-Say ('batch stopped - ' + (Get-SgdbKindMessage $kind)) }
    $script:ArtBatch = $false
}
function Art-Begin($t) {
    if (-not (Get-SgdbKey)) { Art-Done $t 'failed' (Get-SgdbKindMessage 'nokey'); return }
    if (-not $t.Force -and (Test-ArtHas $t.Name 'grid')) {       # cached art is never downloaded again
        if ((Test-ArtExtrasPending $t.Name) -and ([string](Get-GameField $t.Name 'ArtSource' '') -match 'game=(\d+)')) { $t.GameId = [int]$Matches[1]; $t.GameName = 'earlier match'; $t.ExtrasOnly = $true; Art-Next $t; return }
        Art-Done $t 'skipped'; return
    }
    $sid = Get-SteamAppId $t.Folder
    if ($sid -gt 0) { $t.Steam = $sid; [void](Sgdb-Enqueue @{ Path = "/games/steam/$sid"; OnDone = ${function:Art-OnSteam}; Ctx = $t }); return }
    Art-Search $t $false
}
function Art-OnSteam($req, $res) {
    $t = $req.Ctx; if ($t.Cancel) { Art-Done $t 'failed' 'stopped'; return }
    if ($res.Ok -and $res.Data -and $res.Data.id) { $t.GameId = [int]$res.Data.id; $t.GameName = [string]$res.Data.name; $t.Why = "Steam app id $($t.Steam)"; Art-List $t 'grid' 0; return }
    if ($res.Kind -in @('badkey', 'offline', 'timeout', 'ratelimit', 'nokey')) { Art-Done $t 'failed' (Get-SgdbKindMessage $res.Kind); return }
    Art-Search $t $false
}
function Art-Search($t, [bool]$simplified) {
    $term = $(if ($simplified) { Get-ArtSimplified $t.Name } else { ($t.Name -replace '[_]+', ' ') })
    $term = ($term -replace '[/\\?#%]', ' ').Trim()
    if (-not $term) { Art-Done $t 'nomatch'; return }
    $t.Term = $term
    [void](Sgdb-Enqueue @{ Path = ('/search/autocomplete/' + [Uri]::EscapeDataString($term)); OnDone = ${function:Art-OnSearch}; Ctx = $t; Tag = $simplified })
}
function Art-OnSearch($req, $res) {
    $t = $req.Ctx; if ($t.Cancel) { Art-Done $t 'failed' 'stopped'; return }
    if (-not $res.Ok -and $res.Kind -ne 'notfound') { Art-Done $t 'failed' (Get-SgdbKindMessage $res.Kind); return }
    $data = $(if ($res.Ok) { @($res.Data) } else { @() })
    $m = Select-ArtMatch $t.Term $data
    if ($m.Status -eq 'match') { $t.GameId = [int]$m.Game.id; $t.GameName = [string]$m.Game.name; $t.Why = $m.Why; Art-List $t 'grid' 0; return }
    if (-not $req.Tag -and (Get-ArtSimplified $t.Name) -ne ($t.Name -replace '[_]+', ' ') -and (Get-ArtSimplified $t.Name)) { Art-Search $t $true; return }
    Art-Done $t $(if ($m.Status -eq 'ambiguous') { 'ambiguous' } else { 'nomatch' }) $m.Why
}
function Art-List($t, [string]$type, [int]$attempt) {
    $t.Type = $type
    $portrait = [bool](Get-TileDims).Portrait
    [void](Sgdb-Enqueue @{ Path = (Get-ArtListPath $type $t.GameId $attempt $portrait); OnDone = ${function:Art-OnList}; Ctx = $t; Tag = @{ Type = $type; Attempt = $attempt } })
}
function Art-OnList($req, $res) {
    $t = $req.Ctx; $type = $req.Tag.Type; $attempt = $req.Tag.Attempt
    if ($t.Cancel) { Art-Done $t 'failed' 'stopped'; return }
    if ($res.Ok) {
        $c = @(Select-ArtCandidates $res.Data $type ([bool](Get-TileDims).Portrait))
        if ($c.Count -eq 0 -and $attempt -eq 0) { Art-List $t $type 1; return }
        if ($c.Count -gt 0) { $t.Cands = $c; $t.CandIdx = 0; Art-Download $t; return }
    } elseif ($res.Kind -eq 'http' -and $res.Status -eq 400 -and $attempt -eq 0) { Art-List $t $type 1; return }
    elseif ($res.Kind -in @('badkey', 'offline', 'timeout', 'ratelimit', 'nokey', 'server')) { if ($type -eq 'grid') { Art-Done $t 'failed' (Get-SgdbKindMessage $res.Kind); return } else { $t.ExtrasFailed = $true; Art-Next $t; return } }
    if ($type -eq 'grid') { Art-Done $t 'noart' ("matched '" + $t.GameName + "' but it has no suitable grid"); return }
    Art-Next $t
}
function Art-Download($t) {
    $type = $t.Type
    while ($t.CandIdx -lt [Math]::Min(3, @($t.Cands).Count)) {
        $c = $t.Cands[$t.CandIdx]
        if (Test-SgdbUrlAllowed $c.Url) {
            $dest = Join-Path (Get-CacheDir 'Cache\art-tmp') ([guid]::NewGuid().ToString('N') + '.bin')
            [void](Sgdb-Enqueue @{ Url = $c.Url; IsImage = $true; Dest = $dest; OnDone = ${function:Art-OnImage}; Ctx = $t })
            return
        }
        $t.CandIdx++
    }
    if ($type -eq 'grid') { Art-Done $t 'failed' 'no usable picture address' } else { Art-Next $t }
}
function Art-OnImage($req, $res) {
    $t = $req.Ctx; $type = $t.Type
    if ($t.Cancel) { try { if ($res.File) { [IO.File]::Delete($res.File) } } catch {}; Art-Done $t 'failed' 'stopped'; return }
    if ($res.Ok) {
        try {
            [void](Import-ArtFile $t.Name $type $res.File $false)
            if ($type -eq 'grid') { $t.Added = $true; $e = Get-GameCfg $t.Name $true; $e['ArtSource'] = "steamgriddb:game=$($t.GameId);image=$($t.Cands[$t.CandIdx].Id)"; if ([bool](Get-Setting 'ArtExtras' $true)) { $e['ArtExtrasPending'] = $true } }
            try { [IO.File]::Delete($res.File) } catch {}
            Art-Next $t; return
        } catch { try { [IO.File]::Delete($res.File) } catch {}; $res = New-SgdbResult 'badimage' $_.Exception.Message }
    }
    if ($res.Kind -in @('toolarge', 'badimage', 'http', 'notfound')) { $t.CandIdx++; Art-Download $t; return }     # try the next best picture
    if ($type -eq 'grid') { Art-Done $t 'failed' (Get-SgdbKindMessage $res.Kind) } else { if ($res.Kind -in @('badkey', 'offline', 'timeout', 'ratelimit', 'nokey', 'server')) { $t.ExtrasFailed = $true }; Art-Next $t }
}
function Art-Next($t) {
    if ($t.Type -eq 'grid') { $t.Types = $(if ([bool](Get-Setting 'ArtExtras' $true)) { @('hero', 'logo') } else { @() }) }
    while (@($t.Types).Count -gt 0) {
        $nx = $t.Types[0]; $t.Types = @($t.Types | Select-Object -Skip 1)
        if (-not $t.Force -and (Test-ArtHas $t.Name $nx)) { continue }
        Art-List $t $nx 0; return
    }
    # extras loop finished: the hero / logo are no longer owed unless a network problem cut it short
    if (-not $t.ExtrasFailed -and [bool](Get-Setting 'ArtExtras' $true)) { $e = Get-GameCfg $t.Name $false; if ($e -and $e.Contains('ArtExtrasPending')) { $e.Remove('ArtExtrasPending') } }
    Art-Done $t $(if ($t.Added) { 'added' } elseif ($t.ExtrasOnly) { 'extras' } else { 'failed' }) ''
}
function Art-Done($t, [string]$outcome, [string]$why = '') {
    if ($t.Finished) { return }
    $t.Finished = $true
    [void]$script:ArtTasks.Remove($t)
    $n = $t.Name
    try {
        switch ($outcome) {
            'added' { Set-ArtStatus $n 'ok' $false; [void](Save-Config); $script:ArtStats.Added++; $script:LibDirty = $true; Art-Say "$n - art added ('$($t.GameName)' on SteamGridDB, matched by $($t.Why))." }
            'nomatch' { Set-ArtStatus $n 'nomatch'; $script:ArtStats.NoMatch++; $script:LibDirty = $true; Art-Say "$n - not matched ($why); left without art, flagged ART NOT MATCHED. Use OPTIONS > ART to pick it yourself." }
            'ambiguous' { Set-ArtStatus $n 'ambiguous'; $script:ArtStats.NoMatch++; $script:LibDirty = $true; Art-Say "$n - not matched ($why); not guessing. Use OPTIONS > ART to pick it yourself." }
            'noart' { Set-ArtStatus $n 'noart'; $script:ArtStats.NoArt++; $script:LibDirty = $true; Art-Say "$n - $why." }
            'extras' { [void](Save-Config); $script:ArtStats.Skipped++; $script:LibDirty = $true; Art-Say "$n - hero / logo added to the art found earlier." }
            'skipped' { $script:ArtStats.Skipped++ }
            default { $script:ArtStats.Failed++; if ($why -ne 'stopped') { Art-Say "WARNING: $n - could not fetch art: $why" } }
        }
    } catch { try { Write-Console ('WARNING: art bookkeeping failed: ' + (Sgdb-Redact $_.Exception.Message)) } catch {} }
    $script:ArtStats.Done++
    $script:LastArtOutcome = @{ Name = $n; Outcome = $outcome }
    if ($script:ArtBatch -and $script:ArtTodo.Count -eq 0 -and $script:ArtTasks.Count -eq 0) {
        $s = $script:ArtStats; $script:ArtBatch = $false
        Art-Say "finished: $($s.Added) added, $($s.NoMatch) not matched, $($s.NoArt) without suitable art, $($s.Failed) failed, $($s.Skipped) already had art."
    } elseif ($script:ArtBatch -and ($script:ArtStats.Done % 5 -eq 0)) { Art-Say "progress $($script:ArtStats.Done) / $($script:ArtStats.Total)..." }
}
$script:ArtStartDone = $false
function Step-ArtAuto {
    if ($script:ArtStartDone -or $script:TickN -lt 55) { return }
    $script:ArtStartDone = $true
    if ([bool](Get-Setting 'AutoArt' $true) -and (Get-SgdbKey)) { [void](Art-QueueMissing $false) }
    try { $d = Get-CacheDir 'Cache\art-tmp'; if ([IO.Directory]::Exists($d)) { foreach ($f in [IO.Directory]::GetFiles($d)) { if (([datetime]::Now - [IO.File]::GetLastWriteTime($f)).TotalHours -gt 12) { [IO.File]::Delete($f) } } } } catch {}
}
# REFRESH ART for one game: look it up again and replace its grid / hero / logo with SteamGridDB's best
function Art-Refresh([string]$name) {
    if (-not (Get-SgdbKey)) { Set-Footer 'No SteamGridDB key saved (MORE > SETTINGS > STEAMGRIDDB).'; Art-Say (Get-SgdbKindMessage 'nokey'); return $false }
    $script:SgdbKeyBad = $false
    Set-ArtStatus $name '' $true
    if (-not $script:ArtBatch) { $script:ArtStats = @{ Total = 0; Done = 0; Added = 0; NoMatch = 0; NoArt = 0; Failed = 0; Skipped = 0 }; $script:ArtBatch = $true }
    $script:ArtStats.Total++
    Art-Queue $name $true
    Art-Say "refreshing the art for $name..."
    return $true
}

# ---------------- details bar: hero (faded background) and logo of the selected game, applied a moment after the selection settles
$script:DetailWant = $null; $script:DetailAt = [datetime]::MinValue
$script:DetailImgCache = @{}
function Get-DetailImage([string]$path, [int]$width) {
    $stamp = 0; try { $stamp = [IO.File]::GetLastWriteTimeUtc($path).Ticks } catch {}
    $k = "$path|$width|$stamp"
    if ($script:DetailImgCache.ContainsKey($k)) { return $script:DetailImgCache[$k] }
    if ($script:DetailImgCache.Count -gt 40) { $script:DetailImgCache.Clear() }
    $bi = $null; try { $bi = (Read-Bitmap $path $width).psobject.BaseObject } catch {}
    $script:DetailImgCache[$k] = $bi
    return $bi
}
function Step-DetailArt {
    if (-not $script:DetailWant -or -not $script:BarHeroBorder) { return }
    if (((Get-Date) - $script:DetailAt).TotalMilliseconds -lt 220) { return }
    $g = $script:DetailWant; $script:DetailWant = $null
    $hero = $null; $logo = $null
    if ($g.HeroPath -and [IO.File]::Exists($g.HeroPath)) { $hero = Get-DetailImage $g.HeroPath 1100 }
    if ($g.LogoPath -and [IO.File]::Exists($g.LogoPath)) { $logo = Get-DetailImage $g.LogoPath 360 }
    if ($hero) { $b = New-Object System.Windows.Media.ImageBrush($hero); $b.Stretch = 'UniformToFill'; $b.AlignmentY = 'Center'; $b.Opacity = 0.32; $script:BarHeroBorder.Background = $b } else { $script:BarHeroBorder.Background = $null }
    if ($logo) { $script:BarLogo.Source = $logo; $script:BarLogo.Visibility = 'Visible' } else { $script:BarLogo.Source = $null; $script:BarLogo.Visibility = 'Collapsed' }
}

# ---------------- a small "please wait" dialog for one request (B stops waiting)
function Show-SgdbWait([string]$title, [string]$text, $req) {
    $c = New-DlgCtx $title '#C9A0FF' 'Press {B} to stop waiting.'
    $c.DMsg.Text = $text
    $c.State.Req = $req
    $c.OnEvent = { param($ctx, $ev) if ($ev -eq 'B') { $ctx.State.Req.Cancelled = $true; Dlg-Close $ctx $null } }
    $c.OnTick = { param($ctx) if ($ctx.State.Req.Done) { Dlg-Close $ctx $ctx.State.Req.Result } }
    [void](Show-PadModal $c)
    if ($req.Done) { return $req.Result }
    return $null
}
function Test-SgdbKeyNow {
    if (-not (Get-SgdbKey)) { Show-PadInfo (Get-SgdbKindMessage 'nokey') 'SteamGridDB key' '#FFCB6B'; return }
    $req = Sgdb-Enqueue @{ Path = '/search/autocomplete/portal'; IgnoreState = $true; Front = $true }
    $res = Show-SgdbWait 'Testing the key' 'Asking SteamGridDB... this takes a moment.' $req
    if (-not $res) { return }
    if ($res.Ok) { Sgdb-ResetState; Show-PadInfo 'The key works. SteamGridDB accepted it.' 'SteamGridDB key' '#7FE3A8'; return }
    if ($res.Kind -eq 'badkey') { $script:SgdbKeyBad = $true }
    Show-PadInfo ((Get-SgdbKindMessage $res.Kind) + $(if ($res.Status) { "`r`n(HTTP $($res.Status))" } else { '' })) 'SteamGridDB key' '#FF8585'
}
function Art-StartBatch {
    if (-not (Get-SgdbKey)) { Show-PadInfo (Get-SgdbKindMessage 'nokey') 'SteamGridDB' '#FFCB6B'; return }
    Sgdb-ResetState
    $n = Art-QueueMissing $true
    Set-Footer $(if ($n -gt 0) { "Fetching art for $n game(s) in the background - progress is shown in CONSOLE." } else { 'Every game already has art, or was checked recently.' })
}
function Show-SgdbSettings {
    $i = 0
    while ($true) {
        $k = Get-SgdbKey
        $on = [bool](Get-Setting 'AutoArt' $true); $ex = [bool](Get-Setting 'ArtExtras' $true); $shape = [string](Get-Setting 'TileShape' 'Portrait')
        $rows = @($(if ($k) { "API KEY:   saved on this drive ($($k.Length) characters, hidden)   -   $(Glyph 'A') to change it" } else { "API KEY:   not set   -   $(Glyph 'A') to enter it" }),
                  'TEST KEY',
                  "AUTOMATIC ART FOR GAMES WITHOUT ART:   $(if ($on) { 'ON' } else { 'OFF' })",
                  "ALSO FETCH HERO + LOGO FOR THE DETAILS BAR:   $(if ($ex) { 'ON' } else { 'OFF' })",
                  "TILE SHAPE:   $($shape.ToUpper())   (portrait posters or wide tiles)",
                  'FETCH MISSING ART FOR ALL GAMES',
                  'REMOVE THE KEY FROM THIS DRIVE',
                  'BACK')
        $txt = "Artwork comes from SteamGridDB (steamgriddb.com) with YOUR personal API key (steamgriddb.com > Preferences > API). The key is kept in 'Portable System\steamgriddb.key' on this drive; it is personal - do not share the drive's Portable System folder with it inside. It is never written to the CONSOLE, logs or history. Artwork belongs to its creators and publishers."
        $i = Show-PadMenu 'SteamGridDB' $txt $rows '#C9A0FF' $i
        if ($i -lt 0 -or $i -eq 7) { break }
        switch ($i) {
            0 {
                $v = Show-PadKeyboard 'SteamGridDB API key' '' "Type the key with the controller, or paste it with Ctrl+V. It is shown as dots. $(Glyph 'B') cancels." $true $true $true
                if ($v) {
                    if (Set-SgdbKey $v) { if (Ask-YesNo 'The key was saved on this drive. Test it now?' 'SteamGridDB key') { Test-SgdbKeyNow } }
                    else { Show-PadInfo 'That does not look like a SteamGridDB API key (letters and digits only, 8 to 128 characters). Nothing was saved.' 'SteamGridDB key' '#FFCB6B' }
                }
            }
            1 { Test-SgdbKeyNow }
            2 { Set-Setting 'AutoArt' (-not $on) }
            3 { Set-Setting 'ArtExtras' (-not $ex) }
            4 { Set-Setting 'TileShape' $(if ($shape -eq 'Landscape') { 'Portrait' } else { 'Landscape' }); Apply-TileSize; Refresh-Library }
            5 { Art-StartBatch }
            6 { if (Ask-YesNo 'Remove the SteamGridDB key from this drive? Pictures already downloaded stay.' 'SteamGridDB key') { Remove-SgdbKey; Art-CancelAll 'nokey' } }
        }
    }
}

# ---------------- the ART screen (OPTIONS > ART): search SteamGridDB, pick a game, browse its pictures, apply; or a local file; or back to the EXE icon
$script:ArtTypes = @('grid', 'hero', 'logo', 'icon')
$script:ArtTypeLabel = @{ grid = 'GRID  (the tile picture)'; hero = 'HERO  (faded background of the details bar)'; logo = 'LOGO  (shown in the details bar)'; icon = 'ICON  (small tile picture)' }
$script:PvXaml = @'
<ListBox xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
         Background="Transparent" BorderThickness="0" MaxHeight="500" Foreground="#FFFFFF" ScrollViewer.HorizontalScrollBarVisibility="Disabled" ScrollViewer.VerticalScrollBarVisibility="Auto">
  <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
  <ListBox.ItemContainerStyle>
    <Style TargetType="ListBoxItem">
      <Setter Property="Margin" Value="6"/><Setter Property="Padding" Value="0"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ListBoxItem">
          <Border x:Name="Bd" Background="#141D33" BorderBrush="#26365A" BorderThickness="4" CornerRadius="10" Padding="4"><ContentPresenter/></Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="#3F5A92"/></Trigger>
            <Trigger Property="IsSelected" Value="True"><Setter TargetName="Bd" Property="Background" Value="#1B4C94"/><Setter TargetName="Bd" Property="BorderBrush" Value="#FFE680"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
  </ListBox.ItemContainerStyle>
</ListBox>
'@
function Art-UiHint($c) {
    $c.DHint.Text = Expand-Glyphs $(if ($c.State.Stage -eq 'browse') { 'D-PAD / STICK  MOVE      {A}  USE THIS ART      {LB} / {RB}  TYPE      {B}  BACK TO THE RESULTS' } else { 'D-PAD / STICK  MOVE      {A}  CHOOSE      {LB} / {RB}  TYPE      {B}  CLOSE' })
}
function Art-UiCurrent([string]$name, [string]$type) {
    if (-not (Test-ArtHas $name $type)) { return 'none (default)' }
    $src = [string](Get-GameField $name 'ArtSource' '')
    if ($type -eq 'grid' -and $src -like 'steamgriddb:*') { return 'set (from SteamGridDB)' }
    return 'set'
}
function Art-UiRows($c) {
    $st = $c.State; $lb = $c.DList; $keep = $lb.SelectedIndex
    $lb.Items.Clear(); $st.Rows = @()
    $add = { param([string]$text, [string]$kind, $data) $li = New-Object System.Windows.Controls.ListBoxItem; $li.Content = $text; [void]$lb.Items.Add($li); $st.Rows += , @{ Kind = $kind; Data = $data } }
    & $add "SEARCH TERM:   $($st.Term)      ($(Glyph 'A') to change it)" 'term' $null
    & $add "TYPE:   $($script:ArtTypeLabel[$st.Type])      ($(Glyph 'LB') / $(Glyph 'RB') or $(Glyph 'A') to change)" 'type' $null
    if ($st.Searching) { & $add '   Searching SteamGridDB...' 'wait' $null }
    elseif ($st.Searched -and @($st.Results).Count -eq 0) { & $add '   (no games found - change the search term)' 'none' $null }
    else { foreach ($r in @($st.Results)) { & $add ("   " + [string]$r.name + $(if ($r.verified -eq $true) { '      (verified)' } else { '' })) 'result' $r } }
    & $add 'CHOOSE FROM A LOCAL FILE...' 'file' $null
    & $add 'RESET TO DEFAULT  (back to the EXE icon, removes all custom art)' 'reset' $null
    & $add 'CLOSE' 'close' $null
    $first = 2; $lb.SelectedIndex = $(if ($keep -ge 0 -and $keep -lt $lb.Items.Count) { $keep } elseif (@($st.Results).Count -gt 0) { $first } else { 0 })
    $c.DMsg.Text = "Current $($st.Type) art for this game: $(Art-UiCurrent $st.Name $st.Type)." + $(if ($st.Msg) { "`r`n" + $st.Msg } else { "`r`nChoose the game on SteamGridDB, then pick its picture." })
    try { $lb.ScrollIntoView($lb.SelectedItem) } catch {}
}
function Art-UiStartSearch($c) {
    $st = $c.State
    if ($st.SearchReq) { $st.SearchReq.Cancelled = $true }
    $st.Searching = $true; $st.Searched = $false; $st.Results = @(); $st.Msg = ''
    $term = ($st.Term -replace '[/\\?#%]', ' ').Trim()
    if (-not $term) { $st.Searching = $false; $st.Searched = $true; Art-UiRows $c; return }
    $st.SearchReq = Sgdb-Enqueue @{ Path = ('/search/autocomplete/' + [Uri]::EscapeDataString($term)); Front = $true; IgnoreState = $true; OnDone = ${function:Art-UiOnSearch}; Ctx = $c }
    Art-UiRows $c
}
function Art-UiOnSearch($req, $res) {
    $c = $req.Ctx; if ($c.Closed) { return }
    $st = $c.State; $st.Searching = $false; $st.Searched = $true
    if ($res.Ok) { $st.Results = @(@($res.Data) | Select-Object -First 15); $st.Msg = '' }
    elseif ($res.Kind -eq 'notfound') { $st.Results = @(); $st.Msg = '' }
    else { $st.Results = @(); $st.Msg = Get-SgdbKindMessage $res.Kind }
    if ($st.Stage -eq 'main') { Art-UiRows $c }
}
function Art-UiPreviewSize([string]$type) {
    switch ($type) {
        'grid' { if ([bool](Get-TileDims).Portrait) { return @(150, 225) } else { return @(230, 108) } }
        'hero' { return @(330, 106) } 'logo' { return @(240, 120) } default { return @(120, 120) }
    }
}
function Art-UiBrowse($c, $game) {
    $st = $c.State
    $st.Stage = 'browse'; $st.Game = $game; $st.Token = [guid]::NewGuid().ToString('N'); $st.Applying = $false
    $pv = [Windows.Markup.XamlReader]::Parse($script:PvXaml)
    $st.PV = $pv
    $pv.Add_MouseDoubleClick({ param($s, $e) try { $w = [System.Windows.Window]::GetWindow($s); if ($w -and $s.SelectedItem) { Art-UiApply $w.Tag } } catch {} })
    $c.DList.Visibility = 'Collapsed'; $c.DRows.Children.Clear(); [void]$c.DRows.Children.Add($pv); $c.DRows.Visibility = 'Visible'
    $c.DMsg.Text = "Loading $($st.Type) pictures for '$($game.name)'..."
    Art-UiHint $c
    Art-UiList $c 0
}
function Art-UiList($c, [int]$attempt) {
    $st = $c.State
    [void](Sgdb-Enqueue @{ Path = (Get-ArtListPath $st.Type ([int]$st.Game.id) $attempt ([bool](Get-TileDims).Portrait)); Front = $true; IgnoreState = $true; OnDone = ${function:Art-UiOnList}; Ctx = $c; Tag = @{ Attempt = $attempt; Token = $st.Token; Type = $st.Type } })
}
function Art-UiOnList($req, $res) {
    $c = $req.Ctx; if ($c.Closed) { return }
    $st = $c.State; if ($st.Stage -ne 'browse' -or $st.Token -ne $req.Tag.Token) { return }
    $type = $req.Tag.Type; $att = $req.Tag.Attempt
    $cands = @()
    if ($res.Ok) { $cands = @(Select-ArtCandidates $res.Data $type ([bool](Get-TileDims).Portrait) | Select-Object -First 24) }
    elseif ($res.Kind -eq 'http' -and $res.Status -eq 400 -and $att -eq 0) { Art-UiList $c 1; return }
    elseif ($res.Kind -ne 'notfound') { $c.DMsg.Text = Get-SgdbKindMessage $res.Kind; return }
    if ($cands.Count -eq 0 -and $att -eq 0 -and $res.Ok) { Art-UiList $c 1; return }
    if ($cands.Count -eq 0) { $c.DMsg.Text = "SteamGridDB has no suitable $type pictures for '$($st.Game.name)'.   $(Glyph 'B') goes back."; return }
    $c.DMsg.Text = "'$($st.Game.name)' - $($cands.Count) $type picture(s), best first. Pictures appear as they download."
    $sz = Art-UiPreviewSize $type
    $bc = New-Object System.Windows.Media.BrushConverter
    $pv = $st.PV
    foreach ($cd in $cands) {
        $li = New-Object System.Windows.Controls.ListBoxItem; $li.Tag = $cd
        $g = New-Object System.Windows.Controls.Grid; $g.Width = $sz[0]; $g.Height = $sz[1]
        $g.Background = $bc.ConvertFromString('#0A0F1C')
        $img = New-Object System.Windows.Controls.Image; $img.Stretch = $(if ($type -eq 'logo' -or $type -eq 'icon') { 'Uniform' } else { 'UniformToFill' })
        $cap = New-Object System.Windows.Controls.Border; $cap.Background = $bc.ConvertFromString('#B0000000'); $cap.VerticalAlignment = 'Bottom'; $cap.Padding = (New-Object System.Windows.Thickness(6, 1, 6, 1))
        $tb = New-Object System.Windows.Controls.TextBlock; $tb.FontSize = 13; $tb.Foreground = $bc.ConvertFromString('#DCE6F7'); $tb.Text = ("score " + [int]$cd.Score + $(if ($cd.W) { "   $($cd.W)x$($cd.H)" } else { '' })); $cap.Child = $tb
        [void]$g.Children.Add($img); [void]$g.Children.Add($cap)
        $li.Content = $g; [void]$pv.Items.Add($li)
        $url = $(if ($cd.Thumb -and (Test-SgdbUrlAllowed $cd.Thumb)) { $cd.Thumb } else { $cd.Url })
        if (Test-SgdbUrlAllowed $url) {
            $dest = Join-Path (Get-CacheDir 'Cache\art-tmp') ('thumb-' + [guid]::NewGuid().ToString('N') + '.bin')
            [void](Sgdb-Enqueue @{ Url = $url; IsImage = $true; Dest = $dest; Max = 3145728; OnDone = ${function:Art-UiOnThumb}; Ctx = @{ C = $c; Img = $img; Token = $st.Token } })
        }
    }
    if ($pv.Items.Count -gt 0) { $pv.SelectedIndex = 0 }
}
function Art-UiOnThumb($req, $res) {
    $x = $req.Ctx; $c = $x.C
    try {
        if ($res.Ok -and -not $c.Closed -and $c.State.Stage -eq 'browse' -and $c.State.Token -eq $x.Token) { $x.Img.Source = (Read-Bitmap $res.File 400).psobject.BaseObject }
    } catch {}
    try { if ($res.File) { [IO.File]::Delete($res.File) } } catch {}
}
function Art-UiApply($c) {
    $st = $c.State
    if ($st.Applying -or -not $st.PV -or -not $st.PV.SelectedItem) { return }
    $cd = $st.PV.SelectedItem.Tag
    if (-not (Test-SgdbUrlAllowed $cd.Url)) { $c.DMsg.Text = 'That picture address is not accepted.'; return }
    $st.Applying = $true; $c.DMsg.Text = 'Downloading the picture...'
    $dest = Join-Path (Get-CacheDir 'Cache\art-tmp') ([guid]::NewGuid().ToString('N') + '.bin')
    [void](Sgdb-Enqueue @{ Url = $cd.Url; IsImage = $true; Dest = $dest; Front = $true; OnDone = ${function:Art-UiOnApply}; Ctx = @{ C = $c; Cand = $cd; Type = $st.Type; GameId = [int]$st.Game.id } })
}
function Art-UiOnApply($req, $res) {
    $x = $req.Ctx; $c = $x.C; $st = $c.State
    try {
        if ($c.Closed) { return }
        $st.Applying = $false
        if (-not $res.Ok) { $c.DMsg.Text = (Get-SgdbKindMessage $res.Kind) + "   Pick another picture or press $(Glyph 'B')."; return }
        [void](Import-ArtFile $st.Name $x.Type $res.File $false)
        if ($x.Type -eq 'grid') { $e = Get-GameCfg $st.Name $true; $e['ArtSource'] = "steamgriddb:game=$($x.GameId);image=$($x.Cand.Id)" }
        Set-ArtStatus $st.Name 'ok' $false
        [void](Save-Config)
        Refresh-Library
        Write-LN "Art: $($st.Name) - $($x.Type) art set from SteamGridDB."
        Art-UiBackToMain $c "Applied: $($x.Type.ToUpper()) art was set from SteamGridDB."
    } catch { try { $st.Applying = $false; $c.DMsg.Text = 'That picture could not be used: ' + (Sgdb-Redact $_.Exception.Message) } catch {} }
    finally { try { if ($res.File) { [IO.File]::Delete($res.File) } } catch {} }
}
function Art-UiBackToMain($c, [string]$msg) {
    $st = $c.State
    $st.Stage = 'main'; $st.Token = ''; $st.PV = $null; $st.Msg = $msg
    $c.DRows.Children.Clear(); $c.DRows.Visibility = 'Collapsed'; $c.DList.Visibility = 'Visible'
    Art-UiHint $c; Art-UiRows $c
    try { [void]$c.DList.Focus() } catch {}
}
function Art-UiCycleType($c, [int]$d) {
    $st = $c.State; $i = [array]::IndexOf($script:ArtTypes, $st.Type)
    $st.Type = $script:ArtTypes[(($i + $d) % 4 + 4) % 4]
    if ($st.Stage -eq 'browse') { $st.PV.Items.Clear(); $st.Token = [guid]::NewGuid().ToString('N'); $c.DMsg.Text = "Loading $($st.Type) pictures..."; Art-UiList $c 0 } else { Art-UiRows $c }
}
function Dlg-ArtEvent($c, [string]$ev) {
    $st = $c.State
    if ($st.Stage -eq 'browse') {
        $pv = $st.PV; $n = $pv.Items.Count
        switch ($ev) {
            { $_ -in @('Up', 'Down', 'Left', 'Right') } {
                if ($n -gt 0) {
                    $first = $pv.ItemContainerGenerator.ContainerFromIndex(0)
                    $cols = $(if ($first -and $first.ActualWidth -gt 0) { [Math]::Max(1, [int][Math]::Floor(($pv.ActualWidth - 24) / ($first.ActualWidth + 12))) } else { 4 })
                    $t = Get-GridTarget ([Math]::Max(0, $pv.SelectedIndex)) $n $cols $ev
                    if ($t -ge 0) { $pv.SelectedIndex = $t; try { $pv.ScrollIntoView($pv.SelectedItem) } catch {} }
                }
            }
            'LB' { Art-UiCycleType $c -1 } 'RB' { Art-UiCycleType $c 1 }
            'A' { Art-UiApply $c }
            'B' { Art-UiBackToMain $c '' }
        }
        return
    }
    $lb = $c.DList; $nn = $lb.Items.Count
    switch ($ev) {
        'Up' { if ($lb.SelectedIndex -gt 0) { $lb.SelectedIndex-- } }
        'Down' { if ($lb.SelectedIndex -lt $nn - 1) { $lb.SelectedIndex++ } }
        'LB' { Art-UiCycleType $c -1 } 'RB' { Art-UiCycleType $c 1 }
        'B' { Dlg-Close $c $null }
        'A' {
            $row = $st.Rows[[Math]::Max(0, $lb.SelectedIndex)]
            switch ($row.Kind) {
                'term' { $t = Show-PadKeyboard 'Search SteamGridDB' $st.Term "Type the game's name as SteamGridDB knows it. $(Glyph 'A') types, OK searches." $true $false; if ($t) { $st.Term = $t; Art-UiStartSearch $c } }
                'type' { Art-UiCycleType $c 1 }
                'result' { Art-UiBrowse $c $row.Data }
                'file' {
                    $p = Show-PadBrowser 'image' "Choose a $($st.Type) picture for $($st.Name)" $null $null
                    if ($p) {
                        try {
                            [void](Import-ArtFile $st.Name $st.Type $p $false)
                            if ($st.Type -eq 'grid') { $e = Get-GameCfg $st.Name $true; $e['ArtSource'] = 'file' }
                            Set-ArtStatus $st.Name 'ok' $false; [void](Save-Config); Refresh-Library
                            Write-LN "Art: $($st.Name) - $($st.Type) art set from a local file."
                            $st.Msg = "Applied: $($st.Type.ToUpper()) art was set from your file."
                        } catch { $st.Msg = 'That picture could not be used: ' + $_.Exception.Message }
                        Art-UiRows $c
                    }
                }
                'reset' {
                    if (Ask-YesNo "Go back to the default (the EXE icon) for $($st.Name)? All custom art for this game is removed from the list; the picture files stay in the Covers folder." 'Reset art') {
                        Reset-ArtDefault $st.Name; Refresh-Library; Write-LN "Art: $($st.Name) - back to the EXE icon."
                        $st.Msg = 'Reset: this game uses its EXE icon again (automatic art will not touch it unless you press REFRESH ART).'
                        Art-UiRows $c
                    }
                }
                'close' { Dlg-Close $c $null }
            }
        }
    }
    try { if ($lb.SelectedItem) { $lb.ScrollIntoView($lb.SelectedItem) } } catch {}
}
function Show-ArtScreen {
    $g = $script:GameList.SelectedItem
    if (-not $g -or $g.IsHeader) { return }
    $c = New-DlgCtx "Art - $($g.Name)" '#C9A0FF' ''
    $c.FullSize = $true
    $c.DMsg.FontSize = 20; $c.DMsg.LineHeight = 28
    $c.DList.MaxHeight = 520
    $st = $c.State
    $st.Name = $g.Name; $st.Term = (Get-ArtSimplified $g.Name); if (-not $st.Term) { $st.Term = $g.Name }
    $st.Type = 'grid'; $st.Stage = 'main'; $st.Results = @(); $st.Searching = $false; $st.Searched = $false; $st.Msg = ''; $st.Rows = @(); $st.PV = $null; $st.Token = ''
    $c.DList.Visibility = 'Visible'
    $c.OnEvent = ${function:Dlg-ArtEvent}
    $c.DList.Add_MouseDoubleClick({ param($s, $e) try { $w = [System.Windows.Window]::GetWindow($s); if ($w) { Dlg-ArtEvent $w.Tag 'A' } } catch {} })
    Art-UiHint $c
    Art-UiRows $c
    if (Get-SgdbKey) { Art-UiStartSearch $c } else { $st.Msg = Get-SgdbKindMessage 'nokey'; $st.Searched = $true; Art-UiRows $c }
    [void](Show-PadModal $c)
    $st.Stage = 'closed'
    Refresh-Library
}

# ============================================================ startup: configuration
$script:Cfg = Load-Config
if ($script:CfgChanged -and -not $script:CfgReadFailed) { [void](Save-Config) }

if ($env:PGH_HEADLESS -eq '1') { return }

# ============================================================ window
$xamlText = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:sys="clr-namespace:System;assembly=mscorlib"
        Title="Portable Game Hub" Width="1280" Height="800"
        WindowStartupLocation="CenterScreen" WindowState="Maximized"
        Background="#0A0E18" Foreground="#F4F7FF" FontFamily="Segoe UI"
        ResizeMode="CanResize" UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Window.Resources>
    <sys:Double x:Key="TileW">220</sys:Double>
    <sys:Double x:Key="TileH">330</sys:Double>

@@STYLES@@

    <Style x:Key="HintChip" TargetType="Button">
      <Setter Property="Margin" Value="0,0,12,4"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Chip" CornerRadius="12" Padding="4,2,6,2" Background="#00000000" BorderBrush="#00000000" BorderThickness="2">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Chip" Property="Background" Value="#22345A"/>
                <Setter TargetName="Chip" Property="BorderBrush" Value="#5CC4FF"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Chip" Property="BorderBrush" Value="#FFE680"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Chip" Property="Background" Value="#17407A"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Chip" Property="Opacity" Value="0.35"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== tabs: big pill headers, accent underline on the selected one ===== -->
    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#8FA5C8"/>
      <Setter Property="FontSize" Value="24"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="Tab" Margin="0,0,14,12" Padding="26,10" CornerRadius="14" Background="#121A2B" BorderBrush="#26365A" BorderThickness="2">
              <ContentPresenter ContentSource="Header" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Tab" Property="BorderBrush" Value="#3F5A92"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Tab" Property="Background" Value="#17407A"/>
                <Setter TargetName="Tab" Property="BorderBrush" Value="#5CC4FF"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== game tiles (Steam-library style): a bare 2:3 cover with rounded corners - no card, no title, no big letter.
          Selection = bright outline + a 5% scale-up animation. The list pads the grid, so the enlarged tile never clips. ===== -->
    <Style x:Key="TileItem" TargetType="ListBoxItem">
      <Setter Property="Margin" Value="12"/>
      <Setter Property="Width" Value="{DynamicResource TileW}"/>
      <Setter Property="Height" Value="{DynamicResource TileH}"/>
      <Setter Property="AutomationProperties.Name" Value="{Binding Name}"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="VerticalContentAlignment" Value="Stretch"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="RenderTransformOrigin" Value="0.5,0.5"/>
      <Setter Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="1" ScaleY="1"/></Setter.Value></Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Grid>
              <ContentPresenter/>
              <Border x:Name="Ring" CornerRadius="10" BorderThickness="0" BorderBrush="#FFE680" IsHitTestVisible="False"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Ring" Property="BorderBrush" Value="#8FC4FF"/>
                <Setter TargetName="Ring" Property="BorderThickness" Value="3"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Ring" Property="BorderBrush" Value="#FFE680"/>
                <Setter TargetName="Ring" Property="BorderThickness" Value="5"/>
                <Setter Property="Panel.ZIndex" Value="5"/>
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleX)" To="1.05" Duration="0:0:0.14"><DoubleAnimation.EasingFunction><QuadraticEase EasingMode="EaseOut"/></DoubleAnimation.EasingFunction></DoubleAnimation>
                      <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleY)" To="1.05" Duration="0:0:0.14"><DoubleAnimation.EasingFunction><QuadraticEase EasingMode="EaseOut"/></DoubleAnimation.EasingFunction></DoubleAnimation>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleX)" To="1" Duration="0:0:0.12"/>
                      <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleY)" To="1" Duration="0:0:0.12"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>    <Style TargetType="ListBox">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#F4F7FF"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="20"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
      <Setter Property="ItemContainerStyle" Value="{StaticResource TileItem}"/>
    </Style>
  </Window.Resources>

  <Border Name="ScaleHost" ClipToBounds="True">
   <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#0A0E18" Offset="0"/>
        <GradientStop Color="#0E1526" Offset="1"/>
      </LinearGradientBrush>
   </Border.Background>
  <Grid Name="RootGrid" Margin="40,30,40,26">
    <Grid.LayoutTransform><ScaleTransform x:Name="RootScale" ScaleX="1" ScaleY="1"/></Grid.LayoutTransform>
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>

    <!-- ===== header ===== -->
    <DockPanel Grid.Row="0" Margin="0,0,0,22">
      <StackPanel DockPanel.Dock="Left">
        <StackPanel Orientation="Horizontal">
          <Border Width="10" Height="44" CornerRadius="5" Background="#3DB2FF" Margin="0,0,16,0"/>
          <TextBlock Text="PORTABLE GAME HUB" FontSize="40" FontWeight="Bold" Foreground="#FFFFFF" VerticalAlignment="Center"/>
        </StackPanel>
        <TextBlock Name="DriveLabel" Text="EXTERNAL SSD" FontSize="16" Foreground="#9FB6DA" Margin="26,6,0,0"/>
      </StackPanel>
      <StackPanel DockPanel.Dock="Right" HorizontalAlignment="Right" VerticalAlignment="Center">
        <TextBlock Name="CountLabel" Text="0 GAMES" FontSize="22" FontWeight="SemiBold" Foreground="#D5E0F2" HorizontalAlignment="Right"/>
        <WrapPanel Name="HintBar" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,10,0,0" MaxWidth="1100"/>
      </StackPanel>
    </DockPanel>

    <TabControl Grid.Row="1" Name="MainTabs" Background="Transparent" BorderThickness="0" Foreground="#FFFFFF" Padding="0">
      <!-- ===================== HOME ===================== -->
      <TabItem Header="HOME">
        <Grid Margin="0,4,0,0">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <TextBlock Name="ListLabel" Grid.Row="0" Text="MY GAMES" FontSize="16" FontWeight="Bold" Foreground="#8FD0FF" Margin="8,0,10,8" TextTrimming="CharacterEllipsis"/>
          <Border Name="ListFrame" Grid.Row="1" Background="#101728" BorderBrush="#26406E" BorderThickness="2" CornerRadius="22" Padding="6">
            <ListBox Name="GameList" Padding="14,18,14,18" SelectionMode="Single" ScrollViewer.VerticalScrollBarVisibility="Auto" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ItemsPanel>
                <ItemsPanelTemplate><WrapPanel IsItemsHost="True" Orientation="Horizontal"/></ItemsPanelTemplate>
              </ListBox.ItemsPanel>
              <ListBox.ItemTemplate>
                <DataTemplate>
                  <Grid ToolTip="{Binding Name}" Opacity="{Binding TileOpacity}">
                    <!-- placeholder: gradient in a name-derived colour, the name in large wrapped text, the EXE icon small above it -->
                    <Border CornerRadius="10" Background="{Binding PhBg}" ClipToBounds="True" Visibility="{Binding NoArt}">
                      <Grid>
                        <Border><Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="0.6,1"><GradientStop Color="#33FFFFFF" Offset="0"/><GradientStop Color="#00000000" Offset="0.45"/><GradientStop Color="#88000000" Offset="1"/></LinearGradientBrush></Border.Background></Border>
                        <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" Margin="14,10">
                          <Image Source="{Binding IconSrc}" Width="42" Height="42" Margin="0,0,0,12" RenderOptions.BitmapScalingMode="HighQuality">
                            <Image.Style><Style TargetType="Image"><Style.Triggers><DataTrigger Binding="{Binding IconSrc}" Value="{x:Null}"><Setter Property="Visibility" Value="Collapsed"/></DataTrigger></Style.Triggers></Style></Image.Style>
                          </Image>
                          <TextBlock Text="{Binding Name}" FontSize="26" FontWeight="Bold" Foreground="#FFFFFF" TextWrapping="Wrap" TextAlignment="Center" TextTrimming="CharacterEllipsis" MaxHeight="190" LineHeight="30" LineStackingStrategy="BlockLineHeight"/>
                        </StackPanel>
                      </Grid>
                    </Border>
                    <!-- artwork fills the whole tile (rounded by the brush clip) -->
                    <Border CornerRadius="10" Visibility="{Binding HasArt}">
                      <Border.Background><ImageBrush ImageSource="{Binding IconSrc}" Stretch="UniformToFill" AlignmentY="Center" AlignmentX="Center"/></Border.Background>
                    </Border>
                    <!-- small corner badges, generated from $script:BadgeDefs / BadgeSlots -->
@@BADGES@@
                  </Grid>
                </DataTemplate>              </ListBox.ItemTemplate>
            </ListBox>
          </Border>
          <!-- selected game: name, last played, save status -->
          <Border Name="InfoBar" Grid.Row="2" Background="#16284A" BorderBrush="#26406E" BorderThickness="2" CornerRadius="20" Padding="0" Margin="0,12,0,0">
           <Grid>
            <Border Name="BarHeroBorder" CornerRadius="18" Background="{x:Null}"/>
            <Grid Name="BarInfo" Margin="26,14">
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <StackPanel Grid.Column="0" Margin="0,0,24,0">
                <StackPanel Orientation="Horizontal">
                  <TextBlock Name="BarTitle" Text="Welcome to your library" FontSize="32" FontWeight="Bold" Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" MaxWidth="760"/>
                  <TextBlock Name="BarPos" Text="" FontSize="18" Foreground="#6CC8FF" VerticalAlignment="Bottom" Margin="16,0,0,5"/>
                </StackPanel>
                <WrapPanel Margin="0,6,0,0">
                  <Border Name="BarChipModeBorder" Background="#1E2A45" CornerRadius="12" Padding="14,4" Margin="0,0,10,0"><TextBlock Name="BarChipMode" Text="" FontSize="16" FontWeight="Bold" Foreground="#B9C8E4"/></Border>
                  <Border Name="BarChipSaveBorder" Background="#1E2A45" CornerRadius="12" Padding="14,4"><TextBlock Name="BarChipSave" Text="" FontSize="16" FontWeight="Bold" Foreground="#B9C8E4"/></Border>
                  <Border Name="BarChipArtBorder" Background="#4A3A12" CornerRadius="12" Padding="14,4" Margin="10,0,0,0" Visibility="Collapsed"><TextBlock Name="BarChipArt" Text="" FontSize="16" FontWeight="Bold" Foreground="#FFD27A"/></Border>
                </WrapPanel>
              </StackPanel>
              <StackPanel Grid.Column="1" VerticalAlignment="Center">
                <TextBlock Name="BarLast" Text="" FontSize="18" FontWeight="SemiBold" Foreground="#FFD76A" TextWrapping="Wrap"/>
                <TextBlock Name="BarSave" Text="" FontSize="17" Foreground="#DCE6F7" TextWrapping="Wrap" MaxHeight="70" Margin="0,4,0,0"/>
              </StackPanel>
              <Image Name="BarLogo" Grid.Column="2" MaxHeight="72" MaxWidth="300" Stretch="Uniform" Margin="20,0,0,0" HorizontalAlignment="Right" VerticalAlignment="Center" Visibility="Collapsed" RenderOptions.BitmapScalingMode="HighQuality"/>
            </Grid>
           </Grid>
          </Border>
        </Grid>      </TabItem>

      <!-- ===================== CONSOLE ===================== -->
      <TabItem Header="CONSOLE">
        <Grid Margin="0,4,0,0">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <DockPanel Grid.Row="0" Margin="4,0,4,14">
            <TextBlock Text="SESSION CONSOLE" FontSize="22" FontWeight="Bold" Foreground="#8FD0FF" DockPanel.Dock="Left" VerticalAlignment="Center"/>
            <Button Name="ClearConsoleButton" Content="CLEAR" Padding="20,8" FontSize="16" DockPanel.Dock="Right" HorizontalAlignment="Right"/>
            <StackPanel Orientation="Horizontal" DockPanel.Dock="Right" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,16,0">
              <Border Background="#5A1F26" CornerRadius="10" Padding="10,3" Margin="0,0,8,0"><TextBlock Text="ERROR" FontSize="14" FontWeight="Bold" Foreground="#FF9A9A"/></Border>
              <Border Background="#5A430F" CornerRadius="10" Padding="10,3" Margin="0,0,8,0"><TextBlock Text="WARNING" FontSize="14" FontWeight="Bold" Foreground="#FFD27A"/></Border>
              <Border Background="#12432C" CornerRadius="10" Padding="10,3"><TextBlock Text="OK / VERIFIED" FontSize="14" FontWeight="Bold" Foreground="#8DEFB3"/></Border>
            </StackPanel>
          </DockPanel>
          <Border Grid.Row="1" Background="#070A12" BorderBrush="#1F2D4A" BorderThickness="2" CornerRadius="20" Padding="6">
            <RichTextBox Name="ConsoleOutput" IsReadOnly="True" BorderThickness="0" Background="Transparent" Foreground="#D5E0F2"
                         FontFamily="Consolas" FontSize="19" Padding="16,12"
                         VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
              <RichTextBox.Document>
                <FlowDocument PagePadding="0" LineHeight="26"/>
              </RichTextBox.Document>
            </RichTextBox>
          </Border>
        </Grid>
      </TabItem>
    </TabControl>

    <!-- ===== footer ===== -->
    <DockPanel Grid.Row="2" Margin="0,16,0,0">
      <TextBlock Name="SafeText" DockPanel.Dock="Right" Text="SAFE TO UNPLUG" Foreground="#7FE3A8" FontSize="18" FontWeight="Bold" VerticalAlignment="Center" Margin="20,0,0,0"/>
      <TextBlock Name="FooterText" Text="Ready. Use the D-pad or left stick to navigate." Foreground="#B5C6E4" FontSize="18" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
    </DockPanel>
  </Grid>
  </Border>
</Window>
'@
[xml]$xaml = $xamlText.Replace('@@STYLES@@', $script:SharedStylesXaml).Replace('@@BADGES@@', (Get-TileBadgeXaml))

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
$script:Window = $window
foreach ($name in @("DriveLabel","CountLabel","GameList","ListFrame","InfoBar","BarInfo","BarTitle","BarPos","BarLast","BarSave","BarChipMode","BarChipModeBorder","BarChipSave","BarChipSaveBorder","BarChipArt","BarChipArtBorder","BarHeroBorder","BarLogo","HintBar","ListLabel","SafeText","ScaleHost","RootScale","FooterText","ConsoleOutput","ClearConsoleButton","MainTabs")) {
    Set-Variable -Scope Script -Name $name -Value $window.FindName($name)
}
$script:DriveLabel.Text = "SSD: $($script:SsdRoot)"
if ($script:TestProfile) { $script:DriveLabel.Text += "   |   TEST MODE (PGH_TEST_PROFILE)" }

# ---- events
$script:GameList.Add_SelectionChanged({
    $sel = $script:GameList.SelectedItem
    if ($sel -and $sel.IsHeader) { Move-ListSelection 1; if ($script:GameList.SelectedItem -and $script:GameList.SelectedItem.IsHeader) { Move-ListSelection -1 }; return }
    Update-Details; Update-ListLabel
})
$script:MainTabs.Add_SelectionChanged({ try { Update-HintState } catch {} })
$script:ScaleHost.Add_SizeChanged({ try { Update-UiScale } catch {} })
$script:GameList.Add_SizeChanged({ try { Apply-TileSize } catch {} })
$script:GameList.Add_MouseDoubleClick({ param($s, $e) try { if (Find-ItemUnder $e.OriginalSource) { Start-SelectedGame } } catch { Write-Console "ERROR: $($_.Exception.Message)" } })
$script:GameList.Add_PreviewMouseRightButtonDown({
    param($s, $e)
    try { $it = Find-ItemUnder $e.OriginalSource; if ($it) { $it.IsSelected = $true; $e.Handled = $true; [void]$script:Window.Dispatcher.BeginInvoke([Action]{ try { Show-GameOptions } catch { Write-Console "ERROR: $($_.Exception.Message)" } }) } } catch {}
})
$script:ClearConsoleButton.Add_Click({ $script:ConsoleOutput.Document.Blocks.Clear(); Write-Console "Console cleared." })

Write-Console "Portable System Release 1.3 started."
Write-Console "SSD root: $($script:SsdRoot)"
if ($script:TestProfile) { Write-Console "TEST MODE: Windows save locations are mapped under $($script:TestProfile) (PGH_TEST_PROFILE is set)." }
foreach ($n in $script:Notes) { Write-SM $n }
Write-SM "Configuration: $($script:ConfigPath)"

$script:Window.Add_Closing({
    param($sender, $e)
    if ($script:ExitRequested -or (Test-CanExit)) { try { Flush-PlayTime $script:Sess $true } catch {}; return }
    $e.Cancel = $true
    Set-Footer "Not safe to close: a game is running or saves are being copied. Wait for SAFE TO UNPLUG."
    try { [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Show-NotSafeMessage }) } catch {}
})

# ---- controls (HOME is one grid of tiles).  D-pad / stick: move between tiles in all four directions.  A / Enter / double-click: launch.
#      Y / Space / right-click: OPTIONS panel (CHOOSE EXE, OPEN FOLDER, SAVE SETUP, CHECK SAVES, RESTORE BACKUP, LAUNCH OPTIONS ...).
#      B / Esc: closes the panel or goes back (never closes the app).  LB / RB: tabs.  X: sort.  LT / RT: letter.  View: search.  Menu: MORE.
$script:FocusArea = 'List'
function Set-PadFocus([string]$area, [int]$idx = 0) { $script:FocusArea = 'List'; try { [void]$script:GameList.Focus() } catch {} }
function Handle-MainEvent([string]$ev) {
    if ($script:DlgStack.Count -gt 0) { return }
    try { Play-Ui (Sound-For $ev) } catch {}
    if ($ev -eq 'LB') { $script:MainTabs.SelectedIndex = [Math]::Max(0, $script:MainTabs.SelectedIndex - 1); return }
    if ($ev -eq 'RB') { $script:MainTabs.SelectedIndex = [Math]::Min(1, $script:MainTabs.SelectedIndex + 1); return }
    if ($ev -eq 'Start') { Show-MoreMenu; return }
    if ($script:MainTabs.SelectedIndex -ne 0) {
        if ($ev -eq 'Up') { $script:ConsoleOutput.LineUp() } elseif ($ev -eq 'Down') { $script:ConsoleOutput.LineDown() }
        return
    }
    switch ($ev) {
        'Y' { Show-GameOptions }
        'X' { Cycle-Sort }
        'Back' { Start-Search }
        'LT' { Jump-Letter -1 }
        'RT' { Jump-Letter 1 }
        'Up' { Move-Grid 'Up' }
        'Down' { Move-Grid 'Down' }
        'Left' { Move-Grid 'Left' }
        'Right' { Move-Grid 'Right' }
        'A' { Start-SelectedGame }
        'B' { if ($script:ListFilter) { Set-ListFilter ''; Set-Footer 'Search cleared.' } }
    }
}
$script:Window.Add_PreviewKeyDown({
    param($sender, $e)
    if ($script:DlgStack.Count -gt 0) { return }
    $ev = $null
    $btn = [System.Windows.Input.Keyboard]::FocusedElement -as [System.Windows.Controls.Button]
    if ($btn) {
        $name = $e.Key.ToString()
        if ($name -eq 'Return' -or $name -eq 'Space') { return }                       # the focused chip / button handles it
        if ($name -in 'Up', 'Down', 'Left', 'Right', 'Escape') { Set-PadFocus 'List' }  # back to the grid, then behave as always
    }
    if (Invoke-HintKey $e.Key.ToString() ([System.Windows.Input.Keyboard]::Modifiers) $btn) { $e.Handled = $true; return }
    switch ($e.Key.ToString()) {
        'Up' { $ev = 'Up' } 'Down' { $ev = 'Down' } 'Left' { $ev = 'Left' } 'Right' { $ev = 'Right' }
        'Return' { $ev = 'A' } 'Escape' { $ev = 'B' }
        'F5' { if (-not $script:Busy) { try { $script:ExeCache.Clear() } catch {}; Refresh-Library }; $e.Handled = $true; return }
        'F2' { $e.Handled = $true; if ($script:MainTabs.SelectedIndex -eq 0) { Toggle-Favourite }; return }
        'Space' { if ($script:MainTabs.SelectedIndex -eq 0) { $e.Handled = $true; Handle-MainEvent 'Y'; return } }
        'Apps' { if ($script:MainTabs.SelectedIndex -eq 0) { $e.Handled = $true; Handle-MainEvent 'Y'; return } }
        'F3' { $e.Handled = $true; Handle-MainEvent 'X'; return }
        'F4' { $e.Handled = $true; Handle-MainEvent 'Start'; return }
        'F1' { $e.Handled = $true; Invoke-Hint 'Key'; return }
        'F' { if ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) { $e.Handled = $true; Handle-MainEvent 'Back'; return } }
        'PageUp' { if ($script:MainTabs.SelectedIndex -eq 0 -and $script:FocusArea -eq 'List') { $e.Handled = $true; Handle-MainEvent 'LT'; return } }
        'PageDown' { if ($script:MainTabs.SelectedIndex -eq 0 -and $script:FocusArea -eq 'List') { $e.Handled = $true; Handle-MainEvent 'RT'; return } }
    }
    if (-not $ev) { return }
    if (($ev -eq 'Left' -or $ev -eq 'Right') -and $script:MainTabs.SelectedIndex -ne 0) { return }
    $e.Handled = $true
    try { Handle-MainEvent $ev } catch { Write-Console "ERROR: $($_.Exception.Message)" }
})

$script:Window.Add_PreviewTextInput({
    param($sender, $e)
    if ($script:DlgStack.Count -gt 0 -or $script:MainTabs.SelectedIndex -ne 0 -or $script:FocusArea -ne 'List') { return }
    if ($e.Text -match '^[\p{L}\p{N}]$') { $e.Handled = $true; try { Type-Ahead $e.Text } catch {} }
})

# ---- timer: session steps + controllers (pad mapping and edge detection live in Get-PadState / Step-PadTracker above)
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(90)
$timer.Add_Tick({
    # A dialog opened from a step keeps pumping this timer; never re-enter.
    if ($script:InTick) { return }
    $script:InTick = $true
    try {
        try { Advance-Session } catch { Write-Console "Session error: $($_.Exception.Message)"; try { Abort-Session "Stopping after an unexpected error." } catch {} }

        $script:TickN++
        try {
            [void](Step-LibScan)
            if ($script:LibDirty -and ((-not $script:ScanCur -and $script:ScanQueue.Count -eq 0) -or ((Get-Date) - $script:LibLastBuild).TotalMilliseconds -gt 1200)) { Refresh-Library }
            Step-ImgLoad
            Step-Sgdb; Step-DetailArt; Step-ArtAuto
        } catch {}
        if ($script:TickN % 22 -eq 0) { try { Check-Ssd; Update-SafeText; Check-PadConnection; if ($script:HintKindShown -ne (Get-GlyphKind)) { Update-Hints } } catch {} }
        if ($script:TickN % 11 -eq 0) { try { Flush-Images } catch {} }
        $evs = @(Step-PadTracker $script:MainPad (Get-PadState) (Get-Date))
        # while an in-app dialog is open it owns the pad; the main window only keeps its edge tracking up to date
        if ($script:DlgStack.Count -eq 0) { foreach ($ev in $evs) { Handle-MainEvent $ev } }
    } catch {
        try { Write-Console "Timer error: $($_.Exception.Message)" } catch {}
    } finally { $script:InTick = $false }
})
$script:TickN = 0
$timer.Start()
Update-Hints
Check-PadConnection
Update-SafeText
Refresh-Library
Set-PadFocus 'List'
$script:Window.Add_Loaded({ try { Update-UiScale } catch {} })
$null = $script:Window.ShowDialog()
$timer.Stop()
