unit virtualdesktops;

{$mode objfpc}{$H+}
interface
uses Windows, SysUtils;

procedure CheckDesktopSupport;
function WindowOnNamedDesktop(Wnd: HWND; const Name: String): Boolean;
procedure PlaceOnDesktop(Wnd: HWND; const Name: String; Deadline: QWord);
procedure RequireVisibleDesktop(Wnd: HWND);

implementation
uses commands, winutils, Math;

var
  Module: HMODULE;
  ApiLock: TRTLCriticalSection;
  CountDesktops, CreateOne: function: LongInt; cdecl;
  GetName: function(Index: LongInt; Buffer: PAnsiChar; Capacity: SizeUInt): LongInt; cdecl;
  SetName: function(Index: LongInt; Name: PAnsiChar): LongInt; cdecl;
  WindowDesktop: function(Wnd: HWND): LongInt; cdecl;
  MoveWindowTo: function(Wnd: HWND; Index: LongInt): LongInt; cdecl;

function DwmGetWindowAttribute(Wnd: HWND; Attribute: DWORD; Buffer: Pointer;
  Size: DWORD): HRESULT; stdcall; external 'dwmapi.dll';

procedure RequireVisibleDesktop(Wnd: HWND);
const DWMWA_CLOAKED=14; DWM_CLOAKED_SHELL=2;
var Cloaked: DWORD;
begin
  Cloaked := 0;
  if (DwmGetWindowAttribute(Wnd,DWMWA_CLOAKED,@Cloaked,SizeOf(Cloaked))=0)
     and ((Cloaked and DWM_CLOAKED_SHELL)<>0) then
    raise EZxError.Create('DESKTOP_INACTIVE','Switch to the emulator desktop in Win+Tab.',ZX_EXIT_WINDOW_NOT_FOUND);
end;

procedure Fail(const Msg: String);
begin
  raise EZxError.Create('VIRTUAL_DESKTOP_FAILED',Msg,ZX_EXIT_LAUNCH_FAILED,
    ['Named desktops require Windows 11 24H2 (26100.2605) or newer and VirtualDesktopAccessor.dll beside zxbridge.exe.']);
end;

procedure CheckDesktopSupport;
var Lib: HMODULE; Path: WideString;
  function Symbol(const Name: PAnsiChar): Pointer;
  begin
    Result := GetProcAddress(Lib,Name);
    if Result=nil then Fail('VirtualDesktopAccessor.dll lacks '+Name);
  end;
begin
  EnterCriticalSection(ApiLock);
  try
    if Module=0 then begin
      Path := Utf8ToWide(ExtractFilePath(ExpandFileName(ParamStr(0)))+'VirtualDesktopAccessor.dll');
      Lib := LoadLibraryExW(PWideChar(Path),0,$800); { LOAD_LIBRARY_SEARCH_SYSTEM32 for dependencies }
      if Lib=0 then Fail('Cannot load VirtualDesktopAccessor.dll: '+SysErrorMessage(GetLastError));
      try
        Pointer(CountDesktops) := Symbol('GetDesktopCount');
        Pointer(CreateOne) := Symbol('CreateDesktop');
        Pointer(GetName) := Symbol('GetDesktopName');
        Pointer(SetName) := Symbol('SetDesktopName');
        Pointer(WindowDesktop) := Symbol('GetWindowDesktopNumber');
        Pointer(MoveWindowTo) := Symbol('MoveWindowToDesktopNumber');
        Module := Lib;
      except
        FreeLibrary(Lib);
        raise;
      end;
    end;
  finally LeaveCriticalSection(ApiLock); end;
  if CountDesktops()<1 then Fail('Windows Explorer virtual desktops are unavailable in this session.');
end;

function DesktopName(Index: LongInt): String;
var Buf: array[0..65535] of AnsiChar;
begin
  if (Index<0) or (GetName(Index,@Buf[0],SizeOf(Buf))<>1) then Fail('Cannot read desktop name.');
  Result := StrPas(@Buf[0]);
end;

function WindowOnNamedDesktop(Wnd: HWND; const Name: String): Boolean;
var Index: LongInt;
begin
  Index := WindowDesktop(Wnd);
  Result := (Index>=0) and (DesktopName(Index)=Name);
end;

procedure PlaceOnDesktop(Wnd: HWND; const Name: String; Deadline: QWord);
var Mutex: THandle; Index,Count: LongInt; Remaining: QWord;
begin
  Mutex := CreateMutexW(nil,False,'Local\ZXBridge-TaskView-Placement');
  if Mutex=0 then Fail('Cannot lock desktop placement.');
  try
    Remaining := GetTickCount64;
    if Remaining>=Deadline then Remaining := 0 else Remaining := Deadline-Remaining;
    if not (WaitForSingleObject(Mutex,DWORD(Min(Remaining,QWord(High(Integer))))) in [WAIT_OBJECT_0,WAIT_ABANDONED]) then
      raise EZxError.Create('WAIT_TIMEOUT','Timed out waiting for desktop placement.',ZX_EXIT_TIMEOUT);
    try
      Count := CountDesktops();
      if Count<1 then Fail('Cannot enumerate Windows desktops.');
      Index := 0;
      while (Index<Count) and (DesktopName(Index)<>Name) do Inc(Index);
      if Index=Count then begin
        Index := CreateOne();
        if Index<0 then Fail('Windows could not create the desktop.');
        if SetName(Index,PAnsiChar(Name))<>1 then Fail('Windows could not name the new desktop.');
      end;
      if WindowDesktop(Wnd)<>Index then
        if MoveWindowTo(Wnd,Index)<>1 then Fail('Windows could not move the emulator window.');
      if not WindowOnNamedDesktop(Wnd,Name) then Fail('Windows did not confirm the requested desktop.');
    finally ReleaseMutex(Mutex); end;
  finally CloseHandle(Mutex); end;
end;

initialization
  InitCriticalSection(ApiLock);
finalization
  DoneCriticalSection(ApiLock);
end.
