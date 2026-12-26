# Per-monitor YASB bar visibility, with no game/process list.
#
# Hides the bar on the monitor hosting a maximized or borderless-fullscreen
# window, but only for bars whose YASB config sets hide_on_fullscreen: true.
# Bars with it false (the secondary bar) are always kept visible. The primary bar
# runs with windows_app_bar: false so games can use the whole monitor; while that
# bar is visible, this script applies the equivalent komorebi work-area offset so
# normal windows still start below it. The offset is removed when the bar hides.
# The secondary bar reserves space through Windows itself. Only one bar is hidden
# at a time.
#
# Bar visibility is tracked locally because yasbc has no "query" command. State
# is reset when YASB restarts, which also refreshes the cached screen handles.
# A short focus dwell prevents brief focus blips from toggling anything.
#
# Use the pause file to suspend the watcher without changing bar state:
#   C:\Users\Brandon\.config\yasb\yasb-bar-watch.pause

$ErrorActionPreference = 'SilentlyContinue'

# The logon launcher, the Startup-folder fallback, and the watchdog can all
# try to start this script. Only the first instance is allowed to run.
$script:mutex = New-Object System.Threading.Mutex($false, 'Local\YasbBarWatch')
if (-not $script:mutex.WaitOne(0)) { exit }

$log = 'C:\Users\Brandon\.config\yasb\yasb-bar-watch.log'
$yasbc = 'C:\Program Files\YASB\yasbc.exe'
$komorebic = 'C:\Program Files\komorebi\bin\komorebic.exe'
$pauseFile = 'C:\Users\Brandon\.config\yasb\yasb-bar-watch.pause'
$intervalMs = 700
$switchDwellTicks = 3          # ~2.1s of stable focus before switching monitors

Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class YasbBarWatchWin32 {
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
  public delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonProc cb, IntPtr data);
  public delegate bool MonProc(IntPtr hMonitor, IntPtr hdc, ref RECT rect, IntPtr data);
  [DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO info);
  [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int index);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public uint cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags; }
}
'@

$script:excludedClasses = @(
    'Progman', 'WorkerW', 'Shell_TrayWnd', 'Shell_SecondaryTrayWnd',
    'XamlWindow', 'Windows.UI.Core.CoreWindow', 'CEF-OSC-WIDGET', 'CEFCLIENT'
)
$script:yasbIds = @()
# WoW's fullscreen-windowed mode is a normal overlapped window, not WS_POPUP,
# so the generic immersive test misses it. These processes get a coverage-based
# exemption when they fill most of a monitor.
$script:immersiveProcessNames = @('Wow', 'WowClassic', 'Wow-64', 'WoW', 'vodka')
$script:immersiveIds = @()

function Write-WatchLog([string]$message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $message" | Out-File -FilePath $log -Append -Encoding ascii
}

# The primary bar does not reserve space through Windows, so komorebi would
# tile normal windows underneath it. Reproduce the old reserved band with a
# runtime work-area offset while the bar is visible. 54 physical px is 36
# logical px on this 150%-scaled monitor; equal top/bottom keeps padding even.
# Read the offset komorebi actually has, so an external change (a manual
# komorebic call, a fresh komorebi, a leftover helper) cannot leave the cached
# value out of sync and strand the bar over or under the windows.
function Get-PrimaryWorkAreaOffset {
    $raw = & $komorebic state 2>$null | Out-String
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    try {
        $state = $raw | ConvertFrom-Json
        # Monitor index 0 is the Odyssey G7 (display_index_preferences pins it by
        # serial); its Windows device name can change between sessions, so never
        # match on "DISPLAY1".
        $monitor = @($state.monitors.elements)[0]
        if ($null -ne $monitor) {
            $top = $monitor.work_area_offset.top
            if ($null -eq $top -or "$top" -eq '') { return 0 }
            return [int]$top
        }
    } catch { }
    return $null
}

# Komorebi pads tiled windows by default. While a borderless game fills a
# monitor, that 1px workspace/container padding shows up as a line around the
# game, so game workspaces get 0. Read the configured defaults so restoring
# never depends on a value cached before a watcher or komorebi restart.
function Get-DefaultPadding {
    $result = @{ Workspace = 1; Container = 1 }
    try {
        $config = Get-Content 'C:\Users\Brandon\komorebi.json' -Raw | ConvertFrom-Json
        if ($null -ne $config.default_workspace_padding) { $result.Workspace = [int]$config.default_workspace_padding }
        if ($null -ne $config.default_container_padding) { $result.Container = [int]$config.default_container_padding }
    } catch { }
    return $result
}

function Get-KomorebiState {
    $raw = & $komorebic state 2>$null | Out-String
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

function Test-WorkspaceHasWindow($Workspace, [hashtable]$WindowIds) {
    foreach ($container in $Workspace.containers.elements) {
        if ($null -eq $container.windows) { continue }
        foreach ($window in $container.windows.elements) {
            if ($WindowIds.ContainsKey([int64]$window.hwnd)) { return $true }
        }
    }
    if ($null -ne $Workspace.floating_windows) {
        foreach ($window in $Workspace.floating_windows.elements) {
            if ($WindowIds.ContainsKey([int64]$window.hwnd)) { return $true }
        }
    }
    if ($null -ne $Workspace.maximized_window -and
        $WindowIds.ContainsKey([int64]$Workspace.maximized_window.hwnd)) { return $true }
    if ($null -ne $Workspace.monocle_container -and $null -ne $Workspace.monocle_container.windows) {
        foreach ($window in $Workspace.monocle_container.windows.elements) {
            if ($WindowIds.ContainsKey([int64]$window.hwnd)) { return $true }
        }
    }
    return $false
}

# Start11's own taskbar autohide conflicts with Windows native autohide: with
# both enabled, Shell_TrayWnd slides entirely offscreen and the Start11 bar
# disappears. Whenever Start11 is the active taskbar using its internal
# autohide, keep the Windows ABS_AUTOHIDE bit clear (StuckRects3[8] = 2, i.e.
# ABS_ALWAYSONTOP without ABS_AUTOHIDE). This is checked periodically so an
# accidental toggle of the Windows setting cannot silently break the taskbar.
function Assert-Start11AutoHideCompatibility {
    $ini = 'HKCU:\Software\Stardock\Start8\Start8.ini\Start8'
    $settingsKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3'
    $start11 = Get-ItemProperty -Path $ini -ErrorAction SilentlyContinue
    if (-not $start11 -or "$($start11.EnableS11Taskbar)" -ne '1' -or "$($start11.S11_InternalAutohideMode)" -ne '1') {
        return
    }
    $settings = (Get-ItemProperty -Path $settingsKey -Name Settings -ErrorAction SilentlyContinue).Settings
    if ($null -eq $settings -or $settings.Length -le 8) { return }
    if (($settings[8] -band 1) -eq 0) { return }

    $settings[8] = ($settings[8] -band (-bnot 1)) -bor 2
    Set-ItemProperty -Path $settingsKey -Name Settings -Value $settings -ErrorAction SilentlyContinue
    Write-WatchLog 'reverted Windows native autohide (conflicts with Start11 autohide)'
}

function Sync-GamePadding([hashtable]$GameWindows) {
    if ($GameWindows.Count -eq 0 -and -not $script:paddingDirty) { return }
    $state = Get-KomorebiState
    if ($null -eq $state) { return }

    $ids = @{}
    foreach ($hWnd in $GameWindows.Keys) { $ids[$hWnd.ToInt64()] = $true }

    $changed = $false
    $monitors = @($state.monitors.elements)
    for ($mi = 0; $mi -lt $monitors.Count; $mi++) {
        $workspaces = @($monitors[$mi].workspaces.elements)
        for ($wi = 0; $wi -lt $workspaces.Count; $wi++) {
            $workspace = $workspaces[$wi]
            if ([string]::IsNullOrWhiteSpace($workspace.name)) { continue }
            $hostsGame = ($ids.Count -gt 0) -and (Test-WorkspaceHasWindow $workspace $ids)
            $workspacePadding = if ($hostsGame) { 0 } else { [int]$script:defaultPadding.Workspace }
            $containerPadding = if ($hostsGame) { 0 } else { [int]$script:defaultPadding.Container }
            # Komorebi serializes unset (default) padding as null, so treat null
            # as the configured default instead of 0.
            $actualWorkspace = if ($null -eq $workspace.workspace_padding -or "$($workspace.workspace_padding)" -eq '') { [int]$script:defaultPadding.Workspace } else { [int]$workspace.workspace_padding }
            $actualContainer = if ($null -eq $workspace.container_padding -or "$($workspace.container_padding)" -eq '') { [int]$script:defaultPadding.Container } else { [int]$workspace.container_padding }
            if ($actualWorkspace -ne $workspacePadding) {
                & $komorebic workspace-padding $mi $wi $workspacePadding 2>$null | Out-Null
                $changed = $true
            }
            if ($actualContainer -ne $containerPadding) {
                & $komorebic container-padding $mi $wi $containerPadding 2>$null | Out-Null
                $changed = $true
            }
        }
    }

    # Padding changes only take effect on the next retile.
    if ($changed) { & $komorebic retile 2>$null | Out-Null }
    $script:paddingDirty = ($GameWindows.Count -gt 0 -or $changed)
}

function Set-PrimaryWorkAreaOffset([bool]$BarHidden, [bool]$Force = $false) {
    $offset = if ($BarHidden) { 0 } else { 54 }
    if (-not $Force) {
        $actual = Get-PrimaryWorkAreaOffset
        if ($null -ne $actual) {
            if ($actual -eq $offset) { $script:primaryOffset = $offset; return }
        }
        elseif ($script:primaryOffset -eq $offset) { return }
    }
    & $komorebic monitor-work-area-offset 0 0 $offset 0 $offset 2>$null | Out-Null
    $script:primaryOffset = $offset
}

# LG bar is an appbar (Windows reserves top). The Windows taskbar auto-hides,
# so no bottom offset is reserved: tiled windows use the full space down to the
# monitor bottom. Komorebi refreshes its cached Windows work area after resume
# from hibernation, so the required top offset depends on whether komorebi has
# picked up the appbar reservation yet. Monitor index 1 is pinned to LG by
# serial in komorebi.json.
function Get-SecondaryWorkAreaOffset {
    $raw = & $komorebic state 2>$null | Out-String
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    try {
        $state = $raw | ConvertFrom-Json
        $monitor = @($state.monitors.elements)[1]
        if ($null -ne $monitor) {
            $reservedTop = 0
            if ($null -ne $monitor.work_area_size -and $null -ne $monitor.work_area_size.top -and "$($monitor.work_area_size.top)" -ne '') {
                $reservedTop = [int]$monitor.work_area_size.top
            }
            if ($reservedTop -ge 30) { return @{ Top = 0; Bottom = 0 } }
            # Windows reserves 36px top for the YASB appbar but komorebi hasn't
            # picked it up yet; compensate both edges so tiled windows stay below
            # the bar and above the monitor bottom.
            return @{ Top = 36; Bottom = 36 }
        }
    } catch { }
    return $null
}

function Set-SecondaryWorkAreaOffset([bool]$Force = $false) {
    $desired = Get-SecondaryWorkAreaOffset
    if ($null -eq $desired) { return }
    $top = $desired.Top
    $bottom = $desired.Bottom
    if (-not $Force -and $script:secondaryOffsetTop -eq $top -and $script:secondaryOffsetBottom -eq $bottom) { return }
    & $komorebic monitor-work-area-offset 1 0 $top 0 $bottom 2>$null | Out-Null
    $script:secondaryOffsetTop = $top
    $script:secondaryOffsetBottom = $bottom
}

# Screen names and monitor handles come from YASB and Win32 respectively.
function Get-Screens {
    $raw = (& $yasbc monitor-information 2>&1 | Out-String) -replace "\x1b\[[0-9;]*m", ''
    $found = @()
    $name = $null
    foreach ($line in ($raw -split "\r?\n")) {
        if ($line -match '^\s*Name:\s*(.+?)\s*$') {
            $name = $Matches[1]
        }
        elseif ($name -and $line -match '^\s*Position:\s*\((\d+),\s*(\d+)\)\s*to\s*\((\d+),\s*(\d+)\)') {
            $x = [int]$Matches[1]; $y = [int]$Matches[2]
            $found += [pscustomobject]@{
                Name = $name
                X = $x
                Y = $y
                Handle = [IntPtr]::Zero
            }
            $name = $null
        }
    }

    $script:screensForHandles = $found
    $monCb = [YasbBarWatchWin32+MonProc] {
        param($hMonitor, $hdc, [ref]$r, $data)
        # GetMonitorInfo, not the callback rect: mixed DPI scaling can put the
        # callback rect in a different coordinate space than YASB's positions.
        $mi = New-Object YasbBarWatchWin32+MONITORINFO
        $mi.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($mi)
        if ([YasbBarWatchWin32]::GetMonitorInfo($hMonitor, [ref]$mi)) {
            foreach ($s in $script:screensForHandles) {
                if ($s.X -eq $mi.rcMonitor.Left -and $s.Y -eq $mi.rcMonitor.Top) {
                    $s.Handle = $hMonitor
                    break
                }
            }
        }
        return $true
    }
    [void][YasbBarWatchWin32]::EnumDisplayMonitors([IntPtr]::Zero, [IntPtr]::Zero, $monCb, [IntPtr]::Zero)
    return $script:screensForHandles
}

# yasbc has no "query" command, so read the real bar visibility from YASB's own
# "YasbBar" windows. Without this, a bar hidden by another process leaves the
# cached state below wrong, and the bar can stay stuck hidden after that
# window closes.
function Get-ActualBarHidden {
    $script:actualBarHidden = @{}
    $cb = [YasbBarWatchWin32+EnumProc] {
        param($hWnd, $data)
        $title = New-Object System.Text.StringBuilder 64
        [void][YasbBarWatchWin32]::GetWindowText($hWnd, $title, 64)
        if ($title.ToString() -ne 'YasbBar') { return $true }
        $mi = New-Object YasbBarWatchWin32+MONITORINFO
        $mi.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($mi)
        if (-not [YasbBarWatchWin32]::GetMonitorInfo([YasbBarWatchWin32]::MonitorFromWindow($hWnd, 2), [ref]$mi)) { return $true }
        foreach ($s in $script:screensForHandles) {
            if ($s.X -eq $mi.rcMonitor.Left -and $s.Y -eq $mi.rcMonitor.Top) {
                $script:actualBarHidden[$s.Name] = -not [YasbBarWatchWin32]::IsWindowVisible($hWnd)
                break
            }
        }
        return $true
    }
    [void][YasbBarWatchWin32]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:actualBarHidden
}

# The watcher must not hide a bar that YASB is configured to keep visible. Read
# each bar's `screens` list and `hide_on_fullscreen` flag from config.yaml once at
# startup; screens missing from the map default to hiding so an unparsed config
# cannot silently disable the game-monitor behaviour.
function Get-HideOnFullscreenScreens {
    $map = @{}
    $path = 'C:\Users\Brandon\.config\yasb\config.yaml'
    if (-not (Test-Path $path)) { return $map }

    $inBars = $false
    $screens = New-Object System.Collections.Generic.List[string]
    $hide = $false
    foreach ($line in (Get-Content -LiteralPath $path)) {
        if ($line -match '^bars:\s*$') { $inBars = $true; continue }
        if (-not $inBars) { continue }
        if ($line -match '^\S') {
            # Left the bars block (e.g. the top-level widgets: key).
            foreach ($n in $screens) { $map[$n] = $hide }
            break
        }
        if ($line -match '^\s{2}[^\s:][^:]*:\s*$') {
            # New bar block; flush the previous one.
            foreach ($n in $screens) { $map[$n] = $hide }
            $screens.Clear()
            $hide = $false
            continue
        }
        if ($line -match '^\s{4}-\s*(.+?)\s*$') {
            $screens.Add($Matches[1])
            continue
        }
        if ($line -match '^\s{6}hide_on_fullscreen:\s*(\S+)') {
            $hide = $Matches[1].ToLower() -in @('true', 'yes', 'on', '1')
        }
    }
    if ($inBars) { foreach ($n in $screens) { $map[$n] = $hide } }
    return $map
}

function Test-ImmersiveWindow([IntPtr]$hWnd) {
    if ($hWnd -eq [IntPtr]::Zero) { return $false }
    if (-not [YasbBarWatchWin32]::IsWindowVisible($hWnd)) { return $false }

    $title = New-Object System.Text.StringBuilder 256
    [void][YasbBarWatchWin32]::GetWindowText($hWnd, $title, 256)
    if ($title.Length -eq 0) { return $false }

    $class = New-Object System.Text.StringBuilder 256
    [void][YasbBarWatchWin32]::GetClassName($hWnd, $class, 256)
    $cls = $class.ToString()
    # Komorebi draws full-size WS_POPUP border overlays around windows; they look
    # like borderless-fullscreen windows but are never the user's immersive window.
    if (($script:excludedClasses -contains $cls) -or $cls.EndsWith('QWindowIcon') -or $cls.StartsWith('komoborder')) { return $false }

    $wpid = 0
    [void][YasbBarWatchWin32]::GetWindowThreadProcessId($hWnd, [ref]$wpid)
    if ($script:yasbIds -contains $wpid) { return $false }
    $proc = Get-Process -Id $wpid -ErrorAction SilentlyContinue
    if ($proc -and $proc.ProcessName -in @('ApplicationFrameHost', 'SystemSettings')) { return $false }

    $rect = New-Object YasbBarWatchWin32+RECT
    [void][YasbBarWatchWin32]::GetWindowRect($hWnd, [ref]$rect)
    $monitor = [YasbBarWatchWin32]::MonitorFromWindow($hWnd, 2)
    $mi = New-Object YasbBarWatchWin32+MONITORINFO
    $mi.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($mi)
    if (-not [YasbBarWatchWin32]::GetMonitorInfo($monitor, [ref]$mi)) { return $false }

    $monW = $mi.rcMonitor.Right - $mi.rcMonitor.Left
    $monH = $mi.rcMonitor.Bottom - $mi.rcMonitor.Top
    $winW = $rect.Right - $rect.Left
    $winH = $rect.Bottom - $rect.Top

    # Maximized windows are always immersive.
    if ([YasbBarWatchWin32]::IsZoomed($hWnd)) { return $true }

    # Fullscreen games whose window style is not WS_POPUP still deserve the
    # whole monitor. Require 80% coverage so small windowed instances do not
    # hide the bar.
    if ($script:immersiveIds -contains $wpid -and
        $winW -ge ($monW * 0.8) -and $winH -ge ($monH * 0.8)) {
        return $true
    }

    # A window that merely covers its monitor only counts when it is a WS_POPUP
    # window (true borderless fullscreen). This keeps a normal near-fullscreen
    # window (editor, browser) from accidentally hiding the bar.
    if ($winW -lt ($monW - 8) -or $winH -lt ($monH - 8)) { return $false }

    $style = [YasbBarWatchWin32]::GetWindowLong($hWnd, -16)
    # WS_POPUP = 0x80000000. Use the decimal literal so PowerShell parses it as
    # Int64 instead of a negative Int32 (which breaks uint32 masking).
    return ((($style -band 2147483648) -ne 0))
}

# A full-monitor borderless/popup window is a game or media player, not a normal
# tiled app. Mark it as a game so its monitor keeps the bar hidden even when the
# game is not the foreground window, and so its workspace loses the 1px padding
# that would otherwise draw a line around it.
function Test-GameWindow([IntPtr]$hWnd) {
    $wpid = 0
    [void][YasbBarWatchWin32]::GetWindowThreadProcessId($hWnd, [ref]$wpid)
    if ($script:immersiveIds -contains $wpid) { return $true }
    # A maximized app is captionless too, but it is not a fullscreen game.
    if ([YasbBarWatchWin32]::IsZoomed($hWnd)) { return $false }

    $rect = New-Object YasbBarWatchWin32+RECT
    [void][YasbBarWatchWin32]::GetWindowRect($hWnd, [ref]$rect)
    $monitor = [YasbBarWatchWin32]::MonitorFromWindow($hWnd, 2)
    $mi = New-Object YasbBarWatchWin32+MONITORINFO
    $mi.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($mi)
    if (-not [YasbBarWatchWin32]::GetMonitorInfo($monitor, [ref]$mi)) { return $false }

    $monW = $mi.rcMonitor.Right - $mi.rcMonitor.Left
    $monH = $mi.rcMonitor.Bottom - $mi.rcMonitor.Top
    $winW = $rect.Right - $rect.Left
    $winH = $rect.Bottom - $rect.Top
    # A game fills the monitor. A tiled window only fills the work area, which is
    # smaller than the monitor while the bar is reserved, so it never matches.
    if ($winW -lt ($monW - 8) -or $winH -lt ($monH - 8)) { return $false }

    $style = [YasbBarWatchWin32]::GetWindowLong($hWnd, -16)
    $popup = (($style -band 2147483648) -ne 0)
    $borderless = (($style -band 0x00C00000) -eq 0)
    return ($popup -or $borderless)
}

function Get-ImmersiveMonitors {
    $script:filled = @{}
    $script:gameFilled = @{}
    $script:gameWindows = @{}
    $cb = [YasbBarWatchWin32+EnumProc] {
        param($hWnd, $data)
        if (Test-ImmersiveWindow $hWnd) {
            $hMon = [YasbBarWatchWin32]::MonitorFromWindow($hWnd, 2)
            $script:filled[$hMon] = $true
            if (Test-GameWindow $hWnd) {
                $script:gameFilled[$hMon] = $true
                $script:gameWindows[$hWnd] = $true
            }
        }
        return $true
    }
    [void][YasbBarWatchWin32]::EnumWindows($cb, [IntPtr]::Zero)
    return @{ All = $script:filled; Game = $script:gameFilled; GameWindows = $script:gameWindows }
}

$screens = Get-Screens
$script:hideOnFullscreenScreens = Get-HideOnFullscreenScreens
$activeHandle = [IntPtr]::Zero
$hasCandidate = $false
$candidateHandle = [IntPtr]::Zero
$candidateTicks = 0
$lastYasbId = 0
$lastKomorebiId = 0
$script:barHidden = @{}
$script:primaryOffset = $null
$script:secondaryOffsetTop = $null
$script:secondaryOffsetBottom = $null
$script:settleUntil = [datetime]::MinValue
$script:defaultPadding = Get-DefaultPadding
$script:paddingDirty = $true
$loopTicks = 0
Assert-Start11AutoHideCompatibility

while ($true) {
    if (-not (Test-Path $pauseFile)) {
        $yasb = Get-Process -Name yasb -ErrorAction SilentlyContinue | Select-Object -First 1
        $yasbId = if ($yasb) { $yasb.Id } else { 0 }
        $script:yasbIds = @(Get-Process -Name yasb -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
        $script:immersiveIds = @(Get-Process -Name $script:immersiveProcessNames -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
        if ($screens.Count -eq 0) { $screens = Get-Screens }

        $komorebi = Get-Process -Name komorebi -ErrorAction SilentlyContinue | Select-Object -First 1
        $komorebiId = if ($komorebi) { $komorebi.Id } else { 0 }
        if ($komorebiId -ne $lastKomorebiId) {
            $lastKomorebiId = $komorebiId
            if ($komorebiId -ne 0) {
                # A fresh komorebi loses runtime offsets, so re-apply the one
                # that matches the current primary bar state.
                $script:defaultPadding = Get-DefaultPadding
                $script:paddingDirty = $true
                Set-PrimaryWorkAreaOffset -BarHidden ([bool]$script:barHidden['Odyssey G7']) -Force $true
                Set-SecondaryWorkAreaOffset -Force $true
            }
        }

        if ($yasbId -ne $lastYasbId) {
            # A fresh YASB shows all bars and may re-number screens. Refresh the
            # cached handles and reset local visibility state so nothing is left
            # stuck in the old state.
            $lastYasbId = $yasbId
            if ($yasbId -ne 0) {
                Write-WatchLog "YASB process $yasbId; re-evaluating bars"
                $screens = Get-Screens
                $script:hideOnFullscreenScreens = Get-HideOnFullscreenScreens
                $script:barHidden = @{}
                foreach ($s in $screens) { $script:barHidden[$s.Name] = $false }
                # A fresh YASB shows its bar, so reserve space again until an
                # immersive window proves otherwise.
                Set-PrimaryWorkAreaOffset -BarHidden $false
                # A fresh YASB creates its bar windows after the CLI is ready.
                # Wait before issuing hide/show so commands are not lost.
                $script:settleUntil = (Get-Date).AddSeconds(3)
            }
        }

        if ((Get-Date) -lt $script:settleUntil) {
            Start-Sleep -Milliseconds $intervalMs
            continue
        }

        if ($yasbId -ne 0) {
            $immersive = Get-ImmersiveMonitors
            $filled = $immersive.All
            Sync-GamePadding $immersive.GameWindows
            $fg = [YasbBarWatchWin32]::GetForegroundWindow()
            $fgMonitor = [IntPtr]::Zero
            if (Test-ImmersiveWindow $fg) {
                $fgMonitor = [YasbBarWatchWin32]::MonitorFromWindow($fg, 2)
            }

            $gameMonitor = [IntPtr]::Zero
            foreach ($hMon in $immersive.Game.Keys) {
                $gameMonitor = $hMon
                break
            }

            # A known fullscreen game gets priority even when it is not focused;
            # otherwise only the focused immersive window can select a monitor.
            # Stay with the current one while its immersive window still exists.
            if ($gameMonitor -ne [IntPtr]::Zero) {
                $target = $gameMonitor
            }
            elseif ($fgMonitor -ne [IntPtr]::Zero -and $filled[$fgMonitor]) {
                $target = $fgMonitor
            }
            elseif ($activeHandle -ne [IntPtr]::Zero -and $filled[$activeHandle]) {
                $target = $activeHandle
            }
            else {
                $target = [IntPtr]::Zero
            }

            # Hysteresis: require the target to hold steady before switching.
            if ($target -eq $activeHandle) {
                $hasCandidate = $false
                $candidateTicks = 0
            }
            elseif ($hasCandidate -and $target -eq $candidateHandle) {
                $candidateTicks++
            }
            else {
                $hasCandidate = $true
                $candidateHandle = $target
                $candidateTicks = 1
            }
            if ($hasCandidate -and $candidateTicks -ge $switchDwellTicks) {
                $activeHandle = $candidateHandle
                $hasCandidate = $false
                $candidateTicks = 0
            }

            $actualBars = Get-ActualBarHidden
            foreach ($s in $screens) {
                if ($s.Handle -eq [IntPtr]::Zero) { continue }
                # Only bars that opted into hide_on_fullscreen may be hidden. The
                # secondary bar sets it false and must stay visible even while a
                # window fills its monitor.
                $canHide = $true
                if ($script:hideOnFullscreenScreens.ContainsKey($s.Name)) {
                    $canHide = [bool]$script:hideOnFullscreenScreens[$s.Name]
                }
                $desiredHidden = ($canHide -and $activeHandle -ne [IntPtr]::Zero -and $s.Handle -eq $activeHandle)
                # Trust the real window state when available so an external
                # hide/show cannot leave the cached state (and the bar) stuck.
                if ($actualBars.ContainsKey($s.Name)) {
                    $script:barHidden[$s.Name] = [bool]$actualBars[$s.Name]
                }
                $isHidden = [bool]$script:barHidden[$s.Name]

                if ($desiredHidden -and -not $isHidden) {
                    & $yasbc hide-bar --screen $s.Name | Out-Null
                    $script:barHidden[$s.Name] = $true
                    if ($s.Name -eq 'Odyssey G7') { Set-PrimaryWorkAreaOffset -BarHidden $true }
                    Write-WatchLog "$($s.Name): immersive window; bar hidden"
                }
                elseif (-not $desiredHidden -and $isHidden) {
                    # Another process can hide the bar immediately. While that
                    # window is still settling into a monitor with an immersive
                    # window, leave it hidden instead of flickering it back on.
                    # Bars that must stay visible (hide_on_fullscreen: false) skip
                    # this guard so they are restored immediately.
                    if ($canHide -and $filled.ContainsKey($s.Handle)) { continue }
                    & $yasbc show-bar --screen $s.Name | Out-Null
                    $script:barHidden[$s.Name] = $false
                    if ($s.Name -eq 'Odyssey G7') { Set-PrimaryWorkAreaOffset -BarHidden $false }
                    Write-WatchLog "$($s.Name): no immersive window; bar shown"
                }
            }
        }

        # Reconcile the primary offset periodically instead of only on bar
        # transitions. This catches external changes (a manual komorebic call, a
        # leftover helper, a fresh komorebi) without querying state every tick.
        $loopTicks++
        if ($loopTicks -ge 14) {
            $loopTicks = 0
            Assert-Start11AutoHideCompatibility
            $g7Hidden = $false
            if ($script:barHidden.ContainsKey('Odyssey G7')) {
                $g7Hidden = [bool]$script:barHidden['Odyssey G7']
            }
            Set-PrimaryWorkAreaOffset -BarHidden $g7Hidden
            Set-SecondaryWorkAreaOffset
        }
        try { [System.IO.File]::WriteAllText('C:\Users\Brandon\.config\yasb\yasb-bar-watch.heartbeat', (Get-Date -Format o)) } catch { }
    }
    Start-Sleep -Milliseconds $intervalMs
}



