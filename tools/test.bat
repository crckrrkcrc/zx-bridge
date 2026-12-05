@echo off
rem Build and run unit tests. Run from repository root.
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
if not exist build\tests mkdir build\tests

fpc -Px86_64 -Twin64 -O1 -vw -Fusrc -FUbuild\tests -obin\runtests.exe tests\runtests.lpr
if errorlevel 1 (
  echo ERROR: test build failed 1>&2
  exit /b 1
)

bin\runtests.exe -a --format=plain
if errorlevel 1 (
  echo TESTS FAILED 1>&2
  exit /b 1
)

echo TESTS PASSED
endlocal
