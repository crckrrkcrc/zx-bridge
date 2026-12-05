unit test_cli;

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TCliParseTests = class(TTestCase)
  published
    procedure ParseGlobalsBeforeAndAfterCommand;
    procedure ParsePositionalArgs;
    procedure ParseCommandOptionsWithValue;
    procedure ParseCommandFlagOption;
    procedure ParseEqualsForm;
    procedure UnknownOption_beforeCommand_raisesExit2;
    procedure UnknownOption_beforeCommand_isEzxError;
    procedure InvalidTimeout_raises;
    procedure MissingValue_raises;
    procedure UnknownCommand_exit2;
    procedure Compare_missingGolden_exit2;
    procedure ParseProfile;
    procedure LogLevel_parse;
    procedure FlagWithValue_raises;
    procedure FlagWithEmptyValue_raises;
    procedure RunParsed_bogusLogLevel_invalidArgs;
    procedure RunParsed_logFileInSystemRoot_exit11;
  end;

implementation

uses
  SysUtils, Classes, commands, logger, cli, cmd_system, imaging;

procedure TCliParseTests.ParseGlobalsBeforeAndAfterCommand;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  { Globals may appear both before and after the command name. }
  ParseArgs(['--json', 'version', '--pretty', '--verbose'], G, Cmd, Args, Opts);
  try
    CheckEquals('version', Cmd, 'command name');
    CheckTrue(G.Json, '--json before command');
    CheckTrue(G.Pretty, '--pretty after command');
    CheckTrue(G.Verbose, '--verbose after command');
    CheckEquals(10000, G.TimeoutMs, 'default timeout');
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.ParsePositionalArgs;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  ParseArgs(['keys', 'ENTER', 'A'], G, Cmd, Args, Opts);
  try
    CheckEquals('keys', Cmd);
    CheckEquals(2, Args.Count, 'positional args count');
    CheckEquals('ENTER', Args[0]);
    CheckEquals('A', Args[1]);
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.ParseCommandOptionsWithValue;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  ParseArgs(['screenshot', '--out', 'out\screen.png'], G, Cmd, Args, Opts);
  try
    CheckEquals(1, Opts.Count, 'opts count');
    CheckEquals('out=out\screen.png', Opts[0]);
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.ParseCommandFlagOption;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  ParseArgs(['kill', '--dry-run', '--all-matching'], G, Cmd, Args, Opts);
  try
    CheckTrue(G.DryRun, '--dry-run is a global flag');
    CheckEquals(1, Opts.Count, 'opts count');
    CheckEquals('all-matching=1', Opts[0], 'flag form');
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.ParseEqualsForm;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  ParseArgs(['--config=config\test.json', 'version', '--log-level=debug'],
    G, Cmd, Args, Opts);
  try
    CheckEquals('version', Cmd);
    CheckEquals('config\test.json', G.ConfigPath);
    CheckEquals('debug', G.LogLevel);
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.UnknownOption_beforeCommand_raisesExit2;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  try
    ParseArgs(['--bogus', 'version'], G, Cmd, Args, Opts);
    Fail('expected EZxError');
  except
    on E: EZxError do
    begin
      CheckEquals(ZX_EXIT_INVALID_ARGS, E.ExitCode, 'exit code');
      Args.Free;
      Opts.Free;
    end;
  end;
end;

procedure TCliParseTests.UnknownOption_beforeCommand_isEzxError;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  try
    ParseArgs(['--zzz'], G, Cmd, Args, Opts);
    Fail('expected EZxError');
  except
    on E: EZxError do
    begin
      CheckEquals('INVALID_ARGUMENTS', E.Code);
      Args.Free;
      Opts.Free;
    end;
  end;
end;

procedure TCliParseTests.InvalidTimeout_raises;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  try
    ParseArgs(['--timeout-ms', 'abc', 'version'], G, Cmd, Args, Opts);
    Fail('expected EZxError');
  except
    on E: EZxError do
    begin
      CheckEquals(ZX_EXIT_INVALID_ARGS, E.ExitCode);
      Args.Free;
      Opts.Free;
    end;
  end;
end;

procedure TCliParseTests.MissingValue_raises;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  try
    ParseArgs(['--config'], G, Cmd, Args, Opts);
    Fail('expected EZxError');
  except
    on E: EZxError do
    begin
      Args.Free;
      Opts.Free;
    end;
  end;
end;

procedure TCliParseTests.UnknownCommand_exit2;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
  Res: TCliResult;
begin
  ParseArgs(['frobnicate'], G, Cmd, Args, Opts);
  try
    Res := ExecuteCommand(Cmd, G, Args, Opts);
    CheckEquals(ZX_EXIT_INVALID_ARGS, Res.ExitCode, 'exit code');
    CheckTrue(Pos('INVALID_ARGUMENTS', Res.JsonText) > 0, 'error code in json');
    CheckTrue((Pos('"ok" : false', Res.JsonText) > 0) or
              (Pos('"ok": false', Res.JsonText) > 0) or
              (Pos('"ok":false', Res.JsonText) > 0), 'ok false');
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.Compare_missingGolden_exit2;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
  Res: TCliResult;
begin
  ForceDirectories('.tmp\test-cli');
  with TStringList.Create do
    try
      Text := '{"defaultProfile": "p1", "profiles": {"p1": {' +
        '"emulator": {"exe": "x.exe", "windowTitle": "T"},' +
        '"output": {"dir": "out"}}}}';
      SaveToFile('.tmp\test-cli\stub.json');
    finally
      Free;
    end;
  ParseArgs(['compare'], G, Cmd, Args, Opts);
  G.ConfigPath := '.tmp\test-cli\stub.json';
  try
    Res := ExecuteCommand(Cmd, G, Args, Opts);
    CheckEquals(ZX_EXIT_INVALID_ARGS, Res.ExitCode, 'missing golden path');
    CheckTrue(Pos('INVALID_ARGUMENTS', Res.JsonText) > 0);
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.ParseProfile;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  ParseArgs(['--profile', 'unreal-nedoos', 'version'], G, Cmd, Args, Opts);
  try
    CheckEquals('unreal-nedoos', G.Profile);
    CheckEquals(10000, G.TimeoutMs, 'default timeout ms');
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.LogLevel_parse;
var
  L: TLogLevel;
begin
  CheckTrue(ParseLogLevel('debug', L));
  CheckTrue(L = llDebug, 'debug parsed');
  CheckTrue(ParseLogLevel('WARN', L), 'case-insensitive');
  CheckTrue(L = llWarn, 'warn parsed');
  CheckFalse(ParseLogLevel('nope', L), 'unknown rejected');
end;

procedure TCliParseTests.FlagWithValue_raises;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  { A flag option with a value (--json=false) must not act as --json. }
  try
    ParseArgs(['--json=false', 'version'], G, Cmd, Args, Opts);
    Fail('expected EZxError');
  except
    on E: EZxError do
    begin
      CheckEquals(ZX_EXIT_INVALID_ARGS, E.ExitCode, 'exit code');
      CheckEquals('INVALID_ARGUMENTS', E.Code, 'error code');
      Args.Free;
      Opts.Free;
    end;
  end;
end;

procedure TCliParseTests.FlagWithEmptyValue_raises;
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
begin
  { --json= has '=' but an empty inline value; it must be rejected just
    like --json=false. }
  try
    ParseArgs(['--json=', 'version'], G, Cmd, Args, Opts);
    Fail('expected EZxError');
  except
    on E: EZxError do
    begin
      CheckEquals(ZX_EXIT_INVALID_ARGS, E.ExitCode, 'exit code');
      CheckEquals('INVALID_ARGUMENTS', E.Code, 'error code');
      Args.Free;
      Opts.Free;
    end;
  end;
end;

procedure TCliParseTests.RunParsed_bogusLogLevel_invalidArgs;
{ EZxError raised by BuildLogger must keep code, exit code and hints. }
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
  Res: TCliResult;
begin
  ParseArgs(['version'], G, Cmd, Args, Opts);
  try
    G.LogLevel := 'bogus';
    Res := RunParsed(G, Cmd, Args, Opts);
    CheckEquals(ZX_EXIT_INVALID_ARGS, Res.ExitCode, 'exit code');
    CheckTrue(Pos('INVALID_ARGUMENTS', Res.JsonText) > 0, 'error code in json');
    CheckTrue(Pos('Allowed values', Res.JsonText) > 0, 'hints kept');
  finally
    Args.Free;
    Opts.Free;
  end;
end;

procedure TCliParseTests.RunParsed_logFileInSystemRoot_exit11;
{ --log-file into a system directory is rejected before logging starts. }
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
  Res: TCliResult;
  SysRoot: String;
begin
  SysRoot := SysUtils.GetEnvironmentVariable('SystemRoot');
  if SysRoot = '' then
    Exit;
  ParseArgs(['version'], G, Cmd, Args, Opts);
  try
    G.LogFile := SysRoot + '\zxbridge-runparsed-test.log';
    Res := RunParsed(G, Cmd, Args, Opts);
    CheckEquals(ZX_EXIT_SECURITY, Res.ExitCode, 'exit code');
    CheckTrue(Pos('FORBIDDEN_PATH', Res.JsonText) > 0, 'error code in json');
  finally
    Args.Free;
    Opts.Free;
  end;
end;

initialization
  RegisterTest('cli', TCliParseTests);

end.
