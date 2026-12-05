unit test_windowmgr;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Tests for windowmgr: title matching, selector parsing and JSON shape.
  WinAPI enumeration (EnumWindows) is not exercised here - plan C3 marks
  it as a manual QA check.
}

interface

uses
  fpcunit, testregistry;

type
  TWindowMgrTests = class(TTestCase)
  private
    procedure ExpectInvalidArgs(const Key, Value: String);
  published
    procedure TitleMatches_caseInsensitiveSubstring;
    procedure TitleMatches_emptySubstring_matchesAll;
    procedure TitleMatches_cyrillic_caseInsensitive;
    procedure TitleMatches_noMatch;
    procedure SelectorTitleMatches_appliesTitleFilter;
    procedure ParseSelector_noOpts_usesDefaultTitle;
    procedure ParseSelector_titleOverridesDefault;
    procedure ParseSelector_hwndPriorityAllThreeParsed;
    procedure ParseSelector_badHwnd_invalidArguments;
    procedure ParseSelector_badPid_invalidArguments;
    procedure WindowInfoToJson_specShape;
    procedure WindowInfoToJson_emptyExePresentAsEmptyString;
  end;

implementation

uses
  SysUtils, Classes, fpJSON, commands, windowmgr;

procedure TWindowMgrTests.ExpectInvalidArgs(const Key, Value: String);
var
  Opts: TStringList;
  Raised: Boolean;
begin
  Opts := TStringList.Create;
  try
    Opts.Add(Key + '=' + Value);
    Raised := False;
    try
      ParseWindowSelector(Opts, '');
    except
      on E: EZxError do
      begin
        Raised := True;
        AssertEquals('INVALID_ARGUMENTS', E.Code);
        AssertEquals(ZX_EXIT_INVALID_ARGS, E.ExitCode);
      end;
    end;
    AssertTrue('expected EZxError INVALID_ARGUMENTS', Raised);
  finally
    Opts.Free;
  end;
end;

procedure TWindowMgrTests.TitleMatches_caseInsensitiveSubstring;
begin
  AssertTrue(TitleMatches('UnrealSpeccy - app.sna', 'unrealspeccy'));
  AssertTrue(TitleMatches('UnrealSpeccy - app.sna', 'APP.SNA'));
  AssertTrue(TitleMatches('UnrealSpeccy - app.sna', 'Speccy - app'));
end;

procedure TWindowMgrTests.TitleMatches_emptySubstring_matchesAll;
begin
  AssertTrue(TitleMatches('anything', ''));
  AssertTrue(TitleMatches('', ''));
end;

procedure TWindowMgrTests.TitleMatches_cyrillic_caseInsensitive;
begin
  AssertTrue(TitleMatches('Окно эмулятора - загрузка', 'ЭМУЛЯТОРА'));
end;

procedure TWindowMgrTests.TitleMatches_noMatch;
begin
  AssertFalse(TitleMatches('UnrealSpeccy', 'Calculator'));
  AssertFalse(TitleMatches('', 'x'));
end;

procedure TWindowMgrTests.SelectorTitleMatches_appliesTitleFilter;
var
  Info: TWindowInfo;
  Sel: TWindowSelector;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.Title := 'UnrealSpeccy - app.sna';
  Sel.Hwnd := 0;
  Sel.Pid := 0;
  Sel.Title := 'speccy';
  AssertTrue(SelectorTitleMatches(Info, Sel));
  Sel.Title := 'notepad';
  AssertFalse(SelectorTitleMatches(Info, Sel));
end;

procedure TWindowMgrTests.ParseSelector_noOpts_usesDefaultTitle;
var
  Sel: TWindowSelector;
begin
  Sel := ParseWindowSelector(nil, 'UnrealSpeccy');
  AssertEquals(Int64(0), Sel.Hwnd);
  AssertEquals(Int64(0), Sel.Pid);
  AssertEquals('UnrealSpeccy', Sel.Title);
end;

procedure TWindowMgrTests.ParseSelector_titleOverridesDefault;
var
  Opts: TStringList;
  Sel: TWindowSelector;
begin
  Opts := TStringList.Create;
  try
    Opts.Add('title=Calc');
    Sel := ParseWindowSelector(Opts, 'UnrealSpeccy');
    AssertEquals('Calc', Sel.Title);
  finally
    Opts.Free;
  end;
end;

procedure TWindowMgrTests.ParseSelector_hwndPriorityAllThreeParsed;
var
  Opts: TStringList;
  Sel: TWindowSelector;
begin
  { Selector resolution order hwnd > pid > title: when all three are
    present they must all round-trip intact so the resolver can pick. }
  Opts := TStringList.Create;
  try
    Opts.Add('hwnd=123456');
    Opts.Add('pid=7890');
    Opts.Add('title=Speccy');
    Sel := ParseWindowSelector(Opts, '');
    AssertEquals(Int64(123456), Sel.Hwnd);
    AssertEquals(Int64(7890), Sel.Pid);
    AssertEquals('Speccy', Sel.Title);
  finally
    Opts.Free;
  end;
end;

procedure TWindowMgrTests.ParseSelector_badHwnd_invalidArguments;
begin
  ExpectInvalidArgs('hwnd', 'abc');
  ExpectInvalidArgs('hwnd', '-5');
end;

procedure TWindowMgrTests.ParseSelector_badPid_invalidArguments;
begin
  ExpectInvalidArgs('pid', 'abc');
  ExpectInvalidArgs('pid', '0');
end;

procedure TWindowMgrTests.WindowInfoToJson_specShape;
var
  W: TWindowInfo;
  J: TJSONObject;
begin
  FillChar(W, SizeOf(W), 0);
  W.Hwnd := 123456;
  W.Title := 'UnrealSpeccy - app.sna';
  W.ClassName := 'SomeWindowClass';
  W.Pid := 7890;
  W.ExePath := 'C:\Emulators\UnrealSpeccy\UnrealSpeccy.exe';
  W.Visible := True;
  J := WindowInfoToJson(W);
  try
    AssertEquals(Int64(123456), J.Get('hwnd', Int64(0)));
    AssertEquals('UnrealSpeccy - app.sna', J.Get('title', ''));
    AssertEquals('SomeWindowClass', J.Get('className', ''));
    AssertEquals(Int64(7890), J.Get('pid', Int64(0)));
    AssertEquals('C:\Emulators\UnrealSpeccy\UnrealSpeccy.exe', J.Get('exe', ''));
    AssertTrue(J.Get('visible', False));
  finally
    J.Free;
  end;
end;

procedure TWindowMgrTests.WindowInfoToJson_emptyExePresentAsEmptyString;
var
  W: TWindowInfo;
  J: TJSONObject;
begin
  { ACCESS_DENIED case: exe degrades to an empty string, but the key
    must still be present (spec 6.3 shape is fixed). }
  FillChar(W, SizeOf(W), 0);
  W.Hwnd := 1;
  J := WindowInfoToJson(W);
  try
    AssertNotNull('exe key present', J.Find('exe'));
    AssertEquals('', J.Get('exe', 'x'));
  finally
    J.Free;
  end;
end;

initialization
  RegisterTest(TWindowMgrTests);

end.
