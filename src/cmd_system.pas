unit cmd_system;

{$mode objfpc}{$H+}
{$codepage utf8}


interface

procedure RegisterSystemCommands;

implementation

uses
  SysUtils, fpJSON, commands;

function CmdVersion(var Ctx: TCommandContext): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('name', 'zxbridge');
  Result.Add('version', '0.1.0');
  Result.Add('compiler', 'FPC ' + {$I %FPCVERSION%});
  { Spec 6.1 expects e.g. "win64". }
  Result.Add('platform', LowerCase({$I %FPCTARGETOS%}));
end;

procedure RegisterSystemCommands;
begin
  RegisterCommand('version', @CmdVersion, False);
end;

initialization
  RegisterSystemCommands;

end.
