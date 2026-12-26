# Starts Komorebi, YASB, and the helper watchers in the right order.
#
# Launched hidden at logon by the Scheduled Task \Dotfiles\Start Shell
# (interactive user, MultipleInstances=IgnoreNew, conhost --headless powershell).
# The script is idempotent: it only starts helpers that are not already running.

$ErrorActionPreference = 'SilentlyContinue'
. 'C:\Users\Brandon\.config\startup\HiddenProcess.ps1'

$log = 'C:\Users\Brandon\.config\startup\startup.log'
function Write-StartupLog([string]$message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') $message" |
        Out-File -FilePath $log -Append -Encoding ascii
}

$script:mutex = New-Object System.Threading.Mutex($false, 'Local\StartShellLauncher')
if (-not $script:mutex.WaitOne(0)) {
    Write-StartupLog 'another launcher is already running; exiting'
    exit
}

function Invoke-Startup {
    $komorebic = 'C:\Program Files\komorebi\bin\komorebic.exe'
    $komorebiStart = 'C:\Program Files\komorebi\bin\komorebic-no-console.exe'
    $komorebiDir = 'C:\Program Files\komorebi\bin'
    $yasb = 'C:\Program Files\YASB\yasb.exe'
    $yasbDir = 'C:\Program Files\YASB'
    $powershell = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'

    Write-StartupLog 'launcher started'

    # Wait for Explorer and the taskbar. This script is already hidden, so the
    # wait does not hold up logon or show a window.
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public class StartupShellCheck {
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
}
'@

    $deadline = (Get-Date).AddSeconds(120)
    while ((Get-Date) -lt $deadline) {
        if ([StartupShellCheck]::FindWindow('Shell_TrayWnd', $null) -ne [IntPtr]::Zero) {
            break
        }
        Start-Sleep -Milliseconds 250
    }
    Start-Sleep -Seconds 1
    Write-StartupLog 'shell ready'

    if (Get-Process -Name komorebi -ErrorAction SilentlyContinue) {
        Write-StartupLog 'komorebi already running'
    }
    else {
        $p = Start-HiddenProcess -FilePath $komorebiStart -ArgumentList 'start --whkd --clean-state' -WorkingDirectory $komorebiDir
        Write-StartupLog "komorebi launcher started (pid $($p.Id))"
        [void]$p.WaitForExit(10000)

        $ready = $false
        $deadline = (Get-Date).AddSeconds(45)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 500
            $state = Invoke-HiddenProcess -FilePath $komorebic -ArgumentList 'state' -WorkingDirectory $komorebiDir
            if ($state.ExitCode -eq 0) {
                $ready = $true
                break
            }
        }
        if ($ready) { Write-StartupLog 'komorebi ready' }
        else { Write-StartupLog 'komorebi did not become ready in time' }
    }

    if (Get-Process -Name yasb -ErrorAction SilentlyContinue) {
        Write-StartupLog 'yasb already running'
    }
    else {
        $p = Start-HiddenProcess -FilePath $yasb -WorkingDirectory $yasbDir
        Write-StartupLog "yasb started (pid $($p.Id))"
        Start-Sleep -Seconds 2
    }

    $helpers = @(
        @{ File = 'C:\Users\Brandon\.config\yasb\yasb-bar-watch.ps1';    Dir = 'C:\Users\Brandon\.config\yasb' },
        @{ File = 'C:\Users\Brandon\.config\whkd\watch-whkd.ps1';        Dir = 'C:\Users\Brandon\.config\whkd' },
        @{ File = 'C:\Users\Brandon\.config\whkd\game-hotkey-guard.ps1'; Dir = 'C:\Users\Brandon\.config\whkd' },
        @{ File = 'C:\Users\Brandon\.config\komorebi\drag-divider.ps1';  Dir = 'C:\Users\Brandon\.config\komorebi' }
    )

    foreach ($helper in $helpers) {
        $needle = [regex]::Escape($helper.File)
        $running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
            Where-Object { $_.CommandLine -and $_.CommandLine -match $needle }
        if ($running) {
            Write-StartupLog "$($helper.File) already running"
            continue
        }

        $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $helper.File + '"'
        $p = Start-HiddenProcess -FilePath $powershell -ArgumentList $arguments -WorkingDirectory $helper.Dir
        Write-StartupLog "started $($helper.File) (pid $($p.Id))"
    }

    # The watchdog goes last so it sees the helpers that are already running.
    $watchdog = 'C:\Users\Brandon\.config\yasb\watch-yasb-helpers.ps1'
    $needle = [regex]::Escape($watchdog)
    $running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -match $needle }
    if ($running) {
        Write-StartupLog 'watch-yasb-helpers already running'
    }
    else {
        $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $watchdog + '"'
        $p = Start-HiddenProcess -FilePath $powershell -ArgumentList $arguments -WorkingDirectory 'C:\Users\Brandon\.config\yasb'
        Write-StartupLog "started $watchdog (pid $($p.Id))"
    }

    # One-shot reconciliation: catch visible windows komorebi missed at logon.
    $reconcile = 'C:\Users\Brandon\.config\startup\komorebi-reconcile.ps1'
    $needle = [regex]::Escape($reconcile)
    $running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -match $needle }
    if ($running) {
        Write-StartupLog 'komorebi-reconcile already running'
    }
    else {
        $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $reconcile + '"'
        $p = Start-HiddenProcess -FilePath $powershell -ArgumentList $arguments -WorkingDirectory 'C:\Users\Brandon\.config\startup'
        Write-StartupLog "started $reconcile (pid $($p.Id))"
    }

    Write-StartupLog 'launcher done'
}

try {
    Invoke-Startup
}
catch {
    Write-StartupLog "ERROR: $($_.Exception.Message)"
}
