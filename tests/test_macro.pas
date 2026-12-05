unit test_macro;

{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, cli;

type
  TMacroTests = class(TTestCase)
  private
    function Preview(const Steps: String): TCliResult;
  published
    procedure PublicActionsAreParsedInOrder;
    procedure InvalidChordFailsAtThePressStep;
    procedure UnmatchedKeyUpFails;
    procedure RejectsNonStringText;
  end;

implementation
uses SysUtils, Classes, fpjson, jsonparser, commands, scenarios, winutils;

function TMacroTests.Preview(const Steps: String): TCliResult;
var
  Id: TGuid;
  Path, CommandName: String;
  Globals: TGlobalOptions;
  Args, Opts: TStringList;
begin
  CreateGUID(Id);
  Path := '.tmp\test-macro\' + GUIDToString(Id) + '.json';
  AtomicWriteFile(Path, '{"steps":[' + Steps + ']}');
  try
    ParseArgs(['macro', '--config', 'config/zxbridge.example.json', '--file', Path, '--dry-run'],
      Globals, CommandName, Args, Opts);
    try Result := ExecuteCommand(CommandName, Globals, Args, Opts);
    finally Args.Free; Opts.Free; end;
  finally DeleteFile(Path); end;
end;

procedure TMacroTests.PublicActionsAreParsedInOrder;
var R: TCliResult; J: TJSONData; Steps: TJSONArray;
begin
  R := Preview('{"action":"down","key":"ZX_CAPS"},{"action":"press","key":"1"},' +
    '{"action":"delay","ms":30},{"action":"up","key":"Shift"},{"action":"type","text":"ok"}');
  CheckEquals(0, R.ExitCode, R.JsonText);
  J := GetJSON(R.JsonText);
  try
    Steps := TJSONObject(J).Arrays['steps'];
    CheckEquals(5, Steps.Count);
    CheckEquals('keys', Steps.Objects[1].Strings['cmd']);
    CheckEquals(30, Steps.Objects[2].Objects['result'].Integers['ms']);
    CheckEquals(2, Steps.Objects[4].Objects['result'].Integers['count']);
  finally J.Free; end;
end;

procedure TMacroTests.InvalidChordFailsAtThePressStep;
var R: TCliResult; J: TJSONData;
begin
  R := Preview('{"action":"delay","ms":0},{"action":"press","key":"Ctrl+unknown"}');
  CheckEquals(ZX_EXIT_TEST_FAILED, R.ExitCode);
  J := GetJSON(R.JsonText);
  try
    CheckEquals(2, TJSONObject(J).Integers['failedStep']);
    CheckEquals('INVALID_ARGUMENTS', J.GetPath('error.code').AsString);
  finally J.Free; end;
end;

procedure TMacroTests.UnmatchedKeyUpFails;
var R: TCliResult;
begin
  R := Preview('{"action":"up","key":"Enter"}');
  CheckEquals(ZX_EXIT_TEST_FAILED, R.ExitCode);
  CheckTrue(Pos('Key not held',R.JsonText)>0);
end;

procedure TMacroTests.RejectsNonStringText;
var R: TCliResult;
begin
  R := Preview('{"action":"type","text":42}');
  CheckEquals(ZX_EXIT_TEST_FAILED, R.ExitCode);
  CheckTrue(Pos('Expected string for text', R.JsonText)>0);
end;

initialization
  RegisterTest(TMacroTests);
end.
