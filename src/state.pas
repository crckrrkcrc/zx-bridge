unit state;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Bridge state file (plan 2.4, AD-8): records the emulator process started
  by launch so kill can terminate exactly that process and nothing else.

  JSON shape (one object): keys pid (number), exe, file (optional), hwnd
  (optional, number), startedAt (ISO-8601 UTC). Full contract - plan 2.4.

  - Save is atomic (temp + rename via winutils.AtomicWriteFile, spec 8.5).
  - A broken or shape-invalid file is not silently ignored: LoadState
    raises EZxError STATE_INVALID (exit 1, plan 2.3) with a hint to delete
    the file manually.
}

interface

uses
  SysUtils, fpJSON;

type
  TBridgeState = record
    Pid: DWORD;         { > 0, same type as processmgr PIDs }
    Exe: String;        { UTF-8 absolute path of the started executable }
    FileName: String;   { file passed to the emulator at launch, or '' }
    Hwnd: Int64;        { emulator window handle, 0 when unknown }
    DesktopName: String;
    StartedAt: String;  { ISO-8601 UTC }
  end;

{ True when the state file exists. }
function StateFileExists(const Path: String): Boolean;

{ Loads the state file. Returns False when the file does not exist.
  Raises EZxError STATE_INVALID when the file exists but is broken
  (unparseable JSON, wrong shape, missing/invalid required fields).
  Path is also used for the error message and hints. }
function LoadState(const Path: String; out St: TBridgeState): Boolean;

{ Writes the state file atomically; creates the directory if needed. }
procedure SaveState(const Path: String; const St: TBridgeState);

{ Removes the state file if present (after a successful kill). }
procedure DeleteState(const Path: String);

implementation

uses
  Classes, jsonparser, commands, winutils;

function StateFileExists(const Path: String): Boolean;
begin
  Result := (Path <> '') and FileExists(Path);
end;

procedure StateInvalid(const Path, Reason: String);
begin
  raise EZxError.Create('STATE_INVALID',
    'State file ' + Path + ' is invalid: ' + Reason, ZX_EXIT_GENERIC,
    ['Delete the stale state file manually: ' + Path,
     'Then use launch again, or kill --all-matching.']);
end;

function LoadState(const Path: String; out St: TBridgeState): Boolean;
var
  Text: String;
  SL: TStringList;
  D: TJSONData;
  Obj: TJSONObject;
  PidData: TJSONData;
begin
  Result := False;
  if not StateFileExists(Path) then
    Exit;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(Path, TEncoding.UTF8);
    Text := SL.Text;
  finally
    SL.Free;
  end;
  D := nil;
  try
    D := GetJSON(Text);
  except
    on E: Exception do
      StateInvalid(Path, 'not valid JSON (' + E.Message + ')');
  end;
  try
    if (D = nil) or (D.JSONType <> jtObject) then
      StateInvalid(Path, 'root must be a JSON object');
    Obj := TJSONObject(D);
    PidData := Obj.Find('pid');
    if (PidData = nil) or (PidData.JSONType <> jtNumber) or
       (TJSONNumber(PidData).NumberType=ntFloat) or
       (PidData.AsInt64 <= 0) or (PidData.AsInt64 > High(DWORD)) then
      StateInvalid(Path, 'missing or invalid "pid" (positive DWORD number expected)');
    St.Exe := Trim(Obj.Get('exe', ''));
    if St.Exe = '' then
      StateInvalid(Path, 'missing or empty "exe"');
    St.Pid := DWORD(PidData.AsInt64);
    St.FileName := Obj.Get('file', '');
    St.Hwnd := Obj.Get('hwnd', Int64(0));
    St.DesktopName := Obj.Get('desktop', '');
    St.StartedAt := Obj.Get('startedAt', '');
    Result := True;
  finally
    D.Free;
  end;
end;

function StateToJsonObject(const St: TBridgeState): TJSONObject;
var
  Obj: TJSONObject;
begin
  Obj := TJSONObject.Create;
  try
    Obj.Add('pid', Int64(St.Pid));
    Obj.Add('exe', St.Exe);
    if St.FileName <> '' then
      Obj.Add('file', St.FileName);
    if St.Hwnd <> 0 then
      Obj.Add('hwnd', St.Hwnd);
    if St.DesktopName<>'' then Obj.Add('desktop',St.DesktopName);
    Obj.Add('startedAt', St.StartedAt);
  except
    Obj.Free;
    raise;
  end;
  Result := Obj;
end;

procedure SaveState(const Path: String; const St: TBridgeState);
var
  Obj: TJSONObject;
begin
  Obj := StateToJsonObject(St);
  try
    AtomicWriteFile(Path, Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

procedure DeleteState(const Path: String);
begin
  if StateFileExists(Path) then
    SysUtils.DeleteFile(Path);
end;

end.
