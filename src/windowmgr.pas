unit windowmgr;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Top-level window management (plan C3):
  - EnumWindows enumeration into TWindowInfo records,
  - exe path lookup via OpenProcess + QueryFullProcessImageNameW
    (degrades to an empty string on ACCESS_DENIED),
  - case-insensitive substring matching on titles,
  - the shared window selector (--hwnd > --pid > --title) used by
    list-windows now and by focus/wait-window in C5.
}

interface

uses
  Windows, Classes, SysUtils, fpJSON;

type
  TWindowInfo = record
    Hwnd: Windows.HWND;
    Title: String;      // UTF-8
    ClassName: String;  // UTF-8
    Pid: DWORD;
    ExePath: String;    // UTF-8; empty when the process denies access
    Visible: Boolean;
  end;

  TWindowArray = array of TWindowInfo;

  { Window selector built from --hwnd / --pid / --title command options.
    Priority: hwnd > pid > title (plan C3 tests). Hwnd/Pid of 0 and an
    empty Title mean not set. }
  TWindowSelector = record
    Hwnd: Int64;
    Pid: Int64;
    Title: String;
  end;

{ Enumerates all top-level windows. When IncludeHidden is False only
  visible windows are collected. Calls WinAPI; not exercised in unit
  tests (plan: manual QA check). }
function CollectWindows(IncludeHidden: Boolean): TWindowArray;

{ Case-insensitive substring match for window titles. An empty Substring
  matches everything. Pure helper, unit-testable. }
function TitleMatches(const Title, Substring: String): Boolean;

{ Returns True when A matches the selector's title criterion. }
function SelectorTitleMatches(const A: TWindowInfo;
  const Sel: TWindowSelector): Boolean;

{ Parses --hwnd / --pid / --title from command Opts into a selector.
  DefaultTitle applies when --title is absent (focus/wait-window use the
  configured windowTitle; list-windows passes ''). Bad integers raise
  EZxError INVALID_ARGUMENTS (exit 2). Pure helper, unit-testable. }
function ParseWindowSelector(Opts: TStrings;
  const DefaultTitle: String): TWindowSelector;

{ Serializes one window record to the spec 6.3 JSON shape
  (hwnd, title, className, pid, exe, visible). Caller owns the result. }
function WindowInfoToJson(const W: TWindowInfo): TJSONObject;

implementation

uses
  commands, winutils;

type
  { Used by the EnumWindows bookkeeping (implementation-only, so it does
    not shadow Windows.PWindowInfo for the unit's consumers). }
  PWindowInfo = ^TWindowInfo;

  { Context handed to the EnumWindows callback through lParam. }
  PEnumContext = ^TEnumContext;
  TEnumContext = record
    List: TList;          // of PWindowInfo
    IncludeHidden: Boolean;
  end;

function EnumWindowsProc(Wnd: Windows.HWND; CtxLParam: LPARAM): BOOL; stdcall;
var
  Ctx: PEnumContext;
  Info: PWindowInfo;
  Buf: array[0..512] of WideChar;
  Len: Integer;
  ProcId: DWORD;
  HProc: THandle;
  NameSize: DWORD;
begin
  Result := True;
  Ctx := PEnumContext(CtxLParam);
  if (not Ctx^.IncludeHidden) and (not IsWindowVisible(Wnd)) then
    Exit;

  { The callback runs inside a Win32 EnumWindows dispatch frame on the same
    thread that called EnumWindows; an escaping Pascal exception crossing
    the OS callback boundary is undefined behaviour. Swallow it and skip
    the offending window instead. }
  Info := nil;
  try
    New(Info);
    Info^.Hwnd := Wnd;
    Info^.Visible := IsWindowVisible(Wnd);

    Len := GetWindowTextW(Wnd, @Buf, Length(Buf));
    if Len > 0 then
      Info^.Title := WideToUtf8(WideString(PWideChar(@Buf)))
    else
      Info^.Title := '';

    Info^.ClassName := '';
    if GetClassNameW(Wnd, @Buf, Length(Buf)) > 0 then
      Info^.ClassName := WideToUtf8(WideString(PWideChar(@Buf)));

    ProcId := 0;
    GetWindowThreadProcessId(Wnd, @ProcId);
    Info^.Pid := ProcId;

    Info^.ExePath := '';
    if ProcId <> 0 then
    begin
      HProc := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, ProcId);
      if HProc <> 0 then
      try
        { On ACCESS_DENIED HProc is 0 and ExePath stays empty (plan C3). }
        NameSize := Length(Buf);
        if QueryFullProcessImageNameW(HProc, 0, @Buf, @NameSize) then
          Info^.ExePath := WideToUtf8(WideString(PWideChar(@Buf)));
      finally
        CloseHandle(HProc);
      end;
    end;

    Ctx^.List.Add(Info);
  except
    if Info <> nil then
      Dispose(Info);
  end;
end;

function CollectWindows(IncludeHidden: Boolean): TWindowArray;
var
  Ctx: TEnumContext;
  I: Integer;
begin
  Result := nil;
  Ctx.List := TList.Create;
  Ctx.IncludeHidden := IncludeHidden;
  try
    EnumWindows(@EnumWindowsProc, LPARAM(@Ctx));
    SetLength(Result, Ctx.List.Count);
    for I := 0 to Ctx.List.Count - 1 do
    begin
      Result[I] := PWindowInfo(Ctx.List[I])^;
      Dispose(PWindowInfo(Ctx.List[I]));
    end;
  finally
    Ctx.List.Free;
  end;
end;

{ Case folds a UTF-8 string via UTF-16 + CharLowerBuffW. The RTL has
  no UTF8LowerCase and LowerCase on WideString needs the cwstring unit,
  which is not installed with this FPC. CharLowerBuffW covers Cyrillic. }
function FoldLower(const S: String): String;
var
  W: WideString;
begin
  W := Utf8ToWide(S);
  if Length(W) > 0 then
    CharLowerBuffW(@W[1], Length(W));
  Result := WideToUtf8(W);
end;

function TitleMatches(const Title, Substring: String): Boolean;
begin
  Result := (Substring = '') or
    (Pos(FoldLower(Substring), FoldLower(Title)) > 0);
end;

function SelectorTitleMatches(const A: TWindowInfo;
  const Sel: TWindowSelector): Boolean;
begin
  Result := TitleMatches(A.Title, Sel.Title);
end;

function ParseWindowSelector(Opts: TStrings;
  const DefaultTitle: String): TWindowSelector;
var
  V: String;
  N: Int64;
begin
  Result.Hwnd := 0;
  Result.Pid := 0;
  Result.Title := DefaultTitle;

  if (Opts <> nil) and (Opts.IndexOfName('title') >= 0) then
    Result.Title := Opts.Values['title'];

  if (Opts <> nil) and (Opts.IndexOfName('pid') >= 0) then
  begin
    V := Opts.Values['pid'];
    if not TryStrToInt64(V, N) or (N <= 0) then
      raise EZxError.Create('INVALID_ARGUMENTS',
        '--pid expects a positive integer, got: ''' + V + '''',
        ZX_EXIT_INVALID_ARGS,
        ['Example: --pid 7890',
         'Run: zxbridge.exe list-windows --json to see PIDs.']);
    Result.Pid := N;
  end;

  if (Opts <> nil) and (Opts.IndexOfName('hwnd') >= 0) then
  begin
    V := Opts.Values['hwnd'];
    if not TryStrToInt64(V, N) or (N <= 0) then
      raise EZxError.Create('INVALID_ARGUMENTS',
        '--hwnd expects a positive integer, got: ''' + V + '''',
        ZX_EXIT_INVALID_ARGS,
        ['Example: --hwnd 123456',
         'Run: zxbridge.exe list-windows --json to see handles.']);
    Result.Hwnd := N;
  end;
end;

function WindowInfoToJson(const W: TWindowInfo): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('hwnd', Int64(W.Hwnd));
  Result.Add('title', W.Title);
  Result.Add('className', W.ClassName);
  Result.Add('pid', Int64(W.Pid));
  Result.Add('exe', W.ExePath);
  Result.Add('visible', W.Visible);
end;

end.
