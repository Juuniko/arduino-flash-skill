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

Launch and wait **in the same command**: take `$t0` before `Start-Process`, then wait until the log belongs to this run (its first line `=== Run started <time>` is newer than `$t0`) and has a finish line. The same pattern works in every mode: a flash finishes at `UPLOAD OK`/`FAILED` (written before `=== Serial monitor`), `-NoMonitor` at `UPLOAD OK`, and `-MonitorOnly` at `=== Serial monitor` (or `PORT BUSY`). Until the new flash.ps1 resets the log, it still holds the previous run's `UPLOAD OK`. Shell variables don't survive between commands, so a separate wait command would lose `$t0`. `Select-String` is case-insensitive by default, and `=== Upload ...` would match `UPLOAD`, so match case-sensitively:

```powershell
$log = "$dir\logs\<Sketch>-<Port>.log"
$t0 = Get-Date
Start-Process wt.exe ...   # launch line from above
$end = $t0.AddMinutes(15); $done = $false
while (-not $done -and (Get-Date) -lt $end) {
  $first = Get-Content $log -TotalCount 1 -ErrorAction SilentlyContinue
  $fresh = $first -match '^=== Run started (.+)$' -and [datetime]$Matches[1] -ge $t0
  $done = $fresh -and (Select-String -Path $log -Pattern "=== (UPLOAD (OK|FAILED)|PORT BUSY|ERROR|Serial monitor)" -CaseSensitive -Quiet)
  if (-not $done) { Start-Sleep 3 }
}
if (-not $done) { "=== WAIT TIMED OUT after 15 min - the run has not finished; the log below is partial" }
else { Start-Sleep 15 }   # let some serial output arrive
Get-Content $log | Where-Object { $_ -cmatch "^=== |^    |Sketch uses|fatal|error:|\] " -and $_ -notmatch "Writing at" }
```

Always run this with `run_in_background` when a first build is possible: foreground commands are cut off after 10 minutes, before the 15-minute cap. On `WAIT TIMED OUT`, check the window or the log's last lines before reporting anything. The build may just be slow.

The filter keeps the result markers, gcc `error:` lines, esptool `fatal` errors, the size summary and serial lines. On `UPLOAD FAILED`, look around the `error:` lines for context if needed.

Serial lines look like `[HH:mm:ss.fff] text`; lines sent to the board look like `[...] >>> text`.
Text without a newline (a `"> "` prompt, `Serial.print(".")` progress dots) is logged as its own line after 300 ms of quiet, so a line printed slowly can show up split in two.
Serial is decoded as UTF-8, so `°C` and other non-ASCII text come through intact.
To collect for N seconds while the monitor is already running: note the log's line count, wait N seconds, read only the new lines.

Log markers: `=== Run started <time>` (always the first line), `=== UPLOAD OK`, `=== UPLOAD FAILED (exit n)`, `=== PORT BUSY ...`, `=== ERROR: ...`, `=== <Port> disconnected ...` / `reconnected ...` (the monitor survives unplugging and board resets), `=== Monitor stopped after N s`.

Reading the log while the monitor writes it is safe: flash.ps1 keeps it open with full sharing. Never write to the log or the `.send` file with `Add-Content`/`Set-Content`: they fail whenever another process has the file open.

## Sending to the board

The user types in the bottom pane. Claude can send too, from the project folder, while the monitor runs:

```powershell
Set-Location "<project folder>"; & "$env:USERPROFILE\.claude\skills\arduino-flash\send.ps1" -Sketch <Sketch> -Port <Port> -Line "<command>"   # exit code 1 = not queued
```

Self-contained on purpose: `$dir`/`$skill` from the launch command don't exist in a later command.

Each line is sent with `\n` and shows in the log as `>>> <command>`. Send only after `=== Serial monitor` appears in the log: the monitor empties the queue when it starts, so anything queued during compile/upload is dropped. The sketch must read `Serial` for this to do anything.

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
