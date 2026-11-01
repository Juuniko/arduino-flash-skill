# Compile + upload a sketch, then open a serial monitor. Everything shown is also
# written to logs\<Sketch>-<Port>.log so it can be read afterwards.
# Run it from the PROJECT folder (the one containing the sketch folders); logs\ and build\ go there.
#
#   flash.ps1 -Sketch Gateway    -Port COM18 -Board esp32:esp32:esp32c3:CDCOnBoot=cdc
#   flash.ps1 -Sketch SensorNode -Port COM17 -Board esp32:esp32:esp32s3:CDCOnBoot=cdc
#   flash.ps1 -Sketch Gateway -Port COM18 -MonitorOnly -MonitorSeconds 30   # just read serial for 30 s
#
# Lines appended to logs\<Sketch>-<Port>.send are sent to the board (LF-terminated) while monitoring.
# send.ps1 gives a typing pane for that; in Windows Terminal open it as a split pane:
#   wt new-tab powershell -NoExit -File flash.ps1 <args> ; split-pane -H --size 0.15 powershell -File send.ps1 -Sketch <S> -Port <P>
#
# Close the window (or Ctrl+C) to free the COM port before the next upload.

param(
  [Parameter(Mandatory)] [string]$Sketch,
  [Parameter(Mandatory)] [string]$Port,
  [string]$Board,
  [int]$Baud = 115200,
  [switch]$NoMonitor,
  [switch]$MonitorOnly,      # skip compile/upload
  [int]$MonitorSeconds = 0   # stop monitoring after this many seconds (0 = until closed)
)

if (-not $MonitorOnly -and -not $Board) { throw "-Board is required unless -MonitorOnly is used" }

# Close older flash.ps1 windows / send.ps1 panes on this port (only these scripts, never other apps).
# The age check spares the send.ps1 pane launched together with this run.
$portPattern = '-Port\s+' + [regex]::Escape($Port) + '(\s|$)'
$cutoff = (Get-Process -Id $PID).StartTime.AddSeconds(-3)
$others = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match $portPattern -and
    ($_.CommandLine -match 'flash\.ps1' -or ($_.CommandLine -match 'send\.ps1' -and $_.CreationDate -lt $cutoff)) }
# End them with exit code 0: Windows Terminal only auto-closes a tab/pane on a clean exit,
# and Stop-Process would leave "process exited with code 1" panes behind.
Add-Type -Namespace Win32 -Name Proc -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool TerminateProcess(IntPtr h, uint code);'
foreach ($p in $others) {
  Write-Host "Closing previous window on $Port (PID $($p.ProcessId))"
  try { [Win32.Proc]::TerminateProcess((Get-Process -Id $p.ProcessId -ErrorAction Stop).Handle, 0) | Out-Null }
  catch { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
}
if ($others) { Start-Sleep -Seconds 1 }  # give Windows a moment to release the port

# arduino-cli bundled with Arduino IDE 2 (all-users or per-user install)
$cli = @(
  "$env:ProgramFiles\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe",
  "$env:LOCALAPPDATA\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $cli) {
  Write-Host "=== Arduino IDE 2 not found (looked in Program Files and %LOCALAPPDATA%\Programs)." -ForegroundColor Red
  return
}
$root = (Get-Location).Path  # project folder: sketch folders, logs\ and build\ live here
$logDir = Join-Path $root "logs"
New-Item -ItemType Directory -Force $logDir | Out-Null
$log = Join-Path $logDir "$Sketch-$Port.log"
Set-Content -Path $log -Value "" -Encoding UTF8

$truncate = $false  # set below when the window can't scroll sideways

function Log([string]$line) {
  $shown = $line
  if ($truncate) {
    # Cut to the current window width (re-read each line, so resizing works); log keeps the full line
    $w = $host.UI.RawUI.WindowSize.Width - 1
    if ($w -gt 1 -and $shown.Length -gt $w) { $shown = $shown.Substring(0, $w - 1) + [char]0x2026 }
  }
  Write-Host $shown
  Add-Content -Path $log -Value $line -Encoding UTF8
}

$host.UI.RawUI.WindowTitle = "$Sketch -> $Port"
# Wide buffer = no line wrapping, horizontal scrollbar instead. Only the classic console
# (conhost) supports this; Windows Terminal throws, so long lines are cut to fit there.
try { $host.UI.RawUI.BufferSize = New-Object Management.Automation.Host.Size(2000, 9999) } catch { $truncate = $true }

# Fail fast if something else (e.g. Arduino IDE Serial Monitor) still holds the port
$probe = New-Object System.IO.Ports.SerialPort $Port, $Baud
try { $probe.Open(); $probe.Close() }
catch {
  Log "=== PORT BUSY: $Port is in use or missing ($($_.Exception.InnerException.Message))"
  Log "    Close any other Serial Monitor (Arduino IDE, PuTTY, ...) using $Port and try again."
  return
}

if (-not $MonitorOnly) {
  Log "=== Upload $Sketch to $Port ($Board) at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"

  # Fixed build folder per sketch+board so the ESP32 core is only compiled once
  $buildPath = Join-Path $root ("build\$Sketch-" + ($Board -replace '[:=,]', '_'))
  & $cli compile -v -u -p $Port -b $Board --build-path $buildPath (Join-Path $root $Sketch) 2>&1 |
    ForEach-Object { Log "$_" }
  $ok = $LASTEXITCODE -eq 0
  Log $(if ($ok) { "=== UPLOAD OK" } else { "=== UPLOAD FAILED (exit $LASTEXITCODE)" })

  if (-not $ok -or $NoMonitor) { return }
  Start-Sleep -Seconds 2  # let the board re-enumerate after reset
}

$stopAt = if ($MonitorSeconds -gt 0) { (Get-Date).AddSeconds($MonitorSeconds) } else { [datetime]::MaxValue }
$until = if ($MonitorSeconds -gt 0) { "for $MonitorSeconds s" } else { "(close window or Ctrl+C to stop)" }
Log "=== Serial monitor on $Port @ $Baud $until at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$serial = New-Object System.IO.Ports.SerialPort $Port, $Baud
$serial.DtrEnable = $true
$serial.RtsEnable = $false  # avoid resetting the board into download mode
$pending = ""  # partial line waiting for its newline
# Lines queued by send.ps1; start empty so old commands aren't re-sent
$send = Join-Path $logDir "$Sketch-$Port.send"
[IO.File]::WriteAllText($send, "")
$sentCount = 0
try {
  while ((Get-Date) -lt $stopAt) {
    # (Re)open the port; if the board was unplugged or reset, wait for it to come back
    if (-not $serial.IsOpen) {
      try { $serial.Open() }
      catch { Start-Sleep -Milliseconds 500; continue }
      if ($disconnected) { Log "=== $Port reconnected at $(Get-Date -Format 'HH:mm:ss')" }
      $disconnected = $false
    }
    try { $chunk = $serial.ReadExisting() }
    catch {
      Log "=== $Port disconnected at $(Get-Date -Format 'HH:mm:ss'), waiting for it to come back..."
      $disconnected = $true
      $pending = ""
      try { $serial.Close() } catch { }
      continue
    }
    if ($chunk) {
      $parts = ($pending + $chunk) -split "`n"
      # every part except the last is a complete line
      for ($i = 0; $i -lt $parts.Count - 1; $i++) {
        Log ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $parts[$i].TrimEnd("`r"))
      }
      $pending = $parts[-1]
    }

    # Send lines queued by send.ps1 (or anything else appending to the .send file)
    try { $queued = @(Get-Content -Path $send -Encoding UTF8 -ErrorAction Stop) } catch { $queued = @() }
    if ($queued.Count -lt $sentCount) { $sentCount = $queued.Count }  # file was reset
    for (; $sentCount -lt $queued.Count; $sentCount++) {
      $cmd = $queued[$sentCount]
      try {
        $serial.Write($cmd + "`n")
        Log ("[{0}] >>> {1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $cmd)
      } catch {
        Log "=== Not sent ($Port not connected): $cmd"
      }
    }
    Start-Sleep -Milliseconds 100
  }
  Log "=== Monitor stopped after $MonitorSeconds s"
} finally {
  if ($serial.IsOpen) { $serial.Close() }
}
