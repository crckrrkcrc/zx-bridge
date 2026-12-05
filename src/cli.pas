unit cli;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  CLI core (AD-1, AD-2, AD-3):
  - parses global options (spec 5.3) and command-specific options,
  - dispatches the command through the registry,
  - renders the JSON envelope (compact or --pretty),
  - maps EZxError / unexpected exceptions to error JSON + exit code.
}

interface

uses
  Classes, SysUtils, fpJSON, commands, logger;

type
  { Result of a command run: JSON text ready for stdout plus exit code. }
  TCliResult = record
    JsonText: String;
    ExitCode: Integer;
  end;

{ Parses argv-style tokens (without argv[0]).
  Global options may appear before or after the command name.
  Unknown --options after the command name are collected into Opts. }
procedure ParseArgs(const Raw: array of String;
  out Globals: TGlobalOptions; out CommandName: String;
  out Args: TStringList; out Opts: TStringList);

{ Runs one command: dispatch, envelope rendering, error mapping.
  ALog may be nil; ownership stays with the caller. }
function ExecuteCommand(const CommandName: String;
  const Globals: TGlobalOptions; Args, Opts: TStringList;
  ALog: TLogger = nil): TCliResult;

{ Post-parse part of RunCli: builds the logger, runs the command and maps
  EZxError / unexpected exceptions (e.g. from BuildLogger) to an error
  envelope. Exported to make this path testable without ParamStr.
  Does not take ownership of Args/Opts. }
function RunParsed(const Globals: TGlobalOptions; const CommandName: String;
  Args, Opts: TStringList): TCliResult;

{ Entry point used by zxbridge.lpr. Reads ParamStr, prints JSON to stdout,
  returns the process exit code. }
function RunCli: Integer;

implementation

uses
  Windows, jsonout, winutils, config;

type
  PWideArgVector = ^TWideArgVector;
  TWideArgVector = array[0..65535] of PWideChar;
function CommandLineToArgvW(Line: PWideChar; var Count: Integer): PWideArgVector;
  stdcall; external 'shell32.dll';

const
  DEFAULT_TIMEOUT_MS = 10000;

{ Maps an exception to a TCliResult: EZxError keeps its code, hints and
  exit code; anything else becomes INTERNAL_ERROR + ZX_EXIT_GENERIC.
  Single place for this mapping so ExecuteCommand / RunParsed / RunCli
  do not repeat it. }
function ErrorResultFromException(const E: Exception; Pretty: Boolean): TCliResult;
var
  I: Integer;
  Envelope: TJSONObject;
begin
  if E is EZxError then
  begin
    Envelope := ErrorEnvelope(EZxError(E).Code, E.Message, EZxError(E).Hints);
    if EZxError(E).Details<>nil then
      for I := 0 to EZxError(E).Details.Count-1 do
        Envelope.Add(EZxError(E).Details.Names[I],EZxError(E).Details.Items[I].Clone);
    Result.ExitCode := EZxError(E).ExitCode;
  end
  else
  begin
    Envelope := ErrorEnvelope('INTERNAL_ERROR',
      E.ClassName + ': ' + E.Message, []);
    Result.ExitCode := ZX_EXIT_GENERIC;
  end;
  try
    Result.JsonText := JsonToText(Envelope, Pretty);
  finally
    Envelope.Free;
  end;
end;

procedure InitGlobals(out G: TGlobalOptions);
begin
  G.ConfigPath := '';
  G.Profile := '';
  G.LogFile := '';
  G.LogLevel := '';
  G.Json := False;
  G.Pretty := False;
  G.Quiet := False;
  G.Verbose := False;
  G.DryRun := False;
  G.TimeoutMs := DEFAULT_TIMEOUT_MS;
  G.TimeoutSpecified := False;
end;

function IsGlobalFlag(const N: String): Boolean;
const
  FLAGS: array[0..4] of String = ('json', 'pretty', 'quiet', 'verbose', 'dry-run');
var
  I: Integer;
begin
  Result := False;
  for I := Low(FLAGS) to High(FLAGS) do
    if N = FLAGS[I] then
      Exit(True);
end;

function IsGlobalValueOpt(const N: String): Boolean;
begin
  Result := (N = 'config') or (N = 'profile') or (N = 'log-level') or
    (N = 'log-file') or (N = 'timeout-ms');
end;

function IsCommandFlag(const N: String): Boolean;
begin
  Result := (N='all') or (N='all-matching') or (N='reuse') or (N='wait-window') or
    (N='focus') or (N='no-focus') or (N='wait-focus') or (N='scan') or
    (N='stop-on-error') or (N='continue-on-error') or (N='generate-token');
end;

procedure ApplyGlobal(var G: TGlobalOptions; const N, V: String);
var
  T: Integer;
begin
  if N = 'json' then G.Json := True
  else if N = 'pretty' then G.Pretty := True
  else if N = 'quiet' then G.Quiet := True
  else if N = 'verbose' then G.Verbose := True
  else if N = 'dry-run' then G.DryRun := True
  else if N = 'config' then G.ConfigPath := V
  else if N = 'profile' then G.Profile := V
  else if N = 'log-level' then G.LogLevel := V
  else if N = 'log-file' then G.LogFile := V
  else if N = 'timeout-ms' then
  begin
    if not TryStrToInt(V, T) or (T <= 0) then
      raise EZxError.Create('INVALID_ARGUMENTS',
        '--timeout-ms expects a positive integer, got: ' + V,
        ZX_EXIT_INVALID_ARGS,
        ['Example: --timeout-ms 10000']);
    G.TimeoutMs := T;
    G.TimeoutSpecified := True;
  end
  else
    raise EZxError.Create('INVALID_ARGUMENTS',
      'Unknown global option: --' + N, ZX_EXIT_INVALID_ARGS);
end;

procedure ParseArgs(const Raw: array of String;
  out Globals: TGlobalOptions; out CommandName: String;
  out Args: TStringList; out Opts: TStringList);
var
  I: Integer;
  Tok, Name, Value, InlineVal: String;
  EqPos: Integer;
begin
  InitGlobals(Globals);
  CommandName := '';
  Args := TStringList.Create;
  Opts := TStringList.Create;

  I := 0;
  while I <= High(Raw) do
  begin
    Tok := Raw[I];
    if (Length(Tok) > 2) and (Tok[1] = '-') and (Tok[2] = '-') then
    begin
      Name := Copy(Tok, 3, MaxInt);
      InlineVal := '';
      EqPos := Pos('=', Name);
      if EqPos > 0 then
      begin
        InlineVal := Copy(Name, EqPos + 1, MaxInt);
        Name := Copy(Name, 1, EqPos - 1);
      end;

      if IsGlobalFlag(Name) then
      begin
        { A flag does not accept a value: --json=false must not silently
          act as --json. The presence of '=' alone (even with an empty
          value, --json=) counts as passing a value. }
        if EqPos > 0 then
          raise EZxError.Create('INVALID_ARGUMENTS',
            'Option --' + Name + ' does not take a value, got: ''' + InlineVal + '''',
            ZX_EXIT_INVALID_ARGS,
            ['Use --' + Name + ' on its own.']);
        ApplyGlobal(Globals, Name, '');
      end
      else if IsGlobalValueOpt(Name) then
      begin
        Value := InlineVal;
        if Value = '' then
        begin
          if (EqPos>0) or (I + 1 > High(Raw)) or (Copy(Raw[I+1],1,2)='--') then
            raise EZxError.Create('INVALID_ARGUMENTS',
              'Missing value for option --' + Name, ZX_EXIT_INVALID_ARGS,
              ['Example: --' + Name + ' <value>']);
          Inc(I);
          Value := Raw[I];
        end;
        ApplyGlobal(Globals, Name, Value);
      end
      else if CommandName = '' then
        { Option before the command name that is not a known global one. }
        raise EZxError.Create('INVALID_ARGUMENTS',
          'Unknown option: --' + Name, ZX_EXIT_INVALID_ARGS,
          ['Known global options: --config, --profile, --json, --pretty, ' +
           '--quiet, --verbose, --log-level, --log-file, --timeout-ms, --dry-run'])
      else
      begin
        { Command-specific option. }
        if IsCommandFlag(Name) and (EqPos<>0) then
          raise EZxError.Create('INVALID_ARGUMENTS','Flag --'+Name+' takes no value.',ZX_EXIT_INVALID_ARGS);
        Value := InlineVal;
        if (EqPos = 0) and not IsCommandFlag(Name) and (I + 1 <= High(Raw)) and
           (Copy(Raw[I + 1],1,2) <> '--') then
        begin
          Inc(I);
          Value := Raw[I];
        end;
        if (Value = '') and (EqPos=0) and IsCommandFlag(Name) then
          Opts.Add(Name + '=1')
        else if (Value='') and (EqPos=0) then
          raise EZxError.Create('INVALID_ARGUMENTS','Missing value for --'+Name,ZX_EXIT_INVALID_ARGS)
        else
          Opts.Add(Name + '=' + Value);
      end;
    end
    else
    begin
      { Positional token: first one is the command name, rest are args. }
      if CommandName = '' then
        CommandName := LowerCase(Tok)
      else
        Args.Add(Tok);
    end;
    Inc(I);
  end;
end;

function ExecuteCommand(const CommandName: String;
  const Globals: TGlobalOptions; Args, Opts: TStringList;
  ALog: TLogger): TCliResult;
var
  Handler: TCommandHandler;
  NeedsConfig: Boolean;
  Ctx: TCommandContext;
  Payload, Envelope: TJSONObject;
begin
  Envelope := nil;
  Result.ExitCode := ZX_EXIT_SUCCESS;
  try
    if not GetCommandHandler(CommandName, Handler, NeedsConfig) then
      raise EZxError.Create('INVALID_ARGUMENTS',
        'Unknown command: ' + CommandName, ZX_EXIT_INVALID_ARGS,
        ['Run zxbridge.exe version to check the tool works.']);

    Ctx.Globals := Globals;
    Ctx.CommandName := CommandName;
    Ctx.Config := nil;
    Ctx.Args := Args;
    Ctx.Opts := Opts;
    Ctx.Log := ALog;

    { RequiresConfig from the registry (plan 2.1): version and
      list-windows run without a config; every other command fails with
      CONFIG_ERROR (exit 3) when the config is missing or broken. }
    if NeedsConfig then
      Ctx.Config := LoadBridgeConfig(Globals.ConfigPath, Globals.Profile);
    try
      Payload := Handler(Ctx);
      Envelope := OkEnvelope(Payload);
    finally
      Ctx.Config.Free;
    end;
  except
    on E: Exception do
    begin
      Result := ErrorResultFromException(E, Globals.Pretty);
      Exit;
    end;
  end;
  try
    Result.JsonText := JsonToText(Envelope, Globals.Pretty);
  finally
    Envelope.Free;
  end;
end;

{ Maps --quiet/--verbose/--log-level to a logger instance. }
function BuildLogger(const G: TGlobalOptions): TLogger;
var
  L: TLogLevel;
  P: TLogLevel;
begin
  L := llInfo;
  if G.Quiet then L := llError;
  if G.Verbose then L := llDebug;
  if G.LogLevel <> '' then
  begin
    if not ParseLogLevel(G.LogLevel, P) then
      raise EZxError.Create('INVALID_ARGUMENTS',
        'Unknown log level: ' + G.LogLevel, ZX_EXIT_INVALID_ARGS,
        ['Allowed values: error, warn, info, debug']);
    L := P;
  end;
  if G.LogFile <> '' then
    ValidateOutputPath(G.LogFile);
  Result := TLogger.Create(L, G.LogFile);
end;

function RunParsed(const Globals: TGlobalOptions; const CommandName: String;
  Args, Opts: TStringList): TCliResult;
var
  Log: TLogger;
begin
  Log := nil;
  try
    try
      Log := BuildLogger(Globals);
      Result := ExecuteCommand(CommandName, Globals, Args, Opts, Log);
    finally
      Log.Free;
    end;
  except
    on E: Exception do
      Result := ErrorResultFromException(E, Globals.Pretty);
  end;
end;

function RunCli: Integer;
var
  Raw: array of String;
  I: Integer;
  Globals: TGlobalOptions;
  CommandName: String;
  Args, Opts: TStringList;
  Res: TCliResult;
  Envelope: TJSONObject;
  WideArgs: PWideArgVector;
  Count: Integer;
begin
  Result := ZX_EXIT_INVALID_ARGS;
  Args := nil;
  Opts := nil;
  WideArgs := CommandLineToArgvW(GetCommandLineW,Count);
  if WideArgs=nil then RaiseLastOSError;
  try
    SetLength(Raw,Count-1);
    for I := 1 to Count-1 do Raw[I-1] := WideToUtf8(WideArgs^[I]);
  finally LocalFree(THandle(WideArgs)); end;
  try
    try
      ParseArgs(Raw, Globals, CommandName, Args, Opts);
      if CommandName = '' then
      begin
        Envelope := ErrorEnvelope('INVALID_ARGUMENTS',
          'No command specified.',
          ['Usage: zxbridge.exe <command> [options].',
           'Example: zxbridge.exe version --json']);
        Result := ZX_EXIT_INVALID_ARGS;
        WriteLn(JsonToText(Envelope, False));
        Envelope.Free;
        Exit;
      end;
      Res := RunParsed(Globals, CommandName, Args, Opts);
      if (CommandName<>'serve') or (Res.ExitCode<>ZX_EXIT_SUCCESS) then WriteLn(Res.JsonText);
      Result := Res.ExitCode;
    finally
      Args.Free;
      Opts.Free;
    end;
  except
    on E: Exception do
    begin
      { Last resort error path (incl. parse errors): still JSON to stdout.
        Parse errors keep their code, hints and exit code. }
      Res := ErrorResultFromException(E, False);
      WriteLn(Res.JsonText);
      Result := Res.ExitCode;
    end;
  end;
end;

end.
