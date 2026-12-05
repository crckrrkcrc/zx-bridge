unit diagnostics;

{$mode objfpc}{$H+}
interface
implementation
uses SysUtils, Windows, fpjson, commands, desktop, imaging, winutils, windowmgr;

function IsProcessDPIAware: BOOL; stdcall; external 'user32';
function Doctor(var C: TCommandContext): TJSONObject;
var Checks: TJSONObject; W: TWindowInfo; EFail: EZxError; Probe: String; Id: TGuid;
    FirstCode,FirstMessage: String; FirstExit: Integer;
  procedure Failed(const Name,Code,Msg: String; ExitCode: Integer);
  begin
    Checks.Add(Name,TJSONObject.Create(['status','fail','code',Code,'message',Msg]));
    if FirstCode='' then begin FirstCode := Code; FirstMessage := Msg; FirstExit := ExitCode; end;
  end;
begin
  Checks := TJSONObject.Create;
  try
    FirstCode := ''; Checks.Add('config','ok');
    if FileExists(C.Config.EmulatorExe) then Checks.Add('emulator_exe','ok')
    else Failed('emulator_exe','LAUNCH_FAILED','Configured emulator executable is missing',ZX_EXIT_LAUNCH_FAILED);
    CreateGUID(Id); Probe := IncludeTrailingPathDelimiter(C.Config.OutputDir)+GUIDToString(Id)+'.tmp';
    try AtomicWriteFile(Probe,'test'); SysUtils.DeleteFile(Probe); Checks.Add('output_dir','ok');
    except on E: Exception do Failed('output_dir','WRITE_FAILED',E.Message,ZX_EXIT_SECURITY); end;
    if IsProcessDPIAware then Checks.Add('dpi','ok') else Failed('dpi','DPI_UNAVAILABLE','DPI awareness disabled',ZX_EXIT_GENERIC);
    if GetProcAddress(GetModuleHandle('user32.dll'),'SendInput')<>nil then Checks.Add('input','ok')
    else Failed('input','INPUT_FAILED','SendInput unavailable',ZX_EXIT_INPUT_FAILED);
    if not C.Config.OcrEnabled then Checks.Add('ocr','disabled')
    else if FileExists(C.Config.Tesseract) then Checks.Add('ocr','ok')
    else Failed('ocr','OCR_TOOL_MISSING','Configure external.tesseract',ZX_EXIT_EXTERNAL_TOOL);
    try
      W := Target(C); Checks.Add('window',WindowInfoToJson(W)); Checks.Add('foreground',GetForegroundWindow=W.Hwnd);
      try Grab(C,W).Free; Checks.Add('capture','ok');
      except on E: EZxError do Failed('capture',E.Code,E.Message,E.ExitCode); end;
    except on E: EZxError do begin Failed('window',E.Code,E.Message,E.ExitCode); Checks.Add('capture','skipped'); end; end;
    if FirstCode<>'' then begin
      EFail := EZxError.Create(FirstCode,FirstMessage,FirstExit,['Check the profile and run list-windows.']);
      EFail.Details := TJSONObject.Create; EFail.Details.Add('checks',Checks); Checks := nil; raise EFail;
    end;
    Result := TJSONObject.Create; Result.Add('checks',Checks); Checks := nil;
  finally Checks.Free; end;
end;

initialization
  RegisterCommand('doctor',@Doctor);
end.
