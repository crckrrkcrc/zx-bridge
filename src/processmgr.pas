unit processmgr;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Process management (plan C4, spec 8.2 "Process management"):
  - launch argument building with file placeholder substitution and
    MSVCRT quoting,
  - CreateProcessW + WaitForInputIdle (all failures -> EZxError
    LAUNCH_FAILED, exit 5, with agent hints; td-007 validation of the
    exec paths happens here, at the spawn point),
  - process existence / exe path lookup (OpenProcess +
    QueryFullProcessImageNameW), Toolhelp32 enumeration,
  - validated termination (AD-8): only a process whose exe path matches
    the recorded one is ever terminated, so a reused PID cannot make us
    kill an unrelated process.
}

interface

uses
  Windows, JwaTlHelp32, Classes, SysUtils;

type
  TStartedProcess = record
    Pid: DWORD;
    ProcessHandle: THandle;  { caller must call CloseStartedProcess }
    ThreadHandle: THandle;
  end;

  TProcessInfo = record
    Pid: DWORD;
    ExePath: String;  { UTF-8; empty when the process denies access }
  end;

  TProcessArray = array of TProcessInfo;

const
  { Upper bound for WaitForInputIdle after CreateProcessW. }
  { Upper bound for the wait after TerminateProcess. }
  TERMINATE_WAIT_MS: DWORD = 5000;

{ Builds the final argument list for the emulator:
  - ConfigArgs are the configured emulator.arguments,
  - every occurrence of the file placeholder token is replaced by
    FileName; arguments still containing the placeholder when no
    FileName is set are dropped (an unsubstituted placeholder must never reach
    the emulator),
  - when FileName is set and no argument contains the placeholder, the
    file is appended as the last argument (plan C4).
  FileName is already an absolute path. Returns a new list, caller owns. }
function BuildLaunchArgs(ConfigArgs: TStrings; const FileName: String): TStringList;

{ Joins exe + args into a single command line for CreateProcessW using
  QuoteArg rules (winutils). Pure helper, unit-testable. }
function BuildCommandLine(const Exe: String; Args: TStrings): String;

{ Validates exe and workdir before a spawn (td-007: the config loader
  only resolves/names these paths, so the launch point must validate
  them, spec 15.2). Raises EZxError LAUNCH_FAILED (exit 5) with
  actionable hints on any failure. Single source of truth for both
  StartEmulator and the cmd_process pre-validation (dry-run path). }
procedure ValidateSpawnPaths(const Exe, WorkDir: String);

{ Validates exe and workdir via ValidateSpawnPaths, then starts the
  process and waits for it to reach input idle. Raises EZxError
  LAUNCH_FAILED (exit 5) with actionable hints on any failure. }
procedure StartEmulator(const Exe, CommandLine, WorkDir: String;
  out Started: TStartedProcess);

procedure CloseStartedProcess(var Started: TStartedProcess);

{ True when a process with this PID currently exists. }
function ProcessExists(Pid: DWORD): Boolean;

{ Full exe path of a process, '' on ACCESS_DENIED or dead PID (UTF-8). }
function ProcessExePath(Pid: DWORD): String;

{ AD-8 guard: True only when the process exists and its exe path equals
  ExpectedExe after normalization (case-insensitive). An unresolvable exe
  path (ACCESS_DENIED) counts as mismatch: never kill what we cannot
  verify. }
function ProcessExeMatches(Pid: DWORD; const ExpectedExe: String): Boolean;

{ Enumerates running processes whose exe path equals ExePath (normalized
  comparison) via a Toolhelp32 snapshot. Processes that deny exe-path
  access are skipped (they cannot be verified). Excludes our own PID. }
function FindProcessesByExe(const ExePath: String): TProcessArray;

{ AD-8 termination with the verification done at the point of kill:
  opens the process once with query + terminate + synchronize rights,
  re-checks the exe path on that very handle, and only then terminates.
  While the handle is open the kernel cannot reuse the PID, so the
  TOCTOU window between check and kill is closed. Returns False when
  the exe does not match ExpectedExe or the process cannot be
  terminated / does not exit within TERMINATE_WAIT_MS. }
function TerminateAndWaitChecked(Pid: DWORD; const ExpectedExe: String): Boolean;

{ Terminates the process and waits up to TERMINATE_WAIT_MS for it to
  exit. Returns False when it could not be opened/terminated or did
  not exit in time.
  Deprecated for the kill path: use TerminateAndWaitChecked, which
  re-validates the exe on the kill handle itself (AD-8 without a TOCTOU
  window). Kept for callers that must terminate without an exe check. }
function TerminateAndWait(Pid: DWORD): Boolean;

implementation

uses
  commands, winutils;

function BuildLaunchArgs(ConfigArgs: TStrings; const FileName: String): TStringList;
var
  I: Integer;
  A: String;
  HadPlaceholder: Boolean;
begin
  Result := TStringList.Create;
  HadPlaceholder := False;
  if ConfigArgs <> nil then
    for I := 0 to ConfigArgs.Count - 1 do
    begin
      A := ConfigArgs[I];
      if Pos('{file}', A) > 0 then
      begin
        if FileName = '' then
          Continue;  { placeholder with no file: drop the argument }
        A := StringReplace(A, '{file}', FileName, [rfReplaceAll]);
        HadPlaceholder := True;
      end;
      Result.Add(A);
    end;
  if (FileName <> '') and (not HadPlaceholder) then
    Result.Add(FileName);
end;

function BuildCommandLine(const Exe: String; Args: TStrings): String;
var
  I: Integer;
begin
  Result := QuoteArg(Exe);
  if Args <> nil then
    for I := 0 to Args.Count - 1 do
      Result := Result + ' ' + QuoteArg(Args[I]);
end;

procedure LaunchFailed(const Message: String; const Hints: array of String);
begin
  raise EZxError.Create('LAUNCH_FAILED', Message, ZX_EXIT_LAUNCH_FAILED,
    Hints);
end;

procedure ValidateSpawnPaths(const Exe, WorkDir: String);
begin
  if not FileExists(Exe) then
    LaunchFailed('Emulator executable not found: ' + Exe,
      ['Check emulator.exe / --exe in the config.',
       'Fix the path or pass an explicit one: --exe <path>.']);
  if (WorkDir <> '') and (not DirectoryExists(WorkDir)) then
    LaunchFailed('Working directory not found: ' + WorkDir,
      ['Check emulator.workingDir / --workdir in the config.',
       'By default the directory of the emulator executable is used.']);
end;

procedure StartEmulator(const Exe, CommandLine, WorkDir: String;
  out Started: TStartedProcess);
const
  COMMON_HINTS_1 = 'An antivirus or security policy may block CreateProcess; check quarantine logs.';
var
  Si: TStartupInfoW;
  Pi: TProcessInformation;
  CmdW, DirW: WideString;
  DirPtr: PWideChar;
  Err: DWORD;
begin
  { td-007: the config loader only resolves/names these paths (C2), so the
    spawn point validates them before CreateProcessW (spec 15.2). }
  ValidateSpawnPaths(Exe, WorkDir);

  FillChar(Si, SizeOf(Si), 0);
  Si.cb := SizeOf(Si);
  FillChar(Pi, SizeOf(Pi), 0);
  CmdW := Utf8ToWide(CommandLine);
  DirPtr := nil;
  if WorkDir <> '' then
  begin
    DirW := Utf8ToWide(WorkDir);
    DirPtr := PWideChar(DirW);
  end;
  { Mutable buffer: CreateProcessW may write into lpCommandLine. }
  UniqueString(CmdW);
  if not CreateProcessW(nil, PWideChar(CmdW), nil, nil, False,
    CREATE_NEW_PROCESS_GROUP or CREATE_UNICODE_ENVIRONMENT, nil, DirPtr,
    Si, Pi) then
  begin
    Err := GetLastError;
    LaunchFailed('CreateProcess failed for ' + Exe + ': ' + SysErrorMessage(Err),
      [COMMON_HINTS_1,
       'Quote check: paths are quoted with QuoteArg; raw --args are passed verbatim.']);
  end;
  Started.Pid := Pi.dwProcessId;
  Started.ProcessHandle := Pi.hProcess;
  Started.ThreadHandle := Pi.hThread;
  { Commands that need a window use the caller's bounded wait. }
end;

procedure CloseStartedProcess(var Started: TStartedProcess);
begin
  if Started.ThreadHandle <> 0 then
    CloseHandle(Started.ThreadHandle);
  if Started.ProcessHandle <> 0 then
    CloseHandle(Started.ProcessHandle);
  Started.ThreadHandle := 0;
  Started.ProcessHandle := 0;
end;

function ProcessExists(Pid: DWORD): Boolean;
var
  H: THandle;
  Code: DWORD;
begin
  Result := False;
  if Pid = 0 then
    Exit;
  H := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, Pid);
  if H = 0 then
    Exit;
  try
    Result := GetExitCodeProcess(H, Code) and (Code = STILL_ACTIVE);
  finally
    CloseHandle(H);
  end;
end;

function ProcessExePath(Pid: DWORD): String;
var
  H: THandle;
  Buf: array[0..1024] of WideChar;
  Size: DWORD;
begin
  Result := '';
  if Pid = 0 then
    Exit;
  H := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, Pid);
  if H = 0 then
    Exit;  { ACCESS_DENIED and friends degrade to '' (windowmgr parity) }
  try
    Size := Length(Buf);
    if QueryFullProcessImageNameW(H, 0, @Buf, @Size) then
      Result := WideToUtf8(WideString(PWideChar(@Buf)));
  finally
    CloseHandle(H);
  end;
end;

function ProcessExeMatches(Pid: DWORD; const ExpectedExe: String): Boolean;
var
  Actual: String;
begin
  Actual := ProcessExePath(Pid);
  Result := (Actual <> '') and SamePath(Actual, ExpectedExe);
end;

function FindProcessesByExe(const ExePath: String): TProcessArray;
var
  Snap: THandle;
  PE: TProcessEntry32;
  N: Integer;

  procedure MaybeAdd(Pid: DWORD);
  var
    P: String;
  begin
    if (Pid = 0) or (Pid = GetCurrentProcessId) then
      Exit;
    P := ProcessExePath(Pid);
    if (P <> '') and SamePath(P, ExePath) then
    begin
      SetLength(Result, N + 1);
      Result[N].Pid := Pid;
      Result[N].ExePath := P;
      Inc(N);
    end;
  end;

begin
  Result := nil;
  N := 0;
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if Snap = INVALID_HANDLE_VALUE then
    raise EZxError.Create('KILL_FAILED',
      'Cannot enumerate processes: ' + SysErrorMessage(GetLastError),
      ZX_EXIT_GENERIC,
      ['Retry; a Toolhelp32 snapshot should not normally fail.']);
  try
    FillChar(PE, SizeOf(PE), 0);
    PE.dwSize := SizeOf(PE);
    if Process32First(Snap, PE) then
      repeat
        MaybeAdd(PE.th32ProcessID);
      until not Process32Next(Snap, PE);
  finally
    CloseHandle(Snap);
  end;
  SetLength(Result, N);
end;

function TerminateAndWaitChecked(Pid: DWORD; const ExpectedExe: String): Boolean;
var
  H: THandle;
  Buf: array[0..32767] of WideChar;
  Size: DWORD;
begin
  Result := False;
  H := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION or PROCESS_TERMINATE or SYNCHRONIZE, False, Pid);
  if H = 0 then Exit;
  try
    Size := Length(Buf);
    if not QueryFullProcessImageNameW(H, 0, @Buf, @Size) then Exit;
    if not SamePath(WideToUtf8(PWideChar(@Buf)), ExpectedExe) then Exit;
    Result := TerminateProcess(H, 1) and
      (WaitForSingleObject(H, TERMINATE_WAIT_MS) = WAIT_OBJECT_0);
  finally
    CloseHandle(H);
  end;
end;

function TerminateAndWait(Pid: DWORD): Boolean;
var
  H: THandle;
begin
  Result := False;
  H := OpenProcess(PROCESS_TERMINATE or SYNCHRONIZE, False, Pid);
  if H = 0 then
    Exit;
  try
    if not TerminateProcess(H, 1) then
      Exit;
    Result := WaitForSingleObject(H, TERMINATE_WAIT_MS) = WAIT_OBJECT_0;
  finally
    CloseHandle(H);
  end;
end;

end.
