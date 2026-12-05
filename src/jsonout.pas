unit jsonout;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  JSON output helpers (AD-2): stdout always carries JSON.
  Ok envelope: field "ok" true plus payload fields in original order.
  Error envelope: "ok" false plus "error" object with code, message,
  hints array (spec 5.2).
}

interface

uses
  Classes, SysUtils, fpJSON;

{ Takes ownership of Payload (may be nil; its fields are moved into the
  envelope keeping their order, then Payload itself is freed). }
function OkEnvelope(Payload: TJSONObject): TJSONObject;
function ErrorEnvelope(const Code, Message: String;
  const Hints: array of String): TJSONObject; overload;
{ Overload for EZxError.Hints (TStringList, may be nil). }
function ErrorEnvelope(const Code, Message: String;
  Hints: TStringList): TJSONObject; overload;
{ Compact single line by default; pretty variant is indented. }
function JsonToText(const J: TJSONData; Pretty: Boolean): String;

implementation

function OkEnvelope(Payload: TJSONObject): TJSONObject;
var
  N: String;
begin
  Result := TJSONObject.Create;
  Result.Add('ok', True);
  if Payload = nil then
    Exit;
  try
    { Move payload fields over; ok stays first, payload order preserved. }
    while Payload.Count > 0 do
    begin
      N := Payload.Names[0];
      Result.Add(N, Payload.Extract(N));
    end;
  finally
    Payload.Free;
  end;
end;

function ErrorEnvelope(const Code, Message: String;
  Hints: TStringList): TJSONObject;
var
  Err: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('ok', False);
  Err := TJSONObject.Create;
  Err.Add('code', Code);
  Err.Add('message', Message);
  Arr := TJSONArray.Create;
  if Hints <> nil then
    for I := 0 to Hints.Count - 1 do
      Arr.Add(Hints[I]);
  Err.Add('hints', Arr);
  Result.Add('error', Err);
end;

function ErrorEnvelope(const Code, Message: String;
  const Hints: array of String): TJSONObject;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    for I := Low(Hints) to High(Hints) do
      L.Add(Hints[I]);
    Result := ErrorEnvelope(Code, Message, L);
  finally
    L.Free;
  end;
end;

function JsonToText(const J: TJSONData; Pretty: Boolean): String;
begin
  if Pretty then
    Result := J.FormatJSON
  else
    Result := J.AsJSON;
end;

end.
