unit test_state;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Tests for the bridge state file (state.pas, plan 2.4/AD-8):
  roundtrip, broken-file handling (STATE_INVALID) and deletion.
}

interface

uses
  fpcunit, testregistry;

type
  TStateTests = class(TTestCase)
  private
    FPath: String;
    procedure WriteRaw(const Content: String);
    procedure ExpectStateInvalid(const Content: String);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure Roundtrip_allFieldsPreserved;
    procedure Roundtrip_optionalFieldsOmitted;
    procedure MissingFile_loadReturnsFalse;
    procedure BrokenJson_stateInvalid;
    procedure MissingPid_stateInvalid;
    procedure EmptyExe_stateInvalid;
    procedure NegativePid_stateInvalid;
    procedure OverlargePid_stateInvalid;
    procedure DeleteState_removesFile;
    procedure DeleteState_missingFile_noError;
  end;

implementation

uses
  SysUtils, Classes, commands, state;

procedure TStateTests.SetUp;
begin
  ForceDirectories('.tmp\test-state');
  FPath := '.tmp\test-state\state-' + IntToStr(Random(1000000)) + '.json';
end;

procedure TStateTests.TearDown;
begin
  if FileExists(FPath) then
    SysUtils.DeleteFile(FPath);
end;

procedure TStateTests.WriteRaw(const Content: String);
begin
  with TStringList.Create do
    try
      Text := Content;
      SaveToFile(FPath);
    finally
      Free;
    end;
end;

procedure TStateTests.ExpectStateInvalid(const Content: String);
var
  St: TBridgeState;
  Raised: Boolean;
begin
  WriteRaw(Content);
  Raised := False;
  try
    LoadState(FPath, St);
  except
    on E: EZxError do
    begin
      Raised := True;
      AssertEquals('STATE_INVALID', E.Code);
      AssertEquals(ZX_EXIT_GENERIC, E.ExitCode);
      AssertTrue('hint must point at manual deletion',
        (E.Hints.Count > 0) and (Pos(FPath, E.Hints[0]) > 0));
    end;
  end;
  AssertTrue('expected EZxError STATE_INVALID', Raised);
end;

procedure TStateTests.Roundtrip_allFieldsPreserved;
var
  St, Back: TBridgeState;
begin
  St.Pid := 1234;
  St.Exe := 'C:\Emulators\UnrealSpeccy\emul.exe';
  St.FileName := 'D:\Projects\app.sna';
  St.Hwnd := 5678;
  St.StartedAt := '2026-08-05T12:00:00Z';
  SaveState(FPath, St);
  AssertTrue('state file written', LoadState(FPath, Back));
  AssertEquals(1234, Back.Pid);
  AssertEquals(St.Exe, Back.Exe);
  AssertEquals(St.FileName, Back.FileName);
  AssertEquals(Int64(5678), Back.Hwnd);
  AssertEquals(St.StartedAt, Back.StartedAt);
end;

procedure TStateTests.Roundtrip_optionalFieldsOmitted;
var
  St, Back: TBridgeState;
begin
  St.Pid := 42;
  St.Exe := 'C:\emu\emul.exe';
  St.FileName := '';   { omitted }
  St.Hwnd := 0;        { omitted }
  St.StartedAt := '2026-08-07T10:00:00Z';
  SaveState(FPath, St);
  AssertTrue(LoadState(FPath, Back));
  AssertEquals(42, Back.Pid);
  AssertEquals('', Back.FileName);
  AssertEquals(Int64(0), Back.Hwnd);
end;

procedure TStateTests.MissingFile_loadReturnsFalse;
var
  St: TBridgeState;
begin
  AssertFalse('no state file -> False', LoadState(FPath, St));
end;

procedure TStateTests.BrokenJson_stateInvalid;
begin
  ExpectStateInvalid('{not json at all');
end;

procedure TStateTests.MissingPid_stateInvalid;
begin
  ExpectStateInvalid('{"exe": "C:\\emu\\emul.exe"}');
end;

procedure TStateTests.EmptyExe_stateInvalid;
begin
  ExpectStateInvalid('{"pid": 1234, "exe": "  "}');
end;

procedure TStateTests.NegativePid_stateInvalid;
begin
  ExpectStateInvalid('{"pid": -5, "exe": "C:\\emu\\emul.exe"}');
end;

procedure TStateTests.OverlargePid_stateInvalid;
begin
  { does not fit into DWORD - must be rejected before assignment }
  ExpectStateInvalid('{"pid": 4294967296, "exe": "C:\\emu\\emul.exe"}');
end;

procedure TStateTests.DeleteState_removesFile;
var
  St: TBridgeState;
begin
  St.Pid := 7;
  St.Exe := 'C:\emu\emul.exe';
  St.FileName := '';
  St.Hwnd := 0;
  St.StartedAt := '';
  SaveState(FPath, St);
  AssertTrue(StateFileExists(FPath));
  DeleteState(FPath);
  AssertFalse(StateFileExists(FPath));
end;

procedure TStateTests.DeleteState_missingFile_noError;
begin
  DeleteState(FPath);  { must not raise }
  AssertTrue(True);
end;

initialization
  Randomize;
  RegisterTest('state', TStateTests);

end.
