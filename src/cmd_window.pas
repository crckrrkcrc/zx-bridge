unit cmd_window;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Window commands (plan C3): list-windows.
  focus and wait-window join this unit in C5.
}

interface

procedure RegisterWindowCommands;

implementation

uses
  SysUtils, Classes, fpJSON, commands, windowmgr;

{ list-windows is a read-only diagnostic and works without a config
  (plan 2.1, RequiresConfig False). }
function CmdListWindows(var Ctx: TCommandContext): TJSONObject;
const
  KNOWN_OPTS: array[0..1] of String = ('all', 'title');
var
  I: Integer;
  All: Boolean;
  Sel: TWindowSelector;
  Wins: TWindowArray;
  Arr: TJSONArray;
  Name: String;
begin
  { td-002 mitigation (cheap variant): this command validates its Opts
    and rejects unknown options instead of silently accepting a mangled
    call. list-windows takes no positional arguments either. }
  if Ctx.Args <> nil then
    for I := 0 to Ctx.Args.Count - 1 do
      raise EZxError.Create('INVALID_ARGUMENTS',
        'list-windows takes no positional arguments, got: ''' + Ctx.Args[I] + '''',
        ZX_EXIT_INVALID_ARGS,
        ['Options: --all, --title <substring>.']);
  if Ctx.Opts <> nil then
    for I := 0 to Ctx.Opts.Count - 1 do
    begin
      Name := Ctx.Opts.Names[I];
      if (Name <> KNOWN_OPTS[0]) and (Name <> KNOWN_OPTS[1]) then
        raise EZxError.Create('INVALID_ARGUMENTS',
          'Unknown option for list-windows: --' + Name, ZX_EXIT_INVALID_ARGS,
          ['Known options: --all, --title <substring>.']);
    end;

  All := (Ctx.Opts <> nil) and (Ctx.Opts.IndexOfName('all') >= 0);
  Sel := ParseWindowSelector(Ctx.Opts, '');

  Wins := CollectWindows(All);
  Result := TJSONObject.Create;
  try
    { Transfer ownership of Arr to Result first: if an exception fires
      while filling, Result.Free in the except branch frees Arr too. }
    Arr := TJSONArray.Create;
    Result.Add('windows', Arr);
    for I := 0 to High(Wins) do
      if SelectorTitleMatches(Wins[I], Sel) then
        Arr.Add(WindowInfoToJson(Wins[I]));
  except
    Result.Free;
    raise;
  end;
end;

procedure RegisterWindowCommands;
begin
  RegisterCommand('list-windows', @CmdListWindows, False);
end;

initialization
  RegisterWindowCommands;

end.
