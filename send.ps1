# Input pane for flash.ps1's serial monitor: each line typed here is queued in
# logs\<Sketch>-<Port>.send, and the monitor (which owns the COM port) sends it to the board.
#
#   .\send.ps1 -Sketch Gateway -Port COM18

param(
  [Parameter(Mandatory)] [string]$Sketch,
  [Parameter(Mandatory)] [string]$Port
)

$send = Join-Path (Get-Location).Path "logs\$Sketch-$Port.send"  # run from the project folder
$portPattern = '-Port\s+' + [regex]::Escape($Port) + '(\s|$)'
$host.UI.RawUI.WindowTitle = "send -> $Port"
Write-Host "Type a line and press Enter to send it to $Port ($Sketch)."

while ($true) {
  $line = Read-Host "send"
  $monitor = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'flash\.ps1' -and $_.CommandLine -match $portPattern }
  if (-not $monitor) { Write-Host "  (no monitor running on $Port - not sent)" -ForegroundColor Yellow; continue }
  try { Add-Content -Path $send -Value $line -Encoding UTF8 -ErrorAction Stop }
  catch { Write-Host "  (could not queue: $($_.Exception.Message))" -ForegroundColor Yellow }
}
