# ZXBridge Requirements Specification

## Free Pascal Windows Bridge for Qwen Code Interactive CLI and UnrealSpeccy

This document defines requirements for a Windows bridge tool, `zxbridge.exe`, written in Free Pascal.

The bridge allows an AI coding agent, such as Qwen Code interactive CLI, to automate ZX Spectrum / NedoOS / ZX-Evolution development workflows using the UnrealSpeccy emulator.

The bridge must expose deterministic, scriptable commands for:

- launching the emulator,
- loading snapshots/disks/tapes,
- sending keyboard input,
- capturing the emulator screen,
- converting screen output to machine-readable text,
- running automated tests,
- returning JSON results suitable for agent parsing.

---

## 1. Goal

The goal of the bridge is to make emulator-based development agent-controllable.

Qwen Code cannot directly see or control a GUI emulator window. Therefore, `zxbridge.exe` must provide a programmatic layer between the agent and UnrealSpeccy.

The intended workflow is:

```text
Qwen Code CLI
    |
    | runs shell commands
    v
zxbridge.exe
    |
    | controls window, process, screen, input
    v
UnrealSpeccy
    |
    | emulates
    v
ZX Spectrum / NedoOS / ZX-Evolution software
```

The bridge must allow commands such as:

```bash
zxbridge.exe doctor --json
zxbridge.exe launch --file build/app.sna --wait-window --json
zxbridge.exe screenshot --out out/screen.png --json
zxbridge.exe screen-text --out out/screen.txt --json
zxbridge.exe keys F1 Enter --json
zxbridge.exe run-script tests/boot.json --json
```

---

## 2. Scope

### 2.1 In scope

The bridge must support:

- Windows desktop automation for UnrealSpeccy.
- Launching and closing the emulator.
- Detecting emulator windows.
- Capturing screenshots of the emulator window or client area.
- Sending keyboard input.
- Mapping ZX Spectrum keys to PC keys.
- Converting screenshots to text.
- Running scripted automated tests.
- Returning machine-readable JSON.
- Reporting errors in a way useful for an AI agent.

### 2.2 Out of scope

The bridge is not required to:

- emulate the ZX Spectrum itself,
- modify UnrealSpeccy internals,
- require kernel-level drivers for the MVP,
- provide a full IDE,
- support macOS or Linux in this version,
- require internet access.

---

## 3. Target Environment

### 3.1 Operating system

Required:

- Windows 10 x64 or newer.
- Interactive desktop session.
- Logged-in user able to control the emulator window.

Should support:

- Windows 8.1 x64, if practical.
- High-DPI displays.
- Multiple monitors.
- Unicode paths.
- Paths containing spaces.

Must not require:

- administrator privileges, unless the emulator itself requires them,
- internet connectivity,
- installation into system directories.

---

### 3.2 Compiler and language

Required:

- Free Pascal Compiler, FPC 3.2.2 or newer.
- Target binary: Windows x86_64.
- Console application.
- Must compile without requiring manual GUI interaction.

Recommended:

- Compile from CI.
- Use warnings enabled.
- Produce a portable executable.
- Avoid installer requirements.
- Prefer single-file deployment where practical.

Expected binary:

```text
bin/zxbridge.exe
```

---

### 3.3 Emulator

Primary target:

- UnrealSpeccy for Windows.

The bridge must not assume that UnrealSpeccy has a full scripting API.

It must work using generic Windows automation techniques:

- process launching,
- window enumeration,
- window focus,
- screen capture,
- keyboard injection.

If UnrealSpeccy supports command-line loading of files, the bridge should use that feature.

---

## 4. Architecture Requirements

The bridge should be modular.

Recommended modules:

```text
src/
  zxbridge.lpr
  cli.pas
  config.pas
  jsonout.pas
  logger.pas
  winutils.pas
  windowmgr.pas
  processmgr.pas
  capture.pas
  input.pas
  keymap.pas
  macro.pas
  imagetext.pas
  ocr.pas
  compare.pas
  testrunner.pas
  state.pas
  httpd.pas
  stdioserver.pas
```

The bridge must support at least one of the following control modes:

### 4.1 One-shot CLI mode

Required.

Each command runs as a separate process.

Example:

```bash
zxbridge.exe screenshot --out out/screen.png --json
```

This mode is the most compatible with Qwen Code interactive CLI.

### 4.2 Persistent service mode

Optional but recommended.

The bridge can stay running and accept commands through:

- JSON-RPC over stdio,
- HTTP on localhost,
- named pipes.

Example:

```bash
zxbridge.exe serve --transport stdio --json
```

or:

```bash
zxbridge.exe serve --transport http --port 8765 --json
```

Persistent mode should reduce startup overhead and preserve cached window/process state.

---

## 5. General CLI Requirements

### 5.1 Non-interactive behavior

The bridge must:

- never require interactive user input,
- never wait indefinitely,
- support timeouts,
- return predictable exit codes,
- be safe to run repeatedly.

The only exception is explicit server mode:

```bash
zxbridge.exe serve --transport stdio
```

---

### 5.2 JSON output

The bridge must support:

```text
--json
```

When `--json` is used:

- stdout must contain valid UTF-8 JSON,
- logs must not be written to stdout,
- logs should go to stderr or a log file,
- paths should be absolute,
- output must be parseable by standard JSON tools.

Example success response:

```json
{
  "ok": true,
  "path": "C:\\project\\out\\screen.png"
}
```

Example error response:

```json
{
  "ok": false,
  "error": {
    "code": "WINDOW_NOT_FOUND",
    "message": "Could not find UnrealSpeccy window.",
    "hints": [
      "Start UnrealSpeccy or run: zxbridge.exe launch",
      "Check emulator.windowTitle in config."
    ]
  }
}
```

---

### 5.3 Global options

Required global options:

```text
--config <path>
--profile <name>
--json
--pretty
--quiet
--verbose
--log-level <error|warn|info|debug>
--log-file <path>
--timeout-ms <integer>
```

Optional global options:

```text
--workdir <path>
--state-file <path>
--dry-run
```

---

### 5.4 Exit codes

The bridge must use stable exit codes.

| Exit code | Meaning |
|---:|---|
| 0 | Success |
| 1 | Generic failure |
| 2 | Invalid arguments |
| 3 | Config error |
| 4 | Emulator/window not found |
| 5 | Emulator launch failed |
| 6 | Screen capture failed |
| 7 | Input injection failed |
| 8 | Timeout or wait condition failed |
| 9 | External tool failed |
| 10 | Test failed |
| 11 | Security or permission error |

---

## 6. Command Requirements

The bridge should provide the following commands.

---

### 6.1 `version`

Required.

```bash
zxbridge.exe version --json
```

Returns:

```json
{
  "ok": true,
  "name": "zxbridge",
  "version": "0.1.0",
  "compiler": "FPC 3.2.2",
  "platform": "win64"
}
```

---

### 6.2 `doctor`

Required.

```bash
zxbridge.exe doctor --json
```

The command must check the automation environment.

Checks should include:

- config file exists and parses,
- profile exists,
- emulator executable exists,
- output directory is writable,
- emulator window can be found,
- screenshot capture works,
- input injection API is available,
- external OCR tool exists if enabled,
- DPI awareness is active,
- foreground access is likely possible.

Example:

```json
{
  "ok": true,
  "checks": {
    "config": "ok",
    "emulator_exe": "ok",
    "window": "ok",
    "capture": "ok",
    "input": "ok",
    "output_dir": "ok",
    "ocr": "disabled",
    "dpi": "ok"
  }
}
```

If a check fails, include hints:

```json
{
  "ok": false,
  "checks": {
    "window": {
      "status": "fail",
      "code": "WINDOW_NOT_FOUND",
      "message": "Could not find window matching 'UnrealSpeccy'.",
      "hints": [
        "Start UnrealSpeccy.",
        "Check emulator.windowTitle in config.",
        "Run: zxbridge.exe list-windows"
      ]
    }
  }
}
```

---

### 6.3 `list-windows`

Required.

```bash
zxbridge.exe list-windows --json
```

Returns visible or all top-level windows.

Example:

```json
{
  "ok": true,
  "windows": [
    {
      "hwnd": 123456,
      "title": "UnrealSpeccy - app.sna",
      "className": "SomeWindowClass",
      "pid": 7890,
      "exe": "C:\\Emulators\\UnrealSpeccy\\UnrealSpeccy.exe",
      "visible": true
    }
  ]
}
```

This command helps configure `windowTitle`.

---

### 6.4 `focus`

Required.

```bash
zxbridge.exe focus --json
```

Options:

```text
--title <substring>
--pid <pid>
--hwnd <hwnd>
--wait-ms <integer>
```

Behavior:

- restore window if minimized,
- bring window to foreground,
- wait until visible,
- attempt to focus,
- report warning if foreground lock prevents focus.

Example:

```json
{
  "ok": true,
  "hwnd": 123456,
  "title": "UnrealSpeccy - app.sna",
  "focused": true
}
```

---

### 6.5 `launch`

Required.

```bash
zxbridge.exe launch --json
```

Options:

```text
--exe <path>
--file <snapshot/tape/disk>
--args <raw arguments>
--workdir <path>
--wait-window
--wait-ms <integer>
--reuse
```

Behavior:

- start UnrealSpeccy using configured executable,
- optionally open a file,
- quote paths correctly,
- use configured working directory,
- optionally wait until window appears,
- store process info in state file.

Example:

```bash
zxbridge.exe launch --file build/app.sna --wait-window --json
```

Example response:

```json
{
  "ok": true,
  "pid": 1234,
  "exe": "C:\\Emulators\\UnrealSpeccy\\UnrealSpeccy.exe",
  "file": "C:\\project\\build\\app.sna",
  "window": {
    "hwnd": 5678,
    "title": "UnrealSpeccy - app.sna"
  }
}
```

---

### 6.6 `kill`

Required.

```bash
zxbridge.exe kill --json
```

Behavior:

- terminate emulator process started by bridge,
- avoid killing unrelated processes,
- support dry run.

Options:

```text
--all-matching
--dry-run
```

Example:

```json
{
  "ok": true,
  "killed": [
    {
      "pid": 1234,
      "exe": "C:\\Emulators\\UnrealSpeccy\\UnrealSpeccy.exe"
    }
  ]
}
```

---

### 6.7 `reset`

Required.

```bash
zxbridge.exe reset --json
```

Reset behavior must be configurable.

Possible reset methods:

1. Send a configured reset hotkey.
2. Restart emulator with last loaded file.
3. Automate emulator menu via keys.

Example:

```json
{
  "ok": true,
  "method": "restart_last_file",
  "file": "C:\\project\\build\\app.sna"
}
```

---

### 6.8 `load`

Required.

```bash
zxbridge.exe load --file <path> --json
```

Supported file types may include:

```text
.sna
.z80
.tap
.tzx
.trd
.scl
.hob
.nvram
.img
```

Actual support depends on emulator/profile.

Loading methods:

1. Restart emulator with file argument.
2. Use emulator command-line support.
3. Use configured menu-key automation.
4. Return a clear error if unsupported.

Example:

```json
{
  "ok": true,
  "method": "command_line",
  "file": "C:\\project\\build\\app.sna"
}
```

---

### 6.9 `screenshot`

Required.

```bash
zxbridge.exe screenshot --out <path> --json
```

Options:

```text
--out <path>
--format <png|bmp|jpg>
--region <client|window|monitor|custom>
--left <int>
--top <int>
--width <int>
--height <int>
--wait-focus
--no-focus
--capture-mode <gdi|printwindow|external>
```

Defaults:

```text
--format png
--region client
```

Behavior:

- find emulator window,
- optionally focus it,
- capture client area by default,
- create output directory if needed,
- write file fully before returning,
- return absolute path and image size.

Example:

```json
{
  "ok": true,
  "path": "C:\\project\\out\\screen.png",
  "format": "png",
  "width": 640,
  "height": 480,
  "captureMode": "gdi",
  "windowTitle": "UnrealSpeccy - app.sna",
  "timestamp": "2026-08-06T12:34:56Z"
}
```

Capture requirements:

- Must support GDI `BitBlt`.
- Should support `PrintWindow`.
- Should detect likely black-frame failures.
- Should support external fallback capture.
- Must handle high-DPI coordinates correctly.

Recommended fallback chain:

```text
client-area GDI BitBlt
  -> window GDI BitBlt
  -> PrintWindow
  -> external capture helper
```

---

### 6.10 `screen-text`

Required.

```bash
zxbridge.exe screen-text --json
```

Options:

```text
--source <screenshot|live>
--image <path>
--out <path>
--mode <ascii|ocr|auto>
--width <columns>
--height <rows>
--crop <left,top,right,bottom>
--scale <float>
--lang <ocr language>
```

Modes:

#### ASCII mode

Required.

Converts image to text grid.

Example:

```bash
zxbridge.exe screen-text --mode ascii --out out/screen.txt --json
```

Example response:

```json
{
  "ok": true,
  "mode": "ascii",
  "path": "C:\\project\\out\\screen.txt",
  "width": 96,
  "height": 24
}
```

#### OCR mode

Optional but strongly recommended.

Uses external OCR engine, preferably Tesseract.

Example:

```bash
zxbridge.exe screen-text --mode ocr --out out/screen.txt --json
```

Example response:

```json
{
  "ok": true,
  "mode": "ocr",
  "textPath": "C:\\project\\out\\screen.txt",
  "text": "NEDOOS READY",
  "confidence": 87.5
}
```

OCR preprocessing should support:

- upscale,
- grayscale,
- threshold,
- crop,
- contrast enhancement.

If OCR tool is missing:

```json
{
  "ok": false,
  "error": {
    "code": "OCR_TOOL_MISSING",
    "message": "Tesseract is not installed or not configured.",
    "hints": [
      "Install Tesseract and add it to PATH.",
      "Or use --mode ascii."
    ]
  }
}
```

---

### 6.11 `keys`

Required.

```bash
zxbridge.exe keys <key> [<key> ...] --json
```

Examples:

```bash
zxbridge.exe keys F1 Enter --json
zxbridge.exe keys a b c Space Enter --json
zxbridge.exe keys ZX_CAPS 1 --json
```

Options:

```text
--delay-ms <integer>
--hold-ms <integer>
--repeat <integer>
--focus
--no-focus
--method <sendinput|postmessage|sendmessage>
--scan
```

Default input method:

```text
sendinput
```

Preferred implementation:

```text
SendInput with scan codes
```

Required capabilities:

- key down,
- key up,
- key press,
- key hold,
- key combinations,
- delays between keys,
- repeat count,
- configurable key mapping.

Example response:

```json
{
  "ok": true,
  "sent": ["F1", "Enter"],
  "delayMs": 80
}
```

---

### 6.12 `type`

Required.

```bash
zxbridge.exe type "text" --json
```

Options:

```text
--delay-ms <integer>
```

Behavior:

- converts text into key events,
- handles uppercase letters using Shift,
- handles symbols using configured key mappings,
- supports printable ASCII,
- should support common ZX/NedoOS input characters.

Example:

```bash
zxbridge.exe type "myapp" --json
```

---

### 6.13 `macro`

Required.

```bash
zxbridge.exe macro --file <macro.json> --json
```

Macro format must be JSON.

Example:

```json
{
  "name": "launch_app",
  "steps": [
    {
      "action": "focus"
    },
    {
      "action": "delay",
      "ms": 300
    },
    {
      "action": "press",
      "key": "F1"
    },
    {
      "action": "delay",
      "ms": 500
    },
    {
      "action": "type",
      "text": "myapp"
    },
    {
      "action": "press",
      "key": "Enter"
    },
    {
      "action": "down",
      "key": "ZX_CAPS"
    },
    {
      "action": "press",
      "key": "1"
    },
    {
      "action": "up",
      "key": "ZX_CAPS"
    }
  ]
}
```

Required macro actions:

```text
focus
delay
press
down
up
type
screenshot
screen-text
wait-window
wait-text
wait-image
```

---

### 6.14 `wait-window`

Required.

```bash
zxbridge.exe wait-window --json
```

Options:

```text
--title <substring>
--timeout-ms <integer>
--poll-ms <integer>
```

Example:

```bash
zxbridge.exe wait-window --title "UnrealSpeccy" --timeout-ms 5000 --json
```

---

### 6.15 `wait-text`

Required if OCR or ASCII text detection is implemented.

```bash
zxbridge.exe wait-text --contains <text> --json
```

Options:

```text
--contains <text>
--regex <pattern>
--mode <ocr|ascii>
--timeout-ms <integer>
--poll-ms <integer>
--crop <left,top,right,bottom>
```

Example:

```bash
zxbridge.exe wait-text --contains "READY" --timeout-ms 10000 --json
```

Example response:

```json
{
  "ok": true,
  "found": "READY",
  "mode": "ocr",
  "elapsedMs": 2350
}
```

---

### 6.16 `wait-image`

Optional but recommended.

```bash
zxbridge.exe wait-image --golden <path> --json
```

Options:

```text
--golden <path>
--threshold <float>
--diff-out <path>
--timeout-ms <integer>
--poll-ms <integer>
```

Example:

```bash
zxbridge.exe wait-image --golden tests/golden/main_menu.png --threshold 0.03 --json
```

---

### 6.17 `compare`

Required for test automation.

```bash
zxbridge.exe compare --current <path> --golden <path> --json
```

Options:

```text
--current <path>
--golden <path>
--diff-out <path>
--threshold <float>
--mode <pixel|hash>
```

Example response:

```json
{
  "ok": true,
  "match": false,
  "diffRatio": 0.13,
  "threshold": 0.03,
  "diffImage": "C:\\project\\out\\diff.png"
}
```

Requirements:

- support simple pixel difference,
- should support perceptual hash,
- should generate diff image,
- must handle image size mismatch safely.

---

### 6.18 `run-script`

Required.

```bash
zxbridge.exe run-script <script.json> --json
```

The test runner executes a JSON script and produces a report.

Example script:

```json
{
  "name": "boot_nedoos_app",
  "timeoutMs": 30000,
  "steps": [
    {
      "cmd": "launch",
      "file": "build/app.sna",
      "waitWindow": true
    },
    {
      "cmd": "wait-window",
      "timeoutMs": 5000
    },
    {
      "cmd": "keys",
      "keys": ["F1", "Enter"],
      "delayMs": 100
    },
    {
      "cmd": "wait-text",
      "contains": "READY",
      "timeoutMs": 10000
    },
    {
      "cmd": "screenshot",
      "out": "out/final.png"
    },
    {
      "cmd": "compare",
      "golden": "tests/golden/ready.png",
      "threshold": 0.05
    }
  ]
}
```

Example pass response:

```json
{
  "ok": true,
  "status": "pass",
  "script": "tests/boot.json",
  "durationMs": 4321,
  "steps": [
    {
      "step": 1,
      "cmd": "launch",
      "ok": true
    },
    {
      "step": 2,
      "cmd": "wait-window",
      "ok": true
    }
  ],
  "artifacts": {
    "screenshot": "C:\\project\\out\\final.png",
    "report": "C:\\project\\out\\report.json"
  }
}
```

Example fail response:

```json
{
  "ok": false,
  "status": "fail",
  "failedStep": 3,
  "error": {
    "code": "WAIT_TEXT_TIMEOUT",
    "message": "Did not find text 'READY' within 10000 ms."
  }
}
```

Test runner options:

```text
--report <path>
--stop-on-error
--continue-on-error
--timeout-ms <integer>
```

Default report path:

```text
out/report.json
```

---

### 6.19 `serve`

Optional but recommended.

```bash
zxbridge.exe serve --transport <stdio|http> --json
```

Options:

```text
--transport <stdio|http>
--host <host>
--port <integer>
--token-file <path>
--generate-token
```

For HTTP mode:

- bind to `127.0.0.1` by default,
- require token authentication if possible,
- do not expose to network by default.

Example:

```bash
zxbridge.exe serve --transport http --port 8765 --generate-token --json
```

---

## 7. Configuration Requirements

The bridge must support configuration files.

Required format:

```text
JSON
```

Default path:

```text
config/zxbridge.json
```

Can be overridden:

```bash
zxbridge.exe --config config/unreal-nedoos.json doctor --json
```

---

### 7.1 Profile support

The bridge should support named profiles.

Example:

```json
{
  "defaultProfile": "unreal-nedoos",
  "profiles": {
    "unreal-nedoos": {
      "adapter": "generic-window",
      "emulator": {
        "exe": "C:\\Emulators\\UnrealSpeccy\\UnrealSpeccy.exe",
        "workingDir": "C:\\Emulators\\UnrealSpeccy",
        "arguments": ["{file}"],
        "windowTitle": "UnrealSpeccy"
      },
      "capture": {
        "mode": "gdi",
        "region": "client",
        "format": "png",
        "crop": [0, 0, 0, 0]
      },
      "input": {
        "method": "sendinput_scancode",
        "delayMs": 80,
        "holdMs": 30,
        "keyMap": {
          "ZX_CAPS": "Shift",
          "ZX_SYMBOL": "Ctrl",
          "ZX_ENTER": "Enter",
          "ZX_SPACE": "Space"
        }
      },
      "output": {
        "dir": "out",
        "stateFile": "out/state.json",
        "reportFile": "out/report.json"
      },
      "external": {
        "tesseract": "",
        "ffmpeg": ""
      },
      "ocr": {
        "enabled": false,
        "engine": "tesseract",
        "psm": 6,
        "scale": 3
      }
    }
  }
}
```

---

### 7.2 Required config fields

Required:

```text
emulator.exe
emulator.windowTitle
output.dir
```

Recommended:

```text
emulator.workingDir
emulator.arguments
capture.mode
capture.region
input.method
input.delayMs
input.keyMap
external.tesseract
external.ffmpeg
```

---

### 7.3 Key mapping

The bridge must support configurable key mapping.

This is necessary because UnrealSpeccy may map ZX Spectrum keys to PC keys differently.

Example:

```json
{
  "input": {
    "keyMap": {
      "ZX_CAPS": "Shift",
      "ZX_SYMBOL": "Ctrl",
      "ZX_ENTER": "Enter",
      "ZX_SPACE": "Space",
      "ZX_A": "A",
      "ZX_B": "B"
    }
  }
}
```

Required special aliases:

```text
ZX_CAPS
ZX_SYMBOL
ZX_ENTER
ZX_SPACE
ENTER
SPACE
TAB
ESC
F1..F24
LEFT
RIGHT
UP
DOWN
SHIFT
CTRL
ALT
WIN
```

---

## 8. Free Pascal Implementation Requirements

### 8.1 Application type

Required:

- console application,
- no GUI forms required,
- no mandatory LCL dependency for core CLI.

Recommended FCL units:

```pascal
SysUtils
Classes
Process
fpJSON
jsonparser
inifiles
windows
FPImage
FPReadBMP
FPWritePNG
```

Optional:

```pascal
BGRABitmap
fphttpserver
```

---

### 8.2 Windows API usage

The bridge must use WinAPI for core automation.

#### Window management

Use:

```text
EnumWindows
GetWindowTextW
GetWindowTextLengthW
GetWindowThreadProcessId
GetWindowRect
GetClientRect
ClientToScreen
IsWindowVisible
IsIconic
ShowWindow
SetForegroundWindow
BringWindowToTop
AttachThreadInput
GetForegroundWindow
```

#### Process management

Use:

```text
CreateProcessW
ShellExecuteW
WaitForInputIdle
WaitForSingleObject
TerminateProcess
OpenProcess
GetExitCodeProcess
```

Prefer `CreateProcessW` for better control.

#### Screen capture

Use:

```text
GetDC
GetWindowDC
CreateCompatibleDC
CreateCompatibleBitmap
BitBlt
StretchBlt
SelectObject
DeleteObject
ReleaseDC
PrintWindow
```

Optional advanced capture:

- DXGI Desktop Duplication,
- Windows.Graphics.Capture helper,
- FFmpeg external capture.

#### Input injection

Use:

```text
SendInput
MapVirtualKeyW
VkKeyScanW
GetKeyboardLayout
```

Required flags:

```text
INPUT_KEYBOARD
KEYEVENTF_SCANCODE
KEYEVENTF_KEYUP
KEYEVENTF_EXTENDEDKEY
```

The bridge should prefer scan-code input.

---

### 8.3 DPI awareness

Required:

- application must be DPI-aware,
- coordinates must be physical screen coordinates,
- must not be DPI-virtualized by Windows.

Implementation options:

- embed manifest with `PerMonitorV2`,
- call `SetProcessDpiAwarenessContext`,
- fallback to `SetProcessDPIAware`.

---

### 8.4 Unicode support

Required:

- use wide Windows APIs where available,
- support Unicode paths,
- support paths with spaces,
- escape JSON strings correctly,
- use UTF-8 console output where possible.

---

### 8.5 File output

Required:

- create output directories if missing,
- overwrite output files by default,
- avoid partial file output,
- use atomic write where practical.

Recommended write pattern:

```text
write to temporary file
rename temporary file to final file
```

---

### 8.6 Logging

Required log levels:

```text
error
warn
info
debug
```

Default:

```text
info
```

Options:

```text
--log-level debug
--log-file out/zxbridge.log
```

Rules:

- JSON mode must not mix logs into stdout,
- logs may go to stderr or file,
- include timestamps,
- do not log tokens or secrets.

---

## 9. Screen Capture Requirements

### 9.1 Capture region modes

Required modes:

```text
client
window
monitor
custom
```

Default:

```text
client
```

#### client

Capture emulator drawing area only.

Use:

```text
GetClientRect
ClientToScreen
```

#### window

Capture entire window including title bar.

Use:

```text
GetWindowRect
```

#### monitor

Capture full screen.

Useful for fullscreen emulator modes.

#### custom

Capture custom rectangle:

```text
--left
--top
--width
--height
```

---

### 9.2 Crop correction

Should support crop values in config:

```json
{
  "capture": {
    "crop": [8, 8, 8, 8]
  }
}
```

Meaning:

```text
left, top, right, bottom
```

Useful for removing borders or emulator padding.

---

### 9.3 Black-frame detection

The bridge should detect likely capture failure.

Failure indicators:

- image is fully black,
- image has zero variance,
- image size is zero,
- capture API returns failure.

Example error:

```json
{
  "ok": false,
  "error": {
    "code": "CAPTURE_BLACK_FRAME",
    "message": "Captured image appears completely black.",
    "hints": [
      "Run emulator windowed.",
      "Try --capture-mode external.",
      "Disable exclusive fullscreen.",
      "Use FFmpeg or Windows.Graphics.Capture helper."
    ]
  }
}
```

---

### 9.4 Image formats

Required:

```text
BMP
```

Required if practical:

```text
PNG
```

Optional:

```text
JPEG
```

PNG is preferred for agent workflows because it is lossless and smaller than BMP.

If PNG requires DLLs, bundle them or statically link them.

---

## 10. Input Requirements

### 10.1 Input methods

Required:

```text
sendinput
```

Optional:

```text
postmessage
sendmessage
external
```

Default:

```text
sendinput
```

Recommended:

```text
sendinput_scancode
```

---

### 10.2 Key combinations

The bridge must support key combinations.

Examples:

```bash
zxbridge.exe keys "Shift+A" --json
zxbridge.exe keys "ZX_CAPS+1" --json
```

Macro alternative:

```json
{
  "steps": [
    {
      "action": "down",
      "key": "ZX_CAPS"
    },
    {
      "action": "press",
      "key": "1"
    },
    {
      "action": "up",
      "key": "ZX_CAPS"
    }
  ]
}
```

---

### 10.3 Input timing

Required options:

```text
--delay-ms
--hold-ms
--repeat
```

Recommended defaults:

```text
delay between keys: 80 ms
key hold: 30 ms
```

Macro steps should support custom delays.

---

### 10.4 Input validation

The bridge must:

- check `SendInput` return value,
- report failed injections,
- warn if window is not focused,
- detect likely integrity-level issues,
- support timeout where relevant.

Example error:

```json
{
  "ok": false,
  "error": {
    "code": "INPUT_FAILED",
    "message": "SendInput injected 0 of 2 events.",
    "hints": [
      "Run zxbridge.exe in the same interactive desktop session.",
      "Check that emulator is not blocked by a UAC prompt.",
      "Ensure emulator and bridge have same integrity level."
    ]
  }
}
```

---

## 11. Screen Text and OCR Requirements

### 11.1 ASCII mode

Required.

Convert captured image into a text grid.

Parameters:

```text
--width
--height
--charset
```

Default size:

```text
96 x 24
```

or:

```text
80 x 24
```

Output file:

```text
out/screen.txt
```

---

### 11.2 OCR mode

Optional but strongly recommended.

Preferred OCR engine:

```text
Tesseract
```

Config example:

```json
{
  "external": {
    "tesseract": "C:\\Program Files\\Tesseract-OCR\\tesseract.exe"
  }
}
```

OCR preprocessing should support:

- upscale 2x–4x,
- grayscale,
- threshold,
- contrast,
- crop.

Recommended Tesseract mode:

```text
--psm 6
```

---

### 11.3 Video RAM mode

Optional advanced mode.

If emulator/debugger allows memory access, the bridge may implement:

```bash
zxbridge.exe screen-text --mode vram --json
```

For standard ZX Spectrum screen:

- bitmap at `0x4000`,
- attributes at `0x5800`.

For NedoOS/ZX-Evolution custom modes, memory layout should be configurable.

This mode is more reliable than OCR but depends on emulator/debugger support.

---

## 12. Test Runner Requirements

### 12.1 Script format

Required:

```text
JSON
```

Optional:

```text
YAML
TOML
```

JSON is preferred for agent use.

---

### 12.2 Required script fields

```json
{
  "name": "example",
  "timeoutMs": 30000,
  "steps": []
}
```

---

### 12.3 Required step commands

```text
launch
kill
reset
load
focus
keys
type
macro
screenshot
screen-text
wait-window
wait-text
wait-image
compare
sleep
```

Optional:

```text
memory-read
memory-write
breakpoint
shell
```

The `shell` command should be disabled by default for security.

---

### 12.4 Report output

Required report file:

```text
out/report.json
```

Can be overridden:

```bash
zxbridge.exe run-script tests/boot.json --report out/report.json --json
```

Report must include:

```json
{
  "ok": true,
  "status": "pass",
  "script": "tests/boot.json",
  "startedAt": "2026-08-06T12:00:00Z",
  "finishedAt": "2026-08-06T12:00:04Z",
  "durationMs": 4000,
  "steps": [],
  "artifacts": {}
}
```

---

### 12.5 Failure behavior

Default:

```text
stop on error
```

Optional:

```text
--continue-on-error
```

If a test fails, exit code should be:

```text
10
```

---

## 13. Optional HTTP Server Requirements

If HTTP mode is implemented:

Required:

- bind to `127.0.0.1` by default,
- support JSON responses,
- support token authentication,
- not require internet access.

Recommended endpoints:

```text
GET  /v1/ping
POST /v1/launch
POST /v1/kill
POST /v1/reset
POST /v1/load
POST /v1/focus
POST /v1/keys
POST /v1/type
POST /v1/macro
GET  /v1/screenshot
GET  /v1/screen-text
POST /v1/wait/window
POST /v1/wait/text
POST /v1/wait/image
POST /v1/compare
POST /v1/run-script
GET  /v1/doctor
GET  /v1/state
```

Example:

```bash
curl http://127.0.0.1:8765/v1/screenshot?path=out/screen.png
```

Example response:

```json
{
  "ok": true,
  "path": "C:\\project\\out\\screen.png"
}
```

---

## 14. Optional Stdio JSON-RPC Requirements

If stdio server mode is implemented:

```bash
zxbridge.exe serve --transport stdio
```

Protocol:

- line-delimited JSON,
- one request per line,
- one response per line,
- UTF-8.

Example request:

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "screenshot",
  "params": {
    "out": "out/screen.png"
  }
}
```

Example response:

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "result": {
    "ok": true,
    "path": "C:\\project\\out\\screen.png"
  }
}
```

Required methods should mirror CLI commands:

```text
version
doctor
launch
kill
reset
load
focus
keys
type
macro
screenshot
screenText
waitWindow
waitText
waitImage
compare
runScript
```

---

## 15. Security Requirements

### 15.1 Least privilege

Required:

- no administrator rights by default,
- no kernel drivers for MVP,
- no system-wide configuration changes,
- no registry writes.

---

### 15.2 Process execution

Required:

- do not execute arbitrary shell commands by default,
- external tools must be explicitly configured,
- paths must be quoted and validated,
- avoid command-line injection.

---

### 15.3 Network safety

Required:

- CLI mode must not require network,
- HTTP mode must bind localhost by default,
- HTTP mode should require token authentication,
- no telemetry.

---

### 15.4 Filesystem safety

Required:

- validate output paths,
- default output should be project-local `out/`,
- do not overwrite system files,
- optional allowlist for load paths.

---

### 15.5 Agent safety

Because an AI agent may execute commands automatically, the bridge should support:

```text
--dry-run
```

For destructive or state-changing commands:

```text
kill
reset
launch
run-script
```

Example:

```bash
zxbridge.exe kill --dry-run --json
```

Response:

```json
{
  "ok": true,
  "dryRun": true,
  "wouldKill": [
    {
      "pid": 1234,
      "exe": "C:\\Emulators\\UnrealSpeccy\\UnrealSpeccy.exe"
    }
  ]
}
```

---

## 16. Performance Requirements

Target values, not absolute guarantees.

### 16.1 Startup

Simple commands:

```text
version, doctor, config validation: < 200 ms
```

Screenshot command:

```text
< 500 ms on 1080p window, excluding disk write time
```

### 16.2 Input

Input injection overhead:

```text
< 20 ms per key, excluding configured delays
```

### 16.3 Wait loops

Default poll interval:

```text
250 ms
```

Configurable:

```text
--poll-ms
```

### 16.4 Memory usage

Target:

```text
< 100 MB RAM for normal CLI operations
```

OCR and image diff may use more.

---

## 17. Reliability Requirements

The bridge must handle:

- missing emulator window,
- emulator already running,
- stale HWND/PID state,
- minimized window,
- window moved between monitors,
- high-DPI scaling,
- paths with spaces,
- Unicode paths,
- repeated calls without GDI leaks,
- timeouts,
- environmental permission failures.

The bridge must release GDI objects and device contexts correctly.

---

## 18. Diagnostics Requirements

The `doctor` command should provide detailed diagnostics.

Example:

```json
{
  "ok": true,
  "checks": {
    "config": {
      "status": "ok",
      "path": "C:\\project\\config\\zxbridge.json"
    },
    "emulator_exe": {
      "status": "ok",
      "path": "C:\\Emulators\\UnrealSpeccy\\UnrealSpeccy.exe"
    },
    "window": {
      "status": "ok",
      "title": "UnrealSpeccy - app.sna",
      "hwnd": 123456
    },
    "capture": {
      "status": "ok",
      "mode": "gdi",
      "testImage": "C:\\project\\out\\doctor_capture.png",
      "blackFrameSuspected": false
    },
    "input": {
      "status": "ok",
      "method": "sendinput_scancode"
    },
    "output_dir": {
      "status": "ok",
      "path": "C:\\project\\out"
    },
    "dpi": {
      "status": "ok",
      "aware": true
    },
    "ocr": {
      "status": "disabled"
    }
  }
}
```

---

## 19. Testing Requirements

### 19.1 Unit tests

Required for:

- CLI parsing,
- JSON output,
- config parsing,
- key mapping,
- macro parsing,
- exit codes,
- path normalization,
- error construction.

---

### 19.2 Integration tests

Required where practical:

- launch dummy window,
- find window,
- capture screenshot,
- send keys,
- verify JSON output,
- verify exit codes.

For emulator tests:

- use fixed snapshot,
- use golden screenshots,
- use known key sequence,
- use expected text screen.

---

### 19.3 Golden tests

Required for visual regression testing.

Golden artifacts:

```text
tests/golden/
```

Examples:

```text
tests/golden/main_menu.png
tests/golden/main_menu.txt
tests/golden/ready.png
```

The bridge should compare current output to golden output.

---

### 19.4 CI requirements

CI should:

- compile with FPC,
- run unit tests,
- validate JSON output,
- run non-GUI integration tests,
- optionally run Windows GUI tests.

---

## 20. Packaging Requirements

Required output:

```text
bin/zxbridge.exe
config/zxbridge.example.json
README.md
```

Optional:

```text
examples/
tests/
out/
```

Requirements:

- single main executable preferred,
- bundle required DLLs if necessary,
- no installer required,
- portable project-local operation,
- no registry writes,
- no admin install.

---

## 21. Documentation Requirements

The project must include:

### 21.1 README

Explain:

- how to build,
- how to configure,
- how to run doctor,
- how to launch emulator,
- how to screenshot,
- how to send keys,
- how to run tests,
- how to integrate with Qwen Code.

---

### 21.2 Command reference

Document all commands:

```text
version
doctor
list-windows
focus
launch
kill
reset
load
screenshot
screen-text
keys
type
macro
wait-window
wait-text
wait-image
compare
run-script
serve
```

Each command should include:

- description,
- options,
- examples,
- JSON output example,
- error codes.

---

### 21.3 Qwen Code integration guide

Provide an `AGENTS.md` example.

Example:

```md
## ZX bridge usage

Build the project:

    tools/build.bat

Check emulator automation:

    zxbridge.exe doctor --json

Launch emulator:

    zxbridge.exe launch --file build/app.sna --wait-window --json

Capture screen:

    zxbridge.exe screenshot --out out/screen.png --json

Convert screen to text:

    zxbridge.exe screen-text --mode ocr --out out/screen.txt --json

Send keys:

    zxbridge.exe keys F1 Enter --json

Run automated test:

    zxbridge.exe run-script tests/boot.json --json

After making changes, always run:

    zxbridge.exe run-script tests/boot.json --json

Then inspect:

    out/report.json
    out/screen.txt
    out/screen.png
```

---

## 22. Acceptance Criteria

The bridge is MVP-complete when the following are true.

### 22.1 Diagnostics

```bash
zxbridge.exe doctor --json
```

returns success when environment is correctly configured.

---

### 22.2 Launch

```bash
zxbridge.exe launch --file build/app.sna --wait-window --json
```

starts UnrealSpeccy and returns JSON success.

---

### 22.3 Screenshot

```bash
zxbridge.exe screenshot --out out/screen.png --json
```

creates a non-empty PNG file and returns its absolute path.

---

### 22.4 Screen text

```bash
zxbridge.exe screen-text --out out/screen.txt --json
```

creates a text representation.

If OCR is configured, it returns OCR text.

If OCR is not configured, ASCII mode works.

---

### 22.5 Keys

```bash
zxbridge.exe keys Enter --json
```

injects Enter into the focused emulator window.

---

### 22.6 Test script

```bash
zxbridge.exe run-script tests/boot.json --json
```

runs all steps and writes:

```text
out/report.json
```

---

### 22.7 Error handling

If the emulator window is missing:

```bash
zxbridge.exe screenshot --json
```

returns non-zero exit code and JSON error:

```json
{
  "ok": false,
  "error": {
    "code": "WINDOW_NOT_FOUND",
    "message": "Could not find UnrealSpeccy window.",
    "hints": [
      "Start UnrealSpeccy or run: zxbridge.exe launch",
      "Check window title in config."
    ]
  }
}
```

---

## 23. MVP Scope

Required for MVP:

```text
zxbridge.exe CLI
JSON output
config/profile loading
doctor
list-windows
launch
kill
focus
screenshot
keys
type
screen-text ASCII
wait-window
basic run-script
error JSON and exit codes
README and example config
```

Highly recommended after MVP:

```text
OCR
golden image comparison
wait-text
wait-image
HTTP server
stdio JSON-RPC
memory read/write
virtual joystick
NedoOS disk image manipulation
ZX video RAM parsing
```

---

## 24. Example Agent Workflow

A typical Qwen Code workflow would be:

```bash
zxbridge.exe doctor --json
zxbridge.exe launch --file build/app.sna --wait-window --json
zxbridge.exe screenshot --out out/screen.png --json
zxbridge.exe screen-text --mode ascii --out out/screen.txt --json
zxbridge.exe keys F1 Enter --json
zxbridge.exe wait-text --contains "READY" --timeout-ms 10000 --json
zxbridge.exe screenshot --out out/ready.png --json
zxbridge.exe compare --current out/ready.png --golden tests/golden/ready.png --json
```

If a step fails, the agent can inspect:

```text
out/report.json
out/screen.png
out/screen.txt
out/zxbridge.log
```

Then it can modify source code, rebuild, and rerun the test.

---

## 25. Final Summary

The Free Pascal bridge must be:

- Windows-only,
- console-based,
- JSON-first,
- non-interactive,
- agent-friendly,
- deterministic,
- configurable,
- safe,
- testable,
- able to launch, focus, capture, and send input to UnrealSpeccy,
- able to convert screen output to text or images,
- able to run scripted tests and return pass/fail reports.

When implemented according to this specification, Qwen Code interactive CLI can use the bridge to perform an automated ZX/NedoOS development loop:

```text
edit code
build
launch emulator
send input
observe screen/text/report
fix code
repeat
```