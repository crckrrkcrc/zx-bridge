unit test_jsonout;

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TJsonOutTests = class(TTestCase)
  published
    procedure OkEnvelope_shape;
    procedure OkEnvelope_nilPayload;
    procedure ErrorEnvelope_shape;
    procedure ErrorEnvelope_hints;
    procedure Utf8Escaping_roundtrip;
    procedure Pretty_vs_compact;
    procedure ErrorEnvelope_stringListOverload;
    procedure Version_json_fields;
  end;

implementation

uses
  SysUtils, Classes, fpJSON, jsonparser, jsonout, commands, cli, cmd_system;

procedure TJsonOutTests.OkEnvelope_shape;
var
  Payload, Env, Back: TJSONObject;
  Txt: String;
begin
  Payload := TJSONObject.Create;
  Payload.Add('path', 'C:\out\screen.png');
  Env := OkEnvelope(Payload);
  Txt := Env.AsJSON;
  Env.Free;
  Back := TJSONObject(GetJSON(Txt));
  try
    CheckTrue(Back.Booleans['ok'], 'ok flag');
    CheckEquals('C:\out\screen.png', Back.Strings['path'], 'payload field');
  finally
    Back.Free;
  end;
end;

procedure TJsonOutTests.OkEnvelope_nilPayload;
var
  Env: TJSONObject;
begin
  Env := OkEnvelope(nil);
  try
    CheckTrue(Env.Booleans['ok'], 'ok flag');
    CheckEquals(1, Env.Count, 'only ok field');
  finally
    Env.Free;
  end;
end;

procedure TJsonOutTests.ErrorEnvelope_shape;
var
  Env, Back, Err: TJSONObject;
  Txt: String;
begin
  Env := ErrorEnvelope('WINDOW_NOT_FOUND', 'Could not find UnrealSpeccy window.',
    ['Start UnrealSpeccy or run: zxbridge.exe launch']);
  Txt := Env.AsJSON;
  Env.Free;
  Back := TJSONObject(GetJSON(Txt));
  try
    CheckFalse(Back.Booleans['ok'], 'ok flag false');
    Err := Back.Objects['error'];
    CheckEquals('WINDOW_NOT_FOUND', Err.Strings['code'], 'error code');
    CheckEquals('Could not find UnrealSpeccy window.', Err.Strings['message'],
      'error message');
  finally
    Back.Free;
  end;
end;

procedure TJsonOutTests.ErrorEnvelope_hints;
var
  Env, Back, Err: TJSONObject;
  Arr: TJSONArray;
  Txt: String;
begin
  Env := ErrorEnvelope('X', 'msg', ['h1', 'h2']);
  Txt := Env.AsJSON;
  Env.Free;
  Back := TJSONObject(GetJSON(Txt));
  try
    Err := Back.Objects['error'];
    Arr := Err.Arrays['hints'];
    CheckEquals(2, Arr.Count, 'hints count');
    CheckEquals('h1', Arr.Strings[0]);
    CheckEquals('h2', Arr.Strings[1]);
  finally
    Back.Free;
  end;
end;

procedure TJsonOutTests.Utf8Escaping_roundtrip;
var
  Env, Back, Err: TJSONObject;
  Txt: String;
  Cyrillic, Quoted, Backslashed: String;
begin
  Cyrillic := 'Ошибка: окно не найдено';
  Quoted := 'say "hello"';
  Backslashed := 'C:\temp\new\file.png';
  Env := ErrorEnvelope('E', Cyrillic, [Quoted, Backslashed]);
  Txt := Env.AsJSON;
  Env.Free;
  Back := TJSONObject(GetJSON(Txt));
  try
    Err := Back.Objects['error'];
    CheckEquals(Cyrillic, Err.Strings['message'], 'cyrillic roundtrip');
    CheckEquals(Quoted, Err.Arrays['hints'].Strings[0], 'quotes roundtrip');
    CheckEquals(Backslashed, Err.Arrays['hints'].Strings[1], 'backslash roundtrip');
  finally
    Back.Free;
  end;
end;

procedure TJsonOutTests.Pretty_vs_compact;
var
  Env: TJSONObject;
  Compact, Pretty: String;
begin
  Env := ErrorEnvelope('E', 'm', []);
  Compact := JsonToText(Env, False);
  Pretty := JsonToText(Env, True);
  Env.Free;
  CheckTrue(Pos(#10, Compact) = 0, 'compact is single line');
  CheckTrue(Pos(#10, Pretty) > 0, 'pretty is multiline');
end;

procedure TJsonOutTests.ErrorEnvelope_stringListOverload;
{ The TStringList overload exists so callers can pass EZxError.Hints
  directly; both forms must produce identical envelopes. }
var
  Env, EnvArr, Err: TJSONObject;
  Hints: TStringList;
begin
  Hints := TStringList.Create;
  try
    Hints.Add('h1');
    Hints.Add('h2');
    Env := ErrorEnvelope('X', 'msg', Hints);
    try
      CheckFalse(Env.Booleans['ok'], 'ok flag false');
      Err := Env.Objects['error'];
      CheckEquals('X', Err.Strings['code'], 'error code');
      CheckEquals('msg', Err.Strings['message'], 'error message');
      CheckEquals(2, Err.Arrays['hints'].Count, 'hints count');
      CheckEquals('h1', Err.Arrays['hints'].Strings[0]);
      CheckEquals('h2', Err.Arrays['hints'].Strings[1]);
      EnvArr := ErrorEnvelope('X', 'msg', ['h1', 'h2']);
      try
        CheckEquals(Env.AsJSON, EnvArr.AsJSON, 'both forms produce identical envelopes');
      finally
        EnvArr.Free;
      end;
    finally
      Env.Free;
    end;
  finally
    Hints.Free;
  end;
end;

procedure TJsonOutTests.Version_json_fields;
{ Spec 6.1: name, version, compiler, platform fields. }
var
  G: TGlobalOptions;
  Cmd: String;
  Args, Opts: TStringList;
  Res: TCliResult;
  Back: TJSONObject;
begin
  ParseArgs(['version', '--json'], G, Cmd, Args, Opts);
  try
    Res := ExecuteCommand(Cmd, G, Args, Opts);
    CheckEquals(ZX_EXIT_SUCCESS, Res.ExitCode, 'version exit code');
    Back := TJSONObject(GetJSON(Res.JsonText));
    try
      CheckTrue(Back.Booleans['ok'], 'ok');
      CheckEquals('zxbridge', Back.Strings['name'], 'name');
      CheckEquals('0.1.0', Back.Strings['version'], 'version');
      CheckTrue(Pos('FPC', Back.Strings['compiler']) = 1, 'compiler');
      CheckEquals('win64', Back.Strings['platform'], 'platform');
    finally
      Back.Free;
    end;
  finally
    Args.Free;
    Opts.Free;
  end;
end;

initialization
  RegisterTest('jsonout', TJsonOutTests);

end.
