@echo off
rem Build zxbridge.exe. Run from repository root.
setlocal

cd /d "%~dp0.."

where fpc >nul 2>nul
if errorlevel 1 (
  echo ERROR: fpc compiler not found on PATH. 1>&2
  echo Install Free Pascal 3.2.2+ and make sure fpc.exe is on PATH. 1>&2
  exit /b 1
)

if not exist bin mkdir bin
if not exist build mkdir build
if not exist build\fpc mkdir build\fpc

fpc -Px86_64 -Twin64 -O2 -vw -Fusrc -FUbuild\fpc -obin\zxbridge.exe src\zxbridge.lpr
if errorlevel 1 (
  echo ERROR: build failed 1>&2
  exit /b 1
)

echo Built bin\zxbridge.exe
if not exist config\zxbridge.json (
  copy /y config\zxbridge.example.json config\zxbridge.json >nul || exit /b 1
)
endlocal
