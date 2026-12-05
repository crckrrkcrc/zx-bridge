unit commands;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Core types for the zxbridge command registry (plan AD-1, AD-3).
  Kept free of parser/CLI code so that future testrunner can use the
  registry without pulling in cli.pas.
}

interface

uses
  Classes, SysUtils, fpJSON, logger, config;

const
  ZX_EXIT_SUCCESS          = 0;
  ZX_EXIT_GENERIC          = 1;
  ZX_EXIT_INVALID_ARGS     = 2;
  ZX_EXIT_CONFIG           = 3;
  ZX_EXIT_WINDOW_NOT_FOUND = 4;
  ZX_EXIT_LAUNCH_FAILED    = 5;
  ZX_EXIT_CAPTURE_FAILED   = 6;
  ZX_EXIT_INPUT_FAILED     = 7;
  ZX_EXIT_TIMEOUT          = 8;
  ZX_EXIT_EXTERNAL_TOOL    = 9;
  ZX_EXIT_TEST_FAILED      = 10;
  ZX_EXIT_SECURITY         = 11;

type
  TGlobalOptions = record
    ConfigPath, Profile, LogFile, LogLevel: String;
    Json, Pretty, Quiet, Verbose, DryRun, TimeoutSpecified: Boolean;
    TimeoutMs: Integer;
  end;

  TCommandContext = record
    Globals: TGlobalOptions;
    CommandName: String;
    Config: TBridgeConfig; // parsed config; nil for commands with RequiresConfig False
    Args: TStringList;     // positional arguments of the command
    Opts: TStrings;        // parsed --name value / --flag options
    Log: TLogger;
  end;

  { Handler returns the payload object (without the ok wrapper).
    Ownership passes to the caller (cli). }
  TCommandHandler = function(var Ctx: TCommandContext): TJSONObject;

  { Single error path for all commands (AD-3):
    a command raises EZxError, the top level renders the error envelope. }
  EZxError = class(Exception)
  public
    Code: String;
    Hints: TStringList;
    ExitCode: Integer;
    Details: TJSONObject;
    constructor Create(const ACode, AMessage: String; AExitCode: Integer); overload;
    constructor Create(const ACode, AMessage: String; AExitCode: Integer;
      const AHints: array of String); overload;
    destructor Destroy; override;
  end;

{ Registry }
procedure RegisterCommand(const Name: String; Handler: TCommandHandler;
  RequiresConfig: Boolean = True);
{ Returns False for an unknown name. RequiresConfig tells the caller
  whether the handler needs a loaded config (plan 2.1, wired up in C2:
  version and list-windows work without one, everything else fails with
  CONFIG_ERROR when the config is missing or broken). }
function GetCommandHandler(const Name: String; out Handler: TCommandHandler;
  out RequiresConfig: Boolean): Boolean;

implementation

type
  TRegItem = class
    Name: String;
    Handler: TCommandHandler;
    RequiresConfig: Boolean;
  end;

var
  Registry: TStringList;

procedure RegisterCommand(const Name: String; Handler: TCommandHandler;
  RequiresConfig: Boolean);
var
  Item: TRegItem;
begin
  if Name = '' then
    raise Exception.Create('RegisterCommand: empty command name');
  if not Assigned(Handler) then
    raise Exception.CreateFmt('RegisterCommand: nil handler for %s', [Name]);
  if Registry.IndexOf(LowerCase(Name)) >= 0 then
    raise Exception.CreateFmt('RegisterCommand: duplicate command %s', [Name]);
  Item := TRegItem.Create;
  Item.Name := LowerCase(Name);
  Item.Handler := Handler;
  Item.RequiresConfig := RequiresConfig;
  Registry.AddObject(Item.Name, Item);
end;

function GetCommandHandler(const Name: String; out Handler: TCommandHandler;
  out RequiresConfig: Boolean): Boolean;
var
  I: Integer;
begin
  I := Registry.IndexOf(LowerCase(Name));
  Result := I >= 0;
  if Result then
  begin
    Handler := TRegItem(Registry.Objects[I]).Handler;
    RequiresConfig := TRegItem(Registry.Objects[I]).RequiresConfig;
  end;
end;

{ EZxError }

constructor EZxError.Create(const ACode, AMessage: String; AExitCode: Integer);
begin
  inherited Create(AMessage);
  Code := ACode;
  ExitCode := AExitCode;
  Hints := TStringList.Create;
end;

constructor EZxError.Create(const ACode, AMessage: String; AExitCode: Integer;
  const AHints: array of String);
var
  I: Integer;
begin
  Create(ACode, AMessage, AExitCode);
  for I := Low(AHints) to High(AHints) do
    Hints.Add(AHints[I]);
end;

destructor EZxError.Destroy;
begin
  Details.Free;
  Hints.Free;
  inherited Destroy;
end;

procedure FreeRegistry;
var
  I: Integer;
begin
  if Registry = nil then
    Exit;
  for I := 0 to Registry.Count - 1 do
    Registry.Objects[I].Free;
  Registry.Free;
  Registry := nil;
end;

initialization
  Registry := TStringList.Create;

finalization
  FreeRegistry;

end.
