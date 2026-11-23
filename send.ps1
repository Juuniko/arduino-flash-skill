# Input pane for flash.ps1's serial monitor: each line typed here is queued in
# logs\<Sketch>-<Port>.send, and the monitor (which owns the COM port) sends it to the board.
#
#   .\send.ps1 -Sketch Gateway -Port COM18                 # typing pane
#   .\send.ps1 -Sketch Gateway -Port COM18 -Line "led on"  # queue one line and exit (exit code 1 if not queued)
#
# The queue is appended with FileShare ReadWrite+Delete and retried, because Add-Content fails
# whenever the monitor (or antivirus) has the file open.

param(
  [Parameter(Mandatory)] [string]$Sketch,
  [Parameter(Mandatory)] [string]$Port,
  [string]$Line
)

$send = Join-Path (Get-Location).Path "logs\$Sketch-$Port.send"  # run from the project folder
$portPattern = '-Port\s+' + [regex]::Escape($Port) + '(\s|$)'

function Send-Line([string]$text) {
  $monitor = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'flash\.ps1' -and $_.CommandLine -match $portPattern }
  if (-not $monitor) { Write-Host "  (no monitor running on $Port - not sent)" -ForegroundColor Yellow; return $false }
  $bytes = [Text.Encoding]::UTF8.GetBytes($text + "`n")
  $err = $null
  for ($i = 0; $i -lt 40; $i++) {   # up to ~1 s
    try {
      $fs = New-Object IO.FileStream($send, [IO.FileMode]::Append, [IO.FileAccess]::Write, ([IO.FileShare]'ReadWrite, Delete'))
      try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
      return $true
    } catch { $err = $_.Exception.InnerException; if (-not $err) { $err = $_.Exception }; Start-Sleep -Milliseconds 25 }
  }
  Write-Host "  (could not queue: $($err.Message))" -ForegroundColor Yellow
  return $false
}

if ($PSBoundParameters.ContainsKey('Line')) {
  if (Send-Line $Line) { exit 0 } else { exit 1 }
}

$host.UI.RawUI.WindowTitle = "send -> $Port"
Write-Host "Type a line and press Enter to send it to $Port ($Sketch)."
while ($true) {
  $typed = Read-Host "send"
  $null = Send-Line $typed
}
