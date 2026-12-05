unit test_processmgr;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Tests for processmgr + cmd_process (plan C4):
  - file placeholder substitution and command line quoting,
  - option resolution (--workdir over emulator.workingDir),
  - AD-8 exe validation against the current process (safe, read-only),
  - dry-run launch (wouldLaunch, no CreateProcessW) and dry-run kill
    (wouldKill, no TerminateProcess) through cli.ExecuteCommand,
  - kill error paths: broken/missing state and exe mismatch.

  No real emulator is ever started; the only process touched is the test
  runner itself, and only via query APIs.
}

interface

uses
  Classes, SysUtils, fpcunit, testregistry;

type
  TProcessMgrTests = class(TTestCase)
  private
    FConfigPath, FStatePath: String;
    { Writes a test config whose emulator.exe is this test runner (a path
      that provably exists) and whose state file lives under .tmp. }
    procedure WriteConfig;
    function RunCmd(const CommandName: String; Opts: TStringList;
      DryRun: Boolean; out JsonText: String): Integer;
  published
    procedure BuildArgs_placeholderReplaced;
    procedure BuildArgs_noPlaceholder_fileAppended;
    procedure BuildArgs_noFile_configArgsUnchanged;
    procedure BuildArgs_noConfigArgs_fileOnly;
    procedure BuildCommandLine_exeWithSpaces_quoted;
    procedure BuildCommandLine_argWithQuote_escaped;
    procedure BuildCommandLine_argTrailingBackslash_doubled;
    procedure ProcessExeMatches_ownPid_ownExe;
    procedure ProcessExeMatches_ownPid_otherExe_false;
    procedure ProcessExeMatches_deadPid_false;
    procedure FindProcessesByExe_excludesOwnPid;
    procedure Resolve_workdirOpt_beatsConfig;
    procedure Resolve_defaultWorkdir_isExeDir;
    procedure Resolve_rawArgs_winOverConfigArgs;
    procedure DryRunLaunch_reportsWouldLaunch_nothingSpawned;
    procedure DryRunLaunch_badExe_launchFailedExit5;
    procedure DryRunKill_statefulPid_inWouldKill;
    procedure Kill_noStateFile_stateInvalid;
    procedure Kill_exeMismatch_stateInvalid;
    procedure Kill_staleState_emptyTargets;
  end;

implementation

uses
  Windows, fpJSON, jsonparser,
  commands, cli, config, processmgr, cmd_process, state, winutils;

const
  TMP_DIR = '.tmp\test-process';

{ JSON-escape backslashes for embedding paths in a config. }
function JEsc(const S: String): String;
begin
  Result := StringReplace(S, '\', '\\', [rfReplaceAll]);
end;

procedure TProcessMgrTests.WriteConfig;
var
  ExePath, StateAbs: String;
begin
  ForceDirectories(TMP_DIR);
  ExePath := ExpandFileName(ParamStr(0));
  FStatePath := TMP_DIR + '\state-' + IntToStr(Random(1000000)) + '.json';
  StateAbs := FStatePath;
  FConfigPath := TMP_DIR + '\cfg-' + IntToStr(Random(1000000)) + '.json';
  with TStringList.Create do
    try
      Text :=
        '{' +
        '"defaultProfile": "t",' +
        '"profiles": {"t": {' +
        '  "emulator": {"exe": "' + JEsc(ExePath) + '",' +
        '    "arguments": ["{file}", "-fast"],' +
        '    "windowTitle": "NoSuchWindowTitle-ZxTest"},' +
        '  "output": {"dir": "' + JEsc(TMP_DIR) + '",' +
        '    "stateFile": "' + JEsc(StateAbs) + '"}' +
        '}}}';
      SaveToFile(FConfigPath);
    finally
      Free;
    end;
end;

function TProcessMgrTests.RunCmd(const CommandName: String;
  Opts: TStringList; DryRun: Boolean; out JsonText: String): Integer;
var
  G: TGlobalOptions;
  Args, O: TStringList;
  R: TCliResult;
begin
  FillChar(G, SizeOf(G), 0);
  G.ConfigPath := FConfigPath;
  G.TimeoutMs := 1000;
  G.DryRun := DryRun;
  Args := TStringList.Create;
  O := Opts;
  if O = nil then
    O := TStringList.Create;
  try
    R := ExecuteCommand(CommandName, G, Args, O, nil);
    JsonText := R.JsonText;
    Result := R.ExitCode;
  finally
    Args.Free;
    if Opts = nil then
      O.Free;
  end;
end;

{ -------------------------------------------------------------------
  BuildLaunchArgs / BuildCommandLine (pure helpers)
  ------------------------------------------------------------------- }

procedure TProcessMgrTests.BuildArgs_placeholderReplaced;
var
  Cfg, R: TStringList;
begin
  Cfg := TStringList.Create;
  try
    Cfg.Add('--load={file}');
    Cfg.Add('-fast');
    R := BuildLaunchArgs(Cfg, 'D:\games\my app.tap');
    try
      AssertEquals(2, R.Count);
      AssertEquals('--load=D:\games\my app.tap', R[0]);
      AssertEquals('-fast', R[1]);
    finally
      R.Free;
    end;
  finally
    Cfg.Free;
  end;
end;

procedure TProcessMgrTests.BuildArgs_noPlaceholder_fileAppended;
var
  Cfg, R: TStringList;
begin
  Cfg := TStringList.Create;
  try
    Cfg.Add('-fast');
    R := BuildLaunchArgs(Cfg, 'D:\a\b.sna');
    try
      AssertEquals(2, R.Count);
      AssertEquals('-fast', R[0]);
      AssertEquals('D:\a\b.sna', R[1]);
    finally
      R.Free;
    end;
  finally
    Cfg.Free;
  end;
end;

procedure TProcessMgrTests.BuildArgs_noFile_configArgsUnchanged;
var
  Cfg, R: TStringList;
begin
  Cfg := TStringList.Create;
  try
    Cfg.Add('{file}');
    Cfg.Add('-fast');
    R := BuildLaunchArgs(Cfg, '');
    try
      AssertEquals(1, R.Count);
      AssertEquals('-fast', R[0]);
    finally
      R.Free;
    end;
  finally
    Cfg.Free;
  end;
end;

procedure TProcessMgrTests.BuildArgs_noConfigArgs_fileOnly;
var
  R: TStringList;
begin
  R := BuildLaunchArgs(nil, 'D:\x.tap');
  try
    AssertEquals(1, R.Count);
    AssertEquals('D:\x.tap', R[0]);
  finally
    R.Free;
  end;
end;

procedure TProcessMgrTests.BuildCommandLine_exeWithSpaces_quoted;
var
  A: TStringList;
begin
  A := TStringList.Create;
  try
    A.Add('file.tap');
    AssertEquals('"D:\my emu\emul.exe" file.tap',
      BuildCommandLine('D:\my emu\emul.exe', A));
  finally
    A.Free;
  end;
end;

procedure TProcessMgrTests.BuildCommandLine_argWithQuote_escaped;
var
  A: TStringList;
begin
  A := TStringList.Create;
  try
    A.Add('say "hi"');
    AssertEquals('C:\e.exe "say \"hi\""', BuildCommandLine('C:\e.exe', A));
  finally
    A.Free;
  end;
end;

procedure TProcessMgrTests.BuildCommandLine_argTrailingBackslash_doubled;
var
  A: TStringList;
begin
  A := TStringList.Create;
  try
    { No spaces: stays unquoted, a trailing backslash is harmless. }
    A.Add('D:\games\');
    AssertEquals('C:\e.exe D:\games\', BuildCommandLine('C:\e.exe', A));
    { Spaces force quoting, and the trailing backslash must then double so
      it does not escape the closing quote. }
    A.Clear;
    A.Add('D:\my games\');
    AssertEquals('C:\e.exe "D:\my games\\"',
      BuildCommandLine('C:\e.exe', A));
  finally
    A.Free;
  end;
end;

{ -------------------------------------------------------------------
  AD-8 validation helpers against the current process (read-only)
  ------------------------------------------------------------------- }

procedure TProcessMgrTests.ProcessExeMatches_ownPid_ownExe;
begin
  AssertTrue(ProcessExeMatches(GetCurrentProcessId,
    ExpandFileName(ParamStr(0))));
end;

procedure TProcessMgrTests.ProcessExeMatches_ownPid_otherExe_false;
begin
  AssertFalse(ProcessExeMatches(GetCurrentProcessId,
    'C:\definitely\missing\emu.exe'));
end;

procedure TProcessMgrTests.ProcessExeMatches_deadPid_false;
begin
  { PID 4 is the System process; its exe path cannot be resolved via
    QueryFullProcessImageNameW, so it must count as mismatch (never kill
    what cannot be verified). }
  AssertFalse(ProcessExeMatches(4, 'C:\Windows\System32\ntoskrnl.exe'));
end;

procedure TProcessMgrTests.FindProcessesByExe_excludesOwnPid;
var
  R: TProcessArray;
  I: Integer;
begin
  R := FindProcessesByExe(ExpandFileName(ParamStr(0)));
  for I := 0 to High(R) do
    AssertFalse('own pid must be excluded',
      R[I].Pid = GetCurrentProcessId);
end;

{ -------------------------------------------------------------------
  Option resolution (pure)
  ------------------------------------------------------------------- }

procedure TProcessMgrTests.Resolve_workdirOpt_beatsConfig;
var
  Cfg: TBridgeConfig;
  Opts: TStringList;
  LP: TLaunchParams;
begin
  Cfg := TBridgeConfig.Create;
  Opts := TStringList.Create;
  try
    Cfg.EmulatorExe := ExpandFileName(ParamStr(0));
    Cfg.EmulatorWorkingDir := 'D:\config-dir';
    Opts.Add('workdir=.tmp');
    ResolveLaunchParams(Opts, Cfg, LP);
    try
      AssertEquals(ExpandFileName('.tmp'), LP.WorkDir);
    finally
      FreeLaunchParams(LP);
    end;
  finally
    Opts.Free;
    Cfg.Free;
  end;
end;

procedure TProcessMgrTests.Resolve_defaultWorkdir_isExeDir;
var
  Cfg: TBridgeConfig;
  LP: TLaunchParams;
begin
  Cfg := TBridgeConfig.Create;
  try
    Cfg.EmulatorExe := ExpandFileName(ParamStr(0));
    Cfg.EmulatorWorkingDir := ExtractFileDir(Cfg.EmulatorExe);
    ResolveLaunchParams(nil, Cfg, LP);
    try
      AssertEquals(ExtractFileDir(Cfg.EmulatorExe), LP.WorkDir);
      AssertFalse(LP.WaitWindow);
      AssertFalse(LP.Reuse);
    finally
      FreeLaunchParams(LP);
    end;
  finally
    Cfg.Free;
  end;
end;

procedure TProcessMgrTests.Resolve_rawArgs_winOverConfigArgs;
var
  Cfg: TBridgeConfig;
  Opts: TStringList;
  LP: TLaunchParams;
begin
  Cfg := TBridgeConfig.Create;
  Opts := TStringList.Create;
  try
    Cfg.EmulatorExe := 'C:\emu\emul.exe';
    Cfg.EmulatorArguments.Add('{file}');
    Opts.Add('args=-nohelp --fullscreen');
    Opts.Add('file=D:\a b.tap');
    ResolveLaunchParams(Opts, Cfg, LP);
    try
      AssertTrue('raw args kept verbatim', LP.RawArgs = '-nohelp --fullscreen');
      { Config args must NOT be built when raw args are given. }
      AssertTrue(LP.Args = nil);
      AssertEquals('C:\emu\emul.exe -nohelp --fullscreen "D:\a b.tap"',
        LaunchCommandLine(LP));
    finally
      FreeLaunchParams(LP);
    end;
  finally
    Opts.Free;
    Cfg.Free;
  end;
end;

{ -------------------------------------------------------------------
  Dry-run launch through the real handler (no CreateProcessW)
  ------------------------------------------------------------------- }

procedure TProcessMgrTests.DryRunLaunch_reportsWouldLaunch_nothingSpawned;
var
  Code: Integer;
  S, AbsState: String;
  D: TJSONData;
  WL: TJSONObject;
begin
  WriteConfig;
  AbsState := ExpandFileName(FStatePath);
  SysUtils.DeleteFile(AbsState);
  Code := RunCmd('launch', nil, True, S);
  AssertEquals(0, Code);
  D := GetJSON(S);
  try
    AssertTrue(D.GetPath('ok').AsBoolean);
    AssertTrue(D.GetPath('dryRun').AsBoolean);
    WL := TJSONObject(D.GetPath('wouldLaunch'));
    AssertEquals(ExpandFileName(ParamStr(0)), WL.Strings['exe']);
    AssertEquals(ExtractFileDir(ExpandFileName(ParamStr(0))),
      WL.Strings['workdir']);
    AssertEquals('-fast', WL.GetPath('args[0]').AsString);
  finally
    D.Free;
  end;
  { Dry-run must not write a state file. }
  AssertFalse('dry-run wrote a state file', FileExists(AbsState));
end;

procedure TProcessMgrTests.DryRunLaunch_badExe_launchFailedExit5;
var
  Code: Integer;
  S: String;
  Opts: TStringList;
  D: TJSONData;
begin
  WriteConfig;
  Opts := TStringList.Create;
  try
    Opts.Add('exe=D:\missing\nope.exe');
    Code := RunCmd('launch', Opts, True, S);
  finally
    Opts.Free;
  end;
  { Validation runs before the dry-run report (plan C4). }
  AssertEquals(ZX_EXIT_LAUNCH_FAILED, Code);
  D := GetJSON(S);
  try
    AssertFalse(D.GetPath('ok').AsBoolean);
    AssertEquals('LAUNCH_FAILED', D.GetPath('error.code').AsString);
  finally
    D.Free;
  end;
end;

{ -------------------------------------------------------------------
  Dry-run / error-path kill through the real handler
  ------------------------------------------------------------------- }

procedure TProcessMgrTests.DryRunKill_statefulPid_inWouldKill;
var
  Code: Integer;
  S: String;
  D: TJSONData;
  Arr: TJSONArray;
  St: TBridgeState;
begin
  WriteConfig;
  St.Pid := GetCurrentProcessId;
  St.Exe := ProcessExePath(GetCurrentProcessId);
  St.FileName := '';
  St.Hwnd := 0;
  St.StartedAt := IsoNowUtc;
  SaveState(ExpandFileName(FStatePath), St);
  Code := RunCmd('kill', nil, True, S);
  try
    AssertEquals(0, Code);
    D := GetJSON(S);
    try
      AssertTrue(D.GetPath('ok').AsBoolean);
      AssertTrue(D.GetPath('dryRun').AsBoolean);
      Arr := TJSONArray(D.GetPath('wouldKill'));
      AssertEquals(1, Arr.Count);
      AssertEquals(Int64(GetCurrentProcessId),
        Arr.Objects[0].Int64s['pid']);
      { Normalized comparison: the exe path may differ in case. }
      AssertTrue(SamePath(Arr.Objects[0].Strings['exe'],
        ExpandFileName(ParamStr(0))));
    finally
      D.Free;
    end;
  finally
    { Dry-run must leave the state file in place; clean it up here. }
    SysUtils.DeleteFile(ExpandFileName(FStatePath));
  end;
  { Still alive: TerminateProcess was never called (obviously, but the
    test existing at this point is the assertion). }
end;

procedure TProcessMgrTests.Kill_noStateFile_stateInvalid;
var
  Code: Integer;
  S: String;
  D: TJSONData;
begin
  WriteConfig;
  SysUtils.DeleteFile(ExpandFileName(FStatePath));
  Code := RunCmd('kill', nil, False, S);
  AssertEquals(ZX_EXIT_GENERIC, Code);
  D := GetJSON(S);
  try
    AssertEquals('STATE_INVALID', D.GetPath('error.code').AsString);
  finally
    D.Free;
  end;
end;

procedure TProcessMgrTests.Kill_exeMismatch_stateInvalid;
var
  Code: Integer;
  S: String;
  D: TJSONData;
  St: TBridgeState;
  Stale: Boolean;
begin
  WriteConfig;
  { State records the current PID with a WRONG exe: simulates PID reuse
    by an unrelated process (AD-8). Must refuse, must not terminate. }
  St.Pid := GetCurrentProcessId;
  St.Exe := 'C:\EMU-DIFFERENT\emul.exe';
  St.FileName := '';
  St.Hwnd := 0;
  St.StartedAt := IsoNowUtc;
  SaveState(ExpandFileName(FStatePath), St);
  try
    Stale := False;
    try
      ComputeKillTargets(ExpandFileName(FStatePath),
        'C:\EMU-DIFFERENT\emul.exe', False, Stale).Free;
      Fail('expected STATE_INVALID on exe mismatch');
    except
      on E: EZxError do
        AssertEquals('STATE_INVALID', E.Code);
    end;
    { Same through the handler. }
    Code := RunCmd('kill', nil, False, S);
    AssertEquals(ZX_EXIT_GENERIC, Code);
    D := GetJSON(S);
    try
      AssertEquals('STATE_INVALID', D.GetPath('error.code').AsString);
    finally
      D.Free;
    end;
  finally
    SysUtils.DeleteFile(ExpandFileName(FStatePath));
  end;
end;

{ Finds a PID that provably does not exist (OpenProcess fails), so the
  stale-state path does not depend on OS-reserved PIDs. }
function FindDeadPid: DWORD;
var
  P: DWORD;
  H: THandle;
begin
  P := $70000000;
  while True do
  begin
    H := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, P);
    if H = 0 then
      Exit(P);
    CloseHandle(H);
    Dec(P);
  end;
end;

procedure TProcessMgrTests.Kill_staleState_emptyTargets;
var
  St: TBridgeState;
  Arr: TJSONArray;
  Stale: Boolean;
begin
  WriteConfig;
  { A dead PID in the state file: must be treated as "already gone",
    i.e. empty kill list + stale flag (no error). }
  St.Pid := FindDeadPid;
  St.Exe := 'C:\emu\emul.exe';
  St.FileName := '';
  St.Hwnd := 0;
  St.StartedAt := IsoNowUtc;
  SaveState(ExpandFileName(FStatePath), St);
  try
    Arr := ComputeKillTargets(ExpandFileName(FStatePath),
      'C:\emu\emul.exe', False, Stale);
    try
      AssertTrue('stale flag set', Stale);
      AssertEquals(0, Arr.Count);
    finally
      Arr.Free;
    end;
  finally
    SysUtils.DeleteFile(ExpandFileName(FStatePath));
  end;
end;

initialization
  Randomize;
  RegisterTest('processmgr', TProcessMgrTests);

end.
