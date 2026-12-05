unit cmd_process;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Process commands (plan C4): launch and kill.

  launch (spec 6.5): resolves --exe/--file/--args/--workdir over the
  config, substitutes the file placeholder in the configured argument
  list, starts the emulator via CreateProcessW (processmgr), optionally
  waits for the window (--wait-window) or finds an already running one
  (--reuse), and records the started process in the state file.

  kill (spec 6.6): terminates only the process recorded in the state file
  after validating that its exe path still matches (AD-8, protects against
  PID reuse), or every process matching the emulator exe with
  --all-matching. Both commands support --dry-run (spec 15.5).

  The pure shaping steps (option resolution, kill target computation) are
  exported so unit tests can exercise them without spawning processes
  (plan C4 tests).
}

interface

uses
  Classes, SysUtils, fpJSON, commands, config;

type
  { Fully resolved launch parameters, ready for validation/spawn. }
  TLaunchParams = record
    Exe: String;         { absolute }
    DesktopName: String;
    FileName: String;    { absolute, '' when no --file }
    RawArgs: String;     { verbatim --args tail, '' when built from config }
    Args: TStringList;   { final argument list when RawArgs is '' }
    WorkDir: String;     { absolute }
    WaitWindow: Boolean;
    WaitMs: Integer;     { settle sleep after spawn }
    Reuse: Boolean;
  end;

{ Resolves launch options over the config. Command-line --exe/--workdir
  override the config values; relative values expand against CWD.
  Args is created for the caller together with the rest of the record
  (single owner: caller must call FreeLaunchParams). }
procedure ResolveLaunchParams(Opts: TStrings; Cfg: TBridgeConfig;
  out LP: TLaunchParams);

procedure FreeLaunchParams(var LP: TLaunchParams);

{ Builds the full CreateProcessW command line for the resolved params. }
function LaunchCommandLine(const LP: TLaunchParams): String;

{ Computes the processes kill would terminate (spec shape: list of
  pid/exe objects).
  AllMatching=False reads and validates the state file (AD-8): a broken
  file, a reused PID (exe mismatch) or an unverifiable exe raises
  STATE_INVALID; a dead PID sets StaleState=True and returns an empty
  array so the caller can clean the stale state file.
  Pure with respect to Windows state mutation: never terminates anything,
  so it is safe for --dry-run and for unit tests. }
function ComputeKillTargets(const StateFilePath, EmulatorExe: String;
  AllMatching: Boolean; out StaleState: Boolean): TJSONArray;

procedure RegisterProcessCommands;

implementation

uses
  Windows, Math, md5, windowmgr, processmgr, state, winutils, keyboard, virtualdesktops;

const
  WAIT_POLL_MS = 250;  { spec 16.3 }

{ -------------------------------------------------------------------
  launch
  ------------------------------------------------------------------- }

procedure ParsePositiveMs(const OptName, Value: String; out Ms: Integer);
begin
  if (not TryStrToInt(Value, Ms)) or (Ms < 0) then
    raise EZxError.Create('INVALID_ARGUMENTS',
      '--' + OptName + ' expects an integer >= 0, got: ''' + Value + '''',
      ZX_EXIT_INVALID_ARGS,
      ['Example: --' + OptName + ' 2000']);
end;

procedure ResolveLaunchParams(Opts: TStrings; Cfg: TBridgeConfig;
  out LP: TLaunchParams);

  function OptValue(const Name: String): String;
  begin
    Result := '';
    if (Opts <> nil) and (Opts.IndexOfName(Name) >= 0) then
      Result := Trim(Opts.Values[Name]);
  end;

  function OptFlag(const Name: String): Boolean;
  begin
    Result := (Opts <> nil) and (Opts.IndexOfName(Name) >= 0);
  end;

var
  V: String;
begin
  LP.RawArgs := '';
  LP.Args := nil;
  LP.WaitMs := 0;

  LP.DesktopName := Cfg.EmulatorDesktop;
  if OptFlag('desktop') then begin
    LP.DesktopName := OptValue('desktop');
    if LP.DesktopName='' then raise EZxError.Create('INVALID_ARGUMENTS','Expected a desktop name.',ZX_EXIT_INVALID_ARGS);
  end;

  LP.Exe := OptValue('exe');
  if LP.Exe = '' then
    LP.Exe := Cfg.EmulatorExe  { already absolute (config AD-7) }
  else
    LP.Exe := ExpandFileName(LP.Exe);

  LP.FileName := OptValue('file');
  if LP.FileName <> '' then
    LP.FileName := ExpandFileName(LP.FileName);

  LP.RawArgs := OptValue('args');
  if LP.RawArgs = '' then
    LP.Args := BuildLaunchArgs(Cfg.EmulatorArguments, LP.FileName);

  { Command --workdir overrides emulator.workingDir from the config
    (spec 6.5); the config value is already absolute and defaults to the
    exe directory. }
  V := OptValue('workdir');
  if V = '' then
    LP.WorkDir := Cfg.EmulatorWorkingDir
  else
    LP.WorkDir := ExpandFileName(V);

  LP.WaitWindow := OptFlag('wait-window') or (LP.DesktopName<>'');
  LP.Reuse := OptFlag('reuse');
  if (Opts <> nil) and (Opts.IndexOfName('wait-ms') >= 0) then
    ParsePositiveMs('wait-ms', OptValue('wait-ms'), LP.WaitMs);
end;

procedure FreeLaunchParams(var LP: TLaunchParams);
begin
  FreeAndNil(LP.Args);
end;

function LaunchCommandLine(const LP: TLaunchParams): String;
begin
  if LP.RawArgs <> '' then
  begin
    { Raw tail (spec 6.5 --args): passed through unquoted; the agent owns
      the quoting. A --file on top of raw args is appended quoted. }
    Result := QuoteArg(LP.Exe) + ' ' + LP.RawArgs;
    if LP.FileName <> '' then
      Result := Result + ' ' + QuoteArg(LP.FileName);
  end
  else
    Result := BuildCommandLine(LP.Exe, LP.Args);
end;

{ td-007/spec 15.2: every path feeding the spawn is validated here before
  CreateProcessW (the config loader intentionally does not). All failures
  are LAUNCH_FAILED (exit 5) with agent hints. }
procedure ValidateLaunchPaths(const LP: TLaunchParams);
begin
  if not FileExists(LP.Exe) then
    raise EZxError.Create('LAUNCH_FAILED',
      'Emulator executable not found: ' + LP.Exe, ZX_EXIT_LAUNCH_FAILED,
      ['Check emulator.exe / --exe in the config.',
       'Fix the path or pass an explicit one: --exe <path>.']);
  if (LP.FileName <> '') and (not FileExists(LP.FileName)) then
    raise EZxError.Create('LAUNCH_FAILED',
      'File to open not found: ' + LP.FileName, ZX_EXIT_LAUNCH_FAILED,
      ['Check the --file path; it must exist before launch.',
       'Paths with spaces are fine, they are quoted automatically.']);
  if (LP.WorkDir <> '') and (not DirectoryExists(LP.WorkDir)) then
    raise EZxError.Create('LAUNCH_FAILED',
      'Working directory not found: ' + LP.WorkDir, ZX_EXIT_LAUNCH_FAILED,
      ['Check emulator.workingDir / --workdir in the config.']);
end;

{ The wouldLaunch report for --dry-run (plan C4, spec 15.5). }
function WouldLaunchJson(const LP: TLaunchParams): TJSONObject;
var
  Obj: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
begin
  Obj := TJSONObject.Create;
  try
    Obj.Add('exe', LP.Exe);
    if LP.FileName <> '' then
      Obj.Add('file', LP.FileName);
    if LP.RawArgs <> '' then
      Obj.Add('argsRaw', LP.RawArgs)
    else
    begin
      Arr := TJSONArray.Create;
      Obj.Add('args', Arr);
      if LP.Args <> nil then
        for I := 0 to LP.Args.Count - 1 do
          Arr.Add(LP.Args[I]);
    end;
    Obj.Add('workdir', LP.WorkDir);
    if LP.DesktopName<>'' then Obj.Add('desktop',LP.DesktopName);
  except
    Obj.Free;
    raise;
  end;
  Result := Obj;
end;

procedure WriteLaunchState(const StatePath: String; Pid: DWORD;
  const Exe, FileName, DesktopName: String; Hwnd: Int64);
var
  St: TBridgeState;
begin
  St.Pid := Pid;
  St.Exe := Exe;
  St.FileName := FileName;
  St.DesktopName := DesktopName;
  St.Hwnd := Hwnd;
  St.StartedAt := IsoNowUtc;
  SaveState(StatePath, St);
end;

{ Finds a window of the given process whose title contains the configured
  windowTitle. Returns False when none matches. }
function FindProcessWindow(Pid: DWORD; const TitleSubstring: String;
  out W: TWindowInfo): Boolean;
var
  Wins: TWindowArray;
  I: Integer;
begin
  Result := False;
  Wins := CollectWindows(True);
  for I := 0 to High(Wins) do
    if (Wins[I].Pid = Pid) and Wins[I].Visible and
       TitleMatches(Wins[I].Title, TitleSubstring) then
    begin
      W := Wins[I];
      Exit(True);
    end;
end;

procedure CheckLaunchOpts(Opts: TStrings);
const
  KNOWN_OPTS: array[0..7] of String =
    ('exe', 'file', 'args', 'workdir', 'wait-window', 'wait-ms', 'reuse', 'desktop');
var
  I, J: Integer;
  Known: Boolean;
  Name: String;
begin
  if Opts = nil then
    Exit;
  for I := 0 to Opts.Count - 1 do
  begin
    Name := Opts.Names[I];
    Known := False;
    for J := Low(KNOWN_OPTS) to High(KNOWN_OPTS) do
      if Name = KNOWN_OPTS[J] then
      begin
        Known := True;
        Break;
      end;
    if not Known then
      raise EZxError.Create('INVALID_ARGUMENTS',
        'Unknown option for launch: --' + Name, ZX_EXIT_INVALID_ARGS,
        ['Known options: --exe, --file, --args, --workdir, --wait-window, --wait-ms, --reuse, --desktop.']);
  end;
end;

{ Finds an already running emulator (--reuse): a visible window matching
  the configured title whose process exe equals the launch exe. }
function FindReusableWindow(const Exe, TitleSubstring, DesktopName: String;
  out W: TWindowInfo): Boolean;
var
  Wins: TWindowArray;
  I: Integer;
begin
  Result := False;
  Wins := CollectWindows(True);
  for I := 0 to High(Wins) do
    if Wins[I].Visible and TitleMatches(Wins[I].Title, TitleSubstring) and
       ProcessExeMatches(Wins[I].Pid, Exe) and
       ((DesktopName='') or WindowOnNamedDesktop(Wins[I].Hwnd,DesktopName)) then
    begin
      W := Wins[I];
      Exit(True);
    end;
end;

function WindowJson(const W: TWindowInfo): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('hwnd', Int64(W.Hwnd));
  Result.Add('title', W.Title);
end;

function CmdLaunch(var Ctx: TCommandContext): TJSONObject;
var
  I: Integer;
  LP: TLaunchParams;
  Started: TStartedProcess;
  W: TWindowInfo;
  HaveWindow: Boolean;
  Deadline, NowMs: QWord;
  Previous: TBridgeState;
begin
  if Ctx.Args <> nil then
    for I := 0 to Ctx.Args.Count - 1 do
      raise EZxError.Create('INVALID_ARGUMENTS',
        'launch takes no positional arguments, got: ''' + Ctx.Args[I] + '''',
        ZX_EXIT_INVALID_ARGS,
        ['Options: --exe, --file, --args, --workdir, --wait-window, --wait-ms, --reuse, --desktop.']);
  CheckLaunchOpts(Ctx.Opts);

  ResolveLaunchParams(Ctx.Opts, Ctx.Config, LP);
  try
    ValidateLaunchPaths(LP);
    Deadline := GetTickCount64 + QWord(Ctx.Globals.TimeoutMs);
    if LP.WaitMs>Ctx.Globals.TimeoutMs then
      raise EZxError.Create('WAIT_TIMEOUT','Requested delay exceeds timeout.',ZX_EXIT_TIMEOUT);

    { --reuse: an already running instance of the same exe with a matching
      window wins over starting a new process (spec 6.5). }
    if (LP.DesktopName<>'') and not Ctx.Globals.DryRun then CheckDesktopSupport;
    if LP.Reuse and not Ctx.Globals.DryRun and
       FindReusableWindow(LP.Exe, Ctx.Config.EmulatorWindowTitle, LP.DesktopName, W) then
    begin
      Result := TJSONObject.Create;
      try
        Result.Add('pid', Int64(W.Pid));
        Result.Add('exe', ProcessExePath(W.Pid));
        Result.Add('window', WindowJson(W));
        Result.Add('reused', True);
        if LP.DesktopName<>'' then Result.Add('desktop',LP.DesktopName);
      except
        Result.Free;
        raise;
      end;
      Exit;
    end;

    if Ctx.Globals.DryRun then
    begin
      { spec 15.5: report what would be launched, spawn nothing, write no
        state file. }
      Result := TJSONObject.Create;
      try
        Result.Add('dryRun', True);
        Result.Add('wouldLaunch', WouldLaunchJson(LP));
      except
        Result.Free;
        raise;
      end;
      Exit;
    end;

    if LoadState(Ctx.Config.StateFile,Previous) and ProcessExeMatches(Previous.Pid,Previous.Exe) then
      raise EZxError.Create('ALREADY_RUNNING','A tracked emulator is already running.',ZX_EXIT_GENERIC,
        ['Use launch --reuse, load, or kill first.']);
    StartEmulator(LP.Exe, LaunchCommandLine(LP), LP.WorkDir, Started);
    try
      if Ctx.Log <> nil then
        Ctx.Log.Info('Started pid=' + IntToStr(Started.Pid) + ': ' + LP.Exe);
      { State is written before any window wait: even when the window
        never appears, kill can find and stop this process (AD-8). }
      try
        WriteLaunchState(Ctx.Config.StateFile, Started.Pid, LP.Exe, LP.FileName, LP.DesktopName, 0);
      except
        TerminateProcess(Started.ProcessHandle,1);
        raise;
      end;

      try
        if LP.WaitMs > 0 then
          Sleep(LP.WaitMs);

        HaveWindow := False;
        if LP.WaitWindow then
        begin
          { Poll at 250 ms (spec 16.3) until the emulator window shows up or
            the global timeout expires. Monotonic clock (plan C5 pattern). }
          repeat
            if FindProcessWindow(Started.Pid, Ctx.Config.EmulatorWindowTitle, W) then
            begin
              HaveWindow := True;
              Break;
            end;
            NowMs := GetTickCount64;
            if NowMs>=Deadline then Break;
            Sleep(Math.Min(QWord(WAIT_POLL_MS),Deadline-NowMs));
          until False;
          if not HaveWindow then
            raise EZxError.Create('WAIT_TIMEOUT',
              'Emulator window did not appear within ' +
              IntToStr(Ctx.Globals.TimeoutMs) + ' ms (pid ' +
              IntToStr(Started.Pid) + ').', ZX_EXIT_TIMEOUT,
              ['The process was started; stop it with: kill --json',
               'Check the window title: zxbridge.exe list-windows --json',
               'Increase --timeout-ms or check emulator.windowTitle in the config.']);
          if LP.DesktopName<>'' then PlaceOnDesktop(W.Hwnd,LP.DesktopName,Deadline);
          { Refresh the state file with the window handle. }
          WriteLaunchState(Ctx.Config.StateFile, Started.Pid, LP.Exe,
            LP.FileName, LP.DesktopName, Int64(W.Hwnd));
        end;
      except
        { Keep the normal timeout/kill contract for ordinary launches. If a
          named placement fails, clean up only the process just spawned. }
        if (LP.DesktopName<>'') and
           (TerminateAndWaitChecked(Started.Pid,LP.Exe) or not ProcessExists(Started.Pid)) then
          DeleteState(Ctx.Config.StateFile);
        raise;
      end;

      Result := TJSONObject.Create;
      try
        Result.Add('pid', Int64(Started.Pid));
        Result.Add('exe', LP.Exe);
        if LP.DesktopName<>'' then Result.Add('desktop',LP.DesktopName);
        if LP.FileName <> '' then
          Result.Add('file', LP.FileName);
        if HaveWindow then
          Result.Add('window', WindowJson(W));
      except
        Result.Free;
        raise;
      end;
    finally
      CloseStartedProcess(Started);
    end;
  finally
    FreeLaunchParams(LP);
  end;
end;

{ -------------------------------------------------------------------
  kill
  ------------------------------------------------------------------- }

function TargetToJson(Pid: DWORD; const ExePath: String): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('pid', Int64(Pid));
  Result.Add('exe', ExePath);
end;

function ComputeKillTargets(const StateFilePath, EmulatorExe: String;
  AllMatching: Boolean; out StaleState: Boolean): TJSONArray;
var
  St: TBridgeState;
  Procs: TProcessArray;
  I: Integer;
begin
  StaleState := False;
  Result := TJSONArray.Create;
  try
    if AllMatching then
    begin
      Procs := FindProcessesByExe(EmulatorExe);
      for I := 0 to High(Procs) do
        Result.Add(TargetToJson(Procs[I].Pid, Procs[I].ExePath));
    end
    else
    begin
      if not LoadState(StateFilePath, St) then
        raise EZxError.Create('STATE_INVALID',
          'Nothing to kill: no state file at ' + StateFilePath,
          ZX_EXIT_GENERIC,
          ['Start the emulator first: zxbridge.exe launch --json',
           'Or terminate by exe match: kill --all-matching']);
      { AD-8: terminate only when the process still runs the recorded exe;
        a reused PID of an unrelated process refuses with STATE_INVALID. }
      if not ProcessExists(St.Pid) then
        StaleState := True
      else if not ProcessExeMatches(St.Pid, St.Exe) then
        raise EZxError.Create('STATE_INVALID',
          'PID ' + IntToStr(St.Pid) + ' no longer runs the recorded exe: ' +
          St.Exe, ZX_EXIT_GENERIC,
          ['The PID was probably reused by an unrelated process; refusing to kill it (AD-8).',
           'Delete the stale state file: ' + StateFilePath,
           'Or target the emulator exe directly: kill --all-matching']);
      if not StaleState then
        Result.Add(TargetToJson(St.Pid, ProcessExePath(St.Pid)));
    end;
  except
    Result.Free;
    raise;
  end;
end;

function CmdKill(var Ctx: TCommandContext): TJSONObject;
const
  KNOWN_OPTS: array[0..0] of String = ('all-matching');
var
  I: Integer;
  Name: String;
  AllMatching, StaleState: Boolean;
  Targets, Killed: TJSONArray;
  T: TJSONData;
  Pid: DWORD;
  Session: TBridgeState;
begin
  if Ctx.Args <> nil then
    for I := 0 to Ctx.Args.Count - 1 do
      raise EZxError.Create('INVALID_ARGUMENTS',
        'kill takes no positional arguments, got: ''' + Ctx.Args[I] + '''',
        ZX_EXIT_INVALID_ARGS,
        ['Options: --all-matching, --dry-run.']);
  if Ctx.Opts <> nil then
    for I := 0 to Ctx.Opts.Count - 1 do
    begin
      Name := Ctx.Opts.Names[I];
      if Name <> KNOWN_OPTS[0] then
        raise EZxError.Create('INVALID_ARGUMENTS',
          'Unknown option for kill: --' + Name, ZX_EXIT_INVALID_ARGS,
          ['Known options: --all-matching.']);
    end;

  AllMatching := (Ctx.Opts <> nil) and
    (Ctx.Opts.IndexOfName('all-matching') >= 0);
  Targets := ComputeKillTargets(Ctx.Config.StateFile,
    Ctx.Config.EmulatorExe, AllMatching, StaleState);
  try
    if Ctx.Globals.DryRun then
    begin
      { spec 15.5: report what would be killed, change nothing. The stale
        state file is left alone in dry-run. }
      Result := TJSONObject.Create;
      try
        Result.Add('dryRun', True);
        Result.Add('wouldKill', Targets.Clone as TJSONArray);
      except
        Result.Free;
        raise;
      end;
      Exit;
    end;

    Killed := TJSONArray.Create;
    Result := TJSONObject.Create;
    try
      Result.Add('killed', Killed);
      for I := 0 to Targets.Count - 1 do
      begin
        T := Targets.Items[I];
        Pid := DWORD(TJSONObject(T).Int64s['pid']);
        if not TerminateAndWaitChecked(Pid, TJSONObject(T).Strings['exe']) then
          raise EZxError.Create('KILL_FAILED',
            'Could not terminate pid ' + IntToStr(Pid) + ' (' +
            TJSONObject(T).Strings['exe'] + ')', ZX_EXIT_GENERIC,
            ['The process may be protected or hung.',
             'Retry, or close the emulator window manually.']);
        if Ctx.Log <> nil then
          Ctx.Log.Info('Terminated pid=' + IntToStr(Pid));
        Killed.Add(T.Clone);
      end;
      { State cleanup: after a successful kill, and also when the recorded
        process was already gone (stale state, spec 17). DeleteState is a
        no-op when the file is absent. }
      if not AllMatching or (LoadState(Ctx.Config.StateFile,Session) and
        SamePath(Session.Exe,Ctx.Config.EmulatorExe)) then DeleteState(Ctx.Config.StateFile);
    except
      Result.Free;
      raise;
    end;
  finally
    Targets.Free;
  end;
end;

function CmdRestart(var C: TCommandContext): TJSONObject;
var
  St: TBridgeState;
  Child: TCommandContext;
  Options: TStringList;
  Killed: TJSONObject;
  FileName: String;
  HaveState: Boolean;
  LP: TLaunchParams;
begin
  if C.Args.Count<>0 then
    raise EZxError.Create('INVALID_ARGUMENTS','Expected --file or no arguments',ZX_EXIT_INVALID_ARGS);
  if (C.CommandName = 'reset') and (C.Config.ResetMethod = 'keys') then begin
    Child := C;
    Child.CommandName := 'keys';
    Child.Args := C.Config.ResetKeys;
    Result := InputCommand(Child);
    Result.Add('method', 'keys');
    Exit;
  end;
  HaveState := LoadState(C.Config.StateFile,St);
  FileName := C.Opts.Values['file'];
  if C.CommandName='reset' then begin
    if not HaveState then raise EZxError.Create('STATE_INVALID','No previous launch to reset.',ZX_EXIT_GENERIC);
    FileName := St.FileName;
  end else if FileName='' then raise EZxError.Create('INVALID_ARGUMENTS','load requires --file',ZX_EXIT_INVALID_ARGS);
  Options := TStringList.Create;
  try
    Child := C; Child.Opts := Options;
    Options.Values['file'] := FileName;
    Options.Values['wait-window'] := '1';
    if HaveState and (St.DesktopName<>'') then Options.Values['desktop'] := St.DesktopName;
    ResolveLaunchParams(Options,C.Config,LP);
    try
      ValidateLaunchPaths(LP);
      if (LP.DesktopName<>'') and not C.Globals.DryRun then CheckDesktopSupport;
    finally FreeLaunchParams(LP); end;
    if HaveState and not C.Globals.DryRun then begin
      Options.Clear;
      Killed := CmdKill(Child); Killed.Free;
      Options.Values['file'] := FileName;
      Options.Values['wait-window'] := '1';
      if St.DesktopName<>'' then Options.Values['desktop'] := St.DesktopName;
    end;
    Result := CmdLaunch(Child);
    Result.Add('method','restart_last_file');
  finally Options.Free; end;
end;

function ProcessCommand(var C: TCommandContext): TJSONObject;
var Mutex: THandle; LockName: WideString; Started,Elapsed: QWord;
begin
  LockName := Utf8ToWide('Local\zxbridge-'+MD5Print(MD5String(NormalizePath(C.Config.StateFile))));
  Mutex := CreateMutexW(nil,False,PWideChar(LockName));
  if Mutex=0 then raise EZxError.Create('STATE_LOCK_FAILED','Cannot open session lock.',ZX_EXIT_GENERIC);
  try
    Started := GetTickCount64;
    if not (WaitForSingleObject(Mutex,C.Globals.TimeoutMs) in [WAIT_OBJECT_0,WAIT_ABANDONED]) then
      raise EZxError.Create('WAIT_TIMEOUT','Timed out waiting for session lock.',ZX_EXIT_TIMEOUT);
    try
      Elapsed := GetTickCount64-Started;
      if Elapsed>=QWord(C.Globals.TimeoutMs) then raise EZxError.Create('WAIT_TIMEOUT','Session deadline expired.',ZX_EXIT_TIMEOUT);
      Dec(C.Globals.TimeoutMs,Integer(Elapsed));
      case C.CommandName of
        'launch': Result := CmdLaunch(C);
        'kill': Result := CmdKill(C);
        else Result := CmdRestart(C);
      end;
    finally ReleaseMutex(Mutex); end;
  finally CloseHandle(Mutex); end;
end;

procedure RegisterProcessCommands;
begin
  RegisterCommand('load', @ProcessCommand);
  RegisterCommand('reset', @ProcessCommand);
  RegisterCommand('launch', @ProcessCommand);
  RegisterCommand('kill', @ProcessCommand);
end;

initialization
  RegisterProcessCommands;

end.
