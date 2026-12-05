unit desktop;

{$mode objfpc}{$H+}
interface
uses Windows, SysUtils, Classes, fpjson, commands, windowmgr;

procedure Invalid(const Msg: String);
function Opt(const C: TCommandContext; const Name: String; const Default: String = ''): String;
function Number(const C: TCommandContext; const Name: String; Default, MinVal, MaxVal: Integer): Integer;
function Flag(const C: TCommandContext; const Name: String): Boolean;
function OutputPath(const C: TCommandContext; const DefaultName: String): String;
function Target(const C: TCommandContext; WaitMs: Integer = 0): TWindowInfo;
function FocusTarget(const W: TWindowInfo): Boolean;
function ReadObject(const Path: String): TJSONObject;

implementation
uses Math, jsonparser, winutils, state, virtualdesktops;

procedure Invalid(const Msg: String);
begin
  raise EZxError.Create('INVALID_ARGUMENTS', Msg, ZX_EXIT_INVALID_ARGS);
end;

function Opt(const C: TCommandContext; const Name, Default: String): String;
begin
  if (C.Opts <> nil) and (C.Opts.IndexOfName(Name) >= 0) then
    Result := C.Opts.Values[Name]
  else Result := Default;
end;

function Number(const C: TCommandContext; const Name: String; Default, MinVal, MaxVal: Integer): Integer;
begin
  if not TryStrToInt(Opt(C, Name, IntToStr(Default)), Result) or
     (Result < MinVal) or (Result > MaxVal) then Invalid('Invalid --' + Name);
end;

function Flag(const C: TCommandContext; const Name: String): Boolean;
begin
  Result := (C.Opts <> nil) and (C.Opts.IndexOfName(Name) >= 0);
end;

function OutputPath(const C: TCommandContext; const DefaultName: String): String;
begin
  Result := ExpandFileName(Opt(C, 'out', IncludeTrailingPathDelimiter(C.Config.OutputDir) + DefaultName));
  ValidateOutputPath(Result);
end;

function Target(const C: TCommandContext; WaitMs: Integer): TWindowInfo;
var
  Sel: TWindowSelector;
  Wins: TWindowArray;
  W: TWindowInfo;
  St: TBridgeState;
  Tracked: Boolean;
  Deadline, NowMs: QWord;
  Poll: Integer;
begin
  Sel := ParseWindowSelector(C.Opts, C.Config.EmulatorWindowTitle);
  Tracked := (Sel.Pid = 0) and (Sel.Hwnd = 0) and not Flag(C,'title') and
    LoadState(C.Config.StateFile, St);
  Poll := Number(C, 'poll-ms', 250, 1, MaxInt);
  Deadline := GetTickCount64 + QWord(WaitMs);
  repeat
    Wins := CollectWindows(False);
    for W in Wins do
    begin
      if Sel.Hwnd <> 0 then begin
        if W.Hwnd = HWND(Sel.Hwnd) then Exit(W);
      end else if Sel.Pid <> 0 then begin
        if W.Pid = Sel.Pid then Exit(W);
      end else if TitleMatches(W.Title, Sel.Title) then begin
        if Tracked then begin
          if (W.Pid=St.Pid) and SamePath(W.ExePath,St.Exe) then Exit(W);
        end else if Flag(C,'title') or SamePath(W.ExePath,C.Config.EmulatorExe) then Exit(W);
      end;
    end;
    NowMs := GetTickCount64;
    if NowMs >= Deadline then Break;
    Sleep(DWORD(Min(QWord(Poll), Deadline - NowMs)));
  until False;
  if WaitMs > 0 then raise EZxError.Create('WAIT_TIMEOUT','Window wait timed out.',ZX_EXIT_TIMEOUT);
  raise EZxError.Create('WINDOW_NOT_FOUND','Emulator window not found.',ZX_EXIT_WINDOW_NOT_FOUND,
    ['Start the emulator or inspect list-windows.']);
end;

function FocusTarget(const W: TWindowInfo): Boolean;
begin
  RequireVisibleDesktop(W.Hwnd);
  if IsIconic(W.Hwnd) then ShowWindowAsync(W.Hwnd, SW_RESTORE);
  if GetForegroundWindow <> W.Hwnd then SetForegroundWindow(W.Hwnd);
  Result := GetForegroundWindow = W.Hwnd;
end;

function ReadObject(const Path: String): TJSONObject;
var
  F: TFileStream;
  Data: TJSONData;
begin
  try
    F := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
    try Data := GetJSON(F); finally F.Free; end;
  except
    on E: Exception do Invalid('Cannot read ' + Path + ': ' + E.Message);
  end;
  if not (Data is TJSONObject) then begin Data.Free; Invalid('Expected JSON object in ' + Path); end;
  Result := TJSONObject(Data);
end;

function WindowCommand(var C: TCommandContext): TJSONObject;
var W: TWindowInfo; WaitMs: Integer;
begin
  if C.CommandName = 'wait-window' then WaitMs := C.Globals.TimeoutMs
  else WaitMs := Number(C,'wait-ms',0,0,C.Globals.TimeoutMs);
  W := Target(C, WaitMs);
  Result := WindowInfoToJson(W);
  if C.CommandName = 'focus' then begin
    if C.Globals.DryRun then Result.Add('dryRun',True)
    else if FocusTarget(W) then Result.Add('focused',True)
    else begin Result.Add('focused',False); Result.Add('warning','Windows denied foreground focus'); end;
  end;
end;

initialization
  RegisterCommand('focus', @WindowCommand);
  RegisterCommand('wait-window', @WindowCommand);
end.
