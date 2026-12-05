unit imaging;

{$mode objfpc}{$H+}
interface
uses SysUtils, Classes, Windows, FPImage, fpjson, commands, windowmgr;

function Grab(const C: TCommandContext; const W: TWindowInfo): TFPMemoryImage;
function Screenshot(var C: TCommandContext): TJSONObject;
function ScreenText(var C: TCommandContext): TJSONObject;

implementation
uses Math, FPReadPNG, FPWritePNG, FPReadBMP, FPWriteBMP, FPReadJPEG, FPWriteJPEG,
  desktop, virtualdesktops, winutils, RegExpr, Process;

type
  TPixel = packed record B,G,R,A: Byte end;
  PPixel = ^TPixel;
  TMonitorInfo = record
    cbSize: DWORD;
    rcMonitor, rcWork: TRect;
    Flags: DWORD;
  end;
const MONITOR_DEFAULTTONEAREST = 2;
function MonitorFromWindow(W: HWND; Flags: DWORD): THandle; stdcall; external 'user32';
function GetMonitorInfo(M: THandle; Info: Pointer): BOOL; stdcall; external 'user32' name 'GetMonitorInfoW';
function PrintWindowAPI(Wnd: HWND; DC: HDC; Flags: UINT): BOOL; stdcall; external 'user32' name 'PrintWindow';

procedure CaptureError(const Msg: String);
begin
  raise EZxError.Create('CAPTURE_FAILED', Msg, ZX_EXIT_CAPTURE_FAILED,
    ['Check window visibility, capture region and display mode.']);
end;

function Grab(const C: TCommandContext; const W: TWindowInfo): TFPMemoryImage;
var
  R: TRect;
  Info: TBitmapInfo;
  Mon: TMonitorInfo;
  Origin: TPoint;
  Source, DC: HDC;
  Bitmap, Old: HGDIOBJ;
  Data: Pointer;
  P: PPixel;
  Color: TFPColor;
  X,Y,Width,Height: Integer;
  Region, Mode: String;
  Flags: UINT;
  Black: Boolean;
begin
  Region := Opt(C,'region',C.Config.CaptureRegion);
  Mode := Opt(C,'capture-mode',C.Config.CaptureMode);
  if (Mode <> 'gdi') and (Mode <> 'printwindow') then Invalid('Unknown capture mode: '+Mode);
  if Mode='gdi' then RequireVisibleDesktop(W.Hwnd);
  Flags := 0;
  if Region = 'client' then begin
    if not GetClientRect(W.Hwnd,R) then CaptureError('GetClientRect failed');
    Origin.X := 0; Origin.Y := 0;
    if not ClientToScreen(W.Hwnd,Origin) then CaptureError('ClientToScreen failed');
    OffsetRect(R, Origin.X, Origin.Y);
    Flags := 1;
  end else if Region = 'window' then begin
    if not GetWindowRect(W.Hwnd,R) then CaptureError('GetWindowRect failed');
  end else if Region = 'monitor' then begin
    Mon.cbSize := SizeOf(Mon);
    if not GetMonitorInfo(MonitorFromWindow(W.Hwnd,MONITOR_DEFAULTTONEAREST),@Mon) then
      CaptureError('Cannot find monitor');
    R := Mon.rcMonitor;
  end else if Region = 'custom' then begin
    R.Left := Number(C,'left',0,-65536,65536);
    R.Top := Number(C,'top',0,-65536,65536);
    R.Right := R.Left + Number(C,'width',0,1,16384);
    R.Bottom := R.Top + Number(C,'height',0,1,16384);
  end else Invalid('Unknown capture region: '+Region);
  if (Mode='printwindow') and (Region<>'client') and (Region<>'window') then
    Invalid('PrintWindow requires client or window region');
  Inc(R.Left,C.Config.CaptureCrop[0]); Inc(R.Top,C.Config.CaptureCrop[1]);
  Dec(R.Right,C.Config.CaptureCrop[2]); Dec(R.Bottom,C.Config.CaptureCrop[3]);
  Width := R.Right-R.Left; Height := R.Bottom-R.Top;
  if (Width<=0) or (Height<=0) or (Int64(Width)*Height>33554432) then CaptureError('Invalid capture size');
  Source := GetDC(0);
  if Source=0 then CaptureError('Desktop DC unavailable');
  try
    DC := CreateCompatibleDC(Source);
    if DC=0 then CaptureError('Cannot create capture DC');
    try
      FillChar(Info,SizeOf(Info),0);
      with Info.bmiHeader do begin
        biSize := SizeOf(TBitmapInfoHeader); biWidth := Width; biHeight := -Height;
        biPlanes := 1; biBitCount := 32; biCompression := BI_RGB;
      end;
      Bitmap := CreateDIBSection(DC, Info, DIB_RGB_COLORS, Data, 0, 0);
      if Bitmap=0 then CaptureError('Cannot allocate DIB');
      try
        Old := SelectObject(DC,Bitmap);
        try
          if Mode='printwindow' then begin
            SetViewportOrgEx(DC,-C.Config.CaptureCrop[0],-C.Config.CaptureCrop[1],nil);
            if not PrintWindowAPI(W.Hwnd,DC,Flags) then CaptureError('PrintWindow failed');
          end else if not BitBlt(DC,0,0,Width,Height,Source,R.Left,R.Top,SRCCOPY) then
            CaptureError('BitBlt failed');
          GdiFlush;
          Result := TFPMemoryImage.Create(Width,Height);
          try
            P := Data; Color.Alpha := $ffff; Black := True;
            for Y := 0 to Height-1 do for X := 0 to Width-1 do begin
              Color.Red := P^.R*257; Color.Green := P^.G*257; Color.Blue := P^.B*257;
              if (P^.R or P^.G or P^.B)<>0 then Black := False;
              Result.Colors[X,Y] := Color;
              Inc(P);
            end;
            if Black then raise EZxError.Create('CAPTURE_BLACK_FRAME','Captured frame is black.',
              ZX_EXIT_CAPTURE_FAILED,['Try windowed mode or another capture mode.']);
          except Result.Free; raise; end;
        finally SelectObject(DC,Old); end;
      finally DeleteObject(Bitmap); end;
    finally DeleteDC(DC); end;
  finally ReleaseDC(0,Source); end;
end;

procedure SaveImage(Img: TFPMemoryImage; const Path, Fmt: String);
var Writer: TFPCustomImageWriter; Stream: TMemoryStream; Bytes: RawByteString;
begin
  if Fmt='bmp' then Writer := TFPWriterBMP.Create
  else if Fmt='png' then Writer := TFPWriterPNG.Create
  else if (Fmt='jpg') or (Fmt='jpeg') then Writer := TFPWriterJPEG.Create
  else Invalid('Unknown image format: '+Fmt);
  try
    Stream := TMemoryStream.Create;
    try
      Img.SaveToStream(Stream,Writer);
      SetString(Bytes,PAnsiChar(Stream.Memory),Stream.Size);
      AtomicWriteFile(Path,Bytes);
    finally Stream.Free; end;
  finally Writer.Free; end;
end;

function OpenImage(const Path: String): TFPMemoryImage;
begin
  Result := TFPMemoryImage.Create(0,0);
  try Result.LoadFromFile(Path);
  except on E: Exception do begin Result.Free; CaptureError('Cannot read image '+Path+': '+E.Message); end; end;
end;

function Screenshot(var C: TCommandContext): TJSONObject;
var W: TWindowInfo; Img: TFPMemoryImage; Path,Fmt: String;
begin
  W := Target(C);
  if Flag(C,'wait-focus') and not FocusTarget(W) then CaptureError('Cannot focus window');
  Fmt := LowerCase(Opt(C,'format',C.Config.CaptureFormat));
  Path := OutputPath(C,'screen.'+Fmt);
  Img := Grab(C,W);
  try
    SaveImage(Img,Path,Fmt);
    Result := TJSONObject.Create(['path',Path,'format',Fmt,'width',Img.Width,'height',Img.Height,
      'captureMode',Opt(C,'capture-mode',C.Config.CaptureMode),'windowTitle',W.Title,'timestamp',IsoNowUtc]);
  finally Img.Free; end;
end;

function AsciiGrid(Img: TFPMemoryImage; Cols,Rows: Integer; const Palette: String): String;
var X,Y,PX,PY,L,T,R,B,I: Integer; Lum: Int64; Color: TFPColor;
begin
  if Palette='' then Invalid('ASCII charset must contain characters');
  for I := 1 to Length(Palette) do
    if not (Palette[I] in [#32..#126]) then Invalid('Charset must contain printable ASCII');
  SetLength(Result,(Cols+1)*Rows); I := 1;
  for Y := 0 to Rows-1 do begin
    T := Y*Img.Height div Rows; B := Max(T+1,(Y+1)*Img.Height div Rows);
    for X := 0 to Cols-1 do begin
      L := X*Img.Width div Cols; R := Max(L+1,(X+1)*Img.Width div Cols);
      Lum := 0;
      for PY := T to B-1 do for PX := L to R-1 do begin
        Color := Img.Colors[PX,PY];
        Inc(Lum, (Color.Red*30 + Color.Green*59 + Color.Blue*11) div 100);
      end;
      Result[I] := Palette[1+Round(Lum / ((R-L)*(B-T)*65535.0)*(Length(Palette)-1))];
      Inc(I);
    end;
    Result[I] := #10; Inc(I);
  end;
end;

procedure CropImage(const C: TCommandContext; var Img: TFPMemoryImage);
var Values: TStringList; Edge: array[0..3] of Integer; I,X,Y,W,H: Integer; Cropped: TFPMemoryImage;
begin
  if not Flag(C,'crop') then Exit;
  Values := TStringList.Create;
  try
    Values.StrictDelimiter := True; Values.Delimiter := ','; Values.DelimitedText := Opt(C,'crop');
    if Values.Count<>4 then Invalid('crop requires left,top,right,bottom edge offsets');
    for I := 0 to 3 do
      if not TryStrToInt(Values[I],Edge[I]) or (Edge[I]<0) or (Edge[I]>Max(Img.Width,Img.Height)) then
        Invalid('Invalid crop offset');
  finally Values.Free; end;
  W := Img.Width-Edge[0]-Edge[2]; H := Img.Height-Edge[1]-Edge[3];
  if (W<=0) or (H<=0) then Invalid('Crop removes the whole image');
  Cropped := TFPMemoryImage.Create(W,H);
  try
    for Y := 0 to H-1 do for X := 0 to W-1 do Cropped.Colors[X,Y] := Img.Colors[X+Edge[0],Y+Edge[1]];
  except Cropped.Free; raise; end;
  Img.Free; Img := Cropped;
end;

function ImageForText(const C: TCommandContext): TFPMemoryImage;
var SourceName: String;
begin
  SourceName := Opt(C,'source','');
  if (SourceName='screenshot') or ((SourceName='') and Flag(C,'image')) then
    Result := OpenImage(Opt(C,'image'))
  else if (SourceName='live') or (SourceName='') then Result := Grab(C,Target(C))
  else Invalid('Unknown image source: '+SourceName);
  try CropImage(C,Result); except Result.Free; raise; end;
end;

procedure SaveOcrInput(const C: TCommandContext; Img: TFPMemoryImage; const Path: String);
var
  Scaled: TFPMemoryImage;
  Scale: Double;
  FS: TFormatSettings;
  W,H,X,Y,Gray,LowGray,HighGray,Threshold: Integer;
  Pixel: TFPColor;
  function Luminance(const Color: TFPColor): Integer;
  begin Result := (Color.Red*30+Color.Green*59+Color.Blue*11) div 25700; end;
begin
  FS := DefaultFormatSettings; FS.DecimalSeparator := '.';
  if not TryStrToFloat(Opt(C,'scale','2'),Scale,FS) or IsNan(Scale) or (Scale<0.25) or (Scale>8) then
    Invalid('OCR scale must be between 0.25 and 8');
  W := Max(1,Round(Img.Width*Scale)); H := Max(1,Round(Img.Height*Scale));
  if Int64(W)*H>33554432 then Invalid('Scaled OCR input is too large');
  Threshold := Number(C,'binarize',-1,-1,255);
  LowGray := 255; HighGray := 0;
  for Y := 0 to Img.Height-1 do for X := 0 to Img.Width-1 do begin
    Gray := Luminance(Img.Colors[X,Y]);
    LowGray := Min(LowGray,Gray); HighGray := Max(HighGray,Gray);
  end;
  Scaled := TFPMemoryImage.Create(W,H);
  try
    Pixel.Alpha := $ffff;
    for Y := 0 to H-1 do for X := 0 to W-1 do begin
      Gray := Luminance(Img.Colors[Int64(X)*Img.Width div W,Int64(Y)*Img.Height div H]);
      if HighGray>LowGray then Gray := (Gray-LowGray)*255 div (HighGray-LowGray);
      if Threshold>=0 then begin if Gray>=Threshold then Gray := 255 else Gray := 0; end;
      Pixel.Red := Gray*257; Pixel.Green := Pixel.Red; Pixel.Blue := Pixel.Red;
      Scaled.Colors[X,Y] := Pixel;
    end;
    SaveImage(Scaled,Path,'png');
  finally Scaled.Free; end;
end;

function Recognize(const C: TCommandContext; Img: TFPMemoryImage; const Mode: String): String;
var P: TProcess; Temp, Base: String; F: TStringList; EndAt: QWord; Id: TGuid;
begin
  if Mode='ascii' then Exit(AsciiGrid(Img,Number(C,'width',96,1,1024),
    Number(C,'height',24,1,512),Opt(C,'charset',' .:-=+*#%@')));
  if Mode<>'ocr' then Invalid('Unknown screen-text mode: '+Mode);
  if not FileExists(C.Config.Tesseract) then
    raise EZxError.Create('OCR_TOOL_MISSING','Configure external.tesseract.',ZX_EXIT_EXTERNAL_TOOL);
  CreateGUID(Id); Base := IncludeTrailingPathDelimiter(GetTempDir)+GUIDToString(Id);
  Temp := Base+'.png';
  SaveOcrInput(C,Img,Temp);
  P := TProcess.Create(nil);
  try
    P.Executable := C.Config.Tesseract;
    P.Parameters.Add(Temp); P.Parameters.Add(Base); P.Parameters.Add('--psm'); P.Parameters.Add('6');
    if Flag(C,'lang') then begin P.Parameters.Add('-l'); P.Parameters.Add(Opt(C,'lang')); end;
    P.Options := [poNoConsole]; P.InheritHandles := False;
    try P.Execute;
    except on E: Exception do raise EZxError.Create('OCR_FAILED',E.Message,ZX_EXIT_EXTERNAL_TOOL); end;
    EndAt := GetTickCount64+QWord(C.Globals.TimeoutMs);
    while P.Running do begin
      if GetTickCount64>=EndAt then begin P.Terminate(1); raise EZxError.Create('OCR_TIMEOUT','OCR timed out',ZX_EXIT_TIMEOUT); end;
      Sleep(10);
    end;
    if P.ExitStatus<>0 then raise EZxError.Create('OCR_FAILED','Tesseract failed',ZX_EXIT_EXTERNAL_TOOL);
    F := TStringList.Create;
    try F.LoadFromFile(Base+'.txt',TEncoding.UTF8); Result := F.Text; finally F.Free; end;
  finally P.Free; SysUtils.DeleteFile(Temp); SysUtils.DeleteFile(Base+'.txt'); end;
end;

function TextMode(const C: TCommandContext): String;
begin
  Result := Opt(C,'mode','auto');
  if Result='auto' then begin
    if C.Config.OcrEnabled then Result := 'ocr' else Result := 'ascii';
  end;
end;

function ScreenText(var C: TCommandContext): TJSONObject;
var Img: TFPMemoryImage; Path,Mode,S: String;
begin
  Mode := TextMode(C); Path := OutputPath(C,'screen.txt');
  Img := ImageForText(C);
  try S := Recognize(C,Img,Mode); finally Img.Free; end;
  AtomicWriteFile(Path,S);
  Result := TJSONObject.Create(['path',Path,'mode',Mode,'text',S]);
  if Mode='ascii' then begin
    Result.Add('width',Number(C,'width',96,1,1024)); Result.Add('height',Number(C,'height',24,1,512));
  end;
end;

function CompareImage(const C: TCommandContext; A,B: TFPMemoryImage): TJSONObject;
var Threshold,Ratio: Double; X,Y: Integer; Different: Int64; Diff: TFPMemoryImage;
  Path: String; Changed,SameSize: Boolean; FS: TFormatSettings;
begin
  FS := DefaultFormatSettings; FS.DecimalSeparator := '.';
  if not TryStrToFloat(Opt(C,'threshold','0'),Threshold,FS) or IsNan(Threshold) or
    (Threshold<0) or (Threshold>1) then Invalid('Threshold must be between zero and one');
  if Opt(C,'mode','pixel')<>'pixel' then Invalid('Supported comparison mode: pixel');
  Path := Opt(C,'diff-out'); SameSize := (A.Width=B.Width) and (A.Height=B.Height);
  Diff := nil; Different := 0;
  try
    if (Path<>'') and SameSize then Diff := TFPMemoryImage.Create(A.Width,A.Height);
    if SameSize then begin
      for Y := 0 to A.Height-1 do for X := 0 to A.Width-1 do begin
        Changed := A.Colors[X,Y] <> B.Colors[X,Y];
        if Changed then Inc(Different);
        if Assigned(Diff) then
          if Changed then Diff.Colors[X,Y] := colRed else Diff.Colors[X,Y] := colBlack;
      end;
      Ratio := Different/(Int64(A.Width)*A.Height);
    end else Ratio := 1;
    if Assigned(Diff) then SaveImage(Diff,ExpandFileName(Path),'png');
    Result := TJSONObject.Create(['match',SameSize and (Ratio<=Threshold),'diffRatio',Ratio,
      'threshold',Threshold,'sameSize',SameSize]);
    if Assigned(Diff) then Result.Add('diffImage',ExpandFileName(Path));
  finally Diff.Free; end;
end;

function MatchCommand(var C: TCommandContext): TJSONObject;
var Golden,Current: TFPMemoryImage; Regex: TRegExpr; S,Pattern,Mode: String;
  IsText,Once,Matched: Boolean; Started,Elapsed: QWord; Poll: Integer;
begin
  IsText := C.CommandName='wait-text'; Once := C.CommandName='compare';
  Golden := nil; Regex := nil; Result := nil; Started := GetTickCount64;
  Poll := Number(C,'poll-ms',250,1,MaxInt);
  try
    if IsText then begin
      Mode := TextMode(C); Pattern := Opt(C,'contains');
      if Flag(C,'regex') then begin
        Regex := TRegExpr.Create(Opt(C,'regex'));
        try Regex.Compile; except on E: Exception do Invalid('Invalid regular expression: '+E.Message); end;
      end
      else if Pattern='' then Invalid('Supply --contains or --regex');
    end else begin
      if not Flag(C,'golden') then Invalid('Supply --golden');
      Golden := OpenImage(Opt(C,'golden'));
    end;
    repeat
      if Flag(C,'current') then begin
        Current := OpenImage(Opt(C,'current'));
        try CropImage(C,Current); except Current.Free; raise; end;
      end
      else Current := ImageForText(C);
      try
        if IsText then begin
          S := Recognize(C,Current,Mode);
          if Assigned(Regex) then Matched := Regex.Exec(S) else Matched := Pos(Pattern,S)>0;
          if Matched then Result := TJSONObject.Create(['found',True,'mode',Mode]);
        end else begin
          Result := CompareImage(C,Current,Golden);
          Matched := Result.Booleans['match'];
        end;
      finally Current.Free; end;
      Elapsed := GetTickCount64-Started;
      if Once or Matched then begin Result.Add('elapsedMs',Int64(Elapsed)); Exit; end;
      FreeAndNil(Result);
      if Elapsed>=QWord(C.Globals.TimeoutMs) then Break;
      Sleep(Min(QWord(Poll),QWord(C.Globals.TimeoutMs)-Elapsed));
    until False;
    raise EZxError.Create('WAIT_TIMEOUT','Screen condition timed out',ZX_EXIT_TIMEOUT);
  finally Golden.Free; Regex.Free; end;
end;

initialization
  RegisterCommand('screenshot',@Screenshot);
  RegisterCommand('screen-text',@ScreenText);
  RegisterCommand('compare',@MatchCommand);
  RegisterCommand('wait-image',@MatchCommand);
  RegisterCommand('wait-text',@MatchCommand);
end.
