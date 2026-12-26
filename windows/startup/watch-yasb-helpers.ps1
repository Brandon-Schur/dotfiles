# Keeps the YASB/whkd helper watchers alive.
#
# The helpers are started hidden by
# C:\Users\Brandon\.config\startup\start-shell.ps1 at logon. A watcher can
# still exit mid-session, so this watchdog checks every 10 seconds and
# restarts any helper that is no longer running.
$ErrorActionPreference = 'SilentlyContinue'

# Only one watchdog instance.
$script:mutex = New-Object System.Threading.Mutex($false, 'Local\WatchYasbHelpers')
if (-not $script:mutex.WaitOne(0)) { exit }

. 'C:\Users\Brandon\.config\startup\HiddenProcess.ps1'

$log = 'C:\Users\Brandon\.config\yasb\watch-yasb-helpers.log'
$intervalSeconds = 10
$powershell = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
$conhost = 'C:\Windows\System32\conhost.exe'

$helpers = @(
    @{
        Name = 'yasb-bar-watch'
        File = 'C:\Users\Brandon\.config\yasb\yasb-bar-watch.ps1'
        Dir  = 'C:\Users\Brandon\.config\yasb'
        Heartbeat = 'C:\Users\Brandon\.config\yasb\yasb-bar-watch.heartbeat'
        HeartbeatMaxMinutes = 10
    },
    @{
        Name = 'watch-whkd'
        File = 'C:\Users\Brandon\.config\whkd\watch-whkd.ps1'
        Dir  = 'C:\Users\Brandon\.config\whkd'
    },
    @{
        Name = 'game-hotkey-guard'
        File = 'C:\Users\Brandon\.config\whkd\game-hotkey-guard.ps1'
        Dir  = 'C:\Users\Brandon\.config\whkd'
    },
    @{
        Name = 'drag-divider'
        File = 'C:\Users\Brandon\.config\komorebi\drag-divider.ps1'
        Dir  = 'C:\Users\Brandon\.config\komorebi'
        Heartbeat = 'C:\Users\Brandon\.config\komorebi\drag-divider.heartbeat'
        HeartbeatMaxMinutes = 10
    }
)

while ($true) {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'")
    $cmdLines = @($procs | Select-Object -ExpandProperty CommandLine)

    foreach ($h in $helpers) {
        $needle = [regex]::Escape($h.File)
        $running = $false
        foreach ($line in $cmdLines) {
            if ($line -and $line -match $needle) {
                $running = $true
                break
            }
        }

        # The watcher can hang while its process stays alive. If YASB is running
        # and the watcher log has gone stale, restart it.
        if ($running -and $h.Heartbeat -and (Test-Path -LiteralPath $h.Heartbeat)) {
            $yasbRunning = [bool](Get-Process -Name yasb -ErrorAction SilentlyContinue)
            $paused = Test-Path 'C:\Users\Brandon\.config\yasb\yasb-bar-watch.pause'
            if ($yasbRunning -and -not $paused) {
                $age = (Get-Date) - (Get-Item -LiteralPath $h.Heartbeat).LastWriteTime
                if ($age.TotalMinutes -gt $h.HeartbeatMaxMinutes) {
                    foreach ($p in $procs) {
                        if ($p.CommandLine -and $p.CommandLine -match $needle) {
                            Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
                        }
                    }
                    $running = $false
                    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') restarted $($h.Name) (stale heartbeat: $([int]$age.TotalMinutes)m)" |
                        Out-File -FilePath $log -Append -Encoding ascii
                }
            }
        }

        if (-not $running) {
            $arguments = "--headless $powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$($h.File)`""
            Start-HiddenProcess -FilePath $conhost -ArgumentList $arguments -WorkingDirectory $h.Dir | Out-Null
            if (-not ($h.Heartbeat)) {
                "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') restarted $($h.Name)" |
                    Out-File -FilePath $log -Append -Encoding ascii
            } elseif (-not (Test-Path -LiteralPath $h.Heartbeat) -or ((Get-Date) - (Get-Item -LiteralPath $h.Heartbeat).LastWriteTime).TotalMinutes -le $h.HeartbeatMaxMinutes) {
                "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') restarted $($h.Name)" |
                    Out-File -FilePath $log -Append -Encoding ascii
            }
        }
    }

    Start-Sleep -Seconds $intervalSeconds
}
