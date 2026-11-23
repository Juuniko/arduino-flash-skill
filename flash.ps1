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
#
# File sharing: the log and the .send queue are only ever opened with FileShare ReadWrite+Delete,
# and the log stays open for the whole run. Add-Content/Set-Content are not used on them because
# they fail whenever another process (a reader, send.ps1, antivirus) has the file open.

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

# Open a file so other processes can still read, append and delete it. Retries briefly,
# because antivirus/indexer may hold a just-written file for a moment.
function Open-Shared([string]$path, [IO.FileMode]$mode, [IO.FileAccess]$access, [int]$tries = 20) {
  for ($i = 1; ; $i++) {
    try { return New-Object IO.FileStream($path, $mode, $access, ([IO.FileShare]'ReadWrite, Delete')) }
    catch { if ($i -ge $tries) { throw }; Start-Sleep -Milliseconds 50 }
  }
}

$root = (Get-Location).Path  # project folder: sketch folders, logs\ and build\ live here
$logDir = Join-Path $root "logs"
New-Item -ItemType Directory -Force $logDir | Out-Null
$log = Join-Path $logDir "$Sketch-$Port.log"
$logWriter = New-Object IO.StreamWriter((Open-Shared $log ([IO.FileMode]::Create) ([IO.FileAccess]::Write)), (New-Object Text.UTF8Encoding($true)))
$logWriter.AutoFlush = $true  # every line reaches the file immediately, even if the window is closed

$truncate = $false  # set below when the window can't scroll sideways

function Log([string]$line) {
  $shown = $line
  if ($truncate) {
    # Cut to the current window width (re-read each line, so resizing works); log keeps the full line
    $w = $host.UI.RawUI.WindowSize.Width - 1
    if ($w -gt 1 -and $shown.Length -gt $w) { $shown = $shown.Substring(0, $w - 1) + [char]0x2026 }
  }
  Write-Host $shown
  $logWriter.WriteLine($line)
}

$serial = $null
try {
  # First line identifies this run, so a reader can tell it from a previous run's log
  Log "=== Run started $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff')"

  # arduino-cli bundled with Arduino IDE 2 (all-users or per-user install)
  $cli = @(
    "$env:ProgramFiles\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe",
    "$env:LOCALAPPDATA\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe"
  ) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $MonitorOnly -and -not $cli) {
    Log "=== ERROR: Arduino IDE 2 not found (looked in Program Files and %LOCALAPPDATA%\Programs)."
    return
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
    $exit = $LASTEXITCODE
    Log $(if ($exit -eq 0) { "=== UPLOAD OK" } else { "=== UPLOAD FAILED (exit $exit)" })

    if ($exit -ne 0 -or $NoMonitor) { return }
    Start-Sleep -Seconds 2  # let the board re-enumerate after reset
  }

  $stopAt = if ($MonitorSeconds -gt 0) { (Get-Date).AddSeconds($MonitorSeconds) } else { [datetime]::MaxValue }
  $until = if ($MonitorSeconds -gt 0) { "for $MonitorSeconds s" } else { "(close window or Ctrl+C to stop)" }

  # Lines queued by send.ps1; start empty so old commands aren't re-sent.
  # Read by byte offset: only whole lines (ending in LF) are taken, and a failed read just waits for the next round.
  $send = Join-Path $logDir "$Sketch-$Port.send"
  (Open-Shared $send ([IO.FileMode]::Create) ([IO.FileAccess]::Write)).Dispose()
  $sendPos = [long]0

  Log "=== Serial monitor on $Port @ $Baud $until at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
  $serial = New-Object System.IO.Ports.SerialPort $Port, $Baud
  $serial.Encoding = New-Object Text.UTF8Encoding($false)  # default is ASCII, which turns non-ASCII into '?'
  $serial.DtrEnable = $true
  $serial.RtsEnable = $false  # avoid resetting the board into download mode
  $pending = ""      # partial line waiting for its newline
  $lastRx = Get-Date # when $pending last grew
  $disconnected = $false
  $flushed = $false  # last partial line was shown before its newline arrived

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
      if ($pending) { Log ("[{0}] {1}" -f $lastRx.ToString('HH:mm:ss.fff'), $pending.TrimEnd("`r")); $pending = "" }
      Log "=== $Port disconnected at $(Get-Date -Format 'HH:mm:ss'), waiting for it to come back..."
      $disconnected = $true
      $flushed = $false
      try { $serial.Close() } catch { }
      continue
    }
    if ($chunk) {
      $parts = ($pending + $chunk) -split "`n"
      # every part except the last is a complete line. If the previous text was flushed
      # without its newline, the newline that finally arrives just ends it: skip that empty line.
      $first = if ($flushed -and $parts[0].TrimEnd("`r") -eq "") { 1 } else { 0 }
      $flushed = $false
      for ($i = $first; $i -lt $parts.Count - 1; $i++) {
        Log ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $parts[$i].TrimEnd("`r"))
      }
      $pending = $parts[-1]
      $lastRx = Get-Date
    } elseif ($pending -and ((Get-Date) - $lastRx).TotalMilliseconds -ge 300) {
      # Text without a newline (prompts, "....." progress dots): show it after 300 ms of quiet
      Log ("[{0}] {1}" -f $lastRx.ToString('HH:mm:ss.fff'), $pending.TrimEnd("`r"))
      $pending = ""
      $flushed = $true
    }

    # Send lines queued by send.ps1 (or anything else appending to the .send file)
    $fs = $null
    try { $fs = Open-Shared $send ([IO.FileMode]::Open) ([IO.FileAccess]::Read) 1 } catch { }
    if ($fs) {
      $cmds = @()
      try {
        if ($fs.Length -lt $sendPos) { $sendPos = 0 }  # file was emptied by someone else
        if ($fs.Length -gt $sendPos) {
          $fs.Position = $sendPos
          $buf = New-Object byte[] ($fs.Length - $sendPos)
          $n = $fs.Read($buf, 0, $buf.Length)
          $lastLf = -1
          for ($j = $n - 1; $j -ge 0; $j--) { if ($buf[$j] -eq 10) { $lastLf = $j; break } }
          if ($lastLf -ge 0) {
            $text = [Text.Encoding]::UTF8.GetString($buf, 0, $lastLf + 1).TrimStart([char]0xFEFF)
            $sendPos += $lastLf + 1
            $lines = $text -split "`r?`n"
            $cmds = $lines[0..($lines.Count - 2)]  # last element is the empty string after the final LF
          }
        }
      } catch { } finally { $fs.Dispose() }
      foreach ($cmd in $cmds) {
        try {
          $serial.Write($cmd + "`n")
          Log ("[{0}] >>> {1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $cmd)
        } catch {
          Log "=== Not sent ($Port not connected): $cmd"
        }
      }
    }
    Start-Sleep -Milliseconds 100
  }
  if ($pending) { Log ("[{0}] {1}" -f $lastRx.ToString('HH:mm:ss.fff'), $pending.TrimEnd("`r")) }
  Log "=== Monitor stopped after $MonitorSeconds s"
} finally {
  if ($serial -and $serial.IsOpen) { $serial.Close() }
  $logWriter.Dispose()
}
