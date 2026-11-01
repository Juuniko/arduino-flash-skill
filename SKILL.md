---
name: arduino-flash
description: Compile and upload Arduino/ESP32 sketches with arduino-cli in a visible terminal window, capture timestamped serial output to a log Claude can read, send serial input, and open sketches in the Arduino IDE. Use when the user asks to flash, upload, compile and upload, monitor or read serial, watch a board for N seconds, send a command to a board, or open a sketch in the Arduino IDE. Windows only.
---

# Arduino flash & serial monitor

Two scripts live next to this file (`~/.claude/skills/arduino-flash/`):

- `flash.ps1` - compile (verbose) + upload, then a serial monitor. Everything shown is also written to `logs\<Sketch>-<Port>.log` in the project folder.
- `send.ps1` - an input pane; each typed line is queued in `logs\<Sketch>-<Port>.send` and the monitor sends it to the board.

The user watches the window; Claude reads the log file. Never open the COM port directly from Claude's shell: the port can only have one owner, and opening it can reset ESP32 boards with native USB.

## Before flashing

- **Never guess the COM port or the board.** The user has many boards connected; ask which port and which board if not given in this conversation. Do not auto-detect ports.
- `-Sketch` is the sketch **folder** name (it must match its `.ino`), relative to the project folder.
- `-Board` is the full FQBN including Tools-menu options, comma-separated, e.g.
  `esp32:esp32:esp32c3:CDCOnBoot=cdc` or `esp32:esp32:esp32s3:CDCOnBoot=cdc,EraseFlash=all`.
  - Boards plugged into the chip's native USB port need `CDCOnBoot=cdc`, or the monitor shows nothing. A board's USB ID `303A:xxxx` means native USB.
  - List a board's options with `arduino-cli board details -b <fqbn>`. Use the arduino-cli bundled with Arduino IDE 2 (no standalone install): `<IDE folder>\resources\app\lib\backend\resources\arduino-cli.exe`, where the IDE folder is `%ProgramFiles%\Arduino IDE` or `%LOCALAPPDATA%\Programs\Arduino IDE`. flash.ps1 finds it automatically.
- The first build for a new sketch/FQBN combination takes several minutes (full core build into `build\`); later builds take seconds. Changing any option in the FQBN means a new build folder.
- Add `logs/` and `build/` to the project's `.gitignore` if they aren't there.

## Launching (always from the project folder)

Default: Windows Terminal, monitor on top and input pane below. One window per board; for several boards run one launch per board.

```powershell
$dir = "<project folder>"; $skill = "$env:USERPROFILE\.claude\skills\arduino-flash"
Start-Process wt.exe -ArgumentList "new-tab --title `"<Sketch> -> <Port>`" -d `"$dir`" powershell -NoExit -ExecutionPolicy Bypass -File `"$skill\flash.ps1`" -Sketch <Sketch> -Port <Port> -Board <FQBN> ; split-pane -H --size 0.15 --title `"send -> <Port>`" -d `"$dir`" powershell -NoExit -ExecutionPolicy Bypass -File `"$skill\send.ps1`" -Sketch <Sketch> -Port <Port>"
```

In Windows Terminal, long lines (verbose compiler commands) are cut to the window width with `…`; the log keeps them whole.
If the user wants full-width lines with a horizontal scrollbar instead, use the classic console (no input pane):

```powershell
Start-Process conhost.exe -WorkingDirectory $dir -ArgumentList "powershell -NoExit -ExecutionPolicy Bypass -File `"$skill\flash.ps1`" -Sketch <Sketch> -Port <Port> -Board <FQBN>"
```

Options:
- `-MonitorOnly` - skip compile/upload, just monitor (`-Board` not needed).
- `-MonitorSeconds N` - stop after N seconds. Launch **without** `-NoExit` (and without the split pane) so the window closes itself.
- `-NoMonitor` - upload only.

The script closes older flash.ps1/send.ps1 windows on the same port itself, then checks the port is free before compiling.

## Reading results

Wait for the result in a loop, then read the log. `Select-String` is case-insensitive by default, and the first line is `=== Upload ...`, so match case-sensitively:

```powershell
$log = "$dir\logs\<Sketch>-<Port>.log"
$end = (Get-Date).AddMinutes(5)
while ((Get-Date) -lt $end) { if (Select-String -Path $log -Pattern "=== (UPLOAD (OK|FAILED)|PORT BUSY)" -CaseSensitive -Quiet) { break }; Start-Sleep 3 }
Start-Sleep 15   # let some serial output arrive
Get-Content $log | Where-Object { $_ -cmatch "^=== |^    |Sketch uses|fatal|\] " -and $_ -notmatch "Writing at" }
```

Use `run_in_background` for first builds (minutes). Serial lines look like `[HH:mm:ss.fff] text`; lines sent to the board look like `[...] >>> text`.
To collect for N seconds while the monitor is already running: note the log's line count, wait N seconds, read only the new lines.

Log markers: `=== UPLOAD OK`, `=== UPLOAD FAILED (exit n)`, `=== PORT BUSY ...`, `=== <Port> disconnected ...` / `reconnected ...` (the monitor survives unplugging and board resets), `=== Monitor stopped after N s`.

## Sending to the board

The user types in the bottom pane. Claude can send too by appending a line to the queue file while the monitor runs:

```powershell
Add-Content -Path "$dir\logs\<Sketch>-<Port>.send" -Value "<command>" -Encoding UTF8
```

Each line is sent with `\n`. The sketch must read `Serial` for this to do anything.

## Opening sketches in the Arduino IDE

Launching `Arduino IDE.exe` directly from Claude's shell exits with code 1 (sandbox). Open the `.ino` through Explorer instead, so it starts like a double-click:

```powershell
explorer.exe "<project folder>\<Sketch>\<Sketch>.ino"
```

If nothing appears, the IDE may be stuck running with no windows. Ask the user to end "Arduino IDE" in Task Manager (Claude isn't allowed to kill it), then retry.

## Known problems

- `PORT BUSY` is usually the Arduino IDE's Serial Monitor. The script can't close it; ask the user to close that panel.
- On ESP32-C3/S3 native USB, opening the monitor resets the board once. So `-MonitorOnly` reboots a running board.
- In a sketch, `Serial.print` can block when no monitor is reading a native-USB port and the buffer fills, which stalls HTTP handlers and similar code. Fix it with `Serial.setTxTimeoutMs(0)` under `#if ARDUINO_USB_CDC_ON_BOOT`.
- The user can run the scripts themselves to save tokens; then only read the log when asked.
